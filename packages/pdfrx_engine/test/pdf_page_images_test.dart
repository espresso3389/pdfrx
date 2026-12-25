import 'dart:typed_data';

import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:pdfrx_engine/src/pdf_page_proxies.dart';
import 'package:test/test.dart';

import '../../pdfrx/test/fixtures/dark_mode_chart.dart';
import 'utils.dart';

/// Builds a one-page PDF (200 x 300, with the media box starting at [boxOrigin]) with three images:
///
/// - a 2 x 2 DeviceGray image placed at (20, 30) - (120, 130),
/// - a 2 x 1 DeviceRGB image (red, blue) placed at (150, 200) - (190, 220),
/// - a form XObject, placed with a translation of (100, 150), that draws the gray image at (10, 20) - (60, 70) of the
///   form space, which is (110, 170) - (160, 220) on the page.
///
/// The image data uses `ASCIIHexDecode` so the file is plain text.
Uint8List buildPdfWithImages({double boxOrigin = 0, bool shearForm = false, String grayPixels = '00 40 80 FF'}) {
  String stream(String dict, String data) => '<< $dict /Length ${data.length} >>\nstream\n$data\nendstream';
  String image(int width, int height, String colorSpace, String hex) => stream(
    '/Type /XObject /Subtype /Image /Width $width /Height $height /ColorSpace /$colorSpace /BitsPerComponent 8 '
        '/Filter /ASCIIHexDecode',
    '$hex>',
  );
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [$boxOrigin $boxOrigin ${boxOrigin + 200} ${boxOrigin + 300}] '
        '/Resources << /XObject << /Gray 4 0 R /Rgb 5 0 R /Form 6 0 R >> >> /Contents 7 0 R >>',
    image(2, 2, 'DeviceGray', grayPixels),
    image(2, 1, 'DeviceRGB', 'FF0000 0000FF'),
    stream(
      '/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Resources << /XObject << /Gray 4 0 R >> >>',
      shearForm ? 'q 30 0 30 30 10 20 cm /Gray Do Q' : 'q 50 0 0 50 10 20 cm /Gray Do Q',
    ),
    stream(
      '',
      'q 100 0 0 100 ${20 + boxOrigin} ${30 + boxOrigin} cm /Gray Do Q '
          'q 40 0 0 20 ${150 + boxOrigin} ${200 + boxOrigin} cm /Rgb Do Q '
          'q 1 0 ${shearForm ? -1 : 0} 1 ${100 + boxOrigin} ${150 + boxOrigin} cm /Form Do Q',
    ),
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

Matcher _rect(double left, double top, double right, double bottom) => isA<PdfRect>()
    .having((r) => r.left, 'left', closeTo(left, 0.01))
    .having((r) => r.top, 'top', closeTo(top, 0.01))
    .having((r) => r.right, 'right', closeTo(right, 0.01))
    .having((r) => r.bottom, 'bottom', closeTo(bottom, 0.01));

void main() {
  setUp(() => pdfrxInitialize(tmpPath: tmpRoot.path));

  Future<PdfDocument> open(Uint8List data) async {
    final document = await PdfDocument.openData(data);
    addTearDown(document.dispose);
    return document;
  }

  test('preserves chart hues and applies a custom curve inside forms', () => verifyDarkModeChart(expect));

  test('dark rendering preserves or inverts embedded image pixels', () async {
    final pdf = await open(buildPdfWithImages());
    for (final (flags, bgra, background) in [
      (PdfPageRenderFlags.darkMode, [0, 0, 255, 255], 0),
      (PdfPageRenderFlags.invertColors, [255, 255, 0, 255], 0),
      (PdfPageRenderFlags.none, [0, 0, 255, 255], 255),
    ]) {
      final image = (await pdf.pages.single.render(flags: flags))!;
      addTearDown(image.dispose);
      final offset = (90 * image.width + 165) * 4;
      expect(image.pixels.sublist(offset, offset + 4), bgra);
      expect(image.pixels.take(4), [background, background, background, 255]);
    }
  });

  test('loadImages lists the images with their page-space bounds and pixel sizes', () async {
    final document = await open(buildPdfWithImages());
    final images = await document.pages.single.loadImages();

    expect(images, hasLength(3));
    expect([for (final i in images) (i.width, i.height)], [(2, 2), (2, 1), (2, 2)]);
    expect(images[0].bounds, _rect(20, 130, 120, 30));
    expect(images[1].bounds, _rect(150, 220, 190, 200));
    // The image inside the form XObject is mapped through the form's matrix.
    expect(images[2].bounds, _rect(110, 220, 160, 170));
    expect(images.every((i) => i.page == document.pages.single), isTrue);
  });

  test('loadImages composes opposing shears before taking image bounds', () async {
    final document = await open(buildPdfWithImages(shearForm: true));
    expect((await document.pages.single.loadImages()).last.bounds, _rect(90, 200, 120, 170));
  });

  test('replacing a page invalidates images with the same path and dimensions', () async {
    final document = await open(buildPdfWithImages());
    final replacement = await open(buildPdfWithImages(grayPixels: 'FF 40 80 FF'));
    final oldImage = (await document.pages.single.loadImages()).first;
    document.pages = [replacement.pages.single];
    await document.assemble();
    expect(await oldImage.loadImage(), isNull);
    final newImage = await (await document.pages.single.loadImages()).first.loadImage();
    addTearDown(newImage!.dispose);
    expect(newImage.pixels.first, 255);
  });

  test('loadImages bounds are relative to the media box origin like loadText and loadLinks', () async {
    final document = await open(buildPdfWithImages(boxOrigin: 50));
    final images = await document.pages.single.loadImages();

    expect(images.map((i) => i.bounds), [
      _rect(20, 130, 120, 30),
      _rect(150, 220, 190, 200),
      _rect(110, 220, 160, 170),
    ]);
  });

  test('loadImages returns an empty list for a page without images', () async {
    final document = await open(buildBlankPdf(1));
    expect(await document.pages.single.loadImages(), isEmpty);
  });

  test('loadImages returns an empty list once the document is disposed', () async {
    final document = await PdfDocument.openData(buildPdfWithImages());
    final page = document.pages.single;
    await document.dispose();
    expect(await page.loadImages(), isEmpty);
  });

  test('loadImage decodes a gray image at its native resolution', () async {
    final document = await open(buildPdfWithImages());
    final image = (await document.pages.single.loadImages())[0];
    final raw = await image.loadImage();
    expect(raw, isNotNull);
    addTearDown(raw!.dispose);

    expect((raw.width, raw.height), (2, 2));
    expect(raw.rawPixels, hasLength(2 * 2 * raw.rawFormat.bytesPerPixel));
    // Whatever format PDFium picks, the BGRA view is the same opaque gray ramp.
    expect(raw.pixels, [0, 0, 0, 255, 64, 64, 64, 255, 128, 128, 128, 255, 255, 255, 255, 255]);
  });

  test('loadImage decodes a colour image', () async {
    final document = await open(buildPdfWithImages());
    final image = (await document.pages.single.loadImages())[1];
    final raw = await image.loadImage();
    expect(raw, isNotNull);
    addTearDown(raw!.dispose);

    expect((raw.width, raw.height), (2, 1));
    expect(raw.pixels, [0, 0, 255, 255, 255, 0, 0, 255]); // red, then blue (BGRA)
  });

  test('loadImage decodes an image inside a form XObject', () async {
    final document = await open(buildPdfWithImages());
    final image = (await document.pages.single.loadImages())[2];
    final raw = await image.loadImage();
    expect(raw, isNotNull);
    addTearDown(raw!.dispose);

    expect(raw.pixels, [0, 0, 0, 255, 64, 64, 64, 255, 128, 128, 128, 255, 255, 255, 255, 255]);
  });

  test('loadImage returns null once the document is disposed and dispose is idempotent', () async {
    final document = await PdfDocument.openData(buildPdfWithImages());
    final image = (await document.pages.single.loadImages()).first;
    final raw = await image.loadImage();
    expect(raw, isNotNull);
    raw!.dispose();
    raw.dispose();

    await document.dispose();
    expect(await image.loadImage(), isNull);
  });

  test('PdfPageRenumbered delegates loadImages to the base page', () async {
    final document = await open(buildPdfWithImages());
    final renumbered = PdfPageRenumbered(document.pages.single, pageNumber: 1);
    expect(await renumbered.loadImages(), hasLength(3));
  });

  Uint8List buildCustomImagePdf({
    required double pageWidth,
    required double pageHeight,
    required String contentStream,
    String? cropBox,
    String? formDict,
    String? formStream,
  }) {
    String stream(String dict, String data) => '<< $dict /Length ${data.length} >>\nstream\n$data\nendstream';
    final imageObj = stream(
      '/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 '
          '/Filter /ASCIIHexDecode',
      '00 40 80 FF>',
    );
    final hasForm = formStream != null;
    final xObjects = hasForm ? '/Im0 4 0 R /Form 5 0 R' : '/Im0 4 0 R';
    final contentsIndex = hasForm ? 6 : 5;
    final cropEntry = cropBox != null ? ' /CropBox [$cropBox]' : '';
    final objects = <String>[
      '<< /Type /Catalog /Pages 2 0 R >>',
      '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $pageWidth $pageHeight]$cropEntry '
          '/Resources << /XObject << $xObjects >> >> /Contents $contentsIndex 0 R >>',
      imageObj,
      if (hasForm)
        stream(
          '/Type /XObject /Subtype /Form ${formDict ?? '/BBox [0 0 100 100]'} '
          '/Resources << /XObject << /Im0 4 0 R >> >>',
          formStream,
        ),
      stream('', contentStream),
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

  test('clipped reports visible bounds and crops pixels for clipped images (#938)', () async {
    final document = await open(
      buildCustomImagePdf(
        pageWidth: 612,
        pageHeight: 792,
        contentStream:
            'q 0.24 0 0 -0.24 0 792 cm '
            '206.25 551.25 2137.5 2287.5 re W* n '
            'q 2137.5 0 0 -2671.875 206.25 3223.125 cm /Im0 Do Q '
            'Q',
      ),
    );
    final image = (await document.pages.single.loadImages()).single;
    // PdfPageImageObject keeps unclipped bounds and full image.
    expect(image.bounds, _rect(49.5, 659.7, 562.5, 18.45));
    final clipped = image.clipped;
    expect(clipped, isNotNull);
    expect(clipped!.image, same(image));
    expect(clipped.page, same(image.page));
    expect(clipped.bounds, _rect(49.5, 659.7, 562.5, 110.7));
  });

  test('clipped.loadImage crops the visible sub-rectangle in native pixel coordinates', () async {
    // 2x2 DeviceGray image (top row: 0x00, 0x40; bottom row: 0x80, 0xFF) placed at [0, 0]..[100, 100].
    // Clip to top-right quadrant [50, 50]..[100, 100] -> pixel (col=1, row=0) = 0x40.
    final document = await open(
      buildCustomImagePdf(
        pageWidth: 200,
        pageHeight: 200,
        contentStream: 'q 50 50 50 50 re W n q 100 0 0 100 0 0 cm /Im0 Do Q Q',
      ),
    );
    final image = (await document.pages.single.loadImages()).single;
    expect(image.bounds, _rect(0, 100, 100, 0));
    expect((image.width, image.height), (2, 2));

    final clipped = image.clipped!;
    expect(clipped.bounds, _rect(50, 100, 100, 50));
    expect((clipped.width, clipped.height), (1, 1));
    final raw = (await clipped.loadImage())!;
    addTearDown(raw.dispose);
    expect((raw.width, raw.height, raw.rawFormat), (1, 1, PdfPixelFormat.gray));
    expect(raw.rawPixels, [0x40]);
  });

  test('clipped.loadImage accounts for vertical flip in placement matrix', () async {
    // Same 2x2 image flipped vertically: [100 0 0 -100 0 100 cm] maps v=0 (bottom row 0x80,0xFF) to y=100
    // and v=1 (top row 0x00,0x40) to y=0. Clipping to top half [0, 50]..[100, 100] keeps the bottom row (0x80, 0xFF).
    final document = await open(
      buildCustomImagePdf(
        pageWidth: 200,
        pageHeight: 200,
        contentStream: 'q 0 50 100 50 re W n q 100 0 0 -100 0 100 cm /Im0 Do Q Q',
      ),
    );
    final image = (await document.pages.single.loadImages()).single;
    final clipped = image.clipped!;
    expect(clipped.bounds, _rect(0, 100, 100, 50));
    expect((clipped.width, clipped.height), (2, 1));
    final raw = (await clipped.loadImage())!;
    addTearDown(raw.dispose);
    expect(raw.rawPixels, [0x80, 0xFF]);
  });

  test('clipped intersects enclosing form clip path, form BBox, and inner clip path', () async {
    final document = await open(
      buildCustomImagePdf(
        pageWidth: 200,
        pageHeight: 300,
        formDict: '/BBox [10 10 80 80]',
        formStream: 'q 0 20 100 50 re W n q 100 0 0 100 0 0 cm /Im0 Do Q Q',
        // Outer clip: x in [50, 120], y in [50, 200]; Form placed at +(50, 50)
        // Form BBox in page space: [60, 60, 130, 130]
        // Inner clip in page space: [50, 70, 150, 120]
        // Intersection: x in [60, 120], y in [70, 120]
        contentStream: 'q 50 50 70 150 re W n q 1 0 0 1 50 50 cm /Form Do Q Q',
      ),
    );
    final image = (await document.pages.single.loadImages()).single;
    expect(image.bounds, _rect(50, 150, 150, 50));
    expect(image.clipped!.bounds, _rect(60, 120, 120, 70));
  });

  test('clipped is null for completely clipped images while unclipped bounds remain intact', () async {
    final document = await open(
      buildCustomImagePdf(
        pageWidth: 200,
        pageHeight: 300,
        contentStream: 'q 10 10 30 30 re W n q 40 0 0 40 100 100 cm /Im0 Do Q Q',
      ),
    );
    final image = (await document.pages.single.loadImages()).single;
    expect(image.bounds, _rect(100, 140, 140, 100));
    expect(image.clipped, isNull);
  });

  test('clipped intersects with the page CropBox', () async {
    final document = await open(
      buildCustomImagePdf(
        pageWidth: 200,
        pageHeight: 300,
        cropBox: '20 30 150 200',
        // Image in PDF user space: [0, 0] to [200, 250]
        // CropBox in PDF user space: [20, 30] to [150, 200] -> page-relative [0, 0] to [130, 170]
        contentStream: 'q 200 0 0 250 0 0 cm /Im0 Do Q',
      ),
    );
    final image = (await document.pages.single.loadImages()).single;
    expect(image.bounds, _rect(-20, 220, 180, -30));
    expect(image.clipped!.bounds, _rect(0, 170, 130, 0));
  });
}
