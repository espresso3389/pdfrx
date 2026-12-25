// ignore_for_file: public_member_api_docs
part of '../pdf_viewer.dart';

extension _PdfViewerNavigation on _PdfViewerState {
  /// [PdfViewerParams.paging]; null in continuous mode, which does not snap.
  PdfPaging? get _paging => widget.params.paging;

  /// Whether the viewer shows one page (spread) at a time; see [PdfViewerParams.paging].
  bool get _isPaged => widget.params.paging != null;

  /// (Re)starts the settle timer (paged mode). Called on every matrix change while a snap is
  /// pending, so the snap runs only once the view has been still for [PdfPaging.settleDelay]
  /// (after drag, fling inertia, wheel scrolling or pinch).
  void _scheduleSettle() {
    final paging = _paging;
    _settleTimer?.cancel();
    if (paging == null) {
      _settlePending = false;
      _confinedSpread = null;
      return;
    }
    _settleTimer = Timer(paging.settleDelay, _settle);
  }

  void _settle() {
    _settleTimer = null;
    final paging = _paging;
    if (!mounted ||
        !_settlePending ||
        paging == null ||
        paging.transition == PdfPagingTransition.pageCurl ||
        !widget.params.isVisible) {
      return;
    }
    // Still moving; the next matrix change or interaction end reschedules.
    if (_isInteractionGoingOn ||
        _animController.isAnimating ||
        _interactiveViewerState?.hasActiveAnimations == true ||
        _selPartMoving != _TextSelectionPart.none) {
      return;
    }
    _settlePending = false;
    _confinedSpread = null;
    final layout = _layout;
    final pinchedSpread = _pinchedSpread;
    _pinchedSpread = null;
    _pinchContinues = false;
    final destination = _calcSettleMatrix(
      pageNumber: layout != null && pinchedSpread != null && pinchedSpread < layout.spreads.length
          ? layout.spreads[pinchedSpread].firstPageNumber
          : null,
    );
    if (destination != null) unawaited(_goTo(destination, duration: paging.duration));
  }

  double _startOf(Rect r, bool vertical) => vertical ? r.top : r.left;
  double _endOf(Rect r, bool vertical) => vertical ? r.bottom : r.right;
  double _lengthOf(Rect r, bool vertical) => vertical ? r.height : r.width;

  /// The spread's bounds with [PdfPageLayout.margin] on the primary-axis ends.
  ///
  /// In paged mode ([PdfViewerParams.paging]), a negative [PdfViewerParams.boundaryMargin] trims that
  /// margin, as it trims the margin around the document: each spread is shown like a document of its
  /// own, so a zoomed-in page stops at the same distance from the view on every side, not only on
  /// the sides that are document edges. It never trims more than the margin (the page itself is not
  /// cut off), and a positive boundary margin is not added between spreads, where it would reach
  /// into the neighbors.
  Rect _spreadArea(PdfPageLayout layout, int index, bool vertical) {
    final b = layout.spreadBounds[index];
    final m = layout.margin;
    final boundaryMargin = _isPaged ? widget.params.boundaryMargin : null;
    double trimmed(double value) => value.isFinite ? value.clamp(-m, 0.0) : 0.0;
    return vertical
        ? Rect.fromLTRB(
            b.left,
            b.top - m - trimmed(boundaryMargin?.top ?? 0),
            b.right,
            b.bottom + m + trimmed(boundaryMargin?.bottom ?? 0),
          )
        : Rect.fromLTRB(
            b.left - m - trimmed(boundaryMargin?.left ?? 0),
            b.top,
            b.right + m + trimmed(boundaryMargin?.right ?? 0),
            b.bottom,
          );
  }

  /// Index of the spread that is the most visible in [view] along the primary axis, or -1.
  ///
  /// In paged mode ([PdfViewerParams.paging]), the spread slots are compared, so the gaps between pages
  /// count towards the nearest spread.
  int _mostVisibleSpread(PdfPageLayout layout, Rect view) {
    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    final viewStart = _startOf(view, vertical);
    final viewEnd = _endOf(view, vertical);
    var best = -1;
    var bestVisible = 0.0;
    for (var i = 0; i < layout.spreads.length; i++) {
      final area = _isPaged ? layout.spreadSlots[i] : _spreadArea(layout, i, vertical);
      final visible = min(_endOf(area, vertical), viewEnd) - max(_startOf(area, vertical), viewStart);
      if (visible > bestVisible) {
        best = i;
        bestVisible = visible;
      }
    }
    return best;
  }

  /// Whether the spread (with margins) fits in [view] along the primary axis.
  bool _spreadFits(PdfPageLayout layout, int index, Rect view, {double? zoom}) {
    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    return _lengthOf(_spreadArea(layout, index, vertical), vertical) <=
        _lengthOf(view, vertical) + 0.5 / (zoom ?? _currentZoom);
  }

  /// Matrix that moves the view of [base] (the current matrix by default) along the primary axis by
  /// [delta] (document units), or null if the move is less than half a pixel.
  Matrix4? _calcMatrixShiftedAlongPrimaryAxis(double delta, bool vertical, {Matrix4? base}) {
    final viewSize = _viewSize;
    if (viewSize == null) return null;
    final zoom = base?.zoom ?? _currentZoom;
    if (delta.abs() <= 0.5 / zoom) return null;
    final center = base != null ? base.calcVisibleRect(viewSize).center : _visibleRect.center;
    return _calcMatrixFor(
      vertical ? center.translate(0, delta) : center.translate(delta, 0),
      zoom: zoom,
      viewSize: viewSize,
    );
  }

  /// Matrix that shows the spread at [index] at the current zoom: centered if it fits in the view,
  /// otherwise with its start (or end, if [fromEnd]) aligned with the view.
  Matrix4? _calcMatrixToShowSpread(PdfPageLayout layout, int index, {bool fromEnd = false}) {
    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    final view = _visibleRect;
    final area = _spreadArea(layout, index, vertical);
    final double delta;
    if (_spreadFits(layout, index, view)) {
      delta =
          (_startOf(area, vertical) + _endOf(area, vertical)) / 2 -
          (_startOf(view, vertical) + _endOf(view, vertical)) / 2;
    } else if (fromEnd) {
      delta = _endOf(area, vertical) - _endOf(view, vertical);
    } else {
      delta = _startOf(area, vertical) - _startOf(view, vertical);
    }
    return _calcMatrixShiftedAlongPrimaryAxis(delta, vertical);
  }

