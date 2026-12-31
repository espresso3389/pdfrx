// ignore_for_file: public_member_api_docs
part of '../pdf_viewer.dart';

class _PdfPageImageCache {
  /// Whether a request in the current paint or its delayed work could not obtain image memory.
  bool isWaitingForBudget = false;
  Set<int> visiblePageNumbers = {};
  final pageImages = <int, _PdfImageWithScale>{};
  final pageImageRenderingTimers = <int, Timer>{};
  final pageImagesPartial = <int, _PdfImageWithScaleAndRect>{};
  final cancellationTokens = <int, List<PdfPageRenderCancellationToken>>{};
  final pagePreviewRenderings = <int, ({PdfPageRenderCancellationToken token, PdfPageRenderPriority priority})>{};
  final pageImagePartialRenderingRequests = <int, _PdfPartialImageRenderingRequest>{};

  /// Failed preview requests and their bounded retries, by page number; see
  /// [_PdfViewerRendering._evaluateVisibleRenderState].
  final previewRenderFailures = <int, _PdfImageRenderFailure<double>>{};

  /// Failed partial requests and their bounded retries, by page number.
  final partialRenderFailures = <int, _PdfImageRenderFailure<PartialRenderingRegion>>{};

  void clearRenderFailures(int pageNumber) {
    previewRenderFailures.remove(pageNumber)?.dispose();
    partialRenderFailures.remove(pageNumber)?.dispose();
  }

  void clearAllRenderFailures() {
    for (final failure in previewRenderFailures.values) {
      failure.dispose();
    }
    for (final failure in partialRenderFailures.values) {
      failure.dispose();
    }
    previewRenderFailures.clear();
    partialRenderFailures.clear();
  }

  Iterable<int> get pendingPageNumbers => {
    ...pageImageRenderingTimers.keys,
    ...cancellationTokens.keys,
    ...pageImagePartialRenderingRequests.keys,
    ...previewRenderFailures.entries.where((entry) => entry.value.hasPendingRetry).map((entry) => entry.key),
    ...partialRenderFailures.entries.where((entry) => entry.value.hasPendingRetry).map((entry) => entry.key),
  };

  void addCancellationToken(int pageNumber, PdfPageRenderCancellationToken token) {
    var tokens = cancellationTokens.putIfAbsent(pageNumber, () => []);
    tokens.add(token);
  }

  bool beginPagePreviewRendering(int pageNumber, PdfPageRenderCancellationToken token, PdfPageRenderPriority priority) {
    if (pagePreviewRenderings.containsKey(pageNumber)) return false;
    pagePreviewRenderings[pageNumber] = (token: token, priority: priority);
    return true;
  }

  void endPagePreviewRendering(int pageNumber, PdfPageRenderCancellationToken token) {
    pagePreviewRenderings.remove(pageNumber);
    final tokens = cancellationTokens[pageNumber];
    tokens?.remove(token);
    if (tokens?.isEmpty ?? false) cancellationTokens.remove(pageNumber);
  }

  void releaseAllImages() {
    cancelAllPendingRenderings();
    for (final timer in pageImageRenderingTimers.values) {
      timer.cancel();
    }
    pageImageRenderingTimers.clear();
    for (final request in pageImagePartialRenderingRequests.values) {
      request.cancel();
    }
    pageImagePartialRenderingRequests.clear();
    for (final image in pageImages.values) {
      image.dispose();
    }
    pageImages.clear();
    for (final image in pageImagesPartial.values) {
      image.dispose();
    }
    pageImagesPartial.clear();
    clearAllRenderFailures();
  }

  /// Disposes every image except those of [keep], cancelling their pending renders; see
  /// [PdfViewerController.releaseCachedImages].
  void releaseImagesExcept(Set<int> keep) {
    // Keeping visible pages also keeps their wait for a reservation. This operation need not cause a paint.
    if (keep.isEmpty) isWaitingForBudget = false;
    _releaseImagesWhere((pageNumber) => !keep.contains(pageNumber));
  }

  /// Releases removed page slots before cache entries are compared with the new layout.
  void releaseImagesAfter(int lastPageNumber) => _releaseImagesWhere((pageNumber) => pageNumber > lastPageNumber);

