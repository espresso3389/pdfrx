// ignore_for_file: public_member_api_docs
part of '../pdf_viewer.dart';

extension _PdfViewerRendering on _PdfViewerState {
  Rect _getCacheExtentRect() {
    final visibleRect = _visibleRect;
    return visibleRect.inflateHV(
      horizontal: visibleRect.width * widget.params.horizontalCacheExtent,
      vertical: visibleRect.height * widget.params.verticalCacheExtent,
    );
  }

  Rect? _documentToRenderBox(Rect rect, RenderBox renderBox) {
    final tl = _documentToGlobal(rect.topLeft);
    if (tl == null) return null;
    final br = _documentToGlobal(rect.bottomRight);
    if (br == null) return null;
    return Rect.fromPoints(renderBox.globalToLocal(tl), renderBox.globalToLocal(br));
  }

  /// [_CustomPainter] calls the function to paint PDF pages.
  void _paintPages(ui.Canvas canvas, ui.Size size) {
    if (!_initialized || !widget.params.isVisible) return;
    _updateTextCachePins();
    final visibleRect = _visibleRect;
    // Only scrolling sets the direction: a zoom restarts the measure, and small corrections are ignored.
    final anchor = _directionAnchor;
    if (anchor == null || _directionZoom != _currentZoom) {
      _directionAnchor = visibleRect.center;
      _directionZoom = _currentZoom;
    } else if ((visibleRect.center - anchor).distance * _currentZoom >= 8) {
      _readingDirection = visibleRect.center - anchor;
      _directionAnchor = visibleRect.center;
    }
    _paintPagesCustom(
      canvas,
      cache: _imageCache,
      maxImageCacheBytes: widget.params.maxImageBytesCachedOnMemory,
      targetRect: visibleRect,
      cacheTargetRect: _getCacheExtentRect(),
      scale: _currentZoom * MediaQuery.of(context).devicePixelRatio,
      enableLowResolutionPagePreview: widget.params.behaviorControlParams.enableLowResolutionPagePreview,
      filterQuality: FilterQuality.low,
    );
  }

  void _onImageBudgetChanged() {
    final maximumBytes = _imageBudget.maximumBytes;
    final needsUpdate =
        _imageBudgetEvictedOwnImage ||
        _imageCache.isWaitingForBudget ||
        _magnifierImageCache.isWaitingForBudget ||
        maximumBytes != _lastImageBudgetMaximumBytes;
    _lastImageBudgetMaximumBytes = maximumBytes;
    _imageBudgetEvictedOwnImage = false;
    // The next paint establishes which requests still need room. A ready viewer does not rebuild merely
    // because another owner committed or released an image in the shared budget.
    _imageCache.isWaitingForBudget = false;
    _magnifierImageCache.isWaitingForBudget = false;
    if (needsUpdate && mounted && widget.params.isVisible) _invalidate();
  }

  void _updateTextCachePins({bool keepVisible = true, bool keepSelection = true}) {
    if (_textCacheLease == null) return;
    final visible =
        keepVisible && widget.params.isVisible && _initialized && _pageLayoutIndex != null && _viewSize != null
        ? _pageLayoutIndex!.intersecting(_visibleRect)
        : const <int>[];
    final a = _selA?.text.pageNumber;
    final b = _selB?.text.pageNumber;
    final first = keepSelection && a != null && b != null ? min(a, b) : null;
    final last = keepSelection && a != null && b != null ? max(a, b) : null;
    final previous = _textCachePins;
    if (previous?.first == first && previous?.last == last && listEquals(previous?.visible, visible)) return;
    _textCachePins = (first: first, last: last, visible: visible);
    final pinned = {for (final i in visible) i + 1, ?first, ?last};
    _textCacheLease?.updatePinnedPages(pinned);
  }

