import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

class _FormHistoryEntry {
  const _FormHistoryEntry({required this.pageNumber, required this.before, required this.after});

  final int pageNumber;
  final PdfFormField before;
  final PdfFormField after;
}

/// Manages interactive AcroForm field inspection, editing, and undo/redo across pages.
class FormEditorController extends ChangeNotifier {
  FormEditorController({this.onDocumentMutated});

  final VoidCallback? onDocumentMutated;

  PdfDocument? _document;
  StreamSubscription<PdfDocumentEvent>? _docEventSub;
  int _documentGeneration = 0;

  final Map<int, List<PdfFormField>> _fieldsByPage = {};
  final Map<int, Future<List<PdfFormField>>> _loadingPages = {};
  final Map<int, int> _pendingSelfEvents = {};
  Future<void> _mutationChain = Future<void>.value();

  final List<_FormHistoryEntry> _undoStack = [];
  final List<_FormHistoryEntry> _redoStack = [];
  bool _isReplayingHistory = false;

  bool _highlightFields = true;
  ({int pageNumber, int annotationIndex})? _activeTextField;

  PdfDocument? get document => _document;

  bool get supportsEditing {
    final doc = _document;
    if (doc == null || doc.pages.isEmpty) return false;
    return doc.pages.first.supportsFormEditing;
  }

  /// True when the attached document has an interactive form and the backend supports editing.
  bool get hasForm {
    final doc = _document;
    if (doc == null) return false;
    return doc.formType != PdfFormType.none && supportsEditing;
  }

  bool get highlightFields => _highlightFields;

  ({int pageNumber, int annotationIndex})? get activeTextField => _activeTextField;

  bool get isTextEditing => _activeTextField != null;

  bool get canUndo => _undoStack.isNotEmpty;

  bool get canRedo => _redoStack.isNotEmpty;

  void toggleHighlightFields() {
    _highlightFields = !_highlightFields;
    notifyListeners();
  }

  void beginTextEdit(int pageNumber, int annotationIndex) {
    final next = (pageNumber: pageNumber, annotationIndex: annotationIndex);
    if (_activeTextField == next) return;
    _activeTextField = next;
    notifyListeners();
  }

  void endTextEdit({int? pageNumber, int? annotationIndex}) {
    final current = _activeTextField;
    if (current == null) return;
    if (pageNumber != null && current.pageNumber != pageNumber) return;
    if (annotationIndex != null && current.annotationIndex != annotationIndex) return;
    _activeTextField = null;
    notifyListeners();
  }

  void attachDocument(PdfDocument? document) {
    if (identical(_document, document)) return;
    _documentGeneration++;
    _docEventSub?.cancel();
    _docEventSub = null;
    _document = document;
    _fieldsByPage.clear();
    _loadingPages.clear();
    _pendingSelfEvents.clear();
    _undoStack.clear();
    _redoStack.clear();
    _activeTextField = null;

    if (document != null) {
      _docEventSub = document.events.listen(_onDocumentEvent);
    }
    notifyListeners();
  }

  void _onDocumentEvent(PdfDocumentEvent event) {
    if (event is! PdfDocumentPageStatusChangedEvent) return;
    if (!hasForm) return;
    for (final entry in event.changes.entries) {
      final pageNumber = entry.key;
      final change = entry.value;
      if (change is PdfPageStatusModified && change.isContentChanged) {
        final pending = _pendingSelfEvents[pageNumber] ?? 0;
        if (pending > 0) {
          if (pending == 1) {
            _pendingSelfEvents.remove(pageNumber);
          } else {
            _pendingSelfEvents[pageNumber] = pending - 1;
          }
          continue;
        }
        // Refresh in place without clearing _fieldsByPage so overlays never flicker.
        if (_fieldsByPage.containsKey(pageNumber)) {
          unawaited(_refreshPageInPlace(pageNumber));
        }
      } else if (change is PdfPageStatusMoved) {
        _fieldsByPage.clear();
        _pendingSelfEvents.clear();
        _activeTextField = null;
        notifyListeners();
        break;
      }
    }
  }

  Future<void> _refreshPageInPlace(int pageNumber) async {
    final doc = _document;
    if (doc == null || !hasForm || pageNumber < 1 || pageNumber > doc.pages.length) return;
    final gen = _documentGeneration;
    try {
      final fields = await doc.pages[pageNumber - 1].loadFormFields();
      if (_documentGeneration == gen) {
        _fieldsByPage[pageNumber] = fields;
        notifyListeners();
      }
    } catch (_) {
      // Ignore transient errors during document disposal or reload.
    }
  }

