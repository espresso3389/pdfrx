import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'annotation_editor_controller.dart';

/// Top annotation toolbar matching `@pdfrx/react`'s `PdfAnnotationToolbar`:
/// leading Object/Text selection switcher, creation tools, Copy/Cut/Paste,
/// Undo/Redo, Delete, and Close. Text markup controls live in [AnnotationTextSelectionBar].
class AnnotationTopToolbar extends StatelessWidget {
  const AnnotationTopToolbar({super.key, required this.controller, required this.onPaste});

  final AnnotationEditorController controller;
  final VoidCallback onPaste;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final effectiveTool = controller.effectiveTool;
        return Material(
          color: colorScheme.surfaceContainerHigh,
          elevation: 2,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 640;
              final toolItems = <Widget>[
                _ToolButton(
                  icon: Icons.near_me_outlined,
                  tooltip: 'Object selection (hold Alt to swap)',
                  selected: effectiveTool == AnnotationTool.objectSelect,
                  onPressed: () => controller.setTool(AnnotationTool.objectSelect),
                ),
                _ToolButton(
                  icon: Icons.text_fields,
                  tooltip: 'Text selection (hold Alt to swap)',
                  selected: effectiveTool == AnnotationTool.textSelect,
                  onPressed: () => controller.setTool(AnnotationTool.textSelect),
                ),
                if (!isCompact) const _ToolbarDivider(),
                _ToolButton(
                  icon: Icons.draw_outlined,
                  tooltip: 'Pen (Ink)',
                  selected: effectiveTool == AnnotationTool.ink,
                  onPressed: () => controller.setTool(AnnotationTool.ink),
                ),
                _ToolButton(
                  icon: Icons.crop_square,
                  tooltip: 'Rectangle (double-click to type text)',
                  selected: effectiveTool == AnnotationTool.rectangle,
                  onPressed: () => controller.setTool(AnnotationTool.rectangle),
                ),
                _ToolButton(
                  icon: Icons.circle_outlined,
                  tooltip: 'Ellipse',
                  selected: effectiveTool == AnnotationTool.ellipse,
                  onPressed: () => controller.setTool(AnnotationTool.ellipse),
                ),
                _ToolButton(
                  icon: Icons.title,
                  tooltip: 'FreeText box',
                  selected: effectiveTool == AnnotationTool.freeText,
                  onPressed: () => controller.setTool(AnnotationTool.freeText),
                ),
                _ToolButton(
                  icon: Icons.sticky_note_2_outlined,
                  tooltip: 'Sticky Note',
                  selected: effectiveTool == AnnotationTool.note,
                  onPressed: () => controller.setTool(AnnotationTool.note),
                ),
                if (!isCompact) const _ToolbarDivider(),
                _ToolButton(
                  icon: Icons.content_copy,
                  tooltip: 'Copy selected (Ctrl+C)',
                  onPressed: controller.canCopy ? () => controller.copySelected() : null,
                ),
                _ToolButton(
                  icon: Icons.content_cut,
                  tooltip: 'Cut selected (Ctrl+X)',
                  onPressed: controller.canCut ? () => unawaited(controller.cutSelected()) : null,
                ),
                _ToolButton(
                  icon: Icons.content_paste,
                  tooltip: 'Paste annotation (Ctrl+V)',
                  onPressed: controller.canPaste ? onPaste : null,
                ),
                if (!isCompact) const _ToolbarDivider(),
                _ToolButton(
                  icon: Icons.undo,
                  tooltip: 'Undo (Ctrl+Z)',
                  onPressed: controller.canUndo ? () => unawaited(controller.undo()) : null,
                ),
                _ToolButton(
                  icon: Icons.redo,
                  tooltip: 'Redo (Ctrl+Shift+Z / Ctrl+Y)',
                  onPressed: controller.canRedo ? () => unawaited(controller.redo()) : null,
                ),
                if (!isCompact) const _ToolbarDivider(),
                _ToolButton(
                  icon: Icons.delete_outline,
                  tooltip: 'Delete selected (Delete)',
                  destructive: true,
                  onPressed: controller.hasSelection ? () => unawaited(controller.deleteSelected()) : null,
                ),
              ];

              final closeButton = _ToolButton(
                icon: Icons.close,
                tooltip: 'Close annotation toolbar (Esc)',
                onPressed: () => controller.setToolbarOpen(false),
              );

              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.6))),
                ),
                child: Row(
                  crossAxisAlignment: isCompact ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: isCompact
                          ? Wrap(spacing: 2, runSpacing: 2, children: toolItems)
                          : SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(children: toolItems),
                            ),
                    ),
                    const SizedBox(width: 4),
                    closeButton,
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _ToolbarDivider extends StatelessWidget {
  const _ToolbarDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 20,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.7),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.tooltip,
    this.selected = false,
    this.destructive = false,
    this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final bool selected;
  final bool destructive;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = selected ? cs.primaryContainer : Colors.transparent;
    final fg = onPressed == null
        ? cs.onSurface.withValues(alpha: 0.35)
        : destructive
        ? cs.error
        : selected
        ? cs.onPrimaryContainer
        : cs.onSurface;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(7)),
          child: Icon(icon, size: 18, color: fg),
        ),
      ),
    );
  }
}

enum _FloatingPanel { stroke, fill, opacity, width, textColor, fontSize, align }

/// Floating property pill positioned above or below the selected annotation(s)
/// in viewport coordinates, matching `@pdfrx/react`'s floating property toolbar.
class AnnotationFloatingPropertyBar extends StatefulWidget {
  const AnnotationFloatingPropertyBar({
    super.key,
    required this.controller,
    required this.viewerController,
    required this.viewportSize,
    required this.onEditNoteDialog,
  });