  void _paintPagesCustom(
    ui.Canvas canvas, {
    required _PdfPageImageCache cache,
    required int maxImageCacheBytes,
    required double scale,
    required Rect targetRect,
    Rect? cacheTargetRect,
    bool enableLowResolutionPagePreview = true,
    FilterQuality filterQuality = FilterQuality.high,
  }) {
    if (!_canRenderCache(cache)) return;
    cache.isWaitingForBudget = false;
    final unusedPageList = <int>[];
    final previewRequests = <({PdfPage page, double scale, Rect rect})>[];
    final unmeasuredPageList = <int>[];
    // Pages inside the extent that are painting as a blank white rectangle
    // because no preview image has landed for them yet. This is the white-page
    // symptom itself, so trace it rather than inferring it from measurement.
    final whitePageList = <int>[];
    // Bounds of what this paint considers on-screen, so the trace can show
    // whether measurement is following the viewport or running away from it.
    int? firstInExtent, lastInExtent;
    final dropShadowPaint = widget.params.pageDropShadow?.toPaint()?..style = PaintingStyle.fill;
    final pageImageColorFilter = widget.params.pageImageColorFilter;
    cacheTargetRect ??= targetRect;
    // Only the main viewer's paint is tracked for PdfViewerController.visibleRenderState; not the magnifier's.
    final paintedVisiblePages = identical(cache, _imageCache) ? <int, _PaintedVisiblePage>{} : null;

    cache.visiblePageNumbers = _pageLayoutIndex!.intersecting(targetRect).map((i) => i + 1).toSet();
    final visibleArea = cache.visiblePageNumbers.fold(0.0, (area, pageNumber) {
      final r = _layout!.pageLayouts[pageNumber - 1].intersect(targetRect);
      return area + max(0.0, r.width) * max(0.0, r.height);
    });
    for (final pageNumber in cache.visiblePageNumbers) {
      final preview = cache.pagePreviewRenderings[pageNumber];
      if (preview?.priority == PdfPageRenderPriority.low) preview!.token.cancel();
    }
    for (final pageNumber in cache.pageImagePartialRenderingRequests.keys.toList()) {
      if (!cache.visiblePageNumbers.contains(pageNumber)) {
        cache.pageImagePartialRenderingRequests.remove(pageNumber)?.cancel();
      }
    }
    final pageIndices = _pageLayoutIndex!.intersecting(cacheTargetRect);
    if (identical(cache, _imageCache)) {
      final soleSpread = _soleSpreadToShow;
      _canvasLinkPainter.retainPages([
        for (final i in pageIndices)
          if (soleSpread == null || _layout!.spreadIndexOf(i + 1) == soleSpread) _document!.pages[i],
      ]);
    }
    final retainedPages = pageIndices.map((i) => i + 1).toSet();
    bool isAhead(Rect rect) {
      final offset = rect.center - targetRect.center;
      return offset.dx * _readingDirection.dx + offset.dy * _readingDirection.dy > 0;
    }

    double visibleAreaOf(Rect rect) {
      final visible = rect.intersect(targetRect);
      return max(0.0, visible.width) * max(0.0, visible.height);
    }

    // Visible pages first, the most visible of them first, then those ahead of the reader, then the nearest.
    // Without the area, a sliver of the page ahead renders before the page that fills the screen.
    int byPriority(Rect a, Rect b) {
      final aVisible = a.overlaps(targetRect);
      if (aVisible != b.overlaps(targetRect)) return aVisible ? -1 : 1;
      if (aVisible) {
        final byArea = visibleAreaOf(b).compareTo(visibleAreaOf(a));
        if (byArea != 0) return byArea;
      }
      final aAhead = isAhead(a);
      if (aAhead != isAhead(b)) return aAhead ? -1 : 1;
      return _distanceToRect(a, targetRect).compareTo(_distanceToRect(b, targetRect));
    }

    // Touched least important first, so that the budget evicts the farthest needed image first.
    // Unpinning can trim the budget, whose evictions remove entries from these maps.
    final images = cache.pageImages.entries.toList()
      ..sort((a, b) => byPriority(_layout!.pageLayouts[b.key - 1], _layout!.pageLayouts[a.key - 1]));
    for (final entry in images) {
      entry.value.budgetEntry?.touch(
        isPinned: cache.visiblePageNumbers.contains(entry.key),
        isNeeded: retainedPages.contains(entry.key),
      );
    }
    // Partials are requested only for visible pages, so an offscreen one is never needed again.
    for (final entry in cache.pageImagesPartial.entries.toList()) {
      final isVisible = cache.visiblePageNumbers.contains(entry.key);
      entry.value.budgetEntry?.touch(isPinned: isVisible, isNeeded: isVisible);
    }
    // Exhausted failures have no pending timer, but their retry budget also ends when the page leaves the extent.
    for (final pageNumber in {
      ...cache.pendingPageNumbers,
      ...cache.previewRenderFailures.keys,
      ...cache.partialRenderFailures.keys,
    }) {
      if (!retainedPages.contains(pageNumber)) {
        cache.cancelPendingRenderings(pageNumber);
        cache.clearRenderFailures(pageNumber);
      }
    }
    // Partials can exist without previews, including when low-resolution previews are disabled.
    unusedPageList.addAll(
      {
        ...cache.pageImages.keys,
        ...cache.pageImagesPartial.keys,
      }.where((pageNumber) => !retainedPages.contains(pageNumber)),
    );
    final soleSpread = _soleSpreadToShow;
    for (final i in pageIndices) {
      if (soleSpread != null && _layout!.spreadIndexOf(i + 1) != soleSpread) continue;
      final rect = _layout!.pageLayouts[i];
      final page = _document!.pages[i];
      firstInExtent ??= page.pageNumber;
      lastInExtent = page.pageNumber;
      // Measure visible pages whose dimensions are still estimates. Some
      // backends can render them before measurement, using those estimates.
      if (!page.isLoaded) {
        unmeasuredPageList.add(page.pageNumber);
      }
      final previewImage = cache.pageImages[page.pageNumber];
      final partial = cache.pageImagesPartial[page.pageNumber];

      final getPageRenderingScale =
          widget.params.getPageRenderingScale ??
          (context, page, controller, estimatedScale) {
            final max = widget.params.onePassRenderingSizeThreshold;
            if (page.width > max || page.height > max) {
              return min(max / page.width, max / page.height);
            }
            return estimatedScale;
          };

      final previewScale = getPageRenderingScale(
        context,
        page,
        _controller!,
        _sizeDelegate!.onePassRenderingScaleThreshold,
      );
      final previewScaleLimit = _boundedRenderingScale(
        previewScale,
        page.width,
        page.height,
        // Previews are not cropped, so every visible page charges its whole area.
        sharedArea: page.width * page.height * cache.visiblePageNumbers.length,
      );

      if (dropShadowPaint != null) {
        final offset = widget.params.pageDropShadow!.offset;
        final spread = widget.params.pageDropShadow!.spreadRadius;
        final shadowRect = rect.translate(offset.dx, offset.dy).inflateHV(horizontal: spread, vertical: spread);
        canvas.drawRect(shadowRect, dropShadowPaint);
      }

      if (widget.params.pageBackgroundPaintCallbacks != null) {
        for (final callback in widget.params.pageBackgroundPaintCallbacks!) {
          callback(canvas, rect, page);
        }
      }

      if (enableLowResolutionPagePreview && previewImage == null) {
        whitePageList.add(page.pageNumber);
      }

      if (enableLowResolutionPagePreview && previewImage != null) {
        canvas.drawImageRect(
          previewImage.image,
          Rect.fromLTWH(0, 0, previewImage.image.width.toDouble(), previewImage.image.height.toDouble()),
          rect,
          Paint()
            ..filterQuality = filterQuality
            ..colorFilter = pageImageColorFilter,
        );
      } else {
        canvas.drawRect(
          rect,
          Paint()
            ..color = Color(_pageBackgroundColor)
            ..style = PaintingStyle.fill
            ..colorFilter = pageImageColorFilter,
        );
      }

      final pageScale = page.width > 0 && page.height > 0
          ? scale * max(rect.width / page.width, rect.height / page.height)
          : 0.0;
      // A preview is kept while it is at least as sharp as the screen needs, or was sharpened while fewer pages
      // were visible; a smaller one that fitted the budget is not re-rendered just to reach the wanted scale.
      final previewImageScale = previewImage?.scale ?? 0;
      final shownPreviewScale =
          (previewImageScale > previewScaleLimit || previewImageScale >= pageScale) &&
              previewImageScale <=
                  _boundedRenderingScale(previewScale, page.width, page.height, sharedArea: page.width * page.height)
          ? previewImageScale
          : previewScaleLimit;
      // On-demand measurement invalidates the layout. Until then both images would use estimated dimensions.
      final canRequestImage = page.isLoaded || !_waitForPageDimensions;
      final needsPreview =
          canRequestImage &&
          enableLowResolutionPagePreview &&
          (previewImage == null || previewImage.isDirty || previewImage.scale != shownPreviewScale);
      if (needsPreview) {
        previewRequests.add((page: page, scale: previewScaleLimit, rect: rect));
      }
      _PartialImageRequestStatus? partialRequest;
      if (canRequestImage && (!enableLowResolutionPagePreview || pageScale > shownPreviewScale)) {
        // `scale` (not `pageScale`) converts document units to physical pixels.
        // `pageScale` additionally carries the layout-to-page-size ratio, which
        // `_createRealSizePartialImage` would apply a second time via
        // `pageRect.width * scale` -- under-rendering a layout strategy
        // that does not lay pages out at their natural size.
        partialRequest = _requestRealSizePartialImage(cache, page, scale, targetRect, visibleArea);
      }

      if ((!enableLowResolutionPagePreview || pageScale > shownPreviewScale) && partial != null) {
        partial.draw(canvas, rect, filterQuality, pageImageColorFilter);
      }

      if (paintedVisiblePages != null && cache.visiblePageNumbers.contains(page.pageNumber)) {
        paintedVisiblePages[page.pageNumber] = _describePaintedVisiblePage(
          page: page,
          rect: rect,
          previewScale: needsPreview ? previewScaleLimit : shownPreviewScale,
          enableLowResolutionPagePreview: enableLowResolutionPagePreview,
          needsPreview: needsPreview,
          partialRequest: partialRequest,
          previewImage: previewImage,
          partialImage: partial,
        );
      }

      // Guarded on the selection flag. Without this, paint loads structured text
      // for every page in the cache extent even when nothing can select it --
      // and on a scanned document that means parsing the entire content stream,
      // on the same worker isolate the render needs, to return zero fragments.
      // Only pages that are visible when their text arrives repaint: when the cache extent has more
      // pages than the text cache holds, repainting for the others evicts and reloads them in an
      // endless loop. Visibility is checked on completion because a page can scroll into view while
      // its prefetch is still pending, and later requests share that pending load.
      final pageNumber = page.pageNumber;
      final text = isTextSelectionEnabled
          ? _getCachedTextOrDelayLoadText(
              pageNumber,
              onTextLoaded: () {
                if (cache.visiblePageNumbers.contains(pageNumber)) _invalidate();
              },
            )
          : null;
      if (text != null) {
        final selectionInPage = _loadTextSelectionForPageNumber(page.pageNumber);
        if (selectionInPage != null) {
          final selectionColor = _selectionColorOf(context);
          for (final r in selectionInPage.enumerateFragmentBoundingRects()) {
            canvas.drawRect(
              r.bounds.toRectInDocument(page: page, pageRect: rect),
              Paint()
                ..color = selectionColor
                ..style = PaintingStyle.fill,
            );
          }
        }
      }

      if (_canvasLinkPainter.isEnabled) {
        _canvasLinkPainter.paintLinkHighlights(canvas, rect, page);
      }

      if (widget.params.pagePaintCallbacks != null) {
        for (final callback in widget.params.pagePaintCallbacks!) {
          callback(canvas, rect, page);
        }
      }
    }

    // The preview lock serves requests in call order, and the loop above walks pages by index -- so the page above
    // the viewport used to render before the one on screen. Ask in order of priority.
    previewRequests.sort((a, b) => byPriority(a.rect, b.rect));
    if (previewRequests.any((request) => cache.visiblePageNumbers.contains(request.page.pageNumber))) {
      for (final pageNumber in cache.pendingPageNumbers.toList()) {
        if (!cache.visiblePageNumbers.contains(pageNumber)) {
          // Deprioritizing a prefetch must not make a failed request eligible before its backoff expires.
          cache.cancelPendingRenderings(pageNumber, cancelRetryTimers: false);
        }
      }
    }
    // Once a request waits for pageImageCachingDelay, later offscreen ones wait too, so they keep their order.
    var deferred = false;
    for (final request in previewRequests) {
      deferred = _requestPagePreviewImageCached(cache, request.page, request.scale, defer: deferred) || deferred;
    }

    // Once per paint, after the loop: inside it the list was still growing and the cache was trimmed once per page.
    if (unusedPageList.isNotEmpty) {
      final currentPageNumber = _pageNumber;
      if (currentPageNumber != null && currentPageNumber > 0) {
        final currentPage = _document!.pages[currentPageNumber - 1];
        cache.removeCacheImagesIfCacheBytesExceedsLimit(
          unusedPageList,
          maxImageCacheBytes,
          currentPage,
          dist: (pageNumber) =>
              (_layout!.pageLayouts[pageNumber - 1].center - _layout!.pageLayouts[currentPage.pageNumber - 1].center)
                  .distanceSquared,
        );
      }
    }

    if (Pdfrx.debugLazyLoading && (unmeasuredPageList.isNotEmpty || whitePageList.isNotEmpty)) {
      // Paint runs on every frame, so log only when the picture actually
      // changes -- otherwise a single scroll buries the trace.
      final signature = '$firstInExtent-$lastInExtent/$unmeasuredPageList/$whitePageList';
      if (signature != _lastExtentSignature) {
        _lastExtentSignature = signature;
        pdfrxLazyLog(
          '#$_viewerInstanceId EXTENT pages $firstInExtent-$lastInExtent on screen '
          '(${lastInExtent! - firstInExtent! + 1} of ${_document!.pages.length}), '
          'unmeasured $unmeasuredPageList, white $whitePageList',
        );
      }
    }

    if (widget.params.behaviorControlParams.loadPageDimensionsOnDemand && unmeasuredPageList.isNotEmpty) {
      _ensureVisiblePagesMeasured(unmeasuredPageList);
    }

    if (paintedVisiblePages != null) {
      _paintedVisiblePages = _PaintedVisiblePages(_documentGeneration, targetRect, paintedVisiblePages);
      _controller?._visibleRenderState.update();
    }
  }

