import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

part 'measurement_cases.dart';

final binding = TestWidgetsFlutterBinding.ensureInitialized();

/// Preview scale used by every test; at a device pixel ratio of 1, zooms above it use partial images.
const _previewScale = 2.0;
double _fixedPreviewScale(BuildContext context, PdfPage page, PdfViewerController controller, double scale) =>
    _previewScale;

void main() {
  setUp(() => pdfrxInitialize());
  _measurementCases();

  _testWidgets('becomes ready only after the visible preview is rendered and painted', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..hold = (_) => true;
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.detached);

    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => renderer.calls.isNotEmpty);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    expect(recorder.states, isNot(contains(PdfVisibleRenderState.ready)));

    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(recorder.states.last, PdfVisibleRenderState.ready);
    expect(recorder.states.where((s) => s == PdfVisibleRenderState.ready).length, 1);
    expect(recorder.notifiedDuringFrame, isFalse);
    await _unmount(tester);
  });

  for (final zoom in [3.0, 8.0]) {
    _testWidgets('a preview shown while the ${zoom * 100}% partial image renders is not ready', (tester) async {
      final document = _FakeDocument([const Size(600, 800)]);
      addTearDown(document.dispose);
      final renderer = document.renderer;
      final controller = PdfViewerController();
      final recorder = _StateRecorder(controller);
      addTearDown(recorder.dispose);
      await tester.pumpWidget(_viewer(document, controller));
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

      renderer.hold = (call) => call.isPartial;
      await controller.setZoom(const Offset(400, 300), zoom, duration: Duration.zero);
      await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
      // The (complete) preview is still painted underneath, but it is not the final image at this zoom.
      await _pumpPaintWork(tester);
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);

      final partial = renderer.heldCalls.single;
      expect(partial.fullWidth, closeTo(600 * zoom, 1));
      renderer.completeAll();
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      expect(recorder.notifiedDuringFrame, isFalse);
      await _unmount(tester);
    });
  }

  _testWidgets('one pending visible page keeps the state pending while another is complete', (tester) async {
    // Two short pages are visible at once.
    final document = _FakeDocument([const Size(600, 200), const Size(600, 200), const Size(600, 200)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..hold = (call) => call.pageNumber == 2;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    await _pumpPaintWork(tester);
    expect(renderer.completedPageNumbers, contains(1));
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);

    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  _testWidgets('a render for an outdated zoom does not make the new zoom ready', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer;
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    renderer.hold = (call) => call.isPartial;
    await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    final stale = renderer.heldCalls.single;
    await controller.setZoom(const Offset(400, 300), 8, duration: Duration.zero);
    await _pumpUntil(tester, () => renderer.heldCalls.length == 2);
    expect(stale.token.isCanceled, isTrue);
    recorder.states.clear();

    stale.complete();
    await _pumpPaintWork(tester);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    expect(recorder.states, isNot(contains(PdfVisibleRenderState.ready)));

    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  _testWidgets('a render for a previous page does not make the newly shown page ready', (tester) async {
    final document = _FakeDocument([const Size(600, 800), const Size(600, 800), const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..hold = (_) => true;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, verticalCacheExtent: 0));
    await _pumpUntil(tester, () => renderer.heldCalls.any((call) => call.pageNumber == 1));

    await controller.goToPage(pageNumber: 3, anchor: PdfPageAnchor.center, duration: Duration.zero);
    await tester.pump();
    for (final call in renderer.heldCalls.where((call) => call.pageNumber == 1).toList()) {
      call.complete();
    }
    await _pumpPaintWork(tester);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);

    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(controller.pageNumber, 3);
    await _unmount(tester);
  });

  _testWidgets('scrolling and resizing leave the ready state immediately and return once repainted', (tester) async {
    final document = _FakeDocument([const Size(600, 800), const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    recorder.states.clear();
    controller.value = controller.value.clone()..translateByDouble(0, -40, 0, 1);
    // Outside a frame the change is reported synchronously, before anything is repainted.
    expect(recorder.states, [PdfVisibleRenderState.pending]);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    // At a partial-image zoom the visible part of the page changes with the viewport size.
    await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    final renderer = document.renderer..hold = (call) => call.isPartial;
    recorder.states.clear();
    await binding.setSurfaceSize(const Size(500, 700));
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    expect(recorder.states, isNot(contains(PdfVisibleRenderState.ready)));
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(recorder.notifiedDuringFrame, isFalse);
    await _unmount(tester);
  });

  _testWidgets('a resize that keeps the painted images valid stays ready', (tester) async {
    final document = _FakeDocument([const Size(600, 800), const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    final renders = document.renderer.calls.length;
    // The preview scale does not depend on the viewport, so the resized frame repaints the same complete previews.
    await binding.setSurfaceSize(const Size(780, 580));
    await tester.pump();
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.ready);
    expect(document.renderer.calls.length, renders);
    await _unmount(tester);
  });

  _testWidgets('the last page, a partially visible page, a rotated page, and an unusual size become ready', (
    tester,
  ) async {
    final document = _FakeDocument(
      [const Size(600, 800), const Size(1800, 90), const Size(600, 800)],
      rotations: {3: PdfPageRotation.clockwise90},
    );
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    await controller.goToPage(pageNumber: 3, duration: Duration.zero);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    final visible = controller.layout.pageLayouts[2].intersect(controller.visibleRect);
    expect(visible.isEmpty, isFalse);

    // Half of the wide page at a partial-image zoom.
    await controller.goToPage(pageNumber: 2, anchor: PdfPageAnchor.center, duration: Duration.zero);
    await controller.setZoom(controller.layout.pageLayouts[1].topLeft, 4, duration: Duration.zero);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(document.renderer.completedCalls.any((call) => call.isPartial && call.pageNumber == 2), isTrue);
    await _unmount(tester);
  });

  for (final outcome in [_Outcome.noImage, _Outcome.error]) {
    for (final partial in [false, true]) {
      _testWidgets('a ${partial ? 'partial' : 'preview'} render with ${outcome.name} stops after bounded retries', (
        tester,
      ) async {
        final document = _FakeDocument([const Size(600, 800)]);
        addTearDown(document.dispose);
        final renderer = document.renderer;
        final controller = PdfViewerController();
        if (partial) {
          await tester.pumpWidget(_viewer(document, controller));
          await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
          renderer.outcome = (call) => call.isPartial ? outcome : _Outcome.image;
          await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
        } else {
          renderer.outcome = (_) => outcome;
          await tester.pumpWidget(_viewer(document, controller));
        }
        final recorder = _StateRecorder(controller);
        addTearDown(recorder.dispose);
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
        // Reservation releases and unrelated repaints must not bypass the retry delays.
        recorder.states.clear();
        final firstAttempt = renderer.calls.where((call) => call.isPartial == partial).length;
        expect(firstAttempt, 1);
        for (var i = 0; i < 5; i++) {
          controller.invalidate();
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(renderer.calls.where((call) => call.isPartial == partial).length, firstAttempt);
        await _pumpUntil(tester, () => renderer.calls.where((call) => call.isPartial == partial).length == 3);
        for (var i = 0; i < 20; i++) {
          controller.invalidate();
          await tester.pump(const Duration(seconds: 1));
        }
        expect(renderer.calls.where((call) => call.isPartial == partial).length, 3);
        expect(recorder.states, isEmpty);
        expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);

        // Explicit retry recovers without replacing the document or successful images.
        renderer.outcome = null;
        controller.retryFailedRenderings();
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
        expect(renderer.calls.where((call) => call.isPartial == partial).length, 4);
        expect(recorder.notifiedDuringFrame, isFalse);
        await _unmount(tester);
      });
    }
  }

  for (final partial in [false, true]) {
    for (final leaveCacheExtent in [false, true]) {
      _testWidgets('an exhausted ${partial ? 'partial' : 'preview'} retry budget '
          '${leaveCacheExtent ? 'resets after leaving' : 'survives scrolling inside'} the cache extent', (
        tester,
      ) async {
        final document = _FakeDocument(List.filled(8, const Size(600, 800)));
        addTearDown(document.dispose);
        final renderer = document.renderer;
        _Outcome failFirstPage(_RenderCall call) =>
            call.pageNumber == 1 && call.isPartial == partial ? _Outcome.noImage : _Outcome.image;
        if (!partial) renderer.outcome = failFirstPage;
        final controller = PdfViewerController();
        final cacheExtent = leaveCacheExtent ? 0.0 : 10.0;
        await tester.pumpWidget(_viewer(document, controller, verticalCacheExtent: cacheExtent));
        if (partial) {
          await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
          renderer.outcome = failFirstPage;
          await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
        }
        int attempts() => renderer.calls.where((call) => call.pageNumber == 1 && call.isPartial == partial).length;
        await _pumpUntil(tester, () => attempts() == 3);
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
        final originalView = controller.value.clone();

        // Even if rendering would now succeed, ordinary repaints must respect the exhausted budget.
        renderer.outcome = null;
        for (var i = 0; i < 5; i++) {
          controller.invalidate();
          await tester.pump(const Duration(seconds: 1));
        }
        expect(attempts(), 3);
        expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);

        final destinationPage = leaveCacheExtent ? 8 : 2;
        await controller.goTo(
          controller.calcMatrixFor(controller.layout.pageLayouts[destinationPage - 1].center),
          duration: Duration.zero,
        );
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
        final firstPage = controller.layout.pageLayouts.first;
        expect(firstPage.overlaps(controller.visibleRect), isFalse);
        expect(
          firstPage.overlaps(controller.visibleRect.inflate(controller.visibleRect.height * cacheExtent)),
          !leaveCacheExtent,
        );
        expect(attempts(), 3);

        // Restore the exact matrix so the scale and partial-image target have not changed.
        await controller.goTo(originalView, duration: Duration.zero);
        if (leaveCacheExtent) {
          await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
          expect(attempts(), 4);
        } else {
          await _pumpPaintWork(tester);
          expect(attempts(), 3);
          expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);
        }
        await _unmount(tester);
      });
    }

    _testWidgets('leaving the cache extent cancels ${partial ? 'partial' : 'preview'} backoff and resets attempts', (
      tester,
    ) async {
      final document = _FakeDocument(List.filled(8, const Size(600, 800)));
      addTearDown(document.dispose);
      final renderer = document.renderer;
      _Outcome failFirstPage(_RenderCall call) =>
          call.pageNumber == 1 && call.isPartial == partial ? _Outcome.noImage : _Outcome.image;
      if (!partial) renderer.outcome = failFirstPage;
      final controller = PdfViewerController();
      await tester.pumpWidget(_viewer(document, controller, verticalCacheExtent: 0));
      if (partial) {
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
        renderer.outcome = failFirstPage;
        await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
      }
      int attempts() => renderer.calls.where((call) => call.pageNumber == 1 && call.isPartial == partial).length;
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
      expect(attempts(), 1);
      final originalView = controller.value.clone();

      await controller.goTo(
        controller.calcMatrixFor(controller.layout.pageLayouts.last.center),
        duration: Duration.zero,
      );
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      expect(controller.layout.pageLayouts.first.overlaps(controller.visibleRect), isFalse);
      await tester.pump(const Duration(seconds: 5));
      expect(attempts(), 1);

      // The still-failing target gets three new attempts on return, independent of the discarded attempt.
      await controller.goTo(originalView, duration: Duration.zero);
      await _pumpUntil(tester, () => attempts() == 4);
      for (var i = 0; i < 5; i++) {
        controller.invalidate();
        await tester.pump(const Duration(seconds: 1));
      }
      expect(attempts(), 4);
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.failed);
      await _unmount(tester);
    });

    _testWidgets('a transient ${partial ? 'partial' : 'preview'} failure recovers automatically', (tester) async {
      final document = _FakeDocument([const Size(600, 800)]);
      addTearDown(document.dispose);
      final renderer = document.renderer;
      final controller = PdfViewerController();
      if (partial) {
        await tester.pumpWidget(_viewer(document, controller));
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      }
      var failures = 0;
      renderer.outcome = (call) => call.isPartial == partial && failures++ < 1 ? _Outcome.noImage : _Outcome.image;
      if (partial) {
        await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
      } else {
        await tester.pumpWidget(_viewer(document, controller));
      }
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      expect(renderer.calls.where((call) => call.isPartial == partial).length, 2);
      await _unmount(tester);
    });
  }

  _testWidgets('a changed partial target gets a fresh retry budget', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    renderer.outcome = (call) => call.isPartial ? _Outcome.noImage : _Outcome.image;
    await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
    await _pumpUntil(tester, () => renderer.calls.where((call) => call.isPartial).length == 3);
    renderer.outcome = null;
    await controller.setZoom(const Offset(400, 300), 5, duration: Duration.zero);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(renderer.calls.where((call) => call.isPartial).length, 4);
    await _unmount(tester);
  });

  _testWidgets('visible failures do not bypass the retry delay of an offscreen prefetch', (tester) async {
    final document = _FakeDocument([const Size(600, 800), const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..outcome = (_) => _Outcome.noImage;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, verticalCacheExtent: 2));
    await _pumpUntil(tester, () => renderer.calls.any((call) => call.pageNumber == 2));
    expect(controller.layout.pageLayouts[1].overlaps(controller.visibleRect), isFalse);
    final attempts = renderer.calls.where((call) => call.pageNumber == 2).length;
    for (var i = 0; i < 5; i++) {
      controller.invalidate();
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(renderer.calls.where((call) => call.pageNumber == 2).length, attempts);
    await _unmount(tester);
  });

  _testWidgets('changed page content resets an exhausted render retry budget', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..outcome = (_) => _Outcome.error;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => renderer.calls.length == 3);
    renderer.outcome = null;
    document.replacePage(1, rotation: PdfPageRotation.none);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(renderer.calls.length, 4);
    await _unmount(tester);
  });

  _testWidgets('hiding cancels scheduled retries and showing starts a fresh request', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..outcome = (_) => _Outcome.noImage;
    final budget = PdfImageCacheBudget(maximumBytes: 4 << 20);
    addTearDown(budget.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, imageCacheBudget: budget, behavior: _noPreview));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
    final rendersBeforeHide = renderer.calls.length;
    await tester.pumpWidget(
      _viewer(document, controller, imageCacheBudget: budget, isVisible: false, behavior: _noPreview),
    );
    await tester.pump(const Duration(seconds: 5));
    expect(renderer.calls.length, rendersBeforeHide);
    expect(budget.pendingBytes, 0);
    renderer.outcome = null;
    await tester.pumpWidget(_viewer(document, controller, imageCacheBudget: budget, behavior: _noPreview));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(renderer.calls.length, rendersBeforeHide + 1);
    await _unmount(tester);
  });

  _testWidgets('unmounting cancels the retry timer and releases its image reservation', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..outcome = (_) => _Outcome.noImage;
    final budget = PdfImageCacheBudget(maximumBytes: 4 << 20);
    addTearDown(budget.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, imageCacheBudget: budget, behavior: _noPreview));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
    final rendersBeforeDispose = renderer.calls.length;
    await _unmount(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(renderer.calls.length, rendersBeforeDispose);
    expect(budget.pendingBytes, 0);
    expect(tester.takeException(), isNull);
  });

  _testWidgets('waiting for shared image budget is pending and does not consume render attempts', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final budget = PdfImageCacheBudget(maximumBytes: 4 << 20);
    addTearDown(budget.dispose);
    final reservation = budget.tryReserve(budget.maximumBytes)!;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, imageCacheBudget: budget, behavior: _noPreview));
    await _pumpUntil(tester, () => controller.isReady);
    for (var i = 0; i < 10; i++) {
      controller.invalidate();
      await tester.pump(const Duration(seconds: 1));
    }
    expect(document.renderer.calls, isEmpty);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    reservation.dispose();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(document.renderer.calls.length, 1);
    expect(budget.pendingBytes, 0);
    await _unmount(tester);
  });

  _testWidgets('repeated canceled renders do not exhaust the failure retry budget', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..hold = (_) => true;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    for (var attempt = 0; attempt < 4; attempt++) {
      await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
      final canceled = renderer.heldCalls.single;
      controller.releaseCachedImages(keepVisible: false);
      expect(canceled.token.isCanceled, isTrue);
      canceled.complete();
      await _pumpPaintWork(tester);
    }
    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(renderer.calls.length, 5);
    await _unmount(tester);
  });

  _testWidgets('a failure on one page does not hide a page that is still pending', (tester) async {
    final document = _FakeDocument([const Size(600, 200), const Size(600, 200), const Size(600, 200)]);
    addTearDown(document.dispose);
    final renderer = document.renderer
      ..outcome = ((call) => call.pageNumber == 1 ? _Outcome.noImage : _Outcome.image)
      ..hold = (call) => call.pageNumber == 2;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    await _pumpPaintWork(tester);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
    await _unmount(tester);
  });

  _testWidgets('a page whose size cannot be loaded fails instead of staying pending', (tester) async {
    final document = _FakeDocument([const Size(600, 800)], loaded: false, reloadError: StateError('broken'));
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      _viewer(
        document,
        controller,
        behavior: const PdfViewerBehaviorControlParams(
          loadPageDimensionsOnDemand: true,
          trailingPageLoadingDelay: Duration.zero,
        ),
      ),
    );
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
    await _unmount(tester);
  });

  _testWidgets('hiding reports hidden and showing again renders back to ready', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    final renders = document.renderer.calls.length;

    await tester.pumpWidget(_viewer(document, controller, isVisible: false));
    await tester.pump();
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.hidden);

    recorder.states.clear();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(recorder.states.first, PdfVisibleRenderState.pending);
    expect(document.renderer.calls.length, greaterThan(renders));
    expect(recorder.notifiedDuringFrame, isFalse);
    await _unmount(tester);
  });

  _testWidgets('releasing cached images and page changes make the state pending until re-rendered', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer;
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    renderer.hold = (_) => true;
    recorder.states.clear();
    controller.releaseCachedImages(keepVisible: false);
    expect(recorder.states, [PdfVisibleRenderState.pending]);
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    // A page whose geometry changes marks its image dirty; that alone leaves the ready state, before any repaint.
    renderer.hold = (_) => true;
    recorder.states.clear();
    document.replacePage(1, rotation: PdfPageRotation.clockwise180);
    // Deliver the document event (a microtask) without advancing time or pumping a frame.
    await Future<void>.value();
    await Future<void>.value();
    expect(recorder.states, [PdfVisibleRenderState.pending]);
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  _testWidgets('a replaced document is pending until its own pages are rendered', (tester) async {
    final first = _FakeDocument([const Size(600, 800)], sourceName: 'test:first');
    final second = _FakeDocument([const Size(600, 800)], sourceName: 'test:second');
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    first.renderer.hold = (_) => true;
    second.renderer.hold = (_) => true;
    await tester.pumpWidget(_viewer(first, controller));
    await _pumpUntil(tester, () => first.renderer.heldCalls.isNotEmpty);

    await tester.pumpWidget(_viewer(second, controller));
    // The first document's (cancelled) renders finish after it was replaced; the viewer starts rendering a page of
    // the new document once the cancelled render of the same page has drained.
    expect(first.renderer.heldCalls.every((call) => call.token.isCanceled), isTrue);
    first.renderer.completeAll();
    await _pumpUntil(tester, () => second.renderer.heldCalls.isNotEmpty);
    await _pumpPaintWork(tester);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    expect(recorder.states, isNot(contains(PdfVisibleRenderState.ready)));

    second.renderer.hold = null;
    second.renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    // Replacing a ready document leaves the ready state before the new document is painted.
    recorder.states.clear();
    first.renderer.hold = null;
    await tester.pumpWidget(_viewer(first, controller));
    expect(recorder.states.first, isNot(PdfVisibleRenderState.ready));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(recorder.notifiedDuringFrame, isFalse);
    await _unmount(tester);
  });

  for (final partial in [false, true]) {
    final kind = partial ? 'partial' : 'preview';
    _testWidgets('a document reloaded under the same key keeps painting the $kind image until re-rendered', (
      tester,
    ) async {
      final first = _FakeDocument([const Size(600, 800)])..renderer.color = _red;
      final second = _FakeDocument([const Size(600, 800)])..renderer.color = _blue;
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final ref = PdfDocumentRefDirect(first, autoDispose: false);
      final controller = PdfViewerController();
      final boundary = GlobalKey();
      final behavior = partial ? _noPreview : _viewerBehavior;
      var loadFinished = 0;
      await tester.pumpWidget(
        _viewer(
          first,
          controller,
          documentRef: ref,
          behavior: behavior,
          boundaryKey: boundary,
          onDocumentLoadFinished: (_, succeeded) => loadFinished++,
        ),
      );
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      await _pumpUntil(tester, () => loadFinished == 1);
      expect(await _centerColor(tester, boundary), _redRgb);

      // e.g. reopened after a missing font was registered, see PdfViewerController.associateFontManager.
      second.renderer.hold = (_) => true;
      ref.resolveListenable().setDocument(second);
      await _pumpUntil(tester, () => second.renderer.heldCalls.isNotEmpty);
      await _pumpPaintWork(tester);
      expect(controller.document, same(second));
      expect(second.renderer.heldCalls.every((call) => call.isPartial == partial), isTrue);
      // The kept image is only a placeholder: neither ready nor the image onDocumentLoadFinished waits for.
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
      expect(loadFinished, 1);
      expect(await _centerColor(tester, boundary), _redRgb);

      second.renderer.hold = null;
      second.renderer.completeAll();
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      await _pumpUntil(tester, () => loadFinished == 2);
      expect(await _centerColor(tester, boundary), _blueRgb);
      await _unmount(tester);
    });
  }

  _testWidgets('an exhausted replacement crop reveals the new preview', (tester) async {
    final first = _FakeDocument([const Size(600, 800)])..renderer.color = _red;
    final second = _FakeDocument([const Size(600, 800)]);
    second.renderer
      ..color = _blue
      ..hold = ((call) => call.isPartial)
      ..outcome = (call) => call.isPartial ? _Outcome.noImage : _Outcome.image;
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final ref = PdfDocumentRefDirect(first, autoDispose: false);
    final controller = PdfViewerController();
    final boundary = GlobalKey();
    var loadFinished = 0;
    await tester.pumpWidget(
      _viewer(
        first,
        controller,
        documentRef: ref,
        boundaryKey: boundary,
        onDocumentLoadFinished: (_, _) => loadFinished++,
      ),
    );
    await _pumpUntil(tester, () => loadFinished == 1);
    await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
    await _pumpUntil(tester, () => first.renderer.calls.any((call) => call.isPartial));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    final originalView = controller.value.clone();

    ref.resolveListenable().setDocument(second);
    await tester.pump();
    await controller.goTo(originalView, duration: Duration.zero);
    await _pumpUntil(tester, () => loadFinished == 2);

    for (var attempt = 0; attempt < 3; attempt++) {
      await _pumpUntil(tester, () => second.renderer.heldCalls.isNotEmpty);
      expect(await _centerColor(tester, boundary), _redRgb);
      second.renderer.heldCalls.single.complete();
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.failed);
    }
    await _pumpPaintWork(tester);
    expect(await _centerColor(tester, boundary), _blueRgb);
    expect(second.renderer.calls.where((call) => call.isPartial), hasLength(3));
    await _unmount(tester);
  });

  for (final change in ['key', 'page count', 'page size']) {
    _testWidgets('a document replaced with another $change does not keep painting the old images', (tester) async {
      final first = _FakeDocument([const Size(600, 800)])..renderer.color = _red;
      final second = _FakeDocument([
        change == 'page size' ? const Size(800, 600) : const Size(600, 800),
        if (change == 'page count') const Size(600, 800),
      ]);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final ref = PdfDocumentRefDirect(first, autoDispose: false);
      final controller = PdfViewerController();
      final boundary = GlobalKey();
      await tester.pumpWidget(_viewer(first, controller, documentRef: ref, boundaryKey: boundary));
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      expect(await _centerColor(tester, boundary), _redRgb);

      second.renderer.hold = (_) => true;
      if (change == 'key') {
        final otherRef = PdfDocumentRefDirect(second, autoDispose: false, key: PdfDocumentRefKey('test:other-key'));
        await tester.pumpWidget(_viewer(second, controller, documentRef: otherRef, boundaryKey: boundary));
      } else {
        ref.resolveListenable().setDocument(second);
      }
      await _pumpUntil(tester, () => second.renderer.heldCalls.isNotEmpty);
      await _pumpPaintWork(tester);
      expect(controller.document, same(second));
      expect(await _centerColor(tester, boundary), _whiteRgb);
      await _unmount(tester);
    });
  }

  _testWidgets('disposal detaches after the frame and a re-attached viewer reports to the same listeners', (
    tester,
  ) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    recorder.states.clear();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(recorder.states, [PdfVisibleRenderState.detached]);
    expect(recorder.notifiedDuringFrame, isFalse);

    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(recorder.states.last, PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  _testWidgets('a viewport that shows no page reports noVisiblePages', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, margin: 1000));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    controller.value = Matrix4.identity();
    await tester.pump();
    expect(controller.layout.pageLayouts.single.overlaps(controller.visibleRect), isFalse);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.noVisiblePages);
    await _unmount(tester);
  });

  _testWidgets('reading the state without listeners evaluates it on demand', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    controller.value = controller.value.clone()..translateByDouble(0, -40, 0, 1);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    await _unmount(tester);
  });

  _testWidgets('without page previews, the state waits for the partial image', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final renderer = document.renderer..hold = (_) => true;
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, behavior: _noPreview));
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    await _pumpPaintWork(tester);
    expect(renderer.calls.every((call) => call.isPartial), isTrue);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  _testWidgets('a strip of a page thinner than a pixel needs no partial image and does not fail', (tester) async {
    final document = _FakeDocument([const Size(2000, 2000), const Size(2000, 2000), const Size(2000, 2000)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, behavior: _noPreview));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    // Scroll so that 1.5 document units of page 3 are visible, which is less than a pixel at this zoom.
    final zoom = controller.currentZoom;
    expect(1.5 * zoom, lessThan(1));
    final bottom = controller.layout.pageLayouts[2].top + 1.5;
    final top = bottom - controller.viewSize.height / zoom;
    final matrix = controller.value.clone();
    matrix.setTranslationRaw(matrix.getTranslation().x, -top * zoom, 0);
    controller.value = matrix;
    await tester.pump();
    expect(controller.visibleRect.bottom, moreOrLessEquals(bottom, epsilon: 0.01));
    expect(controller.layout.pageLayouts[2].overlaps(controller.visibleRect), isTrue);
    await _pumpUntil(tester, () => controller.visibleRenderState.value != PdfVisibleRenderState.pending);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  _testWidgets('releasing cached images that keeps the visible ones stays ready', (tester) async {
    final document = _FakeDocument([const Size(600, 800), const Size(600, 800), const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    final renders = document.renderer.calls.where((call) => call.pageNumber == 1).length;
    recorder.states.clear();
    controller.releaseCachedImages();
    await _pumpPaintWork(tester);
    expect(recorder.states, isEmpty);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.ready);
    expect(document.renderer.calls.where((call) => call.pageNumber == 1).length, renders);
    await _unmount(tester);
  });

  for (final partial in [false, true]) {
    _testWidgets('on-demand metadata loading preserves a cached ${partial ? 'partial' : 'preview'}', (tester) async {
      final document = _MetadataDocument();
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      await tester.pumpWidget(
        _viewer(
          document,
          controller,
          behavior: const PdfViewerBehaviorControlParams(
            loadPageDimensionsOnDemand: true,
            pageImageCachingDelay: Duration.zero,
            partialImageLoadingDelay: Duration.zero,
            trailingPageLoadingDelay: Duration.zero,
          ),
        ),
      );
      await _pumpUntil(tester, () => document.renderer.completedCalls.isNotEmpty);
      await _pumpPaintWork(tester);
      if (partial) {
        await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
        await _pumpUntil(tester, () => document.renderer.completedCalls.any((call) => call.isPartial));
        await _pumpPaintWork(tester);
      }
      expect(document.metadataRequests, greaterThan(0));
      expect(document.pages.first.isLoaded, isFalse);
      final renders = document.renderer.calls.length;

      document.metadataGate.complete();
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      await _pumpPaintWork(tester);

      expect(document.pages.first.isLoaded, isTrue);
      expect(document.reloadRequests, 0);
      expect(document.renderer.calls, hasLength(renders));
      await _unmount(tester);
    });

    _testWidgets('metadata-only updates retain the same ${partial ? 'partial' : 'preview'} image', (tester) async {
      final document = _FakeDocument([const Size(600, 800)]);
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      await tester.pumpWidget(_viewer(document, controller));
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      if (partial) {
        await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      }
      final renders = document.renderer.calls.length;

      for (var i = 0; i < 100; i++) {
        document.replacePage(1, rotation: PdfPageRotation.none, isContentChanged: false);
      }
      await _pumpPaintWork(tester);

      expect(document.renderer.calls, hasLength(renders));
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.ready);
      await _unmount(tester);
    });

    _testWidgets('content change cancels an outdated ${partial ? 'partial' : 'preview'} rendering', (tester) async {
      final document = _FakeDocument([const Size(600, 800)]);
      addTearDown(document.dispose);
      final controller = PdfViewerController();
      await tester.pumpWidget(_viewer(document, controller));
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      if (partial) {
        await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      }
      final renderer = document.renderer..hold = (call) => call.isPartial == partial;
      document.replacePage(1, rotation: PdfPageRotation.none);
      await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
      final outdated = renderer.heldCalls.first;

      document.replacePage(1, rotation: PdfPageRotation.none);
      await tester.pump();
      expect(outdated.token.isCanceled, isTrue);
      outdated.complete();
      await _pumpPaintWork(tester);
      expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);

      renderer.hold = null;
      renderer.completeAll();
      await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
      await _unmount(tester);
    });
  }

  _testWidgets('a content update only rerenders its affected page', (tester) async {
    final document = _FakeDocument([const Size(600, 200), const Size(600, 200), const Size(600, 200)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => document.renderer.completedPageNumbers.containsAll([1, 2, 3]));
    await _pumpPaintWork(tester);
    final before = {
      for (var page = 1; page <= 3; page++) page: document.renderer.calls.where((c) => c.pageNumber == page).length,
    };

    document.replacePage(2, rotation: PdfPageRotation.none);
    await _pumpPaintWork(tester);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    for (var page = 1; page <= 3; page++) {
      expect(
        document.renderer.calls.where((c) => c.pageNumber == page),
        hasLength(before[page]! + (page == 2 ? 1 : 0)),
      );
    }
    await _unmount(tester);
  });

  _testWidgets('metadata-only geometry changes still invalidate rendered images', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    final renders = document.renderer.calls.length;

    document.replacePage(1, rotation: PdfPageRotation.clockwise180, isContentChanged: false);
    await _pumpPaintWork(tester);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    expect(document.renderer.calls, hasLength(renders + 1));
    await _unmount(tester);
  });

  _testWidgets('a shared image budget that bounds the rendering scale still becomes ready', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final budget = PdfImageCacheBudget(maximumBytes: 4 << 20);
    addTearDown(budget.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, imageCacheBudget: budget));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    await controller.setZoom(const Offset(400, 300), 3, duration: Duration.zero);
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(document.renderer.completedCalls.any((call) => call.isPartial), isTrue);
    await _unmount(tester);
  });

  _testWidgets('an animated page change is pending until the destination is painted', (tester) async {
    final document = _FakeDocument([const Size(600, 800), const Size(600, 800), const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(document, controller, verticalCacheExtent: 0));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    // Intermediate frames of the animation may legitimately be ready when their pages are already rendered, so
    // wait for the navigation to finish before waiting for the state.
    final renderer = document.renderer..hold = (call) => call.pageNumber == 3;
    var navigated = false;
    unawaited(
      controller
          .goToPage(pageNumber: 3, anchor: PdfPageAnchor.center, duration: const Duration(milliseconds: 200))
          .then((_) => navigated = true),
    );
    await _pumpUntil(tester, () => navigated);
    await _pumpUntil(tester, () => renderer.heldCalls.isNotEmpty);
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.pending);
    renderer.hold = null;
    renderer.completeAll();
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(controller.pageNumber, 3);
    await _unmount(tester);
  });

  _testWidgets('a document that fails to load after being shown reports detached', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final ref = PdfDocumentRefDirect(document, autoDispose: false);
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller, documentRef: ref));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    ref.resolveListenable().setError(StateError('document failed'));
    await tester.pump();
    expect(controller.visibleRenderState.value, PdfVisibleRenderState.detached);
    expect(recorder.states.last, PdfVisibleRenderState.detached);
    await _unmount(tester);
  });

  _testWidgets('a new document reference is not ready in the frame that applies it', (tester) async {
    final first = _FakeDocument([const Size(600, 800)], sourceName: 'test:first');
    final second = _FakeDocument([const Size(600, 800)], sourceName: 'test:second');
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(_viewer(first, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    // The previous document is still attached (and painted) during this frame; the new one resolves later.
    PdfVisibleRenderState? duringFrame;
    WidgetsBinding.instance.addPostFrameCallback((_) => duringFrame = controller.visibleRenderState.value);
    await tester.pumpWidget(_viewer(second, controller));
    expect(duringFrame, isNot(PdfVisibleRenderState.ready));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  _testWidgets('a new document reference that resolves to the shown document becomes ready again', (tester) async {
    final document = _FakeDocument([const Size(600, 800)]);
    addTearDown(document.dispose);
    final controller = PdfViewerController();
    final recorder = _StateRecorder(controller);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_viewer(document, controller));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);

    // Another reference (key) for the same document instance, already loaded elsewhere.
    final ref = PdfDocumentRefDirect(document, autoDispose: false, key: PdfDocumentRefKey('test:other-key'));
    ref.resolveListenable().load();
    await _pumpUntil(tester, () => identical(ref.resolveListenable().document, document));
    await tester.pumpWidget(_viewer(document, controller, documentRef: ref));
    await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
    expect(recorder.states.last, PdfVisibleRenderState.ready);
    await _unmount(tester);
  });

  // PDFium-rendered synthetic documents: when the state is ready, the captured viewport shows the page content.
  for (final fixture in _NativeFixture.values) {
    for (final zoom in [1.0, 3.0, 8.0]) {
      _testWidgets('PDFium ${fixture.name} page is painted when ready at ${zoom * 100}%', (tester) async {
        final document = (await tester.runAsync(
          () => PdfDocument.openData(fixture.build(), sourceName: '${fixture.name}.pdf', useProgressiveLoading: false),
        ))!;
        final controller = PdfViewerController();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: boundary,
              child: PdfViewer(
                PdfDocumentRefDirect(document),
                controller: controller,
                params: const PdfViewerParams(
                  backgroundColor: Colors.white,
                  behaviorControlParams: PdfViewerBehaviorControlParams(trailingPageLoadingDelay: Duration.zero),
                ),
              ),
            ),
          ),
        );
        await _pumpUntil(tester, () => controller.isReady, maxFrames: 200);
        await _pumpUntil(tester, () => controller.visibleRenderState.value == PdfVisibleRenderState.ready);
        if (zoom != 1.0) {
          final center = controller.layout.pageLayouts.first.center;
          await controller.goTo(controller.calcMatrixFor(center, zoom: zoom), duration: Duration.zero);
          expect(controller.visibleRenderState.value, isNot(PdfVisibleRenderState.ready));
          await _pumpUntil(
            tester,
            () => controller.visibleRenderState.value == PdfVisibleRenderState.ready,
            maxFrames: 200,
          );
          expect(controller.currentZoom, moreOrLessEquals(zoom, epsilon: 0.01));
        }

        final pixels = (await tester.runAsync(() => _capture(boundary)))!;
        expect(fixture.isRendered(pixels), isTrue, reason: 'viewport does not show the rendered page');

        await tester.pumpWidget(const SizedBox.shrink());
        await _finishNativeDisposal(tester, document);
      });
    }
  }
}