  final AnnotationEditorController controller;
  final PdfViewerController viewerController;
  final Size viewportSize;
  final Future<void> Function(int pageNumber, int objectId) onEditNoteDialog;

  @override
  State<AnnotationFloatingPropertyBar> createState() => _AnnotationFloatingPropertyBarState();
}

class _AnnotationFloatingPropertyBarState extends State<AnnotationFloatingPropertyBar> {
  _FloatingPanel? _openPanel;
  HSVColor _hsv = HSVColor.fromColor(const Color(0xFFE53935));
  final TextEditingController _hexController = TextEditingController(text: '#E53935');
  bool _hasHsvLivePreview = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    widget.viewerController.addListener(_onViewerChanged);
  }

  @override
  void didUpdateWidget(covariant AnnotationFloatingPropertyBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (oldWidget.viewerController != widget.viewerController) {
      oldWidget.viewerController.removeListener(_onViewerChanged);
      widget.viewerController.addListener(_onViewerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.viewerController.removeListener(_onViewerChanged);
    _hexController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!widget.controller.hasSelection && _openPanel != null) {
      _openPanel = null;
      _hasHsvLivePreview = false;
    }
    if (mounted) setState(() {});
  }

  void _onViewerChanged() {
    if (mounted && widget.controller.hasSelection) setState(() {});
  }

  void _togglePanel(_FloatingPanel panel, int? currentRgb) {
    if (_hasHsvLivePreview) {
      widget.controller.cancelLivePreview();
      _hasHsvLivePreview = false;
    }
    if (_openPanel == panel) {
      setState(() => _openPanel = null);
      return;
    }
    if (panel == _FloatingPanel.stroke || panel == _FloatingPanel.fill || panel == _FloatingPanel.textColor) {
      final rgb = currentRgb ?? 0xE53935;
      _hsv = HSVColor.fromColor(Color(0xFF000000 | rgb));
      _hexController.text = '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
    }
    setState(() => _openPanel = panel);
  }

  void _previewHsvColor() {
    final rgb = _hsv.toColor().toARGB32() & 0x00FFFFFF;
    _hexController.text = '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
    _hasHsvLivePreview = true;
    switch (_openPanel) {
      case _FloatingPanel.stroke:
        widget.controller.previewSelectionStyle(strokeRgb: rgb);
      case _FloatingPanel.fill:
        widget.controller.previewSelectionStyle(fillRgb: rgb);
      case _FloatingPanel.textColor:
        widget.controller.previewSelectionStyle(textRgb: rgb);
      default:
        break;
    }
    setState(() {});
  }

  Future<void> _commitHsvColor() async {
    final rgb = _hsv.toColor().toARGB32() & 0x00FFFFFF;
    _hasHsvLivePreview = false;
    final panel = _openPanel;
    setState(() => _openPanel = null);
    switch (panel) {
      case _FloatingPanel.stroke:
        await widget.controller.applyStrokeColor(rgb);
      case _FloatingPanel.fill:
        await widget.controller.applyFillColor(rgb);
      case _FloatingPanel.textColor:
        await widget.controller.applyTextColor(rgb);
      default:
        break;
    }
  }

  void _cancelHsvColor() {
    if (_hasHsvLivePreview) {
      widget.controller.cancelLivePreview();
      _hasHsvLivePreview = false;
    }
    setState(() => _openPanel = null);
  }

  Rect? _selectionViewportRect() {
    final ctrl = widget.controller;
    final vc = widget.viewerController;
    final pageNum = ctrl.selectionPageNumber;
    final pdfBounds = ctrl.selectedBounds;
    if (pageNum == null || pdfBounds == null || !vc.isReady) return null;
    final doc = vc.document;
    if (pageNum < 1 || pageNum > doc.pages.length) return null;
    final page = doc.pages[pageNum - 1];
    final pageLayoutRect = vc.layout.pageLayouts[pageNum - 1];
    final docRect = pdfBounds.toRectInDocument(page: page, pageRect: pageLayoutRect);
    final tl = vc.documentToGlobal(docRect.topLeft);
    final br = vc.documentToGlobal(docRect.bottomRight);
    if (tl == null || br == null) return null;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return null;
    final localTl = renderBox.globalToLocal(tl);
    final localBr = renderBox.globalToLocal(br);
    return Rect.fromPoints(localTl, localBr);
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    if (!ctrl.toolbarOpen || !ctrl.hasSelection || ctrl.inlineEditing != null) {
      return const SizedBox.shrink();
    }
    final objRect = _selectionViewportRect();
    if (objRect == null) return const SizedBox.shrink();

    final summary = ctrl.selectionSummary;
    final c = summary.controls;
    final vp = widget.viewportSize;

    // Prefer below for objects in upper viewport half, above for lower half (matching pdfrx_web).
    const pillHeight = 40.0;
    const gap = 12.0;
    const margin = 10.0;
    final preferAbove = objRect.center.dy >= vp.height / 2;
    final fitsAbove = objRect.top - gap - pillHeight >= margin;
    final fitsBelow = objRect.bottom + gap + pillHeight <= vp.height - margin;
    var above = preferAbove;
    if (above && !fitsAbove && fitsBelow) above = false;
    if (!above && !fitsBelow && fitsAbove) above = true;

    final pillTop = (above ? objRect.top - gap - pillHeight : objRect.bottom + gap)
        .clamp(margin, math.max(margin, vp.height - margin - pillHeight))
        .toDouble();
    final maxPillWidth = math.max(120.0, vp.width - margin * 2);
    final estWidth = math.min(360.0, maxPillWidth);
    final pillLeft = (objRect.center.dx - estWidth / 2)
        .clamp(margin, math.max(margin, vp.width - estWidth - margin))
        .toDouble();

    final panelWidget = _openPanel != null ? _buildNestedPanel(summary) : null;
    final panelTop =
        (above
                ? (pillTop - 210).clamp(margin, math.max(margin, vp.height - 220))
                : (pillTop + pillHeight + 6).clamp(margin, math.max(margin, vp.height - 220)))
            .toDouble();

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: pillLeft,
          top: pillTop,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxPillWidth),
            child: Material(
              color: const Color(0xFF1F2937),
              elevation: 8,
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (c.stroke)
                        _ColorPillButton(
                          tooltip: 'Stroke color',
                          rgb: summary.strokeColor,
                          mixed: summary.strokeMixed,
                          isHollow: false,
                          active: _openPanel == _FloatingPanel.stroke,
                          onPressed: () => _togglePanel(_FloatingPanel.stroke, summary.strokeColor),
                        ),
                      if (c.fill)
                        _ColorPillButton(
                          tooltip: 'Fill color',
                          rgb: summary.fillColor,
                          mixed: summary.fillMixed,
                          isHollow: summary.fillColor == null && !summary.fillMixed,
                          active: _openPanel == _FloatingPanel.fill,
                          onPressed: () => _togglePanel(_FloatingPanel.fill, summary.fillColor),
                        ),
                      if (c.opacity)
                        _TextPillButton(
                          tooltip: 'Opacity',
                          label: summary.opacityMixed ? '—%' : '${((summary.opacity ?? 1.0) * 100).round()}%',
                          active: _openPanel == _FloatingPanel.opacity,
                          onPressed: () => _togglePanel(_FloatingPanel.opacity, null),
                        ),
                      if (c.width)
                        _TextPillButton(
                          tooltip: 'Border thickness',
                          label: summary.borderWidthMixed ? '—pt' : '${(summary.borderWidth ?? 2).round()}pt',
                          active: _openPanel == _FloatingPanel.width,
                          onPressed: () => _togglePanel(_FloatingPanel.width, null),
                        ),
                      if (c.text) ...[
                        _ColorPillButton(
                          tooltip: 'Text color',
                          rgb: summary.textColor,
                          mixed: summary.textColorMixed,
                          isHollow: false,
                          isTextIcon: true,
                          active: _openPanel == _FloatingPanel.textColor,
                          onPressed: () => _togglePanel(_FloatingPanel.textColor, summary.textColor),
                        ),
                        _TextPillButton(
                          tooltip: 'Font size',
                          label: summary.fontSizeMixed ? '—' : '${(summary.fontSize ?? 14).round()}',
                          active: _openPanel == _FloatingPanel.fontSize,
                          onPressed: () => _togglePanel(_FloatingPanel.fontSize, null),
                        ),
                        _IconPillButton(
                          tooltip: 'Text alignment (3x3)',
                          icon: Icons.grid_3x3,
                          active: _openPanel == _FloatingPanel.align,
                          onPressed: () => _togglePanel(_FloatingPanel.align, null),
                        ),
                        if (ctrl.selectedObjectIds.length == 1)
                          _IconPillButton(
                            tooltip: 'Edit text (double-click)',
                            icon: Icons.edit,
                            onPressed: () {
                              final p = ctrl.selectionPageNumber;
                              final id = ctrl.selectedObjectIds.firstOrNull;
                              if (p != null && id != null) ctrl.beginInlineEdit(p, id);
                            },
                          ),
                      ],
                      if (c.isSingleNote)
                        _IconPillButton(
                          tooltip: 'Edit note text',
                          icon: Icons.edit_note,
                          onPressed: () {
                            final p = ctrl.selectionPageNumber;
                            final id = ctrl.selectedObjectIds.firstOrNull;
                            if (p != null && id != null) unawaited(widget.onEditNoteDialog(p, id));
                          },
                        ),
                      if (c.hasAnyProperty)
                        Container(
                          width: 1,
                          height: 18,
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          color: Colors.white24,
                        ),
                      _IconPillButton(
                        tooltip: 'Delete',
                        icon: Icons.delete_outline,
                        color: const Color(0xFFF87171),
                        onPressed: () => unawaited(ctrl.deleteSelected()),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (panelWidget != null)
          Positioned(
            left: pillLeft
                .clamp(margin, math.max(margin, vp.width - math.min(250.0, maxPillWidth) - margin))
                .toDouble(),
            top: panelTop,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxPillWidth),
              child: Material(
                color: const Color(0xFF1F2937),
                elevation: 10,
                borderRadius: BorderRadius.circular(10),
                child: Padding(padding: const EdgeInsets.all(10), child: panelWidget),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildNestedPanel(SelectionPropertySummary summary) {
    final ctrl = widget.controller;
    switch (_openPanel!) {
      case _FloatingPanel.stroke:
      case _FloatingPanel.fill:
      case _FloatingPanel.textColor:
        final allowNone = _openPanel == _FloatingPanel.fill;
        return SizedBox(
          width: 230,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (allowNone)
                    _SwatchDot(
                      rgb: null,
                      onTap: () {
                        _hasHsvLivePreview = false;
                        setState(() => _openPanel = null);
                        unawaited(ctrl.applyFillColor(null));
                      },
                    ),
                  for (final preset in kAnnotationPresetColors)
                    _SwatchDot(
                      rgb: preset.$1,
                      onTap: () {
                        _hasHsvLivePreview = false;
                        final panel = _openPanel;
                        setState(() => _openPanel = null);
                        if (panel == _FloatingPanel.stroke) unawaited(ctrl.applyStrokeColor(preset.$1));
                        if (panel == _FloatingPanel.fill) unawaited(ctrl.applyFillColor(preset.$1));
                        if (panel == _FloatingPanel.textColor) unawaited(ctrl.applyTextColor(preset.$1));
                      },
                    ),
                  for (final custom in ctrl.recentCustomColors)
                    _SwatchDot(
                      rgb: custom,
                      onTap: () {
                        _hasHsvLivePreview = false;
                        final panel = _openPanel;
                        setState(() => _openPanel = null);
                        if (panel == _FloatingPanel.stroke) unawaited(ctrl.applyStrokeColor(custom));
                        if (panel == _FloatingPanel.fill) unawaited(ctrl.applyFillColor(custom));
                        if (panel == _FloatingPanel.textColor) unawaited(ctrl.applyTextColor(custom));
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
              // 2D HSV Saturation / Value square
              SizedBox(
                height: 96,
                child: LayoutBuilder(
                  builder: (context, constraints) => GestureDetector(
                    onPanDown: (d) {
                      final s = (d.localPosition.dx / constraints.maxWidth).clamp(0.0, 1.0);
                      final v = (1.0 - d.localPosition.dy / constraints.maxHeight).clamp(0.0, 1.0);
                      _hsv = _hsv.withSaturation(s).withValue(v);
                      _previewHsvColor();
                    },
                    onPanUpdate: (d) {
                      final s = (d.localPosition.dx / constraints.maxWidth).clamp(0.0, 1.0);
                      final v = (1.0 - d.localPosition.dy / constraints.maxHeight).clamp(0.0, 1.0);
                      _hsv = _hsv.withSaturation(s).withValue(v);
                      _previewHsvColor();
                    },
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: CustomPaint(painter: _HsvSquarePainter(_hsv)),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              // Hue slider
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 8,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape: SliderComponentShape.noOverlay,
                ),
                child: Slider(
                  value: _hsv.hue,
                  min: 0,
                  max: 360,
                  activeColor: HSVColor.fromAHSV(1, _hsv.hue, 1, 1).toColor(),
                  onChanged: (h) {
                    _hsv = _hsv.withHue(h);
                    _previewHsvColor();
                  },
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 28,
                      child: TextField(
                        controller: _hexController,
                        style: const TextStyle(color: Colors.white, fontSize: 12, fontFamily: 'monospace'),
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                          filled: true,
                          fillColor: Colors.white10,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(5),
                            borderSide: BorderSide.none,
                          ),
                        ),
                        onSubmitted: (val) {
                          final cleaned = val.trim().replaceFirst('#', '');
                          final parsed = int.tryParse(cleaned, radix: 16);
                          if (parsed != null && cleaned.length == 6) {
                            _hsv = HSVColor.fromColor(Color(0xFF000000 | parsed));
                            _previewHsvColor();
                          }
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      minimumSize: Size.zero,
                      foregroundColor: Colors.white70,
                    ),
                    onPressed: _cancelHsvColor,
                    child: const Text('Cancel', style: TextStyle(fontSize: 11)),
                  ),
                  const SizedBox(width: 2),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minimumSize: Size.zero,
                    ),
                    onPressed: () => unawaited(_commitHsvColor()),
                    child: const Text('Apply', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
            ],
          ),
        );

      case _FloatingPanel.opacity:
        final currentOpacity = (summary.opacity ?? ctrl.opacity).clamp(0.1, 1.0);
        return _DarkSliderPanel(
          label: 'Opacity',
          value: currentOpacity,
          min: 0.1,
          max: 1.0,
          divisions: 90,
          unit: '%',
          displayScale: 100.0,
          allowDecimal: false,
          onChanged: (v) => ctrl.previewSelectionStyle(opacity: v),
          onChangeEnd: (v) => unawaited(ctrl.applyOpacity(v)),
        );

      case _FloatingPanel.width:
        final currentWidth = (summary.borderWidth ?? ctrl.borderWidth).clamp(0.0, 16.0);
        return _DarkSliderPanel(
          label: 'Border',
          value: currentWidth,
          min: 0.0,
          max: 16.0,
          divisions: 32,
          unit: 'pt',
          allowDecimal: true,
          onChanged: (v) => ctrl.previewSelectionStyle(borderWidth: v),
          onChangeEnd: (v) => unawaited(ctrl.applyBorderWidth(v)),
        );

      case _FloatingPanel.fontSize:
        final currentFontSize = (summary.fontSize ?? ctrl.fontSize).clamp(8.0, 72.0);
        return _DarkSliderPanel(
          label: 'Font size',
          value: currentFontSize,
          min: 8.0,
          max: 72.0,
          divisions: 64,
          unit: 'pt',
          allowDecimal: false,
          onChanged: (v) => ctrl.previewSelectionStyle(fontSize: v),
          onChangeEnd: (v) => unawaited(ctrl.applyFontSize(v)),
        );

      case _FloatingPanel.align:
        // 3x3 alignment picker (left/center/right x top/middle/bottom) matching pdfrx_web.
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final va in PdfTextVerticalAlignment.values)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final ha in PdfTextAlignment.values)
                    Padding(
                      padding: const EdgeInsets.all(2),
                      child: InkWell(
                        onTap: () {
                          setState(() => _openPanel = null);
                          unawaited(ctrl.applyTextAlignment(ha, va));
                        },
                        borderRadius: BorderRadius.circular(5),
                        child: Container(
                          width: 28,
                          height: 28,
                          alignment: Alignment(
                            ha == PdfTextAlignment.left
                                ? -0.6
                                : ha == PdfTextAlignment.right
                                ? 0.6
                                : 0.0,
                            va == PdfTextVerticalAlignment.top
                                ? -0.6
                                : va == PdfTextVerticalAlignment.bottom
                                ? 0.6
                                : 0.0,
                          ),
                          decoration: BoxDecoration(
                            color: !summary.textAlignMixed && summary.textAlign == ha && summary.textVerticalAlign == va
                                ? const Color(0xFF2563EB)
                                : Colors.white12,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        );
    }
  }
}

class _ColorPillButton extends StatelessWidget {
  const _ColorPillButton({
    required this.tooltip,
    required this.rgb,
    required this.mixed,
    required this.isHollow,
    required this.onPressed,
    this.isTextIcon = false,
    this.active = false,
  });

  final String tooltip;
  final int? rgb;
  final bool mixed;
  final bool isHollow;
  final bool isTextIcon;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? Colors.white24 : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: isTextIcon
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'A',
                      style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700, height: 1),
                    ),
                    const SizedBox(height: 2),
                    Container(
                      width: 14,
                      height: 3,
                      color: mixed ? Colors.white54 : Color(0xFF000000 | (rgb ?? 0x000000)),
                    ),
                  ],
                )
              : Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: (isHollow || mixed) ? Colors.transparent : Color(0xFF000000 | (rgb ?? 0xE53935)),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white70, width: 1.5),
                  ),
                  child: isHollow
                      ? const Icon(Icons.not_interested, size: 12, color: Colors.white70)
                      : mixed
                      ? const Center(
                          child: Text('?', style: TextStyle(color: Colors.white, fontSize: 10)),
                        )
                      : null,
                ),
        ),
      ),
    );
  }
}

