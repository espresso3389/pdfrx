import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';

import '../pdf_document_ref.dart';
import '../pdfrx_flutter.dart';

/// A widget that loads PDF document.
///
/// The following fragment shows how to display a PDF document from an asset:
///
/// ```dart
/// PdfDocumentViewBuilder.asset(
///   'assets/sample.pdf',
///   builder: (context, document) => ListView.builder(
///     itemCount: document?.pages.length ?? 0,
///     itemBuilder: (context, index) {
///       return Container(
///         margin: const EdgeInsets.all(8),
///         height: 240,
///         child: Column(
///           children: [
///             SizedBox(
///               height: 220,
///               child: PdfPageView(
///                 document: document,
///                 pageNumber: index + 1,
///               ),
///             ),
///             Text('${index + 1}'),
///           ],
///         ),
///       );
///     },
///   ),
/// ),
/// ```
class PdfDocumentViewBuilder extends StatefulWidget {
  /// Creates a widget that loads PDF document.
  const PdfDocumentViewBuilder({
    required this.documentRef,
    required this.builder,
    this.loadingBuilder,
    this.errorBuilder,
    super.key,
  });

  /// Creates a widget that loads PDF document from an asset.
  ///
  /// - [assetName] is the name of the asset.
  /// - [builder] is the builder that builds the widget tree with the PDF document.
  /// - [loadingBuilder] is the builder that builds the loading widget.
  /// - [errorBuilder] is the builder that builds the error widget on error.
  /// - [passwordProvider] is the provider for the password of the PDF document.
  /// - [firstAttemptByEmptyPassword] indicates whether to try to open the document with an empty password first.
  /// - [useProgressiveLoading] indicates whether to use progressive loading.
  /// - [autoDispose] indicates whether to automatically dispose the document when the widget is disposed.
  ///
  /// Returns the created widget.
  PdfDocumentViewBuilder.asset(
    String assetName, {
    required this.builder,
    this.loadingBuilder,
    this.errorBuilder,
    super.key,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    bool autoDispose = true,
  }) : documentRef = PdfDocumentRefAsset(
         assetName,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
         autoDispose: autoDispose,
       );

  /// Creates a widget that loads PDF document from a file.
  ///
  /// - [filePath] is the path of the file.
  /// - [builder] is the builder that builds the widget tree with the PDF document.
  /// - [loadingBuilder] is the builder that builds the loading widget.
  /// - [errorBuilder] is the builder that builds the error widget on error.
  /// - [passwordProvider] is the provider for the password of the PDF document.
  /// - [firstAttemptByEmptyPassword] indicates whether to try to open the document with an empty password first.
  /// - [useProgressiveLoading] indicates whether to use progressive loading.
  /// - [autoDispose] indicates whether to automatically dispose the document when the widget is disposed.
  ///
  /// Returns the created widget.
  PdfDocumentViewBuilder.file(
    String filePath, {
    required this.builder,
    this.loadingBuilder,
    this.errorBuilder,
    super.key,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    bool autoDispose = true,
  }) : documentRef = PdfDocumentRefFile(
         filePath,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
         autoDispose: autoDispose,
       );

  /// Creates a widget that loads PDF document from a URI.
  ///
  /// - [uri] is the URI of the PDF document.
  /// - [builder] is the builder that builds the widget tree with the PDF document.
  /// - [loadingBuilder] is the builder that builds the loading widget.
  /// - [errorBuilder] is the builder that builds the error widget on error.
  /// - [passwordProvider] is the provider for the password of the PDF document.
  /// - [firstAttemptByEmptyPassword] indicates whether to try to open the document with an empty password first.
  /// - [useProgressiveLoading] indicates whether to use progressive loading.
  /// - [autoDispose] indicates whether to automatically dispose the document when the widget is disposed.
  ///
  /// Returns the created widget.
  PdfDocumentViewBuilder.uri(
    Uri uri, {
    required this.builder,
    this.loadingBuilder,
    this.errorBuilder,
    super.key,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    bool autoDispose = true,
    bool preferRangeAccess = false,
    Map<String, String>? headers,
    bool withCredentials = false,
  }) : documentRef = PdfDocumentRefUri(
         uri,
         passwordProvider: passwordProvider,
         firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
         useProgressiveLoading: useProgressiveLoading,
         autoDispose: autoDispose,
         preferRangeAccess: preferRangeAccess,
         headers: headers,
         withCredentials: withCredentials,
       );

