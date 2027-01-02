// ignore_for_file: public_member_api_docs
part of '../pdf_viewer.dart';

extension _PdfViewerTextSelection on _PdfViewerState {
  void showContextMenu(Offset docPosition, {PdfViewerPart? forPart}) {
    _contextMenuDocumentPosition = docPosition;
    _contextMenuFor = forPart ?? _onWhat(docPosition);
    _invalidate();
  }

  void _onTextPanStart(DragStartDetails details) {
    // Mouse text selection shares the pointer with InteractiveViewer's scale
    // recognizer. Allow that desktop gesture to start even if the viewer has
    // already marked its interaction as active. Touch selection uses handles
    // and does not install this pan recognizer.
    if (_isInteractionGoingOn && _pointerDeviceKind != PointerDeviceKind.mouse) return;
    _selPartMoving = _TextSelectionPart.free;
    _isSelectingAllText = false;
    _contextMenuDocumentPosition = null;
    final hit = _hitTestTextSelection(_globalToDocument(details.globalPosition));
    _selA = hit?.selection;
    _selB = null;
    _textDragAnchor = null;
    if (hit != null && details.kind != PointerDeviceKind.touch) {
      final start = hit.selection;
      final directions = TextSelectionDirection();
      final direction = directions.at(start.text, start.index);
      _textDragAnchor = (
        index: start.index,
        side: _textCaretSide(start.text.charRects[start.index], hit.point, direction),
        vertical: direction == PdfTextDirection.vrtl,
        directions: directions,
      );
    }
    _updateTextSelection();
    _requestFocus();
  }

  void _onTextPanUpdate(DragUpdateDetails details) {
    _updateTextSelectRectTo(_globalToDocument(details.globalPosition));
    _selectionPointerDeviceKind = _pointerDeviceKind;
  }

  void _onTextPanEnd(DragEndDetails details) {
    _updateTextSelectRectTo(_globalToDocument(details.globalPosition));
    _finishTextPan();
  }

  void _finishTextPan() {
    if (_selPartMoving != _TextSelectionPart.free) return;
    _stopTextPan();
    _isSelectingAllText = false;
    _invalidate();
  }

  void _stopTextPan() {
    if (_selPartMoving != _TextSelectionPart.free) return;
    _textDragAnchor = null;
    _selPartMoving = _TextSelectionPart.none;
    if (_selA == null || _selB == null) _selA = _selB = null;
  }

  void _updateTextSelectRectTo(Offset? position) {
    if (_selPartMoving != _TextSelectionPart.free || position == null) return;
    final anchor = _textDragAnchor;
    final text = _selA?.text;
    final hit = _hitTestTextSelection(position, dragText: anchor == null ? null : text);
    if (anchor == null || text == null) {
      if (hit == null) return;
      _selB = hit.selection;
    } else if (hit != null && hit.selection.text.pageNumber != text.pageNumber) {
      _selA = PdfTextSelectionPoint(text, anchor.index);
      _selB = hit.selection;
    } else {
      final pageIndex = text.pageNumber - 1;
      final insidePage = _layout!.pageLayouts[pageIndex].contains(position);
      if (!insidePage && _pageLayoutIndex!.nearest(position) != pageIndex) return;
      final point = hit?.point ?? _textSelectionPdfPoint(position, pageIndex);
      final rects = text.charRects;
      var target = hit?.selection.index;
      final rect = target == null ? null : rects[target];
      final onLine =
          rect != null &&
          (anchor.vertical
              ? rect.left <= point.x && point.x <= rect.right
              : rect.bottom <= point.y && point.y <= rect.top);
      if (!onLine) {
        // Prefer the line under the pointer in wide gaps and margins, where a
        // longer neighboring line could be geometrically closer.
        final index = _textSelectionIndexes.forText(text);
        target = index.nearest(rects, point, verticalLine: anchor.vertical) ?? target;
        if (insidePage) target ??= index.nearest(rects, point);
      }
      if (target == null) return;
      final side = _textCaretSide(rects[target], point, anchor.directions.at(text, target));

      // The caret offsets form a half-open range. At the midpoint itself,
      // put the boundary on the side that includes the character.
      final start = anchor.index + (anchor.side > 0 ? 1 : 0);
      final end = target + (side >= 0 ? 1 : 0);
      final reverseStart = anchor.index + (anchor.side >= 0 ? 1 : 0);
      final reverseEnd = target + (side > 0 ? 1 : 0);
      final (from, to) = start < end
          ? (start, end - 1)
          : (reverseEnd < reverseStart ? (reverseStart - 1, reverseEnd) : (anchor.index, null));
      final previousEnd = _selB;
      if (_selA!.index == from &&
          previousEnd?.index == to &&
          (previousEnd == null || identical(previousEnd.text, text))) {
        return;
      }
      _selA = PdfTextSelectionPoint(text, from);
      _selB = to == null ? null : PdfTextSelectionPoint(text, to);
    }
    _updateTextSelection();
  }

  /// Returns -1 before the character's midpoint, 1 after it, and 0 at it.
  int _textCaretSide(PdfRect rect, PdfPoint point, PdfTextDirection direction) {
    final distance = switch (direction) {
      PdfTextDirection.rtl => (rect.left + rect.right) / 2 - point.x,
      PdfTextDirection.vrtl => (rect.top + rect.bottom) / 2 - point.y,
      _ => point.x - (rect.left + rect.right) / 2,
    };
    // Allow rounding from the view transform at an exact midpoint.
    return distance < -1e-6 ? -1 : (distance > 1e-6 ? 1 : 0);
  }

