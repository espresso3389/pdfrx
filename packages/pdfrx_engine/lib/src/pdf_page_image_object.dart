import 'dart:math';
import 'dart:typed_data';

import 'pdf_image.dart';
import 'pdf_page.dart';
import 'pdf_rect.dart';

/// Image object placed on a [PdfPage].
///
/// Use [PdfPage.loadImages] to get the image objects of a page. Only the metadata is loaded up front; the pixels are
/// decoded on demand by [loadImage], so a page with many large images does not have to hold them all in memory.
///
/// [bounds], [width], [height], and [loadImage] describe the unclipped embedded image placement and raw bitmap.
/// Use [clipped] to obtain the visible (clipped) region and cropped image bitmap.
abstract class PdfPageImageObject {
  /// Page that contains the image object.
  PdfPage get page;

  /// Bounding rectangle in PDF page coordinates.
  ///
  /// This is the unclipped placement rectangle in the same coordinate space as [PdfPage.loadText] and
  /// [PdfPage.loadLinks]. For the visible region after applying PDF clipping paths, form `/BBox`, and the page's
  /// visible box, see [clipped].
  PdfRect get bounds;

  /// Intrinsic image width in pixels.
  int get width;

  /// Intrinsic image height in pixels.
  int get height;

  /// Visible (clipped) view of this image object, or `null` if the image is completely clipped out
  /// (by PDF clipping paths, enclosing form XObject `/BBox`, or the page's visible box).
  PdfPageClippedImage? get clipped;

  /// Decode the image bitmap at its native pixel resolution.
  ///
  /// The caller must call [PdfRawImage.dispose] on the returned image.
  ///
  /// Returns null if the document is disposed, the page content changed, or decoding fails.
  Future<PdfRawImage?> loadImage();
}

/// Clipped (visible) view of a [PdfPageImageObject].
///
/// Returned by [PdfPageImageObject.clipped] when the image has a non-empty visible region on the page.
abstract class PdfPageClippedImage {
  /// Creates a [PdfPageClippedImage] by projecting [bounds] through the inverse of the 6-element PDF placement
  /// matrix [transform] (`[a, b, c, d, e, f]` mapping the image's unit square `[0, 1] x [0, 1]` to PDF page
  /// coordinates) onto [image]'s pixel grid.
  ///
  /// If [transform] is omitted, an axis-aligned upright transform derived from [image]'s [PdfPageImageObject.bounds]
  /// is used. Returns `null` if [bounds] is empty or the transform is singular.
  static PdfPageClippedImage? fromPlacement({
    required PdfPageImageObject image,
    required PdfRect bounds,
    List<double>? transform,
  }) {
    if (bounds.isEmpty || image.width <= 0 || image.height <= 0) return null;
    final m = transform ?? [image.bounds.width, 0.0, 0.0, image.bounds.height, image.bounds.left, image.bounds.bottom];
    if (m.length != 6) {
      throw ArgumentError.value(transform, 'transform', 'Expected 6 matrix entries');
    }
    final a = m[0], b = m[1], c = m[2], d = m[3], e = m[4], f = m[5];
    final det = a * d - b * c;
    if (det.abs() < 1e-12) return null;

    var uMin = double.infinity;
    var uMax = -double.infinity;
    var vMin = double.infinity;
    var vMax = -double.infinity;
    for (final (x, y) in [
      (bounds.left, bounds.bottom),
      (bounds.right, bounds.bottom),
      (bounds.left, bounds.top),
      (bounds.right, bounds.top),
    ]) {
      final dx = x - e;
      final dy = y - f;
      final u = (d * dx - c * dy) / det;
      final v = (-b * dx + a * dy) / det;
      uMin = min(uMin, u);
      uMax = max(uMax, u);
      vMin = min(vMin, v);
      vMax = max(vMax, v);
    }

    uMin = uMin.clamp(0.0, 1.0);
    uMax = uMax.clamp(0.0, 1.0);
    vMin = vMin.clamp(0.0, 1.0);
    vMax = vMax.clamp(0.0, 1.0);
    if (uMin >= uMax || vMin >= vMax) return null;

    const eps = 1e-5;
    final imgW = image.width;
    final imgH = image.height;
    var pxLeft = (uMin * imgW + eps).floor().clamp(0, imgW);
    var pxRight = (uMax * imgW - eps).ceil().clamp(0, imgW);
    if (pxRight <= pxLeft) {
      pxLeft = (uMin * imgW).floor().clamp(0, imgW - 1);
      pxRight = min(pxLeft + 1, imgW);
    }
    var pxTop = ((1.0 - vMax) * imgH + eps).floor().clamp(0, imgH);
    var pxBottom = ((1.0 - vMin) * imgH - eps).ceil().clamp(0, imgH);
    if (pxBottom <= pxTop) {
      pxTop = ((1.0 - vMax) * imgH).floor().clamp(0, imgH - 1);
      pxBottom = min(pxTop + 1, imgH);
    }

    return _PdfPageClippedImage(
      image: image,
      bounds: bounds,
      cropLeft: pxLeft,
      cropTop: pxTop,
      width: pxRight - pxLeft,
      height: pxBottom - pxTop,
    );
  }

