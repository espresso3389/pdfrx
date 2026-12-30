// ignore_for_file: public_member_api_docs
import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:rxdart/rxdart.dart';
import 'package:synchronized/extension.dart';
import 'package:vector_math/vector_math_64.dart' as vec;

import '../pdf_document_ref.dart';
import '../pdfrx_flutter.dart';
import '../pdfrx_localizations.dart';
import '../utils/edge_insets_extensions.dart';
import '../utils/platform.dart';
import 'interactive_viewer.dart' as iv;
import 'internals/material_localizations_fallback.dart';
import 'internals/partial_rendering.dart';
import 'internals/page_layout_index.dart';
import 'internals/page_link_loader.dart';
import 'internals/pdf_error_widget.dart';
import 'internals/pdf_viewer_key_handler.dart';
import 'internals/text_selection_index.dart';
import 'internals/text_semantics_cache.dart';
import 'internals/widget_size_sniffer.dart';
import 'layout/pdf_fit_mode.dart';
import 'layout/pdf_page_layout_strategy.dart';
import 'layout/pdf_page_range.dart';
import 'page_curl/pdf_page_curl_overlay.dart';
import 'pdf_page_links_overlay.dart';
import 'pdf_image_cache_budget.dart';
import 'pdf_paging.dart';
import 'pdf_viewer_layout_metrics.dart';
import 'pdf_viewer_params.dart';
import 'scroll_interaction/pdf_viewer_scroll_interaction_delegate.dart';
import 'sizing/pdf_viewer_size_delegate.dart';
import 'zoom_steps/pdf_viewer_zoom_steps_delegate.dart';

part 'internals/pdf_viewer_controller.dart';
part 'internals/pdf_viewer_image_cache.dart';
part 'internals/pdf_viewer_overlay.dart';
part 'internals/pdf_viewer_types.dart';
part 'internals/pdf_viewer_navigation.dart';
part 'internals/pdf_viewer_rendering.dart';
part 'internals/pdf_viewer_text_selection.dart';

// A shared listenable notifies every viewer synchronously when this particular reload publishes.
final _fontReloadSource = Object();

@internal
void invalidateSearchHighlights(PdfViewerController? controller) {
  if (controller == null) return;
  // Subclasses can customize invalidation, including controllers without an attached viewer.
  if (controller.runtimeType == PdfViewerController) {
    controller._state._invalidate();
  } else {
    controller.invalidate();
  }
}

/// Moves the navigation animation running in [controller] from [oldLayout] to the current layout, so that it
/// still lands on its target; returns false if no such navigation runs.
///
/// The built-in size delegates call this from [PdfViewerSizeDelegate.onLayoutUpdate] when the layout changed without
/// a view size change, instead of re-anchoring the view, which would cancel the navigation.
@internal
bool followNavigationOnLayoutUpdate(PdfViewerController controller, PdfPageLayout oldLayout) {
  final state = controller.__state;
  final retarget = state?._retargetNavigation;
  if (retarget == null || state!._layout?.pageLayouts.length != oldLayout.pageLayouts.length) return false;
  retarget(oldLayout);
  return true;
}

/// A widget to display PDF document.
///
/// To create a [PdfViewer] widget, use one of the following constructors:
/// - [PdfDocument] with [PdfViewer.documentRef]
/// - [PdfViewer.asset] with an asset name
/// - [PdfViewer.file] with a file path
/// - [PdfViewer.uri] with a URI
///
/// Or otherwise, you can pass [PdfDocumentRef] to [PdfViewer] constructor.
class PdfViewer extends StatefulWidget {
  /// Create [PdfViewer] from a [PdfDocumentRef].
  ///
  /// - [documentRef] is the [PdfDocumentRef].
  /// - [controller] is the controller to control the viewer.
  /// - [fontManager] is the font manager to handle missing fonts.
  /// - [params] is the parameters to customize the viewer.
  /// - [initialPageNumber] is the page number to show initially.
  const PdfViewer(
    this.documentRef, {
    super.key,
    this.controller,
    this.fontManager,
    this.params = const PdfViewerParams(),
    this.initialPageNumber = 1,
  });

  /// Create [PdfViewer] from an asset.
  ///
  /// - [assetName] is the asset name.
  /// - [passwordProvider] is used to provide password for encrypted PDF. See [PdfPasswordProvider] for more info.
  /// - [firstAttemptByEmptyPassword] is used to determine whether the first attempt to open the PDF is by empty password
  /// or not. For more info, see [PdfPasswordProvider].
  /// - [controller] is the controller to control the viewer.
  /// - [fontManager] is the font manager to handle missing fonts.
  /// - [params] is the parameters to customize the viewer.
  /// - [initialPageNumber] is the page number to show initially.
  PdfViewer.asset(
    String assetName, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = true,
    super.key,
    this.controller,
    this.fontManager,
    this.params = const PdfViewerParams(),
    this.initialPageNumber = 1,
  }) : documentRef = PdfDocumentRefAsset(
         assetName,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
       );

  /// Create [PdfViewer] from a file.
  ///
  /// - [path] is the file path.
  /// - [passwordProvider] is used to provide password for encrypted PDF. See [PdfPasswordProvider] for more info.
  /// - [firstAttemptByEmptyPassword] is used to determine whether the first attempt to open the PDF is by empty password
  /// or not. For more info, see [PdfPasswordProvider].
  /// - [controller] is the controller to control the viewer.
  /// - [fontManager] is the font manager to handle missing fonts.
  /// - [params] is the parameters to customize the viewer.
  /// - [initialPageNumber] is the page number to show initially.
  PdfViewer.file(
    String path, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = true,
    super.key,
    this.controller,
    this.fontManager,
    this.params = const PdfViewerParams(),
    this.initialPageNumber = 1,
  }) : documentRef = PdfDocumentRefFile(
         path,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
       );

  /// Create [PdfViewer] from a URI.
  ///
  /// - [uri] is the URI.
  /// - [passwordProvider] is used to provide password for encrypted PDF. See [PdfPasswordProvider] for more info.
  /// - [firstAttemptByEmptyPassword] is used to determine whether the first attempt to open the PDF is by empty password
  /// or not. For more info, see [PdfPasswordProvider].
  /// - [controller] is the controller to control the viewer.
  /// - [fontManager] is the font manager to handle missing fonts.
  /// - [params] is the parameters to customize the viewer.
  /// - [initialPageNumber] is the page number to show initially.
  /// - [preferRangeAccess] to prefer range access to download the PDF. The default is false.
  ///   On Web, the server must be CORS-enabled and support range requests.
  /// - [headers] is used to specify additional HTTP headers especially for authentication/authorization.
  /// - [withCredentials] is used to specify whether to include credentials in the request (Only supported on Web).
  /// - [timeout] is the timeout duration for loading the document. (Only supported on non-Web platforms).
  PdfViewer.uri(
    Uri uri, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = true,
    super.key,
    this.controller,
    this.fontManager,
    this.params = const PdfViewerParams(),
    this.initialPageNumber = 1,
    bool preferRangeAccess = false,
    Map<String, String>? headers,
    bool withCredentials = false,
    Duration? timeout,
  }) : documentRef = PdfDocumentRefUri(
         uri,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
         preferRangeAccess: preferRangeAccess,
         headers: headers,
         withCredentials: withCredentials,
         timeout: timeout,
       );

  /// Create [PdfViewer] from a byte data.
  ///
  /// - [data] is the byte data.
  /// - [sourceName] must be some ID, e.g., file name or URL, to identify the source of the PDF. If [sourceName] is not
  /// unique for each source, the viewer may not work correctly.
  /// - [passwordProvider] is used to provide password for encrypted PDF. See [PdfPasswordProvider] for more info.
  /// - [firstAttemptByEmptyPassword] is used to determine whether the first attempt to open the PDF is by empty password
  /// or not. For more info, see [PdfPasswordProvider].
  /// - [maxSizeToCacheOnMemory] is the maximum PDF size to load directly into native memory. The default is 1MB.
  /// Other backends ignore this option.
  /// - [controller] is the controller to control the viewer.
  /// - [fontManager] is the font manager to handle missing fonts.
  /// - [params] is the parameters to customize the viewer.
  /// - [initialPageNumber] is the page number to show initially.
  PdfViewer.data(
    Uint8List data, {
    required String sourceName,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = true,
    int? maxSizeToCacheOnMemory,
    super.key,
    this.controller,
    this.fontManager,
    this.params = const PdfViewerParams(),
    this.initialPageNumber = 1,
  }) : documentRef = PdfDocumentRefData(
         data,
         sourceName: sourceName,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
         maxSizeToCacheOnMemory: maxSizeToCacheOnMemory,
       );

  /// Create [PdfViewer] from a custom source.
  ///
  /// - [fileSize] is the size of the PDF file.
  /// - [read] is the function to read the PDF file.
  /// - [sourceName] must be some ID, e.g., file name or URL, to identify the source of the PDF. If [sourceName] is not
  /// unique for each source, the viewer may not work correctly.
  /// - [passwordProvider] is used to provide password for encrypted PDF. See [PdfPasswordProvider] for more info.
  /// - [firstAttemptByEmptyPassword] is used to determine whether the first attempt to open the PDF is by empty password
  /// or not. For more info, see [PdfPasswordProvider].
  /// - [controller] is the controller to control the viewer.
  /// - [fontManager] is the font manager to handle missing fonts.
  /// - [params] is the parameters to customize the viewer.
  /// - [initialPageNumber] is the page number to show initially.
  PdfViewer.custom({
    required int fileSize,
    required FutureOr<int> Function(Uint8List buffer, int position, int size) read,
    required String sourceName,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = true,
    super.key,
    this.controller,
    this.fontManager,
    this.params = const PdfViewerParams(),
    this.initialPageNumber = 1,
  }) : documentRef = PdfDocumentRefCustom(
         fileSize: fileSize,
         read: read,
         sourceName: sourceName,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
       );

  /// [PdfDocumentRef] that represents the PDF document.
  final PdfDocumentRef documentRef;

  /// Controller to control the viewer.
  final PdfViewerController? controller;

  /// Font manager to handle font loading/substitution for missing fonts.
  final PdfFontManager? fontManager;

  /// Parameters to customize the display of the PDF document.
  final PdfViewerParams params;

  /// Page number to show initially.
  final int initialPageNumber;

  @override
  State<PdfViewer> createState() => _PdfViewerState();
}