  void _updateTextSelection({bool invalidate = true}) {
    if (isTextSelectionEnabled) {
      final a = _selA;
      final b = _selB;
      if (a == null || b == null) {
        _textSelA = _textSelB = null;
      } else if (a.text.pageNumber == b.text.pageNumber) {
        final page = _document!.pages[a.text.pageNumber - 1];
        final pageRect = _layout!.pageLayouts[a.text.pageNumber - 1];
        final range = a.text.getRangeFromAB(a.index, b.index);
        _textSelA = PdfTextSelectionAnchor(
          a.text.charRects[range.start].toRectInDocument(page: page, pageRect: pageRect),
          range.firstFragment?.direction ?? PdfTextDirection.ltr,
          PdfTextSelectionAnchorType.a,
          a.text,
          a.index,
        );
        _textSelB = PdfTextSelectionAnchor(
          a.text.charRects[range.end - 1].toRectInDocument(page: page, pageRect: pageRect),
          range.lastFragment?.direction ?? PdfTextDirection.ltr,
          PdfTextSelectionAnchorType.b,
          a.text,
          b.index,
        );
      } else {
        final first = a.text.pageNumber < b.text.pageNumber ? a : b;
        final second = a.text.pageNumber < b.text.pageNumber ? b : a;
        final rangeA = PdfPageTextRange(pageText: first.text, start: first.index, end: first.text.charRects.length);
        _textSelA = PdfTextSelectionAnchor(
          first.text.charRects[first.index].toRectInDocument(
            page: _document!.pages[first.text.pageNumber - 1],
            pageRect: _layout!.pageLayouts[first.text.pageNumber - 1],
          ),
          rangeA.firstFragment?.direction ?? PdfTextDirection.ltr,
          PdfTextSelectionAnchorType.a,
          first.text,
          first.index,
        );
        final rangeB = PdfPageTextRange(pageText: second.text, start: 0, end: second.index + 1);
        _textSelB = PdfTextSelectionAnchor(
          second.text.charRects[second.index].toRectInDocument(
            page: _document!.pages[second.text.pageNumber - 1],
            pageRect: _layout!.pageLayouts[second.text.pageNumber - 1],
          ),
          rangeB.lastFragment?.direction ?? PdfTextDirection.ltr,
          PdfTextSelectionAnchorType.b,
          second.text,
          second.index,
        );
      }
    } else {
      _stopSelectionHandleDrag();
      _selA = _selB = null;
      _textSelA = _textSelB = null;
      _contextMenuDocumentPosition = null;
      _isSelectingAllText = false;
    }

    final snapshot = _selectedTextSnapshot;
    if (snapshot != null && (snapshot.a != _selA || snapshot.b != _selB)) _selectedTextSnapshot = null;
    if (invalidate) {
      _notifyTextSelectionChange();
    }
  }

  /// [point] is in the document coordinates.
  PdfTextSelectionPoint? _findTextAndIndexForPoint(Offset? point) => _hitTestTextSelection(point)?.selection;

  ({PdfTextSelectionPoint selection, PdfPoint point})? _hitTestTextSelection(Offset? point, {PdfPageText? dragText}) {
    if (point == null || _pageLayoutIndex == null) return null;
    for (final pageIndex in _pageLayoutIndex!.containing(point)) {
      if (!_layout!.pageLayouts[pageIndex].contains(point)) continue;
      final text = dragText?.pageNumber == pageIndex + 1
          ? dragText
          : _getCachedTextOrDelayLoadText(pageIndex + 1, onTextLoaded: () => _updateTextSelection());
      if (text == null) continue;
      final pt = _textSelectionPdfPoint(point, pageIndex);
      final index = _textSelectionIndexes.forText(text).nearest(text.charRects, pt, maximumDistance: 8);
      if (index != null) return (selection: PdfTextSelectionPoint(text, index), point: pt);
    }
    return null;
  }

  PdfPoint _textSelectionPdfPoint(Offset point, int pageIndex) {
    final pageRect = _layout!.pageLayouts[pageIndex];
    return (point - pageRect.topLeft).toPdfPoint(page: _document!.pages[pageIndex], scaledPageSize: pageRect.size);
  }

  void _notifyTextSelectionChange() {
    _onSelectionChange();
    _invalidate();
  }

  bool get enableSelectionHandles =>
      widget.params.textSelectionParams?.enableSelectionHandles ?? _pointerDeviceKind == PointerDeviceKind.touch;

  bool _canRenderCache(_PdfPageImageCache cache) =>
      mounted && widget.params.isVisible && (identical(cache, _imageCache) || _isMagnifierVisible);

  /// Hiding the overlay ends its work, even while the main viewer remains visible.
  void _setMagnifierVisible(bool visible) {
    if (_isMagnifierVisible == visible) return;
    _isMagnifierVisible = visible;
    if (visible) return;
    _magnifierImageCache.cancelAllPendingRenderings();
    _magnifierImageCache.clearAllRenderFailures();
    _magnifierImageCache.visiblePageNumbers.clear();
    _magnifierRect = _previousMagnifierRect = null;
    // Active requests retain their reservations until their render/decode finally blocks finish.
    for (final image in [..._magnifierImageCache.pageImages.values, ..._magnifierImageCache.pageImagesPartial.values]) {
      image.budgetEntry?.touch(isPinned: false, isNeeded: false);
    }
  }

