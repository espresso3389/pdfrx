import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsFlutterBinding;
import 'package:flutter/services.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import 'utils/platform.dart';

bool _isInitialized = false;

// Internal worker hint; native backends never receive it.
const _renderForDisplayFlag = 0x40000000;

/// Explicitly initializes the Pdfrx library for Flutter.
///
/// This function actually sets up the following functions:
/// - [Pdfrx.loadAsset]: Loads an asset by name and returns its byte data.
/// - [Pdfrx.cacheDirectoryPath]: The path to the temporary directory for caching (For Web, it is not applicable).
/// - Call [PdfrxEntryFunctions.init] to initialize the library.
///
/// Set [processWidePdfiumGate] on **every** Flutter engine before initialization
/// when using `desktop_multi_window`. See [Pdfrx.useProcessWidePdfiumGate].
///
/// For Dart (non-Flutter) programs, you should call [pdfrxInitialize] instead.
Future<void> pdfrxFlutterInitialize({
  /// See [Pdfrx.useProcessWidePdfiumGate].
  bool processWidePdfiumGate = false,
}) async {
  if (processWidePdfiumGate) {
    Pdfrx.useProcessWidePdfiumGate = true;
  }
  if (_isInitialized) return;

  WidgetsFlutterBinding.ensureInitialized();

  if (pdfrxEntryFunctionsOverride != null) {
    PdfrxEntryFunctions.instance = pdfrxEntryFunctionsOverride!;
  }

  Pdfrx.loadAsset ??= (name) async {
    final asset = await rootBundle.load(name);
    return asset.buffer.asUint8List();
  };

  if (!kIsWeb) {
    Pdfrx.cacheDirectoryPath ??= await getCacheDirectory();
  }

  /// NOTE: it's actually async, but hopefully, it finishes quickly...
  await platformInitialize();

  _isInitialized = true;
}

extension PdfPageExt on PdfPage {
  /// PDF page size in points (size in pixels at 72 dpi) (rotated).
  Size get size => Size(width, height);

