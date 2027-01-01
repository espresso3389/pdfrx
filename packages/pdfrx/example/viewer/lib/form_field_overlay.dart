import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'form_editor_controller.dart';

/// Renders interactive Flutter controls over AcroForm fields on a single PDF page.
///
/// Only the individual field bounding boxes accept pointer hits, so areas outside
/// form fields continue to pass scrolling, zooming, and text selection directly
/// to [PdfViewer].
class FormFieldPageOverlay extends StatefulWidget {
  const FormFieldPageOverlay({
    required this.page,
    required this.pageRect,
    required this.controller,
    this.enabled = true,
    super.key,
  });

  final PdfPage page;
  final Rect pageRect;
  final FormEditorController controller;
  final bool enabled;

  @override
  State<FormFieldPageOverlay> createState() => _FormFieldPageOverlayState();
}

class _FormFieldPageOverlayState extends State<FormFieldPageOverlay> {
  @override
  void initState() {
    super.initState();
    _requestLoadIfNeeded();
  }

  @override
  void didUpdateWidget(covariant FormFieldPageOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.page.pageNumber != widget.page.pageNumber ||
        (!oldWidget.page.isLoaded && widget.page.isLoaded) ||
        oldWidget.controller != widget.controller ||
        oldWidget.enabled != widget.enabled) {
      _requestLoadIfNeeded();
    }
  }

  void _requestLoadIfNeeded() {
    if (!widget.enabled || !widget.controller.hasForm || !widget.page.isLoaded) return;
    if (widget.controller.fieldsForPage(widget.page.pageNumber) == null) {
      unawaited(widget.controller.ensurePageLoaded(widget.page.pageNumber));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || !widget.controller.hasForm || !widget.page.isLoaded) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final fields = widget.controller.fieldsForPage(widget.page.pageNumber);
        if (fields == null) {
          _requestLoadIfNeeded();
          return const SizedBox.shrink();
        }
        if (fields.isEmpty) {
          return const SizedBox.shrink();
        }
        final pageScale = widget.page.width > 0 ? widget.pageRect.width / widget.page.width : 1.0;
        return SizedBox.fromSize(
          size: widget.pageRect.size,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              for (final field in fields)
                if (!field.isHidden) _buildFieldWidget(context, field, pageScale),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFieldWidget(BuildContext context, PdfFormField field, double pageScale) {
    final localRect = field.rect
        .toRectInDocument(page: widget.page, pageRect: widget.pageRect)
        .shift(-widget.pageRect.topLeft);
    if (localRect.width <= 1 || localRect.height <= 1) {
      return const Positioned(left: 0, top: 0, width: 0, height: 0, child: SizedBox.shrink());
    }
    final isEditable =
        !field.isReadOnly &&
        switch (field) {
          PdfTextFormField() ||
          PdfCheckBoxFormField() ||
          PdfRadioButtonFormField() ||
          PdfComboBoxFormField() ||
          PdfListBoxFormField() => true,
          PdfPushButtonFormField() || PdfSignatureFormField() || PdfUnknownFormField() => false,
        };

    final missingRequired = widget.controller.isMissingRequired(widget.page.pageNumber, field);
    final baseTooltip = field.alternateName ?? field.name;
    final tooltip = missingRequired && baseTooltip.isNotEmpty
        ? '$baseTooltip (Required)'
        : missingRequired
        ? 'Required'
        : baseTooltip;

    final child = switch (field) {
      PdfTextFormField() when isEditable => _TextFormFieldWidget(
        key: ValueKey('form-text-${widget.page.pageNumber}-${field.annotationIndex}'),
        pageNumber: widget.page.pageNumber,
        field: field,
        rect: localRect,
        pageScale: pageScale,
        controller: widget.controller,
        missingRequired: missingRequired,
      ),
      PdfCheckBoxFormField() when isEditable => _InteractiveFieldBox(
        key: ValueKey('form-check-${widget.page.pageNumber}-${field.annotationIndex}'),
        highlight: widget.controller.highlightFields,
        hasRequiredOutline: missingRequired,
        tooltip: tooltip,
        onTap: () {
          widget.controller.commitActiveTextEdit();
          unawaited(widget.controller.updateField(widget.page.pageNumber, field.copyWith(isChecked: !field.isChecked)));
        },
      ),
      PdfRadioButtonFormField() when isEditable => _InteractiveFieldBox(
        key: ValueKey('form-radio-${widget.page.pageNumber}-${field.annotationIndex}'),
        highlight: widget.controller.highlightFields,
        hasRequiredOutline: missingRequired,
        isCircular: true,
        tooltip: field.alternateName ?? field.exportValue ?? tooltip,
        onTap: () {
          widget.controller.commitActiveTextEdit();
          if (!field.isChecked) {
            unawaited(widget.controller.updateField(widget.page.pageNumber, field.copyWith(isChecked: true)));
          }
        },
      ),
      PdfComboBoxFormField() when isEditable => _ComboBoxFormFieldWidget(
        key: ValueKey('form-combo-${widget.page.pageNumber}-${field.annotationIndex}'),
        pageNumber: widget.page.pageNumber,
        field: field,
        pageScale: pageScale,
        controller: widget.controller,
        missingRequired: missingRequired,
      ),
      PdfListBoxFormField() when isEditable => _ListBoxFormFieldWidget(
        key: ValueKey('form-list-${widget.page.pageNumber}-${field.annotationIndex}'),
        pageNumber: widget.page.pageNumber,
        field: field,
        pageScale: pageScale,
        controller: widget.controller,
        missingRequired: missingRequired,
      ),
      PdfPushButtonFormField() when !field.isReadOnly => _InteractiveFieldBox(
        key: ValueKey('form-btn-${widget.page.pageNumber}-${field.annotationIndex}'),
        highlight: false,
        tooltip: field.alternateName ?? field.name,
        onTap: () => unawaited(widget.controller.activateButton(widget.page.pageNumber, field.annotationIndex)),
      ),
      _ => IgnorePointer(child: _FieldDecorationBox(highlight: widget.controller.highlightFields, readOnly: true)),
    };

    return Positioned.fromRect(rect: localRect, child: child);
  }
}

class _FieldDecorationBox extends StatelessWidget {
  const _FieldDecorationBox({
    required this.highlight,
    this.hovered = false,
    this.hasError = false,
    this.hasRequiredOutline = false,
    this.isCircular = false,
    this.readOnly = false,
    this.child,
  });

  final bool highlight;
  final bool hovered;
  final bool hasError;
  final bool hasRequiredOutline;
  final bool isCircular;
  final bool readOnly;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final bgColor = hasError
        ? const Color(0x28DC2626)
        : hovered
        ? const Color(0x362563EB)
        : !highlight
        ? Colors.transparent
        : readOnly
        ? const Color(0x1464748B)
        : const Color(0x223B82F6);
    final borderColor = hasError
        ? const Color(0xDDDC2626)
        : (highlight && hasRequiredOutline)
        ? const Color(0xCCDC2626)
        : hovered
        ? const Color(0xCC2563EB)
        : !highlight
        ? Colors.transparent
        : readOnly
        ? const Color(0x4464748B)
        : const Color(0x662563EB);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: isCircular ? BorderRadius.circular(999) : BorderRadius.circular(2),
        border: Border.all(
          color: borderColor,
          width: (hovered || hasError || (highlight && hasRequiredOutline)) ? 1.5 : 0.75,
        ),
      ),
      child: child ?? const SizedBox.expand(),
    );
  }
}