  List<Widget> _placeTextSelectionWidgets(BuildContext context, Size viewSize, bool isCopyTextEnabled) {
    Widget? createContextMenu(Offset? a, Offset? b, PdfViewerPart contextMenuFor) {
      if (a == null) return null;
      final ctxMenuBuilder = widget.params.buildContextMenu ?? _buildContextMenu;
      return ctxMenuBuilder(
        context,
        PdfViewerContextMenuBuilderParams(
          isTextSelectionEnabled: isTextSelectionEnabled,
          anchorA: a,
          anchorB: b,
          a: _textSelA,
          b: _textSelB,
          contextMenuFor: contextMenuFor,
          textSelectionDelegate: this,
          dismissContextMenu: () {
            _contextMenuDocumentPosition = null;
            _invalidate();
          },
        ),
      );
    }

    List<Widget> contextMenuIfNeeded() {
      final contextMenu = createContextMenu(
        offsetToLocal(context, _contextMenuDocumentPosition),
        null,
        _contextMenuFor,
      );
      return [?contextMenu];
    }

    final renderBox = _renderBox;
    if (!widget.params.isVisible ||
        !isTextSelectionEnabled ||
        renderBox == null ||
        _textSelA == null ||
        _textSelB == null) {
      _setMagnifierVisible(false);
      return contextMenuIfNeeded();
    }

    final rectA = _documentToRenderBox(_textSelA!.rect, renderBox);
    final rectB = _documentToRenderBox(_textSelB!.rect, renderBox);
    if (rectA == null || rectB == null) {
      _setMagnifierVisible(false);
      return contextMenuIfNeeded();
    }

    double? aLeft, aRight, aBottom;
    double? bLeft, bTop, bRight;
    Widget? anchorA, anchorB;

    if ((enableSelectionHandles || _selectionPointerDeviceKind == PointerDeviceKind.touch) &&
        _selPartMoving != _TextSelectionPart.free) {
      final builder = widget.params.textSelectionParams?.buildSelectionHandle ?? _buildDefaultSelectionHandle;

      if (_textSelA != null) {
        final state = _selPartMoving == _TextSelectionPart.a
            ? PdfViewerTextSelectionAnchorHandleState.dragging
            : _hoverOn == _TextSelectionPart.a
            ? PdfViewerTextSelectionAnchorHandleState.hover
            : PdfViewerTextSelectionAnchorHandleState.normal;
        final offset =
            widget.params.textSelectionParams?.calcSelectionHandleOffset?.call(context, _textSelA!, state) ??
            Offset.zero;
        switch (_textSelA!.direction) {
          case PdfTextDirection.ltr:
          case PdfTextDirection.unknown:
            aRight = viewSize.width - rectA.left - offset.dx;
            aBottom = viewSize.height - rectA.top - offset.dy;
          case PdfTextDirection.rtl:
            aLeft = rectA.right + offset.dx;
            aBottom = viewSize.height - rectA.top - offset.dy;
          case PdfTextDirection.vrtl:
            aLeft = rectA.right + offset.dx;
            aBottom = viewSize.height - rectA.top - offset.dy;
        }
        anchorA = builder(context, _textSelA!, state);
      }
      if (_textSelB != null) {
        final state = _selPartMoving == _TextSelectionPart.b
            ? PdfViewerTextSelectionAnchorHandleState.dragging
            : _hoverOn == _TextSelectionPart.b
            ? PdfViewerTextSelectionAnchorHandleState.hover
            : PdfViewerTextSelectionAnchorHandleState.normal;
        final offset =
            widget.params.textSelectionParams?.calcSelectionHandleOffset?.call(context, _textSelB!, state) ??
            Offset.zero;
        switch (_textSelB!.direction) {
          case PdfTextDirection.ltr:
          case PdfTextDirection.unknown:
            bLeft = rectB.right + offset.dx;
            bTop = rectB.bottom + offset.dy;
          case PdfTextDirection.rtl:
            bRight = viewSize.width - rectB.left - offset.dx;
            bTop = rectB.bottom + offset.dy;
          case PdfTextDirection.vrtl:
            bRight = viewSize.width - rectB.left - offset.dx;
            bTop = rectB.bottom + offset.dy;
        }
        anchorB = builder(context, _textSelB!, state);
      }
    } else {
      _anchorARect = _anchorBRect = null;
    }

    final textAnchorMoving = switch (_selPartMoving) {
      _TextSelectionPart.a => _selA! < _selB! ? _TextSelectionPart.a : _TextSelectionPart.b,
      _TextSelectionPart.b => _selA! < _selB! ? _TextSelectionPart.b : _TextSelectionPart.a,
      _ => _selPartMoving,
    };

    // Determines whether the widget is [Positioned] or [Align] to avoid unnecessary wrapping.
    bool isPositionalWidget(Widget? widget) => widget != null && (widget is Positioned || widget is Align);

    const defMargin = 8.0;

    Offset normalizeWidgetPosition(Offset pos, Size? widgetSize, {double margin = defMargin}) {
      if (widgetSize == null) return pos;
      var left = pos.dx;
      var top = pos.dy;
      if (left + widgetSize.width + margin > viewSize.width) {
        left = viewSize.width - widgetSize.width - margin;
      }
      if (left < margin) {
        left = margin;
      }
      if (top + widgetSize.height + margin > viewSize.height) {
        top = viewSize.height - widgetSize.height - margin;
      }
      if (top < margin) {
        top = margin;
      }
      return Offset(left, top);
    }

    Offset? calcPosition(
      Size? widgetSize,
      Rect anchorLocalRect,
      Rect? handleLocalRect,
      PdfTextSelectionAnchor? textAnchor,
      Offset pointerPosition, {
      double margin = defMargin,
      double? marginOnTop,
      double? marginOnBottom,
    }) {
      if (widgetSize == null || textAnchor == null) {
        return null;
      }

      late double left, top;
      final rect0 = anchorLocalRect;
      final rect1 = handleLocalRect;
      final pt = rect0.center;
      final rectTop = rect1 == null ? rect0.top : min(rect0.top, rect1.top);
      final rectBottom = rect1 == null ? rect0.bottom : max(rect0.bottom, rect1.bottom);
      final rectLeft = rect1 == null ? rect0.left : min(rect0.left, rect1.left);
      final rectRight = rect1 == null ? rect0.right : max(rect0.right, rect1.right);
      switch (textAnchor.direction) {
        case PdfTextDirection.ltr:
        case PdfTextDirection.rtl:
        case PdfTextDirection.unknown:
          left = pt.dx - widgetSize.width / 2 + margin;
          if (left < margin) {
            left = margin;
          } else if (left + widgetSize.width + margin > viewSize.width) {
            // If the anchor is too close to the right, place the magnifier to the left of it.
            left = viewSize.width - widgetSize.width - margin;
          }
          top = rectTop - widgetSize.height - (marginOnTop ?? margin);
          if (top < margin) {
            // If the anchor is too close to the top, place the magnifier below it.
            top = rectBottom + (marginOnBottom ?? margin);
          }
          break;
        case PdfTextDirection.vrtl:
          if (textAnchor.type == PdfTextSelectionAnchorType.a) {
            left = rectRight + margin;
            if (left + widgetSize.width + margin > viewSize.width) {
              left = rectLeft - widgetSize.width - margin;
            }
          } else {
            left = rectLeft - widgetSize.width - margin;
            if (left < margin) {
              left = rectRight + margin;
            }
          }
          top = pt.dy - widgetSize.height / 2;
          if (top < margin) {
            top = margin;
          } else if (top + widgetSize.height + margin > viewSize.height) {
            // If the anchor is too close to the bottom, place the magnifier above it.
            top = viewSize.height - widgetSize.height - margin;
          }
      }
      return normalizeWidgetPosition(Offset(left, top), widgetSize, margin: margin);
    }

    Widget? magnifier;

    final shouldShowMagnifier = widget.params.textSelectionParams?.magnifier?.shouldShowMagnifier?.call();
    // Show magnifier if dragging
    if (((textAnchorMoving == _TextSelectionPart.a || textAnchorMoving == _TextSelectionPart.b) &&
            shouldShowMagnifier != false) ||
        shouldShowMagnifier == true) {
      final textAnchor = textAnchorMoving == _TextSelectionPart.a
          ? _textSelA!
          : textAnchorMoving == _TextSelectionPart.b
          ? _textSelB!
          : (_selPartLastMoved == _TextSelectionPart.a ? _textSelA! : _textSelB!);
      final magnifierParams = widget.params.textSelectionParams?.magnifier ?? const PdfViewerSelectionMagnifierParams();

      final magnifierEnabled =
          (magnifierParams.enabled ?? _selectionPointerDeviceKind == PointerDeviceKind.touch) &&
          (magnifierParams.shouldShowMagnifierForAnchor ?? _shouldShowMagnifierForAnchor)(
            textAnchor,
            _controller!,
            magnifierParams,
          );
      if (magnifierEnabled) {
        final anchorLocalRect = textAnchorMoving == _TextSelectionPart.a ? rectA : rectB;
        final handleLocalRect = textAnchorMoving == _TextSelectionPart.a ? _anchorARect! : _anchorBRect!;
        // Calculate final magnifier position before calling builder
        final magnifierPosition =
            (magnifierParams.calcPosition ?? calcPosition)(
              _magnifierRect?.size,
              anchorLocalRect,
              handleLocalRect,
              textAnchor,
              _pointerOffset,
              margin: 10,
              marginOnTop: 20,
              marginOnBottom: 80,
            ) ??
            Offset.zero;

        // Calculate clamped pointer position for magnifier content
        final clampedPointerPosition = _calcClampedPointerPosition(
          _pointerOffset,
          magnifierPosition,
          _magnifierRect?.size,
          textAnchor,
        );

        final magRect = (magnifierParams.getMagnifierRectForAnchor ?? _getMagnifierRect)(
          textAnchor,
          magnifierParams,
          clampedPointerPosition,
        );
        final magnifierMain = _buildMagnifier(context, magRect, magnifierParams);
        final builder = magnifierParams.builder ?? _buildMagnifierDecoration;
        magnifier = builder(
          context,
          textAnchor,
          magnifierParams,
          magnifierMain,
          magRect.size,
          _pointerOffset,
          magnifierPosition,
        );
        if (magnifier != null && !isPositionalWidget(magnifier)) {
          final offset = magnifierPosition;
          magnifier = AnimatedPositioned(
            // Keyed so inserting/removing sibling selection widgets does not
            // remount this subtree via keyless index matching.
            key: const Key('pdfrxMagnifierPositioned'),
            duration: _previousMagnifierRect != null ? magnifierParams.animationDuration : Duration.zero,
            left: offset.dx,
            top: offset.dy,
            child: WidgetSizeSniffer(
              key: Key('magnifier'),
              child: magnifier,
              onSizeChanged: (rect) {
                _magnifierRect = rect.toLocal(context);
                _invalidate();
              },
            ),
          );
          _previousMagnifierRect = _magnifierRect;
        }
      } else {
        _magnifierRect = _previousMagnifierRect = null;
      }
    }

    _setMagnifierVisible(magnifier != null);

    final showContextMenuAutomatically =
        widget.params.textSelectionParams?.showContextMenuAutomatically ??
        _selectionPointerDeviceKind == PointerDeviceKind.touch;
    var showContextMenu = false;
    if (_contextMenuDocumentPosition != null) {
      showContextMenu = true;
    } else if (showContextMenuAutomatically &&
        _textSelA != null &&
        _textSelB != null &&
        _selPartMoving == _TextSelectionPart.none) {
      // Show context menu on mobile when selection is not moving.
      showContextMenu = true;
      _contextMenuFor = PdfViewerPart.selectedText;
    }

    Widget? contextMenu;
    if (showContextMenu &&
        _selPartMoving == _TextSelectionPart.none &&
        (_contextMenuDocumentPosition != null ||
            _selPartLastMoved == _TextSelectionPart.a ||
            _selPartLastMoved == _TextSelectionPart.b ||
            _isSelectingAllText) &&
        isCopyTextEnabled) {
      final localOffset = _contextMenuDocumentPosition != null
          ? offsetToLocal(context, _contextMenuDocumentPosition!)
          : null;

      Offset? a, b;
      if (isMobile) {
        a = localOffset;
        switch (_textSelA?.direction) {
          case PdfTextDirection.ltr:
            a ??= _anchorARect?.topLeft;
            b = localOffset == null ? _anchorBRect?.bottomLeft : null;
          case PdfTextDirection.rtl:
          case PdfTextDirection.vrtl:
            a ??= _anchorARect?.topRight;
            b = localOffset == null ? _anchorBRect?.bottomRight : null;
          default:
        }
      } else {
        // NOTE:
        // On Desktop, AdaptiveTextSelectionToolbar determines the context menu position by only the first anchor (a).
        // So, we need to be careful about where to place the anchor (a).
        if (!_isSelectingAWord && localOffset != null) {
          a = localOffset;
        } else {
          // NOTE: it's still a little strange behavior when selecting a word by long-pressing on it on Desktop
          if (_isSelectingAWord) {
            _isSelectingAWord = false;
            a = _anchorBRect?.bottomRight ?? _anchorARect?.center;
          }
          a ??= _pointerOffset;
          if (_anchorARect != null && _anchorBRect != null) {
            switch (_textSelA?.direction) {
              case PdfTextDirection.ltr:
                if (_anchorARect!.inflate(16).contains(a)) {
                  a = rectA.bottomLeft.translate(0, 8);
                }
                final selRect = rectA.expandToInclude(rectB);
                if (selRect.height < 60 && selRect.width < 250) {
                  a = _anchorBRect!.bottomRight;
                }
                if (_anchorBRect!.inflate(16).contains(a)) {
                  a = _anchorBRect!.bottomRight;
                }
              case PdfTextDirection.rtl:
              case PdfTextDirection.vrtl:
                final distA = (a - _anchorARect!.center).distanceSquared;
                final distB = (a - _anchorBRect!.center).distanceSquared;
                if (distA < distB) {
                  a = _anchorARect!.bottomLeft.translate(8, 8);
                } else {
                  a = _anchorBRect!.topRight.translate(8, 8);
                }
              default:
            }
            _contextMenuDocumentPosition = offsetToDocument(context, a);
          }
        }
      }

      contextMenu = createContextMenu(a, b, _contextMenuFor);
      if (contextMenu != null && !isPositionalWidget(contextMenu)) {
        final textAnchor = _selPartLastMoved == _TextSelectionPart.a
            ? _textSelA
            : _selPartLastMoved == _TextSelectionPart.b
            ? _textSelB
            : null;
        final anchorLocalRect = _selPartLastMoved == _TextSelectionPart.a ? rectA : rectB;
        final handleLocalRect = _selPartLastMoved == _TextSelectionPart.a ? _anchorARect : _anchorBRect;
        final offset = localOffset != null
            ? normalizeWidgetPosition(localOffset, _contextMenuRect?.size)
            : (calcPosition(_contextMenuRect?.size, anchorLocalRect, handleLocalRect, textAnchor, _pointerOffset) ??
                  Offset.zero);

        contextMenu = Positioned(
          // Keyed so appearing/disappearing selection handles do not remount
          // the context menu subtree (losing its state) via keyless index
          // matching of the surrounding Stack children.
          key: const Key('pdfrxContextMenuPositioned'),
          left: offset.dx,
          top: offset.dy,
          child: WidgetSizeSniffer(
            key: Key('contextMenu'),
            child: contextMenu,
            onSizeChanged: (rect) {
              _contextMenuRect = rect.toLocal(context);
              _invalidate();
            },
          ),
        );
      } else {
        _contextMenuRect = null;
      }
    }

    if (textAnchorMoving == _TextSelectionPart.a || textAnchorMoving == _TextSelectionPart.b) {
      _selPartLastMoved = textAnchorMoving;
    }

    return [
      if (anchorA != null)
        Positioned(
          key: const Key('pdfrxAnchorAPositioned'),
          left: aLeft,
          right: aRight,
          bottom: aBottom,
          child: MouseRegion(
            cursor: _selPartMoving == _TextSelectionPart.a ? SystemMouseCursors.none : SystemMouseCursors.move,
            onEnter: (details) => _onSelectionHandleEnter(_TextSelectionPart.a, details),
            onExit: (details) => _onSelectionHandleExit(_TextSelectionPart.a, details),
            onHover: (details) => _onSelectionHandleHover(_TextSelectionPart.a, details),
            child: GestureDetector(
              onPanStart: (details) => _onSelectionHandlePanStart(_TextSelectionPart.a, details),
              onPanUpdate: (details) => _onSelectionHandlePanUpdate(_TextSelectionPart.a, details),
              onPanCancel: _cancelSelectionHandleDrag,
              onPanEnd: (details) => _onSelectionHandlePanEnd(_TextSelectionPart.a, details),
              child: WidgetSizeSniffer(
                key: Key('anchorA'),
                child: anchorA,
                onSizeChanged: (rect) {
                  _anchorARect = rect.toLocal(context);
                  _invalidate();
                },
              ),
            ),
          ),
        ),
      if (anchorB != null)
        Positioned(
          key: const Key('pdfrxAnchorBPositioned'),
          left: bLeft,
          top: bTop,
          right: bRight,
          child: MouseRegion(
            cursor: _selPartMoving == _TextSelectionPart.b ? SystemMouseCursors.none : SystemMouseCursors.move,
            onEnter: (details) => _onSelectionHandleEnter(_TextSelectionPart.b, details),
            onExit: (details) => _onSelectionHandleExit(_TextSelectionPart.b, details),
            onHover: (details) => _onSelectionHandleHover(_TextSelectionPart.b, details),

            child: GestureDetector(
              onPanStart: (details) => _onSelectionHandlePanStart(_TextSelectionPart.b, details),
              onPanUpdate: (details) => _onSelectionHandlePanUpdate(_TextSelectionPart.b, details),
              onPanCancel: _cancelSelectionHandleDrag,
              onPanEnd: (details) => _onSelectionHandlePanEnd(_TextSelectionPart.b, details),
              child: WidgetSizeSniffer(
                key: Key('anchorB'),
                child: anchorB,
                onSizeChanged: (rect) {
                  _anchorBRect = rect.toLocal(context);
                  _invalidate();
                },
              ),
            ),
          ),
        ),
      ?magnifier,
      ?contextMenu,
    ];
  }