class _TextPillButton extends StatelessWidget {
  const _TextPillButton({required this.tooltip, required this.label, required this.onPressed, this.active = false});

  final String tooltip;
  final String label;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? Colors.white24 : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
          ),
        ),
      ),
    );
  }
}

class _IconPillButton extends StatelessWidget {
  const _IconPillButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.color = Colors.white,
    this.active = false,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: 30,
          height: 30,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? Colors.white24 : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(icon, size: 17, color: color),
        ),
      ),
    );
  }
}

class _SwatchDot extends StatelessWidget {
  const _SwatchDot({required this.rgb, required this.onTap});

  final int? rgb;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: rgb == null ? Colors.transparent : Color(0xFF000000 | rgb!),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white70, width: 1.3),
        ),
        child: rgb == null ? const Icon(Icons.not_interested, size: 13, color: Colors.white70) : null,
      ),
    );
  }
}

class _DarkSliderPanel extends StatefulWidget {
  const _DarkSliderPanel({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.unit,
    required this.onChanged,
    required this.onChangeEnd,
    this.displayScale = 1.0,
    this.allowDecimal = false,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String unit;
  final double displayScale;
  final bool allowDecimal;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_DarkSliderPanel> createState() => _DarkSliderPanelState();
}

class _DarkSliderPanelState extends State<_DarkSliderPanel> {
  bool _editing = false;
  TextEditingController? _textController;
  FocusNode? _focusNode;

  String _formatNumeric(double v) {
    final scaled = v * widget.displayScale;
    if (!widget.allowDecimal || scaled == scaled.roundToDouble()) {
      return '${scaled.round()}';
    }
    return scaled.toStringAsFixed(1);
  }

  void _startEditing() {
    final initial = _formatNumeric(widget.value);
    _textController?.dispose();
    _focusNode?.dispose();
    _textController = TextEditingController(text: initial)
      ..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
    _focusNode = FocusNode();
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode?.requestFocus();
    });
  }