  /// Render this page for display as a Flutter image.
  ///
  /// With [darkMode] and [excludeImages] enabled, native and Web PDFium apply [darkModeToneCurve]
  /// to text and paths. CoreGraphics inverts the entire page, including images, for either value of [excludeImages].
  /// [preserveVectorArtwork] makes native PDFium keep vector paths in their source colors
  /// while still tone-mapping text.
  /// Web PDFium and CoreGraphics ignore this option.
  ///
  /// Rendering arguments have the same meaning as in [PdfPage.render].
  /// The returned image must be disposed by the caller. Returns null when the
  /// page cannot be rendered. Web may use a display-optimized representation.
  /// [pixelSizeThreshold] limits the size as in [PdfImageExt.createImage].
  /// Cancellation is checked after rendering and after image conversion; an
  /// image decoded after cancellation is disposed and null is returned.
  Future<Image?> renderForDisplay({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    bool darkMode = false,
    bool excludeImages = true,
    PdfDarkModeToneCurve? darkModeToneCurve,
    bool preserveVectorArtwork = false,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode = PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
    int? pixelSizeThreshold,
  }) async {
    // Resizing uses the raw codec path. Otherwise the worker can omit the unused BGRA output entirely.
    final useWorkerBitmap = supportsWorkerBitmap(
      this,
      width: width,
      height: height,
      fullWidth: fullWidth,
      fullHeight: fullHeight,
      pixelSizeThreshold: pixelSizeThreshold,
    );
    if (darkMode) flags |= excludeImages ? PdfPageRenderFlags.darkMode : PdfPageRenderFlags.invertColors;
    Future<PdfImage?> renderPage() => render(
      x: x,
      y: y,
      width: width,
      height: height,
      fullWidth: fullWidth,
      fullHeight: fullHeight,
      backgroundColor: backgroundColor,
      rotationOverride: rotationOverride,
      annotationRenderingMode: annotationRenderingMode,
      flags: (flags & ~_renderForDisplayFlag) | (useWorkerBitmap ? _renderForDisplayFlag : 0),
      cancellationToken: cancellationToken,
      priority: priority,
    );
    final renderWithArtworkPreference = () =>
        runZoned(renderPage, zoneValues: {#pdfrxPreserveVectorArtwork: preserveVectorArtwork});
    final rendered = await (darkModeToneCurve != null && (flags & PdfPageRenderFlags.darkMode) != 0
        ? darkModeToneCurve.run(renderWithArtworkPreference)
        : renderWithArtworkPreference());
    if (rendered == null) return null;
    try {
      if (cancellationToken?.isCanceled ?? false) return null;
      final bitmapImage =
          pixelSizeThreshold == null || (rendered.width <= pixelSizeThreshold && rendered.height <= pixelSizeThreshold)
          ? createImageFromWorkerBitmap(rendered)
          : null;
      final image = await (bitmapImage ?? rendered.createImage(pixelSizeThreshold: pixelSizeThreshold));
      if (cancellationToken?.isCanceled ?? false) {
        image.dispose();
        return null;
      }
      return image;
    } finally {
      rendered.dispose();
    }
  }
}

extension PdfImageExt on PdfImage {
  /// Create [Image] from the rendered image.
  ///
  /// [pixelSizeThreshold] specifies the maximum allowed pixel size (width or height).
  /// If the image exceeds this size, it will be downscaled to fit within the threshold
  /// while maintaining the aspect ratio.
  ///
  /// The returned [Image] must be disposed of when no longer needed.
  ///
  /// Throws if the engine cannot decode the pixel buffer, which in practice
  /// means it failed to allocate for it - a large page on a memory-constrained
  /// device. The returned future never completes with null.
  Future<Image> createImage({int? pixelSizeThreshold}) async {
    int? targetWidth;
    int? targetHeight;
    if (pixelSizeThreshold != null && (width > pixelSizeThreshold || height > pixelSizeThreshold)) {
      final aspectRatio = width / height;
      if (width >= height) {
        targetWidth = pixelSizeThreshold;
        targetHeight = (pixelSizeThreshold / aspectRatio).round();
      } else {
        targetHeight = pixelSizeThreshold;
        targetWidth = (pixelSizeThreshold * aspectRatio).round();
      }
    }

    // This is what `decodeImageFromPixels` does internally, driven directly
    // instead. That function only takes a success callback, so a decode or
    // allocation failure leaves the caller awaiting a future that never
    // completes: the page stays blank, the `pixels` buffer is never freed
    // because the caller's `dispose()` sits after the await, and the error
    // surfaces as an unhandled zone error with no context. Awaiting the codec
    // ourselves lets the failure propagate to the caller as an exception.
    final buffer = await ImmutableBuffer.fromUint8List(pixels);
    ImageDescriptor? descriptor;
    try {
      descriptor = ImageDescriptor.raw(buffer, width: width, height: height, pixelFormat: PixelFormat.bgra8888);
      final codec = await descriptor.instantiateCodec(targetWidth: targetWidth, targetHeight: targetHeight);
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor?.dispose();
      buffer.dispose();
    }
  }
}

extension ImageExt on Image {
  /// Convert [Image] to [PdfImage].
  Future<PdfImage> toPdfImage() async {
    final rgba = (await toByteData(format: ImageByteFormat.rawRgba))!.buffer.asUint8List();
    for (var i = 0; i < rgba.length; i += 4) {
      final r = rgba[i];
      rgba[i] = rgba[i + 2];
      rgba[i + 2] = r;
    }
    return PdfImage.createFromBgraData(rgba, width: width, height: height);
  }
}

extension PdfRectExt on PdfRect {
  /// Convert to [Rect] in Flutter coordinate.
  /// [page] is the page to convert the rectangle.
  /// [scaledPageSize] is the scaled page size to scale the rectangle. If not specified, [PdfPage].size is used.
  /// [rotation] is the rotation of the page. If not specified, [PdfPage.rotation] is used.
  Rect toRect({required PdfPage page, Size? scaledPageSize, int? rotation}) {
    final rotated = rotate(rotation ?? page.rotation.index, page);
    final scale = scaledPageSize == null ? 1.0 : scaledPageSize.height / page.height;
    return Rect.fromLTRB(
      rotated.left * scale,
      (page.height - rotated.top) * scale,
      rotated.right * scale,
      (page.height - rotated.bottom) * scale,
    );
  }

  ///  Convert to [Rect] in Flutter coordinate using [pageRect] as the page's bounding rectangle.
  Rect toRectInDocument({required PdfPage page, required Rect pageRect}) =>
      toRect(page: page, scaledPageSize: pageRect.size).translate(pageRect.left, pageRect.top);
}

extension RectPdfRectExt on Rect {
  /// Convert to [PdfRect] in PDF page coordinates.
  PdfRect toPdfRect({required PdfPage page, Size? scaledPageSize, int? rotation}) {
    final scale = scaledPageSize == null ? 1.0 : scaledPageSize.height / page.height;
    return PdfRect(
      left / scale,
      page.height - top / scale,
      right / scale,
      page.height - bottom / scale,
    ).rotateReverse(rotation ?? page.rotation.index, page);
  }
}

extension PdfPointExt on PdfPoint {
  /// Convert to [Offset] in Flutter coordinate.
  /// [page] is the page to convert the rectangle.
  /// [scaledPageSize] is the scaled page size to scale the rectangle. If not specified, [PdfPage].size is used.
  /// [rotation] is the rotation of the page. If not specified, [PdfPage.rotation] is used.
  Offset toOffset({required PdfPage page, Size? scaledPageSize, int? rotation}) {
    final rotated = rotate(rotation ?? page.rotation.index, page);
    final scale = scaledPageSize == null ? 1.0 : scaledPageSize.height / page.height;
    return Offset(rotated.x * scale, (page.height - rotated.y) * scale);
  }

  Offset toOffsetInDocument({required PdfPage page, required Rect pageRect}) {
    final rotated = rotate(page.rotation.index, page);
    final scale = pageRect.height / page.height;
    return Offset(rotated.x * scale, (page.height - rotated.y) * scale).translate(pageRect.left, pageRect.top);
  }
}

extension OffsetPdfPointExt on Offset {
  /// Convert to [PdfPoint] in PDF page coordinates.
  PdfPoint toPdfPoint({required PdfPage page, Size? scaledPageSize, int? rotation}) {
    final scale = scaledPageSize == null ? 1.0 : page.height / scaledPageSize.height;
    return PdfPoint(dx * scale, page.height - dy * scale).rotateReverse(rotation ?? page.rotation.index, page);
  }
}
