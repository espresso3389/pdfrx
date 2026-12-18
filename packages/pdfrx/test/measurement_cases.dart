part of 'pdf_viewer_visible_render_state_test.dart';

void _measurementCases() {
  _testWidgets('measurement: local PDFium restores an unopened page without loading the book', (tester) async {
    final document = (await tester.runAsync(
      () => PdfDocument.openFile('test/assets/multipage40.pdf', useProgressiveLoading: true),
    ))!;
    expect(document.pages[19].isLoaded, isFalse);
    final boundary = GlobalKey();
    final controller = PdfViewerController();
    final finished = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: boundary,
          child: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            initialPageNumber: 20,
            params: PdfViewerParams(
              backgroundColor: Colors.white,
              pageDropShadow: null,
              behaviorControlParams: const PdfViewerBehaviorControlParams(
                loadPageDimensionsOnDemand: true,
                waitForPageDimensions: true,
              ),
              onDocumentLoadFinished: (_, succeeded) => finished.add(succeeded),
            ),
          ),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => controller.visibleRenderState.value == PdfVisibleRenderState.ready && finished.isNotEmpty,
    );
    expect(finished, [true]);
    expect(controller.pageNumber, 20);
    expect(document.pages[19].isLoaded, isTrue);
    expect(document.pages.last.isLoaded, isFalse);
    final pixels = (await tester.runAsync(() => _capture(boundary)))!;
    expect(pixels.count((r, g, b) => r < 100 && g < 100 && b < 100), greaterThan(100));
    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document);
  });

  _testWidgets('measurement: replacing a waiting document cancels old recovery', (tester) async {
    final first = _SizeDocument();
    final second = _FakeDocument([const Size(432, 648)], sourceName: 'test:replacement');
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(first.viewer(controller, restore: true));
    await _pumpUntil(tester, () => first.requests > 0);
    await _pumpPaintWork(tester);
    first.gate.completeError(StateError('old document'));
    await tester.pump();
    final before = first.requests;
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: first.boundary,
          child: PdfViewer(PdfDocumentRefDirect(second, autoDispose: false), controller: controller),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => second.renderer.calls.isNotEmpty && controller.visibleRenderState.value == PdfVisibleRenderState.ready,
    );
    await tester.pump(const Duration(seconds: 2));
    expect(first.requests, before);
    expect(first.finished, isEmpty);
    await _unmount(tester);
  });

  _testWidgets('measurement: disposing a pending retry leaves no timer', (tester) async {
    final document = _SizeDocument();
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await document.swipe(tester, controller, 1);
    document.gate.completeError(StateError('disposing'));
    await tester.pump();
    await _unmount(tester);
    expect(document.requests, 1);
  });

  _testWidgets('measurement: gesture repaints cannot bypass the retry delay', (tester) async {
    final document = _SizeDocument();
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await document.swipe(tester, controller, 3, failWhileMoving: true);
    await document.expectInk(tester, controller);
    expect(document.requests, 2);
  });

  for (final zoom in [1.0, 3.0]) {
    _testWidgets('measurement: restored page at $zoom waits for real size and paints ink', (tester) async {
      final document = _SizeDocument();
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      await tester.pumpWidget(document.viewer(controller, restore: true));
      await _pumpUntil(tester, () => document.requests > 0 && controller.isReady);
      await controller.setZoom(controller.visibleRect.center, zoom, duration: Duration.zero);
      await _pumpPaintWork(tester);
      expect(controller.pageNumber, 3);
      expect(document.targetRenders, isEmpty);
      expect(document.finished, isEmpty);
      document.gate.complete();
      await document.expectInk(tester, controller);
      expect(document.finished, [true]);
      expect(document.targetRenders.any((call) => call.isPartial), zoom > _previewScale);
    });

    _testWidgets('measurement: swipe at $zoom retries a thrown batch while stationary', (tester) async {
      final document = _SizeDocument();
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      await document.swipe(tester, controller, zoom);
      document.gate.completeError(StateError('once'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);
      expect(document.requests, 1);
      expect(document.targetRenders, isEmpty);
      await document.expectInk(tester, controller);
      expect(document.requests, 2);
      expect(document.finished, [true]);
      expect(document.targetRenders.any((call) => call.isPartial), zoom > _previewScale);
    });
  }

  _testWidgets('measurement: restored page retries a transient startup batch without input', (tester) async {
    final document = _SizeDocument();
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(document.viewer(controller, restore: true));
    await _pumpUntil(tester, () => document.requests > 0);
    await _pumpPaintWork(tester);
    document.gate.completeError(StateError('startup'));
    await document.expectInk(tester, controller);
    expect(document.finished, [true]);
  });

  _testWidgets('measurement: failed startup settles exactly once without an image', (tester) async {
    final document = _SizeDocument()..broken = true;
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(document.viewer(controller, restore: true));
    await _pumpUntil(tester, () => document.requests > 0);
    document.gate.complete();
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);
    expect(document.targetRenders, isEmpty);
    expect(document.finished, [false]);
    await _unmount(tester);
  });

  _testWidgets('measurement: rebuilt reference for the same file still reports failed startup once', (tester) async {
    final document = _SizeDocument()..broken = true;
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final first = PdfDocumentRefDirect(document, autoDispose: false);
    final rebuilt = PdfDocumentRefDirect(document, autoDispose: false);
    expect(rebuilt.key, first.key);
    await tester.pumpWidget(document.viewer(controller, restore: true, documentRef: first));
    await _pumpUntil(tester, () => document.requests > 0);
    await _pumpPaintWork(tester);
    document.gate.complete();
    // The startup batch has failed once and onDocumentLoadFinished is waiting for the initial page.
    await tester.pump(const Duration(milliseconds: 100));
    expect(document.finished, isEmpty);
    await tester.pumpWidget(document.viewer(controller, restore: true, documentRef: rebuilt));
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);
    expect(document.finished, [false]);
    expect(document.finishedRefs.single, same(rebuilt));
    await _unmount(tester);
  });
  for (final restore in [false, true]) {
    _testWidgets('measurement: persistent failure restore=$restore stops and explicit retry restores ink', (
      tester,
    ) async {
      final document = _SizeDocument()..broken = true;
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      if (restore) {
        await tester.pumpWidget(document.viewer(controller, restore: true));
        await _pumpUntil(tester, () => document.requests > 0);
        await _pumpPaintWork(tester);
      } else {
        await document.swipe(tester, controller, 1);
      }
      final firstWave = document.requests;
      document.gate.complete();
      await tester.pump();
      for (final (ms, expectedRetries) in [(200, 0), (100, 1), (800, 1), (300, 2), (3000, 2)]) {
        await tester.pump(Duration(milliseconds: ms));
        await tester.pump();
        expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);
        expect(document.targetRenders, isEmpty);
        expect(document.requests - firstWave, expectedRetries);
      }
      expect(document.finished, [!restore]);
      document.broken = false;
      controller.retryFailedRenderings();
      await document.expectInk(tester, controller);
      expect(document.requests - firstWave, 3);
      expect(document.finished, [!restore]);
    });
  }
}

