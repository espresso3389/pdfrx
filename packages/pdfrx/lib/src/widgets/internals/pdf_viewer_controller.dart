// ignore_for_file: public_member_api_docs
part of '../pdf_viewer.dart';

/// Whether the PDF page images that a [PdfViewer] paints in its viewport are complete.
///
/// See [PdfViewerController.visibleRenderState] for what the states cover and when they change.
enum PdfVisibleRenderState {
  /// The controller is not attached to a [PdfViewer] showing a document.
  ///
  /// This is the state while the document is loading, after it failed to load (see
  /// [PdfViewerParams.onDocumentLoadFinished]), and after the viewer is disposed.
  detached,

  /// The viewer paints no pages because [PdfViewerParams.isVisible] is false.
  hidden,

  /// No page intersects the viewport, e.g. when only the margins around the pages are visible.
  noVisiblePages,

  /// At least one visible page is still being laid out, measured, or rendered, or its final image has not been
  /// painted yet.
  pending,

  /// No visible page is pending, but the latest attempt to render at least one of them failed.
  ///
  /// This happens when rendering a visible page for the current view returns no image or throws, or when the size of
  /// a page cannot be loaded. Failed image requests are retried twice, after 250 ms and 1 s, and then stop until
  /// their render target or page changes, the page leaves the cache extent, or
  /// [PdfViewerController.retryFailedRenderings] is called. A successful retry changes the state to [ready].
  failed,

  /// Every page intersecting the viewport has been painted with its final image for the current view.
  ready,
}

/// Backs [PdfViewerController.visibleRenderState].
///
/// The state is only tracked while someone listens. Without listeners, [value] evaluates the viewer on demand.
class _PdfVisibleRenderStateNotifier extends ChangeNotifier implements ValueListenable<PdfVisibleRenderState> {
  _PdfVisibleRenderStateNotifier(this._evaluate);

  final PdfVisibleRenderState Function() _evaluate;
  PdfVisibleRenderState _value = PdfVisibleRenderState.detached;
  bool _updateScheduled = false;

  @override
  PdfVisibleRenderState get value => hasListeners ? _value : _evaluate();

  @override
  void addListener(VoidCallback listener) {
    if (!hasListeners) _value = _evaluate();
    super.addListener(listener);
  }

  /// Re-evaluates the state and notifies listeners if it changed.
  ///
  /// Listeners may call `setState`, so while a frame is being built, laid out, or painted the update is deferred to
  /// the end of that frame.
  void update() {
    if (!hasListeners) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      if (_updateScheduled) return;
      _updateScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _updateScheduled = false;
        update();
      }, debugLabel: 'PdfViewerController.visibleRenderState');
      return;
    }
    final value = _evaluate();
    if (value == _value) return;
    _value = value;
    notifyListeners();
  }
}

/// Controls associated [PdfViewer].
///
/// It's always your option to extend (inherit) the class to customize the [PdfViewer] behavior.
///
/// Please note that almost all fields and functions are not working if the controller is not associated
/// to any [PdfViewer].
/// You can check whether the controller is associated or not by checking [isReady] property.
class PdfViewerController extends ValueListenable<Matrix4> {
  _PdfViewerState? __state;
  final _listeners = <VoidCallback>[];
  late final _visibleRenderState = _PdfVisibleRenderStateNotifier(
    () => __state?._evaluateVisibleRenderState() ?? PdfVisibleRenderState.detached,
  );

  void _attach(_PdfViewerState? state) {
    __state?._txController.removeListener(_notifyListeners);
    __state = state;
    __state?._txController.addListener(_notifyListeners);
    _visibleRenderState.update();
  }