  /// Describes what [_paintPagesCustom] painted for a visible [page] and whether it is final.
  ///
  /// An image is final when the paint that drew it decided not to request a replacement, so this follows the
  /// viewer's own rendering decisions rather than duplicating them.
  _PaintedVisiblePage _describePaintedVisiblePage({
    required PdfPage page,
    required Rect rect,
    required double previewScale,
    required bool enableLowResolutionPagePreview,
    required bool needsPreview,
    required _PartialImageRequestStatus? partialRequest,
    required _PdfImageWithScale? previewImage,
    required _PdfImageWithScaleAndRect? partialImage,
  }) {
    if (!page.isLoaded) return _PaintedVisiblePage(rect: rect, kind: _VisiblePageImageKind.unmeasured);
    if (partialRequest != null) {
      return _PaintedVisiblePage(
        rect: rect,
        kind: _VisiblePageImageKind.partial,
        image: partialRequest.isCurrent ? partialImage : null,
        scale: partialRequest.scale,
        partialRect: partialRequest.rect,
      );
    }
    // Otherwise only the preview, if enabled, is painted: the page is at or below the preview scale, or too thin a
    // sliver of it is visible for a partial image.
    if (!enableLowResolutionPagePreview) return _PaintedVisiblePage(rect: rect, kind: _VisiblePageImageKind.none);
    // Same size check as _requestPagePreviewImageCached, which renders nothing below a pixel.
    if (page.width * previewScale < 1 || page.height * previewScale < 1) {
      return _PaintedVisiblePage(rect: rect, kind: _VisiblePageImageKind.none);
    }
    return _PaintedVisiblePage(
      rect: rect,
      kind: _VisiblePageImageKind.preview,
      image: needsPreview ? null : previewImage,
      scale: previewScale,
    );
  }

