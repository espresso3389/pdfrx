import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx/src/widgets/interactive_viewer.dart' as pdfrx;

const double _kMinScale = 0.2;
const double _kMaxScale = 8.0;
const double _kStartScale = 1.24;

void main() {
  testWidgets('pinch zoom keeps its focal point near the end of a long document', (tester) async {
    final controller = TransformationController(Matrix4.identity()..translateByDouble(0, -199600, 0, 1));
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 400,
            height: 400,
            child: pdfrx.InteractiveViewer(
              constrained: false,
              minScale: 0.5,
              maxScale: 4,
              transformationController: controller,
              scrollPhysics: FixedOverscrollPhysics(),
              child: const SizedBox(width: 400, height: 200000),
            ),
          ),
        ),
      ),
    );

    const focalPoint = Offset(200, 200);
    final scenePointBefore = controller.toScene(focalPoint);
    final firstFinger = await tester.startGesture(const Offset(180, 200), pointer: 1);
    final secondFinger = await tester.startGesture(const Offset(220, 200), pointer: 2);
    await tester.pump();
    await firstFinger.moveTo(const Offset(160, 200));
    await secondFinger.moveTo(const Offset(240, 200));
    await tester.pump();

    final scenePointAfter = controller.toScene(focalPoint);
    expect(scenePointAfter.dy, moreOrLessEquals(scenePointBefore.dy, epsilon: 0.01));
    expect(controller.value.getMaxScaleOnAxis(), greaterThan(1));

    await firstFinger.up();
    await secondFinger.up();
  });

  group('a view moved between gesture updates', () {
    Future<TransformationController> pumpViewer(WidgetTester tester) async {
      final controller = TransformationController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 400,
              child: pdfrx.InteractiveViewer(
                constrained: false,
                minScale: 0.5,
                maxScale: 4,
                transformationController: controller,
                scrollPhysics: FixedOverscrollPhysics(),
                child: const SizedBox(width: 2000, height: 200000),
              ),
            ),
          ),
        ),
      );
      return controller;
    }

    // As when the viewer lays out its pages again and re-anchors the view.
    void moveView(TransformationController controller) {
      controller.value = controller.value.clone()..translateByDouble(-300, -500, 0, 1);
    }

    testWidgets('a pan keeps the moved view under the finger', (tester) async {
      final controller = await pumpViewer(tester);
      var finger = const Offset(200, 300);
      final gesture = await tester.startGesture(finger);
      for (var i = 0; i < 3; i++) {
        finger += const Offset(0, -40);
        await gesture.moveTo(finger);
        await tester.pump();
      }

      moveView(controller);
      final sceneUnderFinger = controller.toScene(finger);
      finger += const Offset(0, -20);
      await gesture.moveTo(finger);
      await tester.pump();

      final after = controller.toScene(finger);
      expect(after.dx, moreOrLessEquals(sceneUnderFinger.dx, epsilon: 0.01));
      expect(after.dy, moreOrLessEquals(sceneUnderFinger.dy, epsilon: 0.01));
      await gesture.up();
    });

    testWidgets('a pinch keeps the moved view under its focal point', (tester) async {
      final controller = await pumpViewer(tester);
      final firstFinger = await tester.startGesture(const Offset(180, 200), pointer: 1);
      final secondFinger = await tester.startGesture(const Offset(220, 200), pointer: 2);
      await tester.pump();
      await firstFinger.moveTo(const Offset(170, 200));
      await secondFinger.moveTo(const Offset(230, 200));
      await tester.pump();

      moveView(controller);
      const focalPoint = Offset(200, 200);
      final sceneAtFocalPoint = controller.toScene(focalPoint);
      await firstFinger.moveTo(const Offset(160, 200));
      await secondFinger.moveTo(const Offset(240, 200));
      await tester.pump();

      final after = controller.toScene(focalPoint);
      expect(after.dx, moreOrLessEquals(sceneAtFocalPoint.dx, epsilon: 0.01));
      expect(after.dy, moreOrLessEquals(sceneAtFocalPoint.dy, epsilon: 0.01));
      await firstFinger.up();
      await secondFinger.up();
    });
  });
  // Regression coverage for `scaleGestureSensitivity`.
  //
  // CONTRACT: the mapping is `release = start * ratio ^ sensitivity` for every
  // scale gesture handled by the widget's `GestureDetector` /
  // `ScaleGestureRecognizer`. That covers both touchscreen multi-pointer pinch
  // gestures (driven with real touch `TestGesture`s) and trackpad pan/zoom
  // (`PointerPanZoom*`) scale gestures. `1.0` reproduces the upstream mapping
  // exactly, `> 1.0` amplifies it and `0 < s < 1.0` dampens it.
  //
  // The scale is sampled after the last update and before any end event, so no
  // post-release fling contributes to the measured value. The parameter must NOT
  // affect the separate pointer-signal path (`PointerScaleEvent` / Ctrl+wheel ->
  // `scaleByPointerScale`); that is covered in the isolation group below.

  for (final alignment in [Alignment.topLeft, Alignment.center, Alignment.bottomRight]) {
    testWidgets('scroll physics preserves underflow alignment $alignment', (tester) async {
      final controller = TransformationController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 500,
              height: 500,
              child: pdfrx.InteractiveViewer(
                constrained: false,
                transformationController: controller,
                minScale: 0.1,
                maxScale: 4,
                scrollPhysics: const ClampingScrollPhysics(),
                underflowAlignment: alignment,
                child: const SizedBox(width: 100, height: 100),
              ),
            ),
          ),
        ),
      );
      await tester.sendEventToBinding(const PointerScaleEvent(position: Offset(400, 300), scale: 2));
      await tester.pump();
      final translation = controller.value.getTranslation();
      expect(translation.x, closeTo(300 * (alignment.x + 1) / 2, 0.01));
      expect(translation.y, closeTo(300 * (alignment.y + 1) / 2, 0.01));
    });
  }
  group('scaleGestureSensitivity - touch pinch', () {
    testWidgets('applies the configured exponent to an actual touch pinch', (tester) async {
      const spread = 1.8;
      final plain = await _measureTouchScale(tester, sensitivity: 1.0, spread: spread);
      final amplified = await _measureTouchScale(tester, sensitivity: 1.5, spread: spread);
      final damped = await _measureTouchScale(tester, sensitivity: 0.5, spread: spread);

      expect(plain, greaterThan(_kStartScale), reason: 'the touch pinch must scale up from the start scale');
      expect(amplified, greaterThan(plain), reason: 'sensitivity > 1 must amplify an actual touch pinch');
      expect(damped, lessThan(plain), reason: '0 < sensitivity < 1 must dampen an actual touch pinch');

      // The gesture ratio is independent of the parameter, so it is recovered
      // from the sensitivity-1.0 run and checked against the exponent mapping.
      final ratio = plain / _kStartScale;
      expect(ratio, greaterThan(1.0));
      expect(amplified, closeTo(_kStartScale * math.pow(ratio, 1.5).toDouble(), 1e-9));
      expect(damped, closeTo(_kStartScale * math.pow(ratio, 0.5).toDouble(), 1e-9));
    });
  });

  group('scaleGestureSensitivity - trackpad pan/zoom scale gesture (PointerPanZoom)', () {
    testWidgets('1.0 reproduces the upstream live mapping', (tester) async {
      final release = await _measureTrackpadScale(tester, sensitivity: 1.0, ratio: 1.3);
      expect(release, closeTo(_kStartScale * 1.3, 1e-9));
    });

    testWidgets('a value greater than 1.0 amplifies the scale gesture', (tester) async {
      const ratio = 1.3;
      final plain = await _measureTrackpadScale(tester, sensitivity: 1.0, ratio: ratio);
      final amplified = await _measureTrackpadScale(tester, sensitivity: 1.5, ratio: ratio);

      expect(amplified, greaterThan(plain), reason: 'sensitivity > 1 must amplify the scale gesture');
      expect(
        amplified,
        closeTo(_kStartScale * math.pow(ratio, 1.5).toDouble(), 1e-9),
        reason: 'the mapping must be start * ratio ^ sensitivity',
      );
    });

    testWidgets('a value between 0 and 1 dampens the scale gesture', (tester) async {
      const ratio = 1.3;
      final plain = await _measureTrackpadScale(tester, sensitivity: 1.0, ratio: ratio);
      final damped = await _measureTrackpadScale(tester, sensitivity: 0.5, ratio: ratio);

      expect(damped, lessThan(plain), reason: '0 < sensitivity < 1 must dampen the scale gesture');
      expect(damped, closeTo(_kStartScale * math.pow(ratio, 0.5).toDouble(), 1e-9));
    });

    testWidgets('the mapping is reciprocal for pinch-in and pinch-out', (tester) async {
      const ratio = 1.3;
      final outward = await _measureTrackpadScale(tester, sensitivity: 1.5, ratio: ratio);
      final inward = await _measureTrackpadScale(tester, sensitivity: 1.5, ratio: 1 / ratio);

      expect(outward, greaterThan(_kStartScale));
      expect(inward, lessThan(_kStartScale));
      // f(x) * f(1/x) == startScale^2 because the mapping is an exponent.
      expect(outward * inward, closeTo(_kStartScale * _kStartScale, 1e-9));
    });
  });

  group('scaleGestureSensitivity - isolation', () {
    for (final sensitivity in [0.5, 1.5]) {
      testWidgets('respects zoom limits with sensitivity $sensitivity', (tester) async {
        final inward = await _measureTrackpadScale(tester, sensitivity: sensitivity, ratio: 0.001);
        final outward = await _measureTrackpadScale(tester, sensitivity: sensitivity, ratio: 100);
        expect(inward, closeTo(_kMinScale, 1e-9));
        expect(outward, closeTo(_kMaxScale, 1e-9));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('leaves panning unaffected', (tester) async {
      final plain = await _measurePanTranslation(tester, sensitivity: 1.0);
      final amplified = await _measurePanTranslation(tester, sensitivity: 1.5);
      expect(amplified, plain);
    });

    testWidgets('does not alter the PointerScaleEvent pointer-signal path', (tester) async {
      final plain = await _measurePointerScale(tester, sensitivity: 1.0);
      final amplified = await _measurePointerScale(tester, sensitivity: 1.5);

      expect(amplified, plain, reason: 'the pointer-signal path must ignore scaleGestureSensitivity');
      expect(plain, closeTo(_kStartScale * 1.2, 1e-9));
    });

    testWidgets('PointerScaleEvent with scrollPhysics scales and clamps to boundaryMargin', (tester) async {
      final controller = TransformationController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 500,
              height: 500,
              child: pdfrx.InteractiveViewer(
                transformationController: controller,
                constrained: false,
                minScale: 0.5,
                maxScale: 4.0,
                scrollPhysics: const ClampingScrollPhysics(),
                boundaryMargin: EdgeInsets.zero,
                child: const SizedBox(width: 500, height: 500),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.sendEventToBinding(
        PointerScaleEvent(timeStamp: Duration.zero, device: _nextId++, position: const Offset(250, 250), scale: 1.5),
      );
      await tester.pump(const Duration(milliseconds: 4));

      expect(controller.value.getMaxScaleOnAxis(), closeTo(1.5, 1e-4));
      final trans = controller.value.getTranslation();
      expect(trans.x, lessThanOrEqualTo(0.01));
      expect(trans.x, greaterThanOrEqualTo(-250.0 - 0.01));
    });
  });

  group('scaleGestureSensitivity validation', () {
    test('InteractiveViewer accepts any positive finite value', () {
      for (final good in <double>[0.25, 0.5, 1.0, 1.5, 3.0]) {
        expect(
          () => pdfrx.InteractiveViewer(scaleGestureSensitivity: good, child: const SizedBox()),
          returnsNormally,
          reason: 'scaleGestureSensitivity=$good must be accepted',
        );
      }
    });

    test('InteractiveViewer rejects zero, negative, NaN and infinity', () {
      for (final bad in <double>[0.0, -1.0, double.nan, double.infinity, double.negativeInfinity]) {
        expect(
          () => pdfrx.InteractiveViewer(scaleGestureSensitivity: bad, child: const SizedBox()),
          throwsAssertionError,
          reason: 'scaleGestureSensitivity=$bad must be rejected',
        );
      }
    });

    test('PdfViewerParams defaults to 1.0 and rejects invalid values', () {
      expect(const PdfViewerParams().scaleGestureSensitivity, 1.0);
      for (final bad in <double>[0.0, -1.0, double.nan, double.infinity]) {
        expect(
          () => PdfViewerParams(scaleGestureSensitivity: bad),
          throwsAssertionError,
          reason: 'PdfViewerParams.scaleGestureSensitivity=$bad must be rejected',
        );
      }
    });
  });

  group('pinch that drags the content with it', () {
    // A pinch moves the content with its focal point; that must respect the scroll physics as a
    // drag does, however the gesture is classified.
    Future<double> pinchAndDragDown(WidgetTester tester, ScrollPhysics physics) async {
      final controller = TransformationController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 400,
              child: pdfrx.InteractiveViewer(
                constrained: false,
                minScale: 0.5,
                maxScale: 4,
                transformationController: controller,
                scrollPhysics: physics,
                child: const SizedBox(width: 400, height: 2000),
              ),
            ),
          ),
        ),
      );
      const start = Offset(200, 100);
      final first = await tester.startGesture(start.translate(-50, 0), pointer: 1);
      final second = await tester.startGesture(start.translate(50, 0), pointer: 2);
      await tester.pump(const Duration(milliseconds: 16));
      // Spread the fingers (a clear pinch, zooming in) while moving them 250 pixels down.
      for (var i = 1; i <= 25; i++) {
        await first.moveTo(start.translate(-50.0 - 2 * i, 10.0 * i));
        await second.moveTo(start.translate(50.0 + 2 * i, 10.0 * i));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.value.getMaxScaleOnAxis(), greaterThan(1.3));
      final overscroll = controller.value.getTranslation().y;
      await first.up();
      await second.up();
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(controller.value.getTranslation().y, moreOrLessEquals(0, epsilon: 0.5), reason: 'back in bounds');
      return overscroll;
    }

    testWidgets('stays in bounds with ClampingScrollPhysics', (tester) async {
      expect(await pinchAndDragDown(tester, const ClampingScrollPhysics()), moreOrLessEquals(0, epsilon: 0.01));
    });

    testWidgets('overscrolls no further than FixedOverscrollPhysics allows', (tester) async {
      final overscroll = await pinchAndDragDown(tester, const FixedOverscrollPhysics(maxOverscroll: 80));
      expect(overscroll, moreOrLessEquals(80, epsilon: 0.01));
    });

    testWidgets('overscrolls with BouncingScrollPhysics', (tester) async {
      expect(await pinchAndDragDown(tester, const BouncingScrollPhysics()), greaterThan(100));
    });
  });

  // #677: at the end of a long document, the scene position under the fingers is huge; the bounds
  // of a pinch must be worked out in viewport pixels, or the view jumps by pages.
  testWidgets('pinch at the end of a long document does not jump (FixedOverscrollPhysics)', (tester) async {
    final controller = TransformationController();
    addTearDown(controller.dispose);
    const contentHeight = 200000.0;
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 400,
            height: 400,
            child: pdfrx.InteractiveViewer(
              constrained: false,
              minScale: 0.5,
              maxScale: 4,
              transformationController: controller,
              scrollPhysics: const FixedOverscrollPhysics(),
              child: const SizedBox(width: 400, height: contentHeight),
            ),
          ),
        ),
      ),
    );
    // The bottom of the content at the bottom of the view.
    controller.value = Matrix4.identity()..translateByDouble(0, -(contentHeight - 400), 0, 1);
    await tester.pump();

    const focalPoint = Offset(200, 200);
    Future<void> pinch(double fromHalf, double toHalf, void Function() afterEachStep) async {
      final first = await tester.startGesture(focalPoint.translate(-fromHalf, 0), pointer: 1);
      final second = await tester.startGesture(focalPoint.translate(fromHalf, 0), pointer: 2);
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 20; i++) {
        final half = fromHalf + (toHalf - fromHalf) * i / 20;
        await first.moveTo(focalPoint.translate(-half, 0));
        await second.moveTo(focalPoint.translate(half, 0));
        await tester.pump(const Duration(milliseconds: 16));
        afterEachStep();
      }
      await first.up();
      await second.up();
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    // Zoom in: the content under the fingers stays there.
    final sceneBefore = controller.toScene(focalPoint);
    await pinch(40, 120, () {
      expect(controller.toScene(focalPoint).dy, moreOrLessEquals(sceneBefore.dy, epsilon: 0.01));
    });
    expect(controller.value.getMaxScaleOnAxis(), greaterThan(1.5));

    // Zoom back out past where it started: the view stays at the end of the content, never further
    // from it than the overscroll that the physics allows.
    await pinch(120, 30, () {
      final scale = controller.value.getMaxScaleOnAxis();
      final contentBottomInView = contentHeight * scale + controller.value.getTranslation().y;
      expect(contentBottomInView, greaterThan(400 - 200 - 0.01));
    });
    final scale = controller.value.getMaxScaleOnAxis();
    expect(contentHeight * scale + controller.value.getTranslation().y, moreOrLessEquals(400, epsilon: 0.5));
  });

  group('mouse wheel pointer signal', () {
    Future<({int viewer, int overlay})> sendWheel(WidgetTester tester, {required bool withOverlay}) async {
      var viewer = 0;
      var overlay = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: [
              pdfrx.InteractiveViewer(
                constrained: false,
                onWheelDelta: (_) => viewer++,
                child: const SizedBox(width: 2000, height: 2000),
              ),
              if (withOverlay)
                Positioned.fill(
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerSignal: (event) =>
                        GestureBinding.instance.pointerSignalResolver.register(event, (_) => overlay++),
                  ),
                ),
            ],
          ),
        ),
      );
      await tester.sendEventToBinding(
        const PointerScrollEvent(position: Offset(100, 100), scrollDelta: Offset(0, 100)),
      );
      return (viewer: viewer, overlay: overlay);
    }

    testWidgets('is handled by the viewer when nothing else claims it', (tester) async {
      expect(await sendWheel(tester, withOverlay: false), (viewer: 1, overlay: 0));
    });

    testWidgets('is left for an ancestor when the viewer would ignore it', (tester) async {
      Future<int> ancestorCount({required bool ignored}) async {
        var ancestor = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Listener(
              onPointerSignal: (event) =>
                  GestureBinding.instance.pointerSignalResolver.register(event, (_) => ancestor++),
              child: pdfrx.InteractiveViewer(
                constrained: false,
                onWheelDelta: (_) {},
                ignoresWheelDelta: (_) => ignored,
                child: const SizedBox(width: 2000, height: 2000),
              ),
            ),
          ),
        );
        await tester.sendEventToBinding(
          const PointerScrollEvent(position: Offset(100, 100), scrollDelta: Offset(0, 100)),
        );
        return ancestor;
      }

      expect(await ancestorCount(ignored: false), 0);
      expect(await ancestorCount(ignored: true), 1);
    });

    testWidgets('is handled once, by a deeper handler that claims it through the resolver', (tester) async {
      expect(await sendWheel(tester, withOverlay: true), (viewer: 0, overlay: 1));
    });
  });

  group('Matrix invertibility and zero-distance pinch protection (#690)', () {
    testWidgets('pinch fingers together to distance 0 does not crash and keeps matrix invertible', (tester) async {
      final controller = TransformationController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 400,
              child: pdfrx.InteractiveViewer(
                constrained: false,
                minScale: 0.5,
                maxScale: 4.0,
                transformationController: controller,
                scrollPhysics: FixedOverscrollPhysics(),
                child: const SizedBox(width: 400, height: 400),
              ),
            ),
          ),
        ),
      );

      final firstFinger = await tester.startGesture(const Offset(180, 200), pointer: 1);
      final secondFinger = await tester.startGesture(const Offset(220, 200), pointer: 2);
      await tester.pump();

      // Move fingers to the exact same point (distance = 0, scale = 0)
      await firstFinger.moveTo(const Offset(200, 200));
      await secondFinger.moveTo(const Offset(200, 200));
      await tester.pump();

      // Separate fingers again
      await firstFinger.moveTo(const Offset(180, 200));
      await secondFinger.moveTo(const Offset(220, 200));
      await tester.pump();

      await firstFinger.up();
      await secondFinger.up();
      await tester.pumpAndSettle();

      final det = controller.value.determinant();
      expect(det.isFinite, isTrue);
      expect(det, isNot(0.0));
      expect(() => controller.toScene(const Offset(200, 200)), returnsNormally);
    });

    testWidgets('trackpad pan/zoom event with zero or tiny scale does not corrupt matrix', (tester) async {
      final controller = TransformationController();
      addTearDown(controller.dispose);

      final viewerKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 400,
              height: 400,
              child: pdfrx.InteractiveViewer(
                key: viewerKey,
                constrained: false,
                minScale: 0.5,
                maxScale: 4.0,
                transformationController: controller,
                child: const SizedBox(width: 400, height: 400),
              ),
            ),
          ),
        ),
      );

      const device = 101;
      const position = Offset(200, 200);

      // Start gesture
      await tester.sendEventToBinding(
        PointerPanZoomStartEvent(device: device, pointer: device, position: position, timeStamp: Duration.zero),
      );
      await tester.pump();

      await tester.sendEventToBinding(
        const PointerPanZoomUpdateEvent(device: device, pointer: device, position: position, scale: 1.5),
      );
      await tester.pump();
      final beforeZero = controller.value.clone();
      // Send update with scale 0.0
      await tester.sendEventToBinding(
        PointerPanZoomUpdateEvent(
          device: device,
          pointer: device,
          position: position,
          scale: 0.0,
          pan: Offset.zero,
          panDelta: Offset.zero,
          rotation: 0,
          timeStamp: const Duration(milliseconds: 16),
        ),
      );
      await tester.pump();

      expect(controller.value, beforeZero);
      // Send update with very small scale
      await tester.sendEventToBinding(
        PointerPanZoomUpdateEvent(
          device: device,
          pointer: device,
          position: position,
          scale: 1e-6,
          pan: Offset.zero,
          panDelta: Offset.zero,
          rotation: 0,
          timeStamp: const Duration(milliseconds: 32),
        ),
      );
      await tester.pump();

      await tester.sendEventToBinding(
        PointerPanZoomEndEvent(
          device: device,
          pointer: device,
          position: position,
          timeStamp: const Duration(milliseconds: 48),
        ),
      );
      await tester.pumpAndSettle();

      final det = controller.value.determinant();
      expect(det.isFinite, isTrue);
      expect(det, isNot(0.0));
      expect(() => controller.toScene(const Offset(200, 200)), returnsNormally);
    });
  });
}