class _InteractiveFieldBox extends StatefulWidget {
  const _InteractiveFieldBox({
    required this.highlight,
    required this.onTap,
    this.hasError = false,
    this.hasRequiredOutline = false,
    this.isCircular = false,
    this.cursor = SystemMouseCursors.click,
    this.tooltip,
    this.child,
    super.key,
  });

  final bool highlight;
  final bool hasError;
  final bool hasRequiredOutline;
  final bool isCircular;
  final MouseCursor cursor;
  final String? tooltip;
  final VoidCallback onTap;
  final Widget? child;

  @override
  State<_InteractiveFieldBox> createState() => _InteractiveFieldBoxState();
}

class _InteractiveFieldBoxState extends State<_InteractiveFieldBox> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    Widget box = MouseRegion(
      cursor: widget.cursor,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: _FieldDecorationBox(
          highlight: widget.highlight,
          hovered: _hovered,
          hasError: widget.hasError,
          hasRequiredOutline: widget.hasRequiredOutline,
          isCircular: widget.isCircular,
          child: widget.child,
        ),
      ),
    );
    final tip = widget.tooltip;
    if (tip != null && tip.isNotEmpty) {
      box = Tooltip(message: tip, waitDuration: const Duration(milliseconds: 500), child: box);
    }
    return box;
  }
}