  /// Whether the PDF page images painted in the viewport are complete for the current view.
  ///
  /// The state is [PdfVisibleRenderState.ready] only after the viewer has painted, for every page intersecting the
  /// viewport, the final page image it produces for the current document, layout, viewport size, scroll position,
  /// and zoom: the page preview image when [PdfViewerBehaviorControlParams.enableLowResolutionPagePreview] is enabled
  /// and the page is shown at or below its preview rendering scale, or otherwise the high-resolution image of the
  /// visible part of the page. Low-resolution previews shown while the high-resolution image is still being
  /// rendered, blank placeholders, outdated images, and images that are rendered but not yet painted are not ready.
  /// In other words, ready means the viewer has painted everything it will render for the current view; a page or a
  /// strip of a page too small to produce a single pixel needs no image, and a strip too thin for a high-resolution
  /// image keeps showing the preview.
  ///
  /// Any change that alters what should be painted, such as scrolling, zooming, resizing, going to another page,
  /// replacing the document, or releasing the visible pages' images (`releaseCachedImages(keepVisible: false)`),
  /// makes the state leave [PdfVisibleRenderState.ready]. Images that finish rendering for a view that is no longer
  /// current never make the state ready. An image failure is remembered for the page and requested image while the
  /// page stays in the cache extent. Returning to that view reports [PdfVisibleRenderState.failed] until a retry
  /// succeeds; returning after the page has left the cache extent starts a fresh request. The state always describes
  /// the current view, so an intermediate frame of an animated scroll or zoom can be ready; wait for
  /// navigation methods such as [goToPage] to complete before waiting for the state.
  ///
  /// The state covers only the page images. It does not cover [PdfViewerParams.pageOverlaysBuilder],
  /// [PdfViewerParams.viewerOverlayBuilder], [PdfViewerParams.pagePaintCallbacks], text selection, link highlights,
  /// or the selection magnifier.
  ///
  /// Listeners are notified outside the build, layout, and paint phases: a change detected while a frame is being
  /// produced, including the paint that completes the page images, is reported once that frame has been laid out and
  /// painted. "Painted" means recorded into that frame's layer tree; the frame may not have reached the screen yet.
  /// Listeners can therefore call `setState` or capture the viewer with `RenderRepaintBoundary.toImage`. A change
  /// applied with `setState` (such as a new [PdfViewer.documentRef]) is reflected once the frame that applies it has
  /// been built. The controller keeps its listeners when it is detached from a viewer or attached to another one.
  ///
  /// The following fragment waits until the visible pages are rendered, or until rendering settles with a failure:
  ///
  /// ```dart
  /// Future<bool> waitForVisiblePages(PdfViewerController controller, {Duration timeout = const Duration(seconds: 10)}) {
  ///   final completer = Completer<bool>();
  ///   void check() {
  ///     final state = controller.visibleRenderState.value;
  ///     if (state != PdfVisibleRenderState.ready && state != PdfVisibleRenderState.failed) return;
  ///     controller.visibleRenderState.removeListener(check);
  ///     completer.complete(state == PdfVisibleRenderState.ready);
  ///   }
  ///   controller.visibleRenderState.addListener(check);
  ///   check();
  ///   // The viewer may never get there, e.g. when it is hidden or disposed.
  ///   return completer.future.timeout(timeout, onTimeout: () {
  ///     controller.visibleRenderState.removeListener(check);
  ///     return false;
  ///   });
  /// }
  /// ```
  ValueListenable<PdfVisibleRenderState> get visibleRenderState => _visibleRenderState;

  void _notifyListeners() {
    for (final listener in _listeners) {
      listener();
    }
  }

  _PdfViewerState get _state => __state!;

  /// Get the associated [PdfViewer] widget.
  PdfViewer get widget => _state.widget;

  /// Get the associated [PdfViewerParams] parameters.
  PdfViewerParams get params => widget.params;

  /// Determine whether the document/pages are ready or not.
  bool get isReady => __state?._document?.pages != null;

  /// The document layout size.
  Size get documentSize => _state._layout!.documentSize;

  /// Page layout.
  PdfPageLayout get layout => _state._layout!;

  /// The view port size (The widget's client area's size)
  Size get viewSize => _state._viewSize!;

  /// The home zoom: the zoom ratio that fits the page's smaller side (either horizontal or vertical)
  /// to the view port or, for [PdfFitMode.fill] and [PdfFitMode.fit] layouts, the one that fits the
  /// document across the scroll axis (about 1.0).
  double get coverScale => _state._layoutMetrics.coverScale;

  /// The zoom ratio that fits whole the page to the view port; for facing pages, the whole spread.
  double? get alternativeFitScale => _state._layoutMetrics.alternativeFitScale;

