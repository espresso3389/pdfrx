import 'dart:async';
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
          iconName: 'Comment',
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
      expect(loadedNote.iconName, 'Comment');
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
    });
  });
}