  /// Calculates the matrix that snaps the view of [base] (the current matrix by default) to a page
  /// (or spread) boundary, or null if no snap is needed. See [PdfPaging] for the rules.
  ///
  /// With [pageNumber], the spread of that page is snapped to instead of the most visible one.
  Matrix4? _calcSettleMatrix({Matrix4? base, int? pageNumber}) {
    final layout = _layout;
    final viewSize = _viewSize;
    if (layout == null || viewSize == null || layout.pageLayouts.isEmpty || viewSize.isEmpty) return null;
    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    final view = base != null ? base.calcVisibleRect(viewSize) : _visibleRect;
    final zoom = base?.zoom ?? _currentZoom;
    final pageSpread = pageNumber != null ? layout.spreadIndexOf(pageNumber) : -1;
    final index = pageSpread >= 0 ? pageSpread : _mostVisibleSpread(layout, view);
    if (index < 0) return null;
    final area = _spreadArea(layout, index, vertical);
    final viewStart = _startOf(view, vertical);
    final viewEnd = _endOf(view, vertical);
    Matrix4? shift(double delta) => _calcMatrixShiftedAlongPrimaryAxis(delta, vertical, base: base);

    if (_spreadFits(layout, index, view, zoom: zoom)) {
      return shift((_startOf(area, vertical) + _endOf(area, vertical)) / 2 - (viewStart + viewEnd) / 2);
    }
    // Larger than the view (zoomed in): only align an edge that is visible.
    if (_startOf(area, vertical) > viewStart) return shift(_startOf(area, vertical) - viewStart);
    if (_endOf(area, vertical) < viewEnd) return shift(_endOf(area, vertical) - viewEnd);
    return null; // inside a page larger than the view
  }

  /// In paged mode ([PdfViewerParams.paging]), snaps the destination of a programmatic move such as
  /// [PdfViewerController.goToDest] to a page, so that it lands where a user scroll would settle.
  ///
  /// [pageNumber] is the page the move targets, if known: its spread is snapped to, so that the
  /// target stays in view even if a neighbor is more visible at the destination.
  Matrix4? _snapDestination(Matrix4? destination, {int? pageNumber}) {
    if (destination == null || _paging == null || _selPartMoving != _TextSelectionPart.none) {
      return destination;
    }
    return _calcSettleMatrix(base: destination, pageNumber: pageNumber) ?? destination;
  }

  /// With [PdfViewerParams.scrollPhysics], the inner InteractiveViewer computes the pan boundaries;
  /// this narrows them to the confined spread (see [_confinedSpread]), or returns null to use the
  /// default boundaries.
  Rect? _scrollPhysicsBoundaryRect() {
    final confined = _confinedSpread;
    final layout = _layout;
    // A pinch has ended below the min scale: the snap-back lands on the spread it started on.
    final pinchedSpread = _pinchedSpread;
    final viewSize = _viewSize;
    if (pinchedSpread != null &&
        _interactionStartRect == null &&
        _isScaleOverscrolled &&
        layout != null &&
        viewSize != null &&
        pinchedSpread < layout.spreads.length) {
      // What the view shows of this spread once the zoom is back at the min scale: the spread
      // centered, or all of it if it is longer than the view, as the settle snap would leave it.
      // ([PdfPageLayout.spreadSlots] is not used: it is derived from the gaps between the spreads and
      // is off-center when neighboring spreads differ in length.)
      final vertical = layout.effectivePrimaryAxis == Axis.vertical;
      final area = _spreadArea(layout, pinchedSpread, vertical);
      final viewLength = _lengthOf(Offset.zero & viewSize, vertical) / _layoutMetrics.minScale;
      final length = max(_lengthOf(area, vertical), viewLength);
      final center = (_startOf(area, vertical) + _endOf(area, vertical)) / 2;
      // Across the scroll axis, the usual bounds: the document with the boundary margin.
      final margin = widget.params.boundaryMargin ?? EdgeInsets.zero;
      final documentRect = Offset.zero & layout.documentSize;
      final bounds = margin.containsInfinite ? documentRect : margin.inflateRect(documentRect);
      // Along the scroll axis, keep that range inside the bounds too (the first and last spreads).
      var start = center - length / 2;
      final boundsStart = _startOf(bounds, vertical);
      final boundsEnd = _endOf(bounds, vertical);
      if (length <= boundsEnd - boundsStart) start = start.clamp(boundsStart, boundsEnd - length);
      return vertical
          ? Rect.fromLTRB(bounds.left, start, bounds.right, start + length)
          : Rect.fromLTRB(start, bounds.top, start + length, bounds.bottom);
    }
    if (confined == null || layout == null || !_isPaged || confined >= layout.spreads.length) return null;
    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    final boundaryMargin = widget.params.boundaryMargin ?? EdgeInsets.zero;
    final docRect = Offset.zero & layout.documentSize;
    final base = boundaryMargin.containsInfinite ? docRect : boundaryMargin.inflateRect(docRect);
    final area = _spreadArea(layout, confined, vertical);
    return vertical
        ? Rect.fromLTRB(base.left, max(base.top, area.top), base.right, min(base.bottom, area.bottom))
        : Rect.fromLTRB(max(base.left, area.left), base.top, min(base.right, area.right), base.bottom);
  }

  /// Whether a pinch has the zoom below the min scale (the scale overscroll of bouncing physics).
  bool get _isScaleOverscrolled => _currentZoom < _layoutMetrics.minScale * 0.999;

  /// In paged mode ([PdfViewerParams.paging]), the only spread to show, or null to show every
  /// visible page.
  ///
  /// The spread slots hide the neighbor spreads only down to the home zoom. While a pinch has the
  /// zoom below the min scale, the view is longer than a slot and the neighbors would show; they are
  /// hidden then (neither painted, nor given link or overlay widgets), so zooming out shows the
  /// pinched spread alone. At any other time every visible page is shown, so that a drag or a page
  /// turn shows the neighbor sliding in.
  int? get _soleSpreadToShow => _isPaged && _isScaleOverscrolled ? _pinchedSpread : null;