  void _releaseImagesWhere(bool Function(int pageNumber) shouldRelease) {
    final pageNumbers = {
      ...pageImages.keys,
      ...pageImagesPartial.keys,
      ...pageImageRenderingTimers.keys,
      ...cancellationTokens.keys,
      ...pageImagePartialRenderingRequests.keys,
      ...previewRenderFailures.keys,
      ...partialRenderFailures.keys,
    };
    for (final pageNumber in pageNumbers) {
      if (!shouldRelease(pageNumber)) continue;
      cancelPendingRenderings(pageNumber);
      pageImages.remove(pageNumber)?.dispose();
      pageImagesPartial.remove(pageNumber)?.dispose();
      clearRenderFailures(pageNumber);
    }
  }

  void cancelPendingPartialRendering(int pageNumber) {
    pageImagePartialRenderingRequests.remove(pageNumber)?.cancel();
  }

  void cancelPendingRenderings(int pageNumber, {bool cancelRetryTimers = true}) {
    pageImageRenderingTimers.remove(pageNumber)?.cancel();
    if (cancelRetryTimers) {
      previewRenderFailures[pageNumber]?.dispose();
      partialRenderFailures[pageNumber]?.dispose();
    }
    cancelPendingPartialRendering(pageNumber);
    final tokens = cancellationTokens.remove(pageNumber);
    if (tokens != null) {
      for (final token in tokens) {
        token.cancel();
      }
      tokens.clear();
    }
  }

  void cancelAllPendingRenderings() {
    isWaitingForBudget = false;
    for (final pageNumber in pendingPageNumbers.toList()) {
      cancelPendingRenderings(pageNumber);
    }
    cancellationTokens.clear();
  }

  /// Cancels work for the replaced document and keeps the images as dirty placeholders until [document] renders
  /// their replacements, except those of pages [document] has measured with another geometry.
  void retainImagesAsStale(PdfDocument document) {
    cancelAllPendingRenderings();
    clearAllRenderFailures();
    bool matches(_PdfImageWithScale? image, PdfPage page) =>
        image == null || !page.isLoaded || image.pageGeometry == _pageGeometryOf(page);
    _releaseImagesWhere((pageNumber) {
      if (pageNumber > document.pages.length) return true;
      final page = document.pages[pageNumber - 1];
      return !matches(pageImages[pageNumber], page) || !matches(pageImagesPartial[pageNumber], page);
    });
    for (final image in pageImages.values) {
      image.isDirty = true;
    }
    for (final image in pageImagesPartial.values) {
      image.isDirty = true;
      image.isFromPreviousDocument = true;
    }
  }

  /// Keeps fallback bitmaps when [page] is supplied (in-place page updates), removing them only when [page] is `null`
  /// (for example, when a different page moved into this slot).
  ///
  /// When [forceDirty] is `true`, existing bitmaps are always marked dirty so they are re-rendered in the background
  /// without flashing blank while the new image is being produced.
  void makeCacheImageForPageDirty(int pageNumber, {PdfPage? page, bool forceDirty = false}) {
    if (page == null) {
      // A changed slot can now contain a different page.
      removeCacheImagesForPage(pageNumber);
      return;
    }
    final geometry = _pageGeometryOf(page);
    bool stillValid(_PdfImageWithScale image) => !forceDirty && image.pageGeometry == geometry;

    final image = pageImages[pageNumber];
    if (image != null && !stillValid(image)) {
      image.isDirty = true;
    }
    final imagePartial = pageImagesPartial[pageNumber];
    if (imagePartial != null && !stillValid(imagePartial)) {
      imagePartial.isDirty = true;
    }
    clearRenderFailures(pageNumber);
  }

  void removeCacheImagesForPage(int pageNumber) {
    final removed = pageImages.remove(pageNumber);
    if (removed != null) {
      removed.dispose();
    }
    pageImagesPartial.remove(pageNumber)?.dispose();
    clearRenderFailures(pageNumber);
  }

