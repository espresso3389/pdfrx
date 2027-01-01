import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'annotation_editor_controller.dart';

/// Page-level interactive vector annotation overlay mounted inside `PdfViewerParams.pageOverlaysBuilder`.
///
/// - When [AnnotationEditorController.interactiveRenderingActive] is true, this overlay paints
///   all annotations on the page in point-space (while `PdfViewer` uses `PdfAnnotationRenderingMode.none`),
///   enabling 60fps body drag, 8-handle resize, marquee selection, snapping guides, live HSV preview,
///   and localized inline FreeText / Rectangle editing with zero double-rendering.
/// - When the annotation toolbar is closed, this overlay stays completely pass-through except for
///   read-only Sticky Note hit targets wrapped in `PdfOverlayInteractionRegion`.
class AnnotationPageOverlay extends StatefulWidget {
  const AnnotationPageOverlay({
    super.key,
    required this.page,
    required this.pageRect,
    required this.controller,
    required this.onEditNoteDialog,
  });

  final PdfPage page;
  final Rect pageRect;
  final AnnotationEditorController controller;
  final Future<void> Function(int pageNumber, int objectId) onEditNoteDialog;

  @override
  State<AnnotationPageOverlay> createState() => _AnnotationPageOverlayState();
}

enum _DragKind { none, moveSelection, duplicateSelection, resizeHandle, marquee, drawShape, drawInk }

class _AnnotationPageOverlayState extends State<AnnotationPageOverlay> {
  _DragKind _dragKind = _DragKind.none;
  ResizeHandle? _activeHandle;
  PdfPoint? _dragStartPdf;
  PdfPoint? _dragCurrentPdf;
  Map<int, PdfAnnotation> _dragInitialAnnotations = const {};
  PdfRect? _dragInitialSelectionBounds;
  bool _dragRawMoved = false;
  ({double dx, double dy}) _duplicateDelta = (dx: 0.0, dy: 0.0);
  List<PdfAnnotation> _duplicatePreviews = const [];
  int? _pendingModDeselectId;
  int? _pendingSingleSelectId;
  Set<int> _marqueeBaseSelection = const {};
  final List<PdfPoint> _activeInkStroke = [];
  MouseCursor _cursor = SystemMouseCursors.basic;

  // Inline editor state
  TextEditingController? _inlineTextController;
  FocusNode? _inlineFocusNode;
  int? _inlineObjectId;
  DateTime? _inlineOpenedAt;
  bool _committingInline = false;

  // Manual double-tap tracking (avoids Flutter DoubleTap vs Tap arena fighting).
  DateTime? _lastTapTime;
  int? _lastTapObjectId;

  double get _scaleX => widget.page.width > 0 ? widget.pageRect.width / widget.page.width : 1.0;
  double get _scaleY => widget.page.height > 0 ? widget.pageRect.height / widget.page.height : 1.0;
  double get _pageScale => (_scaleX + _scaleY) / 2;
  ({double width, double height}) get _pdfPageSize => AnnotationEditorController.pdfPageSize(widget.page);

  PdfPoint _localToPdf(Offset local) => local.toPdfPoint(page: widget.page, scaledPageSize: widget.pageRect.size);

  Offset _pdfToLocalPoint(PdfPoint pt) => pt.toOffset(page: widget.page, scaledPageSize: widget.pageRect.size);

