import 'pdf_page.dart';

/// Enum representing the type of PDF page status change.
enum PdfPageStatusChangeType {
  /// Page has been moved inside the same document.
  moved,

  /// Page has been newly added or modified.
  modified,
}

/// Base class for PDF page status change.
abstract class PdfPageStatusChange {
  const PdfPageStatusChange();

  /// Type of the status change.
  PdfPageStatusChangeType get type;

  /// The page that has changed.
  ///
  /// This is a new instance of the page after the change.
  PdfPage get page;

  /// Create [PdfPageStatusMoved].
  static PdfPageStatusChange moved({required PdfPage page, required int oldPageNumber}) =>
      PdfPageStatusMoved(page: page, oldPageNumber: oldPageNumber);

  /// Return [PdfPageStatusModified].
  ///
  /// Set [isContentChanged] to false only when measuring existing page metadata
  /// without changing the page's rendered content. Set [isTextChanged] to false
  /// for in-place visual edits (such as annotation edits) that do not alter the
  /// underlying page text stream.
  static PdfPageStatusChange modified({required PdfPage page, bool isContentChanged = true, bool? isTextChanged}) =>
      PdfPageStatusModified(page: page, isContentChanged: isContentChanged, isTextChanged: isTextChanged);
}

/// Event that is triggered when a PDF page is moved inside the same document.
class PdfPageStatusMoved extends PdfPageStatusChange {
  const PdfPageStatusMoved({required this.page, required this.oldPageNumber});

  @override
  final PdfPage page;

  final int oldPageNumber;

  @override
  PdfPageStatusChangeType get type => PdfPageStatusChangeType.moved;

  @override
  int get hashCode => oldPageNumber.hashCode;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfPageStatusMoved && other.oldPageNumber == oldPageNumber;
  }

  @override
  String toString() => 'PdfPageStatusMoved(oldPageNumber: $oldPageNumber)';
}

/// Event that is triggered when a PDF page is modified or newly added.
class PdfPageStatusModified extends PdfPageStatusChange {
  const PdfPageStatusModified({required this.page, this.isContentChanged = true, bool? isTextChanged})
    : isTextChanged = isTextChanged ?? isContentChanged;

  @override
  final PdfPage page;

  /// Whether the page's content may have changed, even when its size and rotation
  /// are unchanged. Reloads and replacements default to true.
  ///
  /// False identifies a metadata-only update, such as progressive measurement.
  /// Rendered images may be reused only if their geometry also remains valid.
  final bool isContentChanged;

  /// Whether the underlying page text stream may have changed.
  ///
  /// Defaults to [isContentChanged]. Set to `false` for annotation-only edits
  /// so viewers can preserve cached page text and active text selections.
  final bool isTextChanged;

  @override
  PdfPageStatusChangeType get type => PdfPageStatusChangeType.modified;

  @override
  int get hashCode => Object.hash(isContentChanged, isTextChanged);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PdfPageStatusModified &&
        other.isContentChanged == isContentChanged &&
        other.isTextChanged == isTextChanged;
  }

  @override
  String toString() => 'PdfPageStatusModified(isContentChanged: $isContentChanged, isTextChanged: $isTextChanged)';
}