  void _commitEditing() {
    if (!_editing) return;
    final raw = _textController?.text.trim() ?? '';
    final parsed = double.tryParse(raw);
    _stopEditing();
    if (parsed != null && parsed.isFinite) {
      final converted = (parsed / widget.displayScale).clamp(widget.min, widget.max);
      widget.onChangeEnd(converted);
    }
  }

  void _stopEditing() {
    _textController?.dispose();
    _textController = null;
    _focusNode?.dispose();
    _focusNode = null;
    if (mounted) setState(() => _editing = false);
  }

  @override
  void dispose() {
    _textController?.dispose();
    _focusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 210,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                widget.label,
                style: const TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w500),
              ),
              const Spacer(),
              if (_editing)
                SizedBox(
                  width: 56,
                  height: 22,
                  child: Focus(
                    onKeyEvent: (node, event) {
                      if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
                        _stopEditing();
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: TextField(
                      controller: _textController,
                      focusNode: _focusNode,
                      textAlign: TextAlign.right,
                      keyboardType: TextInputType.numberWithOptions(decimal: widget.allowDecimal),
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white12,
                        suffixText: widget.unit,
                        suffixStyle: const TextStyle(color: Colors.white60, fontSize: 10),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(4),
                          borderSide: const BorderSide(color: Color(0xFF3B82F6)),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(4),
                          borderSide: const BorderSide(color: Color(0xFF3B82F6)),
                        ),
                      ),
                      onSubmitted: (_) => _commitEditing(),
                      onTapOutside: (_) => _commitEditing(),
                    ),
                  ),
                )
              else
                Tooltip(
                  message: 'Click to enter value',
                  child: InkWell(
                    onTap: _startEditing,
                    borderRadius: BorderRadius.circular(4),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(4)),
                      child: Text(
                        '${_formatNumeric(widget.value)}${widget.unit}',
                        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              activeTrackColor: const Color(0xFF3B82F6),
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
            ),
            child: Slider(
              value: widget.value.clamp(widget.min, widget.max),
              min: widget.min,
              max: widget.max,
              divisions: widget.divisions,
              onChanged: widget.onChanged,
              onChangeEnd: widget.onChangeEnd,
            ),
          ),
        ],
      ),
    );
  }
}