/// Synthetic, shareable PDF fixtures rendered by PDFium.
enum _NativeFixture {
  /// Lines of Helvetica text covering the whole page.
  text,

  /// A full-page red/blue checkerboard image, as in scanned documents.
  image;

  Uint8List build() => switch (this) {
    text => _buildPdf(
      resources: '<< /Font << /F1 5 0 R >> >>',
      content: [
        'BT /F1 24 Tf 26 TL 0 790 Td',
        for (var i = 0; i < 31; i++) "(MWMWMWMWMWMWMWMWMWMWMWMWMWMWMWMWMWMWMWMWMWMW) '",
        'ET',
      ].join('\n'),
      extraObject: '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    ),
    image => _buildPdf(
      resources: '<< /XObject << /Im1 5 0 R >> >>',
      content: 'q 600 0 0 800 0 0 cm /Im1 Do Q',
      extraObject: () {
        final hex = StringBuffer();
        for (var y = 0; y < 8; y++) {
          for (var x = 0; x < 8; x++) {
            hex.write((x + y).isEven ? 'ff0000' : '0000ff');
          }
        }
        hex.write('>');
        return '<< /Type /XObject /Subtype /Image /Width 8 /Height 8 /ColorSpace /DeviceRGB /BitsPerComponent 8 '
            '/Filter /ASCIIHexDecode /Length ${hex.length} >>\nstream\n$hex\nendstream';
      }(),
    ),
  };

  /// Whether the captured RGBA [pixels] show the page content rather than a blank page.
  bool isRendered(_Pixels pixels) {
    switch (this) {
      case text:
        // Glyphs are dark; a blank or missing page has none.
        return pixels.count((r, g, b) => r < 96 && g < 96 && b < 96) > pixels.length ~/ 50;
      case image:
        // Every page pixel is saturated red or blue; a white placeholder has neither.
        final center = pixels.at(pixels.width ~/ 2, pixels.height ~/ 2);
        return (center.r > 200 && center.g < 60 && center.b < 60) || (center.b > 200 && center.r < 60 && center.g < 60);
    }
  }
}

Uint8List _buildPdf({required String resources, required String content, required String extraObject}) {
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources $resources /Contents 4 0 R >>',
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    extraObject,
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

class _Pixels {
  _Pixels(this.rgba, this.width, this.height);
  final ByteData rgba;
  final int width;
  final int height;
  int get length => width * height;

  ({int r, int g, int b}) at(int x, int y) {
    final offset = (y * width + x) * 4;
    return (r: rgba.getUint8(offset), g: rgba.getUint8(offset + 1), b: rgba.getUint8(offset + 2));
  }

  int count(bool Function(int r, int g, int b) test) {
    var count = 0;
    for (var offset = 0; offset < length * 4; offset += 4) {
      if (test(rgba.getUint8(offset), rgba.getUint8(offset + 1), rgba.getUint8(offset + 2))) count++;
    }
    return count;
  }
}

Future<_Pixels> _capture(GlobalKey key) async {
  final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final image = await boundary.toImage();
  try {
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    return _Pixels(data, image.width, image.height);
  } finally {
    image.dispose();
  }
}

Future<void> _finishNativeDisposal(WidgetTester tester, PdfDocument document) async {
  // Native replies arrive outside fake time.
  var completed = false;
  final disposing = document.dispose().then((_) => completed = true);
  for (var i = 0; i < 100 && !completed; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(completed, isTrue);
  await disposing;
}

const _viewerBehavior = PdfViewerBehaviorControlParams(
  partialImageLoadingDelay: Duration.zero,
  pageImageCachingDelay: Duration.zero,
  trailingPageLoadingDelay: Duration.zero,
);

const _noPreview = PdfViewerBehaviorControlParams(
  enableLowResolutionPagePreview: false,
  partialImageLoadingDelay: Duration.zero,
  trailingPageLoadingDelay: Duration.zero,
);

/// Runs a widget test at a device pixel ratio of 1 in an 800x600 viewport.
void _testWidgets(String description, WidgetTesterCallback callback) {
  testWidgets(description, (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    await binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => binding.setSurfaceSize(null));
    await callback(tester);
  });
}

Widget _viewer(
  _FakeDocument document,
  PdfViewerController controller, {
  bool isVisible = true,
  PdfImageCacheBudget? imageCacheBudget,
  PdfDocumentRef? documentRef,
  double margin = 8,
  double verticalCacheExtent = 1.0,
  PdfViewerBehaviorControlParams behavior = _viewerBehavior,
  GlobalKey? boundaryKey,
  PdfDocumentLoadFinished? onDocumentLoadFinished,
}) {
  final viewer = PdfViewer(
    documentRef ?? PdfDocumentRefDirect(document, autoDispose: false),
    controller: controller,
    params: PdfViewerParams(
      isVisible: isVisible,
      imageCacheBudget: imageCacheBudget,
      layoutStrategy: SequentialPagesLayout(margin: margin, spacing: margin),
      verticalCacheExtent: verticalCacheExtent,
      getPageRenderingScale: _fixedPreviewScale,
      behaviorControlParams: behavior,
      onDocumentLoadFinished: onDocumentLoadFinished,
    ),
  );
  return MaterialApp(
    home: boundaryKey == null ? viewer : RepaintBoundary(key: boundaryKey, child: viewer),
  );
}

/// BGRA colors for [_FakeRenderer.color], and the RGB color [_centerColor] reads for each.
const _red = [0, 0, 255, 255];
const _blue = [255, 0, 0, 255];
const _redRgb = (r: 255, g: 0, b: 0);
const _blueRgb = (r: 0, g: 0, b: 255);
const _whiteRgb = (r: 255, g: 255, b: 255);

/// The color at the center of the 800x600 viewport, which shows the first page in the tests that use it.
Future<({int r, int g, int b})> _centerColor(WidgetTester tester, GlobalKey key) async {
  final pixels = (await tester.runAsync(() => _capture(key)))!;
  return pixels.at(pixels.width ~/ 2, pixels.height ~/ 2);
}

/// Pumps frames, letting image decoding (which runs outside fake time) make progress, until [condition] holds.
Future<void> _pumpUntil(WidgetTester tester, bool Function() condition, {int maxFrames = 100}) async {
  for (var i = 0; i < maxFrames; i++) {
    if (condition()) return;
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
  }
  expect(condition(), isTrue, reason: 'condition not reached within $maxFrames frames');
}

/// Pumps a fixed amount of frames for work that is expected *not* to change the outcome.
Future<void> _pumpPaintWork(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
  }
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 100));
}