class _TextFormFieldWidget extends StatefulWidget {
  const _TextFormFieldWidget({
    required this.pageNumber,
    required this.field,
    required this.rect,
    required this.pageScale,
    required this.controller,
    this.missingRequired = false,
    super.key,
  });

  final int pageNumber;
  final PdfTextFormField field;
  final Rect rect;
  final double pageScale;
  final FormEditorController controller;
  final bool missingRequired;

  @override
  State<_TextFormFieldWidget> createState() => _TextFormFieldWidgetState();
}

class _TextFormFieldWidgetState extends State<_TextFormFieldWidget> {
  TextEditingController? _textController;
  FocusNode? _focusNode;
  bool _committing = false;

  bool get _isActive {
    final active = widget.controller.activeTextField;
    return active != null &&
        active.pageNumber == widget.pageNumber &&
        active.annotationIndex == widget.field.annotationIndex;
  }

  void _startEditing() {
    _textController?.dispose();
    _focusNode?.dispose();
    _textController = TextEditingController(text: widget.field.value);
    _focusNode = FocusNode(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
          _cancelEditing();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    )..addListener(_onFocusChanged);
    widget.controller.beginTextEdit(widget.pageNumber, widget.field.annotationIndex, onCommit: _commitAndClose);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode?.requestFocus();
    });
  }

  void _onFocusChanged() {
    if (_focusNode != null && !_focusNode!.hasFocus && _isActive && !_committing) {
      _commitAndClose();
    }
  }

  void _cancelEditing() {
    _committing = true;
    widget.controller.endTextEdit(pageNumber: widget.pageNumber, annotationIndex: widget.field.annotationIndex);
    _cleanup();
    _committing = false;
  }

  void _commitAndClose() {
    if (_committing) return;
    _committing = true;
    final nextValue = _textController?.text ?? widget.field.value;
    widget.controller.endTextEdit(pageNumber: widget.pageNumber, annotationIndex: widget.field.annotationIndex);
    _cleanup();
    _committing = false;
    if (nextValue != widget.field.value) {
      unawaited(widget.controller.updateField(widget.pageNumber, widget.field.copyWith(value: nextValue)));
    }
  }

  void _cleanup() {
    _focusNode?.removeListener(_onFocusChanged);
    _focusNode?.dispose();
    _focusNode = null;
    _textController?.dispose();
    _textController = null;
  }

  @override
  void dispose() {
    if (_isActive && _textController != null && _textController!.text != widget.field.value) {
      unawaited(widget.controller.updateField(widget.pageNumber, widget.field.copyWith(value: _textController!.text)));
    }
    _cleanup();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final validationError = widget.controller.validationErrorFor(widget.pageNumber, widget.field.annotationIndex);
    if (!_isActive) {
      final baseLabel = widget.field.alternateName ?? widget.field.name;
      final tip =
          validationError ??
          (widget.missingRequired ? (baseLabel.isNotEmpty ? '$baseLabel (Required)' : 'Required') : baseLabel);
      return _InteractiveFieldBox(
        highlight: widget.controller.highlightFields,
        hasError: validationError != null,
        hasRequiredOutline: widget.missingRequired,
        cursor: SystemMouseCursors.text,
        tooltip: tip,
        onTap: _startEditing,
      );
    }

    final fontSize = widget.field.isMultiline
        ? math.max(9.0, 11.0 * widget.pageScale)
        : math.max(9.0, math.min(widget.rect.height * 0.68, 13.0 * widget.pageScale));

    return TapRegion(
      onTapOutside: (_) => _commitAndClose(),
      child: Material(
        color: Colors.white.withValues(alpha: 0.96),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(2),
          side: const BorderSide(color: Color(0xFF2563EB), width: 1.5),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: math.max(2.0, 3.0 * widget.pageScale)),
          child: Align(
            alignment: widget.field.isMultiline ? Alignment.topLeft : Alignment.centerLeft,
            child: TextField(
              controller: _textController,
              focusNode: _focusNode,
              obscureText: widget.field.isPassword,
              maxLines: widget.field.isMultiline ? null : 1,
              expands: widget.field.isMultiline,
              textInputAction: widget.field.isMultiline ? TextInputAction.newline : TextInputAction.done,
              onSubmitted: widget.field.isMultiline ? null : (_) => _commitAndClose(),
              style: TextStyle(fontSize: fontSize, color: Colors.black87, height: 1.15),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ComboBoxFormFieldWidget extends StatelessWidget {
  const _ComboBoxFormFieldWidget({
    required this.pageNumber,
    required this.field,
    required this.pageScale,
    required this.controller,
    this.missingRequired = false,
    super.key,
  });

  final int pageNumber;
  final PdfComboBoxFormField field;
  final double pageScale;
  final FormEditorController controller;
  final bool missingRequired;

  Future<void> _openPicker(BuildContext context) async {
    controller.commitActiveTextEdit();
    if (field.isEditable) {
      await _showEditableComboDialog(context);
      return;
    }

    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (overlay == null || renderBox == null || !renderBox.hasSize) return;
    final topLeft = renderBox.localToGlobal(Offset.zero, ancestor: overlay);
    final bottomRight = renderBox.localToGlobal(renderBox.size.bottomRight(Offset.zero), ancestor: overlay);
    final position = RelativeRect.fromRect(Rect.fromPoints(topLeft, bottomRight), Offset.zero & overlay.size);

    final selected = await showMenu<int>(
      context: context,
      position: position,
      items: [
        for (final opt in field.options)
          PopupMenuItem<int>(
            value: opt.index,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 20,
                  child: field.selectedIndices.contains(opt.index) ? const Icon(Icons.check, size: 16) : null,
                ),
                const SizedBox(width: 6),
                Flexible(child: Text(opt.label)),
              ],
            ),
          ),
      ],
    );
    if (selected != null) {
      unawaited(controller.updateField(pageNumber, field.copyWith(selectedIndices: [selected])));
    }
  }

  Future<void> _showEditableComboDialog(BuildContext context) async {
    final textController = TextEditingController(text: field.value ?? '');
    try {
      final result = await showDialog<({int? index, String? customText})>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(field.alternateName ?? (field.name.isNotEmpty ? field.name : 'Edit Combo Box')),
          content: SizedBox(
            width: 300,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: textController,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Custom value',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (v) => Navigator.of(context).pop((index: null, customText: v)),
                ),
                if (field.options.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('Or choose an option:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 180),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final opt in field.options)
                          ListTile(
                            dense: true,
                            title: Text(opt.label),
                            trailing: field.selectedIndices.contains(opt.index)
                                ? const Icon(Icons.check, size: 16)
                                : null,
                            onTap: () => Navigator.of(context).pop((index: opt.index, customText: null)),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.of(context).pop((index: null, customText: textController.text)),
              child: const Text('Apply'),
            ),
          ],
        ),
      );
      if (result == null) return;
      if (result.index != null) {
        unawaited(controller.updateField(pageNumber, field.copyWith(selectedIndices: [result.index!])));
      } else if (result.customText != null) {
        unawaited(
          controller.updateField(pageNumber, field.copyWith(selectedIndices: const [], value: result.customText)),
        );
      }
    } finally {
      textController.dispose();
    }
  }

  @override
  Widget build(BuildContext context) => _InteractiveFieldBox(
    highlight: controller.highlightFields,
    hasRequiredOutline: missingRequired,
    tooltip: missingRequired
        ? '${field.alternateName ?? field.name} (Required)'.trim()
        : (field.alternateName ?? field.name),
    onTap: () => unawaited(_openPicker(context)),
    child: Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: EdgeInsets.only(right: math.max(1.0, 2.0 * pageScale)),
        child: Icon(
          Icons.arrow_drop_down,
          size: math.max(10.0, math.min(18.0, 14.0 * pageScale)),
          color: const Color(0x991E3A8A),
        ),
      ),
    ),
  );
}

