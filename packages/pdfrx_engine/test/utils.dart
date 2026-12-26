import 'dart:io';
import 'dart:typed_data';

import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:test/test.dart';

/// Temporary directory for testing.
final tmpRoot = Directory('${Directory.current.path}/test/.tmp');

/// Builds a minimal, uncompressed PDF with [pageCount] blank pages.
///
/// Used to get a document with enough pages that progressive measurement takes a measurable amount of time, without
/// shipping a large test asset. The page sizes vary slightly so that measured pages differ from the placeholders.
///
/// With [contentPathSegments], every page shares one content stream of that many line segments. PDFium parses a
/// page's content when it loads the page, so this sets how long measuring each page takes.
Uint8List buildBlankPdf(int pageCount, {int contentPathSegments = 0}) {
  final hasContent = contentPathSegments > 0;
  final firstPageObject = hasContent ? 4 : 3;
  final content = List.generate(
    contentPathSegments,
    (i) => '${i % 100} ${i % 37} m ${i % 53} ${i % 71} l S',
  ).join('\n');
  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [${List.generate(pageCount, (i) => '${i + firstPageObject} 0 R').join(' ')}] /Count $pageCount >>',
    if (hasContent) '<< /Length ${content.length} >>\nstream\n$content\nendstream',
    for (var i = 0; i < pageCount; i++)
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${200 + i % 7} ${300 + i % 5}]${hasContent ? ' /Contents 3 0 R' : ''} >>',
  ];
  return _buildPdf(objects);
}

/// Builds a 3-page PDF whose second /Kids entry is not a page, so PDFium counts it but FPDF_LoadPage(1) fails.
Uint8List buildPdfWithUnloadablePage({List<int> kids = const [3, 5, 4]}) => _buildPdf([
  '<< /Type /Catalog /Pages 2 0 R >>',
  '<< /Type /Pages /Kids [${kids.map((id) => '$id 0 R').join(' ')}] /Count ${kids.length} >>',
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>',
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 210 310] /Rotate 90 >>',
  '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
]);

/// Builds a 1-page PDF whose outline entries form a circle (A's /Next is B and B's /Next is A).
Uint8List buildPdfWithCircularOutline() => _buildPdf([
  '<< /Type /Catalog /Pages 2 0 R /Outlines 4 0 R >>',
  '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
  '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] >>',
  '<< /Type /Outlines /First 5 0 R /Last 6 0 R /Count 2 >>',
  '<< /Title (A) /Parent 4 0 R /Next 6 0 R /Dest [3 0 R /Fit] >>',
  '<< /Title (B) /Parent 4 0 R /Next 5 0 R >>',
]);

Uint8List _buildPdf(List<String> objects) {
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

/// Test document with all pages.
Future<void> testDocument(PdfDocument doc) async {
  expect(doc.pages.length, greaterThan(0), reason: 'doc.pages.length');
  for (var i = 1; i <= doc.pages.length; i++) {
    await testPage(doc, i);
  }
  doc.dispose();
}

/// Test a page.
Future<void> testPage(PdfDocument doc, int pageNumber) async {
  final page = doc.pages[pageNumber - 1];
  expect(page.pageNumber, pageNumber, reason: 'page.pageNumber ($pageNumber)');
  expect(page.width, greaterThan(0.0), reason: 'Positive page.width');
  expect(page.height, greaterThan(0.0), reason: 'Positive page.height');
  final pageImage = await page.render();
  expect(pageImage, isNotNull);
  expect(pageImage!.width, page.width.toInt(), reason: 'pageImage.width');
  expect(pageImage.height, page.height.toInt(), reason: 'pageImage.height');
  expect(pageImage.width, page.width.toInt(), reason: 'image.width');
  expect(pageImage.height, page.height.toInt(), reason: 'image.height');
  pageImage.dispose();
}
