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
        final metadataOnly = status is PdfPageStatusModified && !status.isContentChanged;
        _imageCache.makeCacheImageForPageDirty(change.key, page: metadataOnly ? status.page : null);
        _magnifierImageCache.makeCacheImageForPageDirty(change.key, page: metadataOnly ? status.page : null);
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
                            onTrackpadScroll: _onTrackpadScroll,
                            boundaryRectProvider: widget.params.scrollPhysics == null
                                ? null
                                : _scrollPhysicsBoundaryRect,
                            maxScale: _layoutMetrics.maxScale,
                            minScale: _layoutMetrics.minScale,
                            panAxis: widget.params.panAxis,
                            panEnabled: widget.params.panEnabled,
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
                              onLongPressStart: (d) =>
                                  _handleGeneralTap(d.globalPosition, PdfViewerGeneralTapType.longPress),
                              onSecondaryTapUp: (d) =>
                                  _handleGeneralTap(d.globalPosition, PdfViewerGeneralTapType.secondaryTap),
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
                        if (_initialized && shouldBuildTextSemantics) ..._buildPageSemanticsWidgets(context),
                        if (_initialized && _canvasLinkPainter.isLaidUnderPageOverlays)
                          ExcludeSemantics(child: _canvasLinkPainter.linkHandlingOverlay(viewSize)),
                        if (_initialized) ..._buildPageOverlayWidgets(context),
                        if (_initialized && _canvasLinkPainter.isLaidOverPageOverlays)
                          ExcludeSemantics(child: _canvasLinkPainter.linkHandlingOverlay(viewSize)),
                        if (_initialized && widget.params.viewerOverlayBuilder != null)
                          ...widget.params.viewerOverlayBuilder!(context, viewSize, _canvasLinkPainter._handleLinkTap),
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
      Future.microtask(() {
        if (!mounted || documentGeneration != _documentGeneration || _controller?.isReady != true) {
          return;
        }

        if (Pdfrx.debugLazyLoading) {
          pdfrxLazyLog(
            '#$_viewerInstanceId INIT first layout -- will jump to the initial page. '
            'If this appears mid-session, something reset the viewer.',
          );
        }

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

        if (_pageNumber! <= _layout!.pageLayouts.length) {
          unawaited(_goToPage(pageNumber: _pageNumber!, duration: Duration.zero));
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
    if (!mounted || !_settlePending || paging == null || !widget.params.isVisible) return;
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

  /// View rect and zoom when the current gesture started; used by [_turnPageOnInteractionEnd].
  Rect? _interactionStartRect;
  double? _interactionStartZoom;

  /// In paged mode ([PdfViewerParams.paging]), zoomed in so that the current spread is larger than the
  /// view: the index of that spread. While set, user panning stops at the spread's edges (see
  /// [_calcOverscroll]); programmatic moves ([_goTo]) and the settle snap clear it.
  int? _confinedSpread;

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
  Timer? _wheelBurstTimer;

  /// How the current wheel burst is handled: true to turn pages, false to scroll within a zoomed-in
  /// spread (the burst did not start at its edge), null if not decided yet.
  bool? _wheelBurstTurns;

  /// Mouse wheel: the spread the current burst has turned to (notches during the turn animation turn
  /// further from it), and the delta accumulated towards the next turn.
  int? _wheelTargetSpread;
  double _wheelAccumulated = 0;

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

  /// Whether a scroll by an external widget is in progress; see [PdfViewerController.beginUserScroll].
  bool _isUserScrolling = false;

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

  /// Last page number that is explicitly requested to go to.
  int? _gotoTargetPageNumber;

  /// Moves the running navigation animation from the given previous layout to the current one, or null if no
  /// such animation runs.
  void Function(PdfPageLayout oldLayout)? _retargetNavigation;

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

  /// What the latest paint of [_imageCache] drew for the pages intersecting the viewport.
  _PaintedVisiblePages? _paintedVisiblePages;

  /// The [PdfDocumentRef.key] that [_document] was loaded for.
  ///
  /// After [PdfViewer.documentRef] changes, the previous document stays attached until the new one is resolved
  /// asynchronously; it must not be reported as ready meanwhile.
  Object? _documentRefKey;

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

  /// Last logged extent/unmeasured/white tuple, to keep the trace to changes.
  String? _lastExtentSignature;

  /// Visible work may exceed the budget unless other visible work already does; a prefetch never holds it back.
  bool get _onlyPrefetchesPending => _imageBudget.pendingBytes <= _imageBudget.speculativePendingBytes;

  /// The last movement of the viewport, so that prefetch serves the pages ahead of the reader first.
  Offset _readingDirection = Offset.zero;
  Offset? _directionAnchor;
  double? _directionZoom;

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
      if (mounted && widget.params.isVisible && !cancellationToken.isCanceled) {
        _recordRenderFailure(cache.partialRenderFailures, page.pageNumber, region);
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

  bool _ignoresWheelDelta(PointerScrollEvent event) =>
      HardwareKeyboard.instance.isControlPressed && !widget.params.scaleEnabled;

  void _onWheelDelta(PointerScrollEvent event) {
    if (_ignoresWheelDelta(event)) {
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
    _selA = _findTextAndIndexForPoint(_globalToDocument(details.globalPosition));
    _selB = null;
    _updateTextSelection();
    _requestFocus();
  }

  void _onTextPanUpdate(DragUpdateDetails details) {
    _updateTextSelectRectTo(_globalToDocument(details.globalPosition));
    _selectionPointerDeviceKind = _pointerDeviceKind;
  }

  void _onTextPanEnd(DragEndDetails details) {
    _updateTextSelectRectTo(_globalToDocument(details.globalPosition));
    _selPartMoving = _TextSelectionPart.none;
    _isSelectingAllText = false;
    _invalidate();
  }

  void _updateTextSelectRectTo(Offset? panTo) {
    if (_selPartMoving != _TextSelectionPart.free) return;
    final to = _findTextAndIndexForPoint(panTo);
    if (to != null) {
      _selB = to;
      _updateTextSelection();
    }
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
  PdfTextSelectionPoint? _findTextAndIndexForPoint(Offset? point, {double hitTestMargin = 8}) {
    if (point == null) return null;
    for (final pageIndex in _pageLayoutIndex!.containing(point)) {
      final pageRect = _layout!.pageLayouts[pageIndex];
      if (!pageRect.contains(point)) {
        continue;
      }
      final page = _document!.pages[pageIndex];
      final text = _getCachedTextOrDelayLoadText(pageIndex + 1, onTextLoaded: () => _updateTextSelection());
      if (text == null) continue;
      final pt = point.translate(-pageRect.left, -pageRect.top).toPdfPoint(page: page, scaledPageSize: pageRect.size);
      final index = _textSelectionIndexes.forText(text).nearest(text.charRects, pt, maximumDistance: hitTestMargin);
      if (index != null) return PdfTextSelectionPoint(text, index);
    }
    return null;
  }

  void _notifyTextSelectionChange() {
    _onSelectionChange();
    _invalidate();
  }

  Rect? _anchorARect;
  Rect? _anchorBRect;
  Rect? _magnifierRect;
  Rect? _previousMagnifierRect;
  bool _isMagnifierVisible = false;
  Rect? _contextMenuRect;
  _TextSelectionPart _hoverOn = _TextSelectionPart.none;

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