class _SizeDocument extends _FakeDocument implements PdfPageMetadataLoader {
  _SizeDocument() : super(List.filled(5, const Size(432, 648))) {
    _pages[2] = _FakePage(this, 3, const Size(432, 648), rotation: PdfPageRotation.none, isLoaded: false);
  }

  final _ink = _InkRenderer();
  @override
  _FakeRenderer get renderer => _ink;
  final boundary = GlobalKey();
  final gate = Completer<void>();
  final finished = <bool>[];
  final finishedRefs = <PdfDocumentRef>[];
  int requests = 0;
  bool broken = false;
  Iterable<_RenderCall> get targetRenders => renderer.calls.where((call) => call.pageNumber == 3);

  Widget viewer(PdfViewerController controller, {bool restore = false, PdfDocumentRef? documentRef}) => MaterialApp(
    home: RepaintBoundary(
      key: boundary,
      child: PdfViewer(
        documentRef ?? PdfDocumentRefDirect(this, autoDispose: false),
        controller: controller,
        params: PdfViewerParams(
          calculateInitialPageNumber: (_, _) => restore ? 3 : 1,
          verticalCacheExtent: 0,
          getPageRenderingScale: _fixedPreviewScale,
          onDocumentLoadFinished: (ref, succeeded) {
            finished.add(succeeded);
            finishedRefs.add(ref);
          },
          behaviorControlParams: const PdfViewerBehaviorControlParams(
            loadPageDimensionsOnDemand: true,
            waitForPageDimensions: true,
            pageImageCachingDelay: Duration.zero,
            partialImageLoadingDelay: Duration.zero,
            trailingPageLoadingDelay: Duration.zero,
          ),
        ),
      ),
    ),
  );