  /// The minimum zoom ratio allowed.
  double get minScale => _state._layoutMetrics.minScale;

  /// The maximum zoom ratio allowed.
  double get maxScale => _state._layoutMetrics.maxScale;

  /// The area of the document layout which is visible on the view port.
  Rect get visibleRect => _state._visibleRect;

  /// Get the associated document.
  ///
  /// Please note that the field does not ensure that the [PdfDocument] is alive during long asynchronous operations.
  ///
  /// **If you want to do some time consuming asynchronous operation, consider to use [useDocument] instead.**
  PdfDocument get document => _state._document!;

  /// Get the associated pages.
  ///
  /// Please note that the field does not ensure that the associated [PdfDocument] is alive during long asynchronous
  /// operations. For page count, use [pageCount] instead.
  ///
  /// **If you want to do some time consuming asynchronous operation, consider to use [useDocument] instead.**
  List<PdfPage> get pages => _state._document!.pages;

  /// Get the page count of the document.
  int get pageCount => _state._document!.pages.length;

  /// The current page number if available.
  int? get pageNumber => _state._pageNumber;

  /// The pages of the spread that contains [pageNumber] (see [PdfPageLayout.spreads]), e.g. `2-3`
  /// for facing pages; a single page for sequential layouts. Null if not available.
  PdfPageRange? get currentPageRange {
    final layout = _state._layout;
    final pageNumber = _state._pageNumber;
    if (layout == null || pageNumber == null) return null;
    final index = layout.spreadIndexOf(pageNumber);
    return index < 0 ? PdfPageRange.single(pageNumber) : layout.spreads[index];
  }

  /// The range of pages that intersect the view (first to last), or null if no page is visible.
  PdfPageRange? get visiblePageRange {
    final layout = _state._layout;
    if (layout == null || _state._viewSize == null) return null;
    final view = _state._visibleRect;
    int? first;
    int? last;
    for (var i = 0; i < layout.pageLayouts.length; i++) {
      if (layout.pageLayouts[i].overlaps(view)) {
        first ??= i + 1;
        last = i + 1;
      }
    }
    return first == null ? null : PdfPageRange(first, last!);
  }

  /// The document reference associated to the [PdfViewer].
  PdfDocumentRef get documentRef => _state.widget.documentRef;

  /// Within call to the function, it ensures that the [PdfDocument] is alive (not null and not disposed).
  ///
  /// If [ensureLoaded] is true, it tries to ensure that the document is loaded.
  /// If the document is not loaded, the function does not call [task] and return null.
  /// [cancelLoading] is used to cancel the loading process.
  ///
  /// The following fragment explains how to use [PdfDocument]:
  ///
  /// ```dart
  /// await controller.useDocument(
  ///   (document) async {
  ///     // Use the document here
  ///   },
  /// );
  /// ```
  ///
  /// This is just a shortcut for the combination of [PdfDocumentRef.resolveListenable] and [PdfDocumentListenable.useDocument].
  ///
  /// For more information, see [PdfDocumentRef], [PdfDocumentRef.resolveListenable], and [PdfDocumentListenable.useDocument].
  FutureOr<T?> useDocument<T>(
    FutureOr<T> Function(PdfDocument document) task, {
    bool ensureLoaded = true,
    Completer? cancelLoading,
  }) => documentRef.resolveListenable().useDocument(task, ensureLoaded: ensureLoaded, cancelLoading: cancelLoading);

  @override
  Matrix4 get value => _state._txController.value;

  set value(Matrix4 newValue) {
    _state._txController.value = makeMatrixInSafeRange(newValue, forceClamp: true);
  }

  @override
  void addListener(ui.VoidCallback listener) => _listeners.add(listener);

  @override
  void removeListener(ui.VoidCallback listener) => _listeners.remove(listener);

  /// Restrict matrix to the safe range.
  Matrix4 makeMatrixInSafeRange(Matrix4 newValue, {bool forceClamp = false}) =>
      _state._makeMatrixInSafeRange(newValue, forceClamp: forceClamp);

  double getNextZoom({bool loop = true}) => _state._findNextZoomStop(currentZoom, zoomUp: true, loop: loop);

  double getPreviousZoom({bool loop = true}) => _state._findNextZoomStop(currentZoom, zoomUp: false, loop: loop);

