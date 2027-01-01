import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx/src/widgets/interactive_viewer.dart' as iv;

// Mouse drag selection ends at the caret nearest the pointer, like text fields: a character is selected only when the
// pointer passes its middle. Releasing just past a word must not take the first letter of the next word.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(pdfrxInitialize);

  for (final generatedSpaces in [false, true]) {
    final kind = generatedSpaces ? 'generated' : 'real';
    testWidgets('RTL drag released just inside the next word keeps its first letter out ($kind spaces)', (
      tester,
    ) async {
      final page = _Line.rtl('שלום עולם טוב', generatedSpaces: generatedSpaces);
      final drag = await _mount(tester, page);
      // Start at the right quarter of the first letter, the side where reading starts.
      final from = page.at(0, 0.25);
      expect(await drag(from, page.at(5, 0.1)), 'שלום ');
      expect(await drag(from, page.at(5, 0.4)), 'שלום ');
      expect(await drag(from, page.at(5, 0.5)), 'שלום ע');
      expect(await drag(from, page.at(5, 0.6)), 'שלום ע');
      expect(await drag(from, page.at(3, 0.4)), 'שלו');
      expect(await drag(from, page.at(3, 0.6)), 'שלום');
      // A gap wider than the generated space: the part next to the following word is not on any space rect.
      expect(await drag(from, page.gapNear(5)), 'שלום ');
      // Backward: from the left quarter of the last letter of the second word.
      final back = page.at(8, 0.75);
      expect(await drag(back, page.at(3, 0.9)), ' עולם');
      expect(await drag(back, page.at(3, 0.4)), 'ם עולם');
      // A click without moving past a middle selects nothing.
      expect(await drag(from, page.at(0, 0.4)), '');
      await _unmount(tester);
    });
  }

  testWidgets('LTR drag released just inside the next word keeps its first letter out', (tester) async {
    final page = _Line.ltr('hello world');
    final drag = await _mount(tester, page);
    final from = page.at(0, 0.25);
    expect(await drag(from, page.at(6, 0.1)), 'hello ');
    expect(await drag(from, page.at(6, 0.5)), 'hello w');
    expect(await drag(from, page.at(6, 0.6)), 'hello w');
    expect(await drag(from, page.at(4, 0.4)), 'hell');
    expect(await drag(from, page.at(4, 0.6)), 'hello');
    await _unmount(tester);
  });

  for (final device in [PointerDeviceKind.mouse, PointerDeviceKind.stylus]) {
    testWidgets('${device.name} drag into the margin includes the last glyph on the same line', (tester) async {
      final first = _Line.ltr('hello');
      final last = _Line.ltr('a much longer line', top: _top - 20);
      final layout = _Line('${first.text}\n${last.text}', [...first.rects, PdfRect.empty, ...last.rects], false);
      final viewer = await _mountViewer(tester, layout);
      final start = viewer.global(first.at(0, 0.25));
      final beforeMidpoint = viewer.global(first.at(4, 0.25));
      final margin = viewer.global(PdfPoint(first.rects.last.right + 40, first.at(4, 0.5).y));
      final gesture = await tester.startGesture(start, kind: device);
      await gesture.moveTo(Offset.lerp(start, beforeMidpoint, 0.5)!);
      await gesture.moveTo(beforeMidpoint);
      expect(await viewer.selectedText(), 'hell');
      await gesture.moveTo(margin);
      await gesture.up();
      expect(await viewer.selectedText(), 'hello');
      await _unmount(tester);
    });
  }

  testWidgets('backward RTL drag into a margin still includes the boundary glyph', (tester) async {
    final page = _Line.rtl('שלום');
    final drag = await _mount(tester, page);
    final margin = PdfPoint(page.rects.first.right + 15, page.at(0, 0.5).y);
    expect(await drag(page.at(3, 0.75), margin), 'שלום');
    expect(await drag(page.at(3, 0.75), PdfPoint(margin.x + 15, margin.y)), 'שלום');
    await _unmount(tester);
  });

  testWidgets('vertical drag uses the vertical midpoint and extends through the margin', (tester) async {
    final page = _Line.vertical('縦書き');
    final drag = await _mount(tester, page);
    final from = page.at(0, 0.25);
    expect(await drag(from, page.at(2, 0.4)), '縦書');
    expect(await drag(from, page.at(2, 0.5)), '縦書き');
    expect(await drag(from, PdfPoint(page.at(2, 0.5).x, page.rects.last.bottom - 20)), '縦書き');
    expect(await drag(page.at(2, 0.75), page.at(0, 0.9)), '書き');
    await _unmount(tester);
  });

  testWidgets('canceling a collapsed drag discards its anchor and ignores the old pointer', (tester) async {
    final page = _Line.ltr('hello world');
    final viewer = await _mountViewer(tester, page);
    viewer.start(page.at(0, 0.25));
    viewer.update(page.at(0, 0.4));
    expect(await viewer.selectedText(), isEmpty);
    viewer.detector.onPanCancel!();
    viewer.update(page.at(4, 0.9));
    viewer.end(page.at(4, 0.9));
    expect(await viewer.selectedText(), isEmpty);

    viewer.start(page.at(6, 0.25));
    viewer.update(page.at(10, 0.75));
    viewer.end(page.at(10, 0.75));
    expect(await viewer.selectedText(), 'world');
    await _unmount(tester);
  });

  testWidgets('replacing page text during a collapsed drag invalidates its anchor', (tester) async {
    final page = _Line.ltr('hello world');
    final viewer = await _mountViewer(tester, page);
    viewer.start(page.at(6, 0.25));
    viewer.update(page.at(6, 0.4));
    expect(await viewer.selectedText(), isEmpty);

    final replacement = _Line.ltr('new');
    viewer.document.replaceText(replacement);
    await tester.pump();
    expect(PdfPageTextCache.forDocument(viewer.document).get(1)?.fullText, replacement.text);
    viewer.update(replacement.at(2, 0.75));
    viewer.end(replacement.at(2, 0.75));
    expect(await viewer.selectedText(), isEmpty);
    await _unmount(tester);
  });
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 500));
}