  Rect _pdfToLocalRect(PdfRect r) {
    final normalized = PdfRect(
      math.min(r.left, r.right),
      math.max(r.bottom, r.top),
      math.max(r.left, r.right),
      math.min(r.bottom, r.top),
    );
    return normalized.toRect(page: widget.page, scaledPageSize: widget.pageRect.size);
  }

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    unawaited(widget.controller.ensurePageLoaded(widget.page.pageNumber));
  }

  @override
  void didUpdateWidget(covariant AnnotationPageOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.page.pageNumber != widget.page.pageNumber || (!oldWidget.page.isLoaded && widget.page.isLoaded)) {
      unawaited(widget.controller.ensurePageLoaded(widget.page.pageNumber));
    }
    _syncInlineEditor();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _disposeInlineEditor();
    super.dispose();
  }

  void _onControllerChanged() {
    _syncInlineEditor();
    if (mounted) setState(() {});
  }

  void _syncInlineEditor() {
    final editing = widget.controller.inlineEditing;
    final activeForPage = editing != null && editing.pageNumber == widget.page.pageNumber ? editing.objectId : null;
    if (activeForPage == _inlineObjectId) return;
    _disposeInlineEditor();
    _inlineObjectId = activeForPage;
    if (activeForPage != null) {
      final item = widget.controller.findByObjectId(widget.page.pageNumber, activeForPage);
      final baseText = item?.annotation is PdfFreeTextAnnotation ? (item!.annotation.content ?? '') : '';
      final seeded = editing?.initialText ?? baseText;
      _inlineTextController = TextEditingController(text: seeded)
        ..selection = TextSelection.collapsed(offset: seeded.length);
      _inlineFocusNode = FocusNode();
      _inlineOpenedAt = DateTime.now();
      _committingInline = false;
      widget.controller.registerInlineTextReader(() => _inlineTextController?.text ?? '');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _inlineFocusNode != null) {
          _inlineFocusNode!.requestFocus();
        }
      });
    }
  }

  void _commitInlineOnce() {
    if (_committingInline || _inlineTextController == null) return;
    _committingInline = true;
    final text = _inlineTextController!.text;
    unawaited(
      widget.controller.commitInlineEdit(text).whenComplete(() {
        _committingInline = false;
      }),
    );
  }

  void _disposeInlineEditor() {
    if (_inlineObjectId != null) {
      widget.controller.registerInlineTextReader(null);
    }
    _inlineTextController?.dispose();
    _inlineTextController = null;
    _inlineFocusNode?.dispose();
    _inlineFocusNode = null;
    _inlineObjectId = null;
  }

  bool get _isModifierPressed => HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;

  ResizeHandle? _hitTestResizeHandle(Offset local) {
    final ctrl = widget.controller;
    if (ctrl.selectionPageNumber != widget.page.pageNumber ||
        ctrl.selectedObjectIds.isEmpty ||
        ctrl.inlineEditing != null) {
      return null;
    }
    final bounds = ctrl.selectedBounds;
    if (bounds == null) return null;
    for (final handle in ResizeHandle.values) {
      final localPos = _pdfToLocalPoint(AnnotationEditorController.handlePoint(bounds, handle));
      if ((localPos - local).distance <= 10.0) return handle;
    }
    return null;
  }

  MouseCursor _cursorForHandle(ResizeHandle handle) {
    final rotatedOdd = (widget.page.rotation.index & 1) == 1;
    return switch (handle) {
      ResizeHandle.topLeft || ResizeHandle.bottomRight =>
        rotatedOdd ? SystemMouseCursors.resizeUpRightDownLeft : SystemMouseCursors.resizeUpLeftDownRight,
      ResizeHandle.topRight || ResizeHandle.bottomLeft =>
        rotatedOdd ? SystemMouseCursors.resizeUpLeftDownRight : SystemMouseCursors.resizeUpRightDownLeft,
      ResizeHandle.topCenter ||
      ResizeHandle.bottomCenter => rotatedOdd ? SystemMouseCursors.resizeLeftRight : SystemMouseCursors.resizeUpDown,
      ResizeHandle.middleLeft ||
      ResizeHandle.middleRight => rotatedOdd ? SystemMouseCursors.resizeUpDown : SystemMouseCursors.resizeLeftRight,
    };
  }

  void _onHover(PointerHoverEvent event) {
    final ctrl = widget.controller;
    final tool = ctrl.effectiveTool;
    MouseCursor next;
    if (ctrl.isDrawingTool) {
      next = tool == AnnotationTool.freeText ? SystemMouseCursors.text : SystemMouseCursors.precise;
    } else if (tool == AnnotationTool.objectSelect) {
      final handle = _hitTestResizeHandle(event.localPosition);
      if (handle != null) {
        next = _cursorForHandle(handle);
      } else {
        final hit = ctrl.hitTest(widget.page.pageNumber, _localToPdf(event.localPosition), tolerance: 6.0 / _pageScale);
        next = hit != null ? SystemMouseCursors.move : SystemMouseCursors.basic;
      }
    } else {
      next = SystemMouseCursors.basic;
    }
    if (next != _cursor) setState(() => _cursor = next);
  }

  void _onTapDown(TapDownDetails details) {
    final ctrl = widget.controller;
    if (ctrl.isCommittingInline) return;
    if (ctrl.inlineEditing != null) {
      final openedAt = _inlineOpenedAt;
      if (openedAt == null || DateTime.now().difference(openedAt).inMilliseconds >= 150) {
        _commitInlineOnce();
      }
      return;
    }
    final tool = ctrl.effectiveTool;
    if (tool != AnnotationTool.objectSelect) return;

    final pt = _localToPdf(details.localPosition);
    final hit = ctrl.hitTest(widget.page.pageNumber, pt, tolerance: 6.0 / _pageScale);
    final now = DateTime.now();
    final isDoubleTap =
        hit != null &&
        hit == _lastTapObjectId &&
        _lastTapTime != null &&
        now.difference(_lastTapTime!).inMilliseconds <= 400;
    _lastTapTime = now;
    _lastTapObjectId = hit;

    if (isDoubleTap && !_isModifierPressed) {
      _lastTapTime = null;
      _lastTapObjectId = null;
      _pendingModDeselectId = null;
      _pendingSingleSelectId = null;
      final item = ctrl.findByObjectId(widget.page.pageNumber, hit);
      final a = item?.annotation;
      if (a is PdfFreeTextAnnotation || (a is PdfShapeAnnotation && a.shapeType == PdfShapeAnnotationType.square)) {
        ctrl.beginInlineEdit(widget.page.pageNumber, hit);
        return;
      } else if (a is PdfTextAnnotation) {
        ctrl.selectSingle(widget.page.pageNumber, hit);
        unawaited(widget.onEditNoteDialog(widget.page.pageNumber, hit));
        return;
      }
    }

    _pendingModDeselectId = null;
    _pendingSingleSelectId = null;
    if (hit != null) {
      final alreadySelected =
          ctrl.selectionPageNumber == widget.page.pageNumber && ctrl.selectedObjectIds.contains(hit);
      if (_isModifierPressed) {
        if (alreadySelected) {
          // Defer deselection until tap-up so Ctrl/Cmd+dragging an already-selected object duplicates it.
          _pendingModDeselectId = hit;
        } else {
          ctrl.toggleSelection(widget.page.pageNumber, hit);
        }
      } else if (alreadySelected && ctrl.selectedObjectIds.length > 1) {
        // Retain multi-selection on pointer-down so dragging moves the whole group;
        // collapse to single selection on tap-up if no drag occurs.
        _pendingSingleSelectId = hit;
      } else {
        ctrl.selectSingle(widget.page.pageNumber, hit);
      }
    } else if (!_isModifierPressed) {
      ctrl.clearSelection();
    }
  }

  /// Handles single-click placement for FreeText and Sticky Note tools.
  /// Using `onTapUp` (instead of `onTapDown`) ensures dragging to draw a FreeText box
  /// does not prematurely create an empty FreeText on pointer-down.
  void _onTapUp(TapUpDetails details) {
    final ctrl = widget.controller;
    if (_pendingModDeselectId != null) {
      final id = _pendingModDeselectId!;
      _pendingModDeselectId = null;
      _pendingSingleSelectId = null;
      ctrl.toggleSelection(widget.page.pageNumber, id);
      return;
    }
    if (_pendingSingleSelectId != null) {
      final id = _pendingSingleSelectId!;
      _pendingSingleSelectId = null;
      ctrl.selectSingle(widget.page.pageNumber, id);
      return;
    }
    if (ctrl.inlineEditing != null) return;
    final tool = ctrl.effectiveTool;
    final pt = _localToPdf(details.localPosition);
    final pdfSize = _pdfPageSize;

    if (tool == AnnotationTool.freeText) {
      const w = 180.0;
      const h = 44.0;
      final rect = PdfRect(
        pt.x.clamp(0.0, math.max(0.0, pdfSize.width - w)),
        pt.y.clamp(h, pdfSize.height),
        (pt.x + w).clamp(w, pdfSize.width),
        (pt.y - h).clamp(0.0, math.max(0.0, pdfSize.height - h)),
      );
      unawaited(() async {
        final id = await ctrl.addAnnotation(
          widget.page.pageNumber,
          PdfFreeTextAnnotation(
            rect: rect,
            content: '',
            fontSize: ctrl.fontSize,
            textColor: ctrl.effectiveTextColor,
            color: ctrl.effectiveStrokeColor,
            interiorColor: ctrl.effectiveFillColor,
            borderWidth: ctrl.borderWidth,
            textAlign: ctrl.textAlign,
            textVerticalAlign: ctrl.textVerticalAlign,
          ),
        );
        if (id != null && mounted) {
          ctrl.setTool(AnnotationTool.objectSelect);
          ctrl.beginInlineEdit(widget.page.pageNumber, id);
        }
      }());
      return;
    }

    if (tool == AnnotationTool.note) {
      const size = 24.0;
      final rect = PdfRect(
        (pt.x - size / 2).clamp(0.0, math.max(0.0, pdfSize.width - size)),
        (pt.y + size / 2).clamp(size, pdfSize.height),
        (pt.x + size / 2).clamp(size, pdfSize.width),
        (pt.y - size / 2).clamp(0.0, math.max(0.0, pdfSize.height - size)),
      );
      unawaited(() async {
        final id = await ctrl.addAnnotation(
          widget.page.pageNumber,
          PdfTextAnnotation(rect: rect, color: ctrl.effectiveStrokeColor, content: ''),
        );
        if (id != null && mounted) {
          ctrl.selectSingle(widget.page.pageNumber, id);
          ctrl.setTool(AnnotationTool.objectSelect);
          await widget.onEditNoteDialog(widget.page.pageNumber, id);
        }
      }());
    }
  }

  void _onPanStart(DragStartDetails details) {
    final ctrl = widget.controller;
    if (ctrl.inlineEditing != null) {
      final openedAt = _inlineOpenedAt;
      if (openedAt != null && DateTime.now().difference(openedAt).inMilliseconds < 250) {
        return;
      }
      _commitInlineOnce();
      return;
    }
    final tool = ctrl.effectiveTool;
    final pt = _localToPdf(details.localPosition);
    _dragStartPdf = pt;
    _dragCurrentPdf = pt;

    if (tool == AnnotationTool.ink) {
      _dragKind = _DragKind.drawInk;
      _activeInkStroke
        ..clear()
        ..add(pt);
      setState(() {});
      return;
    }

    if (tool == AnnotationTool.rectangle || tool == AnnotationTool.ellipse || tool == AnnotationTool.freeText) {
      _dragKind = _DragKind.drawShape;
      setState(() {});
      return;
    }

    if (tool == AnnotationTool.objectSelect) {
      _pendingSingleSelectId = null;
      final handle = _hitTestResizeHandle(details.localPosition);
      if (handle != null && ctrl.selectedObjectIds.isNotEmpty) {
        _pendingModDeselectId = null;
        _dragKind = _DragKind.resizeHandle;
        _activeHandle = handle;
        _dragRawMoved = false;
        _dragInitialAnnotations = {for (final item in ctrl.selectedAnnotations) item.objectId: item.annotation};
        _dragInitialSelectionBounds = ctrl.selectedBounds;
        _cursor = _cursorForHandle(handle);
        setState(() {});
        return;
      }

      final hit = ctrl.hitTest(widget.page.pageNumber, pt, tolerance: 6.0 / _pageScale);
      if (hit != null) {
        _pendingModDeselectId = null;
        final isDuplicate = _isModifierPressed;
        if (ctrl.selectionPageNumber != widget.page.pageNumber || !ctrl.selectedObjectIds.contains(hit)) {
          ctrl.selectSingle(widget.page.pageNumber, hit);
        }
        _dragKind = isDuplicate ? _DragKind.duplicateSelection : _DragKind.moveSelection;
        _dragRawMoved = false;
        _duplicateDelta = (dx: 0.0, dy: 0.0);
        _duplicatePreviews = const [];
        _dragInitialAnnotations = {for (final item in ctrl.selectedAnnotations) item.objectId: item.annotation};
        _dragInitialSelectionBounds = ctrl.selectedBounds;
        _cursor = isDuplicate ? SystemMouseCursors.copy : SystemMouseCursors.grabbing;
        setState(() {});
        return;
      }

      // Empty page drag -> continuous marquee selection.
      _dragKind = _DragKind.marquee;
      _marqueeBaseSelection = _isModifierPressed && ctrl.selectionPageNumber == widget.page.pageNumber
          ? Set<int>.of(ctrl.selectedObjectIds)
          : <int>{};
      if (!_isModifierPressed) ctrl.clearSelection();
      setState(() {});
    }
  }

  void _onPanUpdate(DragUpdateDetails details) {
    final ctrl = widget.controller;
    final pt = _localToPdf(details.localPosition);
    _dragCurrentPdf = pt;
    final start = _dragStartPdf;
    if (start == null) return;

    switch (_dragKind) {
      case _DragKind.none:
        return;

      case _DragKind.drawInk:
        if (_activeInkStroke.isEmpty ||
            math.sqrt(math.pow(pt.x - _activeInkStroke.last.x, 2) + math.pow(pt.y - _activeInkStroke.last.y, 2)) >=
                1.5 / _pageScale) {
          _activeInkStroke.add(pt);
          setState(() {});
        }

      case _DragKind.drawShape:
        final snapped = ctrl.snapAnnotationPoint(
          widget.page.pageNumber,
          pt,
          excludeObjectIds: const {},
          threshold: 6.0 / _pageScale,
        );
        _dragCurrentPdf = snapped.point;
        final guides = <SnapGuide>[
          if (snapped.guideX != null) SnapGuide.vertical(snapped.guideX!),
          if (snapped.guideY != null) SnapGuide.horizontal(snapped.guideY!),
        ];
        ctrl.setLiveGeometryPreview(widget.page.pageNumber, const {}, guides: guides);
        setState(() {});

      case _DragKind.moveSelection:
        final baseBounds = _dragInitialSelectionBounds;
        if (baseBounds == null) return;
        final rawDx = pt.x - start.x;
        final rawDy = pt.y - start.y;
        if ((rawDx * _scaleX).abs() >= 0.5 || (rawDy * _scaleY).abs() >= 0.5) {
          _dragRawMoved = true;
        }
        final snapped = ctrl.snapAnnotationTranslation(
          widget.page.pageNumber,
          baseBounds,
          rawDx,
          rawDy,
          excludeObjectIds: _dragInitialAnnotations.keys.toSet(),
          threshold: 6.0 / _pageScale,
        );
        final pdfSize = _pdfPageSize;
        final constrained = AnnotationEditorController.constrainAnnotationTranslation(
          baseBounds,
          snapped.dx,
          snapped.dy,
          pageWidth: pdfSize.width,
          pageHeight: pdfSize.height,
        );
        final guides = <SnapGuide>[
          if (snapped.guideX != null && constrained.dx == snapped.dx) SnapGuide.vertical(snapped.guideX!),
          if (snapped.guideY != null && constrained.dy == snapped.dy) SnapGuide.horizontal(snapped.guideY!),
        ];
        final overrides = <int, PdfAnnotation>{};
        for (final entry in _dragInitialAnnotations.entries) {
          overrides[entry.key] = AnnotationEditorController.translateAnnotationUnclamped(
            entry.value,
            constrained.dx,
            constrained.dy,
          );
        }
        ctrl.setLiveGeometryPreview(widget.page.pageNumber, overrides, guides: guides);

      case _DragKind.duplicateSelection:
        final baseBounds = _dragInitialSelectionBounds;
        if (baseBounds == null) return;
        var rawDx = pt.x - start.x;
        var rawDy = pt.y - start.y;
        if ((rawDx * _scaleX).abs() >= 0.5 || (rawDy * _scaleY).abs() >= 0.5) {
          _dragRawMoved = true;
        }
        if (HardwareKeyboard.instance.isShiftPressed) {
          if ((rawDx * _scaleX).abs() >= (rawDy * _scaleY).abs()) {
            rawDy = 0.0;
          } else {
            rawDx = 0.0;
          }
        }
        final snapped = ctrl.snapAnnotationTranslation(
          widget.page.pageNumber,
          baseBounds,
          rawDx,
          rawDy,
          excludeObjectIds: const {},
          threshold: 6.0 / _pageScale,
        );
        final pdfSize = _pdfPageSize;
        final constrained = AnnotationEditorController.constrainAnnotationTranslation(
          baseBounds,
          snapped.dx,
          snapped.dy,
          pageWidth: pdfSize.width,
          pageHeight: pdfSize.height,
        );
        final guides = <SnapGuide>[
          if (snapped.guideX != null && constrained.dx == snapped.dx) SnapGuide.vertical(snapped.guideX!),
          if (snapped.guideY != null && constrained.dy == snapped.dy) SnapGuide.horizontal(snapped.guideY!),
        ];
        _duplicateDelta = constrained;
        _duplicatePreviews = [
          for (final base in _dragInitialAnnotations.values)
            AnnotationEditorController.translateAnnotationUnclamped(base, constrained.dx, constrained.dy),
        ];
        ctrl.setLiveGeometryPreview(widget.page.pageNumber, const {}, guides: guides);
        setState(() {});

      case _DragKind.resizeHandle:
        final handle = _activeHandle;
        final baseBounds = _dragInitialSelectionBounds;
        if (handle == null || baseBounds == null || _dragInitialAnnotations.isEmpty) return;
        final rawDx = pt.x - start.x;
        final rawDy = pt.y - start.y;
        if ((rawDx * _scaleX).abs() >= 0.5 || (rawDy * _scaleY).abs() >= 0.5) {
          _dragRawMoved = true;
        }
        final axes = AnnotationEditorController.handleMovableAxes(handle);
        final snapped = ctrl.snapAnnotationPoint(
          widget.page.pageNumber,
          pt,
          excludeObjectIds: _dragInitialAnnotations.keys.toSet(),
          threshold: 6.0 / _pageScale,
          snapX: axes.x,
          snapY: axes.y,
        );
        final newBox = AnnotationEditorController.resizeBoxByHandle(
          baseBounds,
          handle,
          snapped.point,
          preserveAspectRatio: HardwareKeyboard.instance.isShiftPressed,
        );
        final displayHandle = AnnotationEditorController.handlePoint(newBox, handle);
        final guides = <SnapGuide>[
          if (snapped.guideX != null && (displayHandle.x - snapped.guideX!).abs() * _scaleX < 0.5)
            SnapGuide.vertical(snapped.guideX!),
          if (snapped.guideY != null && (displayHandle.y - snapped.guideY!).abs() * _scaleY < 0.5)
            SnapGuide.horizontal(snapped.guideY!),
        ];
        final overrides = <int, PdfAnnotation>{};
        for (final entry in _dragInitialAnnotations.entries) {
          overrides[entry.key] = AnnotationEditorController.scaleAnnotation(entry.value, baseBounds, newBox);
        }
        ctrl.setLiveGeometryPreview(widget.page.pageNumber, overrides, guides: guides);

      case _DragKind.marquee:
        final marquee = PdfRect(
          math.min(start.x, pt.x),
          math.max(start.y, pt.y),
          math.max(start.x, pt.x),
          math.min(start.y, pt.y),
        );
        final hits = ctrl.hitTestMarquee(widget.page.pageNumber, marquee, tolerance: 4.0 / _pageScale);
        ctrl.setSelection(widget.page.pageNumber, {..._marqueeBaseSelection, ...hits});
        setState(() {});
    }
  }

  void _onPanCancel() {
    if (_dragKind == _DragKind.none) return;
    _dragKind = _DragKind.none;
    _activeHandle = null;
    _dragStartPdf = null;
    _dragCurrentPdf = null;
    _dragInitialAnnotations = const {};
    _dragInitialSelectionBounds = null;
    _dragRawMoved = false;
    _duplicateDelta = (dx: 0.0, dy: 0.0);
    _duplicatePreviews = const [];
    _pendingModDeselectId = null;
    _pendingSingleSelectId = null;
    _activeInkStroke.clear();
    _cursor = SystemMouseCursors.basic;
    widget.controller.cancelLivePreview();
    setState(() {});
  }

  void _onPanEnd(DragEndDetails details) {
    final ctrl = widget.controller;
    final kind = _dragKind;
    final start = _dragStartPdf;
    final end = _dragCurrentPdf;
    final rawMoved = _dragRawMoved;
    final dupSources = kind == _DragKind.duplicateSelection
        ? List<PdfAnnotation>.of(_dragInitialAnnotations.values)
        : const <PdfAnnotation>[];
    final dupDelta = _duplicateDelta;
    _dragKind = _DragKind.none;
    _activeHandle = null;
    _dragStartPdf = null;
    _dragCurrentPdf = null;
    _dragInitialAnnotations = const {};
    _dragInitialSelectionBounds = null;
    _dragRawMoved = false;
    _pendingModDeselectId = null;
    _pendingSingleSelectId = null;
    _cursor = SystemMouseCursors.basic;
    ctrl.clearSnapGuides();

    switch (kind) {
      case _DragKind.none:
      case _DragKind.marquee:
        setState(() {});
        return;

      case _DragKind.moveSelection:
      case _DragKind.resizeHandle:
        if (!rawMoved) {
          ctrl.cancelLivePreview();
        } else {
          unawaited(ctrl.commitLivePreview());
        }
        setState(() {});
        return;

      case _DragKind.duplicateSelection:
        if (!rawMoved || dupSources.isEmpty) {
          _duplicatePreviews = const [];
          setState(() {});
          return;
        }
        // Keep ghost previews visible until duplicateObjects finishes so there is no gap.
        final previewsSnapshot = _duplicatePreviews;
        unawaited(
          ctrl.duplicateObjects(widget.page.pageNumber, dupSources, dupDelta.dx, dupDelta.dy).whenComplete(() {
            if (mounted && identical(_duplicatePreviews, previewsSnapshot)) {
              setState(() => _duplicatePreviews = const []);
            }
          }),
        );
        return;

      case _DragKind.drawInk:
        final points = List<PdfPoint>.of(_activeInkStroke);
        _activeInkStroke.clear();
        setState(() {});
        if (points.length >= 2) {
          unawaited(
            ctrl.addAnnotation(
              widget.page.pageNumber,
              PdfInkAnnotation(strokes: [points], borderWidth: ctrl.borderWidth, color: ctrl.effectiveStrokeColor),
            ),
          );
        }
        return;

      case _DragKind.drawShape:
        setState(() {});
        if (start == null || end == null) return;
        final pdfSize = _pdfPageSize;
        var rect = PdfRect(
          math.min(start.x, end.x).clamp(0.0, pdfSize.width),
          math.max(start.y, end.y).clamp(0.0, pdfSize.height),
          math.max(start.x, end.x).clamp(0.0, pdfSize.width),
          math.min(start.y, end.y).clamp(0.0, pdfSize.height),
        );
        final tool = ctrl.effectiveTool;
        if (tool == AnnotationTool.freeText && (rect.width.abs() < 12 || rect.height.abs() < 12)) {
          // Click-to-place FreeText with comfortable default box.
          const w = 180.0;
          const h = 44.0;
          rect = PdfRect(
            start.x.clamp(0.0, math.max(0.0, pdfSize.width - w)),
            start.y.clamp(h, pdfSize.height),
            (start.x + w).clamp(w, pdfSize.width),
            (start.y - h).clamp(0.0, math.max(0.0, pdfSize.height - h)),
          );
        } else if (rect.width.abs() < 4 || rect.height.abs() < 4) {
          return;
        }

        if (tool == AnnotationTool.rectangle || tool == AnnotationTool.ellipse) {
          unawaited(() async {
            final id = await ctrl.addAnnotation(
              widget.page.pageNumber,
              PdfShapeAnnotation(
                shapeType: tool == AnnotationTool.rectangle
                    ? PdfShapeAnnotationType.square
                    : PdfShapeAnnotationType.circle,
                rect: rect,
                borderWidth: ctrl.borderWidth,
                color: ctrl.effectiveStrokeColor,
                interiorColor: ctrl.effectiveFillColor,
              ),
            );
            if (id != null && mounted) {
              ctrl.selectSingle(widget.page.pageNumber, id);
              ctrl.setTool(AnnotationTool.objectSelect);
            }
          }());
        } else if (tool == AnnotationTool.freeText) {
          unawaited(() async {
            final id = await ctrl.addAnnotation(
              widget.page.pageNumber,
              PdfFreeTextAnnotation(
                rect: rect,
                content: '',
                fontSize: ctrl.fontSize,
                textColor: ctrl.effectiveTextColor,
                color: ctrl.effectiveStrokeColor,
                interiorColor: ctrl.effectiveFillColor,
                borderWidth: ctrl.borderWidth,
                textAlign: ctrl.textAlign,
                textVerticalAlign: ctrl.textVerticalAlign,
              ),
            );
            if (id != null && mounted) {
              ctrl.setTool(AnnotationTool.objectSelect);
              ctrl.beginInlineEdit(widget.page.pageNumber, id);
            }
          }());
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final items = ctrl.annotationsForPage(widget.page.pageNumber);

    // Normal viewing mode: PDFium renders real annotations; only expose Note click targets.
    if (!ctrl.interactiveRenderingActive) {
      final notes = [
        for (final item in items)
          if (item.annotation is PdfTextAnnotation) item,
      ];
      if (notes.isEmpty) return const SizedBox.shrink();
      return Stack(
        children: [
          for (final item in notes)
            Positioned.fromRect(
              rect: _pdfToLocalRect(item.annotation.rect!).inflate(4),
              child: PdfOverlayInteractionRegion(
                onTap: (_) {
                  ctrl.toggleNotePopup(widget.page.pageNumber, item.objectId);
                  return true;
                },
                child: const MouseRegion(cursor: SystemMouseCursors.click, child: SizedBox.expand()),
              ),
            ),
        ],
      );
    }

    final isTextSelect = ctrl.effectiveTool == AnnotationTool.textSelect;
    final selectedIds = ctrl.selectionPageNumber == widget.page.pageNumber ? ctrl.selectedObjectIds : const <int>{};
    final editingObjectId = ctrl.inlineEditing?.pageNumber == widget.page.pageNumber
        ? ctrl.inlineEditing!.objectId
        : null;

    final vectorLayer = CustomPaint(
      size: widget.pageRect.size,
      painter: _VectorAnnotationsPainter(
        page: widget.page,
        pageSize: widget.pageRect.size,
        items: items,
        duplicatePreviews: _duplicatePreviews,
        selectedIds: selectedIds,
        inlineEditingObjectId: editingObjectId,
        snapGuides: ctrl.snapGuidesForPage(widget.page.pageNumber),
        marqueeRect: _dragKind == _DragKind.marquee && _dragStartPdf != null && _dragCurrentPdf != null
            ? _pdfToLocalRect(
                PdfRect(
                  math.min(_dragStartPdf!.x, _dragCurrentPdf!.x),
                  math.max(_dragStartPdf!.y, _dragCurrentPdf!.y),
                  math.max(_dragStartPdf!.x, _dragCurrentPdf!.x),
                  math.min(_dragStartPdf!.y, _dragCurrentPdf!.y),
                ),
              )
            : null,
        drawShapeRect: _dragKind == _DragKind.drawShape && _dragStartPdf != null && _dragCurrentPdf != null
            ? _pdfToLocalRect(
                PdfRect(
                  math.min(_dragStartPdf!.x, _dragCurrentPdf!.x),
                  math.max(_dragStartPdf!.y, _dragCurrentPdf!.y),
                  math.max(_dragStartPdf!.x, _dragCurrentPdf!.x),
                  math.min(_dragStartPdf!.y, _dragCurrentPdf!.y),
                ),
              )
            : null,
        drawTool: ctrl.effectiveTool,
        activeInkPoints: [for (final pt in _activeInkStroke) _pdfToLocalPoint(pt)],
        previewStrokeColor: Color(ctrl.effectiveStrokeColor),
        previewFillColor: ctrl.effectiveFillColor != null ? Color(ctrl.effectiveFillColor!) : null,
        previewStrokeWidth: math.max(1.0, ctrl.borderWidth * _pageScale),
      ),
    );

    Widget? inlineEditorWidget;
    if (editingObjectId != null && _inlineTextController != null && _inlineFocusNode != null) {
      final editingItem = ctrl.findByObjectId(widget.page.pageNumber, editingObjectId);
      if (editingItem?.annotation.rect != null) {
        final a = editingItem!.annotation;
        final localRect = _pdfToLocalRect(a.rect!);
        final ft = a is PdfFreeTextAnnotation ? a : null;
        final sq = a is PdfShapeAnnotation ? a : null;
        final fillInt = ft?.interiorColor ?? sq?.interiorColor;
        final strokeInt = a.color;
        final borderW = (ft?.borderWidth ?? sq?.borderWidth ?? 0.0) * _pageScale;
        final textCol = Color(ft?.textColor ?? ctrl.effectiveTextColor);
        final fSize = (ft?.fontSize ?? ctrl.fontSize) * _pageScale;
        final hAlign = switch (ft?.textAlign ?? ctrl.textAlign) {
          PdfTextAlignment.center => TextAlign.center,
          PdfTextAlignment.right => TextAlign.right,
          PdfTextAlignment.left => TextAlign.left,
        };
        final vAlign = switch (ft?.textVerticalAlign ?? ctrl.textVerticalAlign) {
          PdfTextVerticalAlignment.middle => Alignment.center,
          PdfTextVerticalAlignment.bottom => Alignment.bottomCenter,
          PdfTextVerticalAlignment.top => Alignment.topCenter,
        };

        inlineEditorWidget = Positioned.fromRect(
          rect: localRect,
          child: Focus(
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
                ctrl.cancelInlineEdit();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Container(
              decoration: BoxDecoration(
                color: fillInt != null ? Color(0xFF000000 | (fillInt & 0x00FFFFFF)) : Colors.white,
                border: Border.all(
                  color: strokeInt != null ? Color(strokeInt) : const Color(0xFF2563EB),
                  width: math.max(1.5, borderW),
                ),
              ),
              padding: EdgeInsets.all(3.0 * _pageScale),
              alignment: vAlign,
              child: TextField(
                controller: _inlineTextController,
                focusNode: _inlineFocusNode,
                maxLines: null,
                textAlign: hAlign,
                style: TextStyle(
                  color: textCol,
                  fontSize: fSize,
                  height: 1.2,
                  fontFamily: ft?.fontFace ?? 'Arial',
                  fontFamilyFallback: AnnotationEditorController.freeTextFontFallback,
                ),
                strutStyle: StrutStyle(fontSize: fSize, height: 1.2, forceStrutHeight: true),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                  hintText: 'Type text...',
                ),
                onTapOutside: (_) {
                  final openedAt = _inlineOpenedAt;
                  if (openedAt != null && DateTime.now().difference(openedAt).inMilliseconds < 200) {
                    return;
                  }
                  _commitInlineOnce();
                },
              ),
            ),
          ),
        );
      }
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (isTextSelect)
          Positioned.fill(child: IgnorePointer(child: vectorLayer))
        else
          Positioned.fill(
            child: MouseRegion(
              cursor: _cursor,
              onHover: _onHover,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                dragStartBehavior: DragStartBehavior.down,
                onTapDown: _onTapDown,
                onTapUp: _onTapUp,
                onPanStart: _onPanStart,
                onPanUpdate: _onPanUpdate,
                onPanEnd: _onPanEnd,
                onPanCancel: _onPanCancel,
                child: vectorLayer,
              ),
            ),
          ),
        ?inlineEditorWidget,
      ],
    );
  }
}