  void notifyFirstChange(void Function() onFirstChange) {
    void handler() {
      removeListener(handler);
      onFirstChange();
    }

    addListener(handler);
  }

  /// Go to the specified area.
  ///
  /// [anchor] specifies how the page is positioned if the page is larger than the view.
  Future<void> goToArea({
    required Rect rect,
    PdfPageAnchor? anchor,
    Duration duration = const Duration(milliseconds: 200),
  }) => _state._goToArea(rect: rect, anchor: anchor, duration: duration);

  /// Go to the specified page.
  ///
  /// [anchor] specifies how the page is positioned if the page is larger than the view.
  Future<void> goToPage({
    required int pageNumber,
    PdfPageAnchor? anchor,
    Duration duration = const Duration(milliseconds: 200),
  }) => _state._goToPage(pageNumber: pageNumber, anchor: anchor, duration: duration);

  /// Go to the specified area inside the page.
  ///
  /// [pageNumber] specifies the page number.
  /// [rect] specifies the area to go in page coordinates.
  /// [anchor] specifies how the page is positioned if the page is larger than the view.
  Future<void> goToRectInsidePage({
    required int pageNumber,
    required PdfRect rect,
    PdfPageAnchor? anchor,
    Duration duration = const Duration(milliseconds: 200),
  }) => _state._goToRectInsidePage(pageNumber: pageNumber, rect: rect, anchor: anchor, duration: duration);

  /// Scrolls/zooms so that the specified PDF document coordinate appears at
  /// the top-left corner of the viewport.
  Future<void> goToPosition({
    required Offset documentOffset,
    double? zoom,
    Duration duration = const Duration(milliseconds: 0),
  }) => _state._goToPosition(documentOffset: documentOffset, zoom: zoom, duration: duration);

  /// Calculate the rectangle for the specified area inside the page.
  ///
  /// [pageNumber] specifies the page number.
  /// [rect] specifies the area to go in page coordinates.
  Rect calcRectForRectInsidePage({required int pageNumber, required PdfRect rect}) =>
      _state._calcRectForRectInsidePage(pageNumber: pageNumber, rect: rect);

  /// Calculate the matrix for the specified area inside the page.
  ///
  /// [pageNumber] specifies the page number.
  /// [rect] specifies the area to go in page coordinates.
  /// [anchor] specifies how the page is positioned if the page is larger than the view.
  Matrix4 calcMatrixForRectInsidePage({required int pageNumber, required PdfRect rect, PdfPageAnchor? anchor}) =>
      _state._calcMatrixForRectInsidePage(pageNumber: pageNumber, rect: rect, anchor: anchor);

  /// Go to the specified destination.
  ///
  /// [dest] specifies the destination.
  /// [duration] specifies the duration of the animation.
  Future<bool> goToDest(PdfDest? dest, {Duration duration = const Duration(milliseconds: 200)}) =>
      _state._goToDest(dest, duration: duration);

  /// Calculate the matrix for the specified destination.
  ///
  /// [dest] specifies the destination.
  Matrix4? calcMatrixForDest(PdfDest? dest) => _state._calcMatrixForDest(dest);

  /// Calculate the matrix to fit the page into the view.
  ///
  /// `/Fit` command on [PDF 32000-1:2008, 12.3.2.2 Explicit Destinations, Table 151](https://opensource.adobe.com/dc-acrobat-sdk-docs/pdfstandards/PDF32000_2008.pdf#page=374)
  Matrix4? calcMatrixForFit({required int pageNumber}) =>
      calcMatrixForDest(PdfDest(pageNumber, PdfDestCommand.fit, null));

  /// Calculate the matrix to fit the specified page width into the view.
  ///
  Matrix4? calcMatrixFitWidthForPage({required int pageNumber}) {
    final page = layout.pageLayouts[pageNumber - 1];
    final margin = layout.margin;
    final zoom = (viewSize.width - margin * 2) / page.width;
    final y = (viewSize.height / 2 - margin) / zoom;
    return calcMatrixFor(page.topCenter.translate(0, y), zoom: zoom, viewSize: viewSize);
  }

