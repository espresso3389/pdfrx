import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'emoji_rasterizer.dart';

/// Active interaction mode / creation tool in the annotation toolbar.
enum AnnotationTool { objectSelect, textSelect, ink, rectangle, ellipse, freeText, note }

/// Eight resize handles around a single selected annotation.
enum ResizeHandle { topLeft, topCenter, topRight, middleLeft, middleRight, bottomLeft, bottomCenter, bottomRight }

/// An alignment guide line shown in PDF page coordinates while snapping.
class SnapGuide {
  const SnapGuide.vertical(this.coordinate) : isVertical = true;
  const SnapGuide.horizontal(this.coordinate) : isVertical = false;

  final bool isVertical;
  final double coordinate;
}

/// Which property controls are shared by the current multi-selection.
class AnnotationSelectionControls {
  const AnnotationSelectionControls({
    this.stroke = false,
    this.fill = false,
    this.text = false,
    this.opacity = false,
    this.width = false,
    this.isSingleNote = false,
  });

  final bool stroke;
  final bool fill;
  final bool text;
  final bool opacity;
  final bool width;
  final bool isSingleNote;

  bool get hasAnyProperty => stroke || fill || text || opacity || width || isSingleNote;
}

/// Shared / mixed property values across the current selection.
class SelectionPropertySummary {
  const SelectionPropertySummary({
    required this.controls,
    this.strokeColor,
    this.strokeMixed = false,
    this.fillColor,
    this.fillMixed = false,
    this.textColor,
    this.textColorMixed = false,
    this.opacity,
    this.opacityMixed = false,
    this.borderWidth,
    this.borderWidthMixed = false,
    this.fontSize,
    this.fontSizeMixed = false,
    this.textAlign,
    this.textVerticalAlign,
    this.textAlignMixed = false,
  });

  final AnnotationSelectionControls controls;
  final int? strokeColor;
  final bool strokeMixed;
  final int? fillColor;
  final bool fillMixed;
  final int? textColor;
  final bool textColorMixed;
  final double? opacity;
  final bool opacityMixed;
  final double? borderWidth;
  final bool borderWidthMixed;
  final double? fontSize;
  final bool fontSizeMixed;
  final PdfTextAlignment? textAlign;
  final PdfTextVerticalAlignment? textVerticalAlign;
  final bool textAlignMixed;
}

/// Preset swatch colors matching pdfrx_web's annotation toolbar.
const List<(int rgb, String label)> kAnnotationPresetColors = [
  (0xE53935, 'Red'),
  (0x1E88E5, 'Blue'),
  (0x43A047, 'Green'),
  (0xFBC02D, 'Yellow'),
  (0x8E24AA, 'Purple'),
  (0x000000, 'Black'),
  (0xFFFFFF, 'White'),
];

const List<double> kAnnotationThicknessPresets = [1, 2, 3, 4, 6, 8];
const List<double> kAnnotationOpacityPresets = [0.25, 0.5, 0.75, 1.0];
const List<double> kAnnotationFontSizePresets = [10, 12, 14, 18, 24, 32];

enum _HistoryOpType { add, update, replace, remove }

class _HistoryOp {
  _HistoryOp({required this.type, required this.pageNumber, required this.objectId, this.before, this.after});

  final _HistoryOpType type;
  final int pageNumber;
  final int objectId;
  final PdfAnnotation? before;
  final PdfAnnotation? after;
}

class _HistoryBatch {
  _HistoryBatch(this.ops);
  final List<_HistoryOp> ops;
}

/// Central controller for interactive annotation editing in the example viewer,
/// mirroring `@pdfrx/viewer` + `@pdfrx/react`'s architecture:
/// - Vector overlay rendering while editing (`PdfAnnotationRenderingMode.none`)
/// - Multi-selection, marquee, shape-aware hit-testing, snapping & guides
/// - Smooth 60fps body drag, 8-handle resize, and live HSV color preview
/// - Inline Rectangle <-> FreeText editing via `prepareFreeTextAppearance`
/// - Batch Undo/Redo and automatic cache invalidation on page-list changes
class AnnotationEditorController extends ChangeNotifier {
  AnnotationEditorController({this.onDocumentMutated, this.fontManager});

  final VoidCallback? onDocumentMutated;
  final PdfFontManager? fontManager;

  PdfDocument? _document;
  StreamSubscription<PdfDocumentEvent>? _docEventSub;
  List<PdfPage> _trackedPages = const [];
  PdfFreeTextFontResolver? _freeTextFontResolver;

  bool _toolbarOpen = false;
  AnnotationTool _tool = AnnotationTool.objectSelect;
  bool _altPressed = false;

  // Style defaults for newly created annotations.
  int _strokeRgb = 0xE53935;
  int? _fillRgb;
  int _textRgb = 0x000000;
  double _opacity = 1.0;
  double _borderWidth = 2.0;
  double _fontSize = 14.0;
  PdfTextAlignment _textAlign = PdfTextAlignment.left;
  PdfTextVerticalAlignment _textVerticalAlign = PdfTextVerticalAlignment.top;
  final List<int> _recentCustomColors = [];

  // Per-page cached annotations & stable object IDs backed by PDF /NM names.
  final Map<int, List<PdfAnnotation>> _annotationsByPage = {};
  final Map<int, List<int>> _objectIdsByPage = {};
  final Map<String, int> _nameToObjectId = {};
  final Set<int> _loadingPages = {};
  int _nextObjectId = 1;
  int _nextNameCounter = 1;
  final math.Random _nameRandom = math.Random.secure();

  // Single serial queue for all PDF annotation reads/writes so concurrent UI
  // events never race on PDF /Annots indices or shadow caches.
  Future<void> _mutationQueue = Future.value();
  int _activeMutations = 0;

  // Multi-selection on a single active page (or across pages).
  int? _selectionPageNumber;
  final Set<int> _selectedObjectIds = {};

  // Transient 60fps visual overrides during drag/resize or live HSV color preview.
  final Map<int, PdfAnnotation> _liveOverrides = {};
  List<SnapGuide> _snapGuides = const [];
  int? _snapGuidesPageNumber;

  // Inline FreeText / Rectangle editor state.
  ({int pageNumber, int objectId, String? initialText})? _inlineEditing;
  String Function()? _inlineTextReader;
  Future<void>? _pendingInlineCommit;

  // Read-only Note popup state (works in normal viewing mode too).
  ({int pageNumber, int objectId})? _activeNotePopup;
  double _notePopupWidth = 260;
  double _notePopupHeight = 160;

  // Batch Undo / Redo history.
  final List<_HistoryBatch> _undoStack = [];
  final List<_HistoryBatch> _redoStack = [];
  bool _isReplayingHistory = false;

  // In-memory annotation clipboard for Copy / Cut / Paste.
  List<PdfAnnotation> _clipboardAnnotations = const [];
  int? _clipboardSourcePageNumber;
  bool _clipboardWasCut = false;
  int _pasteCascadeCount = 0;

  // State used by Ctrl/Cmd+D after a Ctrl/Cmd-drag (or Ctrl/Cmd+D) duplication.
  ({int pageNumber, Set<int> selectedIds, List<PdfAnnotation> annotations, double dx, double dy})? _duplicateRepeat;

  PdfDocument? get document => _document;
  bool get supportsEditing =>
      _document != null && _document!.pages.isNotEmpty && _document!.pages.first.supportsAnnotationEditing;

  bool get toolbarOpen => _toolbarOpen;
  AnnotationTool get tool => _tool;

  /// Effective tool taking `Alt`/`Option` temporary object<->text swap into account.
  AnnotationTool get effectiveTool {
    if (_altPressed) {
      if (_tool == AnnotationTool.objectSelect) return AnnotationTool.textSelect;
      if (_tool == AnnotationTool.textSelect) return AnnotationTool.objectSelect;
    }
    return _tool;
  }

  /// True while the overlay owns annotation rendering (PDF raster tiles skip annotations).
  bool get interactiveRenderingActive => _toolbarOpen && supportsEditing;

  /// True when primary mouse/touch drag should be handled by the annotation overlay
  /// instead of `PdfViewer`'s pan gesture.
  bool get capturesPrimaryDrag => _toolbarOpen && supportsEditing && effectiveTool != AnnotationTool.textSelect;

  /// True when `PdfViewer`'s built-in text selection should be enabled.
  bool get allowsTextSelection => !_toolbarOpen || effectiveTool == AnnotationTool.textSelect;

  bool get isDrawingTool =>
      effectiveTool == AnnotationTool.ink ||
      effectiveTool == AnnotationTool.rectangle ||
      effectiveTool == AnnotationTool.ellipse ||
      effectiveTool == AnnotationTool.freeText ||
      effectiveTool == AnnotationTool.note;

  int get strokeRgb => _strokeRgb;
  int? get fillRgb => _fillRgb;
  int get textRgb => _textRgb;
  double get opacity => _opacity;
  double get borderWidth => _borderWidth;
  double get fontSize => _fontSize;
  PdfTextAlignment get textAlign => _textAlign;
  PdfTextVerticalAlignment get textVerticalAlign => _textVerticalAlign;
  List<int> get recentCustomColors => List.unmodifiable(_recentCustomColors);

  int get effectiveStrokeColor => _withAlpha(_strokeRgb, _opacity);
  int? get effectiveFillColor => _fillRgb == null ? null : _withAlpha(_fillRgb!, _opacity);
  int get effectiveTextColor => _withAlpha(_textRgb, _opacity);

  int? get selectionPageNumber => _selectionPageNumber;
  Set<int> get selectedObjectIds => Set.unmodifiable(_selectedObjectIds);
  bool get hasSelection => _selectionPageNumber != null && _selectedObjectIds.isNotEmpty;

  ({int pageNumber, int objectId, String? initialText})? get inlineEditing => _inlineEditing;
  ({int pageNumber, int objectId})? get activeNotePopup => _activeNotePopup;
  double get notePopupWidth => _notePopupWidth;
  double get notePopupHeight => _notePopupHeight;

  bool get canUndo => _undoStack.isNotEmpty && !_isReplayingHistory;
  bool get canRedo => _redoStack.isNotEmpty && !_isReplayingHistory;
  bool get canCopy => hasSelection && _inlineEditing == null;
  bool get canCut => hasSelection && _inlineEditing == null;
  bool get canPaste =>
      _clipboardAnnotations.isNotEmpty && _document != null && supportsEditing && _inlineEditing == null;
  bool get canRepeatDuplicate {
    final repeat = _duplicateRepeat;
    return repeat != null &&
        _inlineEditing == null &&
        _selectionPageNumber == repeat.pageNumber &&
        _selectedObjectIds.length == repeat.selectedIds.length &&
        _selectedObjectIds.containsAll(repeat.selectedIds);
  }