  /// Evaluates [PdfViewerController.visibleRenderState] from the latest paint and the current view and cache.
  ///
  /// A visible page is complete when the latest paint drew an image for it without requesting a replacement, and that
  /// image is still cached and not dirty. Comparing the painted viewport and page rectangles with the current ones
  /// catches scrolling, zooming, resizing, and relayout that have not been painted yet.
  PdfVisibleRenderState _evaluateVisibleRenderState() {
    final document = _document;
    if (!mounted || document == null) return PdfVisibleRenderState.detached;
    if (!widget.params.isVisible) return PdfVisibleRenderState.hidden;
    if (widget.documentRef.key != _documentRefKey) return PdfVisibleRenderState.pending;
    final layout = _layout;
    final pageLayoutIndex = _pageLayoutIndex;
    if (!_initialized || layout == null || pageLayoutIndex == null || _viewSize == null) {
      return PdfVisibleRenderState.pending;
    }
    final targetRect = _visibleRect;
    final visiblePageIndices = pageLayoutIndex.intersecting(targetRect);
    if (visiblePageIndices.isEmpty) return PdfVisibleRenderState.noVisiblePages;

    final painted = _paintedVisiblePages;
    if (painted == null ||
        painted.documentGeneration != _documentGeneration ||
        painted.targetRect != targetRect ||
        painted.pages.length != visiblePageIndices.length) {
      return PdfVisibleRenderState.pending;
    }

    final cache = _imageCache;
    var failed = false;
    for (final index in visiblePageIndices) {
      final pageNumber = index + 1;
      final entry = painted.pages[pageNumber];
      if (entry == null || entry.rect != layout.pageLayouts[index]) return PdfVisibleRenderState.pending;
      switch (entry.kind) {
        case _VisiblePageImageKind.none:
          continue;
        // A failure stays visible during the bounded retries, until an image is produced or the request changes.
        case _VisiblePageImageKind.unmeasured:
          if (!document.pages[index].isLoaded && _loadState.measurementFailures.containsKey(pageNumber)) {
            failed = true;
            continue;
          }
          return PdfVisibleRenderState.pending;
        case _VisiblePageImageKind.preview:
          final image = entry.image;
          if (image != null && identical(cache.pageImages[pageNumber], image) && !image.isDirty) continue;
          if (cache.previewRenderFailures[pageNumber]?.key == entry.scale) {
            failed = true;
            continue;
          }
          return PdfVisibleRenderState.pending;
        case _VisiblePageImageKind.partial:
          final image = entry.image;
          if (image != null && identical(cache.pageImagesPartial[pageNumber], image) && !image.isDirty) continue;
          final failure = cache.partialRenderFailures[pageNumber];
          if (failure != null && failure.key.rect == entry.partialRect && failure.key.scale == entry.scale) {
            failed = true;
            continue;
          }
          return PdfVisibleRenderState.pending;
      }
    }
    return failed ? PdfVisibleRenderState.failed : PdfVisibleRenderState.ready;
  }

  /// Visible work may exceed the budget unless other visible work already does; a prefetch never holds it back.
  bool get _onlyPrefetchesPending => _imageBudget.pendingBytes <= _imageBudget.speculativePendingBytes;

  bool get _waitForPageDimensions {
    final behavior = widget.params.behaviorControlParams;
    return behavior.loadPageDimensionsOnDemand && behavior.waitForPageDimensions;
  }

  /// Replaces the estimated dimensions of [pageNumbers] with real ones.
  ///
  /// Called from paint, so it has to be cheap and re-entrant: pages already in
  /// flight are skipped, and the resulting [PdfDocumentPageStatusChangedEvent]
  /// invalidates the viewer, which re-runs layout and picks the new sizes up.
  void _ensureVisiblePagesMeasured(List<int> pageNumbers) {
    final document = _document;
    if (document == null || !widget.params.isVisible) return;
    final generation = _visibilityGeneration;

    final toMeasure = <int>[];
    for (final pageNumber in pageNumbers) {
      if (_loadState.measurementFailures[pageNumber]?.canRetry == false) continue;
      if (_loadState.pagesBeingMeasured.add(pageNumber)) toMeasure.add(pageNumber);
    }
    if (toMeasure.isEmpty) return;

    // Deliberately not serialised here. Metadata loaders apply their results to
    // the current page snapshot without overwriting concurrent edits. Queueing
    // them here would mean one slow page -- a measurement that
    // faults a block and waits on the network -- holding up every other visible
    // page behind it, which shows up as a screen of blank pages instead of one.
    Future.microtask(() async {
      if (!mounted || !widget.params.isVisible || generation != _visibilityGeneration || _document != document) {
        _loadState.pagesBeingMeasured.removeAll(toMeasure);
        return;
      }
      final pending = toMeasure.where((n) => !document.pages[n - 1].isLoaded).toList();
      if (pending.isEmpty) {
        _loadState.pagesBeingMeasured.removeAll(toMeasure);
        return;
      }
      if (Pdfrx.debugLazyLoading) {
        pdfrxLazyLog('#$_viewerInstanceId MEASURE requesting pages $pending');
      }
      final sw = Pdfrx.debugLazyLoading ? (Stopwatch()..start()) : null;
      final bytesAtStart = Pdfrx.debugBytesFetched;
      try {
        final before = Pdfrx.debugLazyLoading
            ? {for (final n in pending) n: _fmtPageSize(document.pages[n - 1])}
            : null;
        await document.loadPageMetadata(pageNumbers: pending);
        if (Pdfrx.debugLazyLoading && mounted && _document == document) {
          final changed = <String>[];
          for (final n in pending) {
            final after = _fmtPageSize(document.pages[n - 1]);
            if (before![n] != after) changed.add('p$n ${before[n]} -> $after');
          }
          final fetched = Pdfrx.debugBytesFetched - bytesAtStart;
          pdfrxLazyLog(
            '#$_viewerInstanceId MEASURE done ${pending.length} page(s) in ${sw!.elapsedMilliseconds}ms  '
            '${fetched > 0 ? 'NETWORK ${(fetched / 1024).toStringAsFixed(0)}KB fetched' : 'cache hit, no network'}'
            '${changed.isEmpty ? '' : '; size changed: ${changed.join(", ")}'}',
          );
        }
      } catch (e) {
        // Only hold this against the page if the viewer and document are still
        // the ones that asked. A throw during teardown says nothing about
        // whether the page is readable, and counting it would leave the page
        // blank for the rest of the session.
        if (mounted && _document == document) {
          for (final n in pending) {
            final failure = _loadState.measurementFailures[n] ??= _RetryBudget();
            failure.record(_waitForPageDimensions ? _retryWhenVisible : null);
          }
          if (_initialMeasurementFailed) _loadState.completeInitialPageImageWaiter();
          debugPrint(
            'PdfViewer: failed to measure pages $pending '
            '(attempt ${_loadState.measurementFailures[pending.first]?.attempts} of ${_RetryBudget.maxAttempts}): $e',
          );
        }
      } finally {
        _loadState.pagesBeingMeasured.removeAll(toMeasure);
        // A failure does not necessarily repaint, so report it here.
        if (mounted && _document == document) _controller?._visibleRenderState.update();
      }
    });
  }