class _ListBoxFormFieldWidget extends StatefulWidget {
  const _ListBoxFormFieldWidget({
    required this.pageNumber,
    required this.field,
    required this.pageScale,
    required this.controller,
    this.missingRequired = false,
    super.key,
  });

  final int pageNumber;
  final PdfListBoxFormField field;
  final double pageScale;
  final FormEditorController controller;
  final bool missingRequired;

  @override
  State<_ListBoxFormFieldWidget> createState() => _ListBoxFormFieldWidgetState();
}

class _ListBoxFormFieldWidgetState extends State<_ListBoxFormFieldWidget> {
  final ScrollController _scrollController = ScrollController();
  bool _hovered = false;

  double get _itemHeight => math.max(14.0, 16.5 * widget.pageScale);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToSelection());
  }

  void _scrollToSelection() {
    if (!mounted || !_scrollController.hasClients) return;
    if (widget.field.selectedIndices.isEmpty) return;
    final firstIdx = widget.field.selectedIndices.first;
    final target = (firstIdx * _itemHeight).clamp(0.0, _scrollController.position.maxScrollExtent);
    _scrollController.jumpTo(target);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onSelectOption(int optIndex) {
    widget.controller.commitActiveTextEdit();
    final nextSelected = Set<int>.of(widget.field.selectedIndices);
    if (widget.field.isMultiSelect) {
      if (!nextSelected.add(optIndex)) {
        nextSelected.remove(optIndex);
      }
    } else {
      if (nextSelected.length == 1 && nextSelected.contains(optIndex)) return;
      nextSelected
        ..clear()
        ..add(optIndex);
    }
    final sorted = nextSelected.toList()..sort();
    unawaited(widget.controller.updateField(widget.pageNumber, widget.field.copyWith(selectedIndices: sorted)));
  }

  @override
  Widget build(BuildContext context) {
    final highlight = widget.controller.highlightFields;
    final borderColor = (highlight && widget.missingRequired)
        ? const Color(0xCCDC2626)
        : _hovered
        ? const Color(0xCC2563EB)
        : highlight
        ? const Color(0x662563EB)
        : const Color(0x55334155);
    final fontSize = math.max(8.5, 11.0 * widget.pageScale);
    final itemHeight = _itemHeight;
    final selectedSet = widget.field.selectedIndices.toSet();

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Material(
        color: highlight ? const Color(0xFFF0F6FF) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(2),
          side: BorderSide(
            color: borderColor,
            width: (_hovered || (highlight && widget.missingRequired)) ? 1.25 : 0.75,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Scrollbar(
          controller: _scrollController,
          thumbVisibility: _hovered,
          thickness: math.max(3.0, 5.0 * widget.pageScale),
          child: ListView.builder(
            controller: _scrollController,
            padding: EdgeInsets.zero,
            itemExtent: itemHeight,
            itemCount: widget.field.options.length,
            itemBuilder: (context, index) {
              final opt = widget.field.options[index];
              final isSelected = selectedSet.contains(opt.index);
              return InkWell(
                onTap: () => _onSelectOption(opt.index),
                child: Container(
                  color: isSelected ? const Color(0xFF2563EB) : Colors.transparent,
                  padding: EdgeInsets.symmetric(horizontal: math.max(3.0, 5.0 * widget.pageScale)),
                  alignment: Alignment.centerLeft,
                  child: Row(
                    children: [
                      if (widget.field.isMultiSelect) ...[
                        Icon(
                          isSelected ? Icons.check_box : Icons.check_box_outline_blank,
                          size: math.max(10.0, 12.0 * widget.pageScale),
                          color: isSelected ? Colors.white : Colors.black54,
                        ),
                        SizedBox(width: math.max(2.0, 4.0 * widget.pageScale)),
                      ],
                      Expanded(
                        child: Text(
                          opt.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: fontSize,
                            height: 1.1,
                            color: isSelected ? Colors.white : Colors.black87,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