  /// Calculate the matrix to fit the specified page height into the view.
  ///
  Matrix4? calcMatrixFitHeightForPage({required int pageNumber}) {
    final page = layout.pageLayouts[pageNumber - 1];
    final margin = layout.margin;
    final zoom = (viewSize.height - margin * 2) / page.height;
    return calcMatrixFor(page.center, zoom: zoom, viewSize: viewSize);
  }

  /// Get list of possible matrices that fit some of the pages into the view.
  ///
  /// [sortInSuitableOrder] specifies whether the result is sorted in a suitable order.
  ///
  /// Because [PdfViewer] can show multiple pages at once, there are several possible
  /// matrices to fit the pages into the view according to several criteria.
  /// The method returns the list of such matrices.
  ///
  /// In theory, the method can be also used to determine the dominant pages in the view.
  List<PdfPageFitInfo> calcFitZoomMatrices({bool sortInSuitableOrder = true}) {
    final viewRect = visibleRect;
    final result = <PdfPageFitInfo>[];
    final pos = centerPosition;
    for (final i in _state._pageLayoutIndex!.intersecting(viewRect)) {
      final page = layout.pageLayouts[i];
      if (page.intersect(viewRect).isEmpty) continue;
      final boundaryMargin = _state._adjustedBoundaryMargins;
      final zoom = viewSize.width / (page.width + (layout.margin * 2) + boundaryMargin.horizontal);

      // NOTE: keep the y-position but center the x-position
      final newMatrix = calcMatrixFor(Offset(page.left + page.width / 2, pos.dy), zoom: zoom);

      final intersection = newMatrix.calcVisibleRect(viewSize).intersect(page);
      // if the page is not visible after changing the zoom, ignore it
      if (intersection.isEmpty) continue;
      final intersectionRatio = intersection.width * intersection.height / (page.width * page.height);
      result.add(PdfPageFitInfo(pageNumber: i + 1, matrix: newMatrix, visibleAreaRatio: intersectionRatio));
    }
    if (sortInSuitableOrder) {
      result.sort((a, b) => b.visibleAreaRatio.compareTo(a.visibleAreaRatio));
    }
    return result;
  }

  /// Calculate the matrix for the page.
  ///
  /// [pageNumber] specifies the page number.
  /// [anchor] specifies how the page is positioned if the page is larger than the view.
  Matrix4 calcMatrixForPage({required int pageNumber, PdfPageAnchor? anchor}) =>
      _state._calcMatrixForPage(pageNumber: pageNumber, anchor: anchor);

  /// Calculate the matrix for the specified area.
  ///
  /// [rect] specifies the area in document coordinates.
  /// [anchor] specifies how the page is positioned if the page is larger than the view.
  Matrix4 calcMatrixForArea({required Rect rect, PdfPageAnchor? anchor}) =>
      _state._calcMatrixForArea(rect: rect, anchor: anchor);

  /// Go to the specified position by the matrix.
  ///
  /// All the `goToXXX` functions internally calls the function.
  /// So if you customize the behavior of the viewer, you can extend [PdfViewerController] and override the function:
  ///
  /// ```dart
  /// class MyPdfViewerController extends PdfViewerController {
  ///   @override
  ///   Future<void> goTo(
  ///     Matrix4? destination, {
  ///     Duration duration = const Duration(milliseconds: 200),
  ///     }) async {
  ///       print('goTo');
  ///       super.goTo(destination, duration: duration);
  ///   }
  /// }
  /// ```
  Future<void> goTo(Matrix4? destination, {Duration duration = const Duration(milliseconds: 200)}) =>
      _state._goTo(destination, duration: duration);

  /// Ensure the specified area is visible inside the view port.
  ///
  /// If the area is larger than the view port, the area is zoomed to fit the view port.
  /// [margin] adds extra margin to the area.
  Future<void> ensureVisible(Rect rect, {Duration duration = const Duration(milliseconds: 200), double margin = 0}) =>
      _state._ensureVisible(rect, duration: duration, margin: margin);

  /// Calculate the matrix to center the specified position.
  Matrix4 calcMatrixFor(Offset position, {double? zoom, Size? viewSize}) =>
      _state._calcMatrixFor(position, zoom: zoom ?? currentZoom, viewSize: viewSize ?? this.viewSize);