class _StateRecorder {
  _StateRecorder(this.controller) {
    controller.visibleRenderState.addListener(_onChanged);
  }

  final PdfViewerController controller;
  final states = <PdfVisibleRenderState>[];
  bool notifiedDuringFrame = false;

  void _onChanged() {
    states.add(controller.visibleRenderState.value);
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) notifiedDuringFrame = true;
  }

  void dispose() => controller.visibleRenderState.removeListener(_onChanged);
}

enum _Outcome { image, noImage, error }

class _RenderCall {
  _RenderCall(this.pageNumber, this.token, {required this.isPartial, required this.fullWidth});
  final int pageNumber;
  final PdfPageRenderCancellationToken token;
  final bool isPartial;
  final double? fullWidth;
  final _completer = Completer<void>();
  bool get isCompleted => _completer.isCompleted;
  void complete() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

class _FakeRenderer {
  final calls = <_RenderCall>[];

  /// Calls matching this are held until completed by the test.
  bool Function(_RenderCall call)? hold;

  /// What a call produces; an image when null.
  _Outcome Function(_RenderCall call)? outcome;

  /// The BGRA color of the rendered images.
  List<int> color = const [255, 255, 255, 255];

  Iterable<_RenderCall> get heldCalls => calls.where((call) => !call.isCompleted);
  Iterable<_RenderCall> get completedCalls => calls.where((call) => call.isCompleted);
  Set<int> get completedPageNumbers => completedCalls.map((call) => call.pageNumber).toSet();

