import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx/src/widgets/interactive_viewer.dart' as iv;

void main() => selectionDragTests();

void selectionDragTests({bool useFlutterInitialization = false}) {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('custom selection implementations can omit synchronous text support', () {
    final PdfTextSelection selection = _LegacySelection();
    expect(selection.selectedTextIfLoaded, isNull);
    (selection as _LegacySelection).hasSelectedText = false;
    expect(selection.selectedTextIfLoaded, '');
  });
  setUp(() => useFlutterInitialization ? pdfrxFlutterInitialize() : pdfrxInitialize());

  testWidgets('the first touch drag over text pans before the viewer rebuilds', (tester) async {
    final (controller, document, texts) = await _setup(tester, handles: null);
    await controller.textSelectionDelegate.clearTextSelection();
    await tester.pump();
    final point = texts.first.charRects[4]
        .toRectInDocument(page: document.pages.first, pageRect: controller.layout.pageLayouts.first)
        .center;
    final start = controller.documentToGlobal(point)!;
    final gesture = await tester.startGesture(start, kind: PointerDeviceKind.touch);
    // Deliver both moves before the first frame following pointer down (#869).
    await gesture.moveBy(const Offset(0, -40));
    await gesture.moveBy(const Offset(0, -60));
    await tester.pump();
    expect(controller.documentToGlobal(point)!.dy, lessThan(start.dy));
    expect(controller.textSelectionDelegate.textSelectionPointRange, isNull);
    await gesture.up();
    await tester.pump(kDoubleTapMinTime);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('mouse press held past kLongPressTimeout still drags to select text (#937)', (tester) async {
    final (controller, document, texts) = await _setup(tester, handles: null);
    await controller.textSelectionDelegate.clearTextSelection();
    await tester.pump();

    Offset charCenter(int index) => controller.documentToGlobal(
      texts.first.charRects[index]
          .toRectInDocument(page: document.pages.first, pageRect: controller.layout.pageLayouts.first)
          .center,
    )!;

    final from = charCenter(1); // 'a' in 'Page'
    final to = charCenter(10); // 'e' in 'line'
    final gesture = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    expect(controller.textSelectionDelegate.textSelectionPointRange, isNull);
    for (var i = 1; i <= 5; i++) {
      await gesture.moveTo(Offset.lerp(from, to, i / 5)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(kDoubleTapTimeout);

    final range = controller.textSelectionDelegate.textSelectionPointRange;
    expect(range, isNotNull);
    expect(range!.start.index, 1);
    expect(range.end.index, 10);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a mouse drag selects by midpoint across a word gap inferred by PDFium', (tester) async {
    final (controller, document, texts) = await _setup(
      tester,
      handles: null,
      pageCount: 1,
      linesPerPage: 1,
      splitFirstWord: true,
    );
    final page = document.pages.single;
    final text = texts.single;
    expect(text.fullText, startsWith('Page 1'));

    Offset glyphPoint(int index, double fraction) {
      final rect = text.charRects[index].toRectInDocument(page: page, pageRect: controller.layout.pageLayouts.single);
      return controller.documentToGlobal(Offset(rect.left + fraction * rect.width, rect.center.dy))!;
    }

    final selection = controller.textSelectionDelegate;
    for (final (fraction, expected) in [(0.25, 'Page '), (0.75, 'Page 1')]) {
      await selection.clearTextSelection();
      await tester.pump();
      final from = glyphPoint(0, 0.25);
      final to = glyphPoint(5, fraction);
      final gesture = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      await gesture.moveTo(Offset.lerp(from, to, 0.5)!);
      await gesture.moveTo(to);
      await gesture.up();
      expect(await tester.runAsync(selection.getSelectedText), expected);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('touch long-press still selects the word under the press (#937)', (tester) async {
    final (controller, document, texts) = await _setup(tester, handles: null);
    await controller.textSelectionDelegate.clearTextSelection();
    await tester.pump();

    final point = controller.documentToGlobal(
      texts.first.charRects[1]
          .toRectInDocument(page: document.pages.first, pageRect: controller.layout.pageLayouts.first)
          .center,
    )!;
    final gesture = await tester.startGesture(point, kind: PointerDeviceKind.touch);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump(kDoubleTapTimeout);

    final range = controller.textSelectionDelegate.textSelectionPointRange;
    expect(range, isNotNull);
    expect(range!.start.index, 0);
    expect(range.end.index, 3);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('handle snaps across a page gap and tracks controller scrolling once', (tester) async {
    final (controller, document, texts) = await _setup(tester);
    final handle = _handle(tester);
    final startRect = texts[0].charRects[4].toRectInDocument(
      page: document.pages[0],
      pageRect: controller.layout.pageLayouts[0],
    );
    final start = controller.documentToGlobal(startRect.bottomRight)!;
    handle.onPanStart!(DragStartDetails(globalPosition: start));

    // The second page's top margin is far outside the strict character hit area.
    final page2 = controller.layout.pageLayouts[1];
    final gap = controller.documentToGlobal(Offset(page2.left + 60, page2.top - 1))!;
    handle.onPanUpdate!(DragUpdateDetails(globalPosition: gap, delta: gap - start));
    expect(controller.textSelectionDelegate.textSelectionPointRange!.end.text.pageNumber, 2);
    expect(controller.textSelectionDelegate.textSelectionPointRange!.end.index, 0);

    // Keep the finger stationary while the document moves exactly one line.
    final target = texts[0].charRects[4]
        .toRectInDocument(page: document.pages[0], pageRect: controller.layout.pageLayouts[0])
        .center;
    final finger = controller.documentToGlobal(target)!;
    handle.onPanUpdate!(DragUpdateDetails(globalPosition: finger, delta: finger - gap));
    controller.value = controller.value.clone()..translateByDouble(0, -30, 0, 1);
    final selected = controller.textSelectionDelegate.textSelectionPointRange!.end;
    final selectedRect = selected.text.charRects[selected.index].toRectInDocument(
      page: document.pages[0],
      pageRect: controller.layout.pageLayouts[0],
    );
    expect(selectedRect.center.dy, closeTo(target.dy + 30, 1));
    handle.onPanCancel!();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('free selection uses current document coordinates after scrolling', (tester) async {
    final (controller, document, texts) = await _setup(tester, handles: false);
    final detector = tester
        .widgetList<GestureDetector>(
          find.descendant(of: find.byType(iv.InteractiveViewer), matching: find.byType(GestureDetector)),
        )
        .firstWhere((widget) => widget.onPanStart != null);
    Offset point(int index) => texts[0].charRects[index]
        .toRectInDocument(page: document.pages[0], pageRect: controller.layout.pageLayouts[0])
        .center;
    final start = controller.documentToGlobal(point(0))!;
    final finger = controller.documentToGlobal(point(4))!;
    detector.onPanStart!(DragStartDetails(globalPosition: start, localPosition: point(0)));
    detector.onPanUpdate!(DragUpdateDetails(globalPosition: finger, localPosition: point(4), delta: finger - start));
    controller.value = controller.value.clone()..translateByDouble(0, -30, 0, 1);
    detector.onPanUpdate!(
      DragUpdateDetails(globalPosition: finger, localPosition: point(4) + const Offset(0, 30), delta: Offset.zero),
    );
    final selected = controller.textSelectionDelegate.textSelectionPointRange!.end;
    final rect = selected.text.charRects[selected.index].toRectInDocument(
      page: document.pages[0],
      pageRect: controller.layout.pageLayouts[0],
    );
    expect(rect.center.dy, closeTo(point(4).dy + 30, 1));
    detector.onPanEnd!(DragEndDetails(globalPosition: finger));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a quick re-grab scrolls at the edge and cancellation stops it', (tester) async {
    final (controller, _, _) = await _setup(tester);
    final interaction = tester.widget<iv.InteractiveViewer>(find.byType(iv.InteractiveViewer));
    interaction.onInteractionStart!(ScaleStartDetails());
    interaction.onInteractionEnd!(ScaleEndDetails());
    // Re-grab before the 300 ms post-scroll cooldown expires.
    final start = tester.getCenter(find.byKey(const Key('anchorB')));
    final gesture = await tester.startGesture(start, kind: PointerDeviceKind.touch);
    await gesture.moveBy(const Offset(0, 25));
    await tester.pump();
    final edge = controller.documentToGlobal(controller.localToDocument(const Offset(250, 399)))!;
    await gesture.moveTo(edge);
    final before = controller.value.clone();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.value.storage[13], lessThan(before.storage[13] - 50));
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.textSelectionDelegate.textSelectionPointRange!.end.text.pageNumber, greaterThan(1));
    final scrolledDown = controller.value.storage[13];
    await gesture.moveTo(Offset(edge.dx, edge.dy - 398));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.value.storage[13], greaterThan(scrolledDown + 50));
    await gesture.cancel();
    final stopped = controller.value.clone();
    await tester.pump(const Duration(milliseconds: 200));
    expect(controller.value, stopped);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('backward drag across pages extracts the same cached and async text', (tester) async {
    final (controller, document, texts) = await _setup(tester, handles: false);
    final detector = tester
        .widgetList<GestureDetector>(
          find.descendant(of: find.byType(iv.InteractiveViewer), matching: find.byType(GestureDetector)),
        )
        .firstWhere((widget) => widget.onPanStart != null);
    Offset point(int page, int index) => texts[page].charRects[index]
        .toRectInDocument(page: document.pages[page], pageRect: controller.layout.pageLayouts[page])
        .center;
    final start = controller.documentToGlobal(point(2, 4))!;
    final end = controller.documentToGlobal(point(0, 2))!;
    detector.onPanStart!(DragStartDetails(globalPosition: start));
    detector.onPanUpdate!(DragUpdateDetails(globalPosition: end, delta: end - start));
    final delegate = controller.textSelectionDelegate;
    expect(delegate.selectedTextIfLoaded, _selectedText(texts));
    expect(await tester.runAsync(delegate.getSelectedText), _selectedText(texts));
    detector.onPanEnd!(DragEndDetails(globalPosition: end));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('selectedTextIfLoaded returns the cached selection without waiting', (tester) async {
    final (controller, _, texts) = await _setup(tester);
    final delegate = controller.textSelectionDelegate;
    expect(delegate.selectedTextIfLoaded, texts[0].fullText.substring(0, 5));

    // Spans a whole page in between, whose text _setup has loaded.
    await delegate.setTextSelectionPointRange(
      PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(texts[2], 4), PdfTextSelectionPoint(texts[0], 2)),
    );
    final text = delegate.selectedTextIfLoaded;
    expect(text, contains(texts[1].fullText));
    expect(text, startsWith(texts[0].fullText.substring(2, 10)));
    expect(text, (await tester.runAsync(delegate.getSelectedText))!);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('releasing resources preserves selection text and only endpoint geometry', (tester) async {
    final (controller, document, texts) = await _setup(tester);
    final delegate = controller.textSelectionDelegate;
    await delegate.setTextSelectionPointRange(
      PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(texts[0], 2), PdfTextSelectionPoint(texts[2], 4)),
    );
    final expected = (await tester.runAsync(delegate.getSelectedText))!;
    for (var i = 0; i < 10; i++) {
      controller.value = controller.value.clone()..translateByDouble(0, -1, 0, 1);
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(delegate.selectedTextIfLoaded, expected);
    controller.releaseCachedResources(keepVisible: false);
    expect(delegate.hasSelectedText, isTrue);
    expect(delegate.selectedTextIfLoaded, expected);
    expect(PdfPageTextCache.forDocument(document).get(2), isNull);
    expect(PdfPageTextCache.forDocument(document).get(1), isNotNull);
    expect(PdfPageTextCache.forDocument(document).get(3), isNotNull);
    controller.releaseCachedResources(keepVisible: false, keepSelection: false);
    expect(delegate.hasSelectedText, isFalse);
    expect(PdfPageTextCache.forDocument(document).length, 0);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('selectedTextIfLoaded reports an unloaded intermediate page and then the complete selection', (
    tester,
  ) async {
    final (controller, _, texts) = await _setup(tester, pageCount: 30);
    final delegate = controller.textSelectionDelegate;
    await delegate.setTextSelectionPointRange(
      PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(texts.first, 2), PdfTextSelectionPoint(texts.last, 4)),
    );
    expect(delegate.selectedTextIfLoaded, isNull);
    final text = (await tester.runAsync(delegate.getSelectedText))!;
    expect(text, _selectedText(texts));
    expect(delegate.selectedTextIfLoaded, text);
    await delegate.clearTextSelection();
    expect(delegate.selectedTextIfLoaded, '');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('copying a 1000-page PDFium document keeps geometry bounded and preserves exact text', (tester) async {
    final (controller, document, texts) = await _setup(tester, pageCount: 1000, linesPerPage: 1, loadAllText: false);
    final selection = controller.textSelectionDelegate;
    await selection.setTextSelectionPointRange(
      PdfTextSelectionRange.fromPoints(
        PdfTextSelectionPoint(texts.first, 0),
        PdfTextSelectionPoint(texts.last, texts.last.fullText.length - 1),
      ),
    );
    final cache = PdfPageTextCache.forDocument(document);
    var peakPages = cache.length;
    var peakBytes = cache.estimatedBytes;
    void recordCache() {
      peakPages = math.max(peakPages, cache.length);
      peakBytes = math.max(peakBytes, cache.estimatedBytes);
    }

    final text = (await tester.runAsync(() async {
      final sampling = Timer.periodic(const Duration(milliseconds: 1), (_) => recordCache());
      try {
        return await selection.getSelectedText();
      } finally {
        recordCache();
        sampling.cancel();
      }
    }))!;
    final expected = [
      for (var page = 1; page <= 1000; page++) texts.first.fullText.replaceFirst('Page 1 ', 'Page $page '),
    ].join();
    if (const bool.fromEnvironment('PDFRX_SELECTION_COPY_METRICS')) {
      // ignore: avoid_print
      print(
        jsonEncode({
          'backend': 'PDFium',
          'pages': 1000,
          'peakCachedPages': peakPages,
          'peakEstimatedCacheBytes': peakBytes,
          'finalCachedPages': cache.length,
          'finalEstimatedCacheBytes': cache.estimatedBytes,
          'copiedUtf16CodeUnits': text.length,
          'copyOutputMatches': text == expected,
        }),
      );
    }
    expect(text, expected);
    expect(peakPages, lessThanOrEqualTo(cache.maximumPages));
    expect(peakBytes, lessThanOrEqualTo(cache.maximumBytes));
    expect(cache.get(500), isNull);
    expect(selection.selectedTextIfLoaded, text);
    await tester.pumpWidget(const SizedBox());
  });

  for (final clearSelection in [true, false]) {
    testWidgets(
      'pending text extraction preserves its selection when it is ${clearSelection ? 'cleared' : 'replaced'}',
      (tester) async {
        final (controller, _, texts) = await _setup(tester, pageCount: 30);
        final delegate = controller.textSelectionDelegate;
        await delegate.setTextSelectionPointRange(
          PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(texts.first, 2), PdfTextSelectionPoint(texts.last, 4)),
        );
        expect(delegate.selectedTextIfLoaded, isNull);
        final text = await tester.runAsync(() async {
          final pending = delegate.getSelectedText();
          if (clearSelection) {
            await delegate.clearTextSelection();
          } else {
            await delegate.setTextSelectionPointRange(
              PdfTextSelectionRange.fromPoints(
                PdfTextSelectionPoint(texts.first, 0),
                PdfTextSelectionPoint(texts.first, 4),
              ),
            );
          }
          return pending;
        });
        expect(text, _selectedText(texts));
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}

GestureDetector _handle(WidgetTester tester) => tester.widget<GestureDetector>(
  find.descendant(of: find.byKey(const Key('pdfrxAnchorBPositioned')), matching: find.byType(GestureDetector)).first,
);

Future<(PdfViewerController, PdfDocument, List<PdfPageText>)> _setup(
  WidgetTester tester, {
  bool? handles = true,
  int pageCount = 3,
  int linesPerPage = 15,
  bool loadAllText = true,
  bool splitFirstWord = false,
}) async {
  final document = (await tester.runAsync(
    () => PdfDocument.openData(
      _pdf(pageCount: pageCount, linesPerPage: linesPerPage, splitFirstWord: splitFirstWord),
      useProgressiveLoading: false,
    ),
  ))!;
  final pagesToRead = loadAllText ? document.pages : [document.pages.first, document.pages.last];
  final texts = (await tester.runAsync(() => Future.wait(pagesToRead.map((p) => p.loadStructuredText()))))!;
  addTearDown(document.dispose);
  final controller = PdfViewerController();
  var ready = false;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 500,
            height: 400,
            child: PdfViewer(
              PdfDocumentRefDirect(document, autoDispose: false),
              controller: controller,
              params: PdfViewerParams(
                onViewerReady: (_, _) => ready = true,
                textSelectionParams: PdfTextSelectionParams(
                  enableSelectionHandles: handles,
                  showContextMenuAutomatically: false,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 100 && !ready; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(ready, isTrue);
  // Populate the viewer's text cache, including the next page.
  var textReady = false;
  final selection = controller.textSelectionDelegate.selectAllText().then((_) => textReady = true);
  for (var i = 0; i < 100 && !textReady; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  }
  expect(textReady, isTrue);
  await selection;
  await controller.textSelectionDelegate.setTextSelectionPointRange(
    PdfTextSelectionRange.fromPoints(PdfTextSelectionPoint(texts[0], 0), PdfTextSelectionPoint(texts[0], 4)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return (controller, document, texts);
}

String _selectedText(List<PdfPageText> texts) => [
  texts.first.getRangeFromAB(2, texts.first.charRects.length - 1).text,
  for (final text in texts.skip(1).take(texts.length - 2)) text.getRangeFromAB(0, text.charRects.length - 1).text,
  texts.last.getRangeFromAB(0, 4).text,
].join();

// A 30-point line spacing makes coordinate errors observable.
Uint8List _pdf({int pageCount = 3, int linesPerPage = 15, bool splitFirstWord = false}) {
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${List.generate(pageCount, (i) => '${4 + i * 2} 0 R').join(' ')}] /Count $pageCount >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>',
  ];
  for (var page = 0; page < pageCount; page++) {
    final stream = StringBuffer('BT /F1 14 Tf 30 TL 60 540 Td ');
    for (var line = 0; line < linesPerPage; line++) {
      final rest = '${page + 1} line ${line + 1} selection testing';
      if (splitFirstWord) {
        // Position consecutive runs without encoding a space glyph between them.
        stream.write('[(Page) -1400 ($rest)] TJ T* ');
      } else {
        stream.write('(Page $rest) Tj T* ');
      }
    }
    stream.write('ET');
    objects.add(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] '
      '/Resources << /Font << /F1 3 0 R >> >> /Contents ${objects.length + 2} 0 R >>',
    );
    objects.add('<< /Length ${stream.length} >>\nstream\n$stream\nendstream');
  }
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[0];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write('trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF');
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}

// Implements the pre-existing interface without the optional cached-text capability.
class _LegacySelection implements PdfTextSelection {
  @override
  bool hasSelectedText = true;
  @override
  bool get isTextSelectionEnabled => true;
  @override
  bool get isCopyAllowed => true;
  @override
  bool get isSelectingAllText => false;
  @override
  PdfTextSelectionRange? get textSelectionPointRange => null;
  @override
  Future<String> getSelectedText() async => '';
  @override
  Future<List<PdfPageTextRange>> getSelectedTextRanges() async => [];
}