  void removeCacheImagesIfCacheBytesExceedsLimit(
    List<int> pageNumbers,
    int acceptableBytes,
    PdfPage currentPage, {
    required double Function(int pageNumber) dist,
  }) {
    pageNumbers.sort((a, b) => dist(b).compareTo(dist(a)));
    int getBytesConsumed(ui.Image? image) => image == null ? 0 : (image.width * image.height * 4).toInt();
    var bytesConsumed =
        pageImages.values.fold(0, (sum, e) => sum + getBytesConsumed(e.image)) +
        pageImagesPartial.values.fold(0, (sum, e) => sum + getBytesConsumed(e.image));
    for (final key in pageNumbers) {
      if (bytesConsumed <= acceptableBytes) {
        break;
      }
      final removed = pageImages.remove(key);
      if (removed != null) {
        bytesConsumed -= getBytesConsumed(removed.image);
        removed.dispose();
      }
      final removedPartial = pageImagesPartial.remove(key);
      if (removedPartial != null) {
        bytesConsumed -= getBytesConsumed(removedPartial.image);
        removedPartial.dispose();
      }
    }
  }
}

class _PdfImageRenderFailure<K> extends _RetryBudget {
  _PdfImageRenderFailure(this.key);

  final K key;
}

/// Stops a failing request after three attempts, with 250 ms and 1 s between scheduled retries.
///
/// The timer only requests a repaint. Visibility, cancellation, in-flight work and image reservations are still
/// checked by the normal rendering path. Waiting for a reservation or canceling a render does not count as a failure.
class _RetryBudget {
  static const maxAttempts = 3;
  int attempts = 0;
  Timer? _retryTimer;

  bool get hasPendingRetry => _retryTimer?.isActive ?? false;
  bool get exhausted => attempts >= maxAttempts;
  bool get canRetry => !exhausted && !hasPendingRetry;

  void record(VoidCallback? onRetry) {
    _retryTimer?.cancel();
    attempts++;
    if (!exhausted && onRetry != null) {
      _retryTimer = Timer(Duration(milliseconds: attempts == 1 ? 250 : 1000), onRetry);
    }
  }

  void dispose() => _retryTimer?.cancel();
}

class _PdfPartialImageRenderingRequest {
  _PdfPartialImageRenderingRequest(this.timer, this.cancellationToken, this.region);
  final Timer timer;
  final PdfPageRenderCancellationToken cancellationToken;
  final PartialRenderingRegion region;

  void cancel() {
    timer.cancel();
    cancellationToken.cancel();
  }
}

/// Which image the viewer settles on for a page intersecting the viewport.
enum _VisiblePageImageKind {
  /// Nothing can be rendered; e.g. the page is too small to produce a single pixel.
  none,

  /// The page has not been measured yet, so any image of it would be replaced.
  unmeasured,

  /// The page preview image ([_PdfPageImageCache.pageImages]).
  preview,

  /// The partial image of the visible part of the page ([_PdfPageImageCache.pageImagesPartial]).
  partial,
}

/// What [_PdfViewerRendering._paintPagesCustom] painted for a page intersecting the viewport.
class _PaintedVisiblePage {
  _PaintedVisiblePage({
    required this.rect,
    required this.kind,
    this.image,
    this.scale = 0,
    this.partialRect = Rect.zero,
  });

  /// The page rectangle in the document layout.
  final Rect rect;

  /// Which image the viewer settles on for the page.
  final _VisiblePageImageKind kind;

  /// The image of [kind] that was painted, or null if none was painted or the paint requested a replacement.
  final _PdfImageWithScale? image;

  /// The scale requested for an image of [kind] ([_VisiblePageImageKind.preview] or
  /// [_VisiblePageImageKind.partial]); matched against render failures.
  final double scale;

  /// The rectangle requested for a partial image; matched against render failures.
  final Rect partialRect;
}

/// The partial image [_PdfViewerRendering._requestRealSizePartialImage] wants for a page, and whether the cached one is it.
typedef _PartialImageRequestStatus = ({Rect rect, double scale, bool isCurrent});

/// What the latest paint of the main page cache drew; see [_PdfViewerRendering._evaluateVisibleRenderState].
class _PaintedVisiblePages {
  _PaintedVisiblePages(this.documentGeneration, this.targetRect, this.pages);
  final int documentGeneration;
  final Rect targetRect;
  final Map<int, _PaintedVisiblePage> pages;
}

/// Identifies the page geometry a cached bitmap was rendered from.
///
/// Used to tell a page-status change that actually moved something apart from
/// one that did not. With on-demand measurement every page raises a change event
/// when its estimate is replaced by real dimensions, and for a document of
/// uniformly sized pages -- a scanned book -- the two are identical.
String _pageGeometryOf(PdfPage page) => '${page.width}x${page.height}/${page.rotation.index}';

