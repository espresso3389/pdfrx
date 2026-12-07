import 'package:pdfrx_engine/src/pdf_structure.dart';
import 'package:test/test.dart';

void main() {
  const box = [10, 20, 16, 10];
  PdfStructElement heading(List<List<int>?> boxes) {
    return resolvePdfiumStructure(
      {
        'roots': [
          {
            'type': 'H1',
            'children': [0],
          },
        ],
        'objects': [
          [-1, 0],
        ],
        'chars': [
          for (final (i, rect) in boxes.indexed) [0, 65 + i, false, rect],
        ],
      },
      PdfStructDetail.textAndRects,
      1,
      0,
      0,
    )!.headings.single;
  }

  test('missing later geometry keeps established first target and contiguous text', () {
    final h = heading([box, null]);
    expect(h.displayText, 'AB');
    expect(h.firstContentRect?.left, 10);
    final runs = ((h.children.single as PdfStructContent).result as PdfStructResolved).runs;
    expect(runs.last.rects, isNull);
    expect(heading([null, box]).firstContentRect, isNull);
  });

  test('a measured glyph without drawable extent has an empty rectangle list', () {
    final h = heading([
      [10, 10, 10, 10],
    ]);
    final runs = ((h.children.single as PdfStructContent).result as PdfStructResolved).runs;
    expect(runs.single.rects, isEmpty);
    expect(h.displayText, 'A');
    expect(h.firstContentRect, isNull);
  });
}
