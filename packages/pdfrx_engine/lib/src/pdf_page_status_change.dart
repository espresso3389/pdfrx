import 'dart:async';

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

/// Helper used by `PdfDocumentUpdateBatcher` implementations to defer and merge
/// [PdfPageStatusChange] maps across nested `batchUpdates` scopes.
class PdfPageStatusChangeBatcher {
  int _depth = 0;
  bool _hasPendingEvent = false;
  final Map<int, PdfPageStatusChange> _pending = {};

  /// Whether a `batchUpdates` scope is currently active.
  bool get isBatching => _depth > 0;

  /// Runs [action] inside a batch scope and invokes [emit] once with the merged
  /// page changes when the outermost scope exits (including on error, if any
  /// changes were recorded).
  Future<T> run<T>(FutureOr<T> Function() action, void Function(Map<int, PdfPageStatusChange> changes) emit) async {
    _depth++;
    try {
      return await action();
    } finally {
      _depth--;
      if (_depth == 0 && _hasPendingEvent) {
        final flushed = Map<int, PdfPageStatusChange>.unmodifiable(_pending);
        _pending.clear();
        _hasPendingEvent = false;
        emit(flushed);
      }
    }
  }

  /// Emits [changes] immediately via [emit], or buffers and merges them if a
  /// batch scope is currently active.
  void emitOrBuffer(Map<int, PdfPageStatusChange> changes, void Function(Map<int, PdfPageStatusChange> changes) emit) {
    if (_depth == 0) {
      emit(changes);
      return;
    }
    _hasPendingEvent = true;
    for (final entry in changes.entries) {
      final pageNumber = entry.key;
      final incoming = entry.value;
      final existing = _pending[pageNumber];
      _pending[pageNumber] = existing == null ? incoming : _merge(existing, incoming);
    }
  }

  static PdfPageStatusChange _merge(PdfPageStatusChange existing, PdfPageStatusChange incoming) {
    if (existing is PdfPageStatusModified && incoming is PdfPageStatusModified) {
      return PdfPageStatusModified(
        page: incoming.page,
        isContentChanged: existing.isContentChanged || incoming.isContentChanged,
        isTextChanged: existing.isTextChanged || incoming.isTextChanged,
      );
    }
    if (existing is PdfPageStatusMoved && incoming is PdfPageStatusMoved) {
      return PdfPageStatusMoved(page: incoming.page, oldPageNumber: existing.oldPageNumber);
    }
    return PdfPageStatusModified(page: incoming.page, isContentChanged: true, isTextChanged: true);
  }
}