  Color _selectionColorOf(BuildContext context) =>
      Theme.of(context).textSelectionTheme.selectionColor ??
      DefaultSelectionStyle.of(context).selectionColor ??
      DefaultSelectionStyle.defaultColor;

  /// Loads text for the specified page number.
  ///
  /// If the text is not loaded yet, it will be loaded asynchronously
  /// and [onTextLoaded] callback will be called when the text is loaded.
  /// If [onTextLoaded] is not provided and [invalidate] is true, the widget will be rebuilt when the text is loaded.
  PdfPageText? _getCachedTextOrDelayLoadText(int pageNumber, {void Function()? onTextLoaded, bool invalidate = true}) {
    final document = _document;
    if (document == null || !widget.params.isVisible || pageNumber > document.pages.length) return null;
    final page = document.pages[pageNumber - 1];
    if (!page.isLoaded) return null;
    final text = _textCache?.get(pageNumber);
    if (text != null) return text;
    if (onTextLoaded == null && invalidate) {
      onTextLoaded = _invalidate;
    }
    _loadTextAsync(pageNumber, onTextLoaded: onTextLoaded);
    return null;
  }

  Future<PdfPageText?> _loadTextAsync(int pageNumber, {void Function()? onTextLoaded, bool allowHidden = false}) {
    final document = _document;
    final cache = _textCache;
    final generation = _resourceGeneration;
    bool isActive() =>
        mounted &&
        document == _document &&
        (allowHidden || (widget.params.isVisible && generation == _resourceGeneration));
    if (document == null || cache == null || !isActive() || pageNumber > document.pages.length) return Future.value();
    final page = document.pages[pageNumber - 1];
    if (!page.isLoaded) return Future.value();
    final text = cache.get(pageNumber);
    if (text != null) return Future.value(text);
    final pending = _pendingTextLoads[pageNumber];
    if (pending != null && !allowHidden) return pending;
    late final Future<PdfPageText?> future;
    future =
        synchronized(() async {
          if (!isActive() || pageNumber > document.pages.length) return null;
          final cached = cache.get(pageNumber);
          if (cached != null) {
            onTextLoaded?.call();
            return cached;
          }
          final page = document.pages[pageNumber - 1];
          if (!page.isLoaded) return null;
          final sw = Pdfrx.debugLazyLoading ? (Stopwatch()..start()) : null;
          final bytesAtStart = Pdfrx.debugBytesFetched;
          final text = await cache.load(page);
          if (!isActive() || pageNumber > document.pages.length || !identical(page, document.pages[pageNumber - 1])) {
            return null;
          }
          if (sw != null) {
            final fetched = Pdfrx.debugBytesFetched - bytesAtStart;
            pdfrxLazyLog(
              '#$_viewerInstanceId TEXT p$pageNumber loaded ${text.fragments.length} fragment(s) '
              'in ${sw.elapsedMilliseconds}ms  '
              '${fetched > 0 ? 'NETWORK ${(fetched / 1024).toStringAsFixed(0)}KB' : 'cache hit'}',
            );
          }
          onTextLoaded?.call();
          return text;
        }).whenComplete(() {
          if (identical(_pendingTextLoads[pageNumber], future)) _pendingTextLoads.remove(pageNumber);
        });
    return _pendingTextLoads[pageNumber] = future;
  }

  bool _hitTestForTextSelection(ui.Offset position) {
    if (_selPartMoving != _TextSelectionPart.free && enableSelectionHandles) return false;
    if (_document == null || _layout == null) return false;
    for (final i in _pageLayoutIndex!.containing(position)) {
      final pageRect = _layout!.pageLayouts[i];
      if (!pageRect.contains(position)) continue;
      final page = _document!.pages[i];
      final text = _getCachedTextOrDelayLoadText(
        page.pageNumber,
        invalidate: false,
      ); // the routine may be called multiple times, we can ignore the chance
      if (text == null) continue;
      for (final f in text.fragments) {
        final rect = f.bounds.toRectInDocument(page: page, pageRect: pageRect).inflate(_hitTestMargin);
        if (rect.contains(position)) {
          return true;
        }
      }
    }
    return false;
  }

  void _invalidate({bool relayout = false}) {
    if (relayout) _layoutDirty = true;
    _updateStream.add(_txController.value);
    // Leave the ready state as soon as the view or cache changes, without waiting for the repaint.
    _controller?._visibleRenderState.update();
  }

