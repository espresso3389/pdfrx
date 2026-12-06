import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:pdfrx/src/widgets/internals/text_semantics_cache.dart';

PdfPageText text(String value, {int pageNumber = 1}) => PdfPageText(
  pageNumber: pageNumber,
  fullText: value,
  charRects: [for (var i = 0; i < value.length; i++) PdfRect(i.toDouble(), 10, i + 1.0, 0)],
  fragments: const [],
);

void main() {
  test('twenty pans over 10000 characters do not read character bounds again', () {
    var reads = 0;
    final pageText = PdfPageText(
      pageNumber: 1,
      fullText: 'א' * 10000,
      charRects: List.generate(10000, (_) => _CountingRect(() => reads++)),
      fragments: const [],
    );
    final cache = PdfTextSemanticsCache();
    cache.lines(pageText);
    expect(reads, greaterThan(0));
    final firstReads = reads;
    for (var i = 0; i < 20; i++) {
      cache.lines(pageText);
    }
    expect(reads, firstReads);
  });

  test('pan reuses line geometry; a new text snapshot replaces it', () {
    final cache = PdfTextSemanticsCache();
    final original = text('שלום\nworld');
    final lines = cache.lines(original);
    for (var i = 0; i < 20; i++) {
      expect(cache.lines(original), same(lines));
    }
    expect(lines.map((line) => line.text), ['שלום', 'world']);
    expect(cache.lines(text('updated')).single.text, 'updated');
    cache.clear();
    expect(cache.lines(original), isNot(same(lines)));
  });

  test('character and page budgets evict the least recently used snapshot', () {
    final cache = PdfTextSemanticsCache(maximumCharacters: 8, maximumPages: 2);
    final first = text('abcd');
    final second = text('efgh');
    final firstLines = cache.lines(first);
    final secondLines = cache.lines(second);
    expect(cache.lines(first), same(firstLines));
    cache.lines(text('ijkl'));
    expect(cache.lines(first), same(firstLines));
    expect(cache.lines(second), isNot(same(secondLines)));
    final oversized = text('123456789');
    expect(cache.lines(oversized), isNot(same(cache.lines(oversized))));
  });

  test('invalidating a page drops only that page and frees its budget', () {
    final cache = PdfTextSemanticsCache(maximumCharacters: 8, maximumPages: 4);
    final first = text('abcd');
    final second = text('efgh', pageNumber: 2);
    final firstLines = cache.lines(first);
    final secondLines = cache.lines(second);
    cache.invalidatePage(1);
    expect(cache.lines(second), same(secondLines));
    expect(cache.lines(first), isNot(same(firstLines)));
    expect(cache.lines(second), same(secondLines));
  });
}

class _CountingRect extends PdfRect {
  _CountingRect(this.onRead) : super(0, 10, 1, 0);
  final void Function() onRead;

  @override
  double get left {
    onRead();
    return super.left;
  }
}