  /// Sets [_confinedSpread] for the current view of a paged layout, if it is zoomed in.
  void _updateConfinedSpread() {
    final layout = _layout;
    _confinedSpread = null;
    if (layout == null || !_isPaged || _viewSize == null || layout.pageLayouts.isEmpty) return;
    final index = _mostVisibleSpread(layout, _visibleRect);
    if (index >= 0 && !_spreadFits(layout, index, _visibleRect)) _confinedSpread = index;
  }

  void _onInteractionUpdate(ScaleUpdateDetails details) {
    final layout = _layout;
    final startView = _interactionStartRect;
    final startZoom = _interactionStartZoom;
    if (_isPaged && _pinchedSpread == null && layout != null && startView != null && startZoom != null) {
      if ((_currentZoom - startZoom).abs() > startZoom * 0.01) {
        final index = _mostVisibleSpread(layout, startView);
        if (index >= 0) _pinchedSpread = index;
      }
    }
    widget.params.onInteractionUpdate?.call(details);
  }

  /// Turns to the adjacent spread in paged mode ([PdfViewerParams.paging]) ([direction] is 1 or -1) and
  /// animates there. Returns false if there is no spread in that direction.
  bool _turnPage(PdfPageLayout layout, int from, int direction, PdfPaging paging) {
    final target = from + direction;
    if (target < 0 || target >= layout.spreads.length) return false;
    _turnPageTo(layout, target, paging, fromEnd: direction < 0);
    return true;
  }

  void _turnPageTo(PdfPageLayout layout, int target, PdfPaging paging, {bool fromEnd = false}) {
    _settleTimer?.cancel();
    _settlePending = false;
    _confinedSpread = null;
    _pinchedSpread = null;
    _pinchContinues = false;
    final destination = _calcMatrixToShowSpread(layout, target, fromEnd: fromEnd);
    // The inner InteractiveViewer starts the fling inertia right after onInteractionEnd returns.
    scheduleMicrotask(() {
      if (!mounted) return;
      _stopInteractiveViewerAnimation();
      if (destination != null) unawaited(_goTo(destination, duration: paging.duration));
    });
  }

  /// Page turning when a pan gesture ends in paged mode ([PdfViewerParams.paging]). Returns true if
  /// handled; see [PdfPaging] for the rules.
  bool _turnPageOnInteractionEnd(ScaleEndDetails details) {
    final startView = _interactionStartRect;
    final startZoom = _interactionStartZoom;
    _interactionStartRect = null;
    _interactionStartZoom = null;

    final paging = _paging;
    final layout = _layout;
    if (paging == null ||
        paging.transition == PdfPagingTransition.pageCurl ||
        startView == null ||
        startZoom == null ||
        layout == null ||
        !_isPaged ||
        layout.pageLayouts.isEmpty ||
        !widget.params.isVisible ||
        _selPartMoving != _TextSelectionPart.none) {
      return false;
    }
    final zoom = _currentZoom;
    if ((zoom - startZoom).abs() > startZoom * 0.01) return false; // pinch-zoom; snapped on settle
    // A pinch that has not settled yet (see [_pinchedSpread]): the finger still down after the other
    // has lifted is not a drag or a flick, however it moves while lifting; and a page turn would
    // cancel the snap-back of the scale.
    if (_pinchedSpread != null) return false;

    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    final startIndex = _mostVisibleSpread(layout, startView);
    if (startIndex < 0) return false;

    final view = _visibleRect;
    final velocity = details.velocity.pixelsPerSecond;
    final primaryVelocity = vertical ? velocity.dy : velocity.dx;
    final crossVelocity = vertical ? velocity.dx : velocity.dy;
    final isFling = primaryVelocity.abs() >= paging.flingVelocity && primaryVelocity.abs() >= crossVelocity.abs();
    // Content follows the finger, so the view moves against the velocity.
    final direction = primaryVelocity < 0 ? 1 : -1;

    if (!_spreadFits(layout, startIndex, startView)) {
      // Zoomed in: panning stops at the page edge; a fling that starts there turns the page.
      if (!isFling) return false;
      final area = _spreadArea(layout, startIndex, vertical);
      final tolerance = 2 / zoom;
      final atEdge = direction > 0
          ? _endOf(startView, vertical) >= _endOf(area, vertical) - tolerance
          : _startOf(startView, vertical) <= _startOf(area, vertical) + tolerance;
      if (!atEdge) return false;
      return _turnPage(layout, startIndex, direction, paging);
    }

    int target;
    if (isFling) {
      final moved = _startOf(view, vertical) - _startOf(startView, vertical);
      // A flick against the drag returns to the starting spread.
      target = moved * direction < 0 ? startIndex : (startIndex + direction).clamp(0, layout.spreads.length - 1);
    } else {
      // The spread that is more than half visible.
      target = _mostVisibleSpread(layout, view);
      if (target < 0) target = startIndex;
    }
    _turnPageTo(layout, target, paging, fromEnd: target < startIndex);
    return true;
  }

  /// Wheel bursts: wheel events less than this apart belong to one gesture.
  static const _wheelBurstGap = Duration(milliseconds: 200);

  /// Wheel delta (logical pixels) that turns one page; a mouse wheel notch is usually 100 or more.
  static const _wheelDeltaPerPage = 50.0;