class _HsvSquarePainter extends CustomPainter {
  _HsvSquarePainter(this.hsv);
  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final hueColor = HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor();
    canvas.drawRect(rect, Paint()..shader = LinearGradient(colors: [Colors.white, hueColor]).createShader(rect));
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black],
        ).createShader(rect),
    );
    final pos = Offset(hsv.saturation * size.width, (1.0 - hsv.value) * size.height);
    canvas.drawCircle(
      pos,
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      pos,
      4.5,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _HsvSquarePainter oldDelegate) => oldDelegate.hsv != hsv;
}

/// Read-only Sticky Note popup shown in normal viewing mode with a bottom-right resize handle.
class AnnotationNotePopupCard extends StatelessWidget {
  const AnnotationNotePopupCard({
    super.key,
    required this.controller,
    required this.viewerController,
    required this.viewportSize,
  });

  final AnnotationEditorController controller;
  final PdfViewerController viewerController;
  final Size viewportSize;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, viewerController]),
      builder: (context, _) {
        final active = controller.activeNotePopup;
        if (active == null || controller.toolbarOpen || !viewerController.isReady) {
          return const SizedBox.shrink();
        }
        final item = controller.findByObjectId(active.pageNumber, active.objectId);
        if (item == null || item.annotation is! PdfTextAnnotation) return const SizedBox.shrink();
        final note = item.annotation as PdfTextAnnotation;

        final doc = viewerController.document;
        if (active.pageNumber < 1 || active.pageNumber > doc.pages.length) return const SizedBox.shrink();
        final page = doc.pages[active.pageNumber - 1];
        final pageLayout = viewerController.layout.pageLayouts[active.pageNumber - 1];
        final docRect = note.rect.toRectInDocument(page: page, pageRect: pageLayout);
        final globalPos = viewerController.documentToGlobal(docRect.topRight);
        final box = context.findRenderObject() as RenderBox?;
        if (globalPos == null || box == null || !box.hasSize) return const SizedBox.shrink();
        final anchor = box.globalToLocal(globalPos);

        final w = controller.notePopupWidth.clamp(180.0, math.max(180.0, viewportSize.width - 20)).toDouble();
        final h = controller.notePopupHeight.clamp(100.0, math.max(100.0, viewportSize.height - 20)).toDouble();
        final left = (anchor.dx + 8).clamp(10.0, math.max(10.0, viewportSize.width - w - 10)).toDouble();
        final top = anchor.dy.clamp(10.0, math.max(10.0, viewportSize.height - h - 10)).toDouble();

        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(behavior: HitTestBehavior.translucent, onTap: controller.closeNotePopup),
            ),
            Positioned(
              left: left,
              top: top,
              width: w,
              height: h,
              child: Material(
                elevation: 10,
                borderRadius: BorderRadius.circular(10),
                color: const Color(0xFFFFFBEB),
                child: Stack(
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: const BoxDecoration(
                            color: Color(0xFFFEF3C7),
                            borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.sticky_note_2_outlined, size: 15, color: Color(0xFF92400E)),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  (note.title != null && note.title!.isNotEmpty) ? note.title! : 'Note',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF78350F),
                                  ),
                                ),
                              ),
                              InkWell(
                                onTap: controller.closeNotePopup,
                                child: const Icon(Icons.close, size: 15, color: Color(0xFF92400E)),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(10),
                            child: SelectableText(
                              (note.content != null && note.content!.isNotEmpty) ? note.content! : '(Empty note)',
                              style: const TextStyle(fontSize: 13, color: Color(0xFF1F2937), height: 1.4),
                            ),
                          ),
                        ),
                      ],
                    ),
                    // Bottom-right resize handle (stays fixed while body scrolls).
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeUpLeftDownRight,
                        child: GestureDetector(
                          onPanUpdate: (d) => controller.resizeNotePopup(w + d.delta.dx, h + d.delta.dy),
                          child: const SizedBox(
                            width: 18,
                            height: 18,
                            child: Icon(Icons.drag_handle, size: 12, color: Color(0xFFB45309)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Dialog for editing a Sticky Note's author and content.
Future<void> showNoteEditDialog(
  BuildContext context, {
  required AnnotationEditorController controller,
  required int pageNumber,
  required int objectId,
}) async {
  final item = controller.findByObjectId(pageNumber, objectId);
  if (item == null || item.annotation is! PdfTextAnnotation) return;
  final note = item.annotation as PdfTextAnnotation;
  final titleCtrl = TextEditingController(text: note.title ?? '');
  final contentCtrl = TextEditingController(text: note.content ?? '');

  final saved = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Edit Sticky Note'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: 'Author', border: OutlineInputBorder(), isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: contentCtrl,
              maxLines: 4,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Note content', border: OutlineInputBorder()),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
      ],
    ),
  );

  if (saved == true) {
    final t = titleCtrl.text.trim();
    await controller.updateSingleObject(
      pageNumber,
      objectId,
      PdfTextAnnotation(
        index: note.index,
        rect: note.rect,
        iconName: note.iconName,
        color: note.color,
        flags: note.flags,
        title: t.isEmpty ? null : t,
        content: contentCtrl.text,
        subject: note.subject,
        creationDate: note.creationDate,
        modificationDate: note.modificationDate,
      ),
    );
  }
  titleCtrl.dispose();
  contentCtrl.dispose();
}