  /// The reference to the PDF document.
  ///
  /// References with equal [PdfDocumentRef.key] values keep the current load and document across rebuilds.
  /// To reload the same source explicitly, call `documentRef.resolveListenable().load(forceReload: true)`,
  /// or use a different resource key.
  final PdfDocumentRef documentRef;

  /// The builder that builds the widget tree with the PDF document.
  final PdfDocumentViewBuilderFunction builder;

  /// The builder that builds the loading widget.
  final WidgetBuilder? loadingBuilder;

  /// The builder that builds the error widget on error.
  final PdfDocumentViewBuilderErrorBuilder? errorBuilder;

  @override
  State<PdfDocumentViewBuilder> createState() => _PdfDocumentViewBuilderState();
}

/// A function that builds a widget tree when an error occurs while loading the PDF document.
///
/// [context] is the build context.
/// [error] is the error that occurred.
/// [stackTrace] is the stack trace of the error, which may be null.
typedef PdfDocumentViewBuilderErrorBuilder = Widget Function(
  BuildContext context,
  Object error,
  StackTrace? stackTrace,
);

class _PdfDocumentViewBuilderState extends State<PdfDocumentViewBuilder> {
  late PdfDocumentListenable _listenable;
  StreamSubscription<PdfDocumentEvent>? _updateSubscription;
  PdfDocument? _document;

  @override
  void initState() {
    super.initState();
    pdfrxFlutterInitialize();
    _listenable = widget.documentRef.resolveListenable();
    _listenable
      ..addListener(_onDocumentChanged)
      ..load();
    _onDocumentChanged();
  }

  @override
  void didUpdateWidget(covariant PdfDocumentViewBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.documentRef.key != oldWidget.documentRef.key) {
      _listenable.removeListener(_onDocumentChanged);
      _listenable = widget.documentRef.resolveListenable();
      _listenable
        ..addListener(_onDocumentChanged)
        ..load();
      _onDocumentChanged();
    }
  }

  @override
  void dispose() {
    _updateSubscription?.cancel();
    _listenable.removeListener(_onDocumentChanged);
    super.dispose();
  }

  void _onDocumentChanged() {
    if (mounted) {
      final document = _listenable.document;
      if (!identical(document, _document)) {
        _updateSubscription?.cancel();
        _document = document;
        _updateSubscription = document?.events.listen((event) {
          if (mounted && identical(_document, document) && event.type == PdfDocumentEventType.pageStatusChanged) {
            setState(() {});
          }
        });
        document?.loadPagesProgressively();
      }
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final listenable = _listenable;

    // Handle error
    if (listenable.error != null && widget.errorBuilder != null) {
      return widget.errorBuilder!(context, listenable.error!, listenable.stackTrace);
    }

    // Handle loading
    if (listenable.document == null && widget.loadingBuilder != null) {
      return widget.loadingBuilder!(context);
    }

    // Render document
    return widget.builder(context, listenable.document);
  }
}

/// A function that builds a widget tree with the PDF document.
typedef PdfDocumentViewBuilderFunction = Widget Function(BuildContext context, PdfDocument? document);

/// Function to calculate the size of the page based on the size of the widget.
///
/// [biggestSize] is the size of the widget.
/// [page] is the page to be displayed.
/// [rotationOverride] is the rotation to override the page rotation.
///
/// The function returns the size of the page.
typedef PdfPageViewSizeCallback = Size Function(Size biggestSize, PdfPage page, PdfPageRotation? rotationOverride);