  /// Mouse wheel / trackpad scrolling in paged mode ([PdfViewerParams.paging]). Returns true if [delta]
  /// (content movement in view pixels) was consumed.
  ///
  /// * Mouse wheel ([trackpad] false): each notch turns one spread; notches during the turn
  ///   animation turn further.
  /// * Trackpad (web): each swipe (including its momentum) turns one spread.
  /// * When zoomed in, it scrolls within the spread instead, and turns only if the burst of wheel
  ///   events started at the spread's edge.
  bool _onPagedWheel(Offset delta, {required bool trackpad}) {
    final layout = _layout;
    final paging = _paging;
    if (layout == null || !_isPaged || paging == null || _viewSize == null || layout.pageLayouts.isEmpty) {
      return false;
    }
    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    final primaryDelta = vertical ? delta.dy : delta.dx;
    final isNewBurst = _wheelBurstTimer == null;
    _wheelBurstTimer?.cancel();
    _wheelBurstTimer = Timer(_wheelBurstGap, () {
      _wheelBurstTimer = null;
      _wheelBurstTurns = null;
      _wheelTargetSpread = null;
      _wheelAccumulated = 0;
    });
    if (primaryDelta.abs() < 0.01) return _wheelBurstTurns != false;
    final direction = primaryDelta < 0 ? 1 : -1;

    if (_wheelBurstTurns == null) {
      final view = _visibleRect;
      final index = _mostVisibleSpread(layout, view);
      if (index < 0) return false;
      if (_spreadFits(layout, index, view)) {
        _wheelBurstTurns = true;
      } else {
        // Zoomed in: turn only if the burst starts at the edge; otherwise scroll within the spread.
        final area = _spreadArea(layout, index, vertical);
        final tolerance = 2 / _currentZoom;
        final atEdge = direction > 0
            ? _endOf(view, vertical) >= _endOf(area, vertical) - tolerance
            : _startOf(view, vertical) <= _startOf(area, vertical) + tolerance;
        _confinedSpread = index;
        if (!atEdge) {
          if (isNewBurst) _wheelBurstTurns = false;
          return false;
        }
        _wheelBurstTurns = true;
        // A zoomed-in page is scrolled after the turn, so the rest of the burst only turns once.
        _turnPage(layout, index, direction, paging);
        _wheelTargetSpread = -1;
        return true;
      }
    }
    if (_wheelBurstTurns == false) return false;
    if (_wheelTargetSpread == -1) return true; // turned once while zoomed in; ignore the rest

    // A trackpad turns one spread per swipe; ignore the rest of it (and its momentum).
    if (trackpad && _wheelTargetSpread != null) return true;

    if (_wheelAccumulated * primaryDelta < 0) _wheelAccumulated = 0; // direction changed
    _wheelAccumulated += primaryDelta;
    if (_wheelAccumulated.abs() < _wheelDeltaPerPage) return true;
    _wheelAccumulated = 0;
    final from = _wheelTargetSpread ?? _mostVisibleSpread(layout, _visibleRect);
    if (from < 0) return false;
    final target = from + direction;
    if (target < 0 || target >= layout.spreads.length) return true;
    _wheelTargetSpread = target;
    _turnPageTo(layout, target, paging, fromEnd: direction < 0);
    return true;
  }

  /// Web trackpad scroll events (which the inner InteractiveViewer would otherwise pan by).
  bool _onTrackpadScroll(PointerScrollEvent event) => _onPagedWheel(-event.scrollDelta, trackpad: true);

  void _beginUserScroll() {
    _stopInteractiveViewerAnimation();
    _interactionDelegate?.stop();
    _startInteraction();
    _confinedSpread = null;
    _isUserScrolling = true;
  }

  void _endUserScroll() {
    if (!_isUserScrolling) return;
    _isUserScrolling = false;
    _stopInteraction();
    if (widget.params.onAnimationEnd != null) _scheduleAnimationEndCheck();
  }

  void _onInteractionEnd(ScaleEndDetails details) {
    widget.params.onInteractionEnd?.call(details);
    _turnPageOnInteractionEnd(details);
    _pinchContinues = _pinchedSpread != null && details.pointerCount > 0;
    _stopInteraction();
    if (widget.params.onAnimationEnd != null) _scheduleAnimationEndCheck();
  }

  void _onInteractionStart(ScaleStartDetails details) {
    _interactionDelegate?.stop(); // Stop physics when user touches
    _startInteraction();
    // A new gesture, unless it is the rest of a pinch or interrupts its snap-back.
    if (!_pinchContinues && !_isScaleOverscrolled) _pinchedSpread = null;
    if (_viewSize != null) {
      _interactionStartRect = _visibleRect;
      _interactionStartZoom = _currentZoom;
      _updateConfinedSpread();
    }
    // Keep the focus where it is when the viewer or a widget inside it, such as a text field in a
    // page overlay, already has it; requesting it here would take it from that widget.
    if (_getFocusNode()?.hasFocus != true) _requestFocus();
    widget.params.onInteractionStart?.call(details);
  }

  bool _onKey(PdfViewerKeyHandlerParams params, LogicalKeyboardKey key, bool isRealKeyPress) {
    final result = widget.params.onKey?.call(params, key, isRealKeyPress);
    if (result != null) {
      return result;
    }
    // NOTE: repeatInterval should be shorter than the actual key repeat interval of the platform
    // because the animation should finish before the next key event.
    const repeatInterval = Duration(milliseconds: 100);
    switch (key) {
      case LogicalKeyboardKey.pageUp:
        _goToPage(pageNumber: (_gotoTargetPageNumber ?? _pageNumber!) - 1, duration: repeatInterval);
        return true;
      case LogicalKeyboardKey.pageDown:
        _goToPage(pageNumber: (_gotoTargetPageNumber ?? _pageNumber!) + 1, duration: repeatInterval);
        return true;
      case LogicalKeyboardKey.space:
        final move = HardwareKeyboard.instance.isShiftPressed ? -1 : 1;
        _goToPage(pageNumber: (_gotoTargetPageNumber ?? _pageNumber!) + move, duration: repeatInterval);
        return true;
      case LogicalKeyboardKey.home:
        _goToPage(pageNumber: 1, duration: repeatInterval);
        return true;
      case LogicalKeyboardKey.end:
        _goToPage(pageNumber: _document!.pages.length, anchor: widget.params.pageAnchorEnd, duration: repeatInterval);
        return true;
      case LogicalKeyboardKey.equal:
        if (isCommandKeyPressed) {
          _zoomUp(duration: repeatInterval);
          return true;
        }
      case LogicalKeyboardKey.minus:
        if (isCommandKeyPressed) {
          _zoomDown(duration: repeatInterval);
          return true;
        }
      case LogicalKeyboardKey.arrowDown:
        _goToManipulated((m) => m.translateByDouble(0.0, -widget.params.scrollByArrowKey, 0, 1));
        return true;
      case LogicalKeyboardKey.arrowUp:
        _goToManipulated((m) => m.translateByDouble(0.0, widget.params.scrollByArrowKey, 0, 1));
        return true;
      case LogicalKeyboardKey.arrowLeft:
        _goToManipulated((m) => m.translateByDouble(widget.params.scrollByArrowKey, 0.0, 0, 1));
        return true;
      case LogicalKeyboardKey.arrowRight:
        _goToManipulated((m) => m.translateByDouble(-widget.params.scrollByArrowKey, 0.0, 0, 1));
        return true;
      case LogicalKeyboardKey.keyA:
        if (isCommandKeyPressed) {
          selectAllText();
          return true;
        }
      case LogicalKeyboardKey.keyC:
        if (isCommandKeyPressed) {
          _copyTextSelection();
          return true;
        }
    }
    return false;
  }

