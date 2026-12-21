import 'dart:convert';
import 'dart:typed_data';

import 'package:pdfrx_engine/pdfrx_engine.dart';

/// A chart with a dark red bar, a blue stroke, and a nested form with a white cell and black rule.
Uint8List _chart() {
  String stream(String dictionary, String data) => '<< $dictionary /Length ${data.length} >>\nstream\n$data\nendstream';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 70 10] /Resources << /Font << /F1 6 0 R >> /XObject << /Table 5 0 R >> >> /Contents 4 0 R >>',
    stream(
      '',
      '50 0 10 10 re f 0.5 0 0 rg 0 0 10 10 re f 0 0 1 RG 4 w 10 5 m 20 5 l S /Table Do 0 g BT /F1 10 Tf 61 1 Td (H) Tj ET',
    ),
    stream('/Type /XObject /Subtype /Form /BBox [20 0 40 10]', '1 g 20 0 20 10 re f 0 G 4 w 30 5 m 40 5 l S'),
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold >>',
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = [0];
  for (final object in objects) {
    offsets.add(buffer.length);
    buffer.write('${offsets.length - 1} 0 obj\n$object\nendobj\n');
  }
  final xref = buffer.length;
  buffer.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write('trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF');
  return Uint8List.fromList(ascii.encode(buffer.toString()));
}

/// Exercise the same PDF, curve, and pixel expectations on both PDFium backends.
Future<void> verifyDarkModeChart(void Function(List<int>, List<int>) expectColors) async {
  final document = await PdfDocument.openData(_chart());
  Future<List<int>> colors(int flags) async {
    final image = (await document.pages.single.render(flags: flags))!;
    try {
      int pixelAt(int x) {
        final i = (image.width * 5 + x) * 4;
        return (image.pixels[i + 2] << 16) | (image.pixels[i + 1] << 8) | image.pixels[i];
      }

      // The glyph occupies only part of the final cell. Its contrast against the
      // paper shows that text is still recolored when paths keep their colors.
      final paper = pixelAt(69);
      final hasContrastingText = [for (var x = 60; x < 69; x++) pixelAt(x)].any((color) => color != paper);
      return [
        for (final x in [5, 15, 25, 35, 45, 55]) pixelAt(x),
        hasContrastingText ? 1 : 0,
      ];
    } finally {
      image.dispose();
    }
  }

  try {
    final original = await colors(PdfPageRenderFlags.none);
    expectColors(original, [0x800000, 0x0000ff, 0xffffff, 0, 0xffffff, 0, 1]);
    expectColors(await colors(PdfPageRenderFlags.darkMode), [0xff7f7f, 0x0000ff, 0, 0xffffff, 0, 0xffffff, 1]);
    expectColors(await colors(PdfPageRenderFlags.darkMode | PdfPageRenderFlags.preserveVectorArtwork), [
      0xff7f7f,
      0x0000ff,
      0xffffff,
      0,
      0,
      0xffffff,
      1,
    ]);
    final custom = PdfDarkModeToneCurve((l) => 0.5);
    expectColors(await custom.run(() => colors(PdfPageRenderFlags.darkMode)), [
      0xff0000,
      0x0000ff,
      0x808080,
      0x808080,
      0x808080,
      0x808080,
      0,
    ]);
    expectColors(await colors(PdfPageRenderFlags.none), original);
  } finally {
    await document.dispose();
  }
}