  Offset get centerPosition => value.calcPosition(viewSize);

  Matrix4 calcMatrixForRect(Rect rect, {double? zoomMax, double? margin}) =>
      _state._calcMatrixForRect(rect, zoomMax: zoomMax, margin: margin);

  Matrix4 calcMatrixToEnsureRectVisible(Rect rect, {double margin = 0}) =>
      _state._calcMatrixToEnsureRectVisible(rect, margin: margin);

  /// Do hit-test against laid out pages.
  ///
  /// Returns the hit-test result if the specified offset is inside a page; otherwise null.
  ///
  /// [useDocumentLayoutCoordinates] specifies whether the offset is in the document layout coordinates;
  /// if true, the offset is in the document layout coordinates; otherwise, the offset is in the widget's local coordinates.
  PdfPageHitTestResult? getPdfPageHitTestResult(Offset offset, {required bool useDocumentLayoutCoordinates}) =>
      _state._getPdfPageHitTestResult(offset, useDocumentLayoutCoordinates: useDocumentLayoutCoordinates);

  /// Set the current page number.
  ///
  /// This function does not scroll/zoom to the specified page but changes the current page number.
  void setCurrentPageNumber(int pageNumber) => _state._setCurrentPageNumber(pageNumber);

  /// Releases the rendered page images the viewer holds in memory, e.g. when it is kept alive in a hidden tab.
  ///
  /// Released pages are rendered again the next time they are painted. With [keepVisible] (the default) the images
  /// of the pages currently on screen are kept, so showing the viewer again does not flash blank pages.
  void releaseCachedImages({bool keepVisible = true}) => _state._releaseCachedImages(keepVisible: keepVisible);

  /// Releases images, links and shared text that is not pinned by an active viewer or selection.
  ///
  /// Visible pages and the current selection are kept by default. Set [keepVisible] false under memory pressure,
  /// or [keepSelection] false to also clear the current selection. Visible resources reload on the next paint.
  /// A kept selection retains its endpoints and previously copied text; other geometry reloads when needed.
  void releaseCachedResources({bool keepVisible = true, bool keepSelection = true}) =>
      _state._releaseCachedResources(keepVisible: keepVisible, keepSelection: keepSelection);

  /// Retries failed page images and measurements, preserving images that rendered successfully.
  ///
  /// Each image request gets at most three attempts: the initial render and two retries after 250 ms and 1 s.
  /// Ordinary repaints, including [invalidate], do not reset that limit. A changed render target, page content,
  /// leaving the cache extent, or this explicit retry starts a fresh set of attempts. Canceled renders and
  /// unavailable image budget do not consume attempts. Only pages needed by the current view are requested again.
  void retryFailedRenderings() => _state._retryFailedRenderings();

  /// The current zoom ratio.
  double get currentZoom => value.zoom;

  /// Set the zoom ratio with the specified position as the zoom center.
  ///
  /// [position] specifies the zoom center in the document coordinates.
  /// [zoom] specifies the new zoom ratio.
  /// [duration] specifies the duration of the animation.
  Future<void> setZoom(Offset position, double zoom, {Duration duration = const Duration(milliseconds: 200)}) =>
      _state._setZoom(position, zoom, duration: duration);

  /// Zoom in with the specified position as the zoom center.
  ///
  /// [zoomCenter] specifies the zoom center in the document coordinates; if null, the center of the view is used.
  /// [loop] specifies whether to loop the zoom stops.
  /// [duration] specifies the duration of the animation.
  Future<void> zoomUp({bool loop = false, Offset? zoomCenter, Duration duration = const Duration(milliseconds: 200)}) =>
      _state._zoomUp(loop: loop, zoomCenter: zoomCenter, duration: duration);

  /// Zoom out with the specified position as the zoom center.
  ///
  /// [zoomCenter] specifies the zoom center in the document coordinates; if null, the center of the view is used.
  /// [loop] specifies whether to loop the zoom stops.
  /// [duration] specifies the duration of the animation.
  Future<void> zoomDown({
    bool loop = false,
    Offset? zoomCenter,
    Duration duration = const Duration(milliseconds: 200),
  }) => _state._zoomDown(loop: loop, zoomCenter: zoomCenter, duration: duration);

