import 'pdf_page.dart';
import 'pdf_rect.dart';

part 'pdf_structure_resolver.dart';

/// Amount of content to resolve during page structure extraction.
enum PdfStructDetail { hierarchy, text, textAndRects }

/// Optional backend capability for tagged PDFs.
abstract interface class PdfPageStructTreeSource {
  Future<PdfPageStructTree?> loadStructTree({PdfStructDetail detail = PdfStructDetail.textAndRects});
}

extension PdfPageStructure on PdfPage {
  /// Reads this loaded page's logical structure, or null if none is available.
  /// Throws [UnsupportedError] for backends without the capability and
  /// [StateError] for an unavailable PDFium page. For progressive loading,
  /// call this on the page returned by [PdfPageBaseExtensions.ensureLoaded].
  ///
  /// See [Exploring tagged PDF structure](https://github.com/espresso3389/pdfrx/blob/master/doc/Tagged-PDF-Structure.md)
  /// for a heading navigation example and an interactive structure explorer.
  Future<PdfPageStructTree?> loadStructTree({PdfStructDetail detail = PdfStructDetail.textAndRects}) async {
    if (this case final PdfPageStructTreeSource source) return source.loadStructTree(detail: detail);
    throw UnsupportedError('This backend does not support page structure');
  }
}

/// A snapshot of the logical structure visible on one page.
final class PdfPageStructTree {
  PdfPageStructTree(this.pageNumber, Iterable<PdfStructElement> roots) : roots = List.unmodifiable(roots);
  final int pageNumber;
  final List<PdfStructElement> roots;

  /// H1 through H6 in depth-first logical order.
  Iterable<PdfStructElement> get headings => roots.expand((root) => root._headings);
}

int? _headingLevel(String tag) {
  if (tag.length != 2 || !tag.startsWith('H')) return null;
  final level = tag.codeUnitAt(1) - 48;
  return level >= 1 && level <= 6 ? level : null;
}

sealed class PdfStructNode {
  const PdfStructNode();
}

/// Structure element whose children retain their order in the PDF.
final class PdfStructElement extends PdfStructNode {
  PdfStructElement(
    this.type,
    Iterable<PdfStructNode> children, {
    this.standardType,
    this.actualText,
    this.altText,
    this.language,
  }) : children = List.unmodifiable(children);

  /// Tag reported by the backend. PDFium may already have applied a role mapping.
  final String type;

  /// Standard role when identified by the backend.
  final String? standardType;

  /// Semantic replacement text supplied by the PDF.
  final String? actualText;

  /// Alternative description supplied by the PDF.
  final String? altText;
  final String? language;
  final List<PdfStructNode> children;

  int? get headingLevel => _headingLevel(standardType ?? type);

  Iterable<PdfStructElement> get _headings sync* {
    if (headingLevel != null) yield this;
    for (final child in children.whereType<PdfStructElement>()) {
      yield* child._headings;
    }
  }

  Iterable<PdfStructContentResult> get _results sync* {
    for (final child in children) {
      switch (child) {
        case PdfStructContent():
          yield child.result;
        case PdfStructElement():
          yield* child._results;
      }
    }
  }

  /// One-line label, or null if any observable content slot is unresolved.
  String? get displayText {
    final label = StringBuffer();
    PdfStructRun? previous;
    for (final result in _results) {
      if (result is! PdfStructResolved) return null;
      for (final run in result.runs) {
        // Adjacent source runs may split a word across nested structure elements.
        if (previous != null && (run._start == null || previous._end != run._start)) label.write(' ');
        label.write(run.text);
        previous = run;
      }
    }
    return label.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// First drawable source rectangle in logical order, if known.
  PdfRect? get firstContentRect {
    for (final result in _results) {
      if (result is! PdfStructResolved) return null;
      for (final run in result.runs) {
        final rects = run.rects;
        if (rects == null) return null;
        for (final rect in rects) {
          if (rect.isNotEmpty) return rect;
        }
      }
    }
    return null;
  }
}

/// A single content reference at its original position among structure children.
final class PdfStructContent extends PdfStructNode {
  const PdfStructContent(this.result, {this.markedContentId});

  /// Diagnostic ID, scoped to the content stream.
  final int? markedContentId;
  final PdfStructContentResult result;
}

sealed class PdfStructContentResult {
  const PdfStructContentResult();
}

/// The caller requested only the structure hierarchy.
final class PdfStructNotRequested extends PdfStructContentResult {
  const PdfStructNotRequested();
}

/// Text runs attributed to this slot. A resolved slot may contain no text.
final class PdfStructResolved extends PdfStructContentResult {
  PdfStructResolved(Iterable<PdfStructRun> runs) : runs = List.unmodifiable(runs);
  final List<PdfStructRun> runs;
}

final class PdfStructUnresolved extends PdfStructContentResult {
  const PdfStructUnresolved(this.reason);
  final PdfStructUnresolvedReason reason;
}

enum PdfStructUnresolvedReason {
  /// The same MCID belongs to multiple possible stream occurrences.
  ambiguousScope,

  /// The backend could not identify or fully resolve this content reference.
  unavailable,
}

/// Text with its source rectangles, in the same coordinates as [PdfPage.loadText].
final class PdfStructRun {
  PdfStructRun(String text, {Iterable<PdfRect>? rects}) : this._(text, rects, null, null);
  PdfStructRun._(this.text, Iterable<PdfRect>? boxes, this._start, this._end)
    : rects = boxes == null ? null : List.unmodifiable(boxes);
  final String text;

  /// Null when omitted or unavailable; rectangles use page coordinates.
  final List<PdfRect>? rects;
  final int? _start, _end;
}