  void _goToManipulated(void Function(Matrix4 m) manipulate) {
    final m = _txController.value.clone();
    manipulate(m);
    _txController.value = _makeMatrixInSafeRange(m, forceClamp: true);
  }

  bool _ignoresWheelDelta(PointerScrollEvent event) =>
      HardwareKeyboard.instance.isControlPressed && !widget.params.scaleEnabled;

  void _onWheelDelta(PointerScrollEvent event) {
    if (_ignoresWheelDelta(event) ||
        (!HardwareKeyboard.instance.isControlPressed && _isPageCurlMode && !_isPageCurlZoomedIn)) {
      return;
    }

    _startInteraction();
    try {
      // Handle Ctrl+wheel for zooming
      // NOTE: On Flutter Web on Windows, Ctrl+wheel is handled by Flutter engine and it never gets here; and if
      // you set scrollPhysics to non-null, it causes layout issue on zooming out (see #547).
      if (HardwareKeyboard.instance.isControlPressed) {
        // NOTE: I believe that either only dx or dy is set, but I don't know which one is guaranteed to be set.
        // So, I just add both values.
        var zoomFactor = -(event.scrollDelta.dx + event.scrollDelta.dy) / 120.0;
        final rawScaleFactor = pow(1.2, zoomFactor).toDouble();

        final dampening = widget.params.scaleByPointerScale;
        final scaleFactor = (rawScaleFactor - 1.0) * dampening + 1.0;

        // NOTE: _onWheelDelta may be called from other widget's context and localPosition may be incorrect.
        _interactionDelegate?.zoom(scaleFactor, _controller!.globalToLocal(event.position)!, _layoutMetrics);
        return;
      }

      final scrollMultiplier = widget.params.scrollByMouseWheel ?? 1.0;

      var rawDx = -event.scrollDelta.dx;
      var rawDy = -event.scrollDelta.dy;

      // Shift + Vertical Scroll = Horizontal Scroll
      // Standard behavior for desktop applications
      if (HardwareKeyboard.instance.isShiftPressed && rawDy != 0 && rawDx == 0) {
        rawDx = rawDy;
        rawDy = 0;
      }

      final dx = rawDx * scrollMultiplier;
      final dy = rawDy * scrollMultiplier;

      final Offset delta;
      // If the parameter forces horizontal scrolling, we swap the axes.
      // Note: If user held SHIFT (already swapped to horizontal), this swap
      // effectively turns it back to vertical, which is generally acceptable
      // (axis inversion) if the user explicitly configured this param.
      if (widget.params.scrollHorizontallyByMouseWheel) {
        delta = Offset(dy, dx);
      } else {
        delta = Offset(dx, dy);
      }

      // Page turning uses the raw wheel delta, not the scroll speed set by scrollByMouseWheel.
      if (_onPagedWheel(scrollMultiplier == 0 ? delta : delta / scrollMultiplier, trackpad: false)) return;
      _interactionDelegate?.pan(delta, _layoutMetrics);
    } finally {
      _stopInteraction();
    }
  }

  void _onPointerScale(PointerScaleEvent event) {
    if (!widget.params.scaleEnabled) {
      return;
    }

    _startInteraction();
    try {
      final dampening = widget.params.scaleByPointerScale;
      final scaleFactor = (event.scale - 1.0) * dampening + 1.0;
      _interactionDelegate?.zoom(scaleFactor, event.localPosition, _layoutMetrics);
    } finally {
      _stopInteraction();
    }
  }

  /// Restrict matrix to the safe range.
  Matrix4 _makeMatrixInSafeRange(Matrix4 newValue, {bool forceClamp = false, PdfPageAnchor? anchor}) {
    // Without a layout there is nothing to clamp to, e.g. while a replaced document is laid out again.
    if (_layout == null || _viewSize == null || (!forceClamp && widget.params.scrollPhysics != null)) return newValue;
    if (widget.params.normalizeMatrix != null) {
      return widget.params.normalizeMatrix!(newValue, _viewSize!, _layout!, _controller);
    }
    return _calcMatrixForClampedToNearestBoundary(newValue, viewSize: _viewSize!, anchor: anchor);
  }

  /// Calculate matrix to center the specified position.
  Matrix4 _calcMatrixFor(Offset position, {required double zoom, required Size viewSize}) {
    final hw = viewSize.width / 2;
    final hh = viewSize.height / 2;
    return Matrix4.compose(
      vec.Vector3(-position.dx * zoom + hw, -position.dy * zoom + hh, 0),
      vec.Quaternion.identity(),
      vec.Vector3(
        zoom,
        zoom,
        zoom, // setting zoom of 1 on z caused a call to Matrix4.getMaxScaleOnAxis() to return 1 even when x and y are < 1
      ),
    );
  }

  Matrix4 _calcMatrixForRect(Rect rect, {double? zoomMax, double? margin}) {
    margin ??= 0;
    var zoom = min((_viewSize!.width - margin * 2) / rect.width, (_viewSize!.height - margin * 2) / rect.height);
    if (!zoom.isFinite) zoom = _currentZoom;
    if (zoomMax != null && zoom > zoomMax) zoom = zoomMax;
    return _calcMatrixFor(rect.center, zoom: zoom, viewSize: _viewSize!);
  }

  Matrix4 _calcMatrixForArea({
    required Rect rect,
    double? zoomMax,
    double? margin,
    PdfPageAnchor? anchor,
    double? startZoom,
  }) => _calcMatrixForRect(
    _calcRectForArea(rect: rect, anchor: anchor ?? widget.params.pageAnchor, startZoom: startZoom),
    zoomMax: zoomMax,
    margin: margin,
  );