  void _releaseCachedImages({required bool keepVisible}) {
    final keep = <int>{};
    final layout = _layout;
    if (keepVisible && layout != null && _initialized && _viewSize != null) {
      final visible = _visibleRect;
      keep.addAll(_pageLayoutIndex!.intersecting(visible).map((i) => i + 1));
    }
    _imageCache.releaseImagesExcept(keep);
    _magnifierImageCache.releaseImagesExcept(const {});
    if (!keepVisible) _invalidate();
  }

  void _releaseCachedResources({required bool keepVisible, required bool keepSelection}) {
    _resourceGeneration++;
    _pendingTextLoads.clear();
    if (!keepSelection) _clearTextSelections(invalidate: false);
    _updateTextCachePins(keepVisible: keepVisible, keepSelection: keepSelection);
    _textCache?.clear(keepPinned: true);
    _textSemanticsCache.clear();
    _textSelectionIndexes.clear();
    _canvasLinkPainter.resetAll();
    _releaseCachedImages(keepVisible: keepVisible && widget.params.isVisible);
  }

  /// 0 for a rect that overlaps [target], otherwise the gap between them.
  static double _distanceToRect(Rect rect, Rect target) {
    final dx = max(0.0, max(target.left - rect.right, rect.left - target.right));
    final dy = max(0.0, max(target.top - rect.bottom, rect.top - target.bottom));
    return dx * dx + dy * dy;
  }

  /// Scales the images that share the rendering limit alike so that their pixels fit it together.
  /// [sharedArea] is their combined area, in the units of [width] and [height].
  double _boundedRenderingScale(double scale, double width, double height, {required double sharedArea}) {
    if (widget.params.imageCacheBudget == null) return scale;
    if (!scale.isFinite || scale <= 0 || !width.isFinite || !height.isFinite || width <= 0 || height <= 0) return 0;
    final maximumBytes = min(_imageBudget.maximumBytes, widget.params.maxImageBytesCachedOnMemory);
    final maxPixels = max(1, maximumBytes ~/ 12);
    return max(1 / min(width, height), min(scale, sqrt(maxPixels / max(width * height, sharedArea))));
  }

  bool _retainImage(
    _PdfPageImageCache cache,
    int pageNumber,
    _PdfImageWithScale image,
    PdfImageReservation reservation, {
    bool partial = false,
  }) {
    if (!_canRenderCache(cache)) {
      image.dispose();
      return false;
    }
    final entry = reservation.commit(
      retainedBytes: image.width * image.height * 8,
      isPinned: cache.visiblePageNumbers.contains(pageNumber),
      isNeeded: true,
      onEvict: () {
        _imageBudgetEvictedOwnImage = true;
        if (partial) {
          if (identical(cache.pageImagesPartial[pageNumber], image)) cache.pageImagesPartial.remove(pageNumber);
        } else {
          if (identical(cache.pageImages[pageNumber], image)) cache.pageImages.remove(pageNumber);
        }
        image.dispose();
      },
    );
    if (entry == null) {
      cache.isWaitingForBudget = true;
      image.dispose();
      return false;
    }
    image.budgetEntry = entry;
    return true;
  }

  /// Returns whether the request waits for pageImageCachingDelay.
  bool _requestPagePreviewImageCached(_PdfPageImageCache cache, PdfPage page, double scale, {bool defer = false}) {
    if (!_canRenderCache(cache)) return false;
    final width = page.width * scale;
    final height = page.height * scale;
    if (width < 1 || height < 1) return false;
    if (!_canRetryRender(cache.previewRenderFailures, page.pageNumber, scale)) return false;

    // if this is the first time to render the page, render it immediately
    if (!cache.pageImages.containsKey(page.pageNumber) &&
        (!defer || cache.visiblePageNumbers.contains(page.pageNumber))) {
      _cachePagePreviewImage(cache, page, width, height, scale);
      return false;
    }

    cache.pageImageRenderingTimers[page.pageNumber]?.cancel();
    if (!mounted || !widget.params.isVisible) return false;
    cache.pageImageRenderingTimers[page.pageNumber] = Timer(
      widget.params.behaviorControlParams.pageImageCachingDelay,
      () => _cachePagePreviewImage(cache, page, width, height, scale),
    );
    return true;
  }