  /// Set the zoom ratio with the document point corresponding to the specified local position is kept unmoved
  /// on the view.
  ///
  /// [localPosition] specifies the position in the widget's local coordinates.
  /// [newZoom] specifies the new zoom ratio.
  /// [duration] specifies the duration of the animation.
  Future<void> zoomOnLocalPosition({
    required Offset localPosition,
    required double newZoom,
    Duration duration = const Duration(milliseconds: 200),
  }) async {
    final center = _state._localPositionToZoomCenter(localPosition, newZoom);
    await _state._setZoom(center, newZoom, duration: duration);
  }

  /// Zoom in with the document point corresponding to the specified local position is kept unmoved
  /// on the view.
  ///
  /// [localPosition] specifies the position in the widget's local coordinates.
  /// [loop] specifies whether to loop the zoom stops.
  /// [duration] specifies the duration of the animation.
  Future<void> zoomUpOnLocalPosition({
    required Offset localPosition,
    bool loop = false,
    Duration duration = const Duration(milliseconds: 200),
  }) async {
    final newZoom = _state._findNextZoomStop(currentZoom, zoomUp: true, loop: loop);
    final center = _state._localPositionToZoomCenter(localPosition, newZoom);
    await _state._setZoom(center, newZoom, duration: duration);
  }

  /// Zoom out with the document point corresponding to the specified local position is kept unmoved
  /// on the view.
  ///
  /// [localPosition] specifies the position in the widget's local coordinates.
  /// [loop] specifies whether to loop the zoom stops.
  /// [duration] specifies the duration of the animation.
  Future<void> zoomDownOnLocalPosition({
    required Offset localPosition,
    bool loop = false,
    Duration duration = const Duration(milliseconds: 200),
  }) async {
    final newZoom = _state._findNextZoomStop(currentZoom, zoomUp: false, loop: loop);
    final center = _state._localPositionToZoomCenter(localPosition, newZoom);
    await _state._setZoom(center, newZoom, duration: duration);
  }

  RenderBox? get renderBox => _state._renderBox;

  /// Converts the global position to the local position in the widget.
  Offset? globalToLocal(Offset global) => _state._globalToLocal(global);

  /// Converts the local position to the global position in the widget.
  Offset? localToGlobal(Offset local) => _state._localToGlobal(local);

  /// Converts the global position to the local position in the PDF document structure.
  Offset? globalToDocument(Offset global) => _state._globalToDocument(global);

  /// Converts the local position in the PDF document structure to the global position.
  Offset? documentToGlobal(Offset document) => _state._documentToGlobal(document);

  /// Converts local coordinates to document coordinates.
  Offset localToDocument(Offset local) => _state._localToDocument(local);

  /// Converts document coordinates to local coordinates.
  Offset documentToLocal(Offset document) => _state._documentToLocal(document);

  /// Converts document coordinates to local coordinates.
  PdfViewerCoordinateConverter get doc2local => _state;

