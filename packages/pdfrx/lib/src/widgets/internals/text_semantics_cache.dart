import 'dart:collection';

import 'package:pdfrx_engine/pdfrx_engine.dart';

typedef PdfTextSemanticsLine = ({String text, PdfRect bounds, PdfTextDirection direction});

class PdfTextSemanticsCache {
  PdfTextSemanticsCache({this.maximumCharacters = 256 * 1024, this.maximumPages = 16});

  final int maximumCharacters;
  final int maximumPages;
  final _entries = LinkedHashMap<PdfPageText, List<PdfTextSemanticsLine>>.identity();
  int _characters = 0;

  List<PdfTextSemanticsLine> lines(PdfPageText text) {
    final cached = _entries.remove(text);
    if (cached != null) {
      _entries[text] = cached;
      return cached;
    }
    final lines = _enumerate(text).toList(growable: false);
    if (maximumPages <= 0 || text.fullText.length > maximumCharacters) return lines;
    while (_entries.isNotEmpty &&
        (_entries.length >= maximumPages || _characters + text.fullText.length > maximumCharacters)) {
      final oldest = _entries.keys.first;
      _characters -= oldest.fullText.length;
      _entries.remove(oldest);
    }
    _entries[text] = lines;
    _characters += text.fullText.length;
    return lines;
  }

  /// Drops cached lines for [pageNumber] so replaced page texts are not kept alive.
  void invalidatePage(int pageNumber) {
    _entries.removeWhere((text, _) {
      if (text.pageNumber != pageNumber) return false;
      _characters -= text.fullText.length;
      return true;
    });
  }

  void clear() {
    _entries.clear();
    _characters = 0;
  }

  Iterable<PdfTextSemanticsLine> _enumerate(PdfPageText pageText) sync* {
    var start = 0;
    for (var i = 0; i <= pageText.fullText.length; i++) {
      if (i < pageText.fullText.length && pageText.fullText.codeUnitAt(i) != 0x0a) continue;
      if (start < i) {
        final text = pageText.fullText.substring(start, i).trim();
        if (text.isNotEmpty) {
          yield (
            text: text,
            bounds: pageText.charRects.boundingRect(start: start, end: i),
            direction: pageText.getFragmentForTextIndex(start)?.direction ?? PdfTextDirection.ltr,
          );
        }
      }
      start = i + 1;
    }
  }
}