  /// The function calculate the rectangle which should be shown in the view.
  Rect _calcRectForArea({required Rect rect, required PdfPageAnchor anchor, double? startZoom}) {
    final viewSize = startZoom == null ? _visibleRect.size : _viewSize! / startZoom;
    final w = min(rect.width, viewSize.width);
    final h = min(rect.height, viewSize.height);
    switch (anchor) {
      case PdfPageAnchor.top:
        return Rect.fromLTWH(rect.left, rect.top, rect.width, h);
      case PdfPageAnchor.left:
        return Rect.fromLTWH(rect.left, rect.top, w, rect.height);
      case PdfPageAnchor.right:
        return Rect.fromLTWH(rect.right - w, rect.top, w, rect.height);
      case PdfPageAnchor.bottom:
        return Rect.fromLTWH(rect.left, rect.bottom - h, rect.width, h);
      case PdfPageAnchor.topLeft:
        return Rect.fromLTWH(rect.left, rect.top, viewSize.width, viewSize.height);
      case PdfPageAnchor.topCenter:
        return Rect.fromLTWH(rect.topCenter.dx - w / 2, rect.top, viewSize.width, viewSize.height);
      case PdfPageAnchor.topRight:
        return Rect.fromLTWH(rect.topRight.dx - w, rect.top, viewSize.width, viewSize.height);
      case PdfPageAnchor.centerLeft:
        return Rect.fromLTWH(rect.left, rect.center.dy - h / 2, viewSize.width, viewSize.height);
      case PdfPageAnchor.center:
        return Rect.fromCenter(center: rect.center, width: w, height: h);
      case PdfPageAnchor.centerRight:
        return Rect.fromLTWH(rect.right - w, rect.center.dy - h / 2, viewSize.width, viewSize.height);
      case PdfPageAnchor.bottomLeft:
        return Rect.fromLTWH(rect.left, rect.bottom - h, viewSize.width, viewSize.height);
      case PdfPageAnchor.bottomCenter:
        return Rect.fromLTWH(rect.center.dx - w / 2, rect.bottom - h, viewSize.width, viewSize.height);
      case PdfPageAnchor.bottomRight:
        return Rect.fromLTWH(rect.right - w, rect.bottom - h, viewSize.width, viewSize.height);
      case PdfPageAnchor.all:
        return rect;
    }
  }

  /// The page margin reported by the current layout ([PdfPageLayout.margin]). Used everywhere a
  /// "page margin" is needed so the layout, size delegate, navigation, and fit-zoom all agree.
  double get _pageMargin => _layout?.margin ?? 0.0;

  Matrix4 _calcMatrixForPage({required int pageNumber, PdfPageAnchor? anchor, double? startZoom}) {
    final effectiveAnchor = anchor ?? widget.params.pageAnchor;
    final pageRect = _layout!.pageLayouts[pageNumber - 1].inflate(_pageMargin);
    if (effectiveAnchor == PdfPageAnchor.center) {
      return _calcMatrixFor(pageRect.center, zoom: startZoom ?? _currentZoom, viewSize: _viewSize!);
    }

    final boundaryMargin = anchor == null ? _adjustedBoundaryMargins : widget.params.boundaryMargin ?? EdgeInsets.zero;

    // Preserve the old default behavior by using the adjusted underflow margin
    // unless the caller explicitly requested an anchor.
    final targetRect = boundaryMargin.inflateRectIfFinite(pageRect);

    return _calcMatrixForArea(
      rect: targetRect,
      anchor: effectiveAnchor,
      zoomMax: startZoom ?? _currentZoom,
      startZoom: startZoom,
    );
  }

  Rect _calcRectForRectInsidePage({required int pageNumber, required PdfRect rect}) {
    final page = _document!.pages[pageNumber - 1];
    final pageRect = _layout!.pageLayouts[pageNumber - 1];
    final area = rect.toRect(page: page, scaledPageSize: pageRect.size);
    return area.translate(pageRect.left, pageRect.top);
  }

  Matrix4 _calcMatrixForRectInsidePage({
    required int pageNumber,
    required PdfRect rect,
    PdfPageAnchor? anchor,
    double? startZoom,
  }) {
    return _calcMatrixForArea(
      rect: _calcRectForRectInsidePage(pageNumber: pageNumber, rect: rect),
      startZoom: startZoom,
      anchor: anchor,
    );
  }

  Matrix4? _calcMatrixForDest(PdfDest? dest, {double? startZoom}) {
    final navigationZoom = startZoom ?? _currentZoom;
    if (dest == null) return null;
    final page = _document!.pages[dest.pageNumber - 1];
    final pageRect = _layout!.pageLayouts[dest.pageNumber - 1];
    // Coordinates outside the page are clamped to it, as other viewers do: some PDF producers write a large top
    // such as `/XYZ 0 10000 0` to mean "the top of the page", which would otherwise scroll many pages before it.
    double calcX(double? x) => (x ?? 0).clamp(0.0, page.width) / page.width * pageRect.width;
    double calcY(double? y) => (page.height - (y ?? 0).clamp(0.0, page.height)) / page.height * pageRect.height;
    final params = dest.params;
    switch (dest.command) {
      case PdfDestCommand.xyz:
        if (params != null && params.length >= 2) {
          final zoom = params.length >= 3
              ? params[2] != null && params[2] != 0.0
                    ? params[2]!
                    : navigationZoom
              : 1.0;
          final hw = _viewSize!.width / 2 / zoom;
          final hh = _viewSize!.height / 2 / zoom;
          return _calcMatrixFor(
            pageRect.topLeft.translate(calcX(params[0]) + hw, calcY(params[1]) + hh),
            zoom: zoom,
            viewSize: _viewSize!,
          );
        }
        break;
      case PdfDestCommand.fit:
      case PdfDestCommand.fitB:
        return _calcMatrixForPage(pageNumber: dest.pageNumber, anchor: PdfPageAnchor.all, startZoom: startZoom);

      case PdfDestCommand.fitH:
      case PdfDestCommand.fitBH:
        if (params != null && params.length == 1) {
          final hh = _viewSize!.height / 2 / navigationZoom;
          return _calcMatrixFor(
            pageRect.topLeft.translate(0, calcY(params[0]) + hh),
            zoom: navigationZoom,
            viewSize: _viewSize!,
          );
        }
        break;
      case PdfDestCommand.fitV:
      case PdfDestCommand.fitBV:
        if (params != null && params.length == 1) {
          final hw = _viewSize!.width / 2 / navigationZoom;
          return _calcMatrixFor(
            pageRect.topLeft.translate(calcX(params[0]) + hw, 0),
            zoom: navigationZoom,
            viewSize: _viewSize!,
          );
        }
        break;
      case PdfDestCommand.fitR:
        if (params != null && params.length == 4) {
          // page /FitR left bottom right top
          return _calcMatrixForArea(
            rect: Rect.fromLTRB(
              calcX(params[0]),
              calcY(params[3]),
              calcX(params[2]),
              calcY(params[1]),
            ).translate(pageRect.left, pageRect.top),
            anchor: PdfPageAnchor.all,
            startZoom: startZoom,
          );
        }
        break;
      default:
        return null;
    }
    return null;
  }