/// Function to build a widget that wraps the page image.
///
/// It is often used to decorate the page image with a border or a shadow,
/// to set the page background color, etc.
///
/// [context] is the build context.
/// [pageSize] is the size of the page.
/// [page] is the page to be displayed.
/// [pageImage] is the page image; it is null if the page is not rendered yet.
/// The image size may be different from [pageSize] because of the screen DPI
/// or some other reasons.
typedef PdfPageViewDecorationBuilder = Widget Function(
  BuildContext context,
  Size pageSize,
  PdfPage page,
  RawImage? pageImage,
);

/// A widget that displays a page of a PDF document.
///
/// Obsolete renders are discarded when the page, its content, rotation, or
/// requested size changes. A failed or null render can retry on a later rebuild;
/// failures do not schedule an automatic retry loop.
class PdfPageView extends StatefulWidget {
  const PdfPageView({
    required this.document,
    required this.pageNumber,
    this.rotationOverride,
    this.maximumDpi = 300,
    this.alignment = Alignment.center,
    this.decoration,
    this.backgroundColor,
    this.pageSizeCallback,
    this.decorationBuilder,
    this.darkMode,
    this.renderScale = 1.0,
    super.key,
  });

  /// The PDF document.
  final PdfDocument? document;

  /// The page number to be displayed. (The first page is 1).
  final int pageNumber;

  /// The rotation to override the page rotation.
  final PdfPageRotation? rotationOverride;

  /// The maximum DPI of the page image. The default value is 300.
  ///
  /// The value is used to limit the actual image size to avoid excessive memory usage.
  final double maximumDpi;

  /// The alignment of the page image within the widget.
  final AlignmentGeometry alignment;

  /// The decoration of the page image.
  ///
  /// To disable the default drop-shadow, set [decoration] to `BoxDecoration(color: Colors.white)` or such.
  final Decoration? decoration;

  /// The background color of the page.
  final Color? backgroundColor;

  /// The callback to calculate the size of the page based on the size of the widget.
  final PdfPageViewSizeCallback? pageSizeCallback;

  /// The builder to build a widget that wraps the page image.
  ///
  /// It replaces the default decoration builder such as background color
  /// and drop-shadow.
  final PdfPageViewDecorationBuilder? decorationBuilder;

  /// Optional dark-mode rendering settings applied when rendering the page.
  final PdfDarkModeSettings? darkMode;

  /// Multiplier applied to the target render resolution (default `1.0`).
  final double renderScale;

  @override
  State<PdfPageView> createState() => _PdfPageViewState();
}

class _PdfPageViewState extends State<PdfPageView> {
  ui.Image? _image;
  Size? _pageSize;
  ({PdfPage page, Size size, PdfPageRotation? rotation, PdfDarkModeSettings? darkMode})? _imageKey;
  ({PdfPage page, Size size, PdfPageRotation? rotation, PdfDarkModeSettings? darkMode})? _requestKey;
  int _renderGeneration = 0;
  PdfPageRenderCancellationToken? _cancellationToken;
  StreamSubscription<PdfDocumentEvent>? _eventSubscription;

  @override
  void initState() {
    super.initState();
    _subscribeToDocumentEvents();
  }