/// Floating dark pill anchored near the active PDF text selection for instant
/// Highlight / Underline / StrikeOut / Squiggly toggling, live color changes
/// without switching to object-selection mode, and text copy.
class AnnotationTextSelectionBar extends StatefulWidget {
  const AnnotationTextSelectionBar({
    super.key,
    required this.controller,
    required this.viewerController,
    required this.viewportSize,
    required this.textSelections,
    required this.onCopyText,
  });

  final AnnotationEditorController controller;
  final PdfViewerController viewerController;
  final Size viewportSize;
  final List<PdfPageTextRange>? textSelections;
  final VoidCallback onCopyText;

  @override
  State<AnnotationTextSelectionBar> createState() => _AnnotationTextSelectionBarState();
}

class _AnnotationTextSelectionBarState extends State<AnnotationTextSelectionBar> {
  static const _quickColors = [
    (0xFBC02D, 'Yellow'),
    (0xE53935, 'Red'),
    (0x1E88E5, 'Blue'),
    (0x43A047, 'Green'),
    (0x8E24AA, 'Purple'),
    (0x000000, 'Black'),
  ];

  bool _showCustomColor = false;
  HSVColor _hsv = const HSVColor.fromAHSV(1, 45, 0.85, 0.98);
  late final TextEditingController _hexController = TextEditingController(text: '#FBC02D');

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    widget.viewerController.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant AnnotationTextSelectionBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
    }
    if (oldWidget.viewerController != widget.viewerController) {
      oldWidget.viewerController.removeListener(_onChanged);
      widget.viewerController.addListener(_onChanged);
    }
    if (widget.textSelections == null || widget.textSelections!.isEmpty) {
      _showCustomColor = false;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    widget.viewerController.removeListener(_onChanged);
    _hexController.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Rect? _selectionViewportRect(Map<int, List<PdfRect>> lineRectsByPage) {
    final vc = widget.viewerController;
    final doc = widget.controller.document;
    if (!vc.isReady || doc == null || lineRectsByPage.isEmpty) return null;
    final firstPageNum = lineRectsByPage.keys.first;
    if (firstPageNum < 1 || firstPageNum > doc.pages.length) return null;
    final page = doc.pages[firstPageNum - 1];
    final rects = lineRectsByPage[firstPageNum]!;
    var minL = double.infinity;
    var maxT = double.negativeInfinity;
    var maxR = double.negativeInfinity;
    var minB = double.infinity;
    for (final r in rects) {
      minL = math.min(minL, math.min(r.left, r.right));
      maxR = math.max(maxR, math.max(r.left, r.right));
      minB = math.min(minB, math.min(r.bottom, r.top));
      maxT = math.max(maxT, math.max(r.bottom, r.top));
    }
    final pageRect = vc.layout.pageLayouts[firstPageNum - 1];
    final docRect = PdfRect(minL, maxT, maxR, minB).toRectInDocument(page: page, pageRect: pageRect);
    final tl = vc.documentToLocal(docRect.topLeft);
    final br = vc.documentToLocal(docRect.bottomRight);
    return Rect.fromLTRB(
      math.min(tl.dx, br.dx),
      math.min(tl.dy, br.dy),
      math.max(tl.dx, br.dx),
      math.max(tl.dy, br.dy),
    );
  }

  Future<void> _applyColor(Map<int, List<PdfRect>> lineRectsByPage, int rgb) async {
    final ctrl = widget.controller;
    final active = ctrl.activeTextMarkupsForRects(lineRectsByPage);
    if (active.isNotEmpty) {
      await ctrl.recolorTextMarkups(lineRectsByPage, rgb);
    } else {
      final recolored = await ctrl.recolorTextMarkups(lineRectsByPage, rgb);
      if (!recolored) {
        await ctrl.toggleTextMarkup(
          lineRectsByPage,
          PdfTextMarkupType.highlight,
          color: (0x66 << 24) | (rgb & 0x00FFFFFF),
        );
      }
    }
  }

  Future<void> _toggleType(Map<int, List<PdfRect>> lineRectsByPage, PdfTextMarkupType type) async {
    final ctrl = widget.controller;
    final activeRgb = ctrl.markupColorForRects(lineRectsByPage) ?? ctrl.strokeRgb;
    final color = type == PdfTextMarkupType.highlight
        ? ((0x66 << 24) | (activeRgb & 0x00FFFFFF))
        : ((0xFF << 24) | (activeRgb & 0x00FFFFFF));
    await ctrl.toggleTextMarkup(lineRectsByPage, type, color: color);
  }

  @override
  Widget build(BuildContext context) {
    final ranges = widget.textSelections;
    final ctrl = widget.controller;
    if (ranges == null || ranges.isEmpty || !ctrl.supportsEditing || ctrl.inlineEditing != null) {
      return const SizedBox.shrink();
    }
    final lineRectsByPage = AnnotationEditorController.extractSelectionLineRects(ranges);
    if (lineRectsByPage.isEmpty) return const SizedBox.shrink();
    final selRect = _selectionViewportRect(lineRectsByPage);
    if (selRect == null) return const SizedBox.shrink();

    final activeTypes = ctrl.activeTextMarkupsForRects(lineRectsByPage);
    final activeColor = ctrl.markupColorForRects(lineRectsByPage) ?? ctrl.strokeRgb;
    final vp = widget.viewportSize;

    const pillHeight = 40.0;
    const gap = 10.0;
    const margin = 10.0;
    final preferAbove = selRect.top - gap - pillHeight >= margin;
    final above = preferAbove || (selRect.bottom + gap + pillHeight > vp.height - margin);
    final pillTop = (above ? selRect.top - gap - pillHeight : selRect.bottom + gap)
        .clamp(margin, math.max(margin, vp.height - margin - pillHeight))
        .toDouble();
    final maxPillWidth = math.max(120.0, vp.width - margin * 2);
    final estWidth = math.min(390.0, maxPillWidth);
    final pillLeft = (selRect.center.dx - estWidth / 2)
        .clamp(margin, math.max(margin, vp.width - estWidth - margin))
        .toDouble();

    final panelTop =
        (above
                ? (pillTop - 185).clamp(margin, math.max(margin, vp.height - 195))
                : (pillTop + pillHeight + 6).clamp(margin, math.max(margin, vp.height - 195)))
            .toDouble();

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          left: pillLeft,
          top: pillTop,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxPillWidth),
            child: Material(
              color: const Color(0xFF1F2937),
              elevation: 8,
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _IconPillButton(
                        tooltip: activeTypes.contains(PdfTextMarkupType.highlight) ? 'Remove highlight' : 'Highlight',
                        icon: Icons.border_color,
                        active: activeTypes.contains(PdfTextMarkupType.highlight),
                        onPressed: () => unawaited(_toggleType(lineRectsByPage, PdfTextMarkupType.highlight)),
                      ),
                      _IconPillButton(
                        tooltip: activeTypes.contains(PdfTextMarkupType.underline) ? 'Remove underline' : 'Underline',
                        icon: Icons.format_underlined,
                        active: activeTypes.contains(PdfTextMarkupType.underline),
                        onPressed: () => unawaited(_toggleType(lineRectsByPage, PdfTextMarkupType.underline)),
                      ),
                      _IconPillButton(
                        tooltip: activeTypes.contains(PdfTextMarkupType.strikeOut) ? 'Remove strikeout' : 'Strikeout',
                        icon: Icons.format_strikethrough,
                        active: activeTypes.contains(PdfTextMarkupType.strikeOut),
                        onPressed: () => unawaited(_toggleType(lineRectsByPage, PdfTextMarkupType.strikeOut)),
                      ),
                      _IconPillButton(
                        tooltip: activeTypes.contains(PdfTextMarkupType.squiggly) ? 'Remove squiggly' : 'Squiggly',
                        icon: Icons.waves,
                        active: activeTypes.contains(PdfTextMarkupType.squiggly),
                        onPressed: () => unawaited(_toggleType(lineRectsByPage, PdfTextMarkupType.squiggly)),
                      ),
                      Container(
                        width: 1,
                        height: 18,
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        color: Colors.white24,
                      ),
                      for (final (rgb, label) in _quickColors)
                        Tooltip(
                          message: activeTypes.isNotEmpty ? 'Change color to $label' : 'Highlight in $label',
                          child: InkWell(
                            onTap: () {
                              if (_showCustomColor) setState(() => _showCustomColor = false);
                              unawaited(_applyColor(lineRectsByPage, rgb));
                            },
                            borderRadius: BorderRadius.circular(12),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Container(
                                width: 16,
                                height: 16,
                                decoration: BoxDecoration(
                                  color: Color(0xFF000000 | rgb),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: activeColor == rgb ? Colors.white : Colors.white54,
                                    width: activeColor == rgb ? 2.2 : 1.0,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      _IconPillButton(
                        tooltip: 'Custom color',
                        icon: Icons.palette_outlined,
                        active: _showCustomColor,
                        onPressed: () {
                          setState(() {
                            _showCustomColor = !_showCustomColor;
                            if (_showCustomColor) {
                              _hsv = HSVColor.fromColor(Color(0xFF000000 | activeColor));
                              _hexController.text =
                                  '#${(activeColor & 0x00FFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
                            }
                          });
                        },
                      ),
                      Container(
                        width: 1,
                        height: 18,
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        color: Colors.white24,
                      ),
                      _IconPillButton(tooltip: 'Copy text', icon: Icons.content_copy, onPressed: widget.onCopyText),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_showCustomColor)
          Positioned(
            left: pillLeft
                .clamp(margin, math.max(margin, vp.width - math.min(240.0, maxPillWidth) - margin))
                .toDouble(),
            top: panelTop,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxPillWidth),
              child: Material(
                color: const Color(0xFF1F2937),
                elevation: 10,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: SizedBox(
                    width: 220,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          height: 86,
                          child: LayoutBuilder(
                            builder: (context, constraints) => GestureDetector(
                              onPanDown: (d) {
                                final s = (d.localPosition.dx / constraints.maxWidth).clamp(0.0, 1.0);
                                final v = (1.0 - d.localPosition.dy / constraints.maxHeight).clamp(0.0, 1.0);
                                setState(() {
                                  _hsv = _hsv.withSaturation(s).withValue(v);
                                  final rgb = _hsv.toColor().toARGB32() & 0x00FFFFFF;
                                  _hexController.text = '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
                                });
                              },
                              onPanUpdate: (d) {
                                final s = (d.localPosition.dx / constraints.maxWidth).clamp(0.0, 1.0);
                                final v = (1.0 - d.localPosition.dy / constraints.maxHeight).clamp(0.0, 1.0);
                                setState(() {
                                  _hsv = _hsv.withSaturation(s).withValue(v);
                                  final rgb = _hsv.toColor().toARGB32() & 0x00FFFFFF;
                                  _hexController.text = '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
                                });
                              },
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: CustomPaint(painter: _HsvSquarePainter(_hsv)),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 8,
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                            overlayShape: SliderComponentShape.noOverlay,
                          ),
                          child: Slider(
                            value: _hsv.hue,
                            min: 0,
                            max: 360,
                            activeColor: HSVColor.fromAHSV(1, _hsv.hue, 1, 1).toColor(),
                            onChanged: (h) {
                              setState(() {
                                _hsv = _hsv.withHue(h);
                                final rgb = _hsv.toColor().toARGB32() & 0x00FFFFFF;
                                _hexController.text = '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
                              });
                            },
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 28,
                                child: TextField(
                                  controller: _hexController,
                                  style: const TextStyle(color: Colors.white, fontSize: 11, fontFamily: 'monospace'),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    filled: true,
                                    fillColor: Colors.white10,
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(6),
                                      borderSide: const BorderSide(color: Colors.white24),
                                    ),
                                  ),
                                  onSubmitted: (val) {
                                    final cleaned = val.trim().replaceFirst('#', '');
                                    final parsed = int.tryParse(cleaned, radix: 16);
                                    if (parsed != null && cleaned.length == 6) {
                                      setState(() => _hsv = HSVColor.fromColor(Color(0xFF000000 | parsed)));
                                    }
                                  },
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                minimumSize: Size.zero,
                              ),
                              onPressed: () {
                                final rgb = _hsv.toColor().toARGB32() & 0x00FFFFFF;
                                setState(() => _showCustomColor = false);
                                unawaited(_applyColor(lineRectsByPage, rgb));
                              },
                              child: const Text('Apply', style: TextStyle(fontSize: 11)),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