class _VectorAnnotationsPainter extends CustomPainter {
  _VectorAnnotationsPainter({
    required this.page,
    required this.pageSize,
    required this.items,
    required this.duplicatePreviews,
    required this.selectedIds,
    required this.inlineEditingObjectId,
    required this.snapGuides,
    required this.marqueeRect,
    required this.drawShapeRect,
    required this.drawTool,
    required this.activeInkPoints,
    required this.previewStrokeColor,
    required this.previewFillColor,
    required this.previewStrokeWidth,
  });

  final PdfPage page;
  final Size pageSize;
  final List<({int objectId, PdfAnnotation annotation})> items;
  final List<PdfAnnotation> duplicatePreviews;
  final Set<int> selectedIds;
  final int? inlineEditingObjectId;
  final List<SnapGuide> snapGuides;
  final Rect? marqueeRect;
  final Rect? drawShapeRect;
  final AnnotationTool drawTool;
  final List<Offset> activeInkPoints;
  final Color previewStrokeColor;
  final Color? previewFillColor;
  final double previewStrokeWidth;

  double get _scaleX => page.width > 0 ? pageSize.width / page.width : 1.0;
  double get _scaleY => page.height > 0 ? pageSize.height / page.height : 1.0;
  double get _scale => (_scaleX + _scaleY) / 2;
  ({double width, double height}) get _pdfPageSize => AnnotationEditorController.pdfPageSize(page);