  @override
  void dispose() {
    _eventSubscription?.cancel();
    _clearCache(refresh: false);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant PdfPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.document != oldWidget.document ||
        widget.pageNumber != oldWidget.pageNumber ||
        widget.rotationOverride != oldWidget.rotationOverride ||
        widget.darkMode != oldWidget.darkMode) {
      _clearCache();
      _subscribeToDocumentEvents();
    }
  }

  void _clearCache({bool refresh = true}) {
    _renderGeneration++;
    _image?.dispose();
    _image = null;
    _pageSize = null;
    _imageKey = null;
    _requestKey = null;
    _cancellationToken?.cancel();
    _cancellationToken = null;
    if (refresh && mounted) {
      setState(() {});
    }
  }

  void _subscribeToDocumentEvents() {
    _eventSubscription?.cancel();
    _eventSubscription = widget.document?.events.listen((event) {
      if (event is PdfDocumentPageStatusChangedEvent) {
        if (event.changes.keys.contains(widget.pageNumber)) {
          _clearCache();
        }
      }
    });
  }

  Widget _defaultDecorationBuilder(BuildContext context, Size pageSize, PdfPage page, RawImage? pageImage) {
    return Align(
      alignment: widget.alignment,
      child: AspectRatio(
        aspectRatio: pageSize.width / pageSize.height,
        child: Stack(
          children: [
            Container(
              decoration:
                  widget.decoration ??
                  BoxDecoration(
                    color: pageImage == null
                        ? widget.backgroundColor ??
                              (widget.darkMode != null
                                  ? Color(
                                      (widget.darkMode!.toneCurve ?? PdfDarkModeToneCurve.invertedLightness).paperColor,
                                    )
                                  : Colors.white)
                        : Colors.transparent,
                    boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 4, offset: Offset(2, 2))],
                  ),
            ),
            ?pageImage,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final query = MediaQuery.of(context);
        _updateImage(constraints.biggest * query.devicePixelRatio * widget.renderScale);

        if (_pageSize != null) {
          final decorationBuilder = widget.decorationBuilder ?? _defaultDecorationBuilder;
          final scale = min(constraints.maxWidth / _pageSize!.width, constraints.maxHeight / _pageSize!.height);
          return decorationBuilder(
            context,
            _pageSize!,
            widget.document!.pages[widget.pageNumber - 1],
            _image != null
                ? RawImage(
                    image: _image,
                    width: _pageSize!.width * scale,
                    height: _pageSize!.height * scale,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.high,
                  )
                : null,
          );
        }
        return const SizedBox();
      },
    );
  }

  Future<void> _updateImage(Size size) async {
    final document = widget.document;
    if (document == null || widget.pageNumber < 1 || widget.pageNumber > document.pages.length || size.isEmpty) {
      _clearCache(refresh: false);
      return;
    }
    final page = document.pages[widget.pageNumber - 1];

    final Size pageSize;
    if (widget.pageSizeCallback != null) {
      pageSize = widget.pageSizeCallback!(size, page, widget.rotationOverride);
    } else {
      final swapWH = ((widget.rotationOverride ?? page.rotation).index - page.rotation.index) & 1 == 1;
      final w = swapWH ? page.height : page.width;
      final h = swapWH ? page.width : page.height;

      final scale = min(widget.maximumDpi / 72, min(size.width / w, size.height / h));
      pageSize = Size(w * scale, h * scale);
    }

    if (pageSize.isEmpty || !pageSize.isFinite) {
      _clearCache(refresh: false);
      return;
    }
    _pageSize = pageSize;
    final key = (page: page, size: pageSize, rotation: widget.rotationOverride, darkMode: widget.darkMode);
    if (key == _requestKey || (key == _imageKey && _requestKey == null)) return;

    final generation = ++_renderGeneration;
    _cancellationToken?.cancel();
    _cancellationToken = null;
    _requestKey = null;
    // Returning to the displayed size only needs to cancel the obsolete request.
    if (key == _imageKey) return;

    final cancellationToken = page.createCancellationToken();
    _cancellationToken = cancellationToken;
    _requestKey = key;
    try {
      final newImage = await page.renderForDisplay(
        fullWidth: pageSize.width,
        fullHeight: pageSize.height,
        rotationOverride: key.rotation,
        darkMode: key.darkMode,
        cancellationToken: cancellationToken,
      );
      if (newImage == null) return;
      if (!mounted || generation != _renderGeneration || cancellationToken.isCanceled) {
        newImage.dispose();
        return;
      }
      _image?.dispose();
      _image = newImage;
      _imageKey = key;
      setState(() {});
    } catch (e) {
      if (mounted && generation == _renderGeneration) {
        developer.log('Error creating image: $e');
      }
    } finally {
      // Only this request can release its pending state. Null and failure leave
      // no successful key, allowing a later rebuild to retry without busy looping.
      if (generation == _renderGeneration) {
        _requestKey = null;
        _cancellationToken = null;
      }
    }
  }
}