class _PdfViewerState extends State<PdfViewer>
    with TickerProviderStateMixin
    implements PdfTextSelectionDelegate, PdfTextSelectionWithCachedText, PdfViewerCoordinateConverter {
  PdfViewerController? _controller;
  late final _txController = _PdfViewerTransformationController(this);
  late final AnimationController _animController;
  int _animationResettingGuard = 0;

  PdfDocument? _document;
  PdfPageLayout? _layout;
  PageLayoutIndex? _pageLayoutIndex;
  bool _layoutDirty = true;
  bool _isSimplePageLayout = true;
  Size? _viewSize;
  late PdfViewerLayoutMetrics _layoutMetrics;
  int? _pageNumber;
  int? _initialPageNumber;
  bool _initialized = false;
  final _loadState = _DocumentLoadState();
  int _visibilityGeneration = 0;
  int _documentGeneration = 0;
  int _resourceGeneration = 0;
  bool _usingScrollPercentageMode = false;

  StreamSubscription<PdfDocumentEvent>? _documentSubscription;
  PdfFontManagerAssociation? _fontManagerAssociation;
  PdfFontManager? _associatedFontManager;
  final _interactiveViewerKey = GlobalKey<iv.InteractiveViewerState>();

  List<double> _zoomStops = const [1.0];

  final _imageCache = _PdfPageImageCache();
  final _magnifierImageCache = _PdfPageImageCache();
  // Without a shared budget, keep the legacy cache limit without capping in-flight renders.
  late final _localImageBudget = PdfImageCacheBudget(maximumBytes: 0x1fffffffffffff);
  PdfImageCacheBudget get _imageBudget => widget.params.imageCacheBudget ?? _localImageBudget;
  late int _lastImageBudgetMaximumBytes;
  bool _imageBudgetEvictedOwnImage = false;

  late final _canvasLinkPainter = _CanvasLinkPainter(this);

  // Changes to the stream rebuilds the viewer
  final _updateStream = BehaviorSubject<Matrix4>();

  final _textSelectionIndexes = TextSelectionIndexCache();
  final _textSemanticsCache = PdfTextSemanticsCache();
  PdfPageTextCache? _textCache;
  PdfPageTextCacheLease? _textCacheLease;
  ({int? first, int? last, List<int> visible})? _textCachePins;
  final _pendingTextLoads = <int, Future<PdfPageText?>>{};
  Timer? _textSelectionChangedDebounceTimer;
  final double _hitTestMargin = 3.0;

  /// The starting/ending point of the text selection.
  PdfTextSelectionPoint? _selA, _selB;

  /// Cached output text for the active selection, without intermediate page geometry.
  ({PdfTextSelectionPoint a, PdfTextSelectionPoint b, String text})? _selectedTextSnapshot;
  final _textCopyInvalidators = <void Function(PdfDocumentPageStatusChangedEvent)>{};
  Offset? _textSelectAnchor;
  Offset? _selectionHandleGlobalPosition;
  Ticker? _selectionHandleTicker;
  Duration _selectionHandleElapsed = Duration.zero;

  /// [_textSelA] is the rectangle of the first character in the selected paragraph and
  PdfTextSelectionAnchor? _textSelA;

  /// [_textSelB] is the rectangle of the last character in the selected paragraph.
  PdfTextSelectionAnchor? _textSelB;

  _TextSelectionPart _selPartMoving = _TextSelectionPart.none;

  _TextSelectionPart _selPartLastMoved = _TextSelectionPart.none;

  bool _isSelectingAllText = false;
  bool _isSelectingAWord = false;
  PointerDeviceKind? _selectionPointerDeviceKind;

  Offset? _contextMenuDocumentPosition;
  PdfViewerPart _contextMenuFor = PdfViewerPart.background;

  Timer? _interactionEndedTimer;
  bool _isInteractionGoingOn = false;

  /// Pending settle check in paged mode; see [PdfViewerParams.paging].
  Timer? _settleTimer;

  /// True once the user has moved the view since the last settle.
  bool _settlePending = false;

  BuildContext? _contextForFocusNode;

  /// last pointer location in viewer local coordinates
  Offset _pointerOffset = Offset.zero;

  /// last pointer device kind to differentiate between mouse and touch
  PointerDeviceKind? _pointerDeviceKind;

  // boundary margins adjusted to center content that's smaller than
  // the viewport
  EdgeInsets _adjustedBoundaryMargins = EdgeInsets.zero;

  PdfViewerScrollInteractionDelegate? _interactionDelegate;

  PdfViewerSizeDelegate? _sizeDelegate;
  PdfViewerZoomStepsDelegate? _zoomStepsDelegate;
  final _overlayHitTester = _PdfOverlayHitTesterImpl();

  /// View rect and zoom when the current gesture started; used by [_turnPageOnInteractionEnd].
  Rect? _interactionStartRect;
  double? _interactionStartZoom;

  /// In paged mode ([PdfViewerParams.paging]), zoomed in so that the current spread is larger than the
  /// view: the index of that spread. While set, user panning stops at the spread's edges (see
  /// [_calcOverscroll]); programmatic moves ([_goTo]) and the settle snap clear it.
  int? _confinedSpread;

  /// In paged mode ([PdfViewerParams.paging]), the spread a pinch-zoom started on, from the moment
  /// the gesture changes the zoom until the view has settled. The pinch belongs to this spread:
  ///
  /// * while the zoom is below the min scale, it is the only spread shown ([_soleSpreadToShow]);
  /// * the snap-back from below the min scale lands on it ([_scrollPhysicsBoundaryRect]);
  /// * the pinch does not turn the page ([_turnPageOnInteractionEnd]), and the settle snap stays on
  ///   it even if the pinch has dragged a neighbor further into view ([_settle]).
  int? _pinchedSpread;

  /// Whether a finger of the pinch is still down, so that the next gesture is the rest of it.
  ///
  /// A pinch never ends in one piece: one finger lifts first, which ends the two-finger gesture with
  /// [ScaleEndDetails.pointerCount] 1, and the finger still down starts a new one-finger gesture. That
  /// lone finger usually moves a little while lifting, which looks like a drag, or with some speed
  /// like a flick.
  bool _pinchContinues = false;

  Timer? _wheelBurstTimer;

  /// How the current wheel burst is handled: true to turn pages, false to scroll within a zoomed-in
  /// spread (the burst did not start at its edge), null if not decided yet.
  bool? _wheelBurstTurns;

  /// Mouse wheel: the spread the current burst has turned to (notches during the turn animation turn
  /// further from it), and the delta accumulated towards the next turn.
  int? _wheelTargetSpread;
  double _wheelAccumulated = 0;

  /// Whether a scroll by an external widget is in progress; see [PdfViewerController.beginUserScroll].
  bool _isUserScrolling = false;

  /// Last page number that is explicitly requested to go to.
  int? _gotoTargetPageNumber;

  /// Moves the running navigation animation from the given previous layout to the current one, or null if no
  /// such animation runs.
  void Function(PdfPageLayout oldLayout)? _retargetNavigation;

  /// What the latest paint of [_imageCache] drew for the pages intersecting the viewport.
  _PaintedVisiblePages? _paintedVisiblePages;

  /// The [PdfDocumentRef.key] that [_document] was loaded for.
  ///
  /// After [PdfViewer.documentRef] changes, the previous document stays attached until the new one is resolved
  /// asynchronously; it must not be reported as ready meanwhile.
  Object? _documentRefKey;

  /// Last logged extent/unmeasured/white tuple, to keep the trace to changes.
  String? _lastExtentSignature;

  /// The last movement of the viewport, so that prefetch serves the pages ahead of the reader first.
  Offset _readingDirection = Offset.zero;
  Offset? _directionAnchor;
  double? _directionZoom;

  Rect? _anchorARect;
  Rect? _anchorBRect;
  Rect? _magnifierRect;
  Rect? _previousMagnifierRect;
  bool _isMagnifierVisible = false;
  Rect? _contextMenuRect;
  _TextSelectionPart _hoverOn = _TextSelectionPart.none;

  @override
  void initState() {
    super.initState();
    _lastImageBudgetMaximumBytes = _imageBudget.maximumBytes;
    _imageBudget.addListener(_onImageBudgetChanged);
    SemanticsBinding.instance.addSemanticsEnabledListener(_onSemanticsEnabledChanged);
    _viewerInstanceId = ++_viewerInstanceCounter;
    if (Pdfrx.debugLazyLoading) {
      pdfrxLazyLog('#$_viewerInstanceId STATE created (initState)');
    }
    pdfrxFlutterInitialize();
    _animController = AnimationController(vsync: this, duration: const Duration(milliseconds: 200));
    _widgetUpdated(null);
    _updateInteractionDelegate();
    _updateSizeDelegate();
    _updateZoomStepsDelegate();

    // Initialize metrics with default/current state
    // (Layout is null here, so it will return defaults)
    _recalculateMetrics();
  }

  /// Distinguishes viewer instances in [Pdfrx.debugLazyLoading] traces; several
  /// live at once when the viewer sits inside a PageView or an IndexedStack.
  late final int _viewerInstanceId;
  static int _viewerInstanceCounter = 0;

  int get _pageBackgroundColor {
    final darkMode = widget.params.darkMode;
    if (darkMode == null) return 0xffffffff;
    if (!darkMode.excludeImages) return 0xff000000;
    return darkMode.toneCurve?.paperColor ?? 0xff000000;
  }

  @override
  void didUpdateWidget(covariant PdfViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _layoutDirty =
        _layoutDirty ||
        widget.params.layoutStrategy != oldWidget.params.layoutStrategy ||
        widget.params.boundaryMargin != oldWidget.params.boundaryMargin ||
        (widget.params.paging != null) != (oldWidget.params.paging != null);
    if (widget.params.linkHandlerParams?.enableAutoLinkDetection !=
        oldWidget.params.linkHandlerParams?.enableAutoLinkDetection) {
      _canvasLinkPainter.resetAll();
    }
    if (!identical(widget.params.imageCacheBudget, oldWidget.params.imageCacheBudget)) {
      (oldWidget.params.imageCacheBudget ?? _localImageBudget).removeListener(_onImageBudgetChanged);
      _lastImageBudgetMaximumBytes = _imageBudget.maximumBytes;
      _imageBudgetEvictedOwnImage = false;
      _imageBudget.addListener(_onImageBudgetChanged);
      _imageCache.releaseAllImages();
      _magnifierImageCache.releaseAllImages();
    }
    if (widget.params.isVisible != oldWidget.params.isVisible) {
      _visibilityGeneration++;
      if (!widget.params.isVisible) {
        _quiesceInteractions();
        _clearFontManagerAssociation();
        _releaseCachedResources(keepVisible: false, keepSelection: true);
      } else {
        _updateFontManagerAssociation();
        unawaited(_loadPagesInBackground());
      }
    }
    _widgetUpdated(oldWidget);
    if (widget.params.interactionDelegateProvider != oldWidget.params.interactionDelegateProvider) {
      _updateInteractionDelegate();
    }
    if (widget.params.sizeDelegateProvider != oldWidget.params.sizeDelegateProvider) {
      _updateSizeDelegate();
    }
    if (widget.params.zoomStepsDelegateProvider != oldWidget.params.zoomStepsDelegateProvider) {
      _updateZoomStepsDelegate();
    }
    if (!identical(widget.fontManager, oldWidget.fontManager)) {
      _updateFontManagerAssociation();
    }
    if (!widget.params.isVisible) _paintedVisiblePages = null;
    _controller?._visibleRenderState.update();
  }

  void _updateInteractionDelegate() {
    _interactionDelegate?.dispose();
    _interactionDelegate = widget.params.interactionDelegateProvider.create();
    if (_controller != null) {
      _interactionDelegate!.init(_controller!, this);
    }
  }

  void _updateSizeDelegate() {
    _sizeDelegate?.dispose();
    _sizeDelegate = widget.params.getSizeDelegateProvider().create();
    if (_controller != null) {
      _sizeDelegate!.init(_controller!);
    }
  }

  void _updateZoomStepsDelegate() {
    _zoomStepsDelegate?.dispose();
    _zoomStepsDelegate = widget.params.zoomStepsDelegateProvider.create();
  }

  Future<void> _widgetUpdated(PdfViewer? oldWidget) async {
    if (widget == oldWidget) {
      return;
    }

    if (oldWidget?.documentRef.key == widget.documentRef.key) {
      if (widget.params.doChangesRequireReload(oldWidget?.params)) {
        if (widget.params.annotationRenderingMode != oldWidget?.params.annotationRenderingMode ||
            widget.params.darkMode != oldWidget?.params.darkMode) {
          _imageCache.releaseAllImages();
          _magnifierImageCache.releaseAllImages();
        }
      }
      return;
    } else {
      if (Pdfrx.debugLazyLoading) {
        pdfrxLazyLog(
          '#$_viewerInstanceId REF key changed ${oldWidget?.documentRef.key} -> ${widget.documentRef.key} '
          '-- dropping the old listener (which disposes the document) and reloading',
        );
      }
      oldWidget?.documentRef.resolveListenable().removeListener(_onDocumentChanged);
      final documentRef = widget.documentRef;
      await pdfrxFlutterInitialize();
      if (!mounted || documentRef.key != widget.documentRef.key) {
        return;
      }
      widget.documentRef.resolveListenable()
        ..addListener(_onDocumentChanged)
        ..load();
    }

    _onDocumentChanged();
  }

  void _onDocumentChanged() async {
    // PdfDocumentListenable notifies for download progress as well as for a real
    // document change. Under range access those progress ticks never stop -- every
    // block faulted in while scrolling fires one -- and reconfiguring here would
    // clear _initialized and send the viewer back to the initial page. So ignore
    // notifications that arrive while the document instance is unchanged.
    //
    // The document is still null during the initial load, and that case must fall
    // through so the loading banner keeps updating.
    final currentDocument = widget.documentRef.resolveListenable().document;
    if (_document != null && identical(currentDocument, _document)) {
      // A new documentRef may resolve to the document already shown; it then stays valid for the new reference.
      if (_documentRefKey != widget.documentRef.key) {
        _documentRefKey = widget.documentRef.key;
        _controller?._visibleRenderState.update();
      }
      return;
    }

    _documentGeneration++;

    if (Pdfrx.debugLazyLoading) {
      final listenable = widget.documentRef.resolveListenable();
      pdfrxLazyLog(
        '#$_viewerInstanceId DOCUMENT changed ${_document == null ? "(none)" : "#${identityHashCode(_document)}"} '
        '-> ${currentDocument == null ? "(none)" : "#${identityHashCode(currentDocument)}"}  '
        'error=${listenable.error}  -- resetting _initialized/_pageNumber',
      );
    }
    final preserveFontReloadPage =
        currentDocument != null &&
        _pageNumber != null &&
        _documentRefKey == widget.documentRef.key &&
        _document != null &&
        identical((Zone.current[_fontReloadSource] as WeakReference<PdfDocument>?)?.target, _document);
    final preservedInitialPageNumber = preserveFontReloadPage
        ? _clampInitialPageNumber(currentDocument, _pageNumber!)
        : null;
    _teardownCurrentDocument(disposing: false, incomingDocument: currentDocument);
    _initialPageNumber = preservedInitialPageNumber;

    final listenable = widget.documentRef.resolveListenable();
    final document = listenable.document;
    if (document == null) {
      if (mounted) {
        setState(() {});
      }
      _notifyOnDocumentChanged();
      if (listenable.error != null) {
        _notifyDocumentLoadFinished(succeeded: false);
      }
      return;
    }

    _document = document;
    _documentRefKey = widget.documentRef.key;
    _textCache = PdfPageTextCache.forDocument(document);
    _textCacheLease = _textCache!.createLease();

    _controller ??= widget.controller ?? PdfViewerController();
    _controller!._attach(this);
    _txController.addListener(_onMatrixChanged);
    _documentSubscription = document.events.listen(_onDocumentEvent);
    _interactionDelegate?.init(_controller!, this);
    _sizeDelegate?.init(_controller!);
    _updateFontManagerAssociation();

    if (mounted) {
      setState(() {});
    }

    _notifyOnDocumentChanged();
    unawaited(_loadPagesInBackground());
  }

  /// Tears down all state associated with the currently loaded document.
  ///
  /// Shared between [_onDocumentChanged] and [dispose] so per-document subscriptions,
  /// timers, caches, and interaction state stay in sync across both teardown paths.
  void _teardownCurrentDocument({required bool disposing, PdfDocument? incomingDocument}) {
    _layout = null;
    _pageLayoutIndex = null;
    _layoutDirty = true;
    _documentSubscription?.cancel();
    _documentSubscription = null;
    _clearFontManagerAssociation();
    _textSelectionChangedDebounceTimer?.cancel();
    _textSelectionChangedDebounceTimer = null;
    // Wheel/trackpad physics and timers would otherwise keep ticking against the cleared layout.
    _quiesceInteractions();
    if (disposing) {
      _imageCache.cancelAllPendingRenderings();
      _magnifierImageCache.cancelAllPendingRenderings();
      _imageCache.releaseAllImages();
      _magnifierImageCache.releaseAllImages();
    } else {
      _releaseImagesOnDocumentChange(incomingDocument);
    }
    _paintedVisiblePages = null;
    _canvasLinkPainter.resetAll();
    _textCacheLease?.dispose();
    _textCacheLease = null;
    _textCachePins = null;
    _textCache = null;
    _textSemanticsCache.clear();
    _textSelectionIndexes.clear();
    _pendingTextLoads.clear();
    if (disposing) {
      _selectedTextSnapshot = null;
      _textCopyInvalidators.clear();
    } else {
      _clearTextSelections(invalidate: false);
    }
    _loadState.reset();
    _initialPageNumber = null;
    _pageNumber = null;
    _gotoTargetPageNumber = null;
    _initialized = false;
    _txController.removeListener(_onMatrixChanged);
    _controller?._attach(null);
    _document = null;
  }

  /// Releases the outgoing document's images, but keeps them as dirty placeholders, painted until re-rendered, when
  /// the document is reloaded under the same key with the same page count (e.g. after a font load); avoids a flash.
  void _releaseImagesOnDocumentChange(PdfDocument? newDocument) {
    _magnifierImageCache.releaseAllImages();
    final oldDocument = _document;
    if (newDocument == null ||
        oldDocument == null ||
        _documentRefKey != widget.documentRef.key ||
        newDocument.pages.length != oldDocument.pages.length) {
      _imageCache.releaseAllImages();
      return;
    }
    _imageCache.retainImagesAsStale(newDocument);
  }

  /// Prefetches the initial viewport, then progressively loads the remaining pages.
  Future<void> _loadPagesInBackground() async {
    final document = _document;
    final generation = _visibilityGeneration;
    bool isActive() =>
        mounted && widget.params.isVisible && generation == _visibilityGeneration && document == _document;
    if (document == null || !isActive()) return;

    if (document.pages.isNotEmpty) {
      await WidgetsBinding.instance.endOfFrame;
      if (!isActive()) return;
      await _fontManagerAssociation?.waitForPendingLoads();
      if (!isActive()) return;
      final initialPageNumber = _clampInitialPageNumber(document, _initialPageNumber ?? widget.initialPageNumber);
      final priorityPageNumbers = <int>[
        initialPageNumber - 1,
        initialPageNumber,
        initialPageNumber + 1,
      ].where((pageNumber) => pageNumber >= 1 && pageNumber <= document.pages.length);
      final unloadedPageNumbers = priorityPageNumbers
          .where((pageNumber) => !document.pages[pageNumber - 1].isLoaded)
          .toList();
      if (unloadedPageNumbers.isNotEmpty) {
        try {
          await document.loadPageMetadata(pageNumbers: unloadedPageNumbers);
        } catch (error) {
          debugPrint('PdfViewer: Priority page loading failed: $error');
        }
      }
    }
    if (!isActive()) return;

    // Delay trailing pages to keep visible-page rendering smooth.
    await Future.delayed(widget.params.behaviorControlParams.trailingPageLoadingDelay);
    if (!isActive()) return;

    // With on-demand measurement the pages keep the estimated sizes they were
    // given at open time; _ensureVisiblePagesMeasured replaces those with real
    // ones as pages scroll into the cache extent. Walking every page here would
    // defeat that, so skip it entirely.
    if (widget.params.behaviorControlParams.loadPageDimensionsOnDemand) {
      _invalidate();
      // loadPagesProgressively is what normally emits
      // PdfDocumentLoadCompleteEvent, and only once every page has been
      // measured; that event is what drives onDocumentLoadFinished. Since this
      // mode never makes that pass, report completion here instead -- the
      // document is as loaded as it is going to get up front.
      _notifyDocumentLoadFinished(succeeded: true);
      return;
    }

    final stopwatch = Stopwatch()..start();
    // Measure outward from the initial page so its neighbours are ready first instead of waiting for pages 1..N-1.
    // _initialPageNumber is only known once the first layout has run, hence it is read here and not earlier.
    final initialPageNumber = _clampInitialPageNumber(document, _initialPageNumber ?? widget.initialPageNumber);
    await document.loadPagesProgressively(
      onPageLoadProgress: (loadedPageCount, totalPageCount, document) {
        if (isActive()) {
          debugPrint(
            'PdfViewer: Loaded $loadedPageCount of $totalPageCount pages in ${stopwatch.elapsedMilliseconds} ms',
          );
          return true;
        }
        return false;
      },
      data: _document,
      startPageNumber: initialPageNumber,
    );
    if (!isActive()) return;
    if (document.pages.every((page) => page.isLoaded)) {
      await _notifyDocumentLoadFinished(succeeded: true);
    }
  }

  void _notifyOnDocumentChanged() {
    if (widget.params.onDocumentChanged != null) {
      Future.microtask(() => widget.params.onDocumentChanged?.call(_document));
    }
  }

  @override
  void dispose() {
    _imageBudget.removeListener(_onImageBudgetChanged);
    SemanticsBinding.instance.removeSemanticsEnabledListener(_onSemanticsEnabledChanged);
    focusReportForPreventingContextMenuWeb(this, false);
    widget.documentRef.resolveListenable().removeListener(_onDocumentChanged);
    _teardownCurrentDocument(disposing: true);
    _localImageBudget.dispose();
    _selectionHandleTicker?.dispose();
    _interactionDelegate?.dispose();
    _sizeDelegate?.dispose();
    _zoomStepsDelegate?.dispose();
    _animController.dispose();
    _txController.dispose();
    super.dispose();
  }

  void _onSemanticsEnabledChanged() => _invalidate();

  void _onMatrixChanged() {
    _updateSelectionHandleAtPointer();
    if (_settlePending) _scheduleSettle();
    if (widget.params.onAnimationEnd != null) _scheduleAnimationEndCheck();
    _invalidate();
  }

  /// Debounce timer for [PdfViewerParams.onAnimationEnd].
  Timer? _animationEndTimer;

  /// Calls [PdfViewerParams.onAnimationEnd] once the matrix has not changed for a short while and no
  /// gesture or animation is active.
  void _scheduleAnimationEndCheck() {
    _animationEndTimer?.cancel();
    _animationEndTimer = Timer(const Duration(milliseconds: 50), () {
      _animationEndTimer = null;
      if (!mounted) return;
      if (_interactionStartRect != null || _isUserScrolling) return; // the gesture end checks again
      if (_animController.isAnimating || _interactiveViewerState?.hasActiveAnimations == true) {
        _scheduleAnimationEndCheck();
        return;
      }
      widget.params.onAnimationEnd?.call();
    });
  }

  void _updateFontManagerAssociation() {
    final fontManager = widget.fontManager;
    if (identical(_associatedFontManager, fontManager)) {
      return;
    }
    _clearFontManagerAssociation();
    if (fontManager != null && _controller != null && widget.params.isVisible) {
      // Font loading is part of the document recovery path. Keep console output out of this path because desktop
      // release executables may not have valid standard-output handles when launched directly.
      _fontManagerAssociation = _controller!.associateFontManager(fontManager, verbose: false);
      _associatedFontManager = fontManager;
    }
  }

  void _clearFontManagerAssociation() {
    _fontManagerAssociation?.dispose();
    _fontManagerAssociation = null;
    _associatedFontManager = null;
  }

  void _onDocumentEvent(PdfDocumentEvent event) {
    if (event is PdfDocumentPageStatusChangedEvent) {
      for (final invalidateCopy in _textCopyInvalidators) {
        invalidateCopy(event);
      }
      final pageCount = event.document.pages.length;
      if (_layout != null && pageCount < _layout!.pageLayouts.length) {
        _textSelectionIndexes.clear();
        _imageCache.releaseImagesAfter(pageCount);
        _magnifierImageCache.releaseImagesAfter(pageCount);
      }
      _layoutDirty = true;
      // FIXME: We can handle the event more efficiently by only updating the affected pages.
      for (final change in event.changes.entries) {
        _imageCache.cancelPendingRenderings(change.key);
        _magnifierImageCache.cancelPendingRenderings(change.key);
        final status = change.value;
        final modified = status is PdfPageStatusModified ? status : null;
        _imageCache.makeCacheImageForPageDirty(
          change.key,
          page: modified?.page,
          forceContentDirty: modified?.isContentChanged ?? false,
        );
        _magnifierImageCache.makeCacheImageForPageDirty(
          change.key,
          page: modified?.page,
          forceContentDirty: modified?.isContentChanged ?? false,
        );
        _canvasLinkPainter.releaseLinksForPage(change.key);
        _textCache?.invalidate(change.key);
        _textSelectionIndexes.invalidate(change.key);
        _textSemanticsCache.invalidatePage(change.key);
      }
      // Only drop the selection if one of the changed pages is actually part of it;
      // otherwise incremental loading of unrelated pages would keep clearing it.
      if (hasSelectedText) {
        final pageFrom = min(_selA!.text.pageNumber, _selB!.text.pageNumber);
        final pageTo = max(_selA!.text.pageNumber, _selB!.text.pageNumber);
        if (pageTo > event.document.pages.length ||
            event.changes.keys.any((page) => page >= pageFrom && page <= pageTo)) {
          _clearTextSelections(invalidate: false);
        }
      }
      _invalidate();
    } else if (event is PdfDocumentLoadCompleteEvent) {
      _notifyDocumentLoadFinished(succeeded: true);
    }
  }

  Future<void> _notifyDocumentLoadFinished({required bool succeeded}) async {
    if (_loadState.loadFinishedNotified) return;
    _loadState.loadFinishedNotified = true;
    final document = _document;
    final generation = _documentGeneration;
    final documentRefKey = widget.documentRef.key;
    if (succeeded && document != null && document.pages.isNotEmpty) {
      // Hold the callback until the initial page's image is in the cache, so that the document is
      // visibly rendered when onDocumentLoadFinished fires. The initial page is re-resolved every time an
      // image lands because calculateInitialPageNumber runs at the first layout, which can be after a replayed
      // PdfDocumentLoadCompleteEvent gets here. If that page never renders, this keeps waiting indefinitely.
      if (!_isInitialPageImageCached() && !_initialMeasurementFailed) {
        final waiter = _loadState.ensureInitialPageImageWaiter();
        await waiter.future;
      }
      if (!mounted || document != _document) return;
      if (_initialMeasurementFailed) succeeded = false;
    }

    Future.microtask(() async {
      if (!mounted) return;
      if (succeeded && document == _document) {
        widget.params.onDocumentLoadFinished?.call(widget.documentRef, true);
      } else if (!succeeded &&
          generation == _documentGeneration &&
          (document != null ? document == _document : widget.documentRef.key == documentRefKey)) {
        // A rebuilt or alias reference for the same document keeps this generation and notified flag.
        widget.params.onDocumentLoadFinished?.call(widget.documentRef, false);
      }
    });
  }

  /// Whether [_imageCache] holds an image for the currently resolved initial page.
  bool _isInitialPageImageCached() {
    final document = _document;
    if (document == null) return false;
    final initialPageNumber = _clampInitialPageNumber(document, _initialPageNumber ?? widget.initialPageNumber);
    // A dirty image is a placeholder, e.g. one kept from a replaced document; see _releaseImagesOnDocumentChange.
    return _imageCache.pageImages[initialPageNumber]?.isDirty == false ||
        (!widget.params.behaviorControlParams.enableLowResolutionPagePreview &&
            _imageCache.pageImagesPartial[initialPageNumber]?.isDirty == false);
  }

  bool get _initialMeasurementFailed {
    final document = _document;
    if (!_waitForPageDimensions || document == null || document.pages.isEmpty) return false;
    final initial = _clampInitialPageNumber(document, _initialPageNumber ?? widget.initialPageNumber);
    return !document.pages[initial - 1].isLoaded && _loadState.measurementFailures[initial]?.exhausted == true;
  }

  /// Wakes [_notifyDocumentLoadFinished] if the initial page's image has just landed in [_imageCache].
  void _completeInitialPageImageWaiterIfReady() {
    if (!_loadState.hasInitialPageImageWaiter || !_isInitialPageImageCached()) return;
    _loadState.completeInitialPageImageWaiter();
  }

  bool get _isPageCurlMode => widget.params.paging?.transition == PdfPagingTransition.pageCurl;

  bool get _isPageCurlZoomedIn {
    if (_document == null || _layout == null || _viewSize == null || _layout!.pageLayouts.isEmpty) {
      return false;
    }
    final pageIndex = ((_controller?.pageNumber ?? 1) - 1).clamp(0, _layout!.pageLayouts.length - 1);
    final pageRect = _layout!.pageLayouts[pageIndex];
    return pageRect.width * _currentZoom > _viewSize!.width + 2.0 ||
        pageRect.height * _currentZoom > _viewSize!.height + 2.0;
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.documentRef.resolveListenable();
    if (listenable.error != null) {
      return Container(
        color: widget.params.backgroundColor,
        child: (widget.params.errorBannerBuilder ?? _defaultErrorBannerBuilder)(
          context,
          listenable.error!,
          listenable.stackTrace,
          widget.documentRef,
        ),
      );
    }
    if (_document == null) {
      return Container(
        color: widget.params.backgroundColor,
        child: widget.params.loadingBannerBuilder?.call(context, listenable.bytesDownloaded, listenable.totalBytes),
      );
    }

    return Container(
      color: widget.params.backgroundColor,
      child: PdfViewerKeyHandler(
        onKeyRepeat: _onKey,
        // NOTE: When the PdfViewer gets focus, we report it to prevent the default context menu on Web browser.
        onFocusChange: (hasFocus) => focusReportForPreventingContextMenuWeb(this, hasFocus),
        params: widget.params.keyHandlerParams,
        child: StreamBuilder(
          stream: _updateStream,
          builder: (context, snapshot) {
            _contextForFocusNode = context;
            return LayoutBuilder(
              builder: (context, constraints) {
                final isCopyTextEnabled = _document!.permissions?.allowsCopying != false;
                final viewSize = Size(constraints.maxWidth, constraints.maxHeight);
                final shouldBuildTextSemantics = _shouldBuildTextSemantics;

                _updateLayout(viewSize);
                if (_layout == null) {
                  return const SizedBox.shrink();
                }
                if (!widget.params.isVisible) return const SizedBox.expand();

                return Listener(
                  onPointerDown: (details) => _handlePointerEvent(details, details.localPosition, details.kind),
                  onPointerMove: (details) => _handlePointerEvent(details, details.localPosition, details.kind),
                  onPointerUp: (details) => _handlePointerEvent(details, details.localPosition, details.kind),
                  onPointerHover: (event) => _handlePointerEvent(event, event.localPosition, event.kind),
                  child: _PdfOverlayHitTesterScope(
                    hitTester: _overlayHitTester,
                    child: Stack(
                      children: [
                        ExcludeSemantics(
                          excluding: shouldBuildTextSemantics,
                          child: iv.InteractiveViewer(
                            key: _interactiveViewerKey,
                            transformationController: _txController,
                            constrained: false,
                            boundaryMargin: widget.params.scrollPhysics == null
                                ? const EdgeInsets.all(double.infinity) // NOTE: boundaryMargin is handled manually
                                : (widget.params.boundaryMargin ?? EdgeInsets.zero),
                            onTrackpadScroll: (_isPageCurlMode && !_isPageCurlZoomedIn) ? null : _onTrackpadScroll,
                            boundaryRectProvider: widget.params.scrollPhysics == null
                                ? null
                                : _scrollPhysicsBoundaryRect,
                            maxScale: _layoutMetrics.maxScale,
                            minScale: _layoutMetrics.minScale,
                            panAxis: widget.params.panAxis,
                            panEnabled: widget.params.panEnabled && (!_isPageCurlMode || _isPageCurlZoomedIn),
                            scaleEnabled: widget.params.scaleEnabled,
                            scaleGestureSensitivity: widget.params.scaleGestureSensitivity,
                            onInteractionEnd: _onInteractionEnd,
                            onInteractionStart: _onInteractionStart,
                            onInteractionUpdate: _onInteractionUpdate,
                            interactionEndFrictionCoefficient: widget.params.interactionEndFrictionCoefficient,
                            scaleInertiaMaxExcursion: widget.params.scaleInertiaMaxExcursion,
                            onWheelDelta: widget.params.scrollByMouseWheel != null ? _onWheelDelta : null,
                            ignoresWheelDelta: _ignoresWheelDelta,
                            onPointerScale: _onPointerScale,
                            scrollPhysics: widget.params.scrollPhysics,
                            scrollPhysicsScale: widget.params.scrollPhysicsScale,
                            scrollPhysicsAutoAdjustBoundaries: true,
                            constrainPinch: _constrainPinchToBounds,
                            underflowAlignment: Alignment(
                              _splitHorizontalBoundaryExtra(2, widget.params.underflowAnchor).$1 - 1,
                              _splitVerticalBoundaryExtra(2, widget.params.underflowAnchor).$1 - 1,
                            ),
                            // PDF pages
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (d) => _handleGeneralTap(d.globalPosition, PdfViewerGeneralTapType.tap),
                              onDoubleTapDown: (d) =>
                                  _handleGeneralTap(d.globalPosition, PdfViewerGeneralTapType.doubleTap),
                              onSecondaryTapUp: (d) =>
                                  _handleGeneralTap(d.globalPosition, PdfViewerGeneralTapType.secondaryTap),
                              // Limit long-press to touch/stylus (matching Flutter's SelectableRegion) so holding
                              // the mouse button before dragging still starts a mouse text-selection drag (#937).
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                supportedDevices: const {
                                  PointerDeviceKind.touch,
                                  PointerDeviceKind.stylus,
                                  PointerDeviceKind.invertedStylus,
                                },
                                onLongPressStart: (d) =>
                                    _handleGeneralTap(d.globalPosition, PdfViewerGeneralTapType.longPress),
                                child: !isTextSelectionEnabled
                                    // show PDF pages without text selection
                                    ? CustomPaint(
                                        foregroundPainter: _CustomPainter.fromFunctions(_paintPages),
                                        size: _layout!.documentSize,
                                      )
                                    // show PDF pages with text selection
                                    : MouseRegion(
                                        cursor: SystemMouseCursors.text,
                                        hitTestBehavior: HitTestBehavior.deferToChild,
                                        child: GestureDetector(
                                          // Use DragStartBehavior.down so onPanStart reports the
                                          // original pointer-down position instead of the post-slop
                                          // position. With the default DragStartBehavior.start, free
                                          // text-drag selection begins ~kTouchSlop (18px) after the
                                          // touch-down, skipping the first 1-2 characters on touch
                                          // devices (notably iPad/tablets).
                                          dragStartBehavior: DragStartBehavior.down,
                                          onPanStart: enableSelectionHandles ? null : _onTextPanStart,
                                          onPanUpdate: enableSelectionHandles ? null : _onTextPanUpdate,
                                          onPanEnd: enableSelectionHandles ? null : _onTextPanEnd,
                                          supportedDevices: {
                                            // PointerDeviceKind.trackpad is intentionally not included here
                                            PointerDeviceKind.mouse,
                                            PointerDeviceKind.stylus,
                                            // Reserve touch for panning from the first pointer down in automatic mode.
                                            if (widget.params.textSelectionParams?.enableSelectionHandles == false)
                                              PointerDeviceKind.touch,
                                            PointerDeviceKind.invertedStylus,
                                          },
                                          child: CustomPaint(
                                            painter: _CustomPainter.fromFunctions(
                                              _paintPages,
                                              hitTestFunction: _hitTestForTextSelection,
                                            ),
                                            size: _layout!.documentSize,
                                          ),
                                        ),
                                      ),
                              ),
                            ),
                          ),
                        ),
                        if (_initialized && shouldBuildTextSemantics) ..._buildPageSemanticsWidgets(context),
                        if (_initialized && _canvasLinkPainter.isLaidUnderPageOverlays)
                          ExcludeSemantics(child: _canvasLinkPainter.linkHandlingOverlay(viewSize)),
                        if (_initialized) ..._buildPageOverlayWidgets(context),
                        if (_initialized && _canvasLinkPainter.isLaidOverPageOverlays)
                          ExcludeSemantics(child: _canvasLinkPainter.linkHandlingOverlay(viewSize)),
                        if (_initialized && widget.params.viewerOverlayBuilder != null)
                          ...widget.params.viewerOverlayBuilder!(context, viewSize, _canvasLinkPainter._handleLinkTap),
                        if (_initialized &&
                            widget.params.paging?.transition == PdfPagingTransition.pageCurl &&
                            _document != null &&
                            _controller != null)
                          PdfPageCurlOverlay(
                            controller: _controller!,
                            document: _document!,
                            backgroundColor: widget.params.backgroundColor,
                            tapToTurn: widget.params.paging!.pageCurlTapToTurn,
                            edgeFraction: widget.params.paging!.pageCurlEdgeFraction,
                            showBookEdge: widget.params.paging!.pageCurlShowBookEdge,
                            darkMode: widget.params.darkMode,
                          ),
                        if (_initialized) ..._placeTextSelectionWidgets(context, viewSize, isCopyTextEnabled),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }

  /// Whether the platform is a desktop one, where pinching is done on a trackpad. On the web,
  /// [defaultTargetPlatform] is the platform the browser runs on, so a phone browser is not one.
  bool get _isDesktopPlatform =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  /// On desktop platforms, the content is kept inside the boundaries (centered if it fits in the
  /// view) while pinching, instead of drifting towards the pinch and snapping back; see
  /// [iv.InteractiveViewer.constrainPinch]. Touch platforms keep the free pinch.
  ///
  /// Only with [PdfViewerParams.scrollPhysics]; without it the pinch does not overscroll.
  bool get _constrainPinchToBounds => _isDesktopPlatform && widget.params.scrollPhysics != null;

  Offset _calcOverscroll(Matrix4 m, {required Size viewSize}) {
    final boundaryMargin = _adjustedBoundaryMargins;
    if (boundaryMargin.containsInfinite) {
      return Offset.zero;
    }

    final layout = _layout!;
    final visible = m.calcVisibleRect(viewSize);
    var dxDoc = 0.0;
    var dyDoc = 0.0;

    var leftBoundary = -boundaryMargin.left; // negative margin reduces allowed leftward scroll
    var rightBoundary =
        layout.documentSize.width + boundaryMargin.right; // negative margin reduces allowed rightward scroll
    var topBoundary = -boundaryMargin.top; // negative margin reduces allowed upward scroll
    var bottomBoundary =
        layout.documentSize.height + boundaryMargin.bottom; // negative margin reduces allowed downward scroll

    // Paged layout, zoomed in: user panning stops at the current spread's edges.
    final confined = _confinedSpread;
    if (confined != null && _isPaged && confined < layout.spreads.length) {
      final vertical = layout.effectivePrimaryAxis == Axis.vertical;
      final area = _spreadArea(layout, confined, vertical);
      if (vertical) {
        topBoundary = max(topBoundary, area.top);
        bottomBoundary = min(bottomBoundary, area.bottom);
      } else {
        leftBoundary = max(leftBoundary, area.left);
        rightBoundary = min(rightBoundary, area.right);
      }
    }

    if (rightBoundary - leftBoundary <= visible.width) {
      dxDoc = (leftBoundary + rightBoundary - visible.left - visible.right) / 2;
    } else if (visible.left < leftBoundary) {
      dxDoc = leftBoundary - visible.left;
    } else if (visible.right > rightBoundary) {
      dxDoc = rightBoundary - visible.right;
    }

    if (bottomBoundary - topBoundary <= visible.height) {
      dyDoc = (topBoundary + bottomBoundary - visible.top - visible.bottom) / 2;
    } else if (visible.top < topBoundary) {
      dyDoc = topBoundary - visible.top;
    } else if (visible.bottom > bottomBoundary) {
      dyDoc = bottomBoundary - visible.bottom;
    }
    return Offset(dxDoc, dyDoc);
  }

  Matrix4 _calcMatrixForClampedToNearestBoundary(Matrix4 candidate, {required Size viewSize, PdfPageAnchor? anchor}) {
    _adjustBoundaryMargins(_viewSize!, candidate.zoom, anchor: anchor);
    final overScroll = _calcOverscroll(candidate, viewSize: viewSize);
    if (overScroll == Offset.zero) {
      return candidate;
    }
    return candidate.clone()..translateByDouble(-overScroll.dx, -overScroll.dy, 0, 1);
  }

  void _updateLayout(Size viewSize) {
    if (viewSize.height <= 0) return; // For fix blank pdf when restore window from minimize on Windows
    final documentGeneration = _documentGeneration;
    final currentPageNumber = _guessCurrentPageNumber();
    final oldSnapshot = PdfViewerLayoutSnapshot(
      viewSize: _viewSize ?? Size.zero,
      layout: _layout,
      minScale: _layoutMetrics.minScale,
      coverScale: _layoutMetrics.coverScale,
      alternativeFitScale: _layoutMetrics.alternativeFitScale,
    );
    final oldVisibleRect = _initialized ? _visibleRect : Rect.zero;
    final oldSize = _viewSize;
    final isViewSizeChanged = oldSize != viewSize;
    _viewSize = viewSize;
    if (isViewSizeChanged) _layoutDirty = true;
    final isLayoutChanged = _relayoutPages();
    if (_retargetNavigation != null && oldSnapshot.layout?.pageLayouts.length != _layout?.pageLayouts.length) {
      _animController.stop();
      _retargetNavigation = null;
    }

    _recalculateMetrics();
    _calcZoomStopTable();
    _adjustBoundaryMargins(viewSize, max(_layoutMetrics.minScale, _currentZoom));

    final newSnapshot = PdfViewerLayoutSnapshot(
      viewSize: viewSize,
      layout: _layout,
      minScale: _layoutMetrics.minScale,
      coverScale: _layoutMetrics.coverScale,
      alternativeFitScale: _layoutMetrics.alternativeFitScale,
    );

    void callOnViewerSizeChanged() {
      if (isViewSizeChanged) {
        if (_controller != null && widget.params.onViewSizeChanged != null) {
          widget.params.onViewSizeChanged!(viewSize, oldSize, _controller!);
        }
      }
    }

    if (!_initialized && _layout != null) {
      _initialized = true;
      if (Pdfrx.debugLazyLoading) {
        pdfrxLazyLog(
          '#$_viewerInstanceId INIT first layout -- will jump to the initial page. '
          'If this appears mid-session, something reset the viewer.',
        );
      }

      // Apply initial page and zoom within this frame so the first paint uses the
      // resolved page/zoom rather than a frame at the identity matrix (zoom 1.0, page 1).
      _txController.runWithDeferredNotifications(() {
        // Calculate initial page (using params or default)
        // We set it here so internal state is consistent before delegate runs
        _pageNumber = _gotoTargetPageNumber = _resolveInitialPageNumber();

        // RECALCULATE for specific initial page
        _recalculateMetrics();
        _calcZoomStopTable();

        _sizeDelegate?.onLayoutInitialized(
          state: PdfViewerLayoutSnapshot(
            viewSize: _viewSize!,
            layout: _layout,
            minScale: _layoutMetrics.minScale,
            coverScale: _layoutMetrics.coverScale,
            alternativeFitScale: _layoutMetrics.alternativeFitScale,
          ),
          initialPageNumber: _pageNumber!,
          coverScale: _layoutMetrics.coverScale,
          alternativeFitScale: _layoutMetrics.alternativeFitScale,
          layout: _layout!,
          document: _document!,
        );

        _adjustBoundaryMargins(viewSize, max(_layoutMetrics.minScale, _currentZoom));

        if (_pageNumber! <= _layout!.pageLayouts.length) {
          unawaited(_goToPage(pageNumber: _pageNumber!, duration: Duration.zero));
        }
      });

      Future.microtask(() {
        if (!mounted || documentGeneration != _documentGeneration || _controller?.isReady != true) {
          return;
        }

        final onViewerReady = widget.params.onViewerReady;
        if (_document != null && _controller != null && onViewerReady != null) {
          onViewerReady(_document!, _controller!);
        }

        callOnViewerSizeChanged();
      });
    } else if (isLayoutChanged && !isViewSizeChanged) {
      // Page sizes changed under the viewer (e.g. progressive loading measured pages above the current one). Re-anchor
      // within this frame: deferring it to a microtask paints one frame of the old matrix over the new layout, and the
      // displayed page visibly jumps and snaps back.
      _txController.runWithDeferredNotifications(() {
        _sizeDelegate?.onLayoutUpdate(
          oldState: oldSnapshot,
          newState: newSnapshot,
          currentZoom: _currentZoom,
          oldVisibleRect: oldVisibleRect,
          anchorPageNumber: currentPageNumber,
          isLayoutChanged: true,
          isViewSizeChanged: false,
        );
        // A jump that is still running lands on its own spread.
        if (_retargetNavigation == null) _centerPagedSpread(currentPageNumber);
      });
    } else if (isLayoutChanged || isViewSizeChanged) {
      Future.microtask(() {
        if (!mounted || documentGeneration != _documentGeneration || _controller?.isReady != true) {
          return;
        }

        _sizeDelegate?.onLayoutUpdate(
          oldState: oldSnapshot,
          newState: newSnapshot,
          currentZoom: _currentZoom,
          oldVisibleRect: oldVisibleRect,
          anchorPageNumber: currentPageNumber,
          isLayoutChanged: isLayoutChanged,
          isViewSizeChanged: isViewSizeChanged,
        );
        _centerPagedSpread(currentPageNumber);

        if (!mounted || documentGeneration != _documentGeneration || _controller?.isReady != true) {
          return;
        }

        if (isViewSizeChanged) {
          callOnViewerSizeChanged();
        }
      });
    } else if (currentPageNumber != null && _pageNumber != currentPageNumber) {
      _setCurrentPageNumber(currentPageNumber);
    }
  }

  /// In paged mode ([PdfViewerParams.paging]), moves the view so that the spread of [pageNumber] is shown
  /// as page turning shows it (centered if it fits in the view), keeping the zoom.
  void _centerPagedSpread(int? pageNumber) {
    final layout = _layout;
    if (pageNumber == null || layout == null || !_isPaged || _viewSize == null) return;
    final m = _calcMatrixForPagedSpread(_txController.value, pageNumber);
    if (m != null) _txController.value = m;
  }

  /// In paged mode ([PdfViewerParams.paging]), adjusts [m] along the primary axis so that the spread of
  /// [pageNumber] is centered if it fits in the view, or otherwise the view is kept inside it.
  /// Returns null for other layouts or if no adjustment is needed.
  Matrix4? _calcMatrixForPagedSpread(Matrix4 m, int pageNumber) {
    final layout = _layout;
    final viewSize = _viewSize;
    if (layout == null || !_isPaged || viewSize == null) return null;
    final index = layout.spreadIndexOf(pageNumber);
    if (index < 0) return null;
    final vertical = layout.effectivePrimaryAxis == Axis.vertical;
    final view = m.calcVisibleRect(viewSize);
    final area = _spreadArea(layout, index, vertical);
    final zoom = m.zoom;
    final double delta;
    if (_lengthOf(area, vertical) <= _lengthOf(view, vertical) + 0.5 / zoom) {
      delta =
          (_startOf(area, vertical) + _endOf(area, vertical)) / 2 -
          (_startOf(view, vertical) + _endOf(view, vertical)) / 2;
    } else if (_startOf(view, vertical) < _startOf(area, vertical)) {
      delta = _startOf(area, vertical) - _startOf(view, vertical);
    } else if (_endOf(view, vertical) > _endOf(area, vertical)) {
      delta = _endOf(area, vertical) - _endOf(view, vertical);
    } else {
      // Zoomed in and inside the spread: keep the position the size delegate restored (e.g. the
      // content at the top left of the view after a rotation) instead of going back to its start.
      delta = 0;
    }
    if (delta.abs() <= 0.5 / zoom) return null;
    final center = view.center;
    return _calcMatrixFor(
      vertical ? center.translate(0, delta) : center.translate(delta, 0),
      zoom: zoom,
      viewSize: viewSize,
    );
  }

  /// Get the state of the internal [iv.InteractiveViewer].
  iv.InteractiveViewerState? get _interactiveViewerState => _interactiveViewerKey.currentState;

  /// Stop any active animations
  void _stopInteractiveViewerAnimation() {
    if (_interactiveViewerState?.hasActiveAnimations == true) {
      _interactiveViewerState?.stopAllAnimations();
    }
  }

  int _calcInitialPageNumber() {
    int? pageNumber;
    final calculateInitialPageNumber = widget.params.calculateInitialPageNumber;
    if (calculateInitialPageNumber != null) {
      pageNumber = calculateInitialPageNumber(_document!, _controller!);
    }
    return pageNumber ?? widget.initialPageNumber;
  }

  int _resolveInitialPageNumber() {
    final initialPageNumber = _initialPageNumber;
    if (initialPageNumber != null) return initialPageNumber;
    int calculatedPageNumber;
    try {
      calculatedPageNumber = _calcInitialPageNumber();
    } catch (error) {
      debugPrint('PdfViewer: Initial page calculation failed: $error');
      calculatedPageNumber = widget.initialPageNumber;
    }
    return _initialPageNumber = _clampInitialPageNumber(_document!, calculatedPageNumber);
  }

  int _clampInitialPageNumber(PdfDocument document, int pageNumber) =>
      document.pages.isEmpty ? pageNumber : pageNumber.clamp(1, document.pages.length);

  PdfPageHitTestResult? _getClosestPageHit(int currentPageNumber, PdfPageLayout oldLayout, ui.Rect oldVisibleRect) {
    for (final pageIndex in <int>[currentPageNumber, currentPageNumber - 1, currentPageNumber + 1]) {
      if (pageIndex >= 1 && pageIndex <= oldLayout.pageLayouts.length) {
        final rec = _nudgeHitTest(oldVisibleRect.topLeft, layout: oldLayout, pageNumber: pageIndex);
        if (rec != null) {
          return rec.hit;
        }
      }
    }
    return null;
  }

  /// Hit-tests a point against a given layout and optional page number.
  PdfPageHitTestResult? _hitTestWithLayout({
    required Offset point,
    required PdfPageLayout layout,
    required int pageNumber,
  }) {
    final pages = _document?.pages;
    if (pages == null) return null;
    if (pageNumber >= layout.pageLayouts.length) {
      return null;
    }

    final rect = layout.pageLayouts[pageNumber];
    if (rect.contains(point)) {
      final page = pages[pageNumber];
      final local = point - rect.topLeft;
      final pdfOffset = local.toPdfPoint(page: page, scaledPageSize: rect.size);
      return PdfPageHitTestResult(page: page, offset: pdfOffset);
    } else {
      return null;
    }
  }

  // Attempts to nudge the point on the x axis until a valid page hit is found.
  ({Offset point, PdfPageHitTestResult hit})? _nudgeHitTest(Offset start, {PdfPageLayout? layout, int? pageNumber}) {
    const epsViewPx = 1.0;
    final epsDoc = epsViewPx / _currentZoom;

    var tryPoint = start;
    var tryOffset = Offset.zero;
    final useLayout = layout;
    for (var i = 0; i < 500; i++) {
      final result = useLayout != null && pageNumber != null
          ? _hitTestWithLayout(point: tryPoint, layout: useLayout, pageNumber: pageNumber)
          : _getPdfPageHitTestResult(tryPoint, useDocumentLayoutCoordinates: true);
      if (result != null) {
        return (point: tryOffset, hit: result);
      }
      tryOffset += Offset(epsDoc, 0);
      tryPoint = tryPoint.translate(epsDoc, 0);
    }
    return null;
  }

  void _startInteraction() {
    _interactionEndedTimer?.cancel();
    _interactionEndedTimer = null;
    _isInteractionGoingOn = true;
    _settleTimer?.cancel();
    _settlePending = _paging != null;
  }

  /// Immediately stops active gestures, scroll/fling animations, selection handle dragging,
  /// magnifier rendering, and all interaction/settle/wheel/animation timers.
  ///
  /// Unlike [_stopInteraction], which schedules a post-gesture debounce timer, this leaves no
  /// pending interaction timers behind (used on visibility loss, document swap, and dispose).
  void _quiesceInteractions({bool clearRetarget = true}) {
    _stopSelectionHandleDrag();
    _setMagnifierVisible(false);
    _interactionDelegate?.stop();
    if (_animController.isAnimating) {
      _animController.stop();
    }
    if (clearRetarget) {
      _retargetNavigation = null;
    }
    _interactionEndedTimer?.cancel();
    _interactionEndedTimer = null;
    _isInteractionGoingOn = false;
    _settleTimer?.cancel();
    _settleTimer = null;
    _settlePending = false;
    _wheelBurstTimer?.cancel();
    _wheelBurstTimer = null;
    _animationEndTimer?.cancel();
    _animationEndTimer = null;
  }

  void _stopInteraction() {
    _interactionEndedTimer?.cancel();
    if (!mounted) return;
    _interactionEndedTimer = Timer(const Duration(milliseconds: 300), () {
      _isInteractionGoingOn = false;
      if (_settlePending) _scheduleSettle();
      _invalidate();
    });
  }

  Rect get _visibleRect => _txController.value.calcVisibleRect(_viewSize!);

  /// Set the current page number.
  ///
  /// Please note that the function does not scroll/zoom to the specified page but changes the current page number.
  void _setCurrentPageNumber(int? pageNumber, {bool doSetState = false}) {
    if (pageNumber != null && _pageNumber != pageNumber) {
      _pageNumber = pageNumber;
      if (doSetState) {
        _invalidate();
      }
      if (widget.params.onPageChanged != null) {
        Future.microtask(() => widget.params.onPageChanged?.call(_pageNumber));
      }
    }
  }

  double _calcPrimaryAxisVisibility(Rect pageRect, Rect viewportRect, bool isHorizontal) {
    if (isHorizontal) {
      if (pageRect.right <= viewportRect.left || pageRect.left >= viewportRect.right) return 0.0;
      final visibleLeft = pageRect.left < viewportRect.left ? viewportRect.left : pageRect.left;
      final visibleRight = pageRect.right > viewportRect.right ? viewportRect.right : pageRect.right;
      return ((visibleRight - visibleLeft) / pageRect.width).clamp(0.0, 1.0);
    } else {
      if (pageRect.bottom <= viewportRect.top || pageRect.top >= viewportRect.bottom) return 0.0;
      final visibleTop = pageRect.top < viewportRect.top ? viewportRect.top : pageRect.top;
      final visibleBottom = pageRect.bottom > viewportRect.bottom ? viewportRect.bottom : pageRect.bottom;
      return ((visibleBottom - visibleTop) / pageRect.height).clamp(0.0, 1.0);
    }
  }

  int? _guessCurrentPageNumber() {
    if (_layout == null || _viewSize == null) return null;
    if (widget.params.calculateCurrentPageNumber != null) {
      return widget.params.calculateCurrentPageNumber!(_visibleRect, _layout!.pageLayouts, _controller!);
    }

    final visibleRect = _visibleRect;
    final layout = _layout!;
    final isHorizontal = layout.documentSize.width > layout.documentSize.height;
    final isSimple = _isSimplePageLayout;

    final visible = <int, double>{};
    for (final i in _pageLayoutIndex!.intersectingAxis(visibleRect, horizontal: isHorizontal)) {
      final pct = _calcPrimaryAxisVisibility(layout.pageLayouts[i], visibleRect, isHorizontal);
      if (pct > 0) visible[i + 1] = pct;
    }

    if (visible.isEmpty) return _pageNumber ?? 1;

    final current = _pageNumber;
    final fullyVisiblePages = visible.entries.where((e) => e.value >= 1.0).map((e) => e.key).toList();

    // 3+ fully visible pages to enter scroll percentage mode, <2 to exit
    // to stop flapping between modes
    if (_usingScrollPercentageMode) {
      if (fullyVisiblePages.length < 2 && isSimple) _usingScrollPercentageMode = false;
    } else {
      if (fullyVisiblePages.length >= 3 || !isSimple) _usingScrollPercentageMode = true;
    }

    // Check goto target
    final gotoVisibility = visible[_gotoTargetPageNumber] ?? 0.0;
    if (gotoVisibility >= 0.5) return _gotoTargetPageNumber;
    if (_gotoTargetPageNumber != null && !_animController.isAnimating) _gotoTargetPageNumber = null;

    // Scroll percentage mode
    if (_usingScrollPercentageMode) {
      final scrollPosition = isHorizontal ? visibleRect.left : visibleRect.top;
      final scrollLength =
          (isHorizontal ? layout.documentSize.width : layout.documentSize.height) -
          (isHorizontal ? visibleRect.width : visibleRect.height);
      final scrollPercentage = scrollLength > 0 ? (scrollPosition / scrollLength).clamp(0.0, 1.0) : 0.0;
      return ((scrollPercentage * layout.pageLayouts.length).floor() + 1).clamp(1, layout.pageLayouts.length);
    }

    // Sticky mode - prefer current page if it is fully visible as long
    // as the first or last page is not fully visible also
    if (current != null) {
      final currentPercentage = visible[current] ?? 0.0;
      if (currentPercentage >= 1.0) {
        // Edge detection: prefer first/last page if also fully visible
        if (fullyVisiblePages.contains(1) && current != 1) return 1;
        if (fullyVisiblePages.contains(layout.pageLayouts.length) && current != layout.pageLayouts.length) {
          return layout.pageLayouts.length;
        }
        return current;
      }
      // Most visible with proximity tie-break
      var maxPercentage = 0.0, maxPage = visible.keys.first;
      for (final entry in visible.entries) {
        if (entry.value > maxPercentage ||
            (entry.value == maxPercentage && (current - entry.key).abs() < (current - maxPage).abs())) {
          maxPercentage = entry.value;
          maxPage = entry.key;
        }
      }
      return maxPage;
    }

    // Should not reach here, but fallback to most visible
    return visible.entries.reduce((a, b) => a.value > b.value ? a : b).key;
  }

  /// Detect if layout is "simple" (sequential pages) vs "complex" (facing pages)
  /// In facing pages, multiple pages can share the same PRIMARY SCROLL axis coordinate
  bool _isSimpleLayout(List<Rect> pageLayouts, bool isHorizontalLayout) {
    if (pageLayouts.length <= 1) return true;

    // Check if any two consecutive pages overlap along the PRIMARY SCROLL axis
    // For horizontal layouts (scroll left-right), check if pages overlap horizontally (same x-range = facing)
    // For vertical layouts (scroll up-down), check if pages overlap vertically (same y-range = facing)
    for (var i = 0; i < pageLayouts.length - 1; i++) {
      final page1 = pageLayouts[i];
      final page2 = pageLayouts[i + 1];

      if (isHorizontalLayout) {
        // Horizontal scroll: pages are "complex" if they overlap horizontally (facing pages side-by-side)
        // In sequential horizontal, page2.left should be >= page1.right (no overlap)
        if (page2.left < page1.right - 1.0) {
          return false; // Overlap detected = facing pages
        }
      } else {
        // Vertical scroll: pages are "complex" if they overlap vertically (facing pages top-bottom)
        // In sequential vertical, page2.top should be >= page1.bottom (no overlap)
        if (page2.top < page1.bottom - 1.0) {
          return false; // Overlap detected = facing pages
        }
      }
    }

    return true;
  }

  /// Returns true if page layouts are changed.
  bool _relayoutPages() {
    if (_document == null) {
      _layout = null;
      _pageLayoutIndex = null;
      return false;
    }
    if (!_layoutDirty && _layout != null) return false;
    // The viewport is passed to resolve() and never stored on the strategy, so a resize relayouts
    // (it sets _layoutDirty) while params stay equal.
    final newLayout = widget.params.layoutStrategy.resolve(
      PdfPageLayoutContext(
        pages: _document!.pages,
        viewport: _viewSize ?? Size.zero,
        boundaryMargin: widget.params.boundaryMargin,
        paged: _isPaged,
      ),
    );
    _layoutDirty = false;
    if (_layout?.documentSize == newLayout.documentSize &&
        _layout?.margin == newLayout.margin &&
        _layout?.fitMode == newLayout.fitMode &&
        _layout?.primaryAxis == newLayout.primaryAxis &&
        _pageLayoutIndex?.matches(newLayout.pageLayouts) == true) {
      return false;
    }

    _layout = newLayout;
    _pageLayoutIndex = PageLayoutIndex(newLayout.pageLayouts);
    // Spread indices of the previous layout are meaningless now.
    _pinchedSpread = null;
    _pinchContinues = false;
    _isSimplePageLayout = _isSimpleLayout(
      newLayout.pageLayouts,
      newLayout.documentSize.width > newLayout.documentSize.height,
    );
    return true;
  }

  void _recalculateMetrics() {
    final pageNumber = _pageNumber ?? _gotoTargetPageNumber;

    _layoutMetrics = _sizeDelegate!.calculateMetrics(
      viewSize: _viewSize ?? Size.zero,
      layout: _layout,
      pageNumber: pageNumber,
      // The layout bakes its margin into the geometry; pass the same margin so the delegate's
      // fit/min scale matches.
      pageMargin: _pageMargin,
      boundaryMargin: widget.params.boundaryMargin,
    );
  }

  void _calcZoomStopTable() {
    _zoomStops = _zoomStepsDelegate!.generateZoomStops(_layoutMetrics);
  }

  double _findNextZoomStop(double zoom, {required bool zoomUp, bool loop = true}) {
    if (zoomUp) {
      for (final z in _zoomStops) {
        if (z > zoom && !_areZoomsAlmostIdentical(z, zoom)) return z;
      }
      if (loop) {
        return _zoomStops.first;
      } else {
        return _zoomStops.last;
      }
    } else {
      for (var i = _zoomStops.length - 1; i >= 0; i--) {
        final z = _zoomStops[i];
        if (z < zoom && !_areZoomsAlmostIdentical(z, zoom)) return z;
      }
      if (loop) {
        return _zoomStops.last;
      } else {
        return _zoomStops.first;
      }
    }
  }

  static bool _areZoomsAlmostIdentical(double z1, double z2) => (z1 - z2).abs() < 0.01;

  // Auto-adjust boundaries when content is smaller than the view, centering
  // the content and ensuring InteractiveViewer's scrollPhysics works when specified
  void _adjustBoundaryMargins(Size viewSize, double zoom, {PdfPageAnchor? anchor}) {
    final boundaryMargin = widget.params.boundaryMargin ?? EdgeInsets.zero;

    if (boundaryMargin.containsInfinite) {
      _adjustedBoundaryMargins = boundaryMargin;
      return;
    }

    final currentDocumentSize = boundaryMargin.inflateSize(_layout!.documentSize);
    final effectiveWidth = currentDocumentSize.width * zoom;
    final effectiveHeight = currentDocumentSize.height * zoom;
    final extraBoundaryHorizontal = effectiveWidth < viewSize.width ? (viewSize.width - effectiveWidth) / zoom : 0.0;
    final extraBoundaryVertical = effectiveHeight < viewSize.height ? (viewSize.height - effectiveHeight) / zoom : 0.0;
    final underflowAnchor = anchor ?? widget.params.underflowAnchor;
    final (leftExtra, rightExtra) = _splitHorizontalBoundaryExtra(extraBoundaryHorizontal, underflowAnchor);
    final (topExtra, bottomExtra) = _splitVerticalBoundaryExtra(extraBoundaryVertical, underflowAnchor);

    _adjustedBoundaryMargins = boundaryMargin + EdgeInsets.fromLTRB(leftExtra, topExtra, rightExtra, bottomExtra);
  }

  (double, double) _splitHorizontalBoundaryExtra(double extra, PdfPageAnchor? anchor) {
    final leadingRatio = switch (anchor) {
      PdfPageAnchor.left || PdfPageAnchor.topLeft || PdfPageAnchor.centerLeft || PdfPageAnchor.bottomLeft => 0.0,
      PdfPageAnchor.right || PdfPageAnchor.topRight || PdfPageAnchor.centerRight || PdfPageAnchor.bottomRight => 1.0,
      _ => 0.5,
    };
    return (extra * leadingRatio, extra * (1 - leadingRatio));
  }

  (double, double) _splitVerticalBoundaryExtra(double extra, PdfPageAnchor? anchor) {
    final leadingRatio = switch (anchor) {
      PdfPageAnchor.top || PdfPageAnchor.topLeft || PdfPageAnchor.topCenter || PdfPageAnchor.topRight => 0.0,
      PdfPageAnchor.bottom ||
      PdfPageAnchor.bottomLeft ||
      PdfPageAnchor.bottomCenter ||
      PdfPageAnchor.bottomRight => 1.0,
      _ => 0.5,
    };
    return (extra * leadingRatio, extra * (1 - leadingRatio));
  }

  List<Widget> _buildPageOverlayWidgets(BuildContext context) {
    final renderBox = context.findRenderObject();
    if (renderBox is! RenderBox) return [];

    final linkWidgets = <Widget>[];
    final overlayWidgets = <Widget>[];
    final targetRect = _getCacheExtentRect();
    final soleSpread = _soleSpreadToShow;

    for (final i in _pageLayoutIndex!.intersecting(targetRect)) {
      // The widgets of a hidden page are hidden with it.
      if (soleSpread != null && _layout!.spreadIndexOf(i + 1) != soleSpread) continue;
      final rect = _layout!.pageLayouts[i];

      final page = _document!.pages[i];
      final rectExternal = _documentToRenderBox(rect, renderBox);
      if (rectExternal != null) {
        if (widget.params.linkHandlerParams == null && widget.params.linkWidgetBuilder != null) {
          linkWidgets.add(
            PdfPageLinksOverlay(
              key: Key('#__pageLinks__:${page.pageNumber}'),
              page: page,
              pageRect: rectExternal,
              params: widget.params,
              // FIXME: workaround for link widget eats wheel events.
              wrapperBuilder: (child) => Listener(
                child: child,
                onPointerSignal: (event) {
                  if (event is PointerScrollEvent && !_ignoresWheelDelta(event)) {
                    GestureBinding.instance.pointerSignalResolver.register(
                      event,
                      (event) => _onWheelDelta(event as PointerScrollEvent),
                    );
                  }
                },
              ),
            ),
          );
        }

        final overlay = widget.params.pageOverlaysBuilder?.call(context, rectExternal, page);
        if (overlay != null && overlay.isNotEmpty) {
          overlayWidgets.add(
            Positioned(
              key: Key('#__pageOverlay__:${page.pageNumber}'),
              left: rectExternal.left,
              top: rectExternal.top,
              width: rectExternal.width,
              height: rectExternal.height,
              child: Stack(children: overlay),
            ),
          );
        }
      }
    }

    return [...linkWidgets, ...overlayWidgets];
  }

  List<Widget> _buildPageSemanticsWidgets(BuildContext context) {
    final renderBox = context.findRenderObject();
    if (renderBox is! RenderBox) return [];

    final localizations = PdfrxLocalizations.of(context);
    final widgets = <Widget>[];
    final targetRect = _visibleRect;

    for (final i in _pageLayoutIndex!.intersecting(targetRect)) {
      final pageRect = _layout!.pageLayouts[i];

      final page = _document!.pages[i];
      final pageRectExternal = _documentToRenderBox(pageRect, renderBox);
      if (pageRectExternal == null || pageRectExternal.isEmpty) continue;

      final children = <Widget>[];
      final text = _getCachedTextOrDelayLoadText(page.pageNumber);
      if (text != null && text.fullText.isNotEmpty && text.charRects.isNotEmpty) {
        var lineIndex = 0;
        for (final line in _textSemanticsCache.lines(text)) {
          final lineRect = line.bounds.toRectInDocument(page: page, pageRect: pageRect);
          final rectExternal = _documentToRenderBox(lineRect, renderBox);
          if (rectExternal == null || rectExternal.isEmpty) continue;

          children.add(
            Positioned.fromRect(
              key: Key('#__pageTextSemantics__:${page.pageNumber}:$lineIndex'),
              rect: rectExternal.translate(-pageRectExternal.left, -pageRectExternal.top),
              child: Focus(
                canRequestFocus: false,
                child: Semantics(
                  focusable: true,
                  label: line.text,
                  readOnly: true,
                  sortKey: OrdinalSortKey(lineIndex.toDouble()),
                  textDirection: _toFlutterTextDirection(line.direction),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          );
          lineIndex++;
        }
      }

      final linkHandlerParams = widget.params.linkHandlerParams;
      if (linkHandlerParams != null) {
        final links = _canvasLinkPainter._ensureLinksLoaded(page);
        if (links != null && links.isNotEmpty) {
          var linkIndex = 0;
          for (final link in links) {
            for (final rect in link.rects) {
              final linkRect = rect.toRectInDocument(page: page, pageRect: pageRect);
              final rectExternal = _documentToRenderBox(linkRect, renderBox);
              if (rectExternal == null || rectExternal.isEmpty) continue;

              children.add(
                Positioned.fromRect(
                  key: Key('#__pageLinkSemantics__:${page.pageNumber}:$linkIndex'),
                  rect: rectExternal.translate(-pageRectExternal.left, -pageRectExternal.top),
                  child: Semantics(
                    link: true,
                    linkUrl: link.url,
                    onTap: () => linkHandlerParams.onLinkTap(link),
                    sortKey: OrdinalSortKey(500000.0 + linkIndex),
                    child: const SizedBox.expand(),
                  ),
                ),
              );
              linkIndex++;
            }
          }
        }
      }

      if (children.isEmpty) continue;

      widgets.add(
        Positioned.fromRect(
          key: Key('#__pageSemantics__:${page.pageNumber}'),
          rect: pageRectExternal,
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            label: localizations.pageLabel(page.pageNumber),
            sortKey: OrdinalSortKey(page.pageNumber.toDouble()),
            child: Stack(fit: StackFit.expand, children: children),
          ),
        ),
      );
    }

    return widgets;
  }

  TextDirection _toFlutterTextDirection(PdfTextDirection direction) {
    return switch (direction) {
      PdfTextDirection.rtl => TextDirection.rtl,
      PdfTextDirection.ltr || PdfTextDirection.vrtl || PdfTextDirection.unknown => TextDirection.ltr,
    };
  }

  bool get _shouldBuildTextSemantics =>
      widget.params.forceEnableTextSemantics || SemanticsBinding.instance.semanticsEnabled;

  void _onSelectionChange() {
    _updateTextCachePins();
    _textSelectionChangedDebounceTimer?.cancel();
    _textSelectionChangedDebounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      widget.params.textSelectionParams?.onTextSelectionChange?.call(this);
    });
  }

  FocusNode? _getFocusNode() {
    final ctx = _contextForFocusNode;
    // The context may be deactivated when the viewer is disposed mid-gesture
    // (e.g. onLinkTap navigates to another screen before the tap finishes).
    // Touching a deactivated element's ancestor inherited widgets asserts.
    if (ctx == null || !ctx.mounted) return null;
    return Focus.maybeOf(ctx);
  }

  void _requestFocus() {
    _getFocusNode()?.requestFocus();
  }

  void _handlePointerEvent(PointerEvent event, Offset localPosition, PointerDeviceKind? deviceKind) {
    _pointerOffset = localPosition;
    if (_pointerDeviceKind != deviceKind) {
      _pointerDeviceKind = deviceKind;
      _invalidate();
    }
  }

  PdfViewerPart _onWhat(Offset localPosition) {
    final p = _findTextAndIndexForPoint(localPosition);
    if (p != null) {
      if (_selA != null && _selB != null && _selA! <= p && p <= _selB!) {
        return PdfViewerPart.selectedText;
      }
      return PdfViewerPart.nonSelectedText;
    }
    return PdfViewerPart.background;
  }

  void _handleGeneralTap(Offset globalPosition, PdfViewerGeneralTapType type) {
    if (_handleOverlayInteraction(globalPosition, type)) {
      return;
    }
    final docPosition = _globalToDocument(globalPosition);
    final what = _onWhat(docPosition!);
    _requestFocus();

    if (widget.params.onGeneralTap != null) {
      final localPosition = doc2local.offsetToLocal(context, docPosition)!;
      if (widget.params.onGeneralTap!(
        _contextForFocusNode!,
        _controller!,
        PdfViewerGeneralTapHandlerDetails(
          type: type,
          localPosition: localPosition,
          documentPosition: docPosition,
          tapOn: what,
        ),
      )) {
        return; // the tap was handled
      }
    }
    switch (type) {
      case PdfViewerGeneralTapType.tap:
        _clearTextSelections();
      case PdfViewerGeneralTapType.longPress:
        if (what == PdfViewerPart.nonSelectedText && isTextSelectionEnabled) {
          selectWord(docPosition, deviceKind: _pointerDeviceKind);
        } else {
          showContextMenu(docPosition, forPart: what);
        }
      case PdfViewerGeneralTapType.secondaryTap:
        showContextMenu(docPosition, forPart: what);
      default:
    }
  }

  bool _handleOverlayInteraction(Offset globalPosition, PdfViewerGeneralTapType type) {
    for (final hit in _overlayHitTester.hitTestAll(globalPosition)) {
      final handled = hit.callbacks.handle(
        PdfOverlayInteractionDetails(
          type: type,
          globalPosition: globalPosition,
          localPosition: globalPosition - hit.globalRect.topLeft,
        ),
      );
      if (handled) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<void> clearTextSelection() async => _clearTextSelections();

  @override
  PdfTextSelectionRange? get textSelectionPointRange {
    final a = _selA;
    final b = _selB;
    if (a == null || b == null) {
      return null;
    }
    return PdfTextSelectionRange.fromPoints(a, b);
  }

  @override
  Future<void> setTextSelectionPointRange(PdfTextSelectionRange range) async {
    if (_selA == range.start && _selB == range.end) {
      return;
    }
    _selA = range.start;
    _selB = range.end;
    if (_selA! > _selB!) {
      final temp = _selA;
      _selA = _selB;
      _selB = temp;
    }
    _textSelA = _textSelB = null;
    _contextMenuDocumentPosition = null;
    _isSelectingAllText = false;
    _updateTextSelection();
  }

  PdfPageTextRange? _loadTextSelectionForPageNumber(int pageNumber) {
    final a = _selA;
    final b = _selB;
    if (a == null || b == null) {
      return null;
    }
    final first = a.text.pageNumber < b.text.pageNumber ? a : b;
    final second = a.text.pageNumber < b.text.pageNumber ? b : a;
    if (first.text.pageNumber == second.text.pageNumber && first.text.pageNumber == pageNumber) {
      return a.text.getRangeFromAB(a.index, b.index);
    }
    if (first.text.pageNumber == pageNumber) {
      return PdfPageTextRange(pageText: first.text, start: first.index, end: first.text.charRects.length);
    }
    if (second.text.pageNumber == pageNumber) {
      return PdfPageTextRange(pageText: second.text, start: 0, end: second.index + 1);
    }
    if (first.text.pageNumber < pageNumber && pageNumber < second.text.pageNumber) {
      final text = _getCachedTextOrDelayLoadText(pageNumber, onTextLoaded: () => _invalidate());
      if (text == null) return null;
      return PdfPageTextRange(pageText: text, start: 0, end: text.fullText.length);
    }
    return null;
  }

  @override
  bool get hasSelectedText => _selA != null && _selB != null;

  @override
  Future<List<PdfPageTextRange>> getSelectedTextRanges() async {
    _updateTextCachePins();
    final a = _selA;
    final b = _selB;
    if (a == null || b == null) {
      return [];
    }
    final selections = <PdfPageTextRange>[];
    final result = await _visitSelectedTextRanges(a, b, selections.add);
    return result == _SelectedTextVisitResult.invalid ? [] : selections;
  }

  /// Reads the captured selection one page at a time, without retaining intermediate geometry.
  Future<_SelectedTextVisitResult> _visitSelectedTextRanges(
    PdfTextSelectionPoint a,
    PdfTextSelectionPoint b,
    void Function(PdfPageTextRange range) visit,
  ) async {
    final document = _document;
    final generation = _documentGeneration;
    if (document == null) return _SelectedTextVisitResult.invalid;
    final first = a.text.pageNumber < b.text.pageNumber ? a : b;
    final second = a.text.pageNumber < b.text.pageNumber ? b : a;
    var contentChanged = false;
    var isComplete = true;
    void invalidateCopy(PdfDocumentPageStatusChangedEvent event) {
      if (second.text.pageNumber > document.pages.length ||
          event.changes.keys.any((page) => page >= first.text.pageNumber && page <= second.text.pageNumber)) {
        contentChanged = true;
      }
    }

    // Use the existing event subscription: a new subscription can replay older page changes.
    _textCopyInvalidators.add(invalidateCopy);
    bool isCurrentDocument() =>
        mounted &&
        generation == _documentGeneration &&
        !contentChanged &&
        second.text.pageNumber <= document.pages.length;
    try {
      if (first.text.pageNumber == second.text.pageNumber) {
        visit(a.text.getRangeFromAB(a.index, b.index));
      } else {
        visit(first.text.getRangeFromAB(first.index, first.text.charRects.length - 1));
        for (var i = first.text.pageNumber + 1; i < second.text.pageNumber; i++) {
          if (!isCurrentDocument()) return _SelectedTextVisitResult.invalid;
          final text = await _loadTextAsync(i, allowHidden: true);
          if (!isCurrentDocument()) return _SelectedTextVisitResult.invalid;
          if (text == null) {
            isComplete = false;
            continue;
          }
          if (text.fullText.isEmpty) continue;
          visit(text.getRangeFromAB(0, text.charRects.length - 1));
        }
        visit(second.text.getRangeFromAB(0, second.index));
      }
      if (!isCurrentDocument()) return _SelectedTextVisitResult.invalid;
      return isComplete ? _SelectedTextVisitResult.complete : _SelectedTextVisitResult.incomplete;
    } finally {
      _textCopyInvalidators.remove(invalidateCopy);
    }
  }

  /// The selected ranges from the text cache, or null if the text of a page between the ends is not cached.
  List<PdfPageTextRange>? _selectedTextRangesIfLoaded() {
    final a = _selA;
    final b = _selB;
    if (a == null || b == null) {
      return [];
    }
    final first = a.text.pageNumber < b.text.pageNumber ? a : b;
    final second = a.text.pageNumber < b.text.pageNumber ? b : a;
    if (first.text.pageNumber == second.text.pageNumber) {
      return [a.text.getRangeFromAB(a.index, b.index)];
    }
    final selections = <PdfPageTextRange>[first.text.getRangeFromAB(first.index, first.text.charRects.length - 1)];

    for (var i = first.text.pageNumber + 1; i < second.text.pageNumber; i++) {
      final text = _textCache?.get(i);
      if (text == null) return null;
      if (text.fullText.isEmpty) continue;
      selections.add(text.getRangeFromAB(0, text.charRects.length - 1));
    }

    selections.add(second.text.getRangeFromAB(0, second.index));
    return selections;
  }

  @override
  Future<String> getSelectedText() async {
    _updateTextCachePins();
    final a = _selA;
    final b = _selB;
    if (a == null || b == null) return '';
    final snapshot = _selectedTextSnapshot;
    if (snapshot != null && snapshot.a == a && snapshot.b == b) return snapshot.text;
    final generation = _documentGeneration;
    final chunks = <String>[];
    final result = await _visitSelectedTextRanges(a, b, (range) => chunks.add(range.text));
    if (result == _SelectedTextVisitResult.invalid) return '';
    final text = chunks.join();
    // A pending copy still returns its captured selection, but must not replace a newer selection's text.
    if (result == _SelectedTextVisitResult.complete && generation == _documentGeneration && a == _selA && b == _selB) {
      _selectedTextSnapshot = (a: a, b: b, text: text);
    }
    return text;
  }

  @override
  String? get selectedTextIfLoaded {
    final snapshot = _selectedTextSnapshot;
    if (snapshot != null && snapshot.a == _selA && snapshot.b == _selB) return snapshot.text;
    final selections = _selectedTextRangesIfLoaded();
    if (selections == null) return null;
    final text = _joinSelectedText(selections);
    final a = _selA;
    final b = _selB;
    if (a != null && b != null) _selectedTextSnapshot = (a: a, b: b, text: text);
    return text;
  }

  static String _joinSelectedText(List<PdfPageTextRange> selections) => selections.map((e) => e.text).join();

  @override
  bool get isTextSelectionEnabled => widget.params.textSelectionParams?.enabled ?? true;

  @override
  bool get isCopyAllowed => _document!.permissions?.allowsCopying != false;

  @override
  bool get isSelectingAllText => _isSelectingAllText;

  @override
  Future<void> selectAllText() async {
    if (_document!.pages.isEmpty || _layout == null) return;
    PdfPageText? first;
    for (var i = 1; i <= _document!.pages.length; i++) {
      final text = await _loadTextAsync(i);
      if (text == null || text.fullText.isEmpty) continue;
      first = text;
      break;
    }
    PdfPageText? last;
    for (var i = _document!.pages.length; i >= 1; i--) {
      final text = await _loadTextAsync(i);
      if (text == null || text.fullText.isEmpty) continue;
      last = text;
      break;
    }

    if (first != null && last != null) {
      _selA = _findTextAndIndexForPoint(
        first.charRects.first.center.toOffsetInDocument(
          page: _document!.pages[first.pageNumber - 1],
          pageRect: _layout!.pageLayouts[first.pageNumber - 1],
        ),
      );
      _selB = _findTextAndIndexForPoint(
        last.charRects.last.center.toOffsetInDocument(
          page: _document!.pages[last.pageNumber - 1],
          pageRect: _layout!.pageLayouts[last.pageNumber - 1],
        ),
      );
    } else {
      _selA = _selB = null;
    }
    _textSelA = _textSelB = null;
    _contextMenuDocumentPosition = null;
    _selPartLastMoved = _TextSelectionPart.none;
    _isSelectingAllText = true;
    _updateTextSelection();
  }

  @override
  Future<void> selectWord(Offset offset, {PointerDeviceKind? deviceKind}) async {
    for (final i in _pageLayoutIndex!.containing(offset)) {
      final pageRect = _layout!.pageLayouts[i];
      if (!pageRect.contains(offset)) {
        continue;
      }

      final text = await _loadTextAsync(i + 1);
      if (text == null || text.fullText.isEmpty) {
        continue;
      }
      final page = _document!.pages[i];
      final point = offset
          .translate(-pageRect.left, -pageRect.top)
          .toPdfPoint(page: page, scaledPageSize: pageRect.size);
      final f = text.fragments.firstWhereOrNull((f) => f.bounds.containsPoint(point));
      if (f == null) {
        continue;
      }
      final range = PdfPageTextRange(pageText: text, start: f.index, end: f.end);
      final selectionRect = f.bounds.toRectInDocument(page: page, pageRect: pageRect);
      _selA = PdfTextSelectionPoint(text, f.index);
      _selB = PdfTextSelectionPoint(text, f.end - 1);
      _textSelA = PdfTextSelectionAnchor(
        selectionRect,
        range.pageText.getFragmentForTextIndex(range.start)?.direction ?? PdfTextDirection.ltr,
        PdfTextSelectionAnchorType.a,
        text,
        _selA!.index,
      );
      _textSelB = _textSelA!.copyWith(type: PdfTextSelectionAnchorType.b, index: _selB!.index);
      _textSelectAnchor = Offset(_txController.value.x, _txController.value.y);
      break;
    }

    _selPartMoving = _TextSelectionPart.none;
    _selPartLastMoved = _TextSelectionPart.b;
    _isSelectingAllText = false;
    _selectionPointerDeviceKind = deviceKind;
    _contextMenuDocumentPosition = null;
    _isSelectingAWord = true;
    _notifyTextSelectionChange();
  }

  Future<bool> _copyTextSelection() async {
    final document = _document;
    if (document == null || document.permissions?.allowsCopying == false) return false;
    final text = await getSelectedText();
    if (!mounted || document != _document || text.isEmpty) return false;
    setClipboardData(text);
    return true;
  }

  @override
  Future<bool> copyTextSelection() async {
    final a = _selA;
    final b = _selB;
    final result = await _copyTextSelection();
    if (result && mounted && a == _selA && b == _selB) _clearTextSelections();
    return result;
  }

  @override
  Offset? offsetToLocal(BuildContext context, Offset? position) {
    if (position == null) return null;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null) return null;
    final global = _documentToGlobal(position);
    if (global == null) return null;
    return renderBox.globalToLocal(global);
  }

  @override
  Rect? rectToLocal(BuildContext context, Rect? rect) {
    if (rect == null) return null;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null) return null;
    final globalTopLeft = _documentToGlobal(rect.topLeft);
    final globalBottomRight = _documentToGlobal(rect.bottomRight);
    if (globalTopLeft == null || globalBottomRight == null) return null;
    return Rect.fromPoints(renderBox.globalToLocal(globalTopLeft), renderBox.globalToLocal(globalBottomRight));
  }

  @override
  Offset? offsetToDocument(BuildContext context, Offset? position) {
    if (position == null) return null;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null) return null;
    final global = renderBox.localToGlobal(position);
    return _globalToDocument(global);
  }

  @override
  Rect? rectToDocument(BuildContext context, Rect? rect) {
    if (rect == null) return null;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null) return null;
    final globalTopLeft = renderBox.localToGlobal(rect.topLeft);
    final globalBottomRight = renderBox.localToGlobal(rect.bottomRight);
    final docTopLeft = _globalToDocument(globalTopLeft);
    final docBottomRight = _globalToDocument(globalBottomRight);
    if (docTopLeft == null || docBottomRight == null) return null;
    return Rect.fromPoints(docTopLeft, docBottomRight);
  }

  @override
  PdfViewerCoordinateConverter get doc2local => this;

  void forceRepaintAllPageImages() {
    _imageCache.cancelAllPendingRenderings();
    _magnifierImageCache.cancelAllPendingRenderings();
    _imageCache.releaseAllImages();
    _magnifierImageCache.releaseAllImages();
    _invalidate();
  }
}