class _PdfImageWithScale {
  _PdfImageWithScale(this.image, this.scale, {this.pageGeometry});
  final ui.Image image;
  final double scale;
  PdfImageCacheEntry? budgetEntry;

  /// Geometry of the page at the time this bitmap was rendered, or null when it
  /// was not recorded -- in which case any change is treated as invalidating.
  final String? pageGeometry;

  int get width => image.width;
  int get height => image.height;

  bool isDirty = false;

  void dispose() {
    budgetEntry?.dispose();
    image.dispose();
  }
}

class _PdfImageWithScaleAndRect extends _PdfImageWithScale {
  _PdfImageWithScaleAndRect(ui.Image image, this.region, {super.pageGeometry}) : super(image, region.scale);
  final PartialRenderingRegion region;
  bool isFromPreviousDocument = false;
  Rect get rect => region.rect;
  int get left => region.x;
  int get top => region.y;

  int get bottom => top + height;
  int get right => left + width;

  /// Draws the image on the page at [pageRect], its current place in the layout. The image was rendered for
  /// [PartialRenderingRegion.pageRect]; when measuring other pages has moved the page since then, the image moves
  /// with it until its replacement is rendered.
  void draw(Canvas canvas, Rect pageRect, [FilterQuality filterQuality = FilterQuality.low, ColorFilter? colorFilter]) {
    final renderedPageRect = region.pageRect;
    canvas.save();
    canvas.clipRect(pageRect);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      pageRect == renderedPageRect
          ? rect
          : Rect.fromLTRB(
              pageRect.left + (rect.left - renderedPageRect.left) * pageRect.width / renderedPageRect.width,
              pageRect.top + (rect.top - renderedPageRect.top) * pageRect.height / renderedPageRect.height,
              pageRect.left + (rect.right - renderedPageRect.left) * pageRect.width / renderedPageRect.width,
              pageRect.top + (rect.bottom - renderedPageRect.top) * pageRect.height / renderedPageRect.height,
            ),
      Paint()
        ..filterQuality = filterQuality
        ..colorFilter = colorFilter,
    );
    canvas.restore();
  }

  void drawNoScale(Canvas canvas, int x, int y, [FilterQuality filterQuality = FilterQuality.low]) {
    canvas.drawImage(
      image,
      Offset((left - x).toDouble(), (top - y).toDouble()),
      Paint()..filterQuality = filterQuality,
    );
  }
}

/// Per-document measurement and load-completion tracking for [_PdfViewerState].
///
/// Reset as a single unit when the active document changes or the viewer is disposed.
class _DocumentLoadState {
  /// Whether [PdfViewerParams.onDocumentLoadFinished] has already been notified for the current document.
  bool loadFinishedNotified = false;

  /// Pending wait of [_PdfViewerState._notifyDocumentLoadFinished] for the initial page's image.
  Completer<void>? initialPageImageWaiter;

  /// Pages whose real dimensions have been requested but not yet applied.
  final pagesBeingMeasured = <int>{};

  /// How many times measuring each page has thrown.
  ///
  /// A page is given up on only after [_RetryBudget.maxAttempts] failures, rather
  /// than on the first one. Measurement can fail for reasons that have nothing to
  /// do with the page -- the document being disposed while the reader navigates
  /// away, a range request timing out -- and blacklisting on those leaves a page
  /// permanently blank. The cap still stops a genuinely unreadable page from
  /// driving a measure/repaint/measure loop out of paint.
  final measurementFailures = <int, _RetryBudget>{};

  bool get hasInitialPageImageWaiter => initialPageImageWaiter != null;

  Completer<void> ensureInitialPageImageWaiter() => initialPageImageWaiter ??= Completer<void>();

  /// Releases the pending waiter, if any; the awaiting code re-checks its own exit conditions afterwards.
  void completeInitialPageImageWaiter() {
    final waiter = initialPageImageWaiter;
    initialPageImageWaiter = null;
    waiter?.complete();
  }

  void clearMeasurementFailures() {
    for (final failure in measurementFailures.values) {
      failure.dispose();
    }
    measurementFailures.clear();
  }

  void reset() {
    pagesBeingMeasured.clear();
    clearMeasurementFailures();
    completeInitialPageImageWaiter();
    loadFinishedNotified = false;
  }
}