  void completeAll() {
    for (final call in calls.toList()) {
      call.complete();
    }
  }

  Future<PdfImage?> render(_RenderCall call) async {
    calls.add(call);
    if (hold?.call(call) != true) call.complete();
    await call._completer.future;
    switch (outcome?.call(call) ?? _Outcome.image) {
      case _Outcome.image:
        return PdfImage.createFromBgraData(Uint8List.fromList(color), width: 1, height: 1);
      case _Outcome.noImage:
        return null;
      case _Outcome.error:
        throw StateError('render failed');
    }
  }
}

class _FakeDocument extends PdfDocument {
  _FakeDocument(
    List<Size> sizes, {
    Map<int, PdfPageRotation> rotations = const {},
    bool loaded = true,
    this.reloadError,
    super.sourceName = 'test:visible-render-state',
  }) {
    _pages = [
      for (var i = 0; i < sizes.length; i++)
        _FakePage(this, i + 1, sizes[i], rotation: rotations[i + 1] ?? PdfPageRotation.none, isLoaded: loaded),
    ];
  }

  final renderer = _FakeRenderer();
  final Object? reloadError;
  final _events = StreamController<PdfDocumentEvent>.broadcast();
  late List<PdfPage> _pages;

  void replacePage(int pageNumber, {required PdfPageRotation rotation, bool isContentChanged = true}) {
    final old = _pages[pageNumber - 1] as _FakePage;
    final page = _FakePage(this, pageNumber, old.size, rotation: rotation, isLoaded: true);
    _pages[pageNumber - 1] = page;
    _events.add(
      PdfDocumentPageStatusChangedEvent(
        this,
        changes: {pageNumber: PdfPageStatusChange.modified(page: page, isContentChanged: isContentChanged)},
      ),
    );
  }