const _charWidth = 8.0;
const _top = 760.0;
const _bottom = 744.0;

/// One line of text; [rects] are in PDF page coordinates.
class _Line {
  _Line(this.text, this.rects, this.rtl, {this.vertical = false});

  factory _Line.ltr(String text, {double top = _top}) => _Line(text, [
    for (var i = 0; i < text.length; i++) PdfRect(20 + i * _charWidth, top, 20 + (i + 1) * _charWidth, top - 16),
  ], false);

  factory _Line.vertical(String text) => _Line(
    text,
    [for (var i = 0; i < text.length; i++) PdfRect(400, _top - i * 16, 416, _top - (i + 1) * 16)],
    false,
    vertical: true,
  );

  /// Words laid out right to left. With [generatedSpaces] the PDF has no space glyphs: PDFium reports a point box
  /// for each generated space, and the word gap is wider than a space.
  factory _Line.rtl(String text, {bool generatedSpaces = false}) {
    final rects = <PdfRect>[];
    var right = 580.0;
    for (var i = 0; i < text.length; i++) {
      if (text[i] == ' ' && generatedSpaces) {
        right -= 2 * _charWidth;
        rects.add(PdfRect(right + _charWidth, (_top + _bottom) / 2, right + _charWidth, (_top + _bottom) / 2));
        continue;
      }
      rects.add(PdfRect(right - _charWidth, _top, right, _bottom));
      right -= _charWidth;
    }
    return _Line(text, rects, true);
  }

  final String text;
  final List<PdfRect> rects;
  final bool rtl;
  final bool vertical;

  /// A PDF point on the character at [index], [fraction] of its width from the side where reading starts.
  PdfPoint at(int index, double fraction) {
    final r = rects[index];
    if (vertical) return PdfPoint(r.center.x, r.top - fraction * r.height);
    final x = rtl ? r.right - fraction * (r.right - r.left) : r.left + fraction * (r.right - r.left);
    return PdfPoint(x, r.center.y);
  }

  /// A PDF point in the gap just before the character at [index], 1 point from it.
  PdfPoint gapNear(int index) {
    final r = rects[index];
    return PdfPoint(rtl ? r.right + 1 : r.left - 1, (_top + _bottom) / 2);
  }
}

typedef _Drag = Future<String> Function(PdfPoint from, PdfPoint to);