  /// Provided to workaround certain widgets eating wheel events.
  ///
  /// Call it from a [PointerSignalResolver] registration, not directly from [Listener.onPointerSignal]:
  /// when the viewer is also in the hit path it claims the event through the resolver, and a direct call
  /// would handle the event twice.
  ///
  /// ```dart
  /// Listener(
  ///   onPointerSignal: (event) => GestureBinding.instance.pointerSignalResolver.register(
  ///     event,
  ///     controller.handlePointerSignalEvent,
  ///   ),
  /// )
  /// ```
  void handlePointerSignalEvent(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _state._onWheelDelta(event);
    }
  }

  /// Forwards an overlay-owned pan/zoom gesture with global positions and cumulative pan and scale.
  /// Send start, updates, then end (or [PointerCancelEvent]); an end does not add synthetic inertia.
  void handlePointerPanZoomEvent(PointerEvent event) {
    if (event is PointerPanZoomStartEvent) _state._interactionDelegate?.stop();
    _state._interactiveViewerState?.handlePointerPanZoomEvent(event);
  }

  /// Invalidates the current Widget display state.
  ///
  /// Almost identical to `setState` but can be called outside the state.
  void invalidate() => _state._invalidate(relayout: true);

  /// The text selection delegate.
  PdfTextSelectionDelegate get textSelectionDelegate => _state;

  /// [FocusNode] associated to the [PdfViewer] if available.
  FocusNode? get focusNode => _state._getFocusNode();

  /// Request focus to the [PdfViewer].
  void requestFocus() => _state._requestFocus();

  /// Force redraw all the page images.
  void forceRepaintAllPageImages() => _state.forceRepaintAllPageImages();

  /// Stop the inertia animation of the interactive viewer.
  ///
  /// This is useful when you want to manually update the matrix without
  /// fighting against the active inertia animation.
  void stopInteractiveViewerAnimation() => _state._stopInteractiveViewerAnimation();

  /// Call when a widget other than the viewer itself starts scrolling the view on behalf of the
  /// user, e.g. a custom scroll bar that sets [value] while dragged; call [endUserScroll] when it
  /// ends. The viewer then treats the moves like a user gesture: in paged mode
  /// ([PdfViewerParams.paging]), the view snaps to a page after it, and
  /// [PdfViewerParams.onAnimationEnd] is called once it is over. `PdfViewerScrollThumb` does this.
  void beginUserScroll() => _state._beginUserScroll();

  /// Ends a scroll started with [beginUserScroll].
  void endUserScroll() => _state._endUserScroll();

  /// Calculate the matrix that clamps the given [matrix] to the nearest boundary.
  ///
  /// This ensures that the content is visible within the view port.
  /// This is used by the default resizing logic to prevent the content from
  /// being hidden when the view size is reduced.
  Matrix4 calcMatrixForClampedToNearestBoundary(Matrix4 matrix, {required Size viewSize}) =>
      _state._calcMatrixForClampedToNearestBoundary(matrix, viewSize: viewSize);

  /// Find the closest page hit for the given parameters.
  ///
  /// This is used to determine the anchor position when the layout changes.
  PdfPageHitTestResult? getClosestPageHit(int currentPageNumber, PdfPageLayout oldLayout, Rect oldVisibleRect) =>
      _state._getClosestPageHit(currentPageNumber, oldLayout, oldVisibleRect);

  /// Associate a [PdfFontManager] to the [PdfViewer].
  ///
  /// The [PdfViewer] listens to the missing font events from the document and uses the [fontManager] to load
  /// the missing fonts.
  ///
  /// If [verbose] is true, the function prints the missing fonts and the result of loading the fonts to the debug
  /// console. [onProgress] is called when [fontManager] reports byte progress while loading a font.
  /// The function returns a [PdfFontManagerAssociation] which can be used to dispose the association
  /// when it's no longer needed.
  ///
  /// Please note that the association is not automatically disposed when the [PdfViewer] is disposed, so you need
  /// to manually dispose it by calling [PdfFontManagerAssociation.dispose].
  PdfFontManagerAssociation associateFontManager(
    PdfFontManager fontManager, {
    PdfFontLoadProgressCallback? onProgress,
    bool verbose = true,
  }) {
    final associatedDocument = document;
    final associatedRef = documentRef;
    return associatedDocument.associateFontManager(
      fontManager,
      onLoadComplete: (result) async {
        if (verbose) {
          for (final font in result.loaded) {
            debugPrint(
              'Loaded font "${font.resolvedFace}" for "${font.targetFace}" '
              'from ${font.source} (${font.length} bytes)',
            );
          }
          for (final failure in result.failed) {
            debugPrint('Failed to load font for ${failure.query}: ${failure.error}');
          }
        }
        if (result.hasLoadedFonts &&
            isReady &&
            identical(document, associatedDocument) &&
            documentRef == associatedRef) {
          if (associatedDocument.hasUnsavedChanges) {
            // Reopening from the original source would discard in-memory edits
            // (such as annotations or page edits); re-render in place instead.
            invalidate();
            return;
          }
          final listenable = associatedRef.resolveListenable();
          if (identical(listenable.document, associatedDocument)) {
            await runZoned(
              () => listenable.load(forceReload: true),
              zoneValues: {_fontReloadSource: WeakReference(associatedDocument)},
            );
          }
        }
      },
      onProgress: onProgress,
    );
  }
}
