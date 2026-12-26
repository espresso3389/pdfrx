import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:test/test.dart';

import 'utils.dart';

void main() {
  setUp(() => pdfrxInitialize(tmpPath: tmpRoot.path));

  test('loadOutline terminates on a circular outline', () async {
    final document = await PdfDocument.openData(buildPdfWithCircularOutline(), sourceName: 'circular-outline.pdf');
    addTearDown(document.dispose);
    final outline = await document.loadOutline().timeout(const Duration(seconds: 10));
    expect(outline.map((node) => node.title), ['A', 'B']);
    expect(outline.every((node) => node.children.isEmpty), isTrue);
  });
}