  @override
  Stream<PdfDocumentEvent> get events => _events.stream;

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
    await onPageLoadProgress?.call(_pages.length, _pages.length, data);
    _events.add(PdfDocumentLoadCompleteEvent(this));
  }

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) async {
    if (reloadError != null) throw reloadError!;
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

class _MetadataDocument extends _FakeDocument implements PdfPageMetadataLoader {
  _MetadataDocument() : super([const Size(600, 800)], loaded: false);

  final metadataGate = Completer<void>();
  int metadataRequests = 0;
  int reloadRequests = 0;

  @override
  Future<void> loadPageMetadata({required List<int> pageNumbers}) async {
    metadataRequests++;
    await metadataGate.future;
    for (final pageNumber in pageNumbers) {
      if (!_pages[pageNumber - 1].isLoaded) {
        replacePage(pageNumber, rotation: PdfPageRotation.none, isContentChanged: false);
      }
    }
  }

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) async => reloadRequests++;
}

class _FakePage implements PdfPage {
  _FakePage(this.document, this.pageNumber, this.size, {required this.rotation, required this.isLoaded});

  @override
  final _FakeDocument document;

  @override
  final int pageNumber;

  final Size size;

  @override
  final PdfPageRotation rotation;

  @override
  final bool isLoaded;

  @override
  double get width => size.width;

  @override
  double get height => size.height;

  @override
  PdfPageRenderCancellationToken createCancellationToken() => _FakeCancellationToken();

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
  }) => document.renderer.render(
    _RenderCall(pageNumber, cancellationToken!, isPartial: width != null, fullWidth: fullWidth),
  );
}

class _FakeCancellationToken implements PdfPageRenderCancellationToken {
  bool _isCanceled = false;

  @override
  bool get isCanceled => _isCanceled;

  @override
  void cancel() => _isCanceled = true;
}
