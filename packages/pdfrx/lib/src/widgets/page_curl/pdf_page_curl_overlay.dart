import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../pdf_paging.dart';
import '../pdf_viewer.dart';
import 'pdf_page_curl_edge_zones.dart';
import 'pdf_page_curl_idle_layer.dart';
import 'pdf_page_curl_stage.dart';

/// Overlay used by [PdfViewer] when [PdfPaging.transition] is
/// [PdfPagingTransition.pageCurl]. Handles 2D corner-drag / wheel page curls
/// with mirrored bleed-through while leaving zoom & text selection to [PdfViewer].
class PdfPageCurlOverlay extends StatefulWidget {
  const PdfPageCurlOverlay({
    super.key,
    required this.controller,
    required this.document,
    required this.backgroundColor,
    this.tapToTurn = false,
    this.edgeFraction = 0.30,
    this.showBookEdge = true,
    this.darkMode,
  });

  final PdfViewerController controller;
  final PdfDocument document;
  final Color backgroundColor;
  final bool tapToTurn;
  final double edgeFraction;
  final bool showBookEdge;
  final PdfDarkModeSettings? darkMode;

  @override
  State<PdfPageCurlOverlay> createState() => _PdfPageCurlOverlayState();
}

class _PdfPageCurlOverlayState extends State<PdfPageCurlOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animController;
  final Map<int, GlobalKey> _pageKeys = {};
  int _topPageNumber = 1;
  int _bottomPageNumber = 1;
  double _curlProgress = 0.0;
  double _verticalBias = 0.78;
  bool _isBottomCurl = true;
  bool _isMiddleDrag = false;
  bool _isTurningForward = true;
  bool _isCurling = false;
  bool _dragArmed = false;
  Rect? _curlRect;
  DateTime _lastWheelFlip = DateTime.fromMillisecondsSinceEpoch(0);

  GlobalKey _keyForPage(int pageNumber) =>
      _pageKeys.putIfAbsent(pageNumber, GlobalKey.new);

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
    )..addListener(() => setState(() => _curlProgress = _animController.value));
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  bool get _isZoomed {
    if (!widget.controller.isReady) return false;
    final viewSize = widget.controller.viewSize;
    final layouts = widget.controller.layout.pageLayouts;
    if (layouts.isEmpty) return false;
    final pageIndex =
        ((widget.controller.pageNumber ?? 1) - 1).clamp(0, layouts.length - 1);
    final pageRect = layouts[pageIndex];
    final zoom = widget.controller.currentZoom;
    return pageRect.width * zoom > viewSize.width + 2.0 ||
        pageRect.height * zoom > viewSize.height + 2.0;
  }

  Rect? _currentPageRect() {
    if (!widget.controller.isReady) return null;
    final layouts = widget.controller.layout.pageLayouts;
    if (layouts.isEmpty) return null;
    final idx =
        ((widget.controller.pageNumber ?? 1) - 1).clamp(0, layouts.length - 1);
    final r = layouts[idx];
    return Rect.fromPoints(
      widget.controller.documentToLocal(r.topLeft),
      widget.controller.documentToLocal(r.bottomRight),
    );
  }

  Future<void> _animateTurn(int targetPage) async {
    final current = widget.controller.pageNumber ?? 1;
    final clamped = targetPage.clamp(1, widget.document.pages.length);
    if (clamped == current || _animController.isAnimating) return;

    final forward = clamped > current;
    setState(() {
      _curlRect = _currentPageRect();
      _isCurling = true;
      _isTurningForward = forward;
      _topPageNumber = forward ? current : clamped;
      _bottomPageNumber = forward ? clamped : current;
      _isBottomCurl = true;
      _isMiddleDrag = false;
      _verticalBias = 0.78;
      _curlProgress = forward ? 0.0 : 1.0;
    });

    _animController.value = _curlProgress;
    await _animController.animateTo(
      forward ? 1.0 : 0.0,
      curve: Curves.easeOutCubic,
    );
    if (!mounted) return;
    await widget.controller.goToPage(pageNumber: clamped, duration: Duration.zero);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (mounted) setState(() => _isCurling = false);
  }

  void _onEdgeDragStart(
    DragStartDetails details,
    BoxConstraints constraints, {
    required bool isLeftEdge,
  }) {
    if (_animController.isAnimating || !widget.controller.isReady) return;
    final current = widget.controller.pageNumber ?? 1;
    final pageCount = widget.document.pages.length;
    final rawBias =
        (details.localPosition.dy / constraints.maxHeight).clamp(0.08, 0.92);
    _isMiddleDrag = rawBias >= 0.35 && rawBias <= 0.65;
    _isBottomCurl = rawBias >= 0.5;
    _verticalBias = _isMiddleDrag ? 0.5 : rawBias;

    if (isLeftEdge && current > 1) {
      _curlRect = _currentPageRect();
      _dragArmed = true;
      _isTurningForward = false;
      _topPageNumber = current - 1;
      _bottomPageNumber = current;
      _curlProgress = 1.0;
    } else if (!isLeftEdge && current < pageCount) {
      _curlRect = _currentPageRect();
      _dragArmed = true;
      _isTurningForward = true;
      _topPageNumber = current;
      _bottomPageNumber = current + 1;
      _curlProgress = 0.0;
    }
  }

  void _onEdgeDragUpdate(
    DragUpdateDetails details,
    BoxConstraints constraints,
  ) {
    if (!_dragArmed && !_isCurling) return;
    final delta = -details.delta.dx / constraints.maxWidth;
    final next = (_curlProgress + delta).clamp(0.0, 1.0);
    final rawTarget =
        (details.localPosition.dy / constraints.maxHeight).clamp(0.08, 0.92);
    final double nextBias;
    if (_isMiddleDrag) {
      nextBias = 0.5;
    } else {
      var candidate = _verticalBias + (rawTarget - _verticalBias) * 0.35;
      if ((candidate - 0.5).abs() < 0.005) {
        candidate = _isBottomCurl ? 0.505 : 0.495;
      }
      nextBias = candidate;
    }
    final movedEnough = _isTurningForward ? next > 0.008 : next < 0.992;
    if (!_isCurling && !movedEnough) {
      _curlProgress = next;
      _verticalBias = nextBias;
      return;
    }
    setState(() {
      _isCurling = true;
      _curlProgress = next;
      _verticalBias = nextBias;
    });
  }

  void _onEdgeDragCancel() {
    _dragArmed = false;
    if (_isCurling && mounted) setState(() => _isCurling = false);
  }

  Future<void> _onEdgeDragEnd(
    DragEndDetails details,
    BoxConstraints constraints,
  ) async {
    _dragArmed = false;
    if (!_isCurling) return;
    final vx = details.velocity.pixelsPerSecond.dx;
    final shouldCommit = _isTurningForward
        ? (_curlProgress > 0.28 || vx < -300)
        : (_curlProgress < 0.72 || vx > 300);

    _animController.value = _curlProgress;
    final targetVal =
        shouldCommit ? (_isTurningForward ? 1.0 : 0.0) : (_isTurningForward ? 0.0 : 1.0);
    final sim = SpringSimulation(
      const SpringDescription(mass: 1.0, stiffness: 280.0, damping: 26.0),
      _curlProgress,
      targetVal,
      (-vx / constraints.maxWidth).clamp(-4.0, 4.0),
    );
    await _animController.animateWith(sim);
    if (!mounted) return;

    if (shouldCommit) {
      final dest = _isTurningForward ? _bottomPageNumber : _topPageNumber;
      await widget.controller.goToPage(pageNumber: dest, duration: Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    if (mounted) setState(() => _isCurling = false);
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        HardwareKeyboard.instance.isControlPressed ||
        _animController.isAnimating ||
        _isZoomed) {
      return;
    }
    final now = DateTime.now();
    if (now.difference(_lastWheelFlip).inMilliseconds < 350) return;
    _lastWheelFlip = now;
    final current = widget.controller.pageNumber ?? 1;
    if (event.scrollDelta.dy > 0 && current < widget.document.pages.length) {
      _animateTurn(current + 1);
    } else if (event.scrollDelta.dy < 0 && current > 1) {
      _animateTurn(current - 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = widget.darkMode != null;
    final pageCount = widget.document.pages.length;
    final current = widget.controller.pageNumber ?? 1;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: _onPointerSignal,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final edgeWidth = (constraints.maxWidth * widget.edgeFraction)
              .clamp(56.0, constraints.maxWidth * 0.45);
          final pageRect = _currentPageRect();
          final warmSize = pageRect?.size ?? constraints.biggest;
          return Stack(
            fit: StackFit.expand,
            children: [
              if (!_isCurling)
                PdfPageCurlIdleLayer(
                  document: widget.document,
                  currentPage: current,
                  pageCount: pageCount,
                  showBookEdge: widget.showBookEdge,
                  isZoomed: _isZoomed,
                  isDark: isDark,
                  pageRect: pageRect,
                  warmSize: warmSize,
                  keyForPage: _keyForPage,
                  darkMode: widget.darkMode,
                ),
              if (_isCurling)
                ColoredBox(
                  color: widget.backgroundColor,
                  child: PdfPageCurlStage(
                    document: widget.document,
                    topPage: _topPageNumber,
                    bottomPage: _bottomPageNumber,
                    topKey: _keyForPage(_topPageNumber),
                    bottomKey: _keyForPage(_bottomPageNumber),
                    progress: _curlProgress,
                    verticalBias: _verticalBias,
                    isBottomCurl: _isBottomCurl,
                    isDark: isDark,
                    showBookEdge: widget.showBookEdge && !_isZoomed,
                    hasPrevious: current > 1,
                    hasNext: current < pageCount,
                    darkMode: widget.darkMode,
                    pageRect: _curlRect,
                  ),
                ),
              if (!_isZoomed)
                PdfPageCurlEdgeZones(
                  edgeWidth: edgeWidth,
                  canTurnPrevious: current > 1,
                  canTurnNext: current < pageCount,
                  tapToTurn: widget.tapToTurn,
                  onTapPrevious: () => _animateTurn(current - 1),
                  onTapNext: () => _animateTurn(current + 1),
                  onLeftPanStart: (d) =>
                      _onEdgeDragStart(d, constraints, isLeftEdge: true),
                  onRightPanStart: (d) =>
                      _onEdgeDragStart(d, constraints, isLeftEdge: false),
                  onPanUpdate: (d) => _onEdgeDragUpdate(d, constraints),
                  onPanEnd: (d) => _onEdgeDragEnd(d, constraints),
                  onPanCancel: _onEdgeDragCancel,
                ),
            ],
          );
        },
      ),
    );
  }
}
