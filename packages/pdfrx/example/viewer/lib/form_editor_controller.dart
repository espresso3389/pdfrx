import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:pdfrx/pdfrx.dart';

import 'form_script_evaluator.dart';

class _FormHistoryEntry {
  const _FormHistoryEntry({required this.pageNumber, required this.before, required this.after});

  final int pageNumber;
  final PdfFormField before;
  final PdfFormField after;
}

/// Manages interactive AcroForm field inspection, editing, and undo/redo across pages.
class FormEditorController extends ChangeNotifier {
  FormEditorController({this.onDocumentMutated, this.onValidationError, this.onButtonAction});

  final VoidCallback? onDocumentMutated;
  final void Function(String message)? onValidationError;
  final void Function(PdfFormActionResult result)? onButtonAction;

  PdfDocument? _document;
  StreamSubscription<PdfDocumentEvent>? _docEventSub;
  int _documentGeneration = 0;

  final Map<int, List<PdfFormField>> _fieldsByPage = {};
  final Map<int, Future<List<PdfFormField>>> _loadingPages = {};
  final Map<int, int> _pendingSelfEvents = {};
  final Map<({int pageNumber, int annotationIndex}), String> _validationErrors = {};
  Future<void> _mutationChain = Future<void>.value();

  final List<_FormHistoryEntry> _undoStack = [];
  final List<_FormHistoryEntry> _redoStack = [];
  bool _isReplayingHistory = false;

  bool _highlightFields = true;
  ({int pageNumber, int annotationIndex})? _activeTextField;
  VoidCallback? _activeTextCommitter;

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

  String? validationErrorFor(int pageNumber, int annotationIndex) =>
      _validationErrors[(pageNumber: pageNumber, annotationIndex: annotationIndex)];

  /// Returns whether [field] is required and currently empty on [pageNumber].
  bool isMissingRequired(int pageNumber, PdfFormField field) {
    if (!field.isRequired || field.isHidden) return false;
    return switch (field) {
      PdfTextFormField() => field.value.trim().isEmpty,
      PdfCheckBoxFormField() => !field.isChecked,
      PdfComboBoxFormField() => field.selectedIndices.isEmpty && (field.value == null || field.value!.trim().isEmpty),
      PdfListBoxFormField() => field.selectedIndices.isEmpty,
      PdfRadioButtonFormField() =>
        !(_fieldsByPage[pageNumber]?.any((f) => f is PdfRadioButtonFormField && f.name == field.name && f.isChecked) ??
            false),
      PdfPushButtonFormField() || PdfSignatureFormField() || PdfUnknownFormField() => false,
    };
  }

  /// Returns the display names of all visible required fields that are currently empty
  /// across loaded pages.
  List<String> findMissingRequiredFieldNames() {
    final missing = <String>[];
    final seen = <String>{};
    for (final entry in _fieldsByPage.entries) {
      final pageNumber = entry.key;
      for (final field in entry.value) {
        if (!isMissingRequired(pageNumber, field)) continue;
        final label = field.alternateName ?? (field.name.isNotEmpty ? field.name : 'Field #${field.annotationIndex}');
        if (seen.add(label)) missing.add(label);
      }
    }
    return missing;
  }

  void clearValidationError(int pageNumber, int annotationIndex) {
    if (_validationErrors.remove((pageNumber: pageNumber, annotationIndex: annotationIndex)) != null) {
      notifyListeners();
    }
  }

  void toggleHighlightFields() {
    _highlightFields = !_highlightFields;
    notifyListeners();
  }

  void beginTextEdit(int pageNumber, int annotationIndex, {VoidCallback? onCommit}) {
    final next = (pageNumber: pageNumber, annotationIndex: annotationIndex);
    if (_activeTextField != null && _activeTextField != next) {
      commitActiveTextEdit();
    }
    _activeTextField = next;
    _activeTextCommitter = onCommit;
    notifyListeners();
  }

  /// Commits any active inline text field edit before closing it.
  void commitActiveTextEdit() {
    final committer = _activeTextCommitter;
    if (committer != null) {
      _activeTextCommitter = null;
      committer();
    } else {
      endTextEdit();
    }
  }

  void endTextEdit({int? pageNumber, int? annotationIndex}) {
    final current = _activeTextField;
    if (current == null) return;
    if (pageNumber != null && current.pageNumber != pageNumber) return;
    if (annotationIndex != null && current.annotationIndex != annotationIndex) return;
    _activeTextField = null;
    _activeTextCommitter = null;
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
    _validationErrors.clear();
    _undoStack.clear();
    _redoStack.clear();
    _activeTextField = null;
    _activeTextCommitter = null;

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
    } catch (e, st) {
      debugPrint('FormEditorController._refreshPageInPlace($pageNumber) failed: $e\n$st');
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
    if (!page.isLoaded) {
      return Future<List<PdfFormField>>.value(const []);
    }
    final future = page
        .loadFormFields()
        .then((fields) {
          if (_documentGeneration == gen) {
            _fieldsByPage[pageNumber] = fields;
            notifyListeners();
          }
          return fields;
        })
        .catchError((Object e, StackTrace st) {
          debugPrint('FormEditorController.ensurePageLoaded($pageNumber) failed: $e\n$st');
          return const <PdfFormField>[];
        })
        .whenComplete(() {
          if (_documentGeneration == gen) {
            _loadingPages.remove(pageNumber);
          }
        });
    _loadingPages[pageNumber] = future;
    return future;
  }

