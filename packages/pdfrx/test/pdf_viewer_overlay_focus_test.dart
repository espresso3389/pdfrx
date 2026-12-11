import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// hello.pdf is 3 uniform A4 pages.
final testPdfFile = File('example/viewer/assets/hello.pdf');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => pdfrxInitialize());

  Future<void> settle(WidgetTester tester, {int frames = 40}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Mounts a viewer whose first page carries a text field, and a field outside the viewer.
  Future<({FocusNode overlay, FocusNode outside, PdfViewerController controller})> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final doc = (await tester.runAsync(
      () => PdfDocument.openData(testPdfFile.readAsBytesSync(), sourceName: 'overlay-focus-test.pdf'),
    ))!;
    addTearDown(doc.dispose);
    final overlay = FocusNode(debugLabel: 'overlay');
    final outside = FocusNode(debugLabel: 'outside');
    addTearDown(overlay.dispose);
    addTearDown(outside.dispose);
    final controller = PdfViewerController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 200,
                child: TextField(key: const Key('outside'), focusNode: outside),
              ),
              SizedBox(
                width: 800,
                height: 500,
                child: PdfViewer(
                  PdfDocumentRefDirect(doc, autoDispose: false),
                  controller: controller,
                  params: PdfViewerParams(
                    layoutStrategy: const SequentialPagesLayout(fitMode: PdfFitMode.fit),
                    behaviorControlParams: const PdfViewerBehaviorControlParams(
                      trailingPageLoadingDelay: Duration.zero,
                    ),
                    pageOverlaysBuilder: (context, pageRect, page) => [
                      if (page.pageNumber == 1)
                        Positioned(
                          left: 10,
                          top: 10,
                          width: 150,
                          child: TextField(key: const Key('overlay'), focusNode: overlay),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 100 && !controller.isReady; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await settle(tester);
    return (overlay: overlay, outside: outside, controller: controller);
  }

  /// Drags the document with one finger, away from both text fields.
  Future<void> pan(WidgetTester tester) async {
    final start = tester.getBottomRight(find.byType(PdfViewer)) - const Offset(100, 100);
    final gesture = await tester.startGesture(start);
    for (var i = 1; i <= 10; i++) {
      await gesture.moveTo(start - Offset(0, 8.0 * i));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await settle(tester);
  }

  testWidgets('panning keeps the focus on a text field in a page overlay', (tester) async {
    final m = await mount(tester);
    m.overlay.requestFocus();
    await tester.pump();
    expect(m.overlay.hasPrimaryFocus, isTrue);

    await pan(tester);

    expect(m.overlay.hasPrimaryFocus, isTrue);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('panning still moves the focus into the viewer from outside it', (tester) async {
    final m = await mount(tester);
    m.outside.requestFocus();
    await tester.pump();
    expect(m.outside.hasPrimaryFocus, isTrue);

    await pan(tester);

    expect(m.outside.hasFocus, isFalse);
    expect(m.controller.focusNode?.hasPrimaryFocus, isTrue);
  });
}