Future<_Drag> _mount(WidgetTester tester, _Line line) async {
  final viewer = await _mountViewer(tester, line);
  return (from, to) async {
    viewer.start(from);
    viewer.update(to);
    viewer.end(to);
    await tester.pump();
    return viewer.selectedText();
  };
}

Future<_SelectionViewer> _mountViewer(WidgetTester tester, _Line line) async {
  final document = _Document(line);
  addTearDown(document.dispose);
  final controller = PdfViewerController();
  var ready = false;
  await tester.pumpWidget(
    MaterialApp(
      home: SizedBox(
        width: 600,
        height: 400,
        child: PdfViewer(
          PdfDocumentRefDirect(document, autoDispose: false),
          controller: controller,
          params: PdfViewerParams(
            onViewerReady: (_, _) => ready = true,
            textSelectionParams: const PdfTextSelectionParams(
              enableSelectionHandles: false,
              showContextMenuAutomatically: false,
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 100 && !ready; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
  }
  expect(ready, isTrue);
  // Load the page text into the viewer's cache.
  var loaded = false;
  unawaited(controller.textSelectionDelegate.selectAllText().then((_) => loaded = true));
  for (var i = 0; i < 100 && !loaded; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
  }
  expect(loaded, isTrue);
  await controller.textSelectionDelegate.clearTextSelection();
  await tester.pump();

  final detector = tester
      .widgetList<GestureDetector>(
        find.descendant(of: find.byType(iv.InteractiveViewer), matching: find.byType(GestureDetector)),
      )
      .firstWhere((widget) => widget.onPanStart != null);
  return _SelectionViewer(controller, document, detector);
}

class _SelectionViewer {
  _SelectionViewer(this.controller, this.document, this.detector);

  final PdfViewerController controller;
  final _Document document;
  final GestureDetector detector;

  Offset global(PdfPoint point) => controller.documentToGlobal(
    point.toOffsetInDocument(page: document.pages.first, pageRect: controller.layout.pageLayouts.first),
  )!;

  void start(PdfPoint point) =>
      detector.onPanStart!(DragStartDetails(globalPosition: global(point), kind: PointerDeviceKind.mouse));

  void update(PdfPoint point) => detector.onPanUpdate!(DragUpdateDetails(globalPosition: global(point)));

  void end(PdfPoint point) => detector.onPanEnd!(DragEndDetails(globalPosition: global(point)));

  Future<String> selectedText() async {
    final selection = controller.textSelectionDelegate;
    return selection.hasSelectedText ? await selection.getSelectedText() : '';
  }
}

class _Document extends PdfDocument {
  _Document(this.line) : super(sourceName: 'test:caret:${_nextId++}') {
    _pages = [_Page(this)];
  }

  _Line line;
  static int _nextId = 0;
  final _events = StreamController<PdfDocumentEvent>.broadcast(sync: true);
  late List<PdfPage> _pages;

  @override
  Stream<PdfDocumentEvent> get events => _events.stream;
  @override
  bool get isEncrypted => false;
  @override
  PdfPermissions? get permissions => null;
  @override
  List<PdfPage> get pages => _pages;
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
  }

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) async {}

  void replaceText(_Line replacement) {
    line = replacement;
    _events.add(PdfDocumentPageStatusChangedEvent(this, changes: {1: PdfPageStatusModified(page: pages.first)}));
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

class _Page implements PdfPage {
  _Page(this.document);

  @override
  final _Document document;
  @override
  int get pageNumber => 1;
  @override
  double get width => 600;
  @override
  double get height => 800;
  @override
  PdfPageRotation get rotation => PdfPageRotation.none;
  @override
  bool get isLoaded => true;
  @override
  Future<List<PdfPageImageObject>> loadImages() async => const [];
  @override
  Future<PdfPageRawText?> loadText() async => PdfPageRawText(document.line.text, document.line.rects);
  @override
  Future<List<PdfLink>> loadLinks({bool compact = false, bool enableAutoLinkDetection = true}) async => const [];
  @override
  PdfPageRenderCancellationToken createCancellationToken() => _CancellationToken();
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
  }) async => PdfImage.createFromBgraData(Uint8List.fromList([255, 255, 255, 255]), width: 1, height: 1);
}

class _CancellationToken implements PdfPageRenderCancellationToken {
  @override
  bool isCanceled = false;
  @override
  void cancel() => isCanceled = true;
}
