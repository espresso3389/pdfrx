import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx/src/widgets/interactive_viewer.dart' as pdfrx;

final testPdfFile = File('example/viewer/assets/hello.pdf');
final binding = TestWidgetsFlutterBinding.ensureInitialized();

void main() {
  _registerForwardedPanZoomTests();
  // For testing purpose, we should run on the command line
  // and pdfrxInitialize is a better way to initialize the library.
  setUp(() => pdfrxInitialize());
  Pdfrx.createHttpClient = () => MockClient((request) async {
    return http.Response.bytes(await testPdfFile.readAsBytes(), 200);
  });

  testWidgets('discard a deferred resize when the document changes during layout', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final ref = PdfDocumentRefDirect(document, autoDispose: false);
    final controller = PdfViewerController();
    var sizeChanges = 0;
    Widget viewer(double width) => MaterialApp(
      home: Align(
        child: SizedBox(
          width: width,
          height: 400,
          child: PdfViewer(
            ref,
            controller: controller,
            params: PdfViewerParams(onViewSizeChanged: (_, _, _) => sizeChanges++),
          ),
        ),
      ),
    );

    await tester.pumpWidget(viewer(400));
    await _pumpPaintWork(tester);
    expect(controller.isReady, isTrue);
    final initialSizeChanges = sizeChanges;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.resolveListenable().setError(StateError('document changed'));
    });
    await tester.pumpWidget(viewer(300));
    expect(tester.takeException(), isNull);
    expect(controller.isReady, isFalse);
    expect(sizeChanges, initialSizeChanges);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('applies initialPageNumber and initial zoom on the first painted frame (#935)', (tester) async {
    final document = _TestDocument(5);
    addTearDown(document.dispose);
    final ref = PdfDocumentRefDirect(document, autoDispose: false);
    final controller = PdfViewerController();
    final frames = <({double zoom, double coverScale, int? pageNumber, Rect visibleRect})>[];
    var readyCalled = false;
    double? readyZoom;
    int? readyPage;
    var listenerCount = 0;

    void recordFrame(Duration _) {
      if (controller.isReady) {
        frames.add((
          zoom: controller.currentZoom,
          coverScale: controller.coverScale,
          pageNumber: controller.pageNumber,
          visibleRect: controller.visibleRect,
        ));
      }
      WidgetsBinding.instance.addPostFrameCallback(recordFrame);
    }

    WidgetsBinding.instance.addPostFrameCallback(recordFrame);

    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            return Align(
              child: SizedBox(
                width: 800,
                height: 600,
                child: PdfViewer(
                  ref,
                  controller: controller,
                  initialPageNumber: 3,
                  params: PdfViewerParams(
                    onViewerReady: (doc, ctrl) {
                      readyCalled = true;
                      readyZoom = ctrl.currentZoom;
                      readyPage = ctrl.pageNumber;
                    },
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    controller.addListener(() => listenerCount++);
    await tester.pump();
    await _pumpPaintWork(tester);

    expect(tester.takeException(), isNull);
    expect(frames, isNotEmpty);
    final first = frames.first;
    expect(first.coverScale, isNot(closeTo(1.0, 1e-3)));
    expect(first.pageNumber, 3);
    expect(first.zoom, closeTo(first.coverScale, 1e-3));
    expect(first.visibleRect.overlaps(controller.layout.pageLayouts[2]), isTrue);
    expect(first.visibleRect.overlaps(controller.layout.pageLayouts[0]), isFalse);
    expect(readyCalled, isTrue);
    expect(readyPage, 3);
    expect(readyZoom, closeTo(first.coverScale, 1e-3));
    expect(listenerCount, greaterThan(0));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('repaints reuse a pending partial render with the same rectangle and scale', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final control = (document.pages.single as _TestPage).renderControl..block();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(
              enableLowResolutionPagePreview: false,
              partialImageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    final count = control.renderCount;
    expect(count, greaterThan(0));
    for (var i = 0; i < 10; i++) {
      controller.invalidate();
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(control.renderCount, count);
    expect(control.tokens.last.isCanceled, isFalse);
    control.release();
    await _pumpPaintWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('page changes cancel pending partial renders with unchanged geometry', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final page = document.pages.single as _TestPage;
    final control = page.renderControl..block();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(
              enableLowResolutionPagePreview: false,
              partialImageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    final token = control.tokens.last;
    final count = control.renderCount;
    document._events.add(
      PdfDocumentPageStatusChangedEvent(document, changes: {1: PdfPageStatusChange.modified(page: page)}),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(token.isCanceled, isTrue);
    control.release();
    await _pumpPaintWork(tester);
    expect(control.renderCount, greaterThan(count));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('legacy initial fit zoom uses the initial page minimum scale', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    double? requestedZoom;

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: PdfViewerParams(
            scrollPhysics: const BouncingScrollPhysics(),
            layoutStrategy: const SequentialPagesLayout(margin: 10, spacing: 10),
            sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(
              calculateInitialZoom: (document, controller, fitZoom, coverZoom) {
                requestedZoom = fitZoom;
                return fitZoom;
              },
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);

    expect(controller.isReady, isTrue);
    expect(requestedZoom, isNotNull);
    expect(requestedZoom!, lessThan(controller.coverScale));
    expect(controller.currentZoom, moreOrLessEquals(requestedZoom!));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('destination coordinates outside the page are clamped to the page', (tester) async {
    final document = _TestDocument(30);
    addTearDown(document.dispose);
    final controller = PdfViewerController();

    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          child: SizedBox(
            width: 400,
            height: 400,
            child: PdfViewer(PdfDocumentRefDirect(document, autoDispose: false), controller: controller),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(controller.isReady, isTrue);

    const pageNumber = 20;
    final page = document.pages[pageNumber - 1];
    List<double> matrix(PdfDestCommand command, List<double?> params) =>
        controller.calcMatrixForDest(PdfDest(pageNumber, command, params))!.storage.toList();

    expect(matrix(PdfDestCommand.fitR, [-100, -100, -50, -50]).every((v) => v.isFinite), isTrue);
    // `/XYZ 0 10000 0` is a common way of saying "the top of the page": it must not land pages before it
    expect(matrix(PdfDestCommand.xyz, [0, 10000, 0]), matrix(PdfDestCommand.xyz, [0, page.height, 0]));
    expect(matrix(PdfDestCommand.xyz, [-50, 10000, 0]), matrix(PdfDestCommand.xyz, [0, page.height, 0]));
    expect(matrix(PdfDestCommand.fitH, [10000]), matrix(PdfDestCommand.fitH, [page.height]));
    expect(matrix(PdfDestCommand.xyz, [0, -500, 0]), matrix(PdfDestCommand.xyz, [0, 0, 0]));
    expect(
      matrix(PdfDestCommand.fitR, [-10, -10, page.width + 10, page.height + 10]),
      matrix(PdfDestCommand.fitR, [0, 0, page.width, page.height]),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('repaints reuse a pending partial render with the same rectangle and scale', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final control = (document.pages.single as _TestPage).renderControl..block();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(
              enableLowResolutionPagePreview: false,
              partialImageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    final count = control.renderCount;
    expect(count, greaterThan(0));
    for (var i = 0; i < 10; i++) {
      controller.invalidate();
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(control.renderCount, count);
    expect(control.tokens.last.isCanceled, isFalse);
    control.release();
    await _pumpPaintWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  for (final maximumBytes in [0, 1, 8, 1024]) {
    for (final preview in [true, false]) {
      testWidgets('tiny image budget $maximumBytes keeps ${preview ? 'preview' : 'partial'} pixels and settles', (
        tester,
      ) async {
        final document = _TestDocument(1);
        addTearDown(document.dispose);
        final page = document.pages.single as _TestPage;
        page.renderControl.bgra = [255, 0, 0, 255];
        final budget = PdfImageCacheBudget(maximumBytes: maximumBytes);
        addTearDown(budget.dispose);
        final controller = PdfViewerController();
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: boundaryKey,
              child: PdfViewer(
                PdfDocumentRefDirect(document, autoDispose: false),
                controller: controller,
                params: PdfViewerParams(
                  imageCacheBudget: budget,
                  behaviorControlParams: PdfViewerBehaviorControlParams(
                    enableLowResolutionPagePreview: preview,
                    partialImageLoadingDelay: Duration.zero,
                    pageImageCachingDelay: Duration.zero,
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpPaintWork(tester);
        final center = controller.documentToLocal(controller.layout.pageLayouts.single.center);
        expect(await _pixelAt(tester, boundaryKey, center), 0xff0000ff);
        final renders = page.renderControl.renderCount;
        await _pumpPaintWork(tester);
        expect(page.renderControl.renderCount, renders);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
        expect(budget.estimatedBytes, 0);
      });
    }
  }

  for (final preview in [true, false]) {
    testWidgets('dark mode invalidates cached ${preview ? 'preview' : 'partial'} renders', (tester) async {
      final document = _TestDocument(1);
      addTearDown(document.dispose);
      final page = document.pages.single as _TestPage;
      final curve = PdfDarkModeToneCurve((l) => 0.25 + 0.5 * (1 - l));
      for (final (settings, expected) in [
        (null, PdfPageRenderFlags.none),
        (const PdfDarkModeSettings(), PdfPageRenderFlags.darkMode),
        (
          const PdfDarkModeSettings(preserveVectorArtwork: true),
          PdfPageRenderFlags.darkMode | PdfPageRenderFlags.preserveVectorArtwork,
        ),
        (PdfDarkModeSettings(toneCurve: curve), PdfPageRenderFlags.darkMode),
        (PdfDarkModeSettings(toneCurve: PdfDarkModeToneCurve((l) => 0.25 + 0.5 * (1 - l))), null),
        (const PdfDarkModeSettings(excludeImages: false), PdfPageRenderFlags.invertColors),
        (null, PdfPageRenderFlags.none),
      ]) {
        page.renderControl.flags.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: PdfViewer(
              PdfDocumentRefDirect(document, autoDispose: false),
              params: PdfViewerParams(
                darkMode: settings,
                behaviorControlParams: PdfViewerBehaviorControlParams(
                  enableLowResolutionPagePreview: preview,
                  pageImageCachingDelay: Duration.zero,
                  partialImageLoadingDelay: Duration.zero,
                ),
              ),
            ),
          ),
        );
        await _pumpPaintWork(tester);
        if (expected == null) {
          expect(page.renderControl.flags, isEmpty);
          continue;
        }
        expect(page.renderControl.flags, isNotEmpty);
        if (settings?.toneCurve != null) expect(page.renderControl.lastCurve, settings!.toneCurve);
        expect(
          page.renderControl.flags.map(
            (f) =>
                f &
                (PdfPageRenderFlags.darkMode |
                    PdfPageRenderFlags.invertColors |
                    PdfPageRenderFlags.preserveVectorArtwork),
          ),
          everyElement(expected),
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets('page color filter updates ${preview ? 'preview' : 'partial'} pixels without filtering overlays', (
      tester,
    ) async {
      final document = _TestDocument(1);
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      final boundaryKey = GlobalKey();
      final page = document.pages.single as _TestPage;
      page.renderControl.bgra = [255, 0, 0, 255];
      page.renderControl.block();

      Widget viewer(ColorFilter? filter) => MaterialApp(
        home: RepaintBoundary(
          key: boundaryKey,
          child: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            params: PdfViewerParams(
              pageImageColorFilter: filter,
              pagePaintCallbacks: [
                (canvas, rect, page) {
                  canvas.drawRect(
                    Rect.fromCenter(center: rect.center, width: 60, height: 60),
                    Paint()..color = Colors.green,
                  );
                },
              ],
              behaviorControlParams: PdfViewerBehaviorControlParams(
                enableLowResolutionPagePreview: preview,
                pageImageCachingDelay: Duration.zero,
                partialImageLoadingDelay: Duration.zero,
              ),
            ),
          ),
        ),
      );

      const filter = ColorFilter.mode(Colors.red, BlendMode.srcIn);
      await tester.pumpWidget(viewer(filter));
      await _pumpPaintWork(tester);
      expect(controller.isReady, isTrue);
      final center = controller.documentToLocal(controller.layout.pageLayouts.single.center);
      // While the render is blocked, the placeholder must use the same filter.
      expect(await _pixelAt(tester, boundaryKey, center + const Offset(70, 0)), Colors.red.toARGB32());
      page.renderControl.release();
      await _pumpPaintWork(tester);
      expect(page.renderControl.renderCount, greaterThan(0));
      expect(await _pixelAt(tester, boundaryKey, center + const Offset(70, 0)), Colors.red.toARGB32());
      expect(await _pixelAt(tester, boundaryKey, center), Colors.green.toARGB32());

      await tester.pumpWidget(viewer(null));
      await _pumpPaintWork(tester);
      expect(await _pixelAt(tester, boundaryKey, center + const Offset(70, 0)), 0xff0000ff);
      expect(await _pixelAt(tester, boundaryKey, center), Colors.green.toARGB32());
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });
  }

  testWidgets('overlapping custom layouts retain paint order and first-page hit testing', (tester) async {
    final document = _TestDocument(20);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final painted = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: PdfViewerParams(
            layoutStrategy: _FunctionLayout(
              (pages) => PdfPageLayout(
                pageLayouts: [for (final page in pages) Rect.fromLTWH(20.0 - page.pageNumber, 0, 600, 800)],
                documentSize: const Size(620, 800),
              ),
            ),
            pagePaintCallbacks: [(canvas, rect, page) => painted.add(page.pageNumber)],
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(painted.take(20), orderedEquals(List.generate(20, (i) => i + 1)));
    final hit = controller.getPdfPageHitTestResult(const Offset(100, 100), useDocumentLayoutCoordinates: true);
    expect(hit?.page.pageNumber, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('viewers of the same document share extracted page text', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final page = document.pages.single as _TestPage;
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            for (var i = 0; i < 2; i++) Expanded(child: PdfViewer(PdfDocumentRefDirect(document, autoDispose: false))),
          ],
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(page.renderControl.textLoadCount, 1);
    expect(PdfPageTextCache.forDocument(document).length, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('an initially hidden viewer defers page work and resumes at the same page', (tester) async {
    final document = _TestDocument(9);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    Widget viewer(bool visible) => MaterialApp(
      home: PdfViewer(
        PdfDocumentRefDirect(document, autoDispose: false),
        controller: controller,
        initialPageNumber: 5,
        params: PdfViewerParams(isVisible: visible),
      ),
    );
    await tester.pumpWidget(viewer(false));
    await _pumpPaintWork(tester);
    expect(controller.isReady, isTrue);
    expect(document.reloadRequests, isEmpty);
    expect(document.renderOrder, isEmpty);
    expect(document.progressiveLoadingStarted, isFalse);
    await tester.pumpWidget(viewer(true));
    await _pumpPaintWork(tester);
    expect(document.renderOrder, contains(5));
    expect(controller.pageNumber, 5);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('hiding cancels in-flight renders and prevents late text and links from repopulating', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final control = (document.pages.single as _TestPage).renderControl;
    control.block();
    control.textGate = Completer<void>();
    control.linkGate = Completer<void>();
    Widget viewer(bool visible) => MaterialApp(
      home: PdfViewer(
        PdfDocumentRefDirect(document, autoDispose: false),
        params: PdfViewerParams(
          isVisible: visible,
          getPageRenderingScale: _largePreviewScale,
          linkHandlerParams: PdfLinkHandlerParams(onLinkTap: (_) {}),
        ),
      ),
    );
    await tester.pumpWidget(viewer(true));
    await _pumpPaintWork(tester);
    expect(control.renderCount, 1);
    expect(control.textLoadCount, 1);
    expect(control.linkLoadCount, 1);
    await tester.pumpWidget(viewer(false));
    expect(control.tokens.every((token) => token.isCanceled), isTrue);
    control.release();
    control.textGate!.complete();
    control.linkGate!.complete();
    await _pumpPaintWork(tester);
    expect(PdfPageTextCache.forDocument(document).length, 0);
    expect(control.renderCount, 1);
    expect(control.textLoadCount, 1);
    expect(control.linkLoadCount, 1);
    await tester.pumpWidget(viewer(true));
    await _pumpPaintWork(tester);
    expect(control.renderCount, greaterThan(1));
    expect(control.textLoadCount, 2);
    expect(control.linkLoadCount, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('layout strategies are reused across matrix updates and rerun on invalidate', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    var layoutCalls = 0;
    final strategy = _FunctionLayout((_) {
      layoutCalls++;
      return PdfPageLayout(pageLayouts: [const Rect.fromLTWH(0, 0, 600, 800)], documentSize: const Size(800, 800));
    });
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: PdfViewerParams(layoutStrategy: strategy),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(layoutCalls, greaterThan(0));
    final callsBeforeScroll = layoutCalls;
    for (var i = 0; i < 10; i++) {
      controller.value = controller.value.clone()..translateByDouble(0, -1, 0, 1);
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(layoutCalls, callsBeforeScroll, reason: 'pan does not relayout');
    controller.invalidate();
    await tester.pump();
    await tester.pump();
    expect(layoutCalls, callsBeforeScroll + 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('viewers of the same document share extracted page text', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final page = document.pages.single as _TestPage;
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            for (var i = 0; i < 2; i++) Expanded(child: PdfViewer(PdfDocumentRefDirect(document, autoDispose: false))),
          ],
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(page.renderControl.textLoadCount, 1);
    expect(PdfPageTextCache.forDocument(document).length, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('the shared image budget charges pending native work until cancellation completes', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final control = (document.pages.single as _TestPage).renderControl..block();
    final budget = PdfImageCacheBudget(maximumBytes: 12 * 1024 * 1024);
    var externalEvicted = false;
    budget.tryReserve(4 * 1024 * 1024)!.commit(retainedBytes: 4 * 1024 * 1024, onEvict: () => externalEvicted = true);
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: PdfViewerParams(imageCacheBudget: budget, getPageRenderingScale: _largePreviewScale),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(externalEvicted, isTrue);
    expect(budget.pendingBytes, greaterThan(0));
    expect(budget.pendingBytes, lessThanOrEqualTo(budget.maximumBytes));
    expect(budget.retainedBytes, 0);
    final charged = budget.pendingBytes;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(control.tokens.every((token) => token.isCanceled), isTrue);
    expect(budget.pendingBytes, charged);
    control.release();
    await _pumpPaintWork(tester);
    expect(budget.pendingBytes, 0);
    expect(budget.retainedBytes, 0);
  });

  testWidgets('offscreen partial renders cancel while their page remains in the cache extent', (tester) async {
    final document = _TestDocument(3)..loadPagesForTest([1, 2, 3]);
    addTearDown(document.dispose);
    final control = (document.pages.first as _TestPage).renderControl..block();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: const PdfViewerParams(
            verticalCacheExtent: 3,
            behaviorControlParams: PdfViewerBehaviorControlParams(
              enableLowResolutionPagePreview: false,
              partialImageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    try {
      await _pumpPaintWork(tester);
      expect(control.tokens, isNotEmpty);
      await controller.goToPage(pageNumber: 2, duration: Duration.zero);
      await _pumpPaintWork(tester);
      expect(control.tokens.every((token) => token.isCanceled), isTrue);
    } finally {
      control.release();
      await _pumpPaintWork(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    }
  });

  testWidgets('a prefetch that becomes visible retries at high priority without canceling the new render', (
    tester,
  ) async {
    final document = _TestDocument(3)..loadPagesForTest([1, 2, 3]);
    addTearDown(document.dispose);
    final control = (document.pages[1] as _TestPage).renderControl..block();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: PdfViewerParams(verticalCacheExtent: 3, getPageRenderingScale: (_, _, _, _) => 0.5),
        ),
      ),
    );
    var released = false;
    try {
      await _pumpPaintWork(tester);
      expect(control.priorities.first, PdfPageRenderPriority.low);
      await controller.goToPage(pageNumber: 2, duration: Duration.zero);
      await _pumpPaintWork(tester);
      expect(control.tokens.first.isCanceled, isTrue);
      control.release();
      released = true;
      await _pumpPaintWork(tester);
      expect(control.priorities.last, PdfPageRenderPriority.high);
      expect(control.tokens.last.isCanceled, isFalse);
      final renders = control.renderCount;
      await _pumpPaintWork(tester);
      expect(control.renderCount, renders);
      expect(control.tokens.last.isCanceled, isFalse);
    } finally {
      if (!released) control.release();
      await _pumpPaintWork(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    }
  });

  testWidgets('local cache limit does not reduce rendering resolution without a shared budget', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final control = (document.pages.single as _TestPage).renderControl..block();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: const PdfViewerParams(
            maxImageBytesCachedOnMemory: 96 * 1024,
            behaviorControlParams: PdfViewerBehaviorControlParams(
              enableLowResolutionPagePreview: false,
              partialImageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(control.renderSizes, isNotEmpty);
    expect(control.renderSizes.first.width * control.renderSizes.first.height * 12, greaterThan(96 * 1024));
    control.release();
    await _pumpPaintWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('shared budgets preserve each viewer rendering limit', (tester) async {
    const localBytes = 96 * 1024;
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final control = (document.pages.single as _TestPage).renderControl
      ..renderAtRequestedSize = true
      ..block();
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            for (var i = 0; i < 2; i++)
              Expanded(
                child: PdfViewer(
                  PdfDocumentRefDirect(document, autoDispose: false),
                  params: PdfViewerParams(
                    imageCacheBudget: budget,
                    maxImageBytesCachedOnMemory: localBytes,
                    behaviorControlParams: const PdfViewerBehaviorControlParams(
                      enableLowResolutionPagePreview: false,
                      partialImageLoadingDelay: Duration.zero,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    var released = false;
    try {
      await _pumpPaintWork(tester);
      expect(control.tokens.where((token) => !token.isCanceled), hasLength(2));
      var maximumPending = 0;
      var maximumRetained = 0;
      for (var i = 0; i < control.renderSizes.length; i++) {
        final size = control.renderSizes[i];
        // A cropped rectangle can round each edge out by one pixel.
        final limit = localBytes + (size.width + size.height + 1).toInt() * 12;
        expect(size.width * size.height * 12, lessThanOrEqualTo(limit));
        maximumPending += limit;
        if (!control.tokens[i].isCanceled) maximumRetained += limit * 8 ~/ 12;
      }
      expect(budget.pendingBytes, greaterThan(0));
      expect(budget.pendingBytes, lessThanOrEqualTo(maximumPending));
      control.release();
      released = true;
      await _pumpPaintWork(tester);
      expect(budget.pendingBytes, 0);
      expect(budget.retainedBytes, greaterThan(0));
      expect(budget.retainedBytes, lessThanOrEqualTo(maximumRetained));
    } finally {
      if (!released) control.release();
      await _pumpPaintWork(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
      expect(budget.estimatedBytes, 0);
    }
  });

  testWidgets('a neighbor strip does not lower the partial resolution of the page beside it', (tester) async {
    tester.view.physicalSize = const Size(2560, 1440);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _documentRenderingAtRequestedSize(3);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final states = <PdfVisibleRenderState>[];
    void recordState() => states.add(controller.visibleRenderState.value);
    controller.visibleRenderState.addListener(recordState);
    addTearDown(() => controller.visibleRenderState.removeListener(recordState));
    await tester.pumpWidget(MaterialApp(home: _budgetedViewer(document, controller, budget, 48 * 1024 * 1024)));
    await _pumpPaintWork(tester);
    final pages = controller.layout.pageLayouts;
    final viewHeight = controller.viewSize.height / controller.currentZoom;
    // Page 1 alone, page 1 with 2.5% of the viewport showing page 2, then page 2 alone -- all at one zoom.
    for (final top in [
      pages[0].bottom - viewHeight * 1.05,
      pages[1].top - viewHeight * 0.975,
      pages[1].top + viewHeight * 0.05,
    ]) {
      await _scrollViewportTopTo(controller, top);
      await _pumpPaintWork(tester);
      _expectPartialsAtVisibleResolution(document, controller, devicePixelRatio: 2);
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.ready);
      final renders = _renderCount(document);
      await _pumpPaintWork(tester);
      expect(_renderCount(document), renders);
    }
    expect(states, contains(PdfVisibleRenderState.ready));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('visible regions that exceed the rendering limit share it at one scale', (tester) async {
    tester.view.physicalSize = const Size(3840, 2160);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const localBytes = 48 * 1024 * 1024;
    const maxPixels = localBytes ~/ 12;
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _documentRenderingAtRequestedSize(3);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(MaterialApp(home: _budgetedViewer(document, controller, budget, localBytes)));
    await _pumpPaintWork(tester);
    final pages = controller.layout.pageLayouts;
    final viewHeight = controller.viewSize.height / controller.currentZoom;
    for (final top in [pages[0].bottom - viewHeight * 1.05, pages[1].top - viewHeight * 0.975]) {
      await _scrollViewportTopTo(controller, top);
      await _pumpPaintWork(tester);
      final regions = _visibleRegions(controller, devicePixelRatio: 2);
      final requiredPixels = regions.values.fold(0.0, (sum, size) => sum + size.width * size.height);
      expect(requiredPixels, greaterThan(maxPixels));
      _expectPartialsAtVisibleResolution(
        document,
        controller,
        devicePixelRatio: 2,
        factor: math.sqrt(maxPixels / requiredPixels),
      );
      var requestedPixels = 0.0;
      for (final pageNumber in regions.keys) {
        final size = (document.pages[pageNumber - 1] as _TestPage).renderControl.partialSizes.last;
        requestedPixels += size.width * size.height;
      }
      expect(requestedPixels, lessThanOrEqualTo(maxPixels));
      final renders = _renderCount(document);
      await _pumpPaintWork(tester);
      expect(_renderCount(document), renders);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('viewers on a shared budget each render their visible regions within their own limit', (tester) async {
    tester.view.physicalSize = const Size(2560, 1440);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    const localBytes = 24 * 1024 * 1024;
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final documents = [for (var i = 0; i < 2; i++) _documentRenderingAtRequestedSize(3, sourceName: 'test:pane$i')];
    for (final document in documents) {
      addTearDown(document.dispose);
    }
    final controllers = [PdfViewerController(), PdfViewerController()];
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            for (var i = 0; i < 2; i++)
              Expanded(child: _budgetedViewer(documents[i], controllers[i], budget, localBytes)),
          ],
        ),
      ),
    );
    await _pumpPaintWork(tester);
    for (final controller in controllers) {
      final pages = controller.layout.pageLayouts;
      final zoom = controller.currentZoom * 1.5;
      final viewHeight = controller.viewSize.height / zoom;
      await controller.goTo(
        controller.calcMatrixFor(Offset(pages[0].center.dx, pages[1].top - viewHeight * 0.475), zoom: zoom),
        duration: Duration.zero,
      );
    }
    await _pumpPaintWork(tester);
    for (var i = 0; i < 2; i++) {
      final regions = _visibleRegions(controllers[i], devicePixelRatio: 2);
      expect(regions.keys, [1, 2]);
      final requiredPixels = regions.values.fold(0.0, (sum, size) => sum + size.width * size.height);
      expect(requiredPixels, lessThan(localBytes ~/ 12));
      _expectPartialsAtVisibleResolution(documents[i], controllers[i], devicePixelRatio: 2);
    }
    expect(budget.pendingBytes, 0);
    expect(budget.estimatedBytes, lessThanOrEqualTo(budget.maximumBytes));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('stationary RTL book prefetch settles under a shared image budget', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    final document = _TestDocument(14)..loadPagesForTest(List.generate(14, (i) => i + 1));
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    for (final page in pages) {
      page.renderControl.renderAtRequestedSize = true;
    }
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final external = budget.tryReserve(32 * 1024 * 1024)!;
    addTearDown(external.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          initialPageNumber: 8,
          params: PdfViewerParams(
            imageCacheBudget: budget,
            maxImageBytesCachedOnMemory: 48 * 1024 * 1024,
            sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(calculateInitialZoom: (_, _, _, _) => 1),
            verticalCacheExtent: 2,
            horizontalCacheExtent: 0,
            getPageRenderingScale: (_, _, _, _) => 2,
            layoutStrategy: _FunctionLayout(
              (pages) => PdfPageLayout(
                pageLayouts: [
                  for (var i = 0; i < pages.length; i++) Rect.fromLTWH(i.isEven ? 606 : 0, (i ~/ 2) * 816, 600, 800),
                ],
                documentSize: Size(1206, (pages.length / 2).ceil() * 816),
              ),
            ),
            behaviorControlParams: const PdfViewerBehaviorControlParams(
              pageImageCachingDelay: Duration.zero,
              partialImageLoadingDelay: Duration.zero,
              trailingPageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    await controller.goTo(controller.calcMatrixFor(const Offset(603, 2848), zoom: 1), duration: Duration.zero);
    await _pumpPaintWork(tester);
    controller.releaseCachedResources(keepVisible: false);
    await _pumpPaintWork(tester);
    final settled = pages.map((page) => page.renderControl.renderCount).toList();
    expect(pages[6].renderControl.renderCount, greaterThan(0));
    expect(pages[7].renderControl.renderCount, greaterThan(0));
    expect(pages.any((page) => page.renderControl.priorities.contains(PdfPageRenderPriority.low)), isTrue);
    await _pumpPaintWork(tester);
    expect(pages.map((page) => page.renderControl.renderCount), settled);
    expect(budget.pendingBytes, external.bytes);
    expect(budget.estimatedBytes, lessThanOrEqualTo(budget.maximumBytes));

    external.dispose();
    await _pumpPaintWork(tester);
    final afterRelease = pages.map((page) => page.renderControl.renderCount).toList();
    expect(afterRelease.reduce((a, b) => a + b), greaterThan(settled.reduce((a, b) => a + b)));
    await _pumpPaintWork(tester);
    expect(pages.map((page) => page.renderControl.renderCount), afterRelease);

    final beforeNavigation = [for (final page in pages) page.renderControl.priorities.length];
    await controller.goTo(controller.calcMatrixFor(const Offset(603, 4480), zoom: 1), duration: Duration.zero);
    await _pumpPaintWork(tester);
    for (final i in [10, 11]) {
      // A visible page is either already prefetched or rendered at high priority, never at low.
      final rendered = pages[i].renderControl.priorities.skip(beforeNavigation[i]);
      expect(beforeNavigation[i] > 0 || rendered.contains(PdfPageRenderPriority.high), isTrue);
      expect(rendered, isNot(contains(PdfPageRenderPriority.low)));
    }
    final afterNavigation = pages.map((page) => page.renderControl.renderCount).toList();
    await _pumpPaintWork(tester);
    expect(pages.map((page) => page.renderControl.renderCount), afterNavigation);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('prefetch replaces far pages instead of stalling after navigation fills a shared budget', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    final document = _TestDocument(10)..loadPagesForTest(List.generate(10, (i) => i + 1));
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    for (final page in pages) {
      page.renderControl.renderAtRequestedSize = true;
    }
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    var evictions = 0;
    var retained = 0;
    budget.addListener(() {
      if (budget.retainedBytes < retained) evictions++;
      retained = budget.retainedBytes;
    });
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: _sharedBudgetParams(budget),
        ),
      ),
    );
    List<int> counts() => pages.map((page) => page.renderControl.renderCount).toList();
    bool prefetched(int pageNumber) =>
        pages[pageNumber - 1].renderControl.priorities.contains(PdfPageRenderPriority.low);

    await _pumpPaintWork(tester);
    expect(counts().sublist(0, 2), everyElement(greaterThan(0)));
    for (final pageNumber in [4, 5, 6, 7]) {
      await controller.goToPage(pageNumber: pageNumber, duration: Duration.zero);
      await _pumpPaintWork(tester);
      expect(controller.pageNumber, pageNumber);
      expect(prefetched(pageNumber + 1), isTrue, reason: 'page ${pageNumber + 1} is inside the cache extent');
    }
    final settled = counts();
    final settledEvictions = evictions;
    await _pumpPaintWork(tester);
    await _pumpPaintWork(tester);
    expect(counts(), settled);
    expect(evictions, settledEvictions);
    expect(budget.estimatedBytes, lessThanOrEqualTo(budget.maximumBytes));
    await controller.goToPage(pageNumber: 8, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(pages[7].renderControl.renderCount, settled[7], reason: 'the prefetched preview is reused');

    await controller.goToPage(pageNumber: 3, duration: Duration.zero);
    await _pumpPaintWork(tester);
    final afterBackward = counts();
    await _pumpPaintWork(tester);
    expect(counts(), afterBackward);
    await controller.goToPage(pageNumber: 2, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(
      pages[1].renderControl.renderCount,
      afterBackward[1],
      reason: 'the previous page was ready before it showed',
    );
    expect(budget.peakEstimatedBytes, lessThanOrEqualTo(budget.maximumBytes));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('prefetch evicts unused external entries but not images another viewer still needs', (tester) async {
    await binding.setSurfaceSize(const Size(1600, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    _TestDocument loadedDocument(String name) {
      final document = _TestDocument(10, sourceName: name)..loadPagesForTest(List.generate(10, (i) => i + 1));
      addTearDown(document.dispose);
      for (final page in document.pages.cast<_TestPage>()) {
        page.renderControl.renderAtRequestedSize = true;
      }
      return document;
    }

    final first = loadedDocument('test:first');
    final second = loadedDocument('test:second');
    const imageBytes = 1200 * 1600 * 8;
    // Fits both visible pages and one neighbor, but not a full-scale neighbor for each viewer.
    final budget = PdfImageCacheBudget(maximumBytes: imageBytes * 3 + imageBytes * 12 ~/ 8 - 1);
    addTearDown(budget.dispose);
    var externalEvicted = false;
    final external = budget
        .tryReserve(imageBytes * 5 ~/ 2)!
        .commit(retainedBytes: imageBytes * 5 ~/ 2, onEvict: () => externalEvicted = true);
    addTearDown(() => external?.dispose());
    Widget viewers({required bool showSecond}) => MaterialApp(
      home: Row(
        children: [
          Expanded(
            child: PdfViewer(PdfDocumentRefDirect(first, autoDispose: false), params: _sharedBudgetParams(budget)),
          ),
          Expanded(
            child: PdfViewer(
              PdfDocumentRefDirect(second, autoDispose: false),
              params: _sharedBudgetParams(budget, isVisible: showSecond),
            ),
          ),
        ],
      ),
    );
    List<int> counts(PdfDocument document) =>
        document.pages.cast<_TestPage>().map((page) => page.renderControl.renderCount).toList();

    await tester.pumpWidget(viewers(showSecond: false));
    await _pumpPaintWork(tester);
    expect(externalEvicted, isTrue);
    expect(counts(first).sublist(0, 2), [1, 1]);

    await tester.pumpWidget(viewers(showSecond: true));
    await _pumpPaintWork(tester);
    expect(counts(first).sublist(0, 2), [1, 1]);
    final neighbor = (second.pages[1] as _TestPage).renderControl;
    expect(neighbor.previewPriorities, [PdfPageRenderPriority.low]);
    expect(neighbor.previewSizes.single.width, lessThan(1200), reason: 'the first viewer still needs its neighbor');
    final settled = [...counts(first), ...counts(second)];
    await _pumpPaintWork(tester);
    expect([...counts(first), ...counts(second)], settled);
    expect(budget.estimatedBytes, lessThanOrEqualTo(budget.maximumBytes));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a neighbor that cannot fit at half scale waits until the budget has room', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    final document = _documentRenderingAtRequestedSize(10);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    const imageBytes = 1200 * 1600 * 8;
    final budget = PdfImageCacheBudget(maximumBytes: imageBytes * 3);
    addTearDown(budget.dispose);
    final pinned = budget
        .tryReserve(imageBytes * 9 ~/ 5)!
        .commit(retainedBytes: imageBytes * 9 ~/ 5, onEvict: () {}, isPinned: true)!;
    addTearDown(pinned.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(PdfDocumentRefDirect(document, autoDispose: false), params: _sharedBudgetParams(budget)),
      ),
    );
    await _pumpPaintWork(tester);
    expect(pages[0].renderControl.renderCount, 1);
    expect(pages[1].renderControl.renderCount, 0);
    await _pumpPaintWork(tester);
    expect(pages[1].renderControl.renderCount, 0);

    pinned.dispose();
    await _pumpPaintWork(tester);
    expect(pages[1].renderControl.previewSizes, [const Size(1200, 1600)]);
    expect(pages[1].renderControl.previewPriorities, [PdfPageRenderPriority.low]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  for (final devicePixelRatio in [1.0, 1.25, 1.5, 2.0]) {
    testWidgets('reading forward at DPR $devicePixelRatio prefetches each next page before it is shown', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 720) * devicePixelRatio;
      tester.view.devicePixelRatio = devicePixelRatio;
      addTearDown(tester.view.reset);
      final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
      addTearDown(budget.dispose);
      final document = _documentRenderingAtRequestedSize(12);
      addTearDown(document.dispose);
      final pages = document.pages.cast<_TestPage>().toList();
      final controller = PdfViewerController();
      await tester.pumpWidget(MaterialApp(home: _budgetedViewer(document, controller, budget, 48 * 1024 * 1024)));
      await _pumpPaintWork(tester);
      List<int> counts() => pages.map((page) => page.renderControl.renderCount).toList();
      final layouts = controller.layout.pageLayouts;
      final viewHeight = controller.viewSize.height / controller.currentZoom;
      final misses = <int>[];
      var stationaryRenders = 0;
      for (var pageNumber = 2; pageNumber <= 8; pageNumber++) {
        await _scrollViewportTopTo(controller, layouts[pageNumber - 1].bottom - viewHeight - 20);
        await _pumpPaintWork(tester);
        final next = pages[pageNumber].renderControl;
        if (next.previewSizes.isEmpty) misses.add(pageNumber + 1);
        final settled = counts();
        await _pumpPaintWork(tester);
        stationaryRenders += [for (final (i, count) in counts().indexed) count - settled[i]].reduce((a, b) => a + b);
        await _scrollViewportTopTo(controller, layouts[pageNumber].top);
        await _pumpPaintWork(tester);
      }
      expect(misses, isEmpty, reason: 'pages shown before any preview was rendered');
      expect(stationaryRenders, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
      expect(budget.estimatedBytes, 0);
    });
  }

  testWidgets('a zoom change re-renders visible and prefetched previews once and then settles', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _documentRenderingAtRequestedSize(6);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(MaterialApp(home: _budgetedViewer(document, controller, budget, 48 * 1024 * 1024)));
    await _pumpPaintWork(tester);
    final viewHeight = controller.viewSize.height / controller.currentZoom;
    await _scrollViewportTopTo(controller, controller.layout.pageLayouts[0].bottom - viewHeight - 20);
    await _pumpPaintWork(tester);
    expect(pages[1].renderControl.previewSizes.last, const Size(1666, 2222));

    await controller.goTo(controller.calcMatrixFor(const Offset(308, 400), zoom: 1.5), duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(pages[0].renderControl.previewSizes.last, const Size(1200, 1600));
    expect(pages[1].renderControl.previewSizes.last, const Size(1200, 1600));
    expect(pages[1].renderControl.previewPriorities.last, PdfPageRenderPriority.low);
    final settled = pages.map((page) => page.renderControl.renderCount).toList();
    await _pumpPaintWork(tester);
    expect(pages.map((page) => page.renderControl.renderCount), settled);

    final previews = pages[1].renderControl.previewSizes.length;
    await controller.goToPage(pageNumber: 2, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(pages[1].renderControl.previewSizes, hasLength(previews), reason: 'the prefetched preview is reused');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a partial image stops being needed once its page is offscreen', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    final document = _documentRenderingAtRequestedSize(6);
    addTearDown(document.dispose);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: PdfViewerParams(
            imageCacheBudget: budget,
            maxImageBytesCachedOnMemory: 48 * 1024 * 1024,
            sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(calculateInitialZoom: (_, _, _, _) => 1),
            verticalCacheExtent: 1,
            horizontalCacheExtent: 0,
            getPageRenderingScale: (_, _, _, _) => 1,
            behaviorControlParams: const PdfViewerBehaviorControlParams(
              pageImageCachingDelay: Duration.zero,
              partialImageLoadingDelay: Duration.zero,
              trailingPageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    final partial = (document.pages.first as _TestPage).renderControl.partialSizes.single;
    await controller.goToPage(pageNumber: 2, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(controller.visibleRect.overlaps(controller.layout.pageLayouts[0]), isFalse);
    expect(
      budget.reservableBytes(keepNeeded: true) - (budget.maximumBytes - budget.estimatedBytes),
      (partial.width * partial.height * 8).toInt(),
      reason: 'only the offscreen partial may make room for a prefetch',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a neighbor scrolling in does not re-render the preview of the page beside it', (tester) async {
    tester.view.physicalSize = const Size(1280, 720) * 1.25;
    tester.view.devicePixelRatio = 1.25;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _documentRenderingAtRequestedSize(6);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(MaterialApp(home: _budgetedViewer(document, controller, budget, 48 * 1024 * 1024)));
    await _pumpPaintWork(tester);
    final layouts = controller.layout.pageLayouts;
    await _scrollViewportTopTo(controller, layouts[1].top);
    await _pumpPaintWork(tester);
    final previews = [for (final page in pages) page.renderControl.previewSizes.length];
    final partials = [for (final page in pages) page.renderControl.partialSizes.length];
    for (var top = layouts[1].top; top <= layouts[2].top; top += 40) {
      await _scrollViewportTopTo(controller, top);
      await _pumpPaintWork(tester);
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.ready);
    }
    final main = pages[1].renderControl;
    expect(main.previewPriorities.skip(previews[1]), isNot(contains(PdfPageRenderPriority.high)));
    expect(main.previewSizes.skip(previews[1]), everyElement(const Size(1666, 2222)));
    final next = pages[2].renderControl;
    expect(
      next.previewPriorities.skip(previews[2]).first,
      PdfPageRenderPriority.low,
      reason: 'prefetched before it shows',
    );
    expect(next.previewSizes.skip(previews[2]), hasLength(lessThanOrEqualTo(2)));
    // At least as sharp as the screen, so neither a re-render nor a partial is needed.
    expect(next.previewSizes.last.width / 600, greaterThanOrEqualTo(controller.currentZoom * 1.25));
    expect([for (final page in pages) page.renderControl.partialSizes.length], partials);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('jumping to the next page keeps the previous page instead of rendering it again', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(MaterialApp(home: _scannedBookViewer(document, controller, budget)));
    await _pumpFrames(tester);
    for (var pageNumber = 4; pageNumber <= 8; pageNumber++) {
      await _goToPageTop(controller, pageNumber);
      await _pumpFrames(tester);
      final settled = [for (final page in pages) page.renderControl.renderCount];
      await _pumpFrames(tester);
      expect([for (final page in pages) page.renderControl.renderCount], settled);
    }
    for (var pageNumber = 3; pageNumber <= 8; pageNumber++) {
      expect(
        pages[pageNumber - 1].renderControl.previewSizes,
        hasLength(1),
        reason: 'page $pageNumber was rendered once and kept while it stayed in the cache extent',
      );
    }
    expect(budget.peakEstimatedBytes, lessThanOrEqualTo(budget.maximumBytes));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('both neighbors inside the cache extent get a preview after a jump', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2)),
    );
    await _pumpFrames(tester);
    for (final pageNumber in [8, 5, 10, 2]) {
      final before = [for (final page in pages) page.renderControl.previewSizes.length];
      await _goToPageTop(controller, pageNumber);
      await _pumpFrames(tester);
      for (final neighbor in [pageNumber - 1, pageNumber + 1]) {
        expect(
          pages[neighbor - 1].renderControl.previewSizes.length,
          greaterThan(before[neighbor - 1]),
          reason: 'page $neighbor beside page $pageNumber',
        );
      }
    }
    expect(budget.peakEstimatedBytes, lessThanOrEqualTo(budget.maximumBytes));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('prefetch serves the page ahead of the reader before the page behind', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2)),
    );
    await _pumpFrames(tester);
    for (final (from, to, ahead, behind) in [(3, 8, 9, 7), (8, 5, 4, 6)]) {
      expect(controller.pageNumber, from);
      document.renderOrder.clear();
      await _goToPageTop(controller, to);
      await _pumpFrames(tester);
      final order = document.renderOrder.where((pageNumber) => pageNumber == ahead || pageNumber == behind).toList();
      expect(
        order.first,
        ahead,
        reason: 'moving from $from to $to, page $ahead is next; order ${document.renderOrder}',
      );
      expect(order, contains(behind));
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a jump renders the target page before neighbors that show only a sliver', (tester) async {
    tester.view.physicalSize = const Size(1400, 900) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(24);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(MaterialApp(home: _scannedBookViewer(document, controller, budget)));
    await _pumpFrames(tester);
    // Fit the whole page: around the shortest pages, the pages above and below show a sliver.
    final page = controller.layout.pageLayouts[2];
    final zoom = math.min(
      controller.viewSize.width / (page.width + 16),
      controller.viewSize.height / (page.height + 16),
    );
    await controller.goTo(controller.calcMatrixFor(page.center, zoom: zoom), duration: Duration.zero);
    await _pumpFrames(tester);
    for (final target in [12, 20]) {
      document.renderOrder.clear();
      await controller.goToPage(pageNumber: target, anchor: PdfPageAnchor.top, duration: Duration.zero);
      final layouts = controller.layout.pageLayouts;
      expect(
        layouts[target].overlaps(controller.visibleRect) || layouts[target - 2].overlaps(controller.visibleRect),
        isTrue,
        reason: 'a neighbor of page $target is partly visible',
      );
      await _pumpFrames(tester);
      expect(document.renderOrder.first, target, reason: 'jumping to $target; order ${document.renderOrder}');
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('an image evicted while paint updates its pins is not iterated over', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _documentRenderingAtRequestedSize(6);
    addTearDown(document.dispose);
    // Smaller than one preview, so every visible image is kept over budget and trimmed once hidden.
    final budget = PdfImageCacheBudget(maximumBytes: 1024 * 1024);
    addTearDown(budget.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: _sharedBudgetParams(budget),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(budget.retainedBytes, greaterThan(budget.maximumBytes));
    await controller.goToPage(pageNumber: 4, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a slow prefetch does not hold back the visible page', (tester) async {
    tester.view.physicalSize = const Size(1400, 900) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    for (final page in pages) {
      page.renderControl.renderDuration = const Duration(milliseconds: 60);
    }
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: _scannedBookViewer(
          document,
          controller,
          budget,
          verticalCacheExtent: 2,
          behaviorControlParams: const PdfViewerBehaviorControlParams(
            partialImageLoadingDelay: Duration(milliseconds: 50),
          ),
        ),
      ),
    );
    await _pumpFrames(tester);
    final slow = pages[8].renderControl..block();
    var released = false;
    try {
      await _goToPageTop(controller, 8);
      await _pumpFrames(tester, frames: 12);
      expect(slow.started, isTrue, reason: 'page 9 is being prefetched');
      expect(pages[7].renderControl.partialsDone, 1, reason: 'the visible partial does not wait for the prefetch');

      await _goToPageTop(controller, 10);
      await _pumpFrames(tester, frames: 12);
      expect(pages[9].renderControl.previewsDone, 1, reason: 'the visible preview does not wait for the prefetch');
      slow.release();
      released = true;
      await _pumpFrames(tester);
      expect(budget.estimatedBytes, lessThanOrEqualTo(budget.maximumBytes));
    } finally {
      if (!released) slow.release();
    }
    await _pumpFrames(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('the budget takes the needed image behind the reader before the one ahead', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2)),
    );
    await _pumpFrames(tester);
    // Page 8 is prefetched before page 7's other neighbor, so it is the older entry.
    await _goToPageTop(controller, 7);
    await _pumpFrames(tester);
    expect(pages[5].renderControl.previewsDone, greaterThan(0));
    expect(pages[7].renderControl.previewsDone, greaterThan(0));
    final previews = [for (final page in pages) page.renderControl.previewSizes.length];
    budget.tryReserve(budget.maximumBytes - budget.estimatedBytes + 1)!.dispose();
    await _pumpFrames(tester);
    expect(pages[7].renderControl.previewSizes, hasLength(previews[7]), reason: 'page 8 is ahead of the reader');
    expect(
      pages[5].renderControl.previewSizes,
      hasLength(previews[5] + 1),
      reason: 'page 6 was evicted and prefetched again',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a shrunk neighbor counts the preview it replaces as room', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2)),
    );
    await _pumpFrames(tester);
    await _goToPageTop(controller, 1);
    await _pumpFrames(tester);
    final p1 = pages[0].renderControl.previewSizes.last;
    final full = (p1.width * p1.height * 12).toInt();
    PdfImageCacheEntry pin(int bytes) =>
        budget.tryReserve(bytes, allowOverBudget: true)!.commit(retainedBytes: bytes, isPinned: true, onEvict: () {})!;
    final e1 = pin(budget.maximumBytes - (p1.width * p1.height * 8).toInt() - (full * 1.21).toInt());
    final e2 = pin((full * 0.61).toInt());
    controller.releaseCachedImages(keepVisible: true);
    await _pumpFrames(tester);
    final neighbor = pages[1].renderControl;
    final shrunk = neighbor.previewSizes.last;
    expect(shrunk.width, lessThan(p1.width * 0.8), reason: 'setup: page 2 is shrunk');

    // A full preview fits only if the shrunk one it replaces is counted as room.
    e2.dispose();
    final own = (shrunk.width * shrunk.height * 8).toInt();
    final e3 = pin(budget.reservableBytes(keepNeeded: true) - (full - own + full ~/ 50));
    await _pumpFrames(tester);
    expect(neighbor.previewSizes.last.width, closeTo(p1.width, 2));
    final settled = [for (final page in pages) page.renderControl.renderCount];
    await _pumpFrames(tester);
    expect([for (final page in pages) page.renderControl.renderCount], settled);
    e3.dispose();
    e1.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a shrunk prefetch is upgraded partway when room for a clearly sharper one frees', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2)),
    );
    await _pumpFrames(tester);
    await _goToPageTop(controller, 1);
    await _pumpFrames(tester);
    final p1 = pages[0].renderControl.previewSizes.last;
    final full = (p1.width * p1.height * 12).toInt();
    PdfImageCacheEntry pin(int bytes) =>
        budget.tryReserve(bytes, allowOverBudget: true)!.commit(retainedBytes: bytes, isPinned: true, onEvict: () {})!;
    final e1 = pin(budget.maximumBytes - (p1.width * p1.height * 8).toInt() - (full * 1.21).toInt());
    final e2 = pin((full * 0.61).toInt());
    controller.releaseCachedImages(keepVisible: true);
    await _pumpFrames(tester);
    final neighbor = pages[1].renderControl;
    final shrunk = neighbor.previewSizes.last.width;
    expect(shrunk, lessThan(p1.width * 0.8), reason: 'setup: page 2 is shrunk');
    e2.dispose();
    await _pumpFrames(tester);
    expect(neighbor.previewSizes.last.width, greaterThan(shrunk * 1.1));
    final settled = [for (final page in pages) page.renderControl.renderCount];
    await _pumpFrames(tester);
    expect([for (final page in pages) page.renderControl.renderCount], settled);
    e1.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('freed room goes to the page ahead even when the page behind has no preview yet', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2)),
    );
    await _pumpFrames(tester);
    final full = pages[2].renderControl.previewSizes.last;
    final hold =
        budget.maximumBytes - (full.width * full.height * 8).toInt() - (full.width * full.height * 12 * 0.6).toInt();
    final pinned = budget
        .tryReserve(hold, allowOverBudget: true)!
        .commit(retainedBytes: hold, isPinned: true, onEvict: () {})!;
    await _goToPageTop(controller, 6);
    await _pumpFrames(tester);
    final ahead = pages[6].renderControl;
    expect(ahead.previewSizes.single.width, lessThan(full.width * 0.9), reason: 'setup: page 7 got a shrunk prefetch');
    expect(pages[4].renderControl.previewSizes, isEmpty, reason: 'setup: page 5 behind has no preview');
    pinned.dispose();
    await _pumpFrames(tester);
    expect(ahead.previewSizes.last.width, greaterThan(full.width * 0.98), reason: 'page 7 is ahead of the reader');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('a slow prefetch in another viewer does not hold back the visible page', (tester) async {
    tester.view.physicalSize = const Size(1400, 900) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final first = _scannedDocument(12);
    final second = _scannedDocument(12, sourceName: 'test:scan2');
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final firstPages = first.pages.cast<_TestPage>().toList();
    final secondPages = second.pages.cast<_TestPage>().toList();
    for (final page in [...firstPages, ...secondPages]) {
      page.renderControl.renderDuration = const Duration(milliseconds: 60);
    }
    final firstController = PdfViewerController();
    final secondController = PdfViewerController();
    const params = PdfViewerBehaviorControlParams(partialImageLoadingDelay: Duration(milliseconds: 50));
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            Expanded(
              child: _scannedBookViewer(
                first,
                firstController,
                budget,
                verticalCacheExtent: 2,
                behaviorControlParams: params,
              ),
            ),
            Expanded(
              child: _scannedBookViewer(
                second,
                secondController,
                budget,
                verticalCacheExtent: 2,
                behaviorControlParams: params,
              ),
            ),
          ],
        ),
      ),
    );
    await _pumpFrames(tester);
    final slow = firstPages[8].renderControl..block();
    var released = false;
    try {
      await _goToPageTop(firstController, 8);
      await _pumpFrames(tester, frames: 12);
      expect(slow.started, isTrue, reason: 'the first viewer is prefetching page 9');
      expect(budget.speculativePendingBytes, greaterThan(0));
      await _goToPageTop(secondController, 10);
      await _pumpFrames(tester, frames: 12);
      expect(secondPages[9].renderControl.previewsDone, 1, reason: 'the second viewer showed its page');
      slow.release();
      released = true;
    } finally {
      if (!released) slow.release();
    }
    await _pumpFrames(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    expect(budget.estimatedBytes, 0);
    expect(budget.speculativePendingBytes, 0);
  });

  testWidgets('a prefetch left on a replaced budget does not let visible work overshoot the new one', (tester) async {
    tester.view.physicalSize = const Size(1400, 900) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final first = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(first.dispose);
    final second = PdfImageCacheBudget(maximumBytes: 8 * 1024 * 1024);
    addTearDown(second.dispose);
    final document = _scannedDocument(12);
    addTearDown(document.dispose);
    final pages = document.pages.cast<_TestPage>().toList();
    final controller = PdfViewerController();
    Widget viewer(PdfImageCacheBudget budget) =>
        MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2));
    await tester.pumpWidget(viewer(first));
    await _pumpFrames(tester);
    final slow = pages[8].renderControl..block();
    try {
      await _goToPageTop(controller, 8);
      await _pumpFrames(tester, frames: 12);
      expect(slow.started, isTrue);
      final visibleElsewhere = second.tryReserve(4 * 1024 * 1024)!;
      await tester.pumpWidget(viewer(second));
      await _pumpFrames(tester, frames: 12);
      expect(second.peakEstimatedBytes, lessThanOrEqualTo(second.maximumBytes));
      visibleElsewhere.dispose();
    } finally {
      slow.release();
    }
    await _pumpFrames(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    expect(first.estimatedBytes, 0);
    expect(second.estimatedBytes, 0);
  });

  testWidgets('zooming or a tiny correction does not turn the reading direction around', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final document = _scannedDocument(14);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: _scannedBookViewer(document, controller, budget, verticalCacheExtent: 2)),
    );
    await _pumpFrames(tester);
    await _goToPageTop(controller, 8);
    await _pumpFrames(tester);

    // Zoom out around a point above the center: the view moves up, but the reader did not.
    final visible = controller.visibleRect;
    document.renderOrder.clear();
    await controller.goTo(
      controller.calcMatrixFor(visible.center - Offset(0, visible.height * 0.3), zoom: controller.currentZoom * 0.8),
      duration: Duration.zero,
    );
    await _pumpFrames(tester);
    final afterZoom = document.renderOrder.where((pageNumber) => pageNumber == 6 || pageNumber == 9).toList();
    expect(afterZoom.first, 9, reason: 'order ${document.renderOrder}');

    // A one-unit step back after moving forward keeps the forward direction.
    final zoom = controller.currentZoom;
    final top = controller.layout.pageLayouts[10].top - 4;
    final center = Offset(controller.documentSize.width / 2, top + controller.viewSize.height / zoom / 2);
    await controller.goTo(controller.calcMatrixFor(center + const Offset(0, 1), zoom: zoom), duration: Duration.zero);
    await tester.pump();
    document.renderOrder.clear();
    await controller.goTo(controller.calcMatrixFor(center, zoom: zoom), duration: Duration.zero);
    await _pumpFrames(tester);
    final afterStep = document.renderOrder.where((pageNumber) => pageNumber == 10 || pageNumber == 12).toList();
    expect(afterStep.first, 12, reason: 'order ${document.renderOrder}');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('two panes on one budget render each page once while one pane scrolls', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final budget = PdfImageCacheBudget(maximumBytes: 96 * 1024 * 1024);
    addTearDown(budget.dispose);
    final scrolling = _scannedDocument(70, sourceName: 'test:scrolling', width: 623, height: 838);
    final still = _scannedDocument(70, sourceName: 'test:still', width: 623, height: 838);
    addTearDown(scrolling.dispose);
    addTearDown(still.dispose);
    for (final page in [...scrolling.pages, ...still.pages].cast<_TestPage>()) {
      page.renderControl.renderDuration = const Duration(milliseconds: 50);
    }
    final controller = PdfViewerController();
    final stillController = PdfViewerController();
    // Power-of-two previews of these pages need up to 4x the screen's pixels, so both panes cannot keep them all.
    await tester.pumpWidget(
      MaterialApp(
        home: Row(
          children: [
            Expanded(
              child: _scannedBookViewer(scrolling, controller, budget, maxImageBytesCachedOnMemory: 24 * 1024 * 1024),
            ),
            Expanded(
              child: _scannedBookViewer(
                still,
                stillController,
                budget,
                initialPageNumber: 60,
                maxImageBytesCachedOnMemory: 24 * 1024 * 1024,
              ),
            ),
          ],
        ),
      ),
    );
    Future<void> frames(int count) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
      }
    }

    await frames(60);
    await _goToPageTop(stillController, 60);
    await _goToPageTop(controller, 3);
    await frames(60);
    List<int> counts(_TestDocument document) => [
      for (final page in document.pages.cast<_TestPage>()) page.renderControl.previewSizes.length,
    ];
    final scrollingBefore = counts(scrolling);
    final stillBefore = counts(still);
    final zoom = controller.currentZoom;
    var blankFrames = 0;
    for (var step = 0; step < 8; step++) {
      final from = controller.layout.pageLayouts[2 + step].top - 4;
      final to = controller.layout.pageLayouts[3 + step].top - 4;
      for (var f = 1; f <= 18; f++) {
        final top = from + (to - from) * f / 18;
        final center = Offset(controller.documentSize.width / 2, top + controller.viewSize.height / zoom / 2);
        await controller.goTo(controller.calcMatrixFor(center, zoom: zoom), duration: Duration.zero);
        await frames(1);
        for (final (i, rect) in controller.layout.pageLayouts.indexed) {
          final shown = (scrolling.pages[i] as _TestPage).renderControl.previewsDone > 0;
          if (rect.overlaps(controller.visibleRect) && !shown) blankFrames++;
        }
      }
      await frames(62);
    }
    final scrollingRenders = [for (final (i, n) in counts(scrolling).indexed) n - scrollingBefore[i]];
    final stillRenders = [for (final (i, n) in counts(still).indexed) n - stillBefore[i]];
    expect(
      scrollingRenders,
      everyElement(lessThanOrEqualTo(1)),
      reason: 'scrolling pane ${scrollingRenders.sublist(0, 14)}',
    );
    expect(stillRenders, everyElement(0), reason: 'still pane ${stillRenders.sublist(57, 63)}');
    expect(blankFrames, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 200));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('viewer retries when an external image reservation releases capacity', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final budget = PdfImageCacheBudget(maximumBytes: 100 * 1024 * 1024);
    final external = budget.tryReserve(budget.maximumBytes)!;
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: PdfViewerParams(imageCacheBudget: budget, getPageRenderingScale: _largePreviewScale),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(document.renderOrder, isEmpty);
    external.dispose();
    await _pumpPaintWork(tester);
    expect(document.renderOrder, isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.pendingBytes, 0);
    expect(budget.retainedBytes, 0);
  });

  testWidgets('partial images evicted before adoption are not inserted into the viewer cache', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final budget = PdfImageCacheBudget(maximumBytes: 100 * 1024 * 1024);
    var evictions = 0;
    budget.addListener(() {
      if (budget.retainedBytes > 0 && evictions == 0) {
        evictions++;
        budget.clear(keepPinned: false);
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: PdfViewerParams(
            imageCacheBudget: budget,
            behaviorControlParams: const PdfViewerBehaviorControlParams(
              enableLowResolutionPagePreview: false,
              partialImageLoadingDelay: Duration.zero,
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(evictions, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
    expect(budget.estimatedBytes, 0);
  });

  testWidgets('viewer forwards prefetches to the engine without a local FIFO render lock', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(3).._loadPages([1, 2, 3]);
    addTearDown(document.dispose);
    final blocked = (document.pages[1] as _TestPage).renderControl..block();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: PdfViewerParams(verticalCacheExtent: 3, getPageRenderingScale: (_, _, _, _) => 2),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(blocked.started, isTrue);
    expect(document.renderOrder, contains(3));
    expect((document.pages.first as _TestPage).renderControl.priorities.first, PdfPageRenderPriority.high);
    expect(blocked.priorities.first, PdfPageRenderPriority.low);
    blocked.release();
    await _pumpPaintWork(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('an initially hidden viewer defers page work and resumes at the same page', (tester) async {
    final document = _TestDocument(9);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    Widget viewer(bool visible) => MaterialApp(
      home: PdfViewer(
        PdfDocumentRefDirect(document, autoDispose: false),
        controller: controller,
        initialPageNumber: 5,
        params: PdfViewerParams(isVisible: visible),
      ),
    );
    await tester.pumpWidget(viewer(false));
    await _pumpPaintWork(tester);
    expect(controller.isReady, isTrue);
    expect(document.reloadRequests, isEmpty);
    expect(document.renderOrder, isEmpty);
    expect(document.progressiveLoadingStarted, isFalse);
    await tester.pumpWidget(viewer(true));
    await _pumpPaintWork(tester);
    expect(document.renderOrder, contains(5));
    expect(controller.pageNumber, 5);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('hiding cancels in-flight renders and prevents late text and links from repopulating', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final control = (document.pages.single as _TestPage).renderControl;
    control.block();
    control.textGate = Completer<void>();
    control.linkGate = Completer<void>();
    Widget viewer(bool visible) => MaterialApp(
      home: PdfViewer(
        PdfDocumentRefDirect(document, autoDispose: false),
        params: PdfViewerParams(
          isVisible: visible,
          getPageRenderingScale: _largePreviewScale,
          linkHandlerParams: PdfLinkHandlerParams(onLinkTap: (_) {}),
        ),
      ),
    );
    await tester.pumpWidget(viewer(true));
    await _pumpPaintWork(tester);
    expect(control.renderCount, 1);
    expect(control.textLoadCount, 1);
    expect(control.linkLoadCount, 1);
    await tester.pumpWidget(viewer(false));
    expect(control.tokens.every((token) => token.isCanceled), isTrue);
    control.release();
    control.textGate!.complete();
    control.linkGate!.complete();
    await _pumpPaintWork(tester);
    expect(PdfPageTextCache.forDocument(document).length, 0);
    expect(control.renderCount, 1);
    expect(control.textLoadCount, 1);
    expect(control.linkLoadCount, 1);
    await tester.pumpWidget(viewer(true));
    await _pumpPaintWork(tester);
    expect(control.renderCount, greaterThan(1));
    expect(control.textLoadCount, 2);
    expect(control.linkLoadCount, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('link hover color changes on entry, between links, and on exit', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final page = document.pages.single as _TestPage;
    page.links = [
      PdfLink(const [PdfRect(100, 700, 200, 600)], url: Uri.parse('https://example.com/a')),
      PdfLink(const [PdfRect(300, 700, 400, 600)], url: Uri.parse('https://example.com/b')),
    ];
    final controller = PdfViewerController();
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: boundaryKey,
          child: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            params: PdfViewerParams(
              linkHandlerParams: PdfLinkHandlerParams(
                onLinkTap: (_) {},
                linkColor: Colors.transparent,
                linkHoverColor: Colors.red,
              ),
            ),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    final pageRect = controller.layout.pageLayouts.single;
    final positions = page.links
        .map(
          (link) =>
              controller.documentToLocal(link.rects.single.toRectInDocument(page: page, pageRect: pageRect).center),
        )
        .toList();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    expect(await _pixelAt(tester, boundaryKey, positions[0]), Colors.white.toARGB32());
    await mouse.moveTo(positions[0]);
    await _pumpPaintWork(tester);
    expect(await _pixelAt(tester, boundaryKey, positions[0]), Colors.red.toARGB32());
    await mouse.moveTo(positions[1]);
    await _pumpPaintWork(tester);
    expect(await _pixelAt(tester, boundaryKey, positions[0]), Colors.white.toARGB32());
    expect(await _pixelAt(tester, boundaryKey, positions[1]), Colors.red.toARGB32());
    await mouse.moveTo(const Offset(-10, -10));
    await _pumpPaintWork(tester);
    expect(await _pixelAt(tester, boundaryKey, positions[1]), Colors.white.toARGB32());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('public pinch and inertia settings reach the viewer and update together', (tester) async {
    final document = _TestDocument(1);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    for (final (sensitivity, excursion) in [(0.5, 0.25), (1.5, 0.1)]) {
      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            params: PdfViewerParams(scaleGestureSensitivity: sensitivity, scaleInertiaMaxExcursion: excursion),
          ),
        ),
      );
      await _pumpPaintWork(tester);
      expect(controller.isReady, isTrue);
      final viewer = tester.widget<pdfrx.InteractiveViewer>(find.byType(pdfrx.InteractiveViewer));
      expect(viewer.scaleGestureSensitivity, sensitivity);
      expect(viewer.scaleInertiaMaxExcursion, excursion);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('PdfViewer.uri', (tester) async {
    await binding.setSurfaceSize(Size(1080, 1920));
    addTearDown(() => binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        // FIXME: Just a workaround for "A RenderFlex overflowed..."
        home: SingleChildScrollView(child: PdfViewer.uri(Uri.parse('https://example.com/hello.pdf'))),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.byType(PdfViewer), findsOneWidget);
  });

  testWidgets('zero-height constraints before layout initialization do not crash', (tester) async {
    await binding.setSurfaceSize(Size(500, 1000));
    addTearDown(() => binding.setSurfaceSize(null));
    final controller = PdfViewerController();
    final document = await tester.runAsync(
      () async => PdfDocument.openData(
        await testPdfFile.readAsBytes(),
        sourceName: 'zero-height-layout-test.pdf',
        useProgressiveLoading: false,
      ),
    );
    addTearDown(() => document?.dispose());

    Widget buildViewer(double height) {
      return MaterialApp(
        home: SizedBox(
          width: 500,
          height: height,
          child: PdfViewer(
            PdfDocumentRefDirect(document!, autoDispose: false),
            controller: controller,
            params: const PdfViewerParams(
              behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildViewer(0));
    await tester.pump();

    expect(tester.takeException(), isNull);

    await tester.pumpWidget(buildViewer(800));

    for (var i = 0; i < 20 && !controller.isReady; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(tester.takeException(), isNull);
    expect(controller.isReady, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document!);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('initial page and neighbors load before trailing pages', (tester) async {
    await binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(9);
    addTearDown(document.dispose);
    expect(document.pages.where((page) => page.isLoaded).map((page) => page.pageNumber), [1]);

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          initialPageNumber: 8,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration(seconds: 2)),
          ),
        ),
      ),
    );

    for (var i = 0; i < 50 && !document.pages[7].isLoaded; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(document.pages.where((page) => page.isLoaded).map((page) => page.pageNumber), [1, 7, 8, 9]);
    expect(document.reloadRequests, [
      [7, 8, 9],
    ]);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('calculated initial page and neighbors load first', (tester) async {
    await binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(9);
    addTearDown(document.dispose);
    var calculationCount = 0;
    var controllerWasReady = false;
    var loadFinishedCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          initialPageNumber: 1,
          params: PdfViewerParams(
            calculateInitialPageNumber: (_, controller) {
              calculationCount++;
              controllerWasReady =
                  controller.layout.pageLayouts.length == 9 &&
                  controller.viewSize == const Size(800, 1200) &&
                  controller.documentSize == controller.layout.documentSize &&
                  controller.coverScale.isFinite &&
                  controller.minScale.isFinite &&
                  controller.maxScale.isFinite;
              return 8;
            },
            onDocumentLoadFinished: (_, succeeded) {
              if (succeeded) loadFinishedCount++;
            },
            behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration(seconds: 2)),
          ),
        ),
      ),
    );

    for (var i = 0; i < 50 && !document.pages[7].isLoaded; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(document.pages.where((page) => page.isLoaded).map((page) => page.pageNumber), [1, 7, 8, 9]);
    expect(document.reloadRequests, [
      [7, 8, 9],
    ]);
    expect(calculationCount, 1);
    expect(controllerWasReady, isTrue);

    await tester.pump(const Duration(seconds: 2));
    for (var i = 0; i < 20 && loadFinishedCount == 0; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(loadFinishedCount, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('replayed completion waits for calculated initial page image', (tester) async {
    await binding.setSurfaceSize(const Size(800, 1200));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(9, replayedEvents: const [_TestDocumentEvent.loadComplete]);
    addTearDown(document.dispose);
    final renderControl = (document.pages[7] as _TestPage).renderControl..block();
    var loadFinished = false;

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: PdfViewerParams(
            calculateInitialPageNumber: (_, _) => 8,
            onDocumentLoadFinished: (_, succeeded) => loadFinished = succeeded,
            behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration(seconds: 2)),
          ),
        ),
      ),
    );

    for (var i = 0; i < 30 && !renderControl.started; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(renderControl.started, isTrue);
    expect(loadFinished, isFalse);

    renderControl.release();
    for (var i = 0; i < 30 && !loadFinished; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(loadFinished, isTrue);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('completed pages notify once without a replayed completion event', (tester) async {
    final document = _TestDocument(
      3,
      replayedEvents: const [_TestDocumentEvent.missingFonts],
      emitCompletionOnProgressive: false,
    );
    addTearDown(document.dispose);
    var loadFinishedCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: PdfViewerParams(
            onDocumentLoadFinished: (_, succeeded) {
              if (succeeded) loadFinishedCount++;
            },
            behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );

    for (var i = 0; i < 30 && loadFinishedCount == 0; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    await tester.pump(const Duration(milliseconds: 100));

    expect(document.progressiveLoadingStarted, isTrue);
    expect(loadFinishedCount, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('font manager preparation is deferred until missing fonts are reported', (tester) async {
    final document = _TestDocument(1);
    final fontManager = _TestFontManager();
    addTearDown(document.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          fontManager: fontManager,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(fontManager.prepareCount, 0);

    document.reportMissingFonts();
    await tester.pump(const Duration(milliseconds: 100));
    expect(fontManager.prepareCount, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  for (final mode in ['page', 'rect', 'destination']) {
    testWidgets('superseded $mode navigation settles without reporting its old page', (tester) async {
      final document = _TestDocument(10);
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      final reported = <int?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            params: PdfViewerParams(onPageChanged: reported.add),
          ),
        ),
      );
      await _pumpPaintWork(tester);
      const duration = Duration(milliseconds: 500);
      bool? destinationCompleted;
      final first = switch (mode) {
        'page' => controller.goToPage(pageNumber: 8, duration: duration),
        'rect' => controller.goToRectInsidePage(pageNumber: 8, rect: const PdfRect(0, 100, 100, 0), duration: duration),
        _ =>
          controller
              .goToDest(const PdfDest(8, PdfDestCommand.fit, null), duration: duration)
              .then<void>((ok) => destinationCompleted = ok),
      };
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final second = controller.goToPage(pageNumber: 2, duration: duration);
      await _pumpPaintWork(tester);
      await Future.wait([first, second]);
      if (mode == 'destination') expect(destinationCompleted, isFalse);
      expect(reported, isNot(contains(8)));
      expect(controller.pageNumber, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('shrinking a document during navigation updates the painted page layout', (tester) async {
    final document = _TestDocument(10);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(home: PdfViewer(PdfDocumentRefDirect(document, autoDispose: false), controller: controller)),
    );
    await _pumpPaintWork(tester);
    await controller.goToPage(pageNumber: 3, duration: Duration.zero);
    final navigation = controller.goToPage(pageNumber: 2, duration: const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    document.pages = document.pages.take(3).toList();
    document._events.add(
      PdfDocumentPageStatusChangedEvent(
        document,
        changes: {1: PdfPageStatusChange.modified(page: document.pages.first)},
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(controller.layout.pageLayouts, hasLength(3));
    await _pumpPaintWork(tester);
    await navigation;
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a late font reload preserves the current page', (tester) async {
    final documents = <_TestDocument>[];
    final manager = _GatedFontManager();
    final controller = PdfViewerController();
    final ref = PdfDocumentRefByLoader(
      (_) async {
        final document = _TestDocument(9);
        documents.add(document);
        return document;
      },
      key: PdfDocumentRefKey('font-page-loader'),
      autoDispose: false,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(ref, controller: controller, fontManager: manager),
      ),
    );
    await _pumpPaintWork(tester);
    await controller.goToPage(pageNumber: 5, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(controller.pageNumber, 5);
    documents.first.reportMissingFonts();
    await tester.pump(const Duration(milliseconds: 100));
    expect(manager.started.isCompleted, isTrue);
    manager.release.complete();
    await _pumpPaintWork(tester);
    expect(documents, hasLength(2));
    expect(controller.pageNumber, 5);
    await ref.resolveListenable().load(forceReload: true);
    await _pumpPaintWork(tester);
    expect(controller.pageNumber, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      for (final document in documents) {
        await document.dispose();
      }
    });
  });

  testWidgets('a late font from a replaced document cannot reload the new document', (tester) async {
    final first = _TestDocument(1, sourceName: 'font-first');
    final second = _TestDocument(1, sourceName: 'font-second');
    final manager = _GatedFontManager();
    final controller = PdfViewerController();
    var secondLoads = 0;
    final firstRef = PdfDocumentRefDirect(first, autoDispose: false);
    final secondRef = PdfDocumentRefByLoader(
      (_) async {
        secondLoads++;
        return second;
      },
      key: PdfDocumentRefKey('font-second-loader'),
      autoDispose: false,
    );
    Widget viewer(PdfDocumentRef ref) => MaterialApp(
      home: PdfViewer(ref, controller: controller, fontManager: manager),
    );
    await tester.pumpWidget(viewer(firstRef));
    await _pumpPaintWork(tester);
    first.reportMissingFonts();
    await tester.pump(const Duration(milliseconds: 100));
    expect(manager.started.isCompleted, isTrue);
    await tester.pumpWidget(viewer(secondRef));
    await _pumpPaintWork(tester);
    expect(controller.document, same(second));
    manager.release.complete();
    await _pumpPaintWork(tester);
    expect(secondLoads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await first.dispose();
      await second.dispose();
    });
  });

  testWidgets('initial page callback failure falls back without stopping loading', (tester) async {
    final document = _TestDocument(9);
    addTearDown(document.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          initialPageNumber: 8,
          params: PdfViewerParams(
            calculateInitialPageNumber: (_, _) => throw StateError('failed'),
            behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20 && !document.progressiveLoadingStarted; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(document.reloadRequests.first, [7, 8, 9]);
    expect(document.progressiveLoadingStarted, isTrue);
    expect(document.pages.every((page) => page.isLoaded), isTrue);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  for (final testCase in [(calculated: 0, expected: 1), (calculated: 10, expected: 9)]) {
    testWidgets('calculated initial page ${testCase.calculated} is clamped', (tester) async {
      await binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => binding.setSurfaceSize(null));
      final document = _TestDocument(9);
      addTearDown(document.dispose);
      var loadFinished = false;

      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            params: PdfViewerParams(
              calculateInitialPageNumber: (_, _) => testCase.calculated,
              onDocumentLoadFinished: (_, succeeded) => loadFinished = succeeded,
              behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
            ),
          ),
        ),
      );

      for (var i = 0; i < 30 && !loadFinished; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }

      expect(loadFinished, isTrue);
      expect(document.reloadRequests.single, testCase.expected == 1 ? [2] : [8, 9]);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });
  }

  testWidgets('replaced document does not start trailing loading', (tester) async {
    final firstDocument = _TestDocument(3, sourceName: 'test:first');
    final secondDocument = _TestDocument(3, sourceName: 'test:second');
    addTearDown(firstDocument.dispose);
    addTearDown(secondDocument.dispose);

    Widget buildViewer(_TestDocument document) {
      return MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          initialPageNumber: 2,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration(seconds: 1)),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildViewer(firstDocument));
    for (var i = 0; i < 20 && firstDocument.reloadRequests.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(firstDocument.reloadRequests, isNotEmpty);

    await tester.pumpWidget(buildViewer(secondDocument));
    for (var i = 0; i < 20 && secondDocument.reloadRequests.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(secondDocument.reloadRequests, isNotEmpty);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 100));

    expect(firstDocument.progressiveLoadingStarted, isFalse);
    expect(secondDocument.progressiveLoadingStarted, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('progressive loading starts from the initial page', (tester) async {
    final document = _TestDocument(9);
    addTearDown(document.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          initialPageNumber: 8,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20 && !document.progressiveLoadingStarted; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(document.progressiveLoadingStarted, isTrue);
    expect(document.progressiveLoadingStartPageNumber, 8);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  for (final smart in [false, true]) {
    testWidgets('broken-page recovery preserves the painted anchor and safe notifications (smart: $smart)', (
      tester,
    ) async {
      final document = (await tester.runAsync(
        () => PdfDocument.openData(_pdfWithBrokenPages(), useProgressiveLoading: true),
      ))!;
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      StateSetter? rebuild;
      var notifications = 0;
      void listener() {
        expect(SchedulerBinding.instance.schedulerPhase, isNot(SchedulerPhase.persistentCallbacks));
        notifications++;
        rebuild?.call(() {});
      }

      controller.addListener(listener);
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return PdfViewer(
                PdfDocumentRefDirect(document, autoDispose: false),
                controller: controller,
                initialPageNumber: 8,
                params: PdfViewerParams(
                  sizeDelegateProvider: smart
                      ? const PdfViewerSizeDelegateProviderSmart()
                      : const PdfViewerSizeDelegateProviderLegacy(),
                  behaviorControlParams: const PdfViewerBehaviorControlParams(
                    trailingPageLoadingDelay: Duration(hours: 1),
                  ),
                ),
              );
            },
          ),
        ),
      );
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      expect(controller.isReady, isTrue);
      expect(document.pages.take(3).any((page) => !page.isLoaded), isTrue);
      double paintedTop() {
        final transform = tester.widget<Transform>(
          find.byWidgetPredicate((widget) => widget is Transform && widget.child is KeyedSubtree),
        );
        final m = transform.transform;
        return m.getTranslation().y + controller.layout.pageLayouts[7].top * m.getMaxScaleOnAxis();
      }

      final before = paintedTop();
      final oldPageTop = controller.layout.pageLayouts[7].top;
      notifications = 0;
      await tester.runAsync(() => document.loadPagesProgressively());
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump();
        expect(paintedTop(), closeTo(before, 0.5), reason: 'frame $frame');
        expect(tester.takeException(), isNull);
      }
      expect(controller.layout.pageLayouts[7].top, isNot(oldPageTop));
      expect(controller.pageNumber, 8);
      expect(notifications, greaterThan(0));
      expect(document.pages.every((page) => page.isLoaded), isTrue);
      expect(await tester.runAsync(() => document.pages[1].render()), isNull);
      await tester.runAsync(() => document.reloadPages(pageNumbersToReload: [2, 3, 6]));
      await tester.pump();
      expect(paintedTop(), closeTo(before, 0.5));
      controller.removeListener(listener);
      rebuild = null;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(hours: 1));
    });
  }

  group('pages measured during an animated jump', () {
    /// Jumps from page 2 to page 8 while pages 4, 5 and 8 are measured [measureAtMs] into the 500 ms animation (or
    /// before it starts when null); returns where page 8 lands in the view and the reported page changes.
    Future<(Offset, List<int?>)> jump(
      WidgetTester tester,
      String kind, {
      int? measureAtMs,
      double? startZoom,
      PdfViewerSizeDelegateProvider sizeDelegateProvider = const PdfViewerSizeDelegateProviderLegacy(),
      bool paged = false,
    }) async {
      final document = _TestDocument(10, loadAllOnProgressive: false, unloadedPageHeight: 400);
      document.loadPagesForTest([2]);
      final controller = PdfViewerController();
      final pageChanges = <int?>[];
      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            initialPageNumber: 2,
            params: PdfViewerParams(
              paging: paged ? const PdfPaging() : null,
              onPageChanged: pageChanges.add,
              sizeDelegateProvider: sizeDelegateProvider,
              behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration(hours: 1)),
            ),
          ),
        ),
      );
      await _pumpPaintWork(tester);
      expect(controller.pageNumber, 2);
      if (startZoom != null) {
        await controller.setZoom(controller.visibleRect.center, startZoom, duration: Duration.zero);
        await _pumpPaintWork(tester);
      }
      if (measureAtMs == null) {
        document.loadPagesForTest([4, 5, 8]);
        await _pumpPaintWork(tester);
      }
      expect(controller.pageNumber, 2);
      pageChanges.clear();
      const duration = Duration(milliseconds: 500);
      final page8 = controller.layout.pageLayouts[7];
      unawaited(switch (kind) {
        'page' => controller.goToPage(pageNumber: 8, duration: duration),
        'rect' => controller.goToRectInsidePage(pageNumber: 8, rect: const PdfRect(0, 800, 600, 0), duration: duration),
        // The top of page 8 at the top of the view.
        'matrix' => controller.goTo(
          controller.calcMatrixFor(
            Offset(page8.center.dx, page8.top + controller.viewSize.height / 2 / controller.currentZoom),
          ),
          duration: duration,
        ),
        'position' => controller.goToPosition(documentOffset: page8.topLeft, duration: duration),
        _ => controller.goToDest(const PdfDest(8, PdfDestCommand.xyz, [0, 800, null]), duration: duration),
      });
      await tester.pump();
      if (measureAtMs != null) {
        await tester.pump(Duration(milliseconds: measureAtMs));
        final targetTop = controller.layout.pageLayouts[7].top;
        document.loadPagesForTest([4, 5, 8]);
        await tester.pump();
        // The layout follows the measured pages at once, while the jump keeps going.
        expect(controller.layout.pageLayouts[7].top, greaterThan(targetTop));
      }
      await _pumpPaintWork(tester);
      expect(controller.pageNumber, 8);
      final landing = controller.visibleRect.topLeft - controller.layout.pageLayouts[7].topLeft;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(hours: 1));
      await tester.runAsync(document.dispose);
      return (landing, pageChanges);
    }

    const legacy = PdfViewerSizeDelegateProviderLegacy();
    final cases = [
      for (final kind in ['page', 'rect', 'dest', 'matrix', 'position'])
        (kind: kind, startZoom: null, delegate: legacy, paged: false),
      for (final kind in ['page', 'matrix'])
        (kind: kind, startZoom: null, delegate: const PdfViewerSizeDelegateProviderSmart(), paged: false),
      // Delegates that extend a built-in one and call super keep the built-in behavior.
      for (final kind in ['page', 'dest', 'matrix'])
        (kind: kind, startZoom: null, delegate: _ExtendedDelegateProvider(smart: true), paged: false),
      (kind: 'page', startZoom: null, delegate: _ExtendedDelegateProvider(smart: false), paged: false),
      (kind: 'rect', startZoom: 3.0, delegate: legacy, paged: false),
      (kind: 'page', startZoom: null, delegate: legacy, paged: true),
    ];
    for (final c in cases) {
      final name = [
        c.kind,
        if (c.startZoom != null) 'from zoom ${c.startZoom}',
        if (c.delegate is PdfViewerSizeDelegateProviderSmart) 'smart',
        if (c.delegate case _ExtendedDelegateProvider(:final smart)) 'extended ${smart ? 'smart' : 'legacy'}',
        if (c.paged) 'paged',
      ].join(' ');
      testWidgets('land a $name jump where it lands without the measurement', (tester) async {
        // Pages passed on the way are reported in order; the target is reported once, at the end.
        void expectForwardChanges(List<int?> changes, String reason) {
          expect(changes, isNotEmpty, reason: reason);
          expect(changes.last, 8, reason: reason);
          for (var i = 0; i < changes.length; i++) {
            expect(changes[i], inInclusiveRange(i == 0 ? 3 : changes[i - 1]! + 1, 8), reason: '$reason: $changes');
          }
        }

        final (expected, expectedChanges) = await jump(
          tester,
          c.kind,
          startZoom: c.startZoom,
          sizeDelegateProvider: c.delegate,
          paged: c.paged,
        );
        expectForwardChanges(expectedChanges, 'measured before the jump');
        for (final measureAtMs in [50, 250, 450]) {
          final delegate = c.delegate;
          final layoutChanges = delegate is _ExtendedDelegateProvider ? delegate.layoutChanges : 0;
          final (landing, changes) = await jump(
            tester,
            c.kind,
            measureAtMs: measureAtMs,
            startZoom: c.startZoom,
            sizeDelegateProvider: c.delegate,
            paged: c.paged,
          );
          expect(landing.dx, closeTo(expected.dx, 0.5), reason: 'measured at $measureAtMs ms');
          expect(landing.dy, closeTo(expected.dy, 0.5), reason: 'measured at $measureAtMs ms');
          expectForwardChanges(changes, 'measured at $measureAtMs ms');
          if (delegate is _ExtendedDelegateProvider) {
            // The extended delegate still receives the measurement.
            expect(delegate.layoutChanges, greaterThan(layoutChanges), reason: 'measured at $measureAtMs ms');
          }
        }
      });
    }
  });

  testWidgets('pages measured above the current page do not move it for a frame', (tester) async {
    final document = _TestDocument(
      10,
      loadAllOnProgressive: false,
      emitCompletionOnProgressive: false,
      unloadedPageHeight: 400,
    );
    addTearDown(document.dispose);
    final controller = PdfViewerController();

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          initialPageNumber: 8,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20 && !document.progressiveLoadingStarted; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    await tester.pump();

    // The matrix the frame was actually painted with, not the controller's latest value.
    double paintedTopOfPage8() {
      final transform = tester.widget<Transform>(
        find.byWidgetPredicate((widget) => widget is Transform && widget.child is KeyedSubtree),
      );
      final m = transform.transform;
      return m.getTranslation().y + controller.layout.pageLayouts[7].top * m.getMaxScaleOnAxis();
    }

    final before = paintedTopOfPage8();
    document.loadPagesForTest([1, 2, 3, 4, 5, 6]);
    for (var frame = 0; frame < 3; frame++) {
      await tester.pump();
      expect(paintedTopOfPage8(), moreOrLessEquals(before, epsilon: 0.5), reason: 'frame $frame');
    }
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('progressive loading continues when priority loading fails', (tester) async {
    final document = _TestDocument(3, reloadError: UnimplementedError());
    addTearDown(document.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          initialPageNumber: 2,
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20 && !document.progressiveLoadingStarted; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }

    expect(document.progressiveLoadingStarted, isTrue);
    expect(document.pages.every((page) => page.isLoaded), isTrue);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('visible previews render before surrounding cached pages', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(5);
    document._loadPages([1, 2, 3, 4, 5]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    Widget viewer(bool preview) => MaterialApp(
      home: PdfViewer(
        PdfDocumentRefDirect(document, autoDispose: false),
        controller: controller,
        params: PdfViewerParams(
          behaviorControlParams: PdfViewerBehaviorControlParams(enableLowResolutionPagePreview: preview),
          verticalCacheExtent: 2,
          getPageRenderingScale: _largePreviewScale,
        ),
      ),
    );
    await tester.pumpWidget(viewer(false));
    await _pumpPaintWork(tester);
    await controller.goToPage(pageNumber: 3, duration: Duration.zero);
    await _pumpPaintWork(tester);
    document.renderOrder.clear();
    await tester.pumpWidget(viewer(true));
    await _pumpPaintWork(tester);
    expect(document.renderOrder.first, 3, reason: '${controller.visibleRect}; ${document.renderOrder}');
    expect(document.renderOrder, contains(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final preview in [true, false]) {
    testWidgets('releaseCachedImages cancels an unfinished ${preview ? 'preview' : 'partial'} and redraws', (
      tester,
    ) async {
      final document = _TestDocument(1);
      addTearDown(document.dispose);
      final control = (document.pages.first as _TestPage).renderControl..block();
      final controller = PdfViewerController();
      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewer(
            PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            params: PdfViewerParams(
              getPageRenderingScale: _largePreviewScale,
              behaviorControlParams: PdfViewerBehaviorControlParams(
                enableLowResolutionPagePreview: preview,
                partialImageLoadingDelay: Duration.zero,
              ),
            ),
          ),
        ),
      );
      await _pumpPaintWork(tester);
      expect(control.tokens, isNotEmpty);
      final pending = control.tokens.toList();
      controller.releaseCachedImages(keepVisible: false);
      expect(pending.every((token) => token.isCanceled), isTrue);
      control.release();
      await _pumpPaintWork(tester);
      expect(control.renderCount, greaterThan(pending.length));
      expect(control.tokens.last.isCanceled, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });
  }

  testWidgets('releaseCachedImages keeps visible images and releases offscreen previews', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(3).._loadPages([1, 2, 3]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: const PdfViewerParams(verticalCacheExtent: 0, getPageRenderingScale: _largePreviewScale),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    final first = (document.pages.first as _TestPage).renderControl;
    final firstCount = first.renderCount;
    await controller.goToPage(pageNumber: 3, duration: Duration.zero);
    await _pumpPaintWork(tester);
    final last = (document.pages.last as _TestPage).renderControl;
    final lastCount = last.renderCount;
    expect(firstCount, greaterThan(0));
    expect(lastCount, greaterThan(0));
    controller.releaseCachedImages();
    controller.invalidate();
    await _pumpPaintWork(tester);
    expect(last.renderCount, lastCount);
    await controller.goToPage(pageNumber: 1, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(first.renderCount, greaterThan(firstCount));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('previews under budget survive leaving the cache extent', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final document = _TestDocument(3);
    document._loadPages([1, 2, 3]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: const PdfViewerParams(verticalCacheExtent: 0, getPageRenderingScale: _largePreviewScale),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    final first = (document.pages.first as _TestPage).renderControl;
    final count = first.renderCount;
    expect(count, greaterThan(0));
    await controller.goToPage(pageNumber: 3, duration: Duration.zero);
    await _pumpPaintWork(tester);
    await controller.goToPage(pageNumber: 1, duration: Duration.zero);
    await _pumpPaintWork(tester);
    expect(first.renderCount, count);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a canceled preview is retried when its page becomes visible again', (tester) async {
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    final controller = PdfViewerController();
    final document = _TestDocument(2);
    addTearDown(document.dispose);
    final renderControl = (document.pages.first as _TestPage).renderControl..block();

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: const PdfViewerParams(
            verticalCacheExtent: 0,
            getPageRenderingScale: _largePreviewScale,
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );
    for (var i = 0; i < 30 && !renderControl.started; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(renderControl.renderCount, 1);

    await controller.goToPage(pageNumber: 2, duration: Duration.zero);
    await tester.pump();
    await controller.goToPage(pageNumber: 1, duration: Duration.zero);
    await tester.pump();

    renderControl.release();
    for (var i = 0; i < 30 && renderControl.renderCount < 2; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(renderControl.renderCount, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('top page anchor keeps underflowing page top aligned', (tester) async {
    await binding.setSurfaceSize(Size(1000, 2000));
    addTearDown(() => binding.setSurfaceSize(null));
    final controller = PdfViewerController();
    final document = await tester.runAsync(
      () async => PdfDocument.openData(
        await testPdfFile.readAsBytes(),
        sourceName: 'top-anchor-test.pdf',
        useProgressiveLoading: false,
      ),
    );
    addTearDown(() => document?.dispose());

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document!),
          controller: controller,
          params: const PdfViewerParams(
            sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(useAlternativeFitScaleAsMinScale: false),
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && (!controller.isReady || controller.alternativeFitScale == null); i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(controller.isReady, isTrue);
    expect(controller.alternativeFitScale, isNotNull);
    expect(controller.params.pageAnchor, PdfPageAnchor.top);

    final underflowZoom = controller.alternativeFitScale! * 0.5;
    await controller.setZoom(Offset.zero, underflowZoom, duration: Duration.zero);
    await controller.goToPage(pageNumber: 1, anchor: PdfPageAnchor.top, duration: Duration.zero);
    await tester.pump();

    final pageTopInViewport =
        (controller.layout.pageLayouts.first.top - controller.visibleRect.top) * controller.currentZoom;

    expect(pageTopInViewport, moreOrLessEquals(controller.layout.margin * controller.currentZoom, epsilon: 0.1));

    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('landscape page is centered in portrait viewport by default', (tester) async {
    await binding.setSurfaceSize(Size(500, 1000));
    addTearDown(() => binding.setSurfaceSize(null));
    final controller = PdfViewerController();
    final document = await tester.runAsync(
      () async => PdfDocument.openData(
        await testPdfFile.readAsBytes(),
        sourceName: 'landscape-default-center-test.pdf',
        useProgressiveLoading: false,
      ),
    );
    addTearDown(() => document?.dispose());

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document!),
          controller: controller,
          params: PdfViewerParams(
            layoutStrategy: const _LandscapeLayout(),
            behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && (!controller.isReady || controller.alternativeFitScale == null); i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(controller.isReady, isTrue);
    expect(controller.alternativeFitScale, isNotNull);

    final pageRect = controller.layout.pageLayouts.first;
    final pageCenterYInViewport = (pageRect.center.dy - controller.visibleRect.top) * controller.currentZoom;

    expect(pageCenterYInViewport, moreOrLessEquals(controller.viewSize.height / 2, epsilon: 0.1));

    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('underflow anchor places a landscape page at the top of a portrait viewport', (tester) async {
    await binding.setSurfaceSize(Size(500, 1000));
    addTearDown(() => binding.setSurfaceSize(null));
    final controller = PdfViewerController();
    final document = await tester.runAsync(
      () async => PdfDocument.openData(
        await testPdfFile.readAsBytes(),
        sourceName: 'underflow-anchor-test.pdf',
        useProgressiveLoading: false,
      ),
    );
    addTearDown(() => document?.dispose());

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document!),
          controller: controller,
          params: PdfViewerParams(
            underflowAnchor: PdfPageAnchor.top,
            layoutStrategy: const _LandscapeLayout(),
            behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && (!controller.isReady || controller.alternativeFitScale == null); i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(controller.isReady, isTrue);
    expect(controller.alternativeFitScale, isNotNull);

    final pageTopInViewport =
        (controller.layout.pageLayouts.first.top - controller.visibleRect.top) * controller.currentZoom;

    expect(pageTopInViewport, moreOrLessEquals(controller.layout.margin * controller.currentZoom, epsilon: 0.1));

    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('scale disabled ignores ctrl wheel zoom', (tester) async {
    await binding.setSurfaceSize(Size(1000, 2000));
    addTearDown(() => binding.setSurfaceSize(null));
    final controller = PdfViewerController();
    final document = await tester.runAsync(
      () async => PdfDocument.openData(
        await testPdfFile.readAsBytes(),
        sourceName: 'scale-disabled-ctrl-wheel-test.pdf',
        useProgressiveLoading: false,
      ),
    );
    addTearDown(() => document?.dispose());

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document!),
          controller: controller,
          params: const PdfViewerParams(
            scaleEnabled: false,
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && (!controller.isReady || controller.alternativeFitScale == null); i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(controller.isReady, isTrue);
    expect(controller.alternativeFitScale, isNotNull);
    await tester.pump();

    final zoomBefore = controller.currentZoom;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);

    binding.handlePointerEvent(
      const PointerScrollEvent(
        position: Offset(500, 1000),
        scrollDelta: Offset(0, -120),
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pump();

    expect(controller.currentZoom, zoomBefore);

    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document);
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('PointerScaleEvent with scrollPhysics respects boundaryMargin on zoom in and out', (tester) async {
    await binding.setSurfaceSize(const Size(500, 1000));
    addTearDown(() => binding.setSurfaceSize(null));
    final controller = PdfViewerController();
    final document = await tester.runAsync(
      () async => PdfDocument.openData(
        await testPdfFile.readAsBytes(),
        sourceName: 'pointer-scale-scroll-physics-test.pdf',
        useProgressiveLoading: false,
      ),
    );
    addTearDown(() => document?.dispose());

    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document!),
          controller: controller,
          params: const PdfViewerParams(
            scrollPhysics: ClampingScrollPhysics(),
            boundaryMargin: EdgeInsets.zero,
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );

    for (var i = 0; i < 20 && (!controller.isReady || controller.alternativeFitScale == null); i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(controller.isReady, isTrue);
    await tester.pump();

    // Zoom in using PointerScaleEvent (e.g. Flutter Web Ctrl+Wheel)
    binding.handlePointerEvent(const PointerScaleEvent(position: Offset(250, 500), scale: 2.0));
    await tester.pump();

    final docSize = controller.layout.documentSize;
    final visibleIn = controller.visibleRect;
    // With boundaryMargin EdgeInsets.zero, visibleRect must not exceed document bounds when zoomed in
    expect(visibleIn.left, greaterThanOrEqualTo(-0.01));
    expect(visibleIn.top, greaterThanOrEqualTo(-0.01));
    expect(visibleIn.right, lessThanOrEqualTo(docSize.width + 0.01));
    expect(visibleIn.bottom, lessThanOrEqualTo(docSize.height + 0.01));

    // Zoom out using PointerScaleEvent
    binding.handlePointerEvent(const PointerScaleEvent(position: Offset(250, 500), scale: 0.5));
    await tester.pump();

    // When underflowing, content must remain centered in the viewport
    final visibleOut = controller.visibleRect;
    final pageRect = controller.layout.pageLayouts.first;
    final pageCenterX = (pageRect.center.dx - visibleOut.left) * controller.currentZoom;
    expect(pageCenterX, moreOrLessEquals(250.0, epsilon: 0.5));

    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document);
    await tester.pump(const Duration(milliseconds: 100));
  });

  group('physics wheel scrolling', () {
    const center = Offset(400, 600);

    Future<PdfViewerController> pumpPhysicsViewer(
      WidgetTester tester,
      PdfDocument document,
      int initialPage, {
      PdfDocumentRef? documentRef,
    }) async {
      await binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => binding.setSurfaceSize(null));
      final controller = PdfViewerController();
      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewer(
            documentRef ?? PdfDocumentRefDirect(document, autoDispose: false),
            controller: controller,
            initialPageNumber: initialPage,
            params: const PdfViewerParams(
              scrollByMouseWheel: 0.2,
              interactionDelegateProvider: PdfViewerScrollInteractionDelegateProviderPhysics(),
              behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
            ),
          ),
        ),
      );
      for (var i = 0; i < 30 && !controller.isReady; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      expect(controller.isReady, isTrue);
      await tester.pump(const Duration(milliseconds: 500));
      return controller;
    }

    void wheel(double dy) => binding.handlePointerEvent(
      PointerScrollEvent(position: center, scrollDelta: Offset(0, dy), kind: PointerDeviceKind.mouse),
    );

    Future<void> frames(WidgetTester tester, int count) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    testWidgets('goToPage after a tiny overshoot at the top lands on the page', (tester) async {
      final document = _TestDocument(30);
      addTearDown(document.dispose);
      final controller = await pumpPhysicsViewer(tester, document, 1);

      wheel(-10); // 2px past the top, like a trackpad nudge
      await frames(tester, 60);
      unawaited(controller.goToPage(pageNumber: 12));
      await frames(tester, 120);

      expect(controller.pageNumber, 12);
      expect(
        controller.value.getTranslation().y,
        moreOrLessEquals(controller.calcMatrixForPage(pageNumber: 12).getTranslation().y, epsilon: 1),
      );
      expect(SchedulerBinding.instance.transientCallbackCount, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets('replacing the document while a wheel scroll is in flight does not throw', (tester) async {
      final first = _TestDocument(30);
      final second = _TestDocument(30);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final ref = PdfDocumentRefDirect(first, autoDispose: false);
      final controller = await pumpPhysicsViewer(tester, first, 1, documentRef: ref);

      wheel(400);
      await frames(tester, 2);
      expect(SchedulerBinding.instance.transientCallbackCount, greaterThan(0));
      // e.g. a reload after a missing font was registered; the layout is rebuilt for the new document.
      ref.resolveListenable().setDocument(second);
      await frames(tester, 60);

      expect(tester.takeException(), isNull);
      expect(controller.document, same(second));
      expect(SchedulerBinding.instance.transientCallbackCount, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 100));
    });
  });

  test('default page anchor remains top', () {
    expect(const PdfViewerParams().pageAnchor, PdfPageAnchor.top);
    expect(const PdfViewerParams().underflowAnchor, isNull);
  });

  for (final (name, provider) in [
    ('legacy', const PdfViewerSizeDelegateProviderLegacy(maxScale: 0.5)),
    ('smart', const PdfViewerSizeDelegateProviderSmart(maxPagesVisible: 1, maxScale: 0.5)),
  ]) {
    testWidgets('fit scale above maxScale keeps scales consistent ($name)', (tester) async {
      await binding.setSurfaceSize(Size(500, 1000));
      addTearDown(() => binding.setSurfaceSize(null));
      final controller = PdfViewerController();
      final document = await tester.runAsync(
        () async => PdfDocument.openData(
          await testPdfFile.readAsBytes(),
          sourceName: 'fit-above-max-$name.pdf',
          useProgressiveLoading: false,
        ),
      );
      addTearDown(() => document?.dispose());

      await tester.pumpWidget(
        MaterialApp(
          home: PdfViewer(
            PdfDocumentRefDirect(document!),
            controller: controller,
            params: PdfViewerParams(
              sizeDelegateProvider: provider,
              behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
            ),
          ),
        ),
      );

      for (var i = 0; i < 20 && (!controller.isReady || controller.alternativeFitScale == null); i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }

      expect(tester.takeException(), isNull);
      expect(controller.isReady, isTrue);
      expect(controller.alternativeFitScale, greaterThan(controller.maxScale));
      expect(controller.minScale, lessThanOrEqualTo(controller.maxScale));
      expect(controller.currentZoom, lessThanOrEqualTo(controller.maxScale));

      await tester.pumpWidget(const SizedBox.shrink());
      await _finishNativeDisposal(tester, document);
      await tester.pump(const Duration(milliseconds: 100));
    });
  }

  testWidgets('tiny image placeholder is replaced before rendering a normal page', (tester) async {
    final document = (await tester.runAsync(
      () => PdfDocument.openData(_pdfWithTinyImageAndNormalPage(), useProgressiveLoading: true),
    ))!;
    addTearDown(document.dispose);
    expect(document.pages.first.width, 8);
    expect(document.pages[1].isLoaded, isFalse);
    expect(document.pages[1].width, 8);
    final placeholderImage = await tester.runAsync(() => document.pages[1].render());
    expect(placeholderImage, isNotNull);
    expect(placeholderImage!.width, 8);
    expect(placeholderImage.height, 8);
    placeholderImage.dispose();

    final controller = PdfViewerController();
    final observedSizes = <Size>[];
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: PdfViewerParams(
            getPageRenderingScale: (context, page, controller, scale) {
              if (page.pageNumber == 2 && page.isLoaded) observedSizes.add(Size(page.width, page.height));
              return scale;
            },
            behaviorControlParams: const PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
          ),
        ),
      ),
    );
    for (var i = 0; i < 100 && (observedSizes.isEmpty || !controller.isReady); i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    }
    expect(document.pages[1].isLoaded, isTrue);
    expect(observedSizes, contains(const Size(612, 792)));
    expect(controller.layout.pageLayouts[1].size, const Size(612, 792));
    final measuredImage = await tester.runAsync(() => document.pages[1].render());
    expect(measuredImage, isNotNull);
    expect(measuredImage!.width, 612);
    expect(measuredImage.height, 792);
    expect(measuredImage.pixels.where((value) => value < 128), isNotEmpty);
    measuredImage.dispose();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await _finishNativeDisposal(tester, document);
  });

  testWidgets('measurement cancels an in-flight preview made with placeholder dimensions', (tester) async {
    final document = _TestDocument(
      2,
      loadAllOnProgressive: false,
      firstPageSize: 8,
      unloadedPageWidth: 8,
      unloadedPageHeight: 8,
    );
    addTearDown(document.dispose);
    document.reloadGate = Completer<void>();
    final control = (document.pages[1] as _TestPage).renderControl
      ..renderUnloaded = true
      ..block();
    await tester.pumpWidget(
      MaterialApp(
        home: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          params: const PdfViewerParams(
            behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration(hours: 1)),
          ),
        ),
      ),
    );
    await _pumpPaintWork(tester);
    expect(control.renderSizes, isNotEmpty);
    final oldToken = control.tokens.first;
    document.loadPagesForTest([2]);
    await tester.pump();
    expect(oldToken.isCanceled, isTrue);
    control.release();
    document.reloadGate!.complete();
    await _pumpPaintWork(tester);
    expect(control.renderSizes.any((size) => size.width > 8 && size.height > 8), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(hours: 1));
  });
}

enum _TestDocumentEvent { loadComplete, missingFonts }

Future<void> _pumpPaintWork(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
}

Future<int> _pixelAt(WidgetTester tester, GlobalKey key, Offset position) async {
  return (await tester.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage();
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      final offset = (position.dy.round() * image.width + position.dx.round()) * 4;
      return (data.getUint8(offset + 3) << 24) |
          (data.getUint8(offset) << 16) |
          (data.getUint8(offset + 1) << 8) |
          data.getUint8(offset + 2);
    } finally {
      image.dispose();
    }
  }))!;
}

_TestDocument _documentRenderingAtRequestedSize(int pageCount, {String sourceName = 'test:priority'}) {
  final document = _TestDocument(pageCount, sourceName: sourceName)
    ..loadPagesForTest([for (var i = 1; i <= pageCount; i++) i]);
  for (final page in document.pages.cast<_TestPage>()) {
    page.renderControl.renderAtRequestedSize = true;
  }
  return document;
}

// An app preview scale: the display scale rounded up to a power of two and capped at the threshold.
double _powerOfTwoPreviewScale(BuildContext context, PdfPage page, PdfViewerController controller, double threshold) {
  final pageRect = controller.layout.pageLayouts[page.pageNumber - 1];
  final displayScale = controller.currentZoom * MediaQuery.devicePixelRatioOf(context) * pageRect.width / page.width;
  final longestEdge = math.max(page.width, page.height);
  final cap = longestEdge > 2000 ? 2000 / longestEdge : threshold;
  if (!displayScale.isFinite || displayScale <= 0) return cap;
  return math.min(math.pow(2, (math.log(displayScale) / math.ln2).ceil()).toDouble(), cap);
}

Widget _budgetedViewer(
  _TestDocument document,
  PdfViewerController controller,
  PdfImageCacheBudget budget,
  int localBytes,
) => PdfViewer(
  PdfDocumentRefDirect(document, autoDispose: false),
  controller: controller,
  params: PdfViewerParams(
    imageCacheBudget: budget,
    maxImageBytesCachedOnMemory: localBytes,
    sizeDelegateProvider: const PdfViewerSizeDelegateProviderSmart(maxScale: 20, smartMaxScale: 20, maxPagesVisible: 1),
    getPageRenderingScale: _powerOfTwoPreviewScale,
    horizontalCacheExtent: 0,
    verticalCacheExtent: 1,
    behaviorControlParams: const PdfViewerBehaviorControlParams(
      pageImageCachingDelay: Duration.zero,
      partialImageLoadingDelay: Duration.zero,
      trailingPageLoadingDelay: Duration.zero,
    ),
  ),
);

// Scanned-book pages whose preview fills the 48 MiB rendering limit almost exactly.
_TestDocument _scannedDocument(
  int pageCount, {
  String sourceName = 'test:scan',
  double width = 600,
  double height = 900,
}) {
  final document = _TestDocument(pageCount, sourceName: sourceName);
  document.pages = [
    for (var i = 0; i < pageCount; i++)
      _TestPage(document, i + 1, isLoaded: true, width: width, height: height + (i * 7) % 11)
        ..renderControl.renderAtRequestedSize = true,
  ];
  return document;
}

Widget _scannedBookViewer(
  _TestDocument document,
  PdfViewerController controller,
  PdfImageCacheBudget budget, {
  PdfViewerBehaviorControlParams behaviorControlParams = const PdfViewerBehaviorControlParams(),
  double verticalCacheExtent = 1,
  int initialPageNumber = 3,
  int maxImageBytesCachedOnMemory = 48 * 1024 * 1024,
}) => PdfViewer(
  PdfDocumentRefDirect(document, autoDispose: false),
  controller: controller,
  initialPageNumber: initialPageNumber,
  params: PdfViewerParams(
    imageCacheBudget: budget,
    maxImageBytesCachedOnMemory: maxImageBytesCachedOnMemory,
    horizontalCacheExtent: 0,
    verticalCacheExtent: verticalCacheExtent,
    pageAnchor: PdfPageAnchor.top,
    getPageRenderingScale: _powerOfTwoPreviewScale,
    sizeDelegateProvider: const PdfViewerSizeDelegateProviderSmart(maxScale: 20, smartMaxScale: 20, maxPagesVisible: 1),
    behaviorControlParams: behaviorControlParams,
  ),
);

// Paint at frame-like intervals so renders land between frames, as on a device.
Future<void> _pumpFrames(WidgetTester tester, {int frames = 40}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
  }
}

Future<void> _goToPageTop(PdfViewerController controller, int pageNumber) {
  final zoom = controller.currentZoom;
  final top = controller.layout.pageLayouts[pageNumber - 1].top - 4;
  final center = Offset(controller.documentSize.width / 2, top + controller.viewSize.height / zoom / 2);
  return controller.goTo(controller.calcMatrixFor(center, zoom: zoom), duration: Duration.zero);
}

Future<void> _scrollViewportTopTo(PdfViewerController controller, double top) {
  final zoom = controller.currentZoom;
  final center = Offset(controller.documentSize.width / 2, top + controller.viewSize.height / zoom / 2);
  return controller.goTo(controller.calcMatrixFor(center, zoom: zoom), duration: Duration.zero);
}

Map<int, Size> _visibleRegions(PdfViewerController controller, {required double devicePixelRatio}) {
  final scale = controller.currentZoom * devicePixelRatio;
  return {
    for (final (i, page) in controller.layout.pageLayouts.indexed)
      if (page.intersect(controller.visibleRect) case final region when region.width > 0 && region.height > 0)
        i + 1: region.size * scale,
  };
}

void _expectPartialsAtVisibleResolution(
  _TestDocument document,
  PdfViewerController controller, {
  required double devicePixelRatio,
  double factor = 1,
}) {
  final regions = _visibleRegions(controller, devicePixelRatio: devicePixelRatio);
  expect(regions, isNotEmpty);
  for (final MapEntry(key: pageNumber, value: region) in regions.entries) {
    final control = (document.pages[pageNumber - 1] as _TestPage).renderControl;
    final requested = control.partialSizes.last;
    // A partial may include bounded overscan. Its full-page dimensions measure the actual pixel density.
    final page = controller.layout.pageLayouts[pageNumber - 1];
    final scale = controller.currentZoom * devicePixelRatio * factor;
    expect(control.partialFullSizes.last.width, closeTo(page.width * scale, 1), reason: 'page $pageNumber scale');
    expect(control.partialFullSizes.last.height, closeTo(page.height * scale, 1), reason: 'page $pageNumber scale');
    expect(requested.width, inInclusiveRange((region.width * factor).floor(), (region.width * factor).ceil() + 128));
    expect(requested.height, inInclusiveRange((region.height * factor).floor(), (region.height * factor).ceil() + 128));
  }
}

int _renderCount(_TestDocument document) =>
    document.pages.fold(0, (sum, page) => sum + (page as _TestPage).renderControl.renderCount);

class _TestDocument extends PdfDocument {
  _TestDocument(
    int pageCount, {
    this.reloadError,
    this.replayedEvents = const [],
    this.emitCompletionOnProgressive = true,
    this.loadAllOnProgressive = true,
    this.unloadedPageHeight = 800,
    this.unloadedPageWidth = 600,
    this.firstPageSize,
    super.sourceName = 'test:priority',
  }) {
    _pages = List.generate(
      pageCount,
      (index) => _TestPage(
        this,
        index + 1,
        isLoaded: index == 0,
        width: index == 0 ? firstPageSize ?? 600 : unloadedPageWidth,
        height: index == 0 ? firstPageSize ?? 800 : unloadedPageHeight,
      ),
    );
  }

  final _events = StreamController<PdfDocumentEvent>.broadcast();
  final Object? reloadError;
  final List<_TestDocumentEvent> replayedEvents;
  final bool emitCompletionOnProgressive;
  final bool loadAllOnProgressive;
  final double unloadedPageHeight;
  final double unloadedPageWidth;
  final double? firstPageSize;
  Completer<void>? reloadGate;
  late List<PdfPage> _pages;
  final reloadRequests = <List<int>?>[];
  final renderOrder = <int>[];
  bool progressiveLoadingStarted = false;
  int? progressiveLoadingStartPageNumber;

  void reportMissingFonts() {
    _events.add(
      PdfDocumentMissingFontsEvent(this, const [
        PdfFontQuery(face: 'Missing Font', weight: 400, isItalic: false, charset: PdfFontCharset.ansi, pitchFamily: 0),
      ]),
    );
  }

  @override
  Stream<PdfDocumentEvent> get events async* {
    for (final event in replayedEvents) {
      switch (event) {
        case _TestDocumentEvent.loadComplete:
          yield PdfDocumentLoadCompleteEvent(this);
        case _TestDocumentEvent.missingFonts:
          yield PdfDocumentMissingFontsEvent(this, const []);
      }
    }
    yield* _events.stream;
  }

  @override
  bool get isEncrypted => false;

  @override
  PdfPermissions? get permissions => null;

  @override
  List<PdfPage> get pages => List.unmodifiable(_pages);

  @override
  set pages(List<PdfPage> value) => _pages = List.of(value);

  @override
  Future<void> dispose() => _events.close();

  @override
  Future<void> loadPagesProgressively<T>({
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    Duration loadUnitDuration = const Duration(milliseconds: 250),
    int? startPageNumber,
  }) async {
    progressiveLoadingStarted = true;
    progressiveLoadingStartPageNumber = startPageNumber;
    if (!loadAllOnProgressive) return;
    _loadPages([for (var pageNumber = 1; pageNumber <= _pages.length; pageNumber++) pageNumber]);
    await onPageLoadProgress?.call(_pages.length, _pages.length, data);
    if (emitCompletionOnProgressive) {
      _events.add(PdfDocumentLoadCompleteEvent(this));
    }
  }

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) async {
    reloadRequests.add(pageNumbersToReload?.toList());
    await reloadGate?.future;
    if (reloadError != null) throw reloadError!;
    final pageNumbers =
        pageNumbersToReload ?? [for (var pageNumber = 1; pageNumber <= _pages.length; pageNumber++) pageNumber];
    _loadPages(pageNumbers);
  }

  void loadPagesForTest(List<int> pageNumbers) => _loadPages(pageNumbers);

  void _loadPages(List<int> pageNumbers) {
    final changes = <int, PdfPageStatusChange>{};
    for (final pageNumber in pageNumbers) {
      if (_pages[pageNumber - 1].isLoaded) continue;
      final previousPage = _pages[pageNumber - 1] as _TestPage;
      final page = _TestPage(this, pageNumber, isLoaded: true, renderControl: previousPage.renderControl);
      _pages[pageNumber - 1] = page;
      changes[pageNumber] = PdfPageStatusChange.modified(page: page);
    }
    if (changes.isNotEmpty) {
      _events.add(PdfDocumentPageStatusChangedEvent(this, changes: changes));
    }
  }

  @override
  Future<List<PdfOutlineNode>> loadOutline() async => const [];

  @override
  bool isIdenticalDocumentHandle(Object? other) => identical(this, other);

  @override
  Future<bool> assemble() async => true;

  @override
  Future<Uint8List> encodePdf({bool incremental = false, bool removeSecurity = false}) async => Uint8List(0);

  @override
  Future<T> useNativeDocumentHandle<T>(FutureOr<T> Function(int nativeDocumentHandle) task) async => await task(0);
}

PdfViewerParams _sharedBudgetParams(PdfImageCacheBudget budget, {bool isVisible = true}) => PdfViewerParams(
  imageCacheBudget: budget,
  maxImageBytesCachedOnMemory: 48 * 1024 * 1024,
  isVisible: isVisible,
  sizeDelegateProvider: PdfViewerSizeDelegateProviderLegacy(calculateInitialZoom: (_, _, _, _) => 1),
  verticalCacheExtent: 1,
  horizontalCacheExtent: 0,
  getPageRenderingScale: (_, _, _, _) => 2,
  behaviorControlParams: const PdfViewerBehaviorControlParams(
    pageImageCachingDelay: Duration.zero,
    partialImageLoadingDelay: Duration.zero,
    trailingPageLoadingDelay: Duration.zero,
  ),
);

double _largePreviewScale(BuildContext context, PdfPage page, PdfViewerController controller, double scale) => 10;

class _GatedFontManager extends PdfFontManager {
  _GatedFontManager() : super(resolvers: const []);
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<PdfFontLoadResult> loadMissingFonts(
    Iterable<PdfFontQuery> queries, {
    PdfFontResolveContext context = const PdfFontResolveContext(),
    bool reloadFonts = true,
    PdfFontLoadProgressCallback? onProgress,
  }) async {
    started.complete();
    await release.future;
    return PdfFontLoadResult(
      loaded: [PdfLoadedFont(query: queries.first, targetFace: queries.first.face, length: 1)],
      unresolved: const [],
      failed: const [],
      fontsReloaded: true,
    );
  }
}

class _TestFontManager extends PdfFontManager {
  _TestFontManager() : super(resolvers: const []);

  int prepareCount = 0;

  @override
  Future<void> prepare({String? fontCachePath, List<String>? fontPaths}) async {
    prepareCount++;
  }
}

class _TestPage implements PdfPage {
  _TestPage(
    this.document,
    this.pageNumber, {
    required this.isLoaded,
    this.width = 600,
    this.height = 800,
    _TestPageRenderControl? renderControl,
  }) : renderControl = renderControl ?? _TestPageRenderControl();

  @override
  final PdfDocument document;

  @override
  final int pageNumber;

  @override
  final bool isLoaded;

  final _TestPageRenderControl renderControl;
  List<PdfLink> links = const [];

  @override
  final double width;

  @override
  final double height;

  @override
  PdfPageRotation get rotation => PdfPageRotation.none;

  @override
  PdfPageRenderCancellationToken createCancellationToken() => _TestCancellationToken();

  @override
  Future<List<PdfLink>> loadLinks({bool compact = false, bool enableAutoLinkDetection = true}) async {
    renderControl.linkLoadCount++;
    await renderControl.linkGate?.future;
    return links;
  }

  @override
  Future<List<PdfPageImageObject>> loadImages() async => const [];

  @override
  Future<PdfPageRawText?> loadText() async {
    renderControl.textLoadCount++;
    await renderControl.textGate?.future;
    return null;
  }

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
    if (!isLoaded && !renderControl.renderUnloaded) return null;
    (document as _TestDocument).renderOrder.add(pageNumber);
    renderControl.flags.add(flags);
    renderControl.lastCurve = PdfDarkModeToneCurve.current;
    renderControl.priorities.add(priority);
    renderControl.tokens.add(cancellationToken!);
    final imageWidth = width ?? fullWidth?.toInt() ?? this.width.toInt();
    final imageHeight = height ?? fullHeight?.toInt() ?? this.height.toInt();
    final size = Size(imageWidth.toDouble(), imageHeight.toDouble());
    renderControl.renderSizes.add(size);
    (width == null ? renderControl.previewSizes : renderControl.partialSizes).add(size);
    if (width != null) renderControl.partialFullSizes.add(Size(fullWidth!, fullHeight!));
    if (width == null) renderControl.previewPriorities.add(priority);
    await renderControl.beforeRender();
    // A timed render stops early when cancelled, as the native engine does.
    for (var waited = Duration.zero; waited < renderControl.renderDuration; waited += const Duration(milliseconds: 5)) {
      if (cancellationToken.isCanceled) return null;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    width == null ? renderControl.previewsDone++ : renderControl.partialsDone++;
    if (renderControl.renderAtRequestedSize) {
      final pixels = Uint8List(imageWidth * imageHeight * 4);
      for (var i = 0; i < pixels.length; i++) {
        pixels[i] = renderControl.bgra[i % 4];
      }
      return PdfImage.createFromBgraData(pixels, width: imageWidth, height: imageHeight);
    }
    return PdfImage.createFromBgraData(Uint8List.fromList(renderControl.bgra), width: 1, height: 1);
  }
}

class _TestPageRenderControl {
  PdfDarkModeToneCurve? lastCurve;
  final flags = <int>[];
  bool renderUnloaded = false;
  final priorities = <PdfPageRenderPriority?>[];
  final tokens = <PdfPageRenderCancellationToken>[];
  final renderSizes = <Size>[];
  final previewSizes = <Size>[];
  final previewPriorities = <PdfPageRenderPriority?>[];
  final partialSizes = <Size>[];
  final partialFullSizes = <Size>[];
  bool renderAtRequestedSize = false;
  Duration renderDuration = Duration.zero;
  int previewsDone = 0;
  int partialsDone = 0;
  List<int> bgra = [255, 255, 255, 255];
  Completer<void>? _gate;
  bool started = false;

  void block() => _gate = Completer<void>();

  void release() => _gate?.complete();

  Future<void> beforeRender() async {
    started = true;
    renderCount++;
    final gate = _gate;
    if (gate != null) await gate.future;
  }

  int renderCount = 0;
  int textLoadCount = 0;
  int linkLoadCount = 0;
  Completer<void>? textGate;
  Completer<void>? linkGate;
}

class _TestCancellationToken implements PdfPageRenderCancellationToken {
  bool _isCanceled = false;

  @override
  bool get isCanceled => _isCanceled;

  @override
  void cancel() => _isCanceled = true;
}

// The first page supplies short placeholders; later pages change the layout when measured.
Uint8List _pdfWithBrokenPages() {
  const pageCount = 12;
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${List.generate(pageCount, (i) => '${i + 3} 0 R').join(' ')}] /Count $pageCount >>',
    for (var i = 0; i < pageCount; i++)
      if ([1, 2, 5].contains(i))
        '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'
      else
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 ${i == 0 ? 400 : 800}] >>',
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    buffer.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = buffer.length;
  buffer.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(buffer.toString().codeUnits);
}

Uint8List _pdfWithTinyImageAndNormalPage() {
  final image = List.generate(8 * 8 * 3, (i) => i.isEven ? '00' : 'ff').join();
  const content = 'q 8 0 0 8 0 0 cm /Im0 Do Q';
  const normalContent = 'BT /F1 16 Tf 72 700 Td (Normal PDF page) Tj ET';
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 8 8] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 6 0 R >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 8 0 R >> >> /Contents 7 0 R >>',
    '<< /Type /XObject /Subtype /Image /Width 8 /Height 8 /ColorSpace /DeviceRGB /BitsPerComponent 8 '
        '/Filter /ASCIIHexDecode /Length ${image.length + 1} >>\nstream\n$image>\nendstream',
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    '<< /Length ${normalContent.length} >>\nstream\n$normalContent\nendstream',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    buffer.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = buffer.length;
  buffer.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(buffer.toString().codeUnits);
}

Future<void> _finishNativeDisposal(WidgetTester tester, PdfDocument document) async {
  // Native replies arrive outside fake time; disposal also resumes futures created by widget callbacks.
  var completed = false;
  final disposing = document.dispose().then((_) => completed = true);
  for (var i = 0; i < 100 && !completed; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(completed, isTrue, reason: 'native work and document disposal must complete before leaving fake time');
  await disposing;
}

void _registerForwardedPanZoomTests() {
  for (final enabled in [true, false]) {
    for (final canceled in [true, false]) {
      testWidgets('forwarded cumulative pan/zoom preserves focal movement, scale=$enabled cancel=$canceled', (
        tester,
      ) async {
        final document = _TestDocument(4);
        addTearDown(document.dispose);
        final controller = PdfViewerController();
        await tester.pumpWidget(
          MaterialApp(
            home: Padding(
              padding: const EdgeInsets.only(left: 40, top: 60),
              child: PdfViewer(
                PdfDocumentRefDirect(document, autoDispose: false),
                controller: controller,
                params: PdfViewerParams(scaleEnabled: enabled),
              ),
            ),
          ),
        );
        await _pumpPaintWork(tester);
        await controller.goToPage(pageNumber: 2, duration: Duration.zero);
        await controller.setZoom(controller.centerPosition, controller.currentZoom * 1.5, duration: Duration.zero);
        await tester.pump();
        final local = controller.viewSize.center(Offset.zero);
        final global = tester.getTopLeft(find.byType(PdfViewer)) + local;
        final documentPoint = controller.localToDocument(local);
        final initialZoom = controller.currentZoom;
        controller.handlePointerPanZoomEvent(PointerPanZoomStartEvent(position: global));
        for (final (pan, scale) in [
          (const Offset(12, -20), 1.3),
          (const Offset(24, -30), 1.1),
          (const Offset(30, -40), 1.0),
          (const Offset(36, -45), 1.0),
        ]) {
          controller.handlePointerPanZoomEvent(PointerPanZoomUpdateEvent(position: global, pan: pan, scale: scale));
          await tester.pump();
          expect(controller.currentZoom, closeTo(initialZoom * (enabled ? scale : 1), 0.000001));
          if (enabled || scale == 1) {
            expect((controller.documentToLocal(documentPoint) - local - pan).distance, lessThan(0.000001));
          }
        }
        controller.handlePointerPanZoomEvent(canceled ? const PointerCancelEvent() : const PointerPanZoomEndEvent());
        final endedMatrix = controller.value.clone();
        await tester.pump(const Duration(seconds: 1));
        expect(controller.value, endedMatrix);
        controller.handlePointerPanZoomEvent(PointerPanZoomStartEvent(position: global));
        controller.handlePointerPanZoomEvent(PointerPanZoomUpdateEvent(position: global, scale: 1.25));
        await tester.pump();
        expect(controller.currentZoom, closeTo(initialZoom * (enabled ? 1.25 : 1), 0.000001));
        controller.handlePointerPanZoomEvent(const PointerPanZoomEndEvent());
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 100));
      });
    }
  }
}

/// Test-only strategy wrapping a function. Identity equality, so only use it with a single
/// strategy instance per test.
class _FunctionLayout extends PdfPageLayoutStrategy {
  _FunctionLayout(this.layout);
  final PdfPageLayout Function(List<PdfPage> pages) layout;

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) => layout(context.pages);

  @override
  bool operator ==(Object other) => identical(this, other);

  @override
  int get hashCode => identityHashCode(this);
}

/// Every page laid out as a 1000x500 landscape rect with an 8.0 margin.
class _LandscapeLayout extends PdfPageLayoutStrategy {
  const _LandscapeLayout();
  static const _margin = 8.0;

  @override
  PdfPageLayout resolve(PdfPageLayoutContext context) {
    const pageSize = Size(1000, 500);
    return PdfPageLayout(
      pageLayouts: [for (final _ in context.pages) const Rect.fromLTWH(_margin, _margin, 1000, 500)],
      documentSize: Size(pageSize.width + _margin * 2, pageSize.height + _margin * 2),
      margin: _margin,
    );
  }

  @override
  bool operator ==(Object other) => other is _LandscapeLayout;

  @override
  int get hashCode => (_LandscapeLayout).hashCode;
}

/// Creates a delegate that extends a built-in one, as applications do to customize it; it counts the layout changes
/// it receives and leaves them to the built-in behavior.
class _ExtendedDelegateProvider extends PdfViewerSizeDelegateProvider {
  _ExtendedDelegateProvider({required this.smart});

  final bool smart;
  int layoutChanges = 0;

  @override
  PdfViewerSizeDelegate create() => smart ? _ExtendedSmartDelegate(this) : _ExtendedLegacyDelegate(this);

  @override
  bool operator ==(Object other) => identical(this, other);

  @override
  int get hashCode => identityHashCode(this);
}

class _ExtendedSmartDelegate extends PdfViewerSizeDelegateSmart {
  _ExtendedSmartDelegate(this.provider)
    : super(
        smartMaxScale: 1.3,
        maxScale: 8,
        minScale: 0.1,
        maxPagesVisible: 3,
        onePassRenderingScaleThreshold: 200 / 72,
      );

  final _ExtendedDelegateProvider provider;

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) {
    if (isLayoutChanged) provider.layoutChanges++;
    super.onLayoutUpdate(
      oldState: oldState,
      newState: newState,
      currentZoom: currentZoom,
      oldVisibleRect: oldVisibleRect,
      anchorPageNumber: anchorPageNumber,
      isLayoutChanged: isLayoutChanged,
      isViewSizeChanged: isViewSizeChanged,
    );
  }
}

class _ExtendedLegacyDelegate extends PdfViewerSizeDelegateLegacy {
  _ExtendedLegacyDelegate(this.provider)
    : super(
        maxScale: 8,
        minScale: 0.1,
        useAlternativeFitScaleAsMinScale: true,
        onePassRenderingScaleThreshold: 200 / 72,
        calculateInitialZoom: null,
      );

  final _ExtendedDelegateProvider provider;

  @override
  void onLayoutUpdate({
    required PdfViewerLayoutSnapshot oldState,
    required PdfViewerLayoutSnapshot newState,
    required double currentZoom,
    required Rect oldVisibleRect,
    required int? anchorPageNumber,
    required bool isLayoutChanged,
    required bool isViewSizeChanged,
  }) {
    if (isLayoutChanged) provider.layoutChanges++;
    super.onLayoutUpdate(
      oldState: oldState,
      newState: newState,
      currentZoom: currentZoom,
      oldVisibleRect: oldVisibleRect,
      anchorPageNumber: anchorPageNumber,
      isLayoutChanged: isLayoutChanged,
      isViewSizeChanged: isViewSizeChanged,
    );
  }
}