  List<PdfFormField>? fieldsForPage(int pageNumber) => _fieldsByPage[pageNumber];

  Future<List<PdfFormField>> ensurePageLoaded(int pageNumber) {
    final existing = _fieldsByPage[pageNumber];
    if (existing != null) return Future<List<PdfFormField>>.value(existing);
    final inflight = _loadingPages[pageNumber];
    if (inflight != null) return inflight;

    final doc = _document;
    if (doc == null || !hasForm || pageNumber < 1 || pageNumber > doc.pages.length) {
      return Future<List<PdfFormField>>.value(const []);
    }
    final gen = _documentGeneration;
    final page = doc.pages[pageNumber - 1];
    final future = page
        .loadFormFields()
        .then((fields) {
          if (_documentGeneration == gen) {
            _fieldsByPage[pageNumber] = fields;
            notifyListeners();
          }
          return fields;
        })
        .catchError((Object _) => const <PdfFormField>[])
        .whenComplete(() {
          if (_documentGeneration == gen) {
            _loadingPages.remove(pageNumber);
          }
        });
    _loadingPages[pageNumber] = future;
    return future;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _mutationChain.catchError((Object _) {}).then((_) => action());
    _mutationChain = next;
    return next;
  }

  /// Updates a form field on [pageNumber] and refreshes cached state.
  Future<void> updateField(int pageNumber, PdfFormField updatedField, {bool recordHistory = true}) {
    final gen = _documentGeneration;
    return _enqueue(() async {
      final doc = _document;
      if (doc == null || _documentGeneration != gen) return;
      if (pageNumber < 1 || pageNumber > doc.pages.length) return;
      final page = doc.pages[pageNumber - 1];
      if (!page.supportsFormEditing) return;

      final currentList = _fieldsByPage[pageNumber] ?? await page.loadFormFields();
      final idx = currentList.indexWhere((f) => f.annotationIndex == updatedField.annotationIndex);
      final before = idx >= 0 ? currentList[idx] : null;
      if (before == updatedField) return;

      _pendingSelfEvents[pageNumber] = (_pendingSelfEvents[pageNumber] ?? 0) + 1;
      try {
        final committed = await page.updateFormField(updatedField);
        if (_documentGeneration != gen) return;

        // Radio buttons mutate sibling widgets in the same group, so reload the page's fields.
        if (updatedField is PdfRadioButtonFormField) {
          _fieldsByPage[pageNumber] = await page.loadFormFields();
        } else if (idx >= 0) {
          final nextList = List<PdfFormField>.of(currentList);
          nextList[idx] = committed;
          _fieldsByPage[pageNumber] = List<PdfFormField>.unmodifiable(nextList);
        } else {
          _fieldsByPage[pageNumber] = await page.loadFormFields();
        }

        if (recordHistory && !_isReplayingHistory && before != null) {
          _undoStack.add(_FormHistoryEntry(pageNumber: pageNumber, before: before, after: committed));
          _redoStack.clear();
        }
        onDocumentMutated?.call();
        notifyListeners();
      } catch (_) {
        final pending = _pendingSelfEvents[pageNumber] ?? 0;
        if (pending <= 1) {
          _pendingSelfEvents.remove(pageNumber);
        } else {
          _pendingSelfEvents[pageNumber] = pending - 1;
        }
        rethrow;
      }
    });
  }

  Future<void> undo() async {
    if (_undoStack.isEmpty) return;
    final entry = _undoStack.removeLast();
    _isReplayingHistory = true;
    try {
      await updateField(entry.pageNumber, entry.before, recordHistory: false);
      _redoStack.add(entry);
    } finally {
      _isReplayingHistory = false;
      notifyListeners();
    }
  }

  Future<void> redo() async {
    if (_redoStack.isEmpty) return;
    final entry = _redoStack.removeLast();
    _isReplayingHistory = true;
    try {
      await updateField(entry.pageNumber, entry.after, recordHistory: false);
      _undoStack.add(entry);
    } finally {
      _isReplayingHistory = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _docEventSub?.cancel();
    _docEventSub = null;
    super.dispose();
  }
}