  Rect _toLocal(PdfRect r) {
    final normalized = PdfRect(
      math.min(r.left, r.right),
      math.max(r.bottom, r.top),
      math.max(r.left, r.right),
      math.min(r.bottom, r.top),
    );
    return normalized.toRect(page: page, scaledPageSize: pageSize);
  }

  Offset _toLocalPt(PdfPoint pt) => pt.toOffset(page: page, scaledPageSize: pageSize);

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Paint all annotations in point-space.
    for (final item in items) {
      if (item.objectId == inlineEditingObjectId) continue;
      _paintAnnotation(canvas, item.annotation);
    }

    // 1b. Paint translucent live duplicate ghost previews during Ctrl/Cmd+drag.
    if (duplicatePreviews.isNotEmpty) {
      canvas.saveLayer(Offset.zero & size, Paint()..color = const Color.fromARGB(140, 255, 255, 255));
      for (final dup in duplicatePreviews) {
        _paintAnnotation(canvas, dup);
      }
      canvas.restore();
    }

    // 2. Paint active creation preview.
    if (drawShapeRect != null) {
      if (previewFillColor != null) {
        final fillPaint = Paint()
          ..color = previewFillColor!
          ..style = PaintingStyle.fill;
        if (drawTool == AnnotationTool.ellipse) {
          canvas.drawOval(drawShapeRect!, fillPaint);
        } else {
          canvas.drawRect(drawShapeRect!, fillPaint);
        }
      }
      final strokePaint = Paint()
        ..color = previewStrokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = previewStrokeWidth;
      if (drawTool == AnnotationTool.ellipse) {
        canvas.drawOval(drawShapeRect!, strokePaint);
      } else {
        canvas.drawRect(drawShapeRect!, strokePaint);
      }
    }
    if (activeInkPoints.length >= 2) {
      final path = Path()..moveTo(activeInkPoints.first.dx, activeInkPoints.first.dy);
      for (var i = 1; i < activeInkPoints.length; i++) {
        path.lineTo(activeInkPoints[i].dx, activeInkPoints[i].dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = previewStrokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = previewStrokeWidth
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    // 3. Paint magenta snap alignment guides.
    if (snapGuides.isNotEmpty) {
      final guidePaint = Paint()
        ..color = const Color(0xFFEC4899)
        ..strokeWidth = 1.0;
      final pdfSize = _pdfPageSize;
      for (final g in snapGuides) {
        if (g.isVertical) {
          canvas.drawLine(
            _toLocalPt(PdfPoint(g.coordinate, 0)),
            _toLocalPt(PdfPoint(g.coordinate, pdfSize.height)),
            guidePaint,
          );
        } else {
          canvas.drawLine(
            _toLocalPt(PdfPoint(0, g.coordinate)),
            _toLocalPt(PdfPoint(pdfSize.width, g.coordinate)),
            guidePaint,
          );
        }
      }
    }

    // 4. Paint selection boxes & 8 handles (for both single and multi-selection group box).
    if (selectedIds.isNotEmpty) {
      final selectedItems = [
        for (final i in items)
          if (selectedIds.contains(i.objectId)) i,
      ];
      final selPaint = Paint()
        ..color = const Color(0xFF2563EB)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      Rect? groupLocalRect;
      for (final s in selectedItems) {
        final r = s.annotation.rect;
        if (r == null) continue;
        final lr = _toLocal(r);
        canvas.drawRect(lr, selPaint);
        groupLocalRect = groupLocalRect == null ? lr : groupLocalRect.expandToInclude(lr);
      }
      if (groupLocalRect != null && inlineEditingObjectId == null) {
        if (selectedItems.length > 1) {
          canvas.drawRect(
            groupLocalRect,
            Paint()
              ..color = const Color(0xFF2563EB)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2,
          );
        }
        final handles = [
          groupLocalRect.topLeft,
          Offset(groupLocalRect.center.dx, groupLocalRect.top),
          groupLocalRect.topRight,
          Offset(groupLocalRect.left, groupLocalRect.center.dy),
          Offset(groupLocalRect.right, groupLocalRect.center.dy),
          groupLocalRect.bottomLeft,
          Offset(groupLocalRect.center.dx, groupLocalRect.bottom),
          groupLocalRect.bottomRight,
        ];
        final fill = Paint()..color = Colors.white;
        final border = Paint()
          ..color = const Color(0xFF2563EB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6;
        for (final h in handles) {
          canvas.drawCircle(h, 4.5, fill);
          canvas.drawCircle(h, 4.5, border);
        }
      }
    }

    // 5. Paint marquee selection rectangle.
    if (marqueeRect != null) {
      canvas.drawRect(marqueeRect!, Paint()..color = const Color(0x222563EB));
      canvas.drawRect(
        marqueeRect!,
        Paint()
          ..color = const Color(0xFF2563EB)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }
  }

  void _paintAnnotation(Canvas canvas, PdfAnnotation a) {
    switch (a) {
      case PdfShapeAnnotation():
        final lr = _toLocal(a.rect);
        if (a.interiorColor != null) {
          final fill = Paint()
            ..color = Color(a.interiorColor!)
            ..style = PaintingStyle.fill;
          if (a.shapeType == PdfShapeAnnotationType.circle) {
            canvas.drawOval(lr, fill);
          } else {
            canvas.drawRect(lr, fill);
          }
        }
        if (a.color != null && a.borderWidth > 0) {
          final stroke = Paint()
            ..color = Color(a.color!)
            ..style = PaintingStyle.stroke
            ..strokeWidth = math.max(1.0, a.borderWidth * _scale);
          if (a.shapeType == PdfShapeAnnotationType.circle) {
            canvas.drawOval(lr, stroke);
          } else {
            canvas.drawRect(lr, stroke);
          }
        }

      case PdfFreeTextAnnotation():
        final lr = _toLocal(a.rect);
        if (a.interiorColor != null) {
          canvas.drawRect(lr, Paint()..color = Color(a.interiorColor!));
        }
        if (a.color != null && a.borderWidth > 0) {
          canvas.drawRect(
            lr,
            Paint()
              ..color = Color(a.color!)
              ..style = PaintingStyle.stroke
              ..strokeWidth = math.max(1.0, a.borderWidth * _scale),
          );
        }
        final text = a.content ?? '';
        final runs = a.appearanceRuns;
        if (runs != null && runs.isNotEmpty) {
          // Paint pre-laid-out runs using the exact same baseline & line-height
          // math as PDFium's companion appearance stamp so edit mode matches the exported PDF.
          final pad = (a.borderWidth + 3.0) * _scale;
          final fontSizePx = math.max(1.0, a.fontSize) * _scale;
          final lineHeightPx = fontSizePx * 1.2;
          final descentPx = fontSizePx * 0.15;
          final contentHeight = fontSizePx + (runs.length - 1) * lineHeightPx + descentPx;
          final availableHeight = math.max(0.0, lr.height - pad * 2);
          final verticalOffset = switch (a.textVerticalAlign) {
            PdfTextVerticalAlignment.bottom => math.max(0.0, availableHeight - contentHeight),
            PdfTextVerticalAlignment.middle => math.max(0.0, (availableHeight - contentHeight) / 2),
            PdfTextVerticalAlignment.top => 0.0,
          };
          final textColor = Color(a.textColor ?? 0xFF000000);
          canvas.save();
          canvas.clipRect(lr);
          for (var lineIndex = 0; lineIndex < runs.length; lineIndex++) {
            final lineTop = lr.top + pad + verticalOffset + lineIndex * lineHeightPx;
            for (final run in runs[lineIndex]) {
              if (run.text.isEmpty) continue;
              final tp = TextPainter(
                text: TextSpan(
                  text: run.text,
                  style: TextStyle(
                    color: textColor,
                    fontSize: fontSizePx,
                    fontFamily: run.fontFace ?? a.fontFace ?? 'Arial',
                    fontFamilyFallback: AnnotationEditorController.freeTextFontFallback,
                    height: 1.0,
                  ),
                ),
                textDirection: TextDirection.ltr,
              )..layout();
              final baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
              final y = run.image != null ? lineTop : (lineTop + fontSizePx - baseline);
              tp.paint(canvas, Offset(lr.left + pad + run.x * _scale, y));
            }
          }
          canvas.restore();
        } else if (text.isNotEmpty) {
          final pad = (a.borderWidth + 3.0) * _scale;
          final innerW = math.max(1.0, lr.width - pad * 2);
          final innerH = math.max(1.0, lr.height - pad * 2);
          final fontSizePx = math.max(1.0, a.fontSize) * _scale;
          final tp = TextPainter(
            text: TextSpan(
              text: text,
              style: TextStyle(
                color: Color(a.textColor ?? 0xFF000000),
                fontSize: fontSizePx,
                fontFamily: a.fontFace ?? 'Arial',
                fontFamilyFallback: AnnotationEditorController.freeTextFontFallback,
                height: 1.2,
              ),
            ),
            strutStyle: StrutStyle(fontSize: fontSizePx, height: 1.2, forceStrutHeight: true),
            textDirection: TextDirection.ltr,
            textAlign: switch (a.textAlign) {
              PdfTextAlignment.center => TextAlign.center,
              PdfTextAlignment.right => TextAlign.right,
              PdfTextAlignment.left => TextAlign.left,
            },
          )..layout(minWidth: innerW, maxWidth: innerW);
          final dy = switch (a.textVerticalAlign) {
            PdfTextVerticalAlignment.top => 0.0,
            PdfTextVerticalAlignment.middle => math.max(0.0, (innerH - tp.height) / 2),
            PdfTextVerticalAlignment.bottom => math.max(0.0, innerH - tp.height),
          };
          canvas.save();
          canvas.clipRect(lr);
          tp.paint(canvas, Offset(lr.left + pad, lr.top + pad + dy));
          canvas.restore();
        }

      case PdfInkAnnotation():
        final paint = Paint()
          ..color = Color(a.color ?? 0xFFE53935)
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.0, a.borderWidth * _scale)
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round;
        for (final stroke in a.strokes) {
          if (stroke.isEmpty) continue;
          if (stroke.length == 1) {
            canvas.drawCircle(_toLocalPt(stroke.first), paint.strokeWidth / 2, paint..style = PaintingStyle.fill);
            paint.style = PaintingStyle.stroke;
            continue;
          }
          final path = Path();
          final p0 = _toLocalPt(stroke.first);
          path.moveTo(p0.dx, p0.dy);
          for (var i = 1; i < stroke.length; i++) {
            final p = _toLocalPt(stroke[i]);
            path.lineTo(p.dx, p.dy);
          }
          canvas.drawPath(path, paint);
        }

      case PdfTextMarkupAnnotation():
        final baseColor = Color(a.color ?? 0x66FBC02D);
        for (final qr in a.rects) {
          final lr = _toLocal(qr);
          switch (a.markupType) {
            case PdfTextMarkupType.highlight:
              canvas.drawRect(
                lr,
                Paint()
                  ..color = baseColor.withValues(alpha: (baseColor.a * 0.65).clamp(0.2, 0.55))
                  ..blendMode = BlendMode.multiply,
              );
            case PdfTextMarkupType.underline:
              canvas.drawLine(
                Offset(lr.left, lr.bottom),
                Offset(lr.right, lr.bottom),
                Paint()
                  ..color = baseColor
                  ..strokeWidth = math.max(1.5, 1.5 * _scale),
              );
            case PdfTextMarkupType.strikeOut:
              canvas.drawLine(
                Offset(lr.left, lr.center.dy),
                Offset(lr.right, lr.center.dy),
                Paint()
                  ..color = baseColor
                  ..strokeWidth = math.max(1.5, 1.5 * _scale),
              );
            case PdfTextMarkupType.squiggly:
              final path = Path()..moveTo(lr.left, lr.bottom);
              final step = math.max(3.0, 3.0 * _scale);
              final amp = math.max(1.5, 1.5 * _scale);
              var x = lr.left;
              var up = true;
              while (x < lr.right) {
                x = math.min(lr.right, x + step);
                path.lineTo(x, lr.bottom + (up ? -amp : amp));
                up = !up;
              }
              canvas.drawPath(
                path,
                Paint()
                  ..color = baseColor
                  ..style = PaintingStyle.stroke
                  ..strokeWidth = math.max(1.2, 1.2 * _scale),
              );
          }
        }

      case PdfTextAnnotation():
        final lr = _toLocal(a.rect);
        final rrect = RRect.fromRectAndRadius(lr, Radius.circular(math.max(3.0, 4.0 * _scale)));
        canvas.drawRRect(rrect, Paint()..color = Color(a.color ?? 0xFFFBC02D));
        canvas.drawRRect(
          rrect,
          Paint()
            ..color = Colors.black.withValues(alpha: 0.45)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
        // Subtle inner lines resembling a sticky note icon.
        final linePaint = Paint()
          ..color = Colors.black.withValues(alpha: 0.5)
          ..strokeWidth = math.max(1.0, 1.2 * _scale);
        final pad = lr.width * 0.22;
        if (lr.width > 10 && lr.height > 10) {
          canvas.drawLine(
            Offset(lr.left + pad, lr.top + lr.height * 0.38),
            Offset(lr.right - pad, lr.top + lr.height * 0.38),
            linePaint,
          );
          canvas.drawLine(
            Offset(lr.left + pad, lr.top + lr.height * 0.62),
            Offset(lr.right - pad * 1.4, lr.top + lr.height * 0.62),
            linePaint,
          );
        }

      case PdfUnknownAnnotation():
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _VectorAnnotationsPainter oldDelegate) => true;
}