  /// Calculate the clamped pointer position for the magnifier content.
  ///
  /// When the magnifier widget is clamped to stay within viewport bounds (e.g., near screen edges),
  /// we adjust the pointer position by the same amount. This enables [PdfViewerGetMagnifierRectForAnchor]
  /// and [PdfViewerMagnifierBuilder] to use the clamped pointer position to effectively "freeze" the
  /// magnifier content, preventing it from sliding inside the magnifier.
  ///
  /// Returns the clamped pointer position in viewport coordinates.
  Offset _calcClampedPointerPosition(
    Offset pointerOffset,
    Offset magnifierPosition,
    Size? magnifierSize,
    PdfTextSelectionAnchor textAnchor,
  ) {
    var clampedPointerOffset = pointerOffset;

    if (magnifierSize != null) {
      // What the magnifier X position would be without clamping (centered on pointer)
      final unclampedLeft = pointerOffset.dx - magnifierSize.width / 2;
      // How much it was actually clamped by calcPosition
      final clampAmount = magnifierPosition.dx - unclampedLeft;
      // Adjust pointer position by the same clamp amount to freeze content
      clampedPointerOffset = Offset(pointerOffset.dx + clampAmount, pointerOffset.dy);
    }
    return clampedPointerOffset;
  }

  bool _shouldShowMagnifierForAnchor(
    PdfTextSelectionAnchor textAnchor,
    PdfViewerController controller,
    PdfViewerSelectionMagnifierParams params,
  ) {
    final h = textAnchor.direction == PdfTextDirection.vrtl ? textAnchor.rect.size.width : textAnchor.rect.size.height;
    return h * _currentZoom < params.magnifierSizeThreshold;
  }