  Future<void> _cachePagePreviewImage(
    _PdfPageImageCache cache,
    PdfPage page,
    double width,
    double height,
    double scale,
  ) async {
    if (!_canRenderCache(cache)) return;
    if (!_canRetryRender(cache.previewRenderFailures, page.pageNumber, scale)) return;
    final requestedScale = scale;
    final prev = cache.pageImages[page.pageNumber];
    if (prev != null && !prev.isDirty && prev.scale == scale) return;
    final cancellationToken = page.createCancellationToken();
    final priority = cache.visiblePageNumbers.contains(page.pageNumber)
        ? PdfPageRenderPriority.high
        : PdfPageRenderPriority.low;
    if (!cache.beginPagePreviewRendering(page.pageNumber, cancellationToken, priority)) return;

    cache.addCancellationToken(page.pageNumber, cancellationToken);

    // The engine must receive requests directly so visible work can overtake queued prefetches.
    final sw = Pdfrx.debugLazyLoading ? (Stopwatch()..start()) : null;
    final bytesAtRequest = Pdfrx.debugBytesFetched;
    try {
      await Future<void>.sync(() async {
        if (!mounted || !widget.params.isVisible || cancellationToken.isCanceled) {
          if (sw != null) {
            pdfrxLazyLog(
              '#$_viewerInstanceId RENDER p${page.pageNumber} abandoned before render '
              '(${!mounted ? 'viewer gone' : 'cancelled -- page left the cache extent'})',
            );
          }
          return;
        }
        final prev = cache.pageImages[page.pageNumber];
        if (prev != null && !prev.isDirty && prev.scale == scale) return;
        var bytes = (max(1, width.toInt()) * max(1, height.toInt()) * 12).toInt();
        if (priority == PdfPageRenderPriority.low) {
          // Prefetch must not evict images that the next paint would request again, so it shrinks to fit.
          // It waits while other work is in flight, which repaints when it releases its room.
          // The page's own preview counts as room, since the new one replaces it.
          final reservable = _imageBudget.reservableBytes(keepNeeded: true) + (prev?.budgetEntry?.bytes ?? 0);
          // Measured on the unrounded size, so that the rounded-down result always fits.
          final fit = bytes <= reservable ? 1.0 : sqrt(reservable / (width * height * 12));
          if (fit < 1 && (fit < 0.5 || _imageBudget.pendingBytes > 0)) {
            cache.isWaitingForBudget = true;
            return;
          }
          // A shrunk preview is replaced only by a clearly sharper one, so that freed room cannot cause churn.
          if (fit < 1 && prev != null && !prev.isDirty && prev.scale <= scale && scale * fit < prev.scale * 1.1) {
            cache.isWaitingForBudget = true;
            return;
          }
          if (fit < 1) {
            width *= fit;
            height *= fit;
            scale *= fit;
            bytes = (max(1, width.toInt()) * max(1, height.toInt()) * 12).toInt();
          }
          if (bytes > _imageBudget.reservableBytes(keepNeeded: true)) prev?.budgetEntry?.touch(isNeeded: false);
        }
        final reservation = _imageBudget.tryReserve(
          bytes,
          allowOverBudget: cache.visiblePageNumbers.contains(page.pageNumber) && _onlyPrefetchesPending,
          keepNeeded: priority == PdfPageRenderPriority.low,
        );
        if (reservation == null) {
          cache.isWaitingForBudget = true;
          return;
        }
        ui.Image? rendered;
        try {
          rendered = await page.renderForDisplay(
            fullWidth: width,
            fullHeight: height,
            backgroundColor: _pageBackgroundColor,
            darkMode: widget.params.darkMode,
            annotationRenderingMode: widget.params.annotationRenderingMode,
            flags: widget.params.limitRenderingCache ? PdfPageRenderFlags.limitedImageCache : PdfPageRenderFlags.none,
            cancellationToken: cancellationToken,
            priority: priority,
          );
          if (rendered == null || !mounted || !widget.params.isVisible || cancellationToken.isCanceled) {
            if (rendered == null && mounted && widget.params.isVisible && !cancellationToken.isCanceled) {
              _recordRenderFailure(cache.previewRenderFailures, page.pageNumber, requestedScale);
            }
            if (sw != null) {
              // A null here is a silent failure that leaves the page white --
              // pdfium declined to produce a bitmap and nothing upstream records
              // it. Note render does not require the page to be measured: it
              // happily renders at the estimated size.
              final why = rendered == null
                  ? 'pdfium returned no image'
                  : (!mounted ? 'viewer gone' : 'cancelled mid-render');
              pdfrxLazyLog(
                '#$_viewerInstanceId RENDER p${page.pageNumber} FAILED -- $why '
                '(total ${sw.elapsedMilliseconds}ms)',
              );
            }
            return;
          }

          final newImage = _PdfImageWithScale(rendered, scale, pageGeometry: _pageGeometryOf(page));
          rendered = null;
          if (!mounted || !widget.params.isVisible || cancellationToken.isCanceled) {
            newImage.dispose();
            return;
          }
          if (!_retainImage(cache, page.pageNumber, newImage, reservation)) return;
          cache.pageImages[page.pageNumber]?.dispose();
          cache.pageImages[page.pageNumber] = newImage;
          cache.previewRenderFailures.remove(page.pageNumber)?.dispose();
          if (identical(cache, _imageCache)) _completeInitialPageImageWaiterIfReady();
          if (sw != null) {
            final fetched = Pdfrx.debugBytesFetched - bytesAtRequest;
            pdfrxLazyLog(
              '#$_viewerInstanceId RENDER p${page.pageNumber} ok ${width.round()}x${height.round()} '
              'in ${sw.elapsedMilliseconds}ms including engine queue  '
              '${fetched > 0 ? 'NETWORK ${(fetched / 1024).toStringAsFixed(0)}KB' : 'cache hit'}',
            );
          }
          _invalidate();
        } catch (e) {
          if (mounted && widget.params.isVisible && !cancellationToken.isCanceled) {
            _recordRenderFailure(cache.previewRenderFailures, page.pageNumber, requestedScale);
          }
          if (sw != null) {
            pdfrxLazyLog('#$_viewerInstanceId RENDER p${page.pageNumber} THREW after ${sw.elapsedMilliseconds}ms: $e');
          }
          return; // ignore error
        } finally {
          rendered?.dispose();
          reservation.dispose();
        }
      });
    } finally {
      cache.endPagePreviewRendering(page.pageNumber, cancellationToken);
      // A page may leave the cache extent only transiently while progressive
      // loading updates the layout. Repaint after its canceled request drains
      // so the current extent, rather than the stale one, decides whether the
      // page needs a new preview.
      if (mounted && cancellationToken.isCanceled) _invalidate();
      // A failure does not necessarily repaint, so report it here.
      if (mounted && identical(cache, _imageCache)) _controller?._visibleRenderState.update();
    }
  }