  Future<void> _goTo(
    Matrix4? destination, {
    Duration duration = const Duration(milliseconds: 200),
    PdfPageAnchor? anchor,
  }) async {
    await _animateTo(destination, duration: duration, anchor: anchor);
  }

  /// Animates to [destination] and returns whether it was reached: false if [destination] is null or a newer
  /// navigation canceled the animation.
  ///
  /// If pages move during the animation (without the page count changing), the destination follows
  /// the requested page via [resolveDestination], using the zoom at the start of navigation. Without
  /// [resolveDestination], it moves with the page at the center of the destination view.
  Future<bool> _animateTo(
    Matrix4? destination, {
    Duration duration = const Duration(milliseconds: 200),
    PdfPageAnchor? anchor,
    Matrix4? Function()? resolveDestination,
  }) async {
    Animation<Matrix4>? animation;
    void Function(PdfPageLayout)? retarget;
    void update() {
      if (_animationResettingGuard != 0) return;
      _txController.setValueWithoutNormalization(animation!.value);
    }

    try {
      if (destination == null) return false;
      _confinedSpread = null;
      _stopInteractiveViewerAnimation();
      _animationResettingGuard++;
      _animController.reset();
      _animationResettingGuard--;
      _retargetNavigation = null;
      final destinationInSafeRange = _makeMatrixInSafeRange(destination, forceClamp: true, anchor: anchor);
      if (duration == Duration.zero) {
        _txController.setValueWithoutNormalization(destinationInSafeRange);
        return true;
      }
      final tween = Matrix4Tween(begin: _txController.value, end: destinationInSafeRange);
      animation = tween.animate(_animController);
      animation.addListener(update);
      final startPageNumber = _pageNumber;
      final endPageIndex = resolveDestination == null
          ? _pageLayoutIndex?.nearest(destinationInSafeRange.calcVisibleRect(_viewSize!).center)
          : null;
      _retargetNavigation = retarget = (oldLayout) {
        // Move the starting frame with its page and resolve the target from the new geometry.
        Matrix4 follow(Matrix4 m, int? pageNumber) {
          if (pageNumber == null || pageNumber < 1 || pageNumber > oldLayout.pageLayouts.length) return m;
          final d = _layout!.pageLayouts[pageNumber - 1].topLeft - oldLayout.pageLayouts[pageNumber - 1].topLeft;
          return m.clone()..translateByDouble(-d.dx, -d.dy, 0, 1);
        }

        tween.begin = follow(tween.begin!, startPageNumber);
        final destination = resolveDestination != null
            ? resolveDestination()
            : follow(tween.end!, endPageIndex == null ? null : endPageIndex + 1);
        if (destination == null) {
          _animController.stop();
          return;
        }
        tween.end = _makeMatrixInSafeRange(destination, forceClamp: true, anchor: anchor);
        _txController.setValueWithoutNormalization(animation!.value);
      };
      await _animController.animateTo(1.0, duration: duration, curve: Curves.easeInOut).orCancel;
      return true;
    } on TickerCanceled {
      return false;
    } finally {
      animation?.removeListener(update);
      if (retarget != null && identical(_retargetNavigation, retarget)) _retargetNavigation = null;
    }
  }

  Matrix4 _calcMatrixToEnsureRectVisible(Rect rect, {double margin = 0}) {
    final restrictedRect = _txController.value.calcVisibleRect(_viewSize!, margin: margin);
    if (restrictedRect.containsRect(rect)) {
      return _txController.value; // keep the current position
    }
    if (rect.width <= restrictedRect.width && rect.height < restrictedRect.height) {
      final intRect = Rect.fromLTWH(
        rect.left < restrictedRect.left
            ? rect.left
            : rect.right < restrictedRect.right
            ? restrictedRect.left
            : restrictedRect.left + rect.right - restrictedRect.right,
        rect.top < restrictedRect.top
            ? rect.top
            : rect.bottom < restrictedRect.bottom
            ? restrictedRect.top
            : restrictedRect.top + rect.bottom - restrictedRect.bottom,
        restrictedRect.width,
        restrictedRect.height,
      );
      final newRect = intRect.inflate(margin / _currentZoom);
      return _calcMatrixForRect(newRect);
    }
    return _calcMatrixForRect(rect, margin: margin);
  }

  Future<void> _ensureVisible(Rect rect, {Duration duration = const Duration(milliseconds: 200), double margin = 0}) {
    final m = _calcMatrixToEnsureRectVisible(rect, margin: margin);
    // Already visible: keep the current position.
    if (identical(m, _txController.value)) return _goTo(m, duration: duration);
    return _goTo(_snapDestination(m), duration: duration);
  }

  Future<void> _goToArea({
    required Rect rect,
    PdfPageAnchor? anchor,
    Duration duration = const Duration(milliseconds: 200),
  }) => _goTo(
    _snapDestination(_calcMatrixForArea(rect: rect, anchor: anchor)),
    duration: duration,
    anchor: anchor,
  );

  Future<void> _goToPage({
    required int pageNumber,
    PdfPageAnchor? anchor,
    Duration duration = const Duration(milliseconds: 200),
  }) async {
    final pageCount = _document!.pages.length;
    final int targetPageNumber;
    if (pageNumber < 1) {
      targetPageNumber = 1;
    } else if (pageNumber != 1 && pageNumber >= pageCount) {
      targetPageNumber = pageNumber = pageCount;
      anchor ??= widget.params.pageAnchorEnd;
    } else {
      targetPageNumber = pageNumber;
    }
    _gotoTargetPageNumber = pageNumber;

    final startZoom = _currentZoom;
    Matrix4 resolve() {
      final pageMatrix = _calcMatrixForPage(pageNumber: targetPageNumber, anchor: anchor, startZoom: startZoom);
      return _calcMatrixForClampedToNearestBoundary(
        _snapDestination(pageMatrix, pageNumber: targetPageNumber)!,
        viewSize: _viewSize!,
        anchor: anchor,
      );
    }

    final completed = await _animateTo(resolve(), duration: duration, anchor: anchor, resolveDestination: resolve);
    if (completed) _setCurrentPageNumber(targetPageNumber);
  }

