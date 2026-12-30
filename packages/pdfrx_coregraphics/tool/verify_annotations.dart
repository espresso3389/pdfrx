import 'dart:io';

import 'package:pdfrx_engine/pdfrx_engine.dart';

void check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

/// Verifies the native bridge fixture with the independent PDFium backend.
Future<void> main(List<String> arguments) async {
  await pdfrxInitialize();
  final document = await PdfDocument.openFile(arguments.single);
  try {
    final page = document.pages.first;
    final annotations = await page.loadAnnotations();
    final shape = annotations.whereType<PdfShapeAnnotation>().first;
    check(shape.rect == const PdfRect(100, 300, 250, 150), 'Shape bounds');
    check(shape.content == '日本語 note', 'Unicode metadata');
    // PDFium's color/border getters cannot read these values when /AP exists.
    // Verify PDFKit's persisted appearance through rendering below instead.
    final markup = annotations.whereType<PdfTextMarkupAnnotation>().first;
    check(
      markup.rects.length == 2 &&
          markup.rects.first == const PdfRect(25, 90, 70, 70),
      'Markup geometry',
    );
    final ink = annotations.whereType<PdfInkAnnotation>().single;
    check(
      ink.strokes.length == 2 &&
          ink.strokes.first.first == const PdfPoint(25, 50),
      'Ink geometry',
    );
    final image = await page.render();
    check(image != null, 'PDFium render');
    final offset = ((image!.height - 200) * image.width + 150) * 4;
    check(
      image.pixels[offset + 1] > image.pixels[offset + 2],
      'Green shape interior renders in PDFium',
    );
    image.dispose();
    stdout.writeln(
      'PDFium verified PDFKit annotation geometry, metadata and rendering.',
    );
  } finally {
    await document.dispose();
  }
}
