import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

final _binding = TestWidgetsFlutterBinding.ensureInitialized();
var _nextDocument = 0;

/// Progressive loading measures pages above the shown one after it is painted. The viewer keeps the shown page in
/// place, but its partial image was rendered for the page's old position in the document and must not be drawn
/// there (Otzaria issue #6806: the page jumped by the height difference and snapped back after the next render).
void main() {
  setUp(() => pdfrxInitialize());

  for (final (name, height, width) in [('shorter', 760.0, 600.0), ('taller', 840.0, 600.0), ('wider', 800.0, 640.0)]) {
    _testWidgets('a $name page above keeps the shown partial image on its page', (tester) async {
      final document = _Document();
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: boundaryKey,
            child: PdfViewer(
              PdfDocumentRefDirect(document, autoDispose: false),
              controller: controller,
              params: const PdfViewerParams(
                layoutStrategy: SequentialPagesLayout(),
                backgroundColor: Color(0xff9e9e9e),
                horizontalCacheExtent: 0,
                verticalCacheExtent: 0,
                pageDropShadow: null,
                behaviorControlParams: PdfViewerBehaviorControlParams(
                  enableLowResolutionPagePreview: false,
                  partialImageLoadingDelay: Duration.zero,
                  trailingPageLoadingDelay: Duration.zero,
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      final shown = controller.layout.pageLayouts[1];
      await controller.goTo(
        controller.calcMatrixFor(shown.topLeft + const Offset(100, 100), zoom: 1),
        duration: Duration.zero,
      );
      await tester.pump();
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      final pageOnScreen = controller.layout.pageLayouts[1].topLeft - controller.visibleRect.topLeft;
      final before = await _snapshot(tester, boundaryKey);

      // The replacement render waits, as it does while the worker is busy measuring further pages.
      document.hold = true;
      document.first.size = Size(width, height);
      document.measure(document.first);
      await tester.pump();
      await tester.pump();

      final updated = controller.layout.pageLayouts[1];
      expect(updated.topLeft, isNot(shown.topLeft));
      expect(updated.topLeft - controller.visibleRect.topLeft, pageOnScreen);
      expect(await _snapshot(tester, boundaryKey), before);

      document.release();
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      expect(await _snapshot(tester, boundaryKey), before);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });
  }
}

void _testWidgets(String description, WidgetTesterCallback callback) {
  testWidgets(description, (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    await _binding.setSurfaceSize(const Size(200, 200));
    addTearDown(() => _binding.setSurfaceSize(null));
    await callback(tester);
  });
}

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
  }
  expect(condition(), isTrue, reason: 'condition did not become true');
}

Future<Uint8List> _snapshot(WidgetTester tester, GlobalKey key) async {
  await tester.pump();
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      return (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }))!;
}

class _Document extends PdfDocument {
  _Document() : super(sourceName: 'test:partial-relayout:${_nextDocument++}') {
    _pages = [_Page(this, 1), _Page(this, 2)];
  }
  final _events = StreamController<PdfDocumentEvent>.broadcast();
  late List<PdfPage> _pages;
  final _held = <Completer<void>>[];
  bool hold = false;

  _Page get first => _pages.first as _Page;

  void measure(_Page page) => _events.add(
    PdfDocumentPageStatusChangedEvent(
      this,
      changes: {page.pageNumber: PdfPageStatusModified(page: page, isContentChanged: false)},
    ),
  );

  void release() {
    hold = false;
    for (final call in _held) {
      if (!call.isCompleted) call.complete();
    }
  }

  @override
  Stream<PdfDocumentEvent> get events => _events.stream;
  @override
  bool get isEncrypted => false;
  @override
  PdfPermissions? get permissions => null;
  @override
  List<PdfPage> get pages => _pages;
  @override
  set pages(List<PdfPage> pages) => _pages = pages;
  @override
  Future<void> dispose() => _events.close();
  @override
  Future<void> loadPagesProgressively<T>({
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    Duration loadUnitDuration = const Duration(milliseconds: 250),
    int? startPageNumber,
  }) async {
    await onPageLoadProgress?.call(2, 2, data);
    _events.add(PdfDocumentLoadCompleteEvent(this));
  }

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) async {}
  @override
  Future<List<PdfOutlineNode>> loadOutline() async => const [];
  @override
  bool isIdenticalDocumentHandle(Object? other) => identical(this, other);
  @override
  Future<bool> assemble() async => false;
  @override
  Future<Uint8List> encodePdf({bool incremental = false, bool removeSecurity = false}) async => Uint8List(0);
  @override
  Future<T> useNativeDocumentHandle<T>(FutureOr<T> Function(int nativeDocumentHandle) task) async => task(0);
}

class _Page implements PdfPage {
  _Page(this.document, this.pageNumber);
  @override
  final _Document document;
  @override
  final int pageNumber;
  Size size = const Size(600, 800);
  @override
  double get width => size.width;
  @override
  double get height => size.height;
  @override
  bool get isLoaded => true;
  @override
  PdfPageRotation get rotation => PdfPageRotation.none;
  @override
  PdfPageRenderCancellationToken createCancellationToken() => _Token();
  @override
  Future<List<PdfLink>> loadLinks({bool compact = false, bool enableAutoLinkDetection = true}) async => const [];
  @override
  Future<List<PdfPageImageObject>> loadImages() async => const [];
  @override
  Future<PdfPageRawText?> loadText() async => null;
  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode = PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) async {
    if (document.hold) {
      final held = Completer<void>();
      document._held.add(held);
      await held.future;
    }
    final w = width!, h = height!;
    final pixels = Uint8List(w * h * 4);
    for (var row = 0; row < h; row++) {
      for (var column = 0; column < w; column++) {
        final index = (row * w + column) * 4;
        // Stripes in both directions make any displacement of the image visible.
        final checker = (((x + column) ~/ 8 + (y + row) ~/ 8) % 2) * 80;
        pixels[index] = 40 + checker;
        pixels[index + 1] = 60 + ((y + row) % 64) * 2;
        pixels[index + 2] = 90 + ((x + column) % 64) * 2;
        pixels[index + 3] = 255;
      }
    }
    return PdfImage.createFromBgraData(pixels, width: w, height: h);
  }
}

class _Token implements PdfPageRenderCancellationToken {
  @override
  bool isCanceled = false;
  @override
  void cancel() => isCanceled = true;
}