  /// Scrolls/zooms so that the specified PDF document coordinate appears at
  /// the top-left corner of the viewport.
  Future<void> _goToPosition({
    required Offset documentOffset,
    Duration duration = const Duration(milliseconds: 0),
    double? zoom,
  }) async {
    zoom = zoom ?? _currentZoom;
    final tx = -documentOffset.dx * zoom;
    final ty = -documentOffset.dy * zoom;

    final m = Matrix4.compose(vec.Vector3(tx, ty, 0), vec.Quaternion.identity(), vec.Vector3(zoom, zoom, zoom));

    _adjustBoundaryMargins(_viewSize!, zoom);
    final clamped = _calcMatrixForClampedToNearestBoundary(m, viewSize: _viewSize!);
    await _goTo(clamped, duration: duration);
  }

  Future<void> _goToRectInsidePage({
    required int pageNumber,
    required PdfRect rect,
    PdfPageAnchor? anchor,
    Duration duration = const Duration(milliseconds: 200),
  }) async {
    _gotoTargetPageNumber = pageNumber;
    final startZoom = _currentZoom;
    Matrix4? resolve() => _snapDestination(
      _calcMatrixForRectInsidePage(pageNumber: pageNumber, rect: rect, anchor: anchor, startZoom: startZoom),
      pageNumber: pageNumber,
    );
    final completed = await _animateTo(resolve(), duration: duration, anchor: anchor, resolveDestination: resolve);
    if (completed) _setCurrentPageNumber(pageNumber);
  }

  Future<bool> _goToDest(PdfDest? dest, {Duration duration = const Duration(milliseconds: 200)}) async {
    final startZoom = _currentZoom;
    Matrix4? resolve() =>
        _snapDestination(_calcMatrixForDest(dest, startZoom: startZoom), pageNumber: dest?.pageNumber);
    final m = resolve();
    if (m == null) return false;
    if (dest != null) {
      _gotoTargetPageNumber = dest.pageNumber;
    }
    if (!await _animateTo(m, duration: duration, resolveDestination: resolve)) return false;
    if (dest != null) {
      _setCurrentPageNumber(dest.pageNumber);
    }
    return true;
  }

  double get _currentZoom => _txController.value.zoom;

  PdfPageHitTestResult? _getPdfPageHitTestResult(Offset offset, {required bool useDocumentLayoutCoordinates}) {
    final pages = _document?.pages;
    final pageLayouts = _layout?.pageLayouts;
    if (pages == null || pageLayouts == null) return null;
    if (!useDocumentLayoutCoordinates) {
      final r = Matrix4.inverted(_txController.value);
      offset = r.transformOffset(offset);
    }
    for (final i in _pageLayoutIndex!.containing(offset)) {
      final page = pages[i];
      final pageRect = pageLayouts[i];
      if (pageRect.contains(offset)) {
        return PdfPageHitTestResult(
          page: page,
          offset: offset.translate(-pageRect.left, -pageRect.top).toPdfPoint(page: page, scaledPageSize: pageRect.size),
        );
      }
    }
    return null;
  }

  double _getNextZoom({bool loop = true}) => _findNextZoomStop(_currentZoom, zoomUp: true, loop: loop);
  double _getPreviousZoom({bool loop = true}) => _findNextZoomStop(_currentZoom, zoomUp: false, loop: loop);

  Future<void> _setZoom(Offset position, double zoom, {Duration duration = const Duration(milliseconds: 200)}) {
    _adjustBoundaryMargins(_viewSize!, zoom);
    return _goTo(
      _snapDestination(_calcMatrixFor(position, zoom: zoom, viewSize: _viewSize!)),
      duration: duration,
    );
  }

  Offset _localPositionToZoomCenter(Offset localPosition, double newZoom) {
    final toCenter = (_viewSize!.center(Offset.zero) - localPosition) / newZoom;
    final zoomPosition = _controller!.globalToDocument(_controller!.localToGlobal(localPosition)!)!;
    return zoomPosition.translate(toCenter.dx, toCenter.dy);
  }

  Offset get _centerPosition => _txController.value.calcPosition(_viewSize!);

  Future<void> _zoomUp({
    bool loop = false,
    Offset? zoomCenter,
    Duration duration = const Duration(milliseconds: 200),
  }) => _setZoom(zoomCenter ?? _centerPosition, _getNextZoom(loop: loop), duration: duration);

  Future<void> _zoomDown({
    bool loop = false,
    Offset? zoomCenter,
    Duration duration = const Duration(milliseconds: 200),
  }) => _setZoom(zoomCenter ?? _centerPosition, _getPreviousZoom(loop: loop), duration: duration);

  RenderBox? get _renderBox {
    final renderBox = context.findRenderObject();
    if (renderBox is! RenderBox) return null;
    return renderBox;
  }

  /// Converts the global position to the local position in the widget.
  Offset? _globalToLocal(Offset global) {
    try {
      final renderBox = _renderBox;
      if (renderBox == null) return null;
      return renderBox.globalToLocal(global);
    } catch (e) {
      return null;
    }
  }

  /// Converts the local position to the global position in the widget.
  Offset? _localToGlobal(Offset local) {
    try {
      final renderBox = _renderBox;
      if (renderBox == null) return null;
      return renderBox.localToGlobal(local);
    } catch (e) {
      return null;
    }
  }

  /// Converts the global position to the local position in the PDF document structure.
  Offset? _globalToDocument(Offset global) {
    final local = _globalToLocal(global);
    if (local == null) return null;
    return _localToDocument(local);
  }

  /// Converts the local position in the PDF document structure to the global position.
  Offset? _documentToGlobal(Offset document) => _localToGlobal((_documentToLocal(document)));

  /// Converts the local position in the widget to the local position in the PDF document structure.
  Offset _localToDocument(Offset local) {
    final ratio = 1 / _currentZoom;
    return local.translate(-_txController.value.xZoomed, -_txController.value.yZoomed).scale(ratio, ratio);
  }

  /// Converts the local position in the PDF document structure to the local position in the widget.
  Offset _documentToLocal(Offset document) {
    return document
        .scale(_currentZoom, _currentZoom)
        .translate(_txController.value.xZoomed, _txController.value.yZoomed);
  }
}