  Widget _buildHandle(BuildContext context, Path path, PdfViewerTextSelectionAnchorHandleState state) {
    final baseColor = _selectionColorOf(context);
    final (selectionColor, shadow) = switch (state) {
      PdfViewerTextSelectionAnchorHandleState.normal => (baseColor.withValues(alpha: .7), true),
      PdfViewerTextSelectionAnchorHandleState.dragging => (baseColor.withValues(alpha: 1), false),
      PdfViewerTextSelectionAnchorHandleState.hover => (baseColor.withValues(alpha: 1), true),
    };
    return CustomPaint(
      painter: _CustomPainter.fromFunctions((canvas, size) {
        if (shadow) {
          canvas.drawShadow(path, Colors.black, 4, true);
        }
        canvas.drawPath(
          path,
          Paint()
            ..color = selectionColor
            ..style = PaintingStyle.fill,
        );
      }, hitTestFunction: (position) => position.dx >= 0 && position.dx <= 30 && position.dy >= 0 && position.dy <= 30),
      size: Size(30, 30),
    );
  }

  Widget? _buildDefaultSelectionHandle(
    BuildContext context,
    PdfTextSelectionAnchor anchor,
    PdfViewerTextSelectionAnchorHandleState state,
  ) {
    switch (anchor.direction) {
      case PdfTextDirection.ltr:
        if (anchor.type == PdfTextSelectionAnchorType.a) {
          return _buildHandle(
            context,
            Path()
              ..moveTo(30, 0)
              ..lineTo(30, 30)
              ..lineTo(0, 30)
              ..close(),
            state,
          );
        } else {
          return _buildHandle(
            context,
            Path()
              ..moveTo(0, 0)
              ..lineTo(30, 0)
              ..lineTo(0, 30)
              ..close(),
            state,
          );
        }
      case PdfTextDirection.rtl:
      case PdfTextDirection.vrtl:
        if (anchor.type == PdfTextSelectionAnchorType.a) {
          return _buildHandle(
            context,
            Path()
              ..moveTo(0, 30)
              ..lineTo(30, 30)
              ..lineTo(0, 0)
              ..close(),
            state,
          );
        } else {
          return _buildHandle(
            context,
            Path()
              ..moveTo(0, 0)
              ..lineTo(30, 0)
              ..lineTo(30, 30)
              ..close(),
            state,
          );
        }

      case PdfTextDirection.unknown:
        return _buildHandle(
          context,
          Path()
            ..moveTo(0, 0)
            ..lineTo(30, 0)
            ..lineTo(30, 30)
            ..lineTo(0, 30)
            ..close(),
          state,
        );
    }
  }