  /// Underlying unclipped image object.
  PdfPageImageObject get image;

  /// Page that contains the image object.
  PdfPage get page;

  /// Visible (clipped) axis-aligned bounding rectangle in PDF page coordinates.
  ///
  /// Computed by intersecting [PdfPageImageObject.bounds] with:
  /// - active PDF clipping paths on the image object and any enclosing form XObjects,
  /// - enclosing form XObject `/BBox` rectangles, and
  /// - the page's visible bounding box (`CropBox` / `MediaBox`).
  ///
  /// For non-rectangular clipping paths (such as polygons or Bezier curves), each clipping path is approximated by
  /// its axis-aligned bounding box in page coordinates, so this rectangle is a conservative upper bound of the
  /// visible pixels (and exact for axis-aligned rectangular clips).
  ///
  /// This is the same coordinate space as [PdfPage.loadText] and [PdfPage.loadLinks].
  PdfRect get bounds;

  /// Width in pixels of the cropped image returned by [loadImage].
  int get width;

  /// Height in pixels of the cropped image returned by [loadImage].
  int get height;

  /// Decode the cropped image bitmap corresponding to [bounds] at the image's native pixel resolution.
  ///
  /// The pixels are cropped from the raw embedded image using the inverse of the image's placement transform
  /// (without re-sampling, rotation, or soft-mask compositing). For rotated or sheared placements, the cropped
  /// pixel rectangle is the tightest axis-aligned sub-rectangle covering [bounds].
  ///
  /// The caller must call [PdfRawImage.dispose] on the returned image.
  ///
  /// Returns null if the document is disposed, the page content changed, or decoding fails.
  Future<PdfRawImage?> loadImage();
}

class _PdfPageClippedImage implements PdfPageClippedImage {
  _PdfPageClippedImage({
    required this.image,
    required this.bounds,
    required this.cropLeft,
    required this.cropTop,
    required this.width,
    required this.height,
  });

  @override
  final PdfPageImageObject image;

  @override
  PdfPage get page => image.page;

  @override
  final PdfRect bounds;

  final int cropLeft;
  final int cropTop;

  @override
  final int width;

  @override
  final int height;

  @override
  Future<PdfRawImage?> loadImage() async {
    if (cropLeft == 0 && cropTop == 0 && width == image.width && height == image.height) {
      return image.loadImage();
    }
    final raw = await image.loadImage();
    if (raw == null) return null;
    try {
      final format = raw.rawFormat;
      final bpp = format.bytesPerPixel;
      final srcStride = raw.width * bpp;
      final dstStride = width * bpp;
      final src = raw.rawPixels;
      final dst = Uint8List(height * dstStride);
      for (var y = 0; y < height; y++) {
        final srcOffset = (cropTop + y) * srcStride + cropLeft * bpp;
        dst.setRange(y * dstStride, (y + 1) * dstStride, src, srcOffset);
      }
      return PdfRawImage.create(dst, width: width, height: height, format: format);
    } finally {
      raw.dispose();
    }
  }
}