  bool get hasLivePreview => _liveOverrides.isNotEmpty;
  bool get isCommittingInline => _pendingInlineCommit != null;

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _activeMutations++;
    _mutationQueue = _mutationQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        _activeMutations--;
      }
    });
    return completer.future;
  }

  String _generateAnnotationName() {
    final salt = _nameRandom.nextInt(0x100000000).toRadixString(16).padLeft(8, '0');
    return 'pdfrx-viewer-${_nextNameCounter++}-$salt';
  }

  PdfAnnotation _withName(PdfAnnotation annotation, String name) {
    switch (annotation) {
      case PdfShapeAnnotation():
        return PdfShapeAnnotation(
          index: annotation.index,
          name: name,
          shapeType: annotation.shapeType,
          rect: annotation.rect,
          borderWidth: annotation.borderWidth,
          color: annotation.color,
          interiorColor: annotation.interiorColor,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfFreeTextAnnotation():
        return annotation.copyWith(name: name);
      case PdfTextAnnotation():
        return PdfTextAnnotation(
          index: annotation.index,
          name: name,
          rect: annotation.rect,
          iconName: annotation.iconName,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfInkAnnotation():
        return PdfInkAnnotation(
          index: annotation.index,
          name: name,
          strokes: annotation.strokes,
          rect: annotation.rect,
          borderWidth: annotation.borderWidth,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfTextMarkupAnnotation():
        return PdfTextMarkupAnnotation(
          index: annotation.index,
          name: name,
          markupType: annotation.markupType,
          rects: annotation.rects,
          rect: annotation.rect,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfUnknownAnnotation():
        return annotation;
    }
  }

  List<SnapGuide> snapGuidesForPage(int pageNumber) => _snapGuidesPageNumber == pageNumber ? _snapGuides : const [];

  static int _withAlpha(int rgb, double opacity) {
    final alpha = (opacity.clamp(0.0, 1.0) * 255).round() & 0xFF;
    return (alpha << 24) | (rgb & 0x00FFFFFF);
  }

  /// Attaches to a new [PdfDocument] (or detaches when `null`).
  void attachDocument(PdfDocument? doc) {
    if (identical(_document, doc)) return;
    _docEventSub?.cancel();
    _docEventSub = null;
    _document = doc;
    _trackedPages = doc == null ? const [] : List<PdfPage>.of(doc.pages);
    _freeTextFontResolver = fontManager != null ? _createViewerFreeTextFontResolver(fontManager!) : null;
    _annotationsByPage.clear();
    _objectIdsByPage.clear();
    _nameToObjectId.clear();
    _loadingPages.clear();
    _liveOverrides.clear();
    _snapGuides = const [];
    _snapGuidesPageNumber = null;
    _selectedObjectIds.clear();
    _selectionPageNumber = null;
    _inlineEditing = null;
    _activeNotePopup = null;
    _undoStack.clear();
    _redoStack.clear();
    _clipboardAnnotations = const [];
    _clipboardSourcePageNumber = null;
    _clipboardWasCut = false;
    _pasteCascadeCount = 0;
    _duplicateRepeat = null;
    if (doc != null) {
      _docEventSub = doc.events.listen(_handleDocumentEvent);
    } else {
      _toolbarOpen = false;
      _tool = AnnotationTool.objectSelect;
    }
    notifyListeners();
  }

  void _handleDocumentEvent(PdfDocumentEvent event) {
    final doc = _document;
    if (doc == null) return;
    if (event is PdfDocumentPageStatusChangedEvent) {
      final prevPages = _trackedPages;
      final currentPages = doc.pages;
      final structureChanged = _isPageListStructureChanged(event, currentPages);
      _trackedPages = List<PdfPage>.of(currentPages);
      if (structureChanged) {
        _annotationsByPage.clear();
        _objectIdsByPage.clear();
        _nameToObjectId.clear();
        _loadingPages.clear();
        _liveOverrides.clear();
        _selectedObjectIds.clear();
        _selectionPageNumber = null;
        _inlineEditing = null;
        _activeNotePopup = null;
        _undoStack.clear();
        _redoStack.clear();
        notifyListeners();
      } else {
        // When progressive loading finishes a page, load its annotations if not yet cached.
        for (var i = 0; i < currentPages.length; i++) {
          final curr = currentPages[i];
          final wasLoaded = i < prevPages.length && prevPages[i].isLoaded;
          if (!wasLoaded && curr.isLoaded && !_annotationsByPage.containsKey(curr.pageNumber)) {
            unawaited(ensurePageLoaded(curr.pageNumber));
          }
        }
      }
    }
  }

  bool _isPageListStructureChanged(PdfDocumentPageStatusChangedEvent event, List<PdfPage> currentPages) {
    if (currentPages.length != _trackedPages.length) return true;
    if (event.changes.values.any((c) => c is PdfPageStatusMoved)) return true;
    // Progressive page dimension loading emits metadata-only updates (isContentChanged == false)
    // and replaces placeholder PdfPage instances with loaded ones; never wipe annotation caches for that.
    if (event.changes.isNotEmpty &&
        event.changes.values.every((c) => c is PdfPageStatusModified && !c.isContentChanged)) {
      return false;
    }
    for (var i = 0; i < currentPages.length; i++) {
      final prev = _trackedPages[i];
      final curr = currentPages[i];
      if (!identical(prev, curr) && !(!prev.isLoaded && curr.isLoaded && prev.pageNumber == curr.pageNumber)) {
        return true;
      }
    }
    return false;
  }

  @override
  void dispose() {
    _docEventSub?.cancel();
    super.dispose();
  }

  /// Registers a callback from the active inline `TextField` so closing the toolbar
  /// via Done/Close can flush any uncommitted text before switching back to PDF rendering.
  void registerInlineTextReader(String Function()? reader) {
    _inlineTextReader = reader;
  }

  /// Opens or closes the top annotation toolbar.
  /// Opening enters `objectSelect`; closing flushes any active inline edit and
  /// awaits all queued PDF mutations before switching back to PDF raster rendering.
  void setToolbarOpen(bool open) {
    if (_toolbarOpen == open) return;
    if (!open && _inlineEditing != null) {
      final text = _inlineTextReader?.call();
      if (text != null) {
        unawaited(_commitInlineAndCloseToolbar(text));
        return;
      }
    }
    if (!open && (_pendingInlineCommit != null || _activeMutations > 0)) {
      unawaited(
        _mutationQueue.whenComplete(() {
          if (_toolbarOpen) _finishCloseToolbar();
        }),
      );
      return;
    }
    if (open) {
      _toolbarOpen = true;
      _tool = AnnotationTool.objectSelect;
      _activeNotePopup = null;
      final doc = _document;
      if (doc != null) {
        for (final page in doc.pages) {
          if (page.isLoaded && !_annotationsByPage.containsKey(page.pageNumber)) {
            unawaited(ensurePageLoaded(page.pageNumber));
          }
        }
      }
      notifyListeners();
    } else {
      _finishCloseToolbar();
    }
  }

  Future<void> _commitInlineAndCloseToolbar(String text) async {
    await commitInlineEdit(text);
    await _mutationQueue;
    if (_toolbarOpen) _finishCloseToolbar();
  }

  void _finishCloseToolbar() {
    _toolbarOpen = false;
    _tool = AnnotationTool.objectSelect;
    _liveOverrides.clear();
    _snapGuides = const [];
    _snapGuidesPageNumber = null;
    _selectedObjectIds.clear();
    _selectionPageNumber = null;
    _inlineEditing = null;
    notifyListeners();
  }

  void toggleToolbar() => setToolbarOpen(!_toolbarOpen);

  void setTool(AnnotationTool tool) {
    if (_tool == tool) return;
    cancelLivePreview();
    _inlineEditing = null;
    _tool = tool;
    if (tool != AnnotationTool.objectSelect) {
      _selectedObjectIds.clear();
      _selectionPageNumber = null;
    }
    notifyListeners();
  }

  void setAltPressed(bool pressed) {
    if (_altPressed == pressed) return;
    _altPressed = pressed;
    notifyListeners();
  }

  void recordCustomColor(int rgb) {
    final masked = rgb & 0x00FFFFFF;
    if (kAnnotationPresetColors.any((c) => c.$1 == masked)) return;
    _recentCustomColors.remove(masked);
    _recentCustomColors.insert(0, masked);
    if (_recentCustomColors.length > 4) {
      _recentCustomColors.removeRange(4, _recentCustomColors.length);
    }
  }

  /// Returns annotations for [pageNumber] with any live drag/color preview applied.
  List<({int objectId, PdfAnnotation annotation})> annotationsForPage(int pageNumber) {
    final list = _annotationsByPage[pageNumber];
    final ids = _objectIdsByPage[pageNumber];
    if (list == null || ids == null) return const [];
    final result = <({int objectId, PdfAnnotation annotation})>[];
    final len = math.min(list.length, ids.length);
    for (var i = 0; i < len; i++) {
      final id = ids[i];
      result.add((objectId: id, annotation: _liveOverrides[id] ?? list[i]));
    }
    return result;
  }

  ({int objectId, PdfAnnotation annotation})? findByObjectId(int pageNumber, int objectId) {
    final ids = _objectIdsByPage[pageNumber];
    final list = _annotationsByPage[pageNumber];
    if (ids == null || list == null) return null;
    final idx = ids.indexOf(objectId);
    if (idx < 0 || idx >= list.length) return null;
    return (objectId: objectId, annotation: _liveOverrides[objectId] ?? list[idx]);
  }

  /// Returns all currently selected annotations (with live preview applied).
  List<({int objectId, PdfAnnotation annotation})> get selectedAnnotations {
    final p = _selectionPageNumber;
    if (p == null || _selectedObjectIds.isEmpty) return const [];
    final result = <({int objectId, PdfAnnotation annotation})>[];
    for (final item in annotationsForPage(p)) {
      if (_selectedObjectIds.contains(item.objectId)) result.add(item);
    }
    return result;
  }

  /// Union bounding box of the current selection in PDF page coordinates.
  PdfRect? get selectedBounds {
    final items = selectedAnnotations;
    if (items.isEmpty) return null;
    var minL = double.infinity;
    var maxT = double.negativeInfinity;
    var maxR = double.negativeInfinity;
    var minB = double.infinity;
    var any = false;
    for (final item in items) {
      final r = item.annotation.rect;
      if (r == null) continue;
      minL = math.min(minL, math.min(r.left, r.right));
      maxR = math.max(maxR, math.max(r.left, r.right));
      minB = math.min(minB, math.min(r.bottom, r.top));
      maxT = math.max(maxT, math.max(r.bottom, r.top));
      any = true;
    }
    return any ? PdfRect(minL, maxT, maxR, minB) : null;
  }

  /// Computes shared controls and common/mixed values across all selected objects.
  SelectionPropertySummary get selectionSummary {
    final items = selectedAnnotations;
    if (items.isEmpty) {
      return const SelectionPropertySummary(controls: AnnotationSelectionControls());
    }

    var stroke = true;
    var fill = true;
    var text = true;
    var opacity = true;
    var width = true;
    var isSingleNote = items.length == 1 && items.single.annotation is PdfTextAnnotation;

    for (final item in items) {
      switch (item.annotation) {
        case PdfShapeAnnotation():
          text = text && (item.annotation as PdfShapeAnnotation).shapeType == PdfShapeAnnotationType.square;
        case PdfFreeTextAnnotation():
          break;
        case PdfInkAnnotation():
          fill = false;
          text = false;
        case PdfTextMarkupAnnotation():
          fill = false;
          text = false;
          width = false;
        case PdfTextAnnotation():
          fill = false;
          text = false;
          width = false;
        case PdfUnknownAnnotation():
          stroke = false;
          fill = false;
          text = false;
          opacity = false;
          width = false;
      }
    }

    int? commonStroke;
    var strokeMixed = false;
    var strokeSet = false;
    int? commonFill;
    var fillMixed = false;
    var fillSet = false;
    int? commonTextColor;
    var textColorMixed = false;
    var textColorSet = false;
    double? commonOpacity;
    var opacityMixed = false;
    var opacitySet = false;
    double? commonWidth;
    var widthMixed = false;
    var widthSet = false;
    double? commonFontSize;
    var fontSizeMixed = false;
    var fontSizeSet = false;
    PdfTextAlignment? commonAlign;
    PdfTextVerticalAlignment? commonVAlign;
    var alignMixed = false;
    var alignSet = false;

    for (final item in items) {
      final a = item.annotation;
      if (stroke) {
        final s = a.color != null ? (a.color! & 0x00FFFFFF) : null;
        if (!strokeSet) {
          commonStroke = s;
          strokeSet = true;
        } else if (commonStroke != s) {
          strokeMixed = true;
        }
      }
      if (fill) {
        final f = switch (a) {
          PdfShapeAnnotation() => a.interiorColor != null ? (a.interiorColor! & 0x00FFFFFF) : null,
          PdfFreeTextAnnotation() => a.interiorColor != null ? (a.interiorColor! & 0x00FFFFFF) : null,
          _ => null,
        };
        if (!fillSet) {
          commonFill = f;
          fillSet = true;
        } else if (commonFill != f) {
          fillMixed = true;
        }
      }
      if (opacity) {
        final c =
            a.color ??
            (a is PdfShapeAnnotation ? a.interiorColor : null) ??
            (a is PdfFreeTextAnnotation ? (a.textColor ?? a.interiorColor) : null);
        final op = c != null ? (((c >>> 24) & 0xFF) / 255.0) : 1.0;
        if (!opacitySet) {
          commonOpacity = op;
          opacitySet = true;
        } else if ((commonOpacity! - op).abs() > 0.05) {
          opacityMixed = true;
        }
      }
      if (width) {
        final w = switch (a) {
          PdfShapeAnnotation() => a.borderWidth,
          PdfInkAnnotation() => a.borderWidth,
          PdfFreeTextAnnotation() => a.borderWidth,
          _ => 1.0,
        };
        if (!widthSet) {
          commonWidth = w;
          widthSet = true;
        } else if ((commonWidth! - w).abs() > 0.2) {
          widthMixed = true;
        }
      }
      if (text) {
        final tc = a is PdfFreeTextAnnotation ? ((a.textColor ?? 0xFF000000) & 0x00FFFFFF) : _textRgb;
        if (!textColorSet) {
          commonTextColor = tc;
          textColorSet = true;
        } else if (commonTextColor != tc) {
          textColorMixed = true;
        }
        final fs = a is PdfFreeTextAnnotation ? a.fontSize : _fontSize;
        if (!fontSizeSet) {
          commonFontSize = fs;
          fontSizeSet = true;
        } else if ((commonFontSize! - fs).abs() > 0.2) {
          fontSizeMixed = true;
        }
        final ha = a is PdfFreeTextAnnotation ? a.textAlign : _textAlign;
        final va = a is PdfFreeTextAnnotation ? a.textVerticalAlign : _textVerticalAlign;
        if (!alignSet) {
          commonAlign = ha;
          commonVAlign = va;
          alignSet = true;
        } else if (commonAlign != ha || commonVAlign != va) {
          alignMixed = true;
        }
      }
    }

    return SelectionPropertySummary(
      controls: AnnotationSelectionControls(
        stroke: stroke,
        fill: fill,
        text: text,
        opacity: opacity,
        width: width,
        isSingleNote: isSingleNote,
      ),
      strokeColor: strokeMixed ? null : commonStroke,
      strokeMixed: strokeMixed,
      fillColor: fillMixed ? null : commonFill,
      fillMixed: fillMixed,
      textColor: textColorMixed ? null : commonTextColor,
      textColorMixed: textColorMixed,
      opacity: opacityMixed ? null : commonOpacity,
      opacityMixed: opacityMixed,
      borderWidth: widthMixed ? null : commonWidth,
      borderWidthMixed: widthMixed,
      fontSize: fontSizeMixed ? null : commonFontSize,
      fontSizeMixed: fontSizeMixed,
      textAlign: alignMixed ? null : commonAlign,
      textVerticalAlign: alignMixed ? null : commonVAlign,
      textAlignMixed: alignMixed,
    );
  }

  bool isPageCached(int pageNumber) => _annotationsByPage.containsKey(pageNumber);

  /// Ensures annotations for [pageNumber] are loaded into the cache.
  Future<void> ensurePageLoaded(int pageNumber) async {
    if (_annotationsByPage.containsKey(pageNumber) || _loadingPages.contains(pageNumber)) return;
    await reloadPage(pageNumber);
  }

  Future<void> reloadPage(int pageNumber) => _enqueue(() => _reloadPageUnqueued(pageNumber));

  Future<void> _reloadPageUnqueued(int pageNumber) async {
    final doc = _document;
    if (doc == null || pageNumber < 1 || pageNumber > doc.pages.length) return;
    final page = doc.pages[pageNumber - 1];
    if (!page.isLoaded || !page.supportsAnnotationEditing) return;
    _loadingPages.add(pageNumber);
    try {
      await _syncPageFromPdf(pageNumber);
    } catch (e) {
      debugPrint('Failed to load annotations for page $pageNumber: $e');
    } finally {
      _loadingPages.remove(pageNumber);
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Selection
  // ---------------------------------------------------------------------------

  void selectSingle(int pageNumber, int objectId) {
    cancelLivePreview();
    _inlineEditing = null;
    _selectionPageNumber = pageNumber;
    _selectedObjectIds
      ..clear()
      ..add(objectId);
    notifyListeners();
  }

  void toggleSelection(int pageNumber, int objectId) {
    cancelLivePreview();
    _inlineEditing = null;
    if (_selectionPageNumber != pageNumber) {
      _selectionPageNumber = pageNumber;
      _selectedObjectIds
        ..clear()
        ..add(objectId);
    } else if (!_selectedObjectIds.remove(objectId)) {
      _selectedObjectIds.add(objectId);
    }
    if (_selectedObjectIds.isEmpty) _selectionPageNumber = null;
    notifyListeners();
  }

  void setSelection(int pageNumber, Set<int> objectIds) {
    cancelLivePreview();
    _inlineEditing = null;
    if (objectIds.isEmpty) {
      _selectionPageNumber = null;
      _selectedObjectIds.clear();
    } else {
      _selectionPageNumber = pageNumber;
      _selectedObjectIds
        ..clear()
        ..addAll(objectIds);
    }
    notifyListeners();
  }

  void selectAllOnPage(int pageNumber) {
    final ids = _objectIdsByPage[pageNumber];
    final list = _annotationsByPage[pageNumber];
    if (ids == null || list == null) return;
    final selectable = <int>{};
    for (var i = 0; i < list.length && i < ids.length; i++) {
      if (list[i] is! PdfUnknownAnnotation) selectable.add(ids[i]);
    }
    setSelection(pageNumber, selectable);
  }

  void clearSelection() {
    if (_selectedObjectIds.isEmpty && _selectionPageNumber == null && _inlineEditing == null) return;
    cancelLivePreview();
    _inlineEditing = null;
    _selectionPageNumber = null;
    _selectedObjectIds.clear();
    _duplicateRepeat = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Read-only Sticky Note popup (normal viewing mode)
  // ---------------------------------------------------------------------------

  void toggleNotePopup(int pageNumber, int objectId) {
    if (_activeNotePopup?.pageNumber == pageNumber && _activeNotePopup?.objectId == objectId) {
      _activeNotePopup = null;
    } else {
      _activeNotePopup = (pageNumber: pageNumber, objectId: objectId);
    }
    notifyListeners();
  }

  void closeNotePopup() {
    if (_activeNotePopup == null) return;
    _activeNotePopup = null;
    notifyListeners();
  }

  void resizeNotePopup(double width, double height) {
    _notePopupWidth = width.clamp(180.0, 480.0);
    _notePopupHeight = height.clamp(100.0, 420.0);
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Live 60fps geometry & HSV color previews
  // ---------------------------------------------------------------------------

  void setLiveGeometryPreview(int pageNumber, Map<int, PdfAnnotation> overrides, {List<SnapGuide> guides = const []}) {
    _liveOverrides
      ..clear()
      ..addAll(overrides);
    _snapGuides = guides;
    _snapGuidesPageNumber = guides.isEmpty ? null : pageNumber;
    notifyListeners();
  }

  void clearSnapGuides() {
    if (_snapGuides.isEmpty && _snapGuidesPageNumber == null) return;
    _snapGuides = const [];
    _snapGuidesPageNumber = null;
    notifyListeners();
  }

  void previewSelectionStyle({
    int? strokeRgb,
    int? fillRgb,
    bool clearFill = false,
    int? textRgb,
    double? opacity,
    double? borderWidth,
    double? fontSize,
  }) {
    final p = _selectionPageNumber;
    if (p == null || _selectedObjectIds.isEmpty) return;
    for (final id in _selectedObjectIds) {
      final base = _baseAnnotation(p, id);
      if (base == null) continue;
      _liveOverrides[id] = _applyStyleToAnnotation(
        base,
        strokeRgb: strokeRgb,
        fillRgb: fillRgb,
        clearFill: clearFill,
        textRgb: textRgb,
        opacity: opacity,
        borderWidth: borderWidth,
        fontSize: fontSize,
      );
    }
    notifyListeners();
  }

  void cancelLivePreview() {
    if (_pendingInlineCommit != null) return;
    if (_liveOverrides.isEmpty && _snapGuides.isEmpty) return;
    _liveOverrides.clear();
    _snapGuides = const [];
    _snapGuidesPageNumber = null;
    notifyListeners();
  }

  Future<void> commitLivePreview() async {
    final p = _selectionPageNumber;
    if (p == null || _liveOverrides.isEmpty) {
      cancelLivePreview();
      return;
    }
    final pending = Map<int, PdfAnnotation>.of(_liveOverrides);
    _snapGuides = const [];
    _snapGuidesPageNumber = null;
    notifyListeners();
    try {
      await _commitUpdatesBatch(p, pending);
    } finally {
      for (final entry in pending.entries) {
        if (identical(_liveOverrides[entry.key], entry.value)) {
          _liveOverrides.remove(entry.key);
        }
      }
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Style mutations (immediate commit + updates defaults)
  // ---------------------------------------------------------------------------

  Future<void> applyStrokeColor(int rgb) async {
    _strokeRgb = rgb & 0x00FFFFFF;
    recordCustomColor(_strokeRgb);
    await _applyStyleToSelection(strokeRgb: _strokeRgb);
  }

  Future<void> applyFillColor(int? rgb) async {
    _fillRgb = rgb == null ? null : (rgb & 0x00FFFFFF);
    if (_fillRgb != null) recordCustomColor(_fillRgb!);
    await _applyStyleToSelection(fillRgb: _fillRgb, clearFill: rgb == null);
  }

  Future<void> applyTextColor(int rgb) async {
    _textRgb = rgb & 0x00FFFFFF;
    recordCustomColor(_textRgb);
    await _applyStyleToSelection(textRgb: _textRgb);
  }

  Future<void> applyOpacity(double opacity) async {
    _opacity = opacity.clamp(0.1, 1.0);
    await _applyStyleToSelection(opacity: _opacity);
  }

  Future<void> applyBorderWidth(double width) async {
    _borderWidth = width.clamp(0.0, 24.0);
    await _applyStyleToSelection(borderWidth: _borderWidth);
  }

  Future<void> applyFontSize(double size) async {
    _fontSize = size.clamp(6.0, 96.0);
    await _applyStyleToSelection(fontSize: _fontSize);
  }

  Future<void> applyTextAlignment(PdfTextAlignment align, PdfTextVerticalAlignment verticalAlign) async {
    _textAlign = align;
    _textVerticalAlign = verticalAlign;
    await _applyStyleToSelection(textAlign: align, textVerticalAlign: verticalAlign);
  }

  Future<void> _applyStyleToSelection({
    int? strokeRgb,
    int? fillRgb,
    bool clearFill = false,
    int? textRgb,
    double? opacity,
    double? borderWidth,
    double? fontSize,
    PdfTextAlignment? textAlign,
    PdfTextVerticalAlignment? textVerticalAlign,
  }) async {
    _liveOverrides.clear();
    final p = _selectionPageNumber;
    if (p == null || _selectedObjectIds.isEmpty) {
      notifyListeners();
      return;
    }
    final updates = <int, PdfAnnotation>{};
    for (final id in _selectedObjectIds) {
      final base = _baseAnnotation(p, id);
      if (base == null) continue;
      updates[id] = _applyStyleToAnnotation(
        base,
        strokeRgb: strokeRgb,
        fillRgb: fillRgb,
        clearFill: clearFill,
        textRgb: textRgb,
        opacity: opacity,
        borderWidth: borderWidth,
        fontSize: fontSize,
        textAlign: textAlign,
        textVerticalAlign: textVerticalAlign,
      );
    }
    await _commitUpdatesBatch(p, updates);
  }

  PdfAnnotation _applyStyleToAnnotation(
    PdfAnnotation base, {
    int? strokeRgb,
    int? fillRgb,
    bool clearFill = false,
    int? textRgb,
    double? opacity,
    double? borderWidth,
    double? fontSize,
    PdfTextAlignment? textAlign,
    PdfTextVerticalAlignment? textVerticalAlign,
  }) {
    int? recolor(int? current, int? newRgb, double? newOpacity) {
      if (newRgb == null && newOpacity == null) return current;
      final rgb = newRgb ?? (current != null ? (current & 0x00FFFFFF) : null);
      if (rgb == null) return null;
      final alpha = newOpacity != null
          ? ((newOpacity.clamp(0.0, 1.0) * 255).round() & 0xFF)
          : (current != null ? ((current >>> 24) & 0xFF) : 255);
      return (alpha << 24) | (rgb & 0x00FFFFFF);
    }

    switch (base) {
      case PdfShapeAnnotation():
        return PdfShapeAnnotation(
          index: base.index,
          name: base.name,
          shapeType: base.shapeType,
          rect: base.rect,
          borderWidth: borderWidth ?? base.borderWidth,
          color: recolor(base.color, strokeRgb, opacity),
          interiorColor: clearFill ? null : recolor(base.interiorColor, fillRgb, opacity),
          flags: base.flags,
          title: base.title,
          content: base.content,
          subject: base.subject,
          modificationDate: base.modificationDate,
          creationDate: base.creationDate,
        );
      case PdfFreeTextAnnotation():
        return base.copyWith(
          color: recolor(base.color, strokeRgb, opacity),
          interiorColor: clearFill ? null : recolor(base.interiorColor, fillRgb, opacity),
          textColor: recolor(base.textColor ?? 0xFF000000, textRgb, opacity),
          borderWidth: borderWidth ?? base.borderWidth,
          fontSize: fontSize ?? base.fontSize,
          textAlign: textAlign ?? base.textAlign,
          textVerticalAlign: textVerticalAlign ?? base.textVerticalAlign,
          appearanceRuns: null,
        );
      case PdfInkAnnotation():
        return PdfInkAnnotation(
          index: base.index,
          name: base.name,
          strokes: base.strokes,
          rect: base.rect,
          borderWidth: borderWidth ?? base.borderWidth,
          color: recolor(base.color, strokeRgb, opacity),
          flags: base.flags,
          title: base.title,
          content: base.content,
          subject: base.subject,
          modificationDate: base.modificationDate,
          creationDate: base.creationDate,
        );
      case PdfTextMarkupAnnotation():
        return PdfTextMarkupAnnotation(
          index: base.index,
          name: base.name,
          markupType: base.markupType,
          rects: base.rects,
          rect: base.rect,
          color: recolor(base.color, strokeRgb, opacity),
          flags: base.flags,
          title: base.title,
          content: base.content,
          subject: base.subject,
          modificationDate: base.modificationDate,
          creationDate: base.creationDate,
        );
      case PdfTextAnnotation():
        return PdfTextAnnotation(
          index: base.index,
          name: base.name,
          rect: base.rect,
          iconName: base.iconName,
          color: recolor(base.color, strokeRgb, opacity),
          flags: base.flags,
          title: base.title,
          content: base.content,
          subject: base.subject,
          modificationDate: base.modificationDate,
          creationDate: base.creationDate,
        );
      case PdfUnknownAnnotation():
        return base;
    }
  }

  // ---------------------------------------------------------------------------
  // Inline FreeText / Rectangle editing (Square <-> FreeText conversion)
  // ---------------------------------------------------------------------------

  void beginInlineEdit(int pageNumber, int objectId, {String? initialText}) {
    final item = findByObjectId(pageNumber, objectId);
    if (item == null) return;
    final a = item.annotation;
    final isEditableTextHost =
        a is PdfFreeTextAnnotation || (a is PdfShapeAnnotation && a.shapeType == PdfShapeAnnotationType.square);
    if (!isEditableTextHost) return;
    cancelLivePreview();
    _selectionPageNumber = pageNumber;
    _selectedObjectIds
      ..clear()
      ..add(objectId);
    _inlineEditing = (pageNumber: pageNumber, objectId: objectId, initialText: initialText);
    notifyListeners();
  }

  void cancelInlineEdit() {
    if (_inlineEditing == null) return;
    _inlineEditing = null;
    notifyListeners();
  }

  Future<void> commitInlineEdit(String text) {
    final future = _commitInlineEditImpl(text);
    _pendingInlineCommit = future;
    future.whenComplete(() {
      if (identical(_pendingInlineCommit, future)) _pendingInlineCommit = null;
    });
    return future;
  }

  Future<void> _commitInlineEditImpl(String text) async {
    final target = _inlineEditing;
    if (target == null) return;
    _inlineEditing = null;

    final previewBase = _baseAnnotation(target.pageNumber, target.objectId);
    if (previewBase == null) {
      notifyListeners();
      return;
    }

    final trimmed = text.trim();
    if (previewBase is PdfShapeAnnotation && previewBase.shapeType == PdfShapeAnnotationType.square) {
      if (trimmed.isEmpty) {
        notifyListeners();
        return;
      }
      final stableName = (previewBase.name != null && previewBase.name!.isNotEmpty)
          ? previewBase.name!
          : _generateAnnotationName();
      _nameToObjectId[stableName] = target.objectId;
      final optimistic = PdfFreeTextAnnotation(
        name: stableName,
        rect: previewBase.rect,
        content: text,
        color: previewBase.color,
        interiorColor: previewBase.interiorColor,
        borderWidth: previewBase.borderWidth,
        textColor: effectiveTextColor,
        fontSize: _fontSize,
        textAlign: _textAlign,
        textVerticalAlign: _textVerticalAlign,
        title: previewBase.title,
      );
      _liveOverrides[target.objectId] = optimistic;
      notifyListeners();

      await _enqueue(() async {
        try {
          final currentBase = _baseAnnotation(target.pageNumber, target.objectId);
          if (currentBase == null) return;
          final ft = await _prepareFreeText(optimistic);
          await _replaceAnnotationUnqueued(target.pageNumber, target.objectId, currentBase, ft);
          _selectionPageNumber = target.pageNumber;
          _selectedObjectIds
            ..clear()
            ..add(target.objectId);
        } catch (e, st) {
          debugPrint('Failed to convert Rectangle to FreeText: $e\n$st');
        } finally {
          _liveOverrides.remove(target.objectId);
          notifyListeners();
        }
      });
      return;
    }

    if (previewBase is PdfFreeTextAnnotation) {
      if (trimmed.isEmpty) {
        if (previewBase.interiorColor != null || (previewBase.color != null && previewBase.borderWidth > 0)) {
          final stableName = (previewBase.name != null && previewBase.name!.isNotEmpty)
              ? previewBase.name!
              : _generateAnnotationName();
          _nameToObjectId[stableName] = target.objectId;
          final sq = PdfShapeAnnotation(
            name: stableName,
            shapeType: PdfShapeAnnotationType.square,
            rect: previewBase.rect,
            color: previewBase.color,
            interiorColor: previewBase.interiorColor,
            borderWidth: previewBase.borderWidth > 0 ? previewBase.borderWidth : _borderWidth,
            title: previewBase.title,
          );
          await _enqueue(() async {
            final currentBase = _baseAnnotation(target.pageNumber, target.objectId);
            if (currentBase == null) return;
            await _replaceAnnotationUnqueued(target.pageNumber, target.objectId, currentBase, sq);
            selectSingle(target.pageNumber, target.objectId);
          });
        } else {
          await deleteObjects(target.pageNumber, {target.objectId});
        }
        return;
      }
      if (previewBase.content == text) {
        notifyListeners();
        return;
      }
      final optimistic = previewBase.copyWith(content: text, appearanceRuns: null);
      _liveOverrides[target.objectId] = optimistic;
      notifyListeners();
      await _enqueue(() async {
        try {
          final updated = await _prepareFreeText(optimistic);
          await _commitUpdatesBatchUnqueued(target.pageNumber, {target.objectId: updated});
        } catch (e, st) {
          debugPrint('Failed to update FreeText annotation: $e\n$st');
        } finally {
          _liveOverrides.remove(target.objectId);
          notifyListeners();
        }
      });
    }
  }

  Future<PdfFreeTextAnnotation> _prepareFreeText(PdfFreeTextAnnotation annotation) async {
    final languages = [for (final locale in ui.PlatformDispatcher.instance.locales) locale.toLanguageTag()];
    // Resolve a real embeddable Latin font (e.g. Arial / Arimo) for the base fontFace
    // so FreeText never falls back to an unembedded 'Helvetica' that could trigger
    // PdfDocumentMissingFontsEvent and cause PdfViewer to reload the document from disk.
    final baseFontFace = annotation.fontFace ?? await _freeTextFontResolver?.call(PdfFontCharset.ansi);
    final withBaseFont = baseFontFace != null && annotation.fontFace == null
        ? annotation.copyWith(fontFace: baseFontFace)
        : annotation;
    return prepareFreeTextAppearance(
      withBaseFont,
      options: PdfFreeTextAppearanceOptions(
        languages: languages,
        measureText: _measureTextWithFlutter,
        resolveFont: _freeTextFontResolver,
        renderEmoji: renderEmojiForFreeText,
      ),
    );
  }

  /// Shared font fallback list used identically by Flutter's edit overlay, inline
  /// `TextField`, text measurement, and PDF font embedding so on-screen editing
  /// matches the exported PDF closely.
  static const List<String> freeTextFontFallback = [
    'Arial',
    'Meiryo',
    'Yu Gothic',
    'Hiragino Sans',
    'Malgun Gothic',
    'Microsoft YaHei',
    'MingLiU',
  ];

  static double _measureTextWithFlutter(String text, double fontSize, String? fontFace) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontSize: fontSize, fontFamily: fontFace ?? 'Arial', fontFamilyFallback: freeTextFontFallback),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    return tp.width;
  }

  /// Resolves script fonts via [PdfFontManager] using platform-known family hints
  /// so Windows/macOS/Linux resolve local CJK system fonts instantaneously (0ms,
  /// offline), while falling back to Google Fonts on Web/mobile or missing fonts.
  static PdfFreeTextFontResolver _createViewerFreeTextFontResolver(PdfFontManager manager) {
    final cache = <PdfFontCharset, Future<String?>>{};
    return (PdfFontCharset charset) => cache.putIfAbsent(charset, () async {
      final preferredFace = switch (charset) {
        PdfFontCharset.shiftJis => 'Meiryo',
        PdfFontCharset.hangul => 'Malgun Gothic',
        PdfFontCharset.gb2312 => 'Microsoft YaHei',
        PdfFontCharset.chineseBig5 => 'MingLiU',
        _ => 'Arial',
      };
      final query = PdfFontQuery(face: preferredFace, weight: 400, isItalic: false, charset: charset, pitchFamily: 0);
      final result = await manager.loadMissingFonts(
        [query],
        context: const PdfFontResolveContext(preferFontCollections: false),
        reloadFonts: false,
      );
      if (result.loaded.isNotEmpty) {
        return result.loaded.first.targetFace;
      }
      if (result.unresolved.isEmpty && result.failed.isEmpty) {
        // The font was already resolved and registered in a prior loadMissingFonts call.
        return query.face;
      }
      return null;
    });
  }

  // ---------------------------------------------------------------------------
  // CRUD + Batch Undo / Redo (serialized through _mutationQueue)
  // ---------------------------------------------------------------------------

  Future<int?> addAnnotation(int pageNumber, PdfAnnotation annotation) => _enqueue(() async {
    final doc = _document;
    if (doc == null || pageNumber < 1 || pageNumber > doc.pages.length) return null;
    final page = doc.pages[pageNumber - 1];
    if (!page.supportsAnnotationEditing) return null;
    if (!_annotationsByPage.containsKey(pageNumber)) {
      await _syncPageFromPdf(pageNumber);
    }

    final name = (annotation.name != null && annotation.name!.isNotEmpty)
        ? annotation.name!
        : _generateAnnotationName();
    final withName = _withName(annotation, name);
    final objectId = _nameToObjectId.putIfAbsent(name, () => _nextObjectId++);

    final prepared = withName is PdfFreeTextAnnotation ? await _prepareFreeText(withName) : withName;
    final stored = await page.addAnnotation(prepared);
    await _syncPageFromPdf(pageNumber);

    final synced = _baseAnnotation(pageNumber, objectId) ?? stored;
    _recordBatch([_HistoryOp(type: _HistoryOpType.add, pageNumber: pageNumber, objectId: objectId, after: synced)]);
    onDocumentMutated?.call();
    notifyListeners();
    return objectId;
  });

  Future<void> updateSingleObject(int pageNumber, int objectId, PdfAnnotation updated) =>
      _commitUpdatesBatch(pageNumber, {objectId: updated});

  Future<void> _commitUpdatesBatch(int pageNumber, Map<int, PdfAnnotation> updates) =>
      _enqueue(() => _commitUpdatesBatchUnqueued(pageNumber, updates));

  Future<void> _commitUpdatesBatchUnqueued(int pageNumber, Map<int, PdfAnnotation> updates) async {
    final doc = _document;
    if (doc == null || updates.isEmpty || pageNumber < 1 || pageNumber > doc.pages.length) return;
    final page = doc.pages[pageNumber - 1];
    if (!page.supportsAnnotationEditing) return;

    final ops = <_HistoryOp>[];
    for (final entry in updates.entries) {
      final objectId = entry.key;
      final before = _baseAnnotation(pageNumber, objectId);
      if (before == null) continue;
      final pdfIndex = before.index;
      if (pdfIndex == null) continue;

      final target =
          (before.name != null && before.name!.isNotEmpty && (entry.value.name == null || entry.value.name!.isEmpty))
          ? _withName(entry.value, before.name!)
          : entry.value;
      // Always re-prepare FreeText appearances so fonts referenced by reopened
      // PDFs are registered in the current session's font mapper before PDFium
      // rebuilds the companion appearance stamp.
      final prepared = target is PdfFreeTextAnnotation
          ? await _prepareFreeText(target.copyWith(appearanceRuns: null))
          : target;
      final stored = await page.updateAnnotation(pdfIndex, prepared);
      await _syncPageFromPdf(pageNumber);
      final synced = _baseAnnotation(pageNumber, objectId) ?? stored;
      ops.add(
        _HistoryOp(
          type: _HistoryOpType.update,
          pageNumber: pageNumber,
          objectId: objectId,
          before: before,
          after: synced,
        ),
      );
    }

    if (ops.isNotEmpty) {
      _recordBatch(ops);
      onDocumentMutated?.call();
      notifyListeners();
    }
  }

  Future<void> _replaceAnnotationUnqueued(
    int pageNumber,
    int objectId,
    PdfAnnotation oldAnnot,
    PdfAnnotation newAnnot,
  ) async {
    final doc = _document;
    if (doc == null || pageNumber < 1 || pageNumber > doc.pages.length) return;
    final page = doc.pages[pageNumber - 1];
    if (!page.supportsAnnotationEditing) return;
    final oldIdx = oldAnnot.index;
    if (oldIdx == null) return;

    final stored = await page.replaceAnnotation(oldIdx, newAnnot);
    await _syncPageFromPdf(pageNumber, pinnedIdsByIndex: {stored.index ?? oldIdx: objectId});

    final finalStored = _baseAnnotation(pageNumber, objectId) ?? stored;
    _recordBatch([
      _HistoryOp(
        type: _HistoryOpType.replace,
        pageNumber: pageNumber,
        objectId: objectId,
        before: oldAnnot,
        after: finalStored,
      ),
    ]);
    onDocumentMutated?.call();
    notifyListeners();
  }

  Future<void> deleteSelected() async {
    final p = _selectionPageNumber;
    if (p == null || _selectedObjectIds.isEmpty) return;
    await deleteObjects(p, Set<int>.of(_selectedObjectIds));
  }

  Future<void> deleteObjects(int pageNumber, Set<int> objectIds) => _enqueue(() async {
    final doc = _document;
    if (doc == null || objectIds.isEmpty || pageNumber < 1 || pageNumber > doc.pages.length) return;
    final page = doc.pages[pageNumber - 1];
    if (!page.supportsAnnotationEditing) return;

    // Sort descending by PDF index so removals don't shift earlier targets.
    final targets = <({int objectId, PdfAnnotation annot})>[];
    for (final id in objectIds) {
      final a = _baseAnnotation(pageNumber, id);
      if (a != null && a.index != null) targets.add((objectId: id, annot: a));
    }
    targets.sort((a, b) => b.annot.index!.compareTo(a.annot.index!));

    final ops = <_HistoryOp>[];
    for (final t in targets) {
      final removed = await page.removeAnnotation(t.annot.index!);
      if (!removed) continue;
      _removeCachedAnnotation(pageNumber, t.objectId);
      _selectedObjectIds.remove(t.objectId);
      if (_inlineEditing?.objectId == t.objectId) _inlineEditing = null;
      if (_activeNotePopup?.objectId == t.objectId) _activeNotePopup = null;
      ops.add(_HistoryOp(type: _HistoryOpType.remove, pageNumber: pageNumber, objectId: t.objectId, before: t.annot));
    }

    if (_selectedObjectIds.isEmpty) _selectionPageNumber = null;
    if (ops.isNotEmpty) {
      await _syncPageFromPdf(pageNumber);
      _recordBatch(ops);
      onDocumentMutated?.call();
      notifyListeners();
    }
  });

  Future<void> nudgeSelected(double dx, double dy) async {
    final p = _selectionPageNumber;
    final doc = _document;
    final bounds = selectedBounds;
    if (p == null || doc == null || bounds == null || _selectedObjectIds.isEmpty) return;
    final page = doc.pages[p - 1];
    final pdfSize = pdfPageSize(page);
    final constrained = constrainAnnotationTranslation(
      bounds,
      dx,
      dy,
      pageWidth: pdfSize.width,
      pageHeight: pdfSize.height,
    );
    if (constrained.dx == 0 && constrained.dy == 0) return;
    final updates = <int, PdfAnnotation>{};
    for (final id in _selectedObjectIds) {
      final base = _baseAnnotation(p, id);
      if (base == null) continue;
      updates[id] = translateAnnotationUnclamped(base, constrained.dx, constrained.dy);
    }
    await _commitUpdatesBatch(p, updates);
  }

  /// Copies the currently selected annotations to the in-memory clipboard.
  bool copySelected() {
    final p = _selectionPageNumber;
    if (p == null || _selectedObjectIds.isEmpty || _inlineEditing != null) return false;
    final items = <PdfAnnotation>[];
    for (final id in _selectedObjectIds) {
      final base = _baseAnnotation(p, id);
      if (base != null && base is! PdfUnknownAnnotation) {
        items.add(base);
      }
    }
    if (items.isEmpty) return false;
    _clipboardAnnotations = List<PdfAnnotation>.unmodifiable(items);
    _clipboardSourcePageNumber = p;
    _clipboardWasCut = false;
    _pasteCascadeCount = 0;
    notifyListeners();
    return true;
  }

  /// Cuts the currently selected annotations to the in-memory clipboard and removes them.
  Future<bool> cutSelected() async {
    if (!copySelected()) return false;
    _clipboardWasCut = true;
    await deleteSelected();
    return true;
  }

  /// Pastes clipboard annotations onto [targetPageNumber] as one undoable batch,
  /// cascading repeated pastes by (+12pt, -12pt) and clamping to the target page bounds.
  Future<void> pasteAnnotations(int targetPageNumber) => _enqueue(() async {
    final doc = _document;
    if (doc == null || _clipboardAnnotations.isEmpty) return;
    if (targetPageNumber < 1 || targetPageNumber > doc.pages.length) return;
    final page = doc.pages[targetPageNumber - 1];
    if (!page.isLoaded || !page.supportsAnnotationEditing) return;
    if (!_annotationsByPage.containsKey(targetPageNumber)) {
      await _syncPageFromPdf(targetPageNumber);
    }

    // Compute union bounding box of the clipboard items.
    var minL = double.infinity;
    var maxT = double.negativeInfinity;
    var maxR = double.negativeInfinity;
    var minB = double.infinity;
    var hasBounds = false;
    for (final a in _clipboardAnnotations) {
      final r = a.rect;
      if (r == null) continue;
      final nr = _normalizeRect(r);
      minL = math.min(minL, nr.left);
      maxR = math.max(maxR, nr.right);
      minB = math.min(minB, nr.bottom);
      maxT = math.max(maxT, nr.top);
      hasBounds = true;
    }

    final samePage = _clipboardSourcePageNumber == targetPageNumber;
    final step = (samePage && !_clipboardWasCut) ? (_pasteCascadeCount + 1) : _pasteCascadeCount;
    const cascadeStepPt = 12.0;
    var dx = cascadeStepPt * step;
    var dy = -cascadeStepPt * step;
    if (hasBounds) {
      final groupBounds = PdfRect(minL, maxT, maxR, minB);
      final pdfSize = pdfPageSize(page);
      final constrained = constrainAnnotationTranslation(
        groupBounds,
        dx,
        dy,
        pageWidth: pdfSize.width,
        pageHeight: pdfSize.height,
      );
      dx = constrained.dx;
      dy = constrained.dy;
    }

    final ops = <_HistoryOp>[];
    final newIds = <int>{};
    for (final src in _clipboardAnnotations) {
      final shifted = translateAnnotationUnclamped(src, dx, dy);
      final name = _generateAnnotationName();
      final withName = _withName(shifted, name);
      final objectId = _nameToObjectId.putIfAbsent(name, () => _nextObjectId++);
      final prepared = withName is PdfFreeTextAnnotation
          ? await _prepareFreeText(withName.copyWith(appearanceRuns: null))
          : withName;
      final stored = await page.addAnnotation(prepared);
      newIds.add(objectId);
      ops.add(_HistoryOp(type: _HistoryOpType.add, pageNumber: targetPageNumber, objectId: objectId, after: stored));
    }

    if (ops.isNotEmpty) {
      _pasteCascadeCount++;
      await _syncPageFromPdf(targetPageNumber);
      _selectionPageNumber = targetPageNumber;
      _selectedObjectIds
        ..clear()
        ..addAll(newIds);
      _recordBatch(ops);
      onDocumentMutated?.call();
      notifyListeners();
    }
  });

  /// Duplicates [sources] shifted by ([dx], [dy]) in PDF coordinates as one undoable batch,
  /// selecting the newly created copies and arming Ctrl/Cmd+D repeat with the same ([dx], [dy]).
  Future<void> duplicateObjects(int pageNumber, List<PdfAnnotation> sources, double dx, double dy) =>
      _enqueue(() => _duplicateObjectsUnqueued(pageNumber, sources, dx, dy));

  /// Duplicates the currently selected annotations at a default (+12pt, -12pt) offset and arms Ctrl/Cmd+D.
  Future<void> duplicateSelected({double dx = 12.0, double dy = -12.0}) => _enqueue(() async {
    final p = _selectionPageNumber;
    final doc = _document;
    final bounds = selectedBounds;
    if (p == null || doc == null || bounds == null || _selectedObjectIds.isEmpty) return;
    final page = doc.pages[p - 1];
    final pdfSize = pdfPageSize(page);
    final constrained = constrainAnnotationTranslation(
      bounds,
      dx,
      dy,
      pageWidth: pdfSize.width,
      pageHeight: pdfSize.height,
    );
    final sources = <PdfAnnotation>[
      for (final id in _selectedObjectIds)
        if (_baseAnnotation(p, id) case final a? when a is! PdfUnknownAnnotation) a,
    ];
    if (sources.isEmpty) return;
    await _duplicateObjectsUnqueued(p, sources, constrained.dx, constrained.dy);
  });

  /// Repeats the immediately preceding Ctrl/Cmd-drag (or Ctrl/Cmd+D) duplication
  /// using the exact same (`dx`, `dy`) displacement.
  Future<bool> repeatDuplicate() => _enqueue(() async {
    final repeat = _duplicateRepeat;
    final doc = _document;
    if (repeat == null || doc == null || !canRepeatDuplicate) return false;
    if (repeat.pageNumber < 1 || repeat.pageNumber > doc.pages.length) return false;
    final page = doc.pages[repeat.pageNumber - 1];
    if (!page.isLoaded || !page.supportsAnnotationEditing) return false;

    var minL = double.infinity;
    var maxT = double.negativeInfinity;
    var maxR = double.negativeInfinity;
    var minB = double.infinity;
    var hasBounds = false;
    for (final a in repeat.annotations) {
      final r = a.rect;
      if (r == null) continue;
      final nr = _normalizeRect(r);
      minL = math.min(minL, nr.left);
      maxR = math.max(maxR, nr.right);
      minB = math.min(minB, nr.bottom);
      maxT = math.max(maxT, nr.top);
      hasBounds = true;
    }
    var stepDx = repeat.dx;
    var stepDy = repeat.dy;
    if (hasBounds) {
      final pdfSize = pdfPageSize(page);
      final constrained = constrainAnnotationTranslation(
        PdfRect(minL, maxT, maxR, minB),
        stepDx,
        stepDy,
        pageWidth: pdfSize.width,
        pageHeight: pdfSize.height,
      );
      stepDx = constrained.dx;
      stepDy = constrained.dy;
    }
    if (stepDx.abs() < 1e-3 && stepDy.abs() < 1e-3) return false;
    await _duplicateObjectsUnqueued(
      repeat.pageNumber,
      repeat.annotations,
      stepDx,
      stepDy,
      repeatDx: repeat.dx,
      repeatDy: repeat.dy,
    );
    return true;
  });

  Future<void> _duplicateObjectsUnqueued(
    int pageNumber,
    List<PdfAnnotation> sources,
    double dx,
    double dy, {
    double? repeatDx,
    double? repeatDy,
  }) async {
    final doc = _document;
    if (doc == null || sources.isEmpty || pageNumber < 1 || pageNumber > doc.pages.length) return;
    final page = doc.pages[pageNumber - 1];
    if (!page.isLoaded || !page.supportsAnnotationEditing) return;
    if (!_annotationsByPage.containsKey(pageNumber)) {
      await _syncPageFromPdf(pageNumber);
    }

    final ops = <_HistoryOp>[];
    final newIds = <int>{};
    final created = <PdfAnnotation>[];
    for (final src in sources) {
      final shifted = translateAnnotationUnclamped(src, dx, dy);
      final name = _generateAnnotationName();
      final withName = _withName(shifted, name);
      final objectId = _nameToObjectId.putIfAbsent(name, () => _nextObjectId++);
      final prepared = withName is PdfFreeTextAnnotation
          ? await _prepareFreeText(withName.copyWith(appearanceRuns: null))
          : withName;
      final stored = await page.addAnnotation(prepared);
      newIds.add(objectId);
      created.add(stored);
      ops.add(_HistoryOp(type: _HistoryOpType.add, pageNumber: pageNumber, objectId: objectId, after: stored));
    }

    if (ops.isNotEmpty) {
      await _syncPageFromPdf(pageNumber);
      _selectionPageNumber = pageNumber;
      _selectedObjectIds
        ..clear()
        ..addAll(newIds);
      final syncedCreated = <PdfAnnotation>[for (final id in newIds) ?_baseAnnotation(pageNumber, id)];
      _duplicateRepeat = (
        pageNumber: pageNumber,
        selectedIds: Set<int>.of(newIds),
        annotations: syncedCreated.isNotEmpty ? syncedCreated : created,
        dx: repeatDx ?? dx,
        dy: repeatDy ?? dy,
      );
      _recordBatch(ops);
      onDocumentMutated?.call();
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Multi-line text markup extraction, deduplication & toggle
  // ---------------------------------------------------------------------------

  /// Extracts per-visual-line PDF rectangles from [ranges] using fragment bounds,
  /// merging horizontally adjacent fragments that belong to the same line.
  static Map<int, List<PdfRect>> extractSelectionLineRects(List<PdfPageTextRange> ranges) {
    final rawByPage = <int, List<PdfRect>>{};
    for (final range in ranges) {
      final list = rawByPage.putIfAbsent(range.pageNumber, () => []);
      var hadFragment = false;
      for (final frag in range.enumerateFragmentBoundingRects()) {
        final r = _normalizeRect(frag.bounds);
        if ((r.right - r.left) < 0.5 || (r.top - r.bottom) < 0.5) continue;
        list.add(r);
        hadFragment = true;
      }
      if (!hadFragment) {
        final r = _normalizeRect(range.bounds);
        if ((r.right - r.left) >= 0.5 && (r.top - r.bottom) >= 0.5) {
          list.add(r);
        }
      }
    }

    final mergedByPage = <int, List<PdfRect>>{};
    for (final entry in rawByPage.entries) {
      final merged = _mergeLineRects(entry.value);
      if (merged.isNotEmpty) mergedByPage[entry.key] = merged;
    }
    return mergedByPage;
  }

  static List<PdfRect> _mergeLineRects(List<PdfRect> rects) {
    if (rects.length <= 1) return List<PdfRect>.of(rects);
    // Group rects into visual lines based on vertical overlap.
    final lines = <List<PdfRect>>[];
    for (final r in rects) {
      List<PdfRect>? matchedLine;
      for (final line in lines) {
        if (_sameLineVertically(line.first, r)) {
          matchedLine = line;
          break;
        }
      }
      if (matchedLine != null) {
        matchedLine.add(r);
      } else {
        lines.add([r]);
      }
    }

    final result = <PdfRect>[];
    for (final line in lines) {
      line.sort((a, b) => a.left.compareTo(b.left));
      var current = line.first;
      for (var i = 1; i < line.length; i++) {
        final next = line[i];
        final maxH = math.max(current.top - current.bottom, next.top - next.bottom);
        // Merge fragments on the same line that touch or are separated by normal word spacing,
        // while keeping distant multi-column fragments separate.
        if (next.left - current.right <= maxH * 0.8) {
          current = PdfRect(
            math.min(current.left, next.left),
            math.max(current.top, next.top),
            math.max(current.right, next.right),
            math.min(current.bottom, next.bottom),
          );
        } else {
          result.add(current);
          current = next;
        }
      }
      result.add(current);
    }
    return result;
  }

  static bool _sameLineVertically(PdfRect a, PdfRect b) {
    final na = _normalizeRect(a);
    final nb = _normalizeRect(b);
    final overlapY = math.min(na.top, nb.top) - math.max(na.bottom, nb.bottom);
    if (overlapY <= 0) return false;
    final minH = math.min(na.top - na.bottom, nb.top - nb.bottom);
    return minH > 0 && overlapY >= minH * 0.5;
  }

  static List<(double left, double right)> _mergeHorizontalIntervals(List<(double left, double right)> intervals) {
    if (intervals.length <= 1) return intervals;
    final sorted = List<(double, double)>.of(intervals)..sort((a, b) => a.$1.compareTo(b.$1));
    final merged = <(double, double)>[sorted.first];
    for (var i = 1; i < sorted.length; i++) {
      final prev = merged.last;
      final curr = sorted[i];
      if (curr.$1 <= prev.$2 + 0.5) {
        merged[merged.length - 1] = (prev.$1, math.max(prev.$2, curr.$2));
      } else {
        merged.add(curr);
      }
    }
    return merged;
  }

  static List<(double left, double right)> _subtractIntervals(
    double start,
    double end,
    List<(double left, double right)> covered,
  ) {
    if (covered.isEmpty) return [(start, end)];
    final merged = _mergeHorizontalIntervals(covered);
    final remaining = <(double, double)>[];
    var cursor = start;
    for (final seg in merged) {
      if (seg.$2 <= cursor) continue;
      if (seg.$1 >= end) break;
      if (seg.$1 > cursor + 1.0) {
        remaining.add((cursor, math.min(seg.$1, end)));
      }
      cursor = math.max(cursor, seg.$2);
      if (cursor >= end) break;
    }
    if (end - cursor > 1.0) {
      remaining.add((cursor, end));
    }
    return remaining;
  }

  static bool _isRectCoveredBy(PdfRect target, List<PdfRect> existingRects) {
    final nt = _normalizeRect(target);
    final width = nt.right - nt.left;
    if (width <= 0) return true;
    final intervals = <(double, double)>[];
    for (final e in existingRects) {
      final ne = _normalizeRect(e);
      if (!_sameLineVertically(nt, ne)) continue;
      final l = math.max(nt.left, ne.left);
      final r = math.min(nt.right, ne.right);
      if (r > l) intervals.add((l, r));
    }
    if (intervals.isEmpty) return false;
    var coveredW = 0.0;
    for (final seg in _mergeHorizontalIntervals(intervals)) {
      coveredW += seg.$2 - seg.$1;
    }
    return coveredW >= width * 0.8;
  }

  /// Returns the set of [PdfTextMarkupType]s that already fully cover all line rects
  /// in [lineRectsByPage] (used to display toggle button state in the toolbar).
  Set<PdfTextMarkupType> activeTextMarkupsForRects(Map<int, List<PdfRect>> lineRectsByPage) {
    if (lineRectsByPage.isEmpty) return const {};
    final active = <PdfTextMarkupType>{};
    for (final type in PdfTextMarkupType.values) {
      var allCovered = true;
      for (final entry in lineRectsByPage.entries) {
        final existingRects = <PdfRect>[
          for (final item in annotationsForPage(entry.key))
            if (item.annotation is PdfTextMarkupAnnotation &&
                (item.annotation as PdfTextMarkupAnnotation).markupType == type)
              ...(item.annotation as PdfTextMarkupAnnotation).rects,
        ];
        if (existingRects.isEmpty) {
          allCovered = false;
          break;
        }
        for (final target in entry.value) {
          if (!_isRectCoveredBy(target, existingRects)) {
            allCovered = false;
            break;
          }
        }
        if (!allCovered) break;
      }
      if (allCovered) active.add(type);
    }
    return active;
  }

  /// Returns the RGB color (`0x00RRGGBB`) of existing text markups overlapping [lineRectsByPage],
  /// or `null` if none overlap.
  int? markupColorForRects(Map<int, List<PdfRect>> lineRectsByPage) {
    for (final entry in lineRectsByPage.entries) {
      for (final item in annotationsForPage(entry.key)) {
        final a = item.annotation;
        if (a is PdfTextMarkupAnnotation && a.color != null) {
          final overlaps = a.rects.any((qr) {
            final nq = _normalizeRect(qr);
            return entry.value.any((tr) {
              final nt = _normalizeRect(tr);
              return _sameLineVertically(nq, nt) && math.min(nq.right, nt.right) > math.max(nq.left, nt.left) + 0.5;
            });
          });
          if (overlaps) return a.color! & 0x00FFFFFF;
        }
      }
    }
    return null;
  }

  /// Recolors all existing text markup annotations overlapping [lineRectsByPage] to [rgb]
  /// (preserving highlight alpha `0x66` vs line markup opacity) in a single undoable batch,
  /// without leaving text selection mode. Also updates the default stroke color.
  ///
  /// Returns `true` if at least one overlapping markup was recolored.
  Future<bool> recolorTextMarkups(Map<int, List<PdfRect>> lineRectsByPage, int rgb) {
    _strokeRgb = rgb & 0x00FFFFFF;
    recordCustomColor(_strokeRgb);
    return _enqueue(() async {
      final doc = _document;
      if (doc == null || lineRectsByPage.isEmpty) return false;
      final ops = <_HistoryOp>[];

      for (final entry in lineRectsByPage.entries) {
        final pageNumber = entry.key;
        final targetRects = entry.value;
        if (targetRects.isEmpty || pageNumber < 1 || pageNumber > doc.pages.length) continue;
        final page = doc.pages[pageNumber - 1];
        if (!page.isLoaded || !page.supportsAnnotationEditing) continue;
        if (!_annotationsByPage.containsKey(pageNumber)) {
          await _syncPageFromPdf(pageNumber);
        }

        final targets = <({int objectId, PdfTextMarkupAnnotation annot})>[];
        for (final item in annotationsForPage(pageNumber)) {
          final a = item.annotation;
          if (a is PdfTextMarkupAnnotation && a.index != null) {
            final overlaps = a.rects.any((qr) {
              final nq = _normalizeRect(qr);
              return targetRects.any((tr) {
                final nt = _normalizeRect(tr);
                return _sameLineVertically(nq, nt) && math.min(nq.right, nt.right) > math.max(nq.left, nt.left) + 0.5;
              });
            });
            if (overlaps) targets.add((objectId: item.objectId, annot: a));
          }
        }

        for (final t in targets) {
          final current = _baseAnnotation(pageNumber, t.objectId);
          if (current is! PdfTextMarkupAnnotation || current.index == null) continue;
          final newColor = current.markupType == PdfTextMarkupType.highlight
              ? ((0x66 << 24) | _strokeRgb)
              : _withAlpha(_strokeRgb, _opacity);
          if (current.color == newColor) continue;
          final updated = PdfTextMarkupAnnotation(
            index: current.index,
            name: current.name,
            markupType: current.markupType,
            rects: current.rects,
            rect: current.rect,
            color: newColor,
            flags: current.flags,
            title: current.title,
            content: current.content,
            subject: current.subject,
            modificationDate: current.modificationDate,
            creationDate: current.creationDate,
          );
          final stored = await page.updateAnnotation(current.index!, updated);
          await _syncPageFromPdf(pageNumber);
          final synced = _baseAnnotation(pageNumber, t.objectId) ?? stored;
          ops.add(
            _HistoryOp(
              type: _HistoryOpType.update,
              pageNumber: pageNumber,
              objectId: t.objectId,
              before: current,
              after: synced,
            ),
          );
        }
      }

      if (ops.isNotEmpty) {
        _recordBatch(ops);
        onDocumentMutated?.call();
        notifyListeners();
        return true;
      }
      notifyListeners();
      return false;
    });
  }

  /// Toggles a text markup of [type] over [lineRectsByPage]:
  /// - If all target line rects are already covered by existing markups of [type],
  ///   removes/trims those markups (toggle OFF).
  /// - Otherwise, adds markups only for uncovered line segments so duplicate
  ///   markups are never stacked on the same line (toggle ON).
  Future<void> toggleTextMarkup(
    Map<int, List<PdfRect>> lineRectsByPage,
    PdfTextMarkupType type, {
    required int color,
  }) => _enqueue(() async {
    final doc = _document;
    if (doc == null || lineRectsByPage.isEmpty) return;

    // Ensure all affected pages are loaded first.
    for (final pageNumber in lineRectsByPage.keys) {
      if (pageNumber < 1 || pageNumber > doc.pages.length) continue;
      final page = doc.pages[pageNumber - 1];
      if (!page.isLoaded || !page.supportsAnnotationEditing) continue;
      if (!_annotationsByPage.containsKey(pageNumber)) {
        await _syncPageFromPdf(pageNumber);
      }
    }

    final isFullyCovered = activeTextMarkupsForRects(lineRectsByPage).contains(type);
    final ops = <_HistoryOp>[];

    for (final entry in lineRectsByPage.entries) {
      final pageNumber = entry.key;
      final targetRects = entry.value;
      if (targetRects.isEmpty || pageNumber < 1 || pageNumber > doc.pages.length) continue;
      final page = doc.pages[pageNumber - 1];
      if (!page.isLoaded || !page.supportsAnnotationEditing) continue;

      if (isFullyCovered) {
        // Toggle OFF: remove or trim overlapping markups of the same type in descending PDF index order.
        final matching = <({int objectId, PdfTextMarkupAnnotation annot})>[];
        for (final item in annotationsForPage(pageNumber)) {
          final a = item.annotation;
          if (a is PdfTextMarkupAnnotation && a.markupType == type && a.index != null) {
            final overlaps = a.rects.any((qr) {
              final nq = _normalizeRect(qr);
              return targetRects.any((tr) {
                final nt = _normalizeRect(tr);
                return _sameLineVertically(nq, nt) && math.min(nq.right, nt.right) > math.max(nq.left, nt.left) + 0.5;
              });
            });
            if (overlaps) matching.add((objectId: item.objectId, annot: a));
          }
        }
        matching.sort((a, b) => b.annot.index!.compareTo(a.annot.index!));

        for (final m in matching) {
          final remainingRects = <PdfRect>[];
          for (final qr in m.annot.rects) {
            final nq = _normalizeRect(qr);
            final cutIntervals = <(double, double)>[];
            for (final tr in targetRects) {
              final nt = _normalizeRect(tr);
              if (!_sameLineVertically(nq, nt)) continue;
              final l = math.max(nq.left, nt.left);
              final r = math.min(nq.right, nt.right);
              if (r > l + 0.5) cutIntervals.add((l, r));
            }
            for (final seg in _subtractIntervals(nq.left, nq.right, cutIntervals)) {
              remainingRects.add(PdfRect(seg.$1, nq.top, seg.$2, nq.bottom));
            }
          }

          if (remainingRects.isEmpty) {
            final removed = await page.removeAnnotation(m.annot.index!);
            if (removed) {
              _removeCachedAnnotation(pageNumber, m.objectId);
              _selectedObjectIds.remove(m.objectId);
              ops.add(
                _HistoryOp(type: _HistoryOpType.remove, pageNumber: pageNumber, objectId: m.objectId, before: m.annot),
              );
            }
          } else {
            final stableName = (m.annot.name != null && m.annot.name!.isNotEmpty)
                ? m.annot.name!
                : _generateAnnotationName();
            _nameToObjectId[stableName] = m.objectId;
            final trimmed = PdfTextMarkupAnnotation(
              name: stableName,
              markupType: m.annot.markupType,
              rects: remainingRects,
              color: m.annot.color,
              flags: m.annot.flags,
              title: m.annot.title,
              content: m.annot.content,
              subject: m.annot.subject,
              modificationDate: m.annot.modificationDate,
              creationDate: m.annot.creationDate,
            );
            final stored = await page.replaceAnnotation(m.annot.index!, trimmed);
            ops.add(
              _HistoryOp(
                type: _HistoryOpType.replace,
                pageNumber: pageNumber,
                objectId: m.objectId,
                before: m.annot,
                after: stored,
              ),
            );
          }
        }
        if (matching.isNotEmpty) {
          await _syncPageFromPdf(pageNumber);
        }
      } else {
        // Toggle ON (deduplicated): add only uncovered horizontal segments on each line.
        final existingRects = <PdfRect>[
          for (final item in annotationsForPage(pageNumber))
            if (item.annotation is PdfTextMarkupAnnotation &&
                (item.annotation as PdfTextMarkupAnnotation).markupType == type)
              ...(item.annotation as PdfTextMarkupAnnotation).rects,
        ];
        final uncovered = <PdfRect>[];
        for (final tr in targetRects) {
          final nt = _normalizeRect(tr);
          final coveredIntervals = <(double, double)>[];
          for (final er in existingRects) {
            final ne = _normalizeRect(er);
            if (!_sameLineVertically(nt, ne)) continue;
            final l = math.max(nt.left, ne.left);
            final r = math.min(nt.right, ne.right);
            if (r > l + 0.5) coveredIntervals.add((l, r));
          }
          for (final seg in _subtractIntervals(nt.left, nt.right, coveredIntervals)) {
            uncovered.add(PdfRect(seg.$1, nt.top, seg.$2, nt.bottom));
          }
        }

        if (uncovered.isNotEmpty) {
          final name = _generateAnnotationName();
          final objectId = _nameToObjectId.putIfAbsent(name, () => _nextObjectId++);
          final stored = await page.addAnnotation(
            PdfTextMarkupAnnotation(name: name, markupType: type, rects: uncovered, color: color),
          );
          await _syncPageFromPdf(pageNumber);
          final synced = _baseAnnotation(pageNumber, objectId) ?? stored;
          ops.add(_HistoryOp(type: _HistoryOpType.add, pageNumber: pageNumber, objectId: objectId, after: synced));
        }
      }
    }

    if (_selectedObjectIds.isEmpty) _selectionPageNumber = null;
    if (ops.isNotEmpty) {
      _recordBatch(ops);
      onDocumentMutated?.call();
      notifyListeners();
    }
  });

  Future<void> undo() => _enqueue(() async {
    if (_undoStack.isEmpty || _isReplayingHistory) return;
    cancelLivePreview();
    _inlineEditing = null;
    final batch = _undoStack.removeLast();
    _isReplayingHistory = true;
    notifyListeners();
    try {
      for (final op in batch.ops.reversed) {
        await _replayOpInverse(op);
      }
      _redoStack.add(batch);
      onDocumentMutated?.call();
    } finally {
      _isReplayingHistory = false;
      notifyListeners();
    }
  });

  Future<void> redo() => _enqueue(() async {
    if (_redoStack.isEmpty || _isReplayingHistory) return;
    cancelLivePreview();
    _inlineEditing = null;
    final batch = _redoStack.removeLast();
    _isReplayingHistory = true;
    notifyListeners();
    try {
      for (final op in batch.ops) {
        await _replayOpForward(op);
      }
      _undoStack.add(batch);
      onDocumentMutated?.call();
    } finally {
      _isReplayingHistory = false;
      notifyListeners();
    }
  });

  Future<void> _replayOpInverse(_HistoryOp op) async {
    final doc = _document;
    if (doc == null || op.pageNumber < 1 || op.pageNumber > doc.pages.length) return;
    final page = doc.pages[op.pageNumber - 1];
    switch (op.type) {
      case _HistoryOpType.add:
        final current = _baseAnnotation(op.pageNumber, op.objectId);
        if (current?.index != null) {
          final removed = await page.removeAnnotation(current!.index!);
          if (removed) {
            _removeCachedAnnotation(op.pageNumber, op.objectId);
          }
          _selectedObjectIds.remove(op.objectId);
          if (_selectedObjectIds.isEmpty) _selectionPageNumber = null;
          await _syncPageFromPdf(op.pageNumber);
        }
      case _HistoryOpType.update:
        final current = _baseAnnotation(op.pageNumber, op.objectId);
        if (current?.index != null && op.before != null) {
          final before = op.before is PdfFreeTextAnnotation
              ? await _prepareFreeText((op.before! as PdfFreeTextAnnotation).copyWith(appearanceRuns: null))
              : op.before!;
          await page.updateAnnotation(current!.index!, before);
          await _syncPageFromPdf(op.pageNumber);
        }
      case _HistoryOpType.replace:
        final current = _baseAnnotation(op.pageNumber, op.objectId);
        if (current?.index != null && op.before != null) {
          if (op.before!.name case final nm? when nm.isNotEmpty) {
            _nameToObjectId[nm] = op.objectId;
          }
          final before = op.before is PdfFreeTextAnnotation
              ? await _prepareFreeText((op.before! as PdfFreeTextAnnotation).copyWith(appearanceRuns: null))
              : op.before!;
          final stored = await page.replaceAnnotation(current!.index!, before);
          await _syncPageFromPdf(op.pageNumber, pinnedIdsByIndex: {stored.index ?? current.index!: op.objectId});
        }
      case _HistoryOpType.remove:
        if (op.before != null) {
          if (op.before!.name case final nm? when nm.isNotEmpty) {
            _nameToObjectId[nm] = op.objectId;
          }
          final before = op.before is PdfFreeTextAnnotation
              ? await _prepareFreeText((op.before! as PdfFreeTextAnnotation).copyWith(appearanceRuns: null))
              : op.before!;
          final stored = await page.addAnnotation(before);
          final pinnedIndex = stored.index ?? (_annotationsByPage[op.pageNumber]?.length ?? 0);
          await _syncPageFromPdf(op.pageNumber, pinnedIdsByIndex: {pinnedIndex: op.objectId});
        }
    }
  }

  Future<void> _replayOpForward(_HistoryOp op) async {
    final doc = _document;
    if (doc == null || op.pageNumber < 1 || op.pageNumber > doc.pages.length) return;
    final page = doc.pages[op.pageNumber - 1];
    switch (op.type) {
      case _HistoryOpType.add:
        if (op.after != null) {
          if (op.after!.name case final nm? when nm.isNotEmpty) {
            _nameToObjectId[nm] = op.objectId;
          }
          final after = op.after is PdfFreeTextAnnotation
              ? await _prepareFreeText((op.after! as PdfFreeTextAnnotation).copyWith(appearanceRuns: null))
              : op.after!;
          final stored = await page.addAnnotation(after);
          final pinnedIndex = stored.index ?? (_annotationsByPage[op.pageNumber]?.length ?? 0);
          await _syncPageFromPdf(op.pageNumber, pinnedIdsByIndex: {pinnedIndex: op.objectId});
        }
      case _HistoryOpType.update:
        final current = _baseAnnotation(op.pageNumber, op.objectId);
        if (current?.index != null && op.after != null) {
          final after = op.after is PdfFreeTextAnnotation
              ? await _prepareFreeText((op.after! as PdfFreeTextAnnotation).copyWith(appearanceRuns: null))
              : op.after!;
          await page.updateAnnotation(current!.index!, after);
          await _syncPageFromPdf(op.pageNumber);
        }
      case _HistoryOpType.replace:
        final current = _baseAnnotation(op.pageNumber, op.objectId);
        if (current?.index != null && op.after != null) {
          if (op.after!.name case final nm? when nm.isNotEmpty) {
            _nameToObjectId[nm] = op.objectId;
          }
          final after = op.after is PdfFreeTextAnnotation
              ? await _prepareFreeText((op.after! as PdfFreeTextAnnotation).copyWith(appearanceRuns: null))
              : op.after!;
          final stored = await page.replaceAnnotation(current!.index!, after);
          await _syncPageFromPdf(op.pageNumber, pinnedIdsByIndex: {stored.index ?? current.index!: op.objectId});
        }
      case _HistoryOpType.remove:
        final current = _baseAnnotation(op.pageNumber, op.objectId);
        if (current?.index != null) {
          final removed = await page.removeAnnotation(current!.index!);
          if (removed) {
            _removeCachedAnnotation(op.pageNumber, op.objectId);
          }
          _selectedObjectIds.remove(op.objectId);
          if (_selectedObjectIds.isEmpty) _selectionPageNumber = null;
          await _syncPageFromPdf(op.pageNumber);
        }
    }
  }

  void _removeCachedAnnotation(int pageNumber, int objectId) {
    final ids = _objectIdsByPage[pageNumber];
    final annots = _annotationsByPage[pageNumber];
    if (ids == null || annots == null) return;
    final pos = ids.indexOf(objectId);
    if (pos < 0 || pos >= annots.length) return;
    ids.removeAt(pos);
    annots.removeAt(pos);
  }

  /// Reloads [pageNumber] from the PDF (single source of truth) and maps each
  /// annotation to its stable `objectId` via `/NM` (`PdfAnnotation.name`).
  Future<void> _syncPageFromPdf(int pageNumber, {Map<int, int>? pinnedIdsByIndex}) async {
    final doc = _document;
    if (doc == null || pageNumber < 1 || pageNumber > doc.pages.length) return;
    final fresh = await doc.pages[pageNumber - 1].loadAnnotations();
    if (!identical(_document, doc)) return;
    final prevIds = _objectIdsByPage[pageNumber];
    final prevAnnots = _annotationsByPage[pageNumber];
    final newIds = <int>[];
    final usedIds = <int>{};
    for (var i = 0; i < fresh.length; i++) {
      final a = fresh[i];
      int id;
      if (a.name case final nm? when nm.isNotEmpty) {
        id = _nameToObjectId.putIfAbsent(nm, () => _nextObjectId++);
      } else if (pinnedIdsByIndex != null &&
          pinnedIdsByIndex.containsKey(i) &&
          !usedIds.contains(pinnedIdsByIndex[i])) {
        id = pinnedIdsByIndex[i]!;
      } else if (prevIds != null &&
          prevAnnots != null &&
          i < prevIds.length &&
          i < prevAnnots.length &&
          prevAnnots[i].subtype == a.subtype &&
          !usedIds.contains(prevIds[i])) {
        id = prevIds[i];
      } else {
        id = _nextObjectId++;
      }
      usedIds.add(id);
      newIds.add(id);
    }
    _annotationsByPage[pageNumber] = List<PdfAnnotation>.of(fresh);
    _objectIdsByPage[pageNumber] = newIds;
    if (_selectionPageNumber == pageNumber) {
      _selectedObjectIds.removeWhere((id) => !usedIds.contains(id));
      if (_selectedObjectIds.isEmpty) _selectionPageNumber = null;
    }
  }

  PdfAnnotation? _baseAnnotation(int pageNumber, int objectId) {
    final ids = _objectIdsByPage[pageNumber];
    final list = _annotationsByPage[pageNumber];
    if (ids == null || list == null) return null;
    final pos = ids.indexOf(objectId);
    if (pos < 0 || pos >= list.length) return null;
    return list[pos];
  }

  void _recordBatch(List<_HistoryOp> ops) {
    if (_isReplayingHistory || ops.isEmpty) return;
    _undoStack.add(_HistoryBatch(ops));
    if (_undoStack.length > 100) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  // ---------------------------------------------------------------------------
  // Shape-aware hit-testing, marquee intersection, geometry transforms & snap
  // ---------------------------------------------------------------------------

  /// Returns the top-most selectable annotation hit at PDF point [pt].
  int? hitTest(int pageNumber, PdfPoint pt, {double tolerance = 6.0}) {
    final items = annotationsForPage(pageNumber);
    for (var i = items.length - 1; i >= 0; i--) {
      final item = items[i];
      if (item.annotation is PdfUnknownAnnotation) continue;
      final isSelected = _selectionPageNumber == pageNumber && _selectedObjectIds.contains(item.objectId);
      if (_hitTestAnnotation(item.annotation, pt, tolerance: tolerance, isSelected: isSelected)) {
        return item.objectId;
      }
    }
    return null;
  }

  /// Returns all selectable annotation object IDs intersecting [marquee] (PDF rect).
  Set<int> hitTestMarquee(int pageNumber, PdfRect marquee, {double tolerance = 4.0}) {
    final m = _normalizeRect(marquee);
    final hits = <int>{};
    for (final item in annotationsForPage(pageNumber)) {
      if (item.annotation is PdfUnknownAnnotation) continue;
      if (_intersectsMarquee(item.annotation, m, tolerance: tolerance)) {
        hits.add(item.objectId);
      }
    }
    return hits;
  }

  ({List<double> x, List<double> y}) _snapTargets(int pageNumber, Set<int> excludeObjectIds) {
    final xs = <double>[];
    final ys = <double>[];
    for (final item in annotationsForPage(pageNumber)) {
      if (excludeObjectIds.contains(item.objectId)) continue;
      final r = item.annotation.rect;
      if (r == null) continue;
      final nr = _normalizeRect(r);
      xs
        ..add(nr.left)
        ..add((nr.left + nr.right) / 2)
        ..add(nr.right);
      ys
        ..add(nr.bottom)
        ..add((nr.bottom + nr.top) / 2)
        ..add(nr.top);
    }
    return (x: xs, y: ys);
  }

  /// Returns the unrotated PDF coordinate-space dimensions of [page].
  ///
  /// For 90° and 270° rotated pages, [PdfPage.width] and [PdfPage.height] reflect
  /// the rotated display dimensions, whereas annotation coordinates remain in the
  /// unrotated PDF space.
  static ({double width, double height}) pdfPageSize(PdfPage page) {
    final swap = (page.rotation.index & 1) == 1;
    return (width: swap ? page.height : page.width, height: swap ? page.width : page.height);
  }

  /// Snaps a single PDF point along [snapX] / [snapY] against other annotations on [pageNumber],
  /// matching `pdfrx_web`'s `snapAnnotationPoint`.
  ({PdfPoint point, double? guideX, double? guideY}) snapAnnotationPoint(
    int pageNumber,
    PdfPoint point, {
    required Set<int> excludeObjectIds,
    required double threshold,
    bool snapX = true,
    bool snapY = true,
  }) {
    final targets = _snapTargets(pageNumber, excludeObjectIds);
    var x = point.x;
    var y = point.y;
    var xDistance = threshold;
    var yDistance = threshold;
    double? guideX;
    double? guideY;

    if (snapX) {
      for (final target in targets.x) {
        final dist = (target - point.x).abs();
        if (dist < xDistance) {
          xDistance = dist;
          x = target;
          guideX = target;
        }
      }
    }
    if (snapY) {
      for (final target in targets.y) {
        final dist = (target - point.y).abs();
        if (dist < yDistance) {
          yDistance = dist;
          y = target;
          guideY = target;
        }
      }
    }
    return (point: PdfPoint(x, y), guideX: guideX, guideY: guideY);
  }

  /// Snaps a translation ([dx], [dy]) of [box] against other annotations on [pageNumber],
  /// matching `pdfrx_web`'s `snapAnnotationTranslation`.
  ({double dx, double dy, double? guideX, double? guideY}) snapAnnotationTranslation(
    int pageNumber,
    PdfRect box,
    double dx,
    double dy, {
    required Set<int> excludeObjectIds,
    required double threshold,
  }) {
    final targets = _snapTargets(pageNumber, excludeObjectIds);
    final b = _normalizeRect(box);
    final sourceX = [b.left + dx, (b.left + b.right) / 2 + dx, b.right + dx];
    final sourceY = [b.bottom + dy, (b.bottom + b.top) / 2 + dy, b.top + dy];
    var outDx = dx;
    var outDy = dy;
    var xDistance = threshold;
    var yDistance = threshold;
    double? guideX;
    double? guideY;

    for (final source in sourceX) {
      for (final target in targets.x) {
        final dist = (target - source).abs();
        if (dist < xDistance) {
          xDistance = dist;
          outDx = dx + (target - source);
          guideX = target;
        }
      }
    }
    for (final source in sourceY) {
      for (final target in targets.y) {
        final dist = (target - source).abs();
        if (dist < yDistance) {
          yDistance = dist;
          outDy = dy + (target - source);
          guideY = target;
        }
      }
    }
    return (dx: outDx, dy: outDy, guideX: guideX, guideY: guideY);
  }

  /// Constrains a group translation ([dx], [dy]) so [box] stays within the page bounds
  /// (or at least 1pt visible if larger than the page), matching `pdfrx_web`'s `constrainAnnotationTranslation`.
  static ({double dx, double dy}) constrainAnnotationTranslation(
    PdfRect box,
    double dx,
    double dy, {
    required double pageWidth,
    required double pageHeight,
  }) {
    final b = _normalizeRect(box);
    double clampAxis(double start, double end, double span, double value) {
      if (end - start <= span) return value.clamp(-start, span - end).toDouble();
      final visible = math.min(1.0, span / 2);
      return value.clamp(visible - end, span - visible - start).toDouble();
    }

    return (dx: clampAxis(b.left, b.right, pageWidth, dx), dy: clampAxis(b.bottom, b.top, pageHeight, dy));
  }

  /// Movable axes for a bounding-box [ResizeHandle], matching `pdfrx_web`'s `boundingBoxHandleAxes`.
  static ({bool x, bool y}) handleMovableAxes(ResizeHandle handle) => (
    x: handle != ResizeHandle.topCenter && handle != ResizeHandle.bottomCenter,
    y: handle != ResizeHandle.middleLeft && handle != ResizeHandle.middleRight,
  );

  /// Returns the PDF-space coordinate of [handle] on normalized [box].
  static PdfPoint handlePoint(PdfRect box, ResizeHandle handle) {
    final b = _normalizeRect(box);
    final midX = (b.left + b.right) / 2;
    final midY = (b.bottom + b.top) / 2;
    return switch (handle) {
      ResizeHandle.topLeft => PdfPoint(b.left, b.top),
      ResizeHandle.topCenter => PdfPoint(midX, b.top),
      ResizeHandle.topRight => PdfPoint(b.right, b.top),
      ResizeHandle.middleLeft => PdfPoint(b.left, midY),
      ResizeHandle.middleRight => PdfPoint(b.right, midY),
      ResizeHandle.bottomLeft => PdfPoint(b.left, b.bottom),
      ResizeHandle.bottomCenter => PdfPoint(midX, b.bottom),
      ResizeHandle.bottomRight => PdfPoint(b.right, b.bottom),
    };
  }

  /// Applies a bounding-box handle drag to [box], returning the normalized new box.
  /// Exact port of `pdfrx_web`'s `resizeBoxByHandle` (supports crossing opposite edges
  /// freely, 1pt minimum floor, and Shift aspect-ratio preservation for corners and edges).
  static PdfRect resizeBoxByHandle(PdfRect box, ResizeHandle handle, PdfPoint to, {bool preserveAspectRatio = false}) {
    final b = _normalizeRect(box);
    final movesLeft =
        handle == ResizeHandle.topLeft || handle == ResizeHandle.middleLeft || handle == ResizeHandle.bottomLeft;
    final movesRight =
        handle == ResizeHandle.topRight || handle == ResizeHandle.middleRight || handle == ResizeHandle.bottomRight;
    final movesTop =
        handle == ResizeHandle.topLeft || handle == ResizeHandle.topCenter || handle == ResizeHandle.topRight;
    final movesBottom =
        handle == ResizeHandle.bottomLeft || handle == ResizeHandle.bottomCenter || handle == ResizeHandle.bottomRight;

    var left = b.left;
    var right = b.right;
    var top = b.top;
    var bottom = b.bottom;

    if (preserveAspectRatio) {
      final originalWidth = math.max(1.0, b.right - b.left);
      final originalHeight = math.max(1.0, b.top - b.bottom);
      final ratio = originalWidth / originalHeight;
      final isCorner = (movesLeft || movesRight) && (movesTop || movesBottom);
      if (isCorner) {
        final fixedX = movesLeft ? b.right : b.left;
        final fixedY = movesTop ? b.bottom : b.top;
        final dx = to.x - fixedX;
        final dy = to.y - fixedY;
        var width = math.max(1.0, dx.abs());
        var height = math.max(1.0, dy.abs());
        if (width / height > ratio) {
          height = width / ratio;
        } else {
          width = height * ratio;
        }
        final movingX = fixedX + (dx < 0 ? -width : width);
        final movingY = fixedY + (dy < 0 ? -height : height);
        return PdfRect(
          math.min(fixedX, movingX),
          math.max(fixedY, movingY),
          math.max(fixedX, movingX),
          math.min(fixedY, movingY),
        );
      }
      if (movesLeft || movesRight) {
        final fixedX = movesLeft ? b.right : b.left;
        final dx = to.x - fixedX;
        final width = math.max(1.0, dx.abs());
        final height = width / ratio;
        final centreY = (b.top + b.bottom) / 2;
        final movingX = fixedX + (dx < 0 ? -width : width);
        return PdfRect(
          math.min(fixedX, movingX),
          centreY + height / 2,
          math.max(fixedX, movingX),
          centreY - height / 2,
        );
      }
      final fixedY = movesTop ? b.bottom : b.top;
      final dy = to.y - fixedY;
      final height = math.max(1.0, dy.abs());
      final width = height * ratio;
      final centreX = (b.left + b.right) / 2;
      final movingY = fixedY + (dy < 0 ? -height : height);
      return PdfRect(centreX - width / 2, math.max(fixedY, movingY), centreX + width / 2, math.min(fixedY, movingY));
    }

    if (movesLeft) left = to.x;
    if (movesRight) right = to.x;
    if (movesTop) top = to.y;
    if (movesBottom) bottom = to.y;

    final nl = math.min(left, right);
    var nr = math.max(left, right);
    final nb = math.min(bottom, top);
    var nt = math.max(bottom, top);
    if (nr - nl < 1.0) nr = nl + 1.0;
    if (nt - nb < 1.0) nt = nb + 1.0;
    return PdfRect(nl, nt, nr, nb);
  }

  /// Translates [annotation] by ([dx], [dy]) in PDF coordinates without per-object clamping
  /// (call [constrainAnnotationTranslation] on the group bounding box first).
  static PdfAnnotation translateAnnotationUnclamped(PdfAnnotation annotation, double dx, double dy) {
    final r = annotation.rect;
    if (r == null) return annotation;
    final nr = _normalizeRect(r);
    final newRect = PdfRect(nr.left + dx, nr.top + dy, nr.right + dx, nr.bottom + dy);
    switch (annotation) {
      case PdfShapeAnnotation():
        return PdfShapeAnnotation(
          index: annotation.index,
          name: annotation.name,
          shapeType: annotation.shapeType,
          rect: newRect,
          borderWidth: annotation.borderWidth,
          color: annotation.color,
          interiorColor: annotation.interiorColor,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfFreeTextAnnotation():
        return annotation.copyWith(rect: newRect);
      case PdfTextAnnotation():
        return PdfTextAnnotation(
          index: annotation.index,
          name: annotation.name,
          rect: newRect,
          iconName: annotation.iconName,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfInkAnnotation():
        return PdfInkAnnotation(
          index: annotation.index,
          name: annotation.name,
          strokes: [
            for (final stroke in annotation.strokes) [for (final pt in stroke) PdfPoint(pt.x + dx, pt.y + dy)],
          ],
          rect: newRect,
          borderWidth: annotation.borderWidth,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfTextMarkupAnnotation():
        return PdfTextMarkupAnnotation(
          index: annotation.index,
          name: annotation.name,
          markupType: annotation.markupType,
          rects: [for (final qr in annotation.rects) PdfRect(qr.left + dx, qr.top + dy, qr.right + dx, qr.bottom + dy)],
          rect: newRect,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfUnknownAnnotation():
        return annotation;
    }
  }

  /// Affine-scales [annotation] from [oldBox] into [newBox] (exact port of `pdfrx_web`'s `scaleAnnotationSpec`).
  /// Works identically for single-object resize (`oldBox == annotation.rect`) and multi-selection group resize.
  static PdfAnnotation scaleAnnotation(PdfAnnotation annotation, PdfRect oldBox, PdfRect newBox) {
    final r = annotation.rect;
    if (r == null) return annotation;
    final ob = _normalizeRect(oldBox);
    final nb = _normalizeRect(newBox);
    final ow = (ob.right - ob.left).abs() < 1e-6 ? 1.0 : (ob.right - ob.left);
    final oh = (ob.top - ob.bottom).abs() < 1e-6 ? 1.0 : (ob.top - ob.bottom);
    final sx = (nb.right - nb.left) / ow;
    final sy = (nb.top - nb.bottom) / oh;

    PdfPoint mapPt(double x, double y) => PdfPoint(nb.left + (x - ob.left) * sx, nb.bottom + (y - ob.bottom) * sy);

    final ar = _normalizeRect(r);
    final c1 = mapPt(ar.left, ar.top);
    final c2 = mapPt(ar.right, ar.bottom);
    final mappedRect = PdfRect(math.min(c1.x, c2.x), math.max(c1.y, c2.y), math.max(c1.x, c2.x), math.min(c1.y, c2.y));

    switch (annotation) {
      case PdfShapeAnnotation():
        return PdfShapeAnnotation(
          index: annotation.index,
          name: annotation.name,
          shapeType: annotation.shapeType,
          rect: mappedRect,
          borderWidth: annotation.borderWidth,
          color: annotation.color,
          interiorColor: annotation.interiorColor,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfFreeTextAnnotation():
        return annotation.copyWith(rect: mappedRect, appearanceRuns: null);
      case PdfTextAnnotation():
        return PdfTextAnnotation(
          index: annotation.index,
          name: annotation.name,
          rect: mappedRect,
          iconName: annotation.iconName,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfInkAnnotation():
        return PdfInkAnnotation(
          index: annotation.index,
          name: annotation.name,
          strokes: [
            for (final stroke in annotation.strokes) [for (final pt in stroke) mapPt(pt.x, pt.y)],
          ],
          rect: mappedRect,
          borderWidth: annotation.borderWidth,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfTextMarkupAnnotation():
        return PdfTextMarkupAnnotation(
          index: annotation.index,
          name: annotation.name,
          markupType: annotation.markupType,
          rects: [
            for (final qr in annotation.rects)
              () {
                final q1 = mapPt(qr.left, qr.top);
                final q2 = mapPt(qr.right, qr.bottom);
                return PdfRect(math.min(q1.x, q2.x), math.max(q1.y, q2.y), math.max(q1.x, q2.x), math.min(q1.y, q2.y));
              }(),
          ],
          rect: mappedRect,
          color: annotation.color,
          flags: annotation.flags,
          title: annotation.title,
          content: annotation.content,
          subject: annotation.subject,
          modificationDate: annotation.modificationDate,
          creationDate: annotation.creationDate,
        );
      case PdfUnknownAnnotation():
        return annotation;
    }
  }

  static bool _hitTestAnnotation(PdfAnnotation a, PdfPoint pt, {required double tolerance, required bool isSelected}) {
    final r = a.rect;
    if (r == null) return false;
    final nr = _normalizeRect(r);
    final inExpanded =
        pt.x >= nr.left - tolerance &&
        pt.x <= nr.right + tolerance &&
        pt.y >= nr.bottom - tolerance &&
        pt.y <= nr.top + tolerance;
    if (!inExpanded) return false;
    if (isSelected) return true;

    switch (a) {
      case PdfShapeAnnotation():
        if (a.interiorColor != null) return true;
        final tol = math.max(tolerance, a.borderWidth / 2 + 3);
        if (a.shapeType == PdfShapeAnnotationType.square) {
          final nearLeft = (pt.x - nr.left).abs() <= tol;
          final nearRight = (pt.x - nr.right).abs() <= tol;
          final nearBottom = (pt.y - nr.bottom).abs() <= tol;
          final nearTop = (pt.y - nr.top).abs() <= tol;
          return nearLeft || nearRight || nearBottom || nearTop;
        } else {
          final cx = (nr.left + nr.right) / 2;
          final cy = (nr.bottom + nr.top) / 2;
          final rx = math.max(1.0, (nr.right - nr.left) / 2);
          final ry = math.max(1.0, (nr.top - nr.bottom) / 2);
          final dx = (pt.x - cx) / rx;
          final dy = (pt.y - cy) / ry;
          final d = math.sqrt(dx * dx + dy * dy);
          final normTol = tol / math.min(rx, ry);
          return (d - 1.0).abs() <= normTol;
        }
      case PdfInkAnnotation():
        final tol = math.max(tolerance, a.borderWidth / 2 + 4);
        for (final stroke in a.strokes) {
          if (stroke.length == 1) {
            if (_dist(pt, stroke.first) <= tol) return true;
          }
          for (var i = 0; i + 1 < stroke.length; i++) {
            if (_distToSegment(pt, stroke[i], stroke[i + 1]) <= tol) return true;
          }
        }
        return false;
      case PdfTextMarkupAnnotation():
        for (final qr in a.rects) {
          final nq = _normalizeRect(qr);
          if (pt.x >= nq.left - tolerance &&
              pt.x <= nq.right + tolerance &&
              pt.y >= nq.bottom - tolerance &&
              pt.y <= nq.top + tolerance) {
            return true;
          }
        }
        return false;
      case PdfFreeTextAnnotation():
      case PdfTextAnnotation():
        return true;
      case PdfUnknownAnnotation():
        return false;
    }
  }

  static bool _intersectsMarquee(PdfAnnotation a, PdfRect m, {required double tolerance}) {
    final r = a.rect;
    if (r == null) return false;
    final nr = _normalizeRect(r);
    if (!_rectsOverlap(m, nr, pad: tolerance)) return false;

    switch (a) {
      case PdfShapeAnnotation():
        if (a.interiorColor != null) return true;
        final tol = math.max(tolerance, a.borderWidth / 2 + 2);
        // Hollow rectangle/ellipse: check if marquee intersects any edge (not completely inside hollow center).
        final inner = PdfRect(nr.left + tol, nr.top - tol, nr.right - tol, nr.bottom + tol);
        final strictlyInside =
            inner.left < inner.right &&
            inner.bottom < inner.top &&
            m.left > inner.left &&
            m.right < inner.right &&
            m.bottom > inner.bottom &&
            m.top < inner.top;
        return !strictlyInside;
      case PdfInkAnnotation():
        final expanded = PdfRect(m.left - tolerance, m.top + tolerance, m.right + tolerance, m.bottom - tolerance);
        for (final stroke in a.strokes) {
          for (final pt in stroke) {
            if (pt.x >= expanded.left && pt.x <= expanded.right && pt.y >= expanded.bottom && pt.y <= expanded.top) {
              return true;
            }
          }
        }
        return false;
      default:
        return true;
    }
  }

  static PdfRect _normalizeRect(PdfRect r) => PdfRect(
    math.min(r.left, r.right),
    math.max(r.bottom, r.top),
    math.max(r.left, r.right),
    math.min(r.bottom, r.top),
  );

  static bool _rectsOverlap(PdfRect a, PdfRect b, {double pad = 0}) =>
      a.left <= b.right + pad && a.right >= b.left - pad && a.bottom <= b.top + pad && a.top >= b.bottom - pad;

  static double _dist(PdfPoint a, PdfPoint b) => math.sqrt(math.pow(a.x - b.x, 2) + math.pow(a.y - b.y, 2));

  static double _distToSegment(PdfPoint p, PdfPoint a, PdfPoint b) {
    final dx = b.x - a.x;
    final dy = b.y - a.y;
    final lenSq = dx * dx + dy * dy;
    if (lenSq < 1e-6) return _dist(p, a);
    final t = (((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq).clamp(0.0, 1.0);
    return _dist(p, PdfPoint(a.x + t * dx, a.y + t * dy));
  }
}