  Rect _getMagnifierRect(
    PdfTextSelectionAnchor textAnchor,
    PdfViewerSelectionMagnifierParams params,
    Offset clampedPointerPosition,
  ) {
    final c = textAnchor.page.charRects[textAnchor.index];

    final (width, height) = switch (_document!.pages[textAnchor.page.pageNumber - 1].rotation.index & 1) {
      0 => (c.width, c.height),
      _ => (c.height, c.width),
    };

    final (baseUnit, v, h) = switch (textAnchor.direction) {
      PdfTextDirection.ltr || PdfTextDirection.rtl || PdfTextDirection.unknown => (height, 2.0, 0.2),
      PdfTextDirection.vrtl => (width, 0.2, 2.0),
    };
    return Rect.fromLTRB(
      textAnchor.rect.left - baseUnit * v,
      textAnchor.rect.top - baseUnit * h,
      textAnchor.rect.right + baseUnit * v,
      textAnchor.rect.bottom + baseUnit * h,
    );
  }

  Widget _buildMagnifier(BuildContext context, Rect rectToDraw, PdfViewerSelectionMagnifierParams magnifierParams) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return ClipRect(
          clipBehavior: Clip.antiAlias,
          child: CustomPaint(
            painter: _CustomPainter.fromFunctions((canvas, size) {
              final magScale = max(size.width / rectToDraw.width, size.height / rectToDraw.height);
              canvas.save();
              canvas.scale(magScale);
              canvas.translate(-rectToDraw.left, -rectToDraw.top);
              _paintPagesCustom(
                canvas,
                cache: _magnifierImageCache,
                maxImageCacheBytes:
                    widget.params.textSelectionParams?.magnifier?.maxImageBytesCachedOnMemory ??
                    PdfViewerSelectionMagnifierParams.defaultMaxImageBytesCachedOnMemory,
                targetRect: rectToDraw,
                scale: magScale * MediaQuery.of(context).devicePixelRatio,
                enableLowResolutionPagePreview: true,
                filterQuality: FilterQuality.low,
              );
              canvas.restore();
            }),
            size: Size(constraints.maxWidth, constraints.maxHeight),
          ),
        );
      },
    );
  }

  Widget _buildMagnifierDecoration(
    BuildContext context,
    PdfTextSelectionAnchor textAnchor,
    PdfViewerSelectionMagnifierParams params,
    Widget child,
    Size childSize,
    Offset pointerPosition,
    Offset magnifierPosition,
  ) {
    final scale = 80 / min(childSize.width, childSize.height);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(30),
        boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 8, spreadRadius: 2)],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(30),
        child: SizedBox(width: childSize.width * scale, height: childSize.height * scale, child: child),
      ),
    );
  }

  Widget? _buildContextMenu(BuildContext context, PdfViewerContextMenuBuilderParams params) {
    final items = [
      if (params.isTextSelectionEnabled &&
          params.textSelectionDelegate.isCopyAllowed &&
          params.textSelectionDelegate.hasSelectedText)
        ContextMenuButtonItem(
          onPressed: () => params.textSelectionDelegate.copyTextSelection(),
          type: ContextMenuButtonType.copy,
        ),
      if (params.isTextSelectionEnabled && !params.textSelectionDelegate.isSelectingAllText)
        ContextMenuButtonItem(
          onPressed: () => params.textSelectionDelegate.selectAllText(),
          type: ContextMenuButtonType.selectAll,
        ),
    ];

    widget.params.customizeContextMenuItems?.call(params, items);

    if (items.isEmpty) {
      return null;
    }

    final localizations = Localizations.of<MaterialLocalizations>(context, MaterialLocalizations);
    final buttonItems = [
      for (final item in items)
        if (item.label == null) item.copyWith(label: _contextMenuButtonLabel(item.type, localizations)) else item,
    ];

    final toolbar = AdaptiveTextSelectionToolbar.buttonItems(
      anchors: TextSelectionToolbarAnchors(primaryAnchor: params.anchorA, secondaryAnchor: params.anchorB),
      buttonItems: buttonItems,
    );
    // The overflow menu also needs Material localizations, even with explicit button labels.
    return Align(
      alignment: Alignment.topLeft,
      child: withMaterialLocalizationsFallback(context, child: toolbar),
    );
  }

  String _contextMenuButtonLabel(ContextMenuButtonType type, MaterialLocalizations? localizations) {
    return switch (type) {
      ContextMenuButtonType.cut => localizations?.cutButtonLabel ?? 'Cut',
      ContextMenuButtonType.copy => localizations?.copyButtonLabel ?? 'Copy',
      ContextMenuButtonType.paste => localizations?.pasteButtonLabel ?? 'Paste',
      ContextMenuButtonType.selectAll => localizations?.selectAllButtonLabel ?? 'Select all',
      ContextMenuButtonType.delete => localizations?.deleteButtonTooltip ?? 'Delete',
      ContextMenuButtonType.lookUp => localizations?.lookUpButtonLabel ?? 'Look Up',
      ContextMenuButtonType.searchWeb => localizations?.searchWebButtonLabel ?? 'Search Web',
      ContextMenuButtonType.share => localizations?.shareButtonLabel ?? 'Share',
      ContextMenuButtonType.liveTextInput => localizations?.scanTextButtonLabel ?? 'Scan Text',
      ContextMenuButtonType.custom => '',
    };
  }

  void _stopSelectionHandleDrag() {
    _stopTextPan();
    _selectionHandleTicker?.stop();
    _selectionHandleGlobalPosition = null;
    _selPartMoving = _TextSelectionPart.none;
    if (widget.params.textSelectionParams?.magnifier?.shouldShowMagnifier?.call() != true) {
      _setMagnifierVisible(false);
    }
  }

  void _cancelSelectionHandleDrag() {
    _stopSelectionHandleDrag();
    _updateTextSelection();
  }

  void _updateSelectionHandleAtPointer() {
    final global = _selectionHandleGlobalPosition;
    if (global != null && mounted && _document != null && _layout != null) {
      _updateSelectionHandlesPan(_globalToDocument(global));
    }
  }

  void _scrollSelectionHandle(Duration elapsed) {
    final seconds = ((elapsed - _selectionHandleElapsed).inMicroseconds / 1000000).clamp(0.0, 0.05);
    _selectionHandleElapsed = elapsed;
    final global = _selectionHandleGlobalPosition;
    final size = _viewSize;
    if (global == null || size == null) return;
    final local = _globalToLocal(global);
    if (local == null) return;
    double velocity(double position, double extent) {
      final edge = min(48.0, extent / 2);
      if (edge <= 0) return 0;
      if (position < edge) return -600 * ((edge - position) / edge).clamp(0.0, 1.0);
      if (position > extent - edge) return 600 * ((position - extent + edge) / edge).clamp(0.0, 1.0);
      return 0;
    }

    final delta = Offset(velocity(local.dx, size.width), velocity(local.dy, size.height)) * seconds;
    if (delta != Offset.zero) {
      _goToManipulated((m) => m.translateByDouble(-delta.dx / _currentZoom, -delta.dy / _currentZoom, 0, 1));
    }
    // Retry with a stationary pointer after a new page's text finishes loading.
    _updateSelectionHandleAtPointer();
  }

  PdfTextSelectionPoint? _findHandleTextAndIndex(Offset point) {
    final strict = _findTextAndIndexForPoint(point);
    if (strict != null) return strict;
    final nearestPage = _pageLayoutIndex!.nearest(point);
    final pages = _layout!.pageLayouts;
    if (nearestPage == null) return null;
    final text = _getCachedTextOrDelayLoadText(nearestPage + 1);
    if (text == null || text.charRects.isEmpty) return null;
    final pageRect = pages[nearestPage];
    final pt = (point - pageRect.topLeft).toPdfPoint(
      page: _document!.pages[nearestPage],
      scaledPageSize: pageRect.size,
    );
    final index = _textSelectionIndexes.forText(text).nearestForHandle(text.charRects, pt);
    return index == null ? null : PdfTextSelectionPoint(text, index);
  }

  void _onSelectionHandlePanStart(_TextSelectionPart handle, DragStartDetails details) {
    // A handle may take over during the post-scroll cooldown, but not an active pinch.
    if (_isInteractionGoingOn && _interactionEndedTimer == null) return;
    final position = _globalToDocument(details.globalPosition);
    final anchor = handle == _TextSelectionPart.a ? _textSelA : _textSelB;
    if (position == null || anchor == null) return;
    final point = _findTextAndIndexForPoint(anchor.rect.center);
    if (point == null) return;
    _interactionEndedTimer?.cancel();
    _interactionEndedTimer = null;
    _isInteractionGoingOn = false;
    _interactionDelegate?.stop();
    _stopSelectionHandleDrag();
    _selPartMoving = handle;
    _isSelectingAllText = false;
    _contextMenuDocumentPosition = null;
    if (handle == _TextSelectionPart.a) {
      _textSelectAnchor = anchor.rect.topLeft - position;
      _selA = point;
    } else {
      _textSelectAnchor = anchor.rect.bottomRight - position;
      _selB = point;
    }
    _selectionHandleGlobalPosition = details.globalPosition;
    _selectionHandleElapsed = Duration.zero;
    _selectionHandleTicker ??= createTicker(_scrollSelectionHandle);
    _selectionHandleTicker!.start();
    _updateTextSelection();
    _requestFocus();
    widget.params.textSelectionParams?.onSelectionHandlePanStart?.call(anchor);
  }

  bool _updateSelectionHandlesPan(Offset? panTo) {
    if (panTo == null) {
      return false;
    }
    if (_selPartMoving == _TextSelectionPart.a) {
      final a = _findHandleTextAndIndex(panTo + _textSelectAnchor!);
      if (a == null) {
        return false;
      }
      if (_selA?.text == a.text && _selA?.index == a.index) return true;
      _selA = a;
    } else if (_selPartMoving == _TextSelectionPart.b) {
      final b = _findHandleTextAndIndex(panTo + _textSelectAnchor!);
      if (b == null) {
        return false;
      }
      if (_selB?.text == b.text && _selB?.index == b.index) return true;
      _selB = b;
    } else {
      return false;
    }
    _updateTextSelection();
    return true;
  }

  void _onSelectionHandlePanUpdate(_TextSelectionPart handle, DragUpdateDetails details) {
    if (_isInteractionGoingOn) return;
    if (_selectionHandleGlobalPosition == null) return;
    _selectionHandleGlobalPosition = details.globalPosition;
    _contextMenuDocumentPosition = null;
    _updateSelectionHandleAtPointer();
    // Notify drag update callback
    final anchor = handle == _TextSelectionPart.a ? _textSelA : _textSelB;
    if (anchor != null) {
      widget.params.textSelectionParams?.onSelectionHandlePanUpdate?.call(anchor, details.delta);
    }
  }

  void _onSelectionHandlePanEnd(_TextSelectionPart handle, DragEndDetails details) {
    if (_selectionHandleGlobalPosition == null) return;
    _updateSelectionHandlesPan(_globalToDocument(details.globalPosition));
    _stopSelectionHandleDrag();
    // Notify drag end callback before clearing state
    final anchor = handle == _TextSelectionPart.a ? _textSelA : _textSelB;
    if (anchor != null) {
      widget.params.textSelectionParams?.onSelectionHandlePanEnd?.call(anchor);
    }

    _selPartMoving = _TextSelectionPart.none;
    _isSelectingAllText = false;
    _updateTextSelection();
  }

  void _onSelectionHandleEnter(_TextSelectionPart handle, PointerEnterEvent details) {
    _hoverOn = handle;
    _invalidate();
  }

  void _onSelectionHandleExit(_TextSelectionPart handle, PointerExitEvent details) {
    _hoverOn = _TextSelectionPart.none;
    _invalidate();
  }

  void _onSelectionHandleHover(_TextSelectionPart handle, PointerHoverEvent details) {
    _hoverOn = handle;
    _invalidate();
  }

  void _clearTextSelections({bool invalidate = true}) {
    _stopSelectionHandleDrag();
    _setMagnifierVisible(false);
    _selA = _selB = null;
    _textSelA = _textSelB = null;
    _contextMenuDocumentPosition = null;
    _isSelectingAllText = false;
    _updateTextSelection(invalidate: invalidate);
  }
}