  Future<void> _enqueue(Future<void> Function() action) {
    final next = _mutationChain
        .catchError((Object e, StackTrace st) {
          debugPrint('FormEditorController mutation failed: $e\n$st');
        })
        .then((_) => action());
    _mutationChain = next;
    return next;
  }

  /// Updates a form field on [pageNumber], running safe declarative validation,
  /// formatting, and dependent calculations.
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

      var fieldToWrite = updatedField;
      final key = (pageNumber: pageNumber, annotationIndex: updatedField.annotationIndex);
      if (fieldToWrite is PdfTextFormField && !_isReplayingHistory) {
        final error = FormScriptEvaluator.validate(fieldToWrite, fieldToWrite.value);
        if (error != null) {
          _validationErrors[key] = error;
          onValidationError?.call(error);
          notifyListeners();
          return;
        }
        _validationErrors.remove(key);
        final formatted = FormScriptEvaluator.format(fieldToWrite, fieldToWrite.value);
        if (formatted != fieldToWrite.value) {
          fieldToWrite = fieldToWrite.copyWith(value: formatted);
        }
      } else {
        _validationErrors.remove(key);
      }

      if (before == fieldToWrite) {
        notifyListeners();
        return;
      }

      await doc.batchUpdates(() async {
        _pendingSelfEvents[pageNumber] = (_pendingSelfEvents[pageNumber] ?? 0) + 1;
        try {
          final committed = await page.updateFormField(fieldToWrite);
          if (_documentGeneration != gen) return;

          List<PdfFormField> updatedList;
          // Radio buttons mutate sibling widgets in the same group, so reload the page's fields.
          if (fieldToWrite is PdfRadioButtonFormField) {
            updatedList = await page.loadFormFields();
          } else if (idx >= 0) {
            final nextList = List<PdfFormField>.of(currentList);
            nextList[idx] = committed;
            updatedList = List<PdfFormField>.unmodifiable(nextList);
          } else {
            updatedList = await page.loadFormFields();
          }
          _fieldsByPage[pageNumber] = updatedList;

          // Evaluate safe declarative calculations on dependent fields on this page.
          await _recalculatePageFields(page, pageNumber, updatedList, gen);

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
    });
  }

  Future<void> _recalculatePageFields(PdfPage page, int pageNumber, List<PdfFormField> fields, int gen) async {
    final hasCalc = fields.any((f) => f.actions?.calculateScript != null && f.actions!.calculateScript!.isNotEmpty);
    if (!hasCalc) return;

    final valuesByName = <String, String>{};
    for (final f in fields) {
      if (f.name.isEmpty) continue;
      if (f is PdfTextFormField) {
        valuesByName[f.name] = f.value;
      } else if (f is PdfComboBoxFormField && f.value != null) {
        valuesByName[f.name] = f.value!;
      }
    }

    final nextList = List<PdfFormField>.of(fields);
    var anyUpdated = false;
    for (var i = 0; i < nextList.length; i++) {
      final target = nextList[i];
      if (target is! PdfTextFormField) continue;
      final computed = FormScriptEvaluator.evaluateCalculation(target, valuesByName);
      if (computed == null || computed == target.value) continue;

      final committed = await page.updateFormField(target.copyWith(value: computed), ignoreReadOnly: true);
      if (_documentGeneration != gen) return;
      nextList[i] = committed;
      valuesByName[target.name] = committed is PdfTextFormField ? committed.value : computed;
      anyUpdated = true;
    }
    if (anyUpdated && _documentGeneration == gen) {
      _fieldsByPage[pageNumber] = List<PdfFormField>.unmodifiable(nextList);
    }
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

  /// Activates a push button form widget on [pageNumber] (e.g. ResetForm, Hide, GoTo, URI).
  Future<void> activateButton(int pageNumber, int annotationIndex) {
    commitActiveTextEdit();
    final gen = _documentGeneration;
    return _enqueue(() async {
      final doc = _document;
      if (doc == null || _documentGeneration != gen) return;
      if (pageNumber < 1 || pageNumber > doc.pages.length) return;
      final page = doc.pages[pageNumber - 1];
      if (!page.supportsFormEditing) return;

      _pendingSelfEvents[pageNumber] = (_pendingSelfEvents[pageNumber] ?? 0) + 1;
      try {
        final result = await page.activateFormButton(annotationIndex);
        if (_documentGeneration != gen) return;
        if (result.didModifyForm) {
          _validationErrors.clear();
          // Refresh cached pages in place without clearing overlays.
          for (final cachedPage in _fieldsByPage.keys.toList()) {
            await _refreshPageInPlace(cachedPage);
          }
          onDocumentMutated?.call();
        } else {
          // No page-status event was emitted; decrement our pending-event guard.
          final pending = _pendingSelfEvents[pageNumber] ?? 0;
          if (pending <= 1) {
            _pendingSelfEvents.remove(pageNumber);
          } else {
            _pendingSelfEvents[pageNumber] = pending - 1;
          }
        }
        onButtonAction?.call(result);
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

  @override
  void dispose() {
    _docEventSub?.cancel();
    _docEventSub = null;
    super.dispose();
  }
}