/// Pumps an [pdfrx.InteractiveViewer] that can scale between [_kMinScale] and
/// [_kMaxScale] with an infinite boundary margin.
Future<void> _pumpPinchViewer(
  WidgetTester tester,
  TransformationController controller, {
  required double sensitivity,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(800, 800);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 700,
            height: 700,
            child: pdfrx.InteractiveViewer(
              key: ValueKey<int>(_nextId++),
              transformationController: controller,
              constrained: false,
              minScale: _kMinScale,
              maxScale: _kMaxScale,
              scaleGestureSensitivity: sensitivity,
              boundaryMargin: const EdgeInsets.all(double.infinity),
              child: const SizedBox(width: 600, height: 800),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Drives a real touchscreen multi-pointer pinch with two touch pointers, ending
/// with separation `initialSeparation * spread`, and returns the scale sampled
/// after the last move (before any end event).
Future<double> _measureTouchScale(WidgetTester tester, {required double sensitivity, required double spread}) async {
  final controller = TransformationController();
  addTearDown(controller.dispose);

  await _pumpPinchViewer(tester, controller, sensitivity: sensitivity);
  controller.value = Matrix4.identity()..scaleByDouble(_kStartScale, _kStartScale, _kStartScale, 1);
  await tester.pump();

  const center = Offset(400, 400);
  const halfSpan = 60.0;
  final firstFinger = await tester.startGesture(Offset(center.dx - halfSpan, center.dy), pointer: _nextId++);
  final secondFinger = await tester.startGesture(Offset(center.dx + halfSpan, center.dy), pointer: _nextId++);
  await tester.pump();

  await firstFinger.moveTo(Offset(center.dx - halfSpan * spread, center.dy));
  await secondFinger.moveTo(Offset(center.dx + halfSpan * spread, center.dy));
  await tester.pump();

  final release = controller.value.getMaxScaleOnAxis();

  await firstFinger.up();
  await secondFinger.up();
  await tester.pump(const Duration(milliseconds: 4));
  return release;
}

/// Drives a deterministic trackpad pan/zoom (`PointerPanZoom*`) scale gesture
/// with an explicit scale ratio and returns the scale after the last update
/// (before any end event, so no post-release fling is involved).
Future<double> _measureTrackpadScale(WidgetTester tester, {required double sensitivity, required double ratio}) async {
  final controller = TransformationController();
  addTearDown(controller.dispose);

  await _pumpPinchViewer(tester, controller, sensitivity: sensitivity);
  controller.value = Matrix4.identity()..scaleByDouble(_kStartScale, _kStartScale, _kStartScale, 1);
  await tester.pump();

  const position = Offset(400, 400);
  final device = _nextId++;
  var timeStamp = Duration.zero;
  await tester.sendEventToBinding(
    PointerPanZoomStartEvent(device: device, pointer: device, position: position, timeStamp: timeStamp),
  );
  for (var i = 0; i <= 10; i++) {
    final scale = 1.0 + (ratio - 1.0) * (i / 10);
    await tester.sendEventToBinding(
      PointerPanZoomUpdateEvent(
        device: device,
        pointer: device,
        position: position,
        pan: Offset.zero,
        panDelta: Offset.zero,
        scale: scale,
        rotation: 0,
        timeStamp: timeStamp,
      ),
    );
    timeStamp += const Duration(milliseconds: 16);
    await tester.pump(const Duration(milliseconds: 4));
  }

  final release = controller.value.getMaxScaleOnAxis();

  await tester.sendEventToBinding(
    PointerPanZoomEndEvent(device: device, pointer: device, position: position, timeStamp: timeStamp),
  );
  await tester.pump(const Duration(milliseconds: 4));
  return release;
}

/// Drives a deterministic trackpad pan (scale `1.0`) via `PointerPanZoom` and
/// returns the resulting vertical translation (sampled before the end event).
Future<double> _measurePanTranslation(WidgetTester tester, {required double sensitivity}) async {
  final controller = TransformationController();
  addTearDown(controller.dispose);

  await _pumpPinchViewer(tester, controller, sensitivity: sensitivity);

  const position = Offset(400, 400);
  final device = _nextId++;
  var timeStamp = Duration.zero;
  await tester.sendEventToBinding(
    PointerPanZoomStartEvent(device: device, pointer: device, position: position, timeStamp: timeStamp),
  );
  for (var i = 1; i <= 10; i++) {
    timeStamp += const Duration(milliseconds: 16);
    await tester.sendEventToBinding(
      PointerPanZoomUpdateEvent(
        device: device,
        pointer: device,
        position: position,
        pan: Offset(0, -12.0 * i),
        panDelta: const Offset(0, -12),
        scale: 1.0,
        rotation: 0,
        timeStamp: timeStamp,
      ),
    );
    await tester.pump(const Duration(milliseconds: 4));
  }

  final translation = controller.value.getTranslation().y;

  await tester.sendEventToBinding(
    PointerPanZoomEndEvent(device: device, pointer: device, position: position, timeStamp: timeStamp),
  );
  await tester.pump(const Duration(milliseconds: 4));
  return translation;
}

/// Sends a raw `PointerScaleEvent` pointer signal (the path pdfrx routes to
/// `_onPointerScale` / `scaleByPointerScale` in `PdfViewer`) and returns the
/// resulting scale. `onPointerScale` is left null so the widget's own
/// pointer-signal handling runs.
Future<double> _measurePointerScale(WidgetTester tester, {required double sensitivity}) async {
  final controller = TransformationController();
  addTearDown(controller.dispose);

  await _pumpPinchViewer(tester, controller, sensitivity: sensitivity);
  controller.value = Matrix4.identity()..scaleByDouble(_kStartScale, _kStartScale, _kStartScale, 1);
  await tester.pump();

  await tester.sendEventToBinding(
    PointerScaleEvent(timeStamp: Duration.zero, device: _nextId++, position: const Offset(400, 400), scale: 1.2),
  );
  await tester.pump(const Duration(milliseconds: 4));
  return controller.value.getMaxScaleOnAxis();
}

/// Each viewer/gesture needs its own id: a unique widget key forces a fresh
/// State per measurement, and the test binding keeps a hit test per pointer.
int _nextId = 71;
