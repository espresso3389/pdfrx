import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:pdfrx_engine/src/pdf_page_proxies.dart';
import 'package:test/test.dart';

import 'utils.dart';

/// Builds a one-page blank PDF (200 x 300) with a configurable MediaBox origin.
Uint8List _buildSinglePagePdf({double originX = 0, double originY = 0}) {
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [$originX $originY ${originX + 200} ${originY + 300}] >>',
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    buffer.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xrefOffset = buffer.length;
  buffer.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xrefOffset\n%%EOF\n');
  return Uint8List.fromList(buffer.toString().codeUnits);
}

Matcher _closeRect(double left, double top, double right, double bottom, [double delta = 0.05]) => isA<PdfRect>()
    .having((r) => r.left, 'left', closeTo(left, delta))
    .having((r) => r.top, 'top', closeTo(top, delta))
    .having((r) => r.right, 'right', closeTo(right, delta))
    .having((r) => r.bottom, 'bottom', closeTo(bottom, delta));

bool _hasNonWhitePixelInRegion(PdfImage image, int left, int top, int right, int bottom) {
  final x0 = left.clamp(0, image.width - 1);
  final x1 = right.clamp(0, image.width - 1);
  final y0 = top.clamp(0, image.height - 1);
  final y1 = bottom.clamp(0, image.height - 1);
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      final offset = (y * image.width + x) * 4;
      final b = image.pixels[offset];
      final g = image.pixels[offset + 1];
      final r = image.pixels[offset + 2];
      if (r < 250 || g < 250 || b < 250) {
        return true;
      }
    }
  }
  return false;
}

class _UnsupportedPdfPage extends PdfPage {
  @override
  PdfDocument get document => throw UnimplementedError();

  @override
  int get pageNumber => 1;

  @override
  double get width => 200;

  @override
  double get height => 300;

  @override
  PdfPageRotation get rotation => PdfPageRotation.none;

  @override
  bool get isLoaded => true;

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
  }) => throw UnimplementedError();

  @override
  PdfPageRenderCancellationToken createCancellationToken() => throw UnimplementedError();

  @override
  Future<PdfPageRawText?> loadText() => throw UnimplementedError();

  @override
  Future<List<PdfLink>> loadLinks({bool compact = false, bool enableAutoLinkDetection = true}) =>
      throw UnimplementedError();

  @override
  Future<List<PdfPageImageObject>> loadImages() => throw UnimplementedError();
}