  /// Requests a partial covering the visible part of [page], reusing cached or pending coverage when possible.
  ///
  /// Returns the wanted rectangle and scale, or null when no partial image can be requested.
  _PartialImageRequestStatus? _requestRealSizePartialImage(
    _PdfPageImageCache cache,
    PdfPage page,
    double scale,
    Rect targetRect,
    double visibleArea,
  ) {
    if (!_canRenderCache(cache)) return null;
    final pageRect = _layout!.pageLayouts[page.pageNumber - 1];
    final visibleRect = pageRect.intersect(targetRect);
    scale = _boundedRenderingScale(scale, visibleRect.width, visibleRect.height, sharedArea: visibleArea);
    if (visibleRect.width < 1 || visibleRect.height < 1) return null;
    final exact = partialRenderingRegion(pageRect, visibleRect, scale);
    if (exact != null && (exact.width < 1 || exact.height < 1)) return null;
    // Extra pixels share the visible pages' limit; they cannot lower the visible region's rendering scale.
    final maximumBytes = min(_imageBudget.maximumBytes, widget.params.maxImageBytesCachedOnMemory);
    final share = visibleArea > 0 ? visibleRect.width * visibleRect.height / visibleArea : 0.0;
    final maximumPixels = max(exact?.pixels ?? 0, (maximumBytes / 12 * share).floor());
    bool covers(PartialRenderingRegion region) =>
        region.pixels <= maximumPixels && region.covers(pageRect, visibleRect, scale);

    final prev = cache.pageImagesPartial[page.pageNumber];
    if (prev != null && !prev.isDirty && covers(prev.region)) {
      // A pending replacement from an excursion outside this region must not replace it after panning back.
      cache.cancelPendingPartialRendering(page.pageNumber);
      return (rect: prev.rect, scale: scale, isCurrent: true);
    }
    final pending = cache.pageImagePartialRenderingRequests[page.pageNumber];
    if (pending != null && !pending.cancellationToken.isCanceled && covers(pending.region)) {
      return (rect: pending.region.rect, scale: scale, isCurrent: false);
    }
    final failed = cache.partialRenderFailures[page.pageNumber]?.key;
    final region = failed != null && covers(failed)
        ? failed
        : partialRenderingRegion(
            pageRect,
            visibleRect,
            scale,
            maximumPixels: min(maximumPixels, _imageBudget.reservableBytes() ~/ 12),
          );
    if (region == null) return null;
    final status = (rect: region.rect, scale: scale, isCurrent: false);
    if (!_canRetryRender(cache.partialRenderFailures, page.pageNumber, region)) return status;

    cache.pageImagePartialRenderingRequests[page.pageNumber]?.cancel();

    final cancellationToken = page.createCancellationToken();
    late final _PdfPartialImageRenderingRequest request;
    request = _PdfPartialImageRenderingRequest(
      Timer(widget.params.behaviorControlParams.partialImageLoadingDelay, () async {
        if (cache.pageImagePartialRenderingRequests[page.pageNumber] != request) return;
        try {
          if (!_canRenderCache(cache) || cancellationToken.isCanceled) return;
          final newImage = await _createRealSizePartialImage(cache, page, region, cancellationToken);
          if (newImage != null && cache.pageImagePartialRenderingRequests[page.pageNumber] == request) {
            cache.pageImagesPartial.remove(page.pageNumber)?.dispose();
            cache.pageImagesPartial[page.pageNumber] = newImage;
            cache.partialRenderFailures.remove(page.pageNumber)?.dispose();
            if (identical(cache, _imageCache)) _completeInitialPageImageWaiterIfReady();
            _invalidate();
          } else {
            newImage?.dispose();
          }
        } finally {
          if (cache.pageImagePartialRenderingRequests[page.pageNumber] == request) {
            cache.pageImagePartialRenderingRequests.remove(page.pageNumber);
            // A failure does not necessarily repaint, so report it here.
            if (mounted && identical(cache, _imageCache)) _controller?._visibleRenderState.update();
          }
        }
      }),
      cancellationToken,
      region,
    );
    cache.pageImagePartialRenderingRequests[page.pageNumber] = request;
    return status;
  }

  Future<_PdfImageWithScaleAndRect?> _createRealSizePartialImage(
    _PdfPageImageCache cache,
    PdfPage page,
    PartialRenderingRegion region,
    PdfPageRenderCancellationToken cancellationToken,
  ) async {
    bool isCurrent() =>
        _canRenderCache(cache) &&
        !cancellationToken.isCanceled &&
        page.pageNumber <= _layout!.pageLayouts.length &&
        _layout!.pageLayouts[page.pageNumber - 1] == region.pageRect;
    if (!isCurrent()) return null;
    // Recorded for PdfViewerController.visibleRenderState when no image can be produced for this request.
    void recordFailure() {
      if (!mounted || !widget.params.isVisible || cancellationToken.isCanceled) return;
      final pageNumber = page.pageNumber;
      _recordRenderFailure(cache.partialRenderFailures, pageNumber, region);
      if (isCurrent() &&
          cache.partialRenderFailures[pageNumber]?.exhausted == true &&
          cache.pageImagesPartial[pageNumber]?.isFromPreviousDocument == true) {
        // Reveal the current preview when a stale crop cannot be replaced.
        cache.pageImagesPartial.remove(pageNumber)?.dispose();
        _invalidate();
      }
    }

    final fullWidth = region.pageRect.width * region.scale;
    final fullHeight = region.pageRect.height * region.scale;
    if (!fullWidth.isFinite || !fullHeight.isFinite) {
      recordFailure();
      return null;
    }
    final x = region.x, y = region.y, width = region.width, height = region.height;
    // Nothing to render, which is not a failure; see _requestRealSizePartialImage.
    if (width < 1 || height < 1) return null;

    var flags = 0;
    if (widget.params.limitRenderingCache) flags |= PdfPageRenderFlags.limitedImageCache;

    ui.Image? rendered;
    final reservation = _imageBudget.tryReserve(
      width * height * 12,
      allowOverBudget: cache.visiblePageNumbers.contains(page.pageNumber) && _onlyPrefetchesPending,
    );
    if (reservation == null) {
      cache.isWaitingForBudget = true;
      return null;
    }
    try {
      rendered = await page.renderForDisplay(
        x: x,
        y: y,
        width: width,
        height: height,
        fullWidth: fullWidth,
        fullHeight: fullHeight,
        backgroundColor: _pageBackgroundColor,
        darkMode: widget.params.darkMode,
        annotationRenderingMode: widget.params.annotationRenderingMode,
        flags: flags,
        cancellationToken: cancellationToken,
        priority: PdfPageRenderPriority.high,
      );
      if (rendered == null || !isCurrent()) {
        if (rendered == null && !cancellationToken.isCanceled) recordFailure();
        return null;
      }
      final image = _PdfImageWithScaleAndRect(rendered, region, pageGeometry: _pageGeometryOf(page));
      rendered = null;
      if (!isCurrent()) {
        image.dispose();
        return null;
      }
      if (!_retainImage(cache, page.pageNumber, image, reservation, partial: true)) return null;
      return image;
    } catch (e) {
      if (!cancellationToken.isCanceled) recordFailure();
      return null; // ignore error
    } finally {
      rendered?.dispose();
      reservation.dispose();
    }
  }

  /// A changed render target gets a fresh retry budget; ordinary repaints do not.
  bool _canRetryRender<K>(Map<int, _PdfImageRenderFailure<K>> failures, int pageNumber, K key) {
    final failure = failures[pageNumber];
    if (failure == null) return true;
    if (failure.key == key) return failure.canRetry;
    failures.remove(pageNumber)?.dispose();
    return true;
  }

  void _recordRenderFailure<K>(Map<int, _PdfImageRenderFailure<K>> failures, int pageNumber, K key) {
    var failure = failures[pageNumber];
    if (failure == null || failure.key != key) {
      failure?.dispose();
      failure = failures[pageNumber] = _PdfImageRenderFailure(key);
    }
    failure.record(_retryWhenVisible);
  }

  void _retryWhenVisible() {
    if (mounted && widget.params.isVisible) _invalidate();
  }

  void _retryFailedRenderings() {
    _imageCache.clearAllRenderFailures();
    _magnifierImageCache.clearAllRenderFailures();
    _loadState.clearMeasurementFailures();
    _invalidate();
  }
}