  @override
  Future<void> loadPageMetadata({required List<int> pageNumbers}) async {
    requests++;
    if (!gate.isCompleted) await gate.future;
    if (broken) throw StateError('persistent');
    if (_pages[2].isLoaded) return;
    final page = _FakePage(this, 3, const Size(420, 632), rotation: PdfPageRotation.none, isLoaded: true);
    _pages[2] = page;
    _events.add(
      PdfDocumentPageStatusChangedEvent(
        this,
        changes: {3: PdfPageStatusChange.modified(page: page, isContentChanged: false)},
      ),
    );
  }

  Future<void> swipe(
    WidgetTester tester,
    PdfViewerController controller,
    double zoom, {
    bool failWhileMoving = false,
  }) async {
    await tester.pumpWidget(viewer(controller));
    await _pumpUntil(tester, () => finished.isNotEmpty);
    final second = controller.layout.pageLayouts[1];
    final center = Offset(second.center.dx, second.bottom - 310 / zoom);
    await controller.goTo(controller.calcMatrixFor(center, zoom: zoom), duration: Duration.zero);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(requests, 0);
    final finger = await tester.startGesture(const Offset(400, 575));
    for (var i = 0; i < 5; i++) {
      await finger.moveBy(const Offset(0, -100));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(controller.visibleRect.overlaps(controller.layout.pageLayouts[2]), isTrue);
    expect(requests, 1);
    expect(targetRenders, isEmpty);
    if (failWhileMoving) {
      gate.completeError(StateError('during gesture'));
      await tester.pump();
      final before = controller.visibleRect;
      for (var i = 0; i < 4; i++) {
        await finger.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(controller.visibleRect, isNot(before));
      expect(requests, 1);
      expect(targetRenders, isEmpty);
      await finger.up();
      return;
    }
    await tester.pump(const Duration(milliseconds: 150));
    await finger.up();
    await tester.pump(const Duration(seconds: 2));
    await _pumpPaintWork(tester);
    final restingRect = controller.visibleRect;
    await _pumpPaintWork(tester);
    expect(controller.visibleRect, restingRect);
    expect(controller.pageNumber, 3);
    expect(targetRenders, isEmpty);
  }

  Future<void> expectInk(WidgetTester tester, PdfViewerController controller) async {
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(controller.layout.pageLayouts[2].size, const Size(420, 632));
    expect(targetRenders, isNotEmpty);
    for (final call in targetRenders) {
      expect(call.fullWidth, closeTo(420 * (call.isPartial ? controller.currentZoom : _previewScale), 1));
    }
    final pixels = (await tester.runAsync(() => _capture(boundary)))!;
    expect(pixels.at(400, 300).r, greaterThan(230));
    expect(pixels.at(400, 300).g, lessThan(25));
    await _unmount(tester);
  }
}

class _InkRenderer extends _FakeRenderer {
  @override
  Future<PdfImage?> render(_RenderCall call) async {
    calls.add(call);
    call.complete();
    final color = call.pageNumber == 3 ? [0, 0, 255, 255] : [255, 255, 255, 255];
    return PdfImage.createFromBgraData(Uint8List.fromList(color), width: 1, height: 1);
  }
}