void main() {
  setUp(() => pdfrxInitialize(tmpPath: tmpRoot.path));

  Future<PdfDocument> open(Uint8List data) async {
    final doc = await PdfDocument.openData(data);
    addTearDown(doc.dispose);
    return doc;
  }

  group('PdfAnnotation model compatibility', () {
    test('metadata-only PdfAnnotation constructor preserves existing behavior', () {
      final empty = PdfAnnotation();
      expect(empty.isEmpty, isTrue);
      expect(empty.isNotEmpty, isFalse);
      expect(empty.rect, isNull);
      expect(empty.index, isNull);
      expect(empty.subtype, PdfAnnotationSubtype.unknown);

      final dt = PdfDateTime.fromYMDHMS(2026, 12, 30, 12, 0, 0);
      final a = PdfAnnotation(title: 'Alice', content: 'Hello', subject: 'Note', creationDate: dt);
      final b = PdfAnnotation(title: 'Alice', content: 'Hello', subject: 'Note', creationDate: dt);
      expect(a.isNotEmpty, isTrue);
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));

      final link = PdfLink(const [PdfRect(0, 10, 10, 0)], annotation: a);
      expect(link.annotation?.content, 'Hello');
    });

    test('unsupported backend reports false and throws UnsupportedError', () async {
      final page = _UnsupportedPdfPage();
      final renumbered = PdfPageRenumbered(page, pageNumber: 2);
      final rotated = PdfPageRotated(page, PdfPageRotation.clockwise90);

      expect(page.supportsAnnotationEditing, isFalse);
      expect(renumbered.supportsAnnotationEditing, isFalse);
      expect(rotated.supportsAnnotationEditing, isFalse);

      await expectLater(page.loadAnnotations(), throwsUnsupportedError);
      await expectLater(
        page.addAnnotation(const PdfTextAnnotation(rect: PdfRect(10, 20, 30, 10))),
        throwsUnsupportedError,
      );
      await expectLater(
        page.updateAnnotation(0, const PdfTextAnnotation(rect: PdfRect(10, 20, 30, 10))),
        throwsUnsupportedError,
      );
      await expectLater(page.removeAnnotation(0), throwsUnsupportedError);
      await expectLater(renumbered.loadAnnotations(), throwsUnsupportedError);
    });
  });

  group('native PDFium annotation editing', () {
    test('adds, loads, persists via encodePdf, and renders text markup annotations', () async {
      final doc = await open(_buildSinglePagePdf());
      final page = doc.pages.single;
      expect(page.supportsAnnotationEditing, isTrue);
      expect(await page.loadAnnotations(), isEmpty);

      final createdDate = PdfDateTime.fromYMDHMS(2026, 12, 30, 10, 30, 0);
      for (final (i, markupType) in PdfTextMarkupType.values.indexed) {
        final yBottom = 20.0 + i * 40.0;
        final added = await page.addAnnotation(
          PdfTextMarkupAnnotation(
            markupType: markupType,
            rects: [PdfRect(20, yBottom + 14, 140, yBottom), PdfRect(20, yBottom + 30, 100, yBottom + 16)],
            color: 0xFFFFCC00,
            title: 'Reviewer',
            content: 'Markup ${markupType.name}',
            subject: 'Review',
            creationDate: createdDate,
          ),
        );
        expect(added, isA<PdfTextMarkupAnnotation>());
        expect(added.index, i);
        expect(added.subtype, switch (markupType) {
          PdfTextMarkupType.highlight => PdfAnnotationSubtype.highlight,
          PdfTextMarkupType.underline => PdfAnnotationSubtype.underline,
          PdfTextMarkupType.squiggly => PdfAnnotationSubtype.squiggly,
          PdfTextMarkupType.strikeOut => PdfAnnotationSubtype.strikeOut,
        });
      }

      final bytes = await doc.encodePdf();
      final reloaded = await open(bytes);
      final loaded = await reloaded.pages.single.loadAnnotations();
      expect(loaded, hasLength(4));

      for (final (i, markupType) in PdfTextMarkupType.values.indexed) {
        final annot = loaded[i] as PdfTextMarkupAnnotation;
        final yBottom = 20.0 + i * 40.0;
        expect(annot.index, i);
        expect(annot.markupType, markupType);
        expect(annot.rects, hasLength(2));
        expect(annot.rects[0], _closeRect(20, yBottom + 14, 140, yBottom));
        expect(annot.rects[1], _closeRect(20, yBottom + 30, 100, yBottom + 16));
        expect(annot.color, 0xFFFFCC00);
        expect(annot.title, 'Reviewer');
        expect(annot.content, 'Markup ${markupType.name}');
        expect(annot.subject, 'Review');
        expect(annot.creationDate, createdDate);
        expect(annot.flags & PdfAnnotationFlags.print, isNonZero);
      }

      final image = (await reloaded.pages.single.render())!;
      addTearDown(image.dispose);
      // Highlight is at yBottom=20..50 in PDF coords -> top-down y = 250..280.
      expect(_hasNonWhitePixelInRegion(image, 20, 250, 140, 280), isTrue);
    });

    test('adds, persists, and renders sticky note, shape (with interiorColor), and multi-stroke ink', () async {
      final doc = await open(_buildSinglePagePdf());
      final page = doc.pages.single;

      final note = await page.addAnnotation(
        const PdfTextAnnotation(
          rect: PdfRect(20, 280, 44, 256),
          color: 0xFFFFD60A,
          title: 'Alice',
          content: 'Check this section',
        ),
      );
      expect(note.index, 0);

      final square = await page.addAnnotation(
        const PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.square,
          rect: PdfRect(20, 220, 90, 160),
          borderWidth: 3.0,
          color: 0x80FF0000,
          interiorColor: 0x8000FF00,
          content: 'Box',
        ),
      );
      expect(square.index, 1);

      final circle = await page.addAnnotation(
        const PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.circle,
          rect: PdfRect(110, 220, 180, 160),
          borderWidth: 2.0,
          color: 0xFF0000FF,
          content: 'Oval',
        ),
      );
      expect(circle.index, 2);

      final ink = await page.addAnnotation(
        PdfInkAnnotation(
          strokes: const [
            [PdfPoint(20, 40), PdfPoint(60, 80), PdfPoint(100, 40)],
            [PdfPoint(120, 40), PdfPoint(160, 80)],
          ],
          borderWidth: 4.0,
          color: 0xFFCC00CC,
          content: 'Signature',
        ),
      );
      expect(ink.index, 3);

      final reloaded = await open(await doc.encodePdf());
      final loaded = await reloaded.pages.single.loadAnnotations();
      expect(loaded, hasLength(4));

      final loadedNote = loaded[0] as PdfTextAnnotation;
      expect(loadedNote.rect, _closeRect(20, 280, 44, 256));
      expect(loadedNote.color, 0xFFFFD60A);
      expect(loadedNote.title, 'Alice');
      expect(loadedNote.content, 'Check this section');

      final loadedSquare = loaded[1] as PdfShapeAnnotation;
      expect(loadedSquare.shapeType, PdfShapeAnnotationType.square);
      expect(loadedSquare.rect, _closeRect(20, 220, 90, 160));
      expect(loadedSquare.borderWidth, closeTo(3.0, 0.05));
      expect(loadedSquare.color, 0x80FF0000);
      expect(loadedSquare.interiorColor, 0x8000FF00);

      final loadedCircle = loaded[2] as PdfShapeAnnotation;
      expect(loadedCircle.shapeType, PdfShapeAnnotationType.circle);
      expect(loadedCircle.interiorColor, isNull);

      final loadedInk = loaded[3] as PdfInkAnnotation;
      expect(loadedInk.strokes, hasLength(2));
      expect(loadedInk.strokes[0], hasLength(3));
      expect(loadedInk.strokes[0][1].x, closeTo(60, 0.05));
      expect(loadedInk.strokes[0][1].y, closeTo(80, 0.05));
      expect(loadedInk.strokes[1], hasLength(2));
      expect(loadedInk.borderWidth, closeTo(4.0, 0.05));
      expect(loadedInk.color, 0xFFCC00CC);

      final image = (await reloaded.pages.single.render())!;
      addTearDown(image.dispose);
      // Square at PDF y=160..220 -> image y=80..140, x=20..90.
      expect(_hasNonWhitePixelInRegion(image, 20, 80, 90, 140), isTrue);
      // Ink at PDF y=40..80 -> image y=220..260, x=20..160.
      expect(_hasNonWhitePixelInRegion(image, 20, 220, 160, 260), isTrue);
    });

    test('updates and removes annotations, invalidates rendered appearance, and emits page events', () async {
      final doc = await open(_buildSinglePagePdf());
      final page = doc.pages.single;

      final events = <PdfDocumentPageStatusChangedEvent>[];
      final sub = doc.events.listen((event) {
        if (event is PdfDocumentPageStatusChangedEvent) events.add(event);
      });
      addTearDown(sub.cancel);

      final added = await page.addAnnotation(
        const PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.square,
          rect: PdfRect(30, 250, 130, 150),
          borderWidth: 4.0,
          color: 0xFFFF0000,
          interiorColor: 0xFFFF0000,
          content: 'Initial',
        ),
      );
      expect(added.index, 0);

      // Render once so PDFium generates and caches an appearance stream.
      final beforeImage = (await page.render())!;
      addTearDown(beforeImage.dispose);
      final centerOffset = (100 * beforeImage.width + 80) * 4;
      // BGRA: red fill => B=0, G=0, R=255
      expect(beforeImage.pixels[centerOffset + 2], greaterThan(200));
      expect(beforeImage.pixels[centerOffset], lessThan(50));

      // Update color to blue and change content.
      final updated = await page.updateAnnotation(
        0,
        const PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.square,
          rect: PdfRect(30, 250, 130, 150),
          borderWidth: 4.0,
          color: 0xFF0000FF,
          interiorColor: 0xFF0000FF,
          content: 'Updated',
        ),
      );
      expect(updated.content, 'Updated');
      expect(updated.color, 0xFF0000FF);

      final afterImage = (await page.render())!;
      addTearDown(afterImage.dispose);
      // BGRA: blue fill => B=255, R=0
      expect(afterImage.pixels[centerOffset], greaterThan(200));
      expect(afterImage.pixels[centerOffset + 2], lessThan(50));

      // Mismatched subtype throws ArgumentError; out of range throws RangeError.
      await expectLater(
        page.updateAnnotation(0, const PdfTextAnnotation(rect: PdfRect(10, 20, 30, 10))),
        throwsArgumentError,
      );
      await expectLater(
        page.updateAnnotation(
          5,
          const PdfShapeAnnotation(shapeType: PdfShapeAnnotationType.square, rect: PdfRect(10, 20, 30, 10)),
        ),
        throwsRangeError,
      );

      expect(await page.removeAnnotation(99), isFalse);
      expect(await page.removeAnnotation(0), isTrue);
      expect(await page.loadAnnotations(), isEmpty);

      // Flush event stream microtasks.
      await Future<void>.delayed(Duration.zero);
      // 3 mutations: add, update, remove.
      expect(events, hasLength(3));
      for (final event in events) {
        final change = event.changes[1];
        expect(change, isA<PdfPageStatusModified>().having((c) => c.isContentChanged, 'isContentChanged', isTrue));
      }
    });

    test('translates coordinates with non-zero MediaBox origin and works through page proxies', () async {
      final doc = await open(_buildSinglePagePdf(originX: 50, originY: 100));
      final page = doc.pages.single;
      final proxy = PdfPageRenumbered(PdfPageRotated(page, PdfPageRotation.clockwise90), pageNumber: 3);
      expect(proxy.supportsAnnotationEditing, isTrue);

      await proxy.addAnnotation(
        const PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.square,
          rect: PdfRect(10, 80, 60, 20),
          color: 0xFF00AA00,
        ),
      );

      final loaded = await proxy.loadAnnotations();
      expect(loaded, hasLength(1));
      expect(loaded.single.rect, _closeRect(10, 80, 60, 20));
    });

    test('validates inputs and rejects unsupported subtypes', () async {
      final doc = await open(_buildSinglePagePdf());
      final page = doc.pages.single;

      await expectLater(page.addAnnotation(const PdfUnknownAnnotation()), throwsUnsupportedError);
      await expectLater(
        page.addAnnotation(PdfTextMarkupAnnotation(markupType: PdfTextMarkupType.highlight, rects: const [])),
        throwsArgumentError,
      );
      await expectLater(page.addAnnotation(PdfInkAnnotation(strokes: const [])), throwsArgumentError);
      await expectLater(page.addAnnotation(PdfInkAnnotation(strokes: const [[]])), throwsArgumentError);
      await expectLater(
        page.addAnnotation(PdfFreeTextAnnotation(rect: const PdfRect(10, 80, 120, 20), fontSize: 0)),
        throwsArgumentError,
      );
      await expectLater(
        page.addAnnotation(PdfFreeTextAnnotation(rect: const PdfRect(10, 80, 120, 20), borderWidth: -1)),
        throwsArgumentError,
      );
      await expectLater(
        page.addAnnotation(const PdfTextAnnotation(rect: PdfRect(10, 80, 34, 56), iconName: 'Comment')),
        throwsUnsupportedError,
      );
    });

    test('reads colors after render (/AP), clears interiorColor, honors /BS /W, and preserves /Name', () async {
      // Build a PDF containing a Square with /C, /IC, /CA, /BS << /W 12 /S /S >> and a Text note with /Name /Comment.
      final objects = <String>[
        '<< /Type /Catalog /Pages 2 0 R >>',
        '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Annots [4 0 R 5 0 R] >>',
        '<< /Type /Annot /Subtype /Square /Rect [20 150 120 250] /C [1 0 0] /IC [0 1 0] /CA 0.5 /BS << /W 12 /S /S >> >>',
        '<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Name /Comment /Contents (Old) >>',
      ];
      final buf = StringBuffer('%PDF-1.4\n');
      final offsets = <int>[];
      for (var i = 0; i < objects.length; i++) {
        offsets.add(buf.length);
        buf.writeln('${i + 1} 0 obj');
        buf.writeln(objects[i]);
        buf.writeln('endobj');
      }
      final xrefOffset = buf.length;
      buf.writeln('xref');
      buf.writeln('0 ${objects.length + 1}');
      buf.writeln('0000000000 65535 f ');
      for (final off in offsets) {
        buf.writeln('${off.toString().padLeft(10, '0')} 00000 n ');
      }
      buf.writeln('trailer');
      buf.writeln('<< /Size ${objects.length + 1} /Root 1 0 R >>');
      buf.writeln('startxref');
      buf.writeln('$xrefOffset');
      buf.writeln('%%EOF');

      final doc = await open(Uint8List.fromList(buf.toString().codeUnits));
      final page = doc.pages.single;

      // Render first so PDFium generates /AP streams on both annotations.
      final firstRender = (await page.render())!;
      addTearDown(firstRender.dispose);

      // Even with /AP present, colors, opacity, /BS /W, and /Name must be read accurately.
      final loaded = await page.loadAnnotations();
      expect(loaded, hasLength(2));
      final sq = loaded[0] as PdfShapeAnnotation;
      expect(sq.color, 0x80FF0000);
      expect(sq.interiorColor, 0x8000FF00);
      expect(sq.borderWidth, closeTo(12.0, 0.1));

      final note = loaded[1] as PdfTextAnnotation;
      expect(note.iconName, 'Comment');
      expect(note.content, 'Old');

      // Updating note content while keeping iconName unchanged preserves /Name; changing iconName throws UnsupportedError.
      final updatedNote = await page.updateAnnotation(
        note.index!,
        PdfTextAnnotation(rect: note.rect, iconName: 'Comment', content: 'New'),
      ) as PdfTextAnnotation;
      expect(updatedNote.iconName, 'Comment');
      expect(updatedNote.content, 'New');
      await expectLater(
        page.updateAnnotation(updatedNote.index!, PdfTextAnnotation(rect: note.rect, iconName: 'Help', content: 'New')),
        throwsUnsupportedError,
      );

      // Update square: clear interiorColor to null and change borderWidth from 12 to 2 (overriding /BS).
      final updatedSq = await page.updateAnnotation(
        sq.index!,
        PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.square,
          rect: sq.rect,
          borderWidth: 2.0,
          color: 0xFFFF0000,
          interiorColor: null,
        ),
      ) as PdfShapeAnnotation;
      expect(updatedSq.interiorColor, isNull);
      expect(updatedSq.borderWidth, closeTo(2.0, 0.1));

      final afterRender = (await page.render())!;
      addTearDown(afterRender.dispose);
      // Center of square (PDF x=70, y=200 -> image x=70, y=100) must now be white (no fill).
      final center = (100 * afterRender.width + 70) * 4;
      expect(afterRender.pixels[center], 255);
      expect(afterRender.pixels[center + 1], 255);
      expect(afterRender.pixels[center + 2], 255);
    });

    test('preserves FreeText image runs across title-only update and generates unique IDs across sessions', () async {
      final emojiPixels = Uint8List(4 * 4 * 4);
      for (var i = 0; i < emojiPixels.length; i += 4) {
        emojiPixels[i] = 0;
        emojiPixels[i + 1] = 255;
        emojiPixels[i + 2] = 0;
        emojiPixels[i + 3] = 255;
      }

      final doc1 = await open(_buildSinglePagePdf());
      final prepared1 = await prepareFreeTextAppearance(
        PdfFreeTextAnnotation(rect: const PdfRect(20, 260, 180, 200), content: 'First 😀', fontSize: 16),
        options: PdfFreeTextAppearanceOptions(
          renderEmoji: (g, sz) =>
              PdfFreeTextRunImage(width: 4, height: 4, scale: 4 / sz, pixels: emojiPixels, advance: sz),
        ),
      );
      final added1 = await doc1.pages.single.addAnnotation(prepared1) as PdfFreeTextAnnotation;
      expect(added1.appearanceRuns!.single.where((r) => r.image != null), hasLength(1));

      // Reopen in a fresh document and verify image run survives reload AND title-only update.
      final doc2 = await open(await doc1.encodePdf());
      final page2 = doc2.pages.single;
      final loaded1 = (await page2.loadAnnotations()).single as PdfFreeTextAnnotation;
      expect(loaded1.appearanceRuns!.single.where((r) => r.image != null), hasLength(1));

      final titleUpdated = await page2.updateAnnotation(
        loaded1.index!,
        loaded1.copyWith(title: 'EditedAuthor'),
      ) as PdfFreeTextAnnotation;
      expect(titleUpdated.title, 'EditedAuthor');
      expect(titleUpdated.appearanceRuns!.single.where((r) => r.image != null), hasLength(1));

      // Add a second FreeText in the reopened document and remove the second; the first's appearance must remain.
      final added2 = await page2.addAnnotation(
        PdfFreeTextAnnotation(rect: const PdfRect(20, 140, 180, 80), content: 'Second', interiorColor: 0xFFFF0000),
      );
      expect(await page2.removeAnnotation(added2.index!), isTrue);
      final remaining = await page2.loadAnnotations();
      expect(remaining, hasLength(1));
      expect((remaining.single as PdfFreeTextAnnotation).content, 'First 😀');

      final rendered = (await page2.render())!;
      addTearDown(rendered.dispose);
      // First FreeText (PDF y=200..260 -> image y=40..100) is still rendered; second (y=160..220) is gone.
      expect(_hasNonWhitePixelInRegion(rendered, 20, 40, 180, 100), isTrue);
      expect(_hasNonWhitePixelInRegion(rendered, 20, 160, 180, 220), isFalse);
    });

    test('notifies destination documents when an imported page is edited', () async {
      final sourceDoc = await open(_buildSinglePagePdf());
      final destDoc = await open(_buildSinglePagePdf());
      destDoc.pages = [...destDoc.pages, sourceDoc.pages.single];

      final destEvents = <PdfDocumentPageStatusChangedEvent>[];
      final sub = destDoc.events.listen((event) {
        if (event is PdfDocumentPageStatusChangedEvent) destEvents.add(event);
      });
      addTearDown(sub.cancel);
      // Drain BehaviorSubject replay of the pages-setter event before mutating.
      await Future<void>.delayed(Duration.zero);
      destEvents.clear();

      await destDoc.pages.last.addAnnotation(
        const PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.square,
          rect: PdfRect(10, 80, 60, 20),
          color: 0xFFFF0000,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(destEvents, hasLength(1));
      expect(
        destEvents.single.changes[2],
        isA<PdfPageStatusModified>().having((c) => c.isContentChanged, 'isContentChanged', isTrue),
      );
    });

    test('adds, renders, updates in place, round-trips, and removes FreeText with emoji image runs', () async {
      final doc = await open(_buildSinglePagePdf());
      final page = doc.pages.single;

      // 4x4 opaque bright green RGBA image representing a rasterized emoji.
      final emojiPixels = Uint8List(4 * 4 * 4);
      for (var i = 0; i < emojiPixels.length; i += 4) {
        emojiPixels[i] = 0; // R
        emojiPixels[i + 1] = 255; // G
        emojiPixels[i + 2] = 0; // B
        emojiPixels[i + 3] = 255; // A
      }

      final base = PdfFreeTextAnnotation(
        rect: const PdfRect(20, 260, 180, 180),
        content: 'Hello 😀',
        fontSize: 16.0,
        textColor: 0xFF112233,
        interiorColor: 0xFFFFF2CC,
        color: 0xFFCC0000,
        borderWidth: 2.0,
        textAlign: PdfTextAlignment.left,
        textVerticalAlign: PdfTextVerticalAlignment.top,
        title: 'Author',
      );
      final prepared = await prepareFreeTextAppearance(
        base,
        options: PdfFreeTextAppearanceOptions(
          renderEmoji: (grapheme, fontSize) =>
              PdfFreeTextRunImage(width: 4, height: 4, scale: 4 / fontSize, pixels: emojiPixels, advance: fontSize),
        ),
      );

      final addedFt = await page.addAnnotation(prepared) as PdfFreeTextAnnotation;
      expect(addedFt.index, 0);
      expect(addedFt.content, 'Hello 😀');
      expect(addedFt.textColor, 0xFF112233);
      expect(addedFt.interiorColor, 0xFFFFF2CC);
      expect(addedFt.color, 0xFFCC0000);
      expect(addedFt.borderWidth, closeTo(2.0, 0.05));
      expect(addedFt.fontSize, closeTo(16.0, 0.05));
      expect(addedFt.appearanceRuns, isNotNull);
      expect(addedFt.appearanceRuns!.single.length, 2);

      // Add a second annotation after FreeText to verify companion-stamp hiding and index stability on update.
      final trailingShape = await page.addAnnotation(
        const PdfShapeAnnotation(
          shapeType: PdfShapeAnnotationType.square,
          rect: PdfRect(20, 120, 80, 60),
          color: 0xFF0000FF,
        ),
      );

      final listed = await page.loadAnnotations();
      // Companion stamp must be hidden; only FreeText + trailing Shape are returned.
      expect(listed, hasLength(2));
      expect(listed[0], isA<PdfFreeTextAnnotation>());
      expect(listed[1], isA<PdfShapeAnnotation>());
      expect(listed[1].index, trailingShape.index);

      // Round-trip through encodePdf() and verify rendered appearance.
      final reloaded = await open(await doc.encodePdf());
      final reloadedPage = reloaded.pages.single;
      final reloadedList = await reloadedPage.loadAnnotations();
      expect(reloadedList, hasLength(2));
      final reloadedFt = reloadedList[0] as PdfFreeTextAnnotation;
      expect(reloadedFt.content, 'Hello 😀');
      expect(reloadedFt.textColor, 0xFF112233);
      expect(reloadedFt.interiorColor, 0xFFFFF2CC);
      expect(reloadedFt.flags, PdfAnnotationFlags.print);

      final renderedBefore = (await reloadedPage.render())!;
      addTearDown(renderedBefore.dispose);
      // FreeText box at PDF y=180..260 -> image y=40..120, x=20..180.
      expect(_hasNonWhitePixelInRegion(renderedBefore, 20, 40, 180, 120), isTrue);

      // Update FreeText in place: trailing shape index must remain unchanged, and fill color must update.
      final updatedFt = await reloadedPage.updateAnnotation(
        reloadedFt.index!,
        reloadedFt.copyWith(content: 'Updated', interiorColor: 0xFF0000FF, textColor: 0xFFFFFFFF, appearanceRuns: null),
      ) as PdfFreeTextAnnotation;
      expect(updatedFt.content, 'Updated');
      expect(updatedFt.interiorColor, 0xFF0000FF);

      final afterUpdateList = await reloadedPage.loadAnnotations();
      expect(afterUpdateList, hasLength(2));
      expect(afterUpdateList[1].index, reloadedList[1].index);

      final renderedAfter = (await reloadedPage.render())!;
      addTearDown(renderedAfter.dispose);
      // Check interior blue pixel near bottom-right of FreeText box (image x=150, y=100).
      final px = (100 * renderedAfter.width + 150) * 4;
      expect(renderedAfter.pixels[px], greaterThan(200)); // B
      expect(renderedAfter.pixels[px + 2], lessThan(50)); // R

      // Remove FreeText: both FreeText and its companion stamp must be removed.
      expect(await reloadedPage.removeAnnotation(reloadedFt.index!), isTrue);
      final afterRemoveList = await reloadedPage.loadAnnotations();
      expect(afterRemoveList, hasLength(1));
      expect(afterRemoveList.single, isA<PdfShapeAnnotation>());

      final renderedRemoved = (await reloadedPage.render())!;
      addTearDown(renderedRemoved.dispose);
      expect(_hasNonWhitePixelInRegion(renderedRemoved, 20, 40, 180, 120), isFalse);
    });

    test('embeds transparent-background FreeText glyphs (ASCII and TTC CJK font when available)', () async {
      final doc = await open(_buildSinglePagePdf());
      final page = doc.pages.single;

      // Transparent background, no border: only actual text glyphs can produce non-white pixels.
      await page.addAnnotation(
        PdfFreeTextAnnotation(
          rect: const PdfRect(20, 260, 180, 200),
          content: 'HELLO PDF',
          fontSize: 18,
          textColor: 0xFF000000,
          interiorColor: null,
          color: null,
          borderWidth: 0,
        ),
      );

      final reloaded = await open(await doc.encodePdf());
      final img = (await reloaded.pages.single.render())!;
      addTearDown(img.dispose);
      expect(_hasNonWhitePixelInRegion(img, 20, 40, 180, 100), isTrue);

      // If a Windows CJK .ttc system font is available, verify TTC->TTF extraction embeds Japanese glyphs.
      final ttcCandidates = [
        r'C:\Windows\Fonts\YuGothR.ttc',
        r'C:\Windows\Fonts\meiryo.ttc',
        r'C:\Windows\Fonts\msgothic.ttc',
      ];
      final ttcPath = ttcCandidates.where((p) => File(p).existsSync()).firstOrNull;
      if (ttcPath != null) {
        const face = 'test-jp-ttc';
        await PdfrxEntryFunctions.instance.addFontFile(face: face, filePath: ttcPath);
        final jpDoc = await open(_buildSinglePagePdf());
        final jpPrepared = await prepareFreeTextAppearance(
          PdfFreeTextAnnotation(
            rect: const PdfRect(20, 260, 180, 200),
            content: '日本語テスト',
            fontSize: 18,
            textColor: 0xFF000000,
            interiorColor: null,
            color: null,
            borderWidth: 0,
          ),
          options: PdfFreeTextAppearanceOptions(resolveFont: (_) => face),
        );
        await jpDoc.pages.single.addAnnotation(jpPrepared);
        final jpReloaded = await open(await jpDoc.encodePdf());
        final jpImg = (await jpReloaded.pages.single.render())!;
        addTearDown(jpImg.dispose);
        expect(_hasNonWhitePixelInRegion(jpImg, 20, 40, 180, 100), isTrue);
      }
    });
  });

  group('prepareFreeTextAppearance', () {
    test('segments scripts, disambiguates CJK by Kana/Hangul/language hints, and keeps emoji atomic', () async {
      final requestedCharsets = <PdfFontCharset>[];
      final renderedEmojis = <String>[];

      final jaPrepared = await prepareFreeTextAppearance(
        PdfFreeTextAnnotation(rect: const PdfRect(0, 100, 300, 0), content: 'Hello 日本語かな 👨‍👩‍👧 🇯🇵', fontSize: 12),
        options: PdfFreeTextAppearanceOptions(
          resolveFont: (charset) {
            requestedCharsets.add(charset);
            return 'Font-${charset.name}';
          },
          renderEmoji: (grapheme, fontSize) {
            renderedEmojis.add(grapheme);
            return PdfFreeTextRunImage(
              width: 2,
              height: 2,
              scale: 2 / fontSize,
              pixels: Uint8List(16),
              advance: fontSize,
            );
          },
        ),
      );

      expect(requestedCharsets, [PdfFontCharset.shiftJis]);
      expect(renderedEmojis, ['👨‍👩‍👧', '🇯🇵']);
      expect(jaPrepared.fontFace, 'Font-shiftJis');
      final runs = jaPrepared.appearanceRuns!.single;
      expect(runs.any((r) => r.text.contains('日本語かな') && r.fontFace == 'Font-shiftJis'), isTrue);
      expect(runs.where((r) => r.image != null).map((r) => r.text).toList(), ['👨‍👩‍👧', '🇯🇵']);

      // Han-only text without hint falls back to Simplified Chinese (gb2312).
      final defaultHanCharsets = <PdfFontCharset>[];
      await prepareFreeTextAppearance(
        PdfFreeTextAnnotation(rect: const PdfRect(0, 100, 200, 0), content: '日本語'),
        options: PdfFreeTextAppearanceOptions(
          resolveFont: (c) {
            defaultHanCharsets.add(c);
            return null;
          },
        ),
      );
      expect(defaultHanCharsets, [PdfFontCharset.gb2312]);

      // Han-only text uses language hint to pick Traditional Chinese (chineseBig5) vs Korean (hangul).
      final tcCharsets = <PdfFontCharset>[];
      await prepareFreeTextAppearance(
        PdfFreeTextAnnotation(rect: const PdfRect(0, 100, 200, 0), content: '繁體中文'),
        options: PdfFreeTextAppearanceOptions(
          languages: const ['en-US', 'zh-Hant-TW'],
          resolveFont: (c) {
            tcCharsets.add(c);
            return null;
          },
        ),
      );
      expect(tcCharsets, [PdfFontCharset.chineseBig5]);

      final koCharsets = <PdfFontCharset>[];
      await prepareFreeTextAppearance(
        PdfFreeTextAnnotation(rect: const PdfRect(0, 100, 200, 0), content: '漢字'),
        options: PdfFreeTextAppearanceOptions(
          languages: const ['ko-KR'],
          resolveFont: (c) {
            koCharsets.add(c);
            return null;
          },
        ),
      );
      expect(koCharsets, [PdfFontCharset.hangul]);
    });

    test('wraps long lines and applies horizontal alignment offsets', () async {
      final prepared = await prepareFreeTextAppearance(
        PdfFreeTextAnnotation(
          rect: const PdfRect(0, 100, 66, 0), // innerWidth = 66 - 6 = 60pt
          content: 'hello world',
          fontSize: 12,
          textAlign: PdfTextAlignment.right,
        ),
      );
      // 'hello' = 5 * 7.2 = 36pt; 'hello world' = 11 * 7.2 = 79.2pt > 60pt -> wraps to 2 lines.
      expect(prepared.appearanceRuns, hasLength(2));
      expect(prepared.appearanceRuns![0].single.text, 'hello');
      expect(prepared.appearanceRuns![1].single.text, 'world');
      // Right-aligned offset = 60 - 36 = 24pt.
      expect(prepared.appearanceRuns![0].single.x, closeTo(24.0, 0.01));
    });

    test('persists annotation name (/NM), tracks hasUnsavedChanges, and replaces annotations atomically', () async {
      final loaded = await open(_buildSinglePagePdf());
      expect(loaded.hasUnsavedChanges, isFalse);
      final page = loaded.pages.first;

      final added = await page.addAnnotation(
        const PdfShapeAnnotation(
          name: 'shape-uuid-1',
          shapeType: PdfShapeAnnotationType.square,
          rect: PdfRect(20, 260, 160, 200),
          color: 0xFFFF0000,
          interiorColor: 0xFFFFFF00,
          borderWidth: 2.0,
        ),
      );
      expect(loaded.hasUnsavedChanges, isTrue);
      expect(added.name, 'shape-uuid-1');

      // Replace Square -> FreeText atomically while preserving the same /NM name.
      final replacedFt = await page.replaceAnnotation(
        added.index!,
        PdfFreeTextAnnotation(
          name: 'shape-uuid-1',
          rect: const PdfRect(20, 260, 160, 200),
          content: 'Hello replaced',
          fontSize: 14,
          color: 0xFFFF0000,
          interiorColor: 0xFFFFFF00,
          borderWidth: 2.0,
        ),
      );
      expect(replacedFt, isA<PdfFreeTextAnnotation>());
      expect(replacedFt.name, 'shape-uuid-1');
      expect(replacedFt.content, 'Hello replaced');
      expect(await page.loadAnnotations(), hasLength(1));

      // Save and reopen to verify /NM and companion stamp survive round-trip.
      final savedBytes = await loaded.encodePdf();
      final reopened = await open(savedBytes);
      expect(reopened.hasUnsavedChanges, isFalse);
      final reopenedPage = reopened.pages.first;
      final list = await reopenedPage.loadAnnotations();
      expect(list, hasLength(1));
      expect(list.single, isA<PdfFreeTextAnnotation>());
      expect(list.single.name, 'shape-uuid-1');

      // Invalid replacement must fail without removing the existing FreeText.
      await expectLater(
        reopenedPage.replaceAnnotation(list.single.index!, const PdfUnknownAnnotation()),
        throwsUnsupportedError,
      );
      expect(await reopenedPage.loadAnnotations(), hasLength(1));

      // Replace FreeText -> Circle atomically (must also clean up companion stamp).
      final replacedCircle = await reopenedPage.replaceAnnotation(
        list.single.index!,
        const PdfShapeAnnotation(
          name: 'shape-uuid-1',
          shapeType: PdfShapeAnnotationType.circle,
          rect: PdfRect(20, 260, 160, 200),
          color: 0xFF0000FF,
          borderWidth: 2.0,
        ),
      );
      expect(replacedCircle, isA<PdfShapeAnnotation>());
      expect((replacedCircle as PdfShapeAnnotation).shapeType, PdfShapeAnnotationType.circle);
      expect(replacedCircle.name, 'shape-uuid-1');
      final finalList = await reopenedPage.loadAnnotations();
      expect(finalList, hasLength(1));
      expect(finalList.single, isA<PdfShapeAnnotation>());
    });

    test('batchUpdates coalesces page status change events across nested and failing scopes', () async {
      final loaded = await open(_buildSinglePagePdf());
      final page = loaded.pages.first;
      final events = <PdfDocumentPageStatusChangedEvent>[];
      final sub = loaded.events.listen((e) {
        if (e is PdfDocumentPageStatusChangedEvent) events.add(e);
      });
      await Future<void>.delayed(Duration.zero);
      events.clear();

      // Empty batch emits nothing.
      final emptyResult = await loaded.batchUpdates(() => 42);
      expect(emptyResult, 42);
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);

      // Nested batch with multiple annotation edits emits a single coalesced event.
      await loaded.batchUpdates(() async {
        await page.addAnnotation(
          const PdfShapeAnnotation(
            shapeType: PdfShapeAnnotationType.square,
            rect: PdfRect(10, 280, 60, 230),
            color: 0xFFFF0000,
          ),
        );
        await loaded.batchUpdates(() async {
          await page.addAnnotation(
            const PdfShapeAnnotation(
              shapeType: PdfShapeAnnotationType.circle,
              rect: PdfRect(70, 280, 120, 230),
              color: 0xFF00FF00,
            ),
          );
        });
        await Future<void>.delayed(Duration.zero);
        // Still inside outer batch: nothing emitted yet.
        expect(events, isEmpty);
      });
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(1));
      expect(events.single.changes.keys, [1]);
      final change = events.single.changes[1] as PdfPageStatusModified;
      expect(change.isContentChanged, isTrue);
      expect(change.isTextChanged, isFalse);

      // Failing batch still flushes partial edits that already succeeded.
      events.clear();
      await expectLater(
        loaded.batchUpdates(() async {
          await page.addAnnotation(const PdfTextAnnotation(rect: PdfRect(10, 100, 34, 76), content: 'partial'));
          throw StateError('boom');
        }),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(1));
      expect(events.single.changes.keys, [1]);

      await sub.cancel();
    });
  });
}
