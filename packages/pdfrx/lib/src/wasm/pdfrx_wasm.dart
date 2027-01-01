import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui_web' as ui_web;

import 'package:crypto/crypto.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';
// ignore: implementation_imports
import 'package:pdfrx_engine/src/font_environment.dart';
// ignore: implementation_imports
import 'package:pdfrx_engine/src/pdf_page_proxies.dart';
// ignore: implementation_imports
import 'package:pdfrx_engine/src/pdf_structure.dart' show resolvePdfiumStructure;
import 'package:rxdart/rxdart.dart';
import 'package:synchronized/extension.dart';
import 'package:web/web.dart' as web;

/// The PDFium WASM communicator object
@JS('PdfiumWasmCommunicator')
extension type _PdfiumWasmCommunicator(JSObject _) implements JSObject {
  /// Sends a command to the worker and returns a promise
  @JS('sendCommand')
  external JSPromise<JSAny?> sendCommand([String command, JSAny? parameters, JSArray<JSAny>? transfer]);

  /// Allocates a worker-local render ID that stays unique across Dart hot restarts.
  external int allocateRenderId();

  /// Registers a callback function and returns its ID
  @JS('registerCallback')
  external int registerCallback(JSFunction callback);

  /// Unregisters a callback by its ID
  @JS('unregisterCallback')
  external void unregisterCallback(int callbackId);
}

/// Get the global PdfiumWasmCommunicator instance
@JS('PdfiumWasmCommunicator')
external _PdfiumWasmCommunicator get _pdfiumWasmCommunicator;

/// A handle to a registered callback that can be unregistered
class _PdfiumWasmCallback {
  _PdfiumWasmCallback.register(JSFunction callback)
    : id = _pdfiumWasmCommunicator.registerCallback(callback),
      _communicator = _pdfiumWasmCommunicator;

  final int id;
  final _PdfiumWasmCommunicator _communicator;

  void unregister() {
    _communicator.unregisterCallback(id);
  }
}

Future<Map<Object?, dynamic>> _sendCommand(
  String command, {
  Map<Object?, dynamic>? parameters,
  JSArray<JSAny>? transfer,
}) async {
  final result = await _pdfiumWasmCommunicator.sendCommand(command, parameters?.jsify(), transfer).toDart;
  return (result.dartify()) as Map<Object?, dynamic>;
}

/// Like [_sendCommand], but moves [property] out of the result before `dartify()`, which only handles plain data.
Future<(Map<Object?, dynamic>, T?)> _sendCommandTaking<T extends JSAny>(
  String command,
  String property, {
  Map<Object?, dynamic>? parameters,
}) async {
  final result = (await _pdfiumWasmCommunicator.sendCommand(command, parameters?.jsify(), null).toDart)! as JSObject;
  final taken = result.getProperty<T?>(property.toJS);
  result.delete(property.toJS);
  return (result.dartify() as Map<Object?, dynamic>, taken);
}

/// The URL of the PDFium WASM worker script; pdfium_client.js tries to load worker script from this URL.'
@JS()
external String pdfiumWasmWorkerUrl;

/// [PdfrxEntryFunctions] for PDFium WASM implementation.
class PdfrxEntryFunctionsWasmImpl extends PdfrxEntryFunctions {
  static const _wasmAssetPath = 'packages/pdfrx/assets/';

  /// Default path to the bundled WASM modules.
  static const defaultWasmModulePath = 'assets/$_wasmAssetPath';

  bool _initialized = false;

  @override
  Future<void> init() async {
    if (_initialized) return;
    await synchronized(() async {
      if (_initialized) return;
      Pdfrx.pdfiumWasmModulesUrl ??= _pdfiumWasmModulesUrlFromMetaTag();
      pdfiumWasmWorkerUrl = _getWorkerUrl();
      final script = web.document.createElement('script') as web.HTMLScriptElement
        ..type = 'text/javascript'
        ..charset = 'utf-8'
        ..async = true
        ..type = 'module'
        ..src = _resolveModuleUrl('pdfium_client.js');
      web.document.querySelector('head')!.appendChild(script);
      final completer = Completer();
      final sub1 = script.onLoad.listen((_) => completer.complete());
      final sub2 = script.onError.listen((event) => completer.completeError(event));
      try {
        await completer.future;
      } catch (e) {
        throw StateError('Failed to load pdfium_client.js from ${script.src}: $e');
      } finally {
        await sub1.cancel();
        await sub2.cancel();
      }

      // Send init command to worker with authentication options
      await _sendCommand(
        'init',
        parameters: {
          if (Pdfrx.pdfiumWasmHeaders != null) 'headers': Pdfrx.pdfiumWasmHeaders,
          'withCredentials': Pdfrx.pdfiumWasmWithCredentials,
        },
      );
      _initialized = true;
    });
  }

  @override
  Future<T> suspendPdfiumWorkerDuringAction<T>(FutureOr<T> Function() action) async {
    // We don't share PDFium wasm instance with other libraries, so no need to block calls anyway
    return await action();
  }

  @override
  Future<R> compute<M, R>(FutureOr<R> Function(M message) callback, M message) async {
    throw UnimplementedError('compute() is not implemented for WASM backend.');
  }

  @override
  Future<void> stopBackgroundWorker() async {
    throw UnimplementedError('stopBackgroundWorker() is not implemented for WASM backend.');
  }

  static String? _pdfiumWasmModulesUrlFromMetaTag() {
    final meta = web.document.querySelector('meta[name="pdfium-wasm-module-url"]') as web.HTMLMetaElement?;
    return meta?.content;
  }

  /// Workaround for Cross-Origin-Embedder-Policy restriction on WASM enabled environments
  String _getWorkerUrl() {
    final workerJsUrl = _resolveModuleUrl('pdfium_worker.js');
    final pdfiumWasmUrl = _resolveModuleUrl('pdfium.wasm');
    final content = 'const pdfiumWasmUrl="$pdfiumWasmUrl";importScripts("$workerJsUrl");';
    final blob = web.Blob(
      [content].jsify() as JSArray<web.BlobPart>,
      web.BlobPropertyBag(type: 'application/javascript'),
    );
    return web.URL.createObjectURL(blob);
  }

  /// Resolves a PDFium file from a custom directory or Flutter's asset bundle.
  static String _resolveModuleUrl(String filename) {
    final moduleUrl = Pdfrx.pdfiumWasmModulesUrl;
    if (moduleUrl != null) {
      return _resolveUrl(filename, baseUrl: _resolveUrl(moduleUrl));
    }
    return _resolveUrl(ui_web.assetManager.getAssetUrl('$_wasmAssetPath$filename'));
  }

  /// Resolves the given [relativeUrl] against a base URL to produce an absolute URL.
  ///
  /// The base URL is determined in the following order of preference:
  /// 1. The explicitly provided [baseUrl] parameter.
  /// 2. The `<base href>` tag of the current HTML document (obtained via `ui_web.BrowserPlatformLocation().getBaseHref()`).
  /// 3. The current browser window's URL (`web.window.location.href`).
  static String _resolveUrl(String relativeUrl, {String? baseUrl}) {
    final baseHref = ui_web.BrowserPlatformLocation().getBaseHref();
    return Uri.parse(baseUrl ?? baseHref ?? web.window.location.href).resolveUri(Uri.parse(relativeUrl)).toString();
  }

  @override
  Future<PdfDocument> openAsset(
    String name, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) async {
    if (Pdfrx.loadAsset == null) {
      throw StateError('Pdfrx.loadAsset is not set. Please set it to load assets.');
    }
    final asset = await Pdfrx.loadAsset!(name);
    return await openData(
      asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      useProgressiveLoading: useProgressiveLoading,
      sourceName: 'asset%$name',
      allowDataOwnershipTransfer: true,
    );
  }

  @override
  Future<PdfDocument> openCustom({
    required FutureOr<int> Function(Uint8List buffer, int position, int size) read,
    required int fileSize,
    required String sourceName,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    int? maxSizeToCacheOnMemory,
    void Function()? onDispose,
  }) async {
    throw UnimplementedError('PdfrxEntryFunctionsWasmImpl.openCustom is not implemented.');
  }

  @override
  Future<PdfDocument> openData(
    Uint8List data, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    String? sourceName,
    bool allowDataOwnershipTransfer = false,
    int? maxSizeToCacheOnMemory,
    void Function()? onDispose,
  }) async {
    int? sourceId;
    var callbackCalled = false;
    void disposeCallback() {
      if (callbackCalled) return;
      callbackCalled = true;
      onDispose?.call();
    }

    try {
      await init();
      final resolvedSourceName = sourceName ?? await _sourceNameFromData(data);
      // A subview does not own the surrounding bytes. Copy only that view before
      // cloning/transferring, so unrelated data is neither sent nor detached.
      final input = data.offsetInBytes == 0 && data.lengthInBytes == data.buffer.lengthInBytes
          ? data
          : Uint8List.fromList(data);
      final jsData = input.buffer.toJS;
      final registered = await _sendCommand(
        'registerDocumentData',
        parameters: {'data': jsData},
        transfer: allowDataOwnershipTransfer ? [jsData].toJS : null,
      );
      sourceId = (registered['sourceId'] as num).toInt();
      return await _openByFunc(
        (password) => _sendCommand(
          'loadDocumentFromRegisteredData',
          parameters: {'sourceId': sourceId, 'password': password, 'useProgressiveLoading': useProgressiveLoading},
        ),
        sourceName: resolvedSourceName,
        passwordProvider: passwordProvider,
        firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
        useProgressiveLoading: useProgressiveLoading,
        onDispose: disposeCallback,
      );
    } catch (_) {
      try {
        if (sourceId != null) {
          await _sendCommand('releaseDocumentData', parameters: {'sourceId': sourceId});
        }
      } catch (_) {
        // Preserve the opening error if the worker itself has failed.
      }
      try {
        disposeCallback();
      } catch (_) {
        // Preserve the opening error if the caller's cleanup also fails.
      }
      rethrow;
    }
  }

  /// Generates a pseudo-unique source name for the given data using its SHA-256 hash.
  ///
  /// Web Crypto avoids synchronously hashing a large source on the UI thread.
  /// A supplied source name skips hashing altogether; insecure contexts retain the legacy fallback.
  static Future<String> _sourceNameFromData(Uint8List data) async {
    try {
      final digest = await web.window.crypto.subtle.digest('SHA-256'.toJS, data.toJS).toDart;
      final bytes = (digest! as JSArrayBuffer).toDart.asUint8List();
      return 'data%${bytes.map((value) => value.toRadixString(16).padLeft(2, '0')).join()}';
    } catch (_) {
      return 'data%${sha256.convert(data)}';
    }
  }

  @override
  Future<PdfDocument> openFile(
    String filePath, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) => _openByFunc(
    (password) => _sendCommand(
      'loadDocumentFromUrl',
      parameters: {'url': filePath, 'password': password, 'useProgressiveLoading': useProgressiveLoading},
    ),
    sourceName: 'file%$filePath',
    passwordProvider: passwordProvider,
    firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
    useProgressiveLoading: useProgressiveLoading,
    onDispose: null,
  );

  @override
  Future<PdfDocument> openUri(
    Uri uri, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    PdfDownloadProgressCallback? progressCallback,
    bool preferRangeAccess = false,
    Map<String, String>? headers,
    bool withCredentials = false,
    Duration? timeout,
  }) async {
    _PdfiumWasmCallback? progressCallbackReg;
    void cleanupCallbacks() => progressCallbackReg?.unregister();

    try {
      if (progressCallback != null) {
        await init();
        progressCallbackReg = _PdfiumWasmCallback.register(
          ((int bytesReceived, int bytesTotal) => progressCallback(bytesReceived, bytesTotal)).toJS,
        );
      }

      return await _openByFunc(
        (password) => _sendCommand(
          'loadDocumentFromUrl',
          parameters: {
            'url': uri.toString(),
            'password': password,
            'useProgressiveLoading': useProgressiveLoading,
            if (progressCallbackReg != null) 'progressCallbackId': progressCallbackReg.id,
            'preferRangeAccess': preferRangeAccess,
            'headers': ?headers,
            'withCredentials': withCredentials,
          },
        ),
        sourceName: 'uri%$uri',
        passwordProvider: passwordProvider,
        firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
        useProgressiveLoading: useProgressiveLoading,
        onDispose: cleanupCallbacks,
      );
    } catch (e) {
      cleanupCallbacks();
      rethrow;
    }
  }

  Future<PdfDocument> _openByFunc(
    Future<Map<Object?, dynamic>> Function(String? password) openDocument, {
    required String sourceName,
    required PdfPasswordProvider? passwordProvider,
    required bool firstAttemptByEmptyPassword,
    required bool useProgressiveLoading,
    required void Function()? onDispose,
  }) async {
    await init();

    for (var i = 0; ; i++) {
      final String? password;
      if (firstAttemptByEmptyPassword && i == 0) {
        password = null;
      } else {
        password = await passwordProvider?.call();
        if (password == null) {
          throw const PdfPasswordException('No password supplied by PasswordProvider.');
        }
      }

      final result = await openDocument(password);

      const fpdfErrPassword = 4;
      final errorCode = (result['errorCode'] as num?)?.toInt();
      if (errorCode != null) {
        if (errorCode == fpdfErrPassword) {
          continue;
        }
        throw StateError('Failed to open document: ${result['errorCodeStr']} ($errorCode)');
      }

      return _PdfDocumentWasm._(
        result,
        sourceName: sourceName,
        disposeCallback: onDispose,
        useProgressiveLoading: useProgressiveLoading,
      );
    }
  }

  @override
  Future<PdfDocument> createNew({required String sourceName}) async {
    await init();
    final result = await _sendCommand('createNewDocument');
    final errorCode = (result['errorCode'] as num?)?.toInt();
    if (errorCode != null) {
      throw StateError('Failed to create new document: ${result['errorCodeStr']} ($errorCode)');
    }
    return _PdfDocumentWasm._(result, sourceName: sourceName, disposeCallback: null, useProgressiveLoading: false);
  }

  @override
  Future<PdfDocument> createFromJpegData(
    Uint8List jpegData, {
    required double width,
    required double height,
    required String sourceName,
  }) async {
    await init();
    final jsData = jpegData.buffer.toJS;
    final result = await _sendCommand(
      'createDocumentFromJpegData',
      parameters: {'jpegData': jsData, 'width': width, 'height': height},
      transfer: [jsData].toJS,
    );
    final errorCode = (result['errorCode'] as num?)?.toInt();
    if (errorCode != null) {
      throw StateError('Failed to create document from JPEG data: ${result['errorCodeStr']} ($errorCode)');
    }
    return _PdfDocumentWasm._(result, sourceName: sourceName, disposeCallback: null, useProgressiveLoading: false);
  }

  @override
  Future<void> configureFontEnvironment({String? fontCachePath, List<String> fontPaths = const []}) async {
    await init();
  }

  @override
  Future<void> reloadFonts() async {
    await init();
    await _sendCommand('reloadFonts', parameters: {'dummy': true});
  }

  @override
  Future<void> addFontData({required String face, required Uint8List data, String? resolvedFace}) async {
    await init();
    final jsData = data.buffer.toJS;
    await _sendCommand(
      'addFontData',
      parameters: {'face': face, 'data': jsData, 'resolvedFace': ?resolvedFace},
      transfer: [jsData].toJS,
    );
  }

  @override
  Future<void> addFontFile({required String face, required String filePath, String? resolvedFace}) async {
    // Browser workers cannot synchronously read arbitrary local files.
  }

  @override
  Future<void> clearAllFontData() => changeFontEnvironment(() async {
    await init();
    await _sendCommand('clearAllFontData', parameters: {'dummy': true});
  });

  @override
  PdfrxBackendType get backendType => PdfrxBackendType.pdfiumWasm;
}

class _PdfDocumentWasm extends PdfDocument
    implements PdfPageMetadataLoader, PdfDocumentUpdateBatcher, PdfDocumentFormInfo {
  _PdfDocumentWasm._(
    this.document, {
    required super.sourceName,
    required bool useProgressiveLoading,
    this.disposeCallback,
  }) : permissions = parsePermissions(document),
       formType = _wasmFormTypeFromPdfium((document['formType'] as num?)?.toInt() ?? 0) {
    _openDocuments.add(this);
    _pages = parsePages(this, document['pages'] as List<dynamic>);
    _nativePageCount = _pages.length;
    updateMissingFonts(document['missingFonts']);
    if (!useProgressiveLoading) {
      _notifyDocumentLoadComplete();
    }
  }

  static final _openDocuments = <_PdfDocumentWasm>{};

  void _notifyDocumentLoadComplete() {
    if (!isDisposed && !_documentLoadCompleteNotified) {
      _documentLoadCompleteNotified = true;
      subject.add(PdfDocumentLoadCompleteEvent(this));
    }
  }

  final Map<Object?, dynamic> document;
  final void Function()? disposeCallback;
  @override
  final PdfFormType formType;
  bool isDisposed = false;
  Future<void>? _disposeFuture;
  bool _documentLoadCompleteNotified = false;
  late int _nativePageCount;
  bool _assembling = false;
  int _assemblyRevision = 0;

  Map<String, dynamic> get _workerParameters => {
    'docHandle': document['docHandle'],
    if (document['documentId'] != null) 'documentId': document['documentId'],
  };

  /// Discard late results and cancellation errors from work owned by this document.
  Future<T?> _runIfOpen<T>(Future<T> Function() action, {void Function(T)? onDiscard}) async {
    if (isDisposed) return null;
    try {
      final result = await action();
      if (isDisposed) {
        onDiscard?.call(result);
        return null;
      }
      return result;
    } catch (_) {
      if (isDisposed) return null;
      rethrow;
    }
  }

  final subject = BehaviorSubject<PdfDocumentEvent>();

  @override
  final PdfPermissions? permissions;

  @override
  bool get isEncrypted => permissions != null;

  @override
  Stream<PdfDocumentEvent> get events => subject.stream;

  @override
  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    _openDocuments.remove(this);
    isDisposed = true;
    subject.close();
    try {
      await _sendCommand('closeDocument', parameters: document);
    } finally {
      disposeCallback?.call();
    }
  }

  @override
  bool isIdenticalDocumentHandle(Object? other) {
    return other is _PdfDocumentWasm && other.document['docHandle'] == document['docHandle'];
  }

  @override
  Future<List<PdfOutlineNode>> loadOutline() async {
    final result = await _runIfOpen(() => _sendCommand('loadOutline', parameters: _workerParameters));
    if (result == null) return [];
    final outlineList = result['outline'] as List<dynamic>;
    return outlineList.map((node) => _nodeFromMap(node)).toList();
  }

  static PdfOutlineNode _nodeFromMap(dynamic node) {
    return PdfOutlineNode(
      title: node['title'],
      dest: _pdfDestFromMap(node['dest']),
      children: (node['children'] as List<dynamic>).map((child) => _nodeFromMap(child)).toList(),
    );
  }

  @override
  Future<void> loadPagesProgressively<T>({
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    Duration loadUnitDuration = const Duration(milliseconds: 250),
    int? startPageNumber,
  }) async {
    if (isDisposed) return;
    await synchronized(() async {
      for (;;) {
        if (isDisposed) return;
        final pageIndicesToLoad = _unloadedPageIndicesOrderedFrom(pages, startPageNumber);
        if (pageIndicesToLoad.isEmpty) {
          _notifyDocumentLoadComplete();
          return;
        }
        final pageSnapshot = pages;
        // firstPageIndex/loadedPageIndices are kept for workers that predate pageIndices.
        final firstPageIndex = pageIndicesToLoad.reduce(min);
        final loadedPageIndices = <int>[
          for (var i = firstPageIndex + 1; i < pageSnapshot.length; i++)
            if (pageSnapshot[i].isLoaded) i,
        ];
        final result = await _runIfOpen(
          () => _sendCommand(
            'loadPagesProgressively',
            parameters: {
              ..._workerParameters,
              'firstPageIndex': firstPageIndex,
              'loadedPageIndices': loadedPageIndices,
              'pageIndices': pageIndicesToLoad,
              'loadUnitDuration': loadUnitDuration.inMilliseconds,
            },
          ),
        );
        if (result == null) return;
        final pagesLoaded = parsePages(this, result['pages'] as List<dynamic>);
        final newPages = pages.toList(growable: false);
        for (final page in pagesLoaded) {
          final index = page.pageNumber - 1;
          // A concurrent edit must not become a metadata-only replacement.
          if (index < newPages.length &&
              index < pageSnapshot.length &&
              identical(newPages[index], pageSnapshot[index])) {
            newPages[index] = page;
          }
        }
        _setPages(newPages, isContentChanged: false);
        updateMissingFonts(result['missingFonts']);
        if (pagesLoaded.isEmpty) return;

        final pageCountLoaded = pages.where((page) => page.isLoaded).length;

        if (onPageLoadProgress != null) {
          if (!await onPageLoadProgress(pageCountLoaded, pages.length, data)) {
            if (pages.every((page) => page.isLoaded)) {
              _notifyDocumentLoadComplete();
            }
            // If the callback returns false, stop loading more pages
            return;
          }
        }
      }
    });
  }

  /// Returns the indices of the unloaded pages in [pages], ordered by distance from [startPageNumber] (1-based).
  ///
  /// The order alternates after and before the start page (start, start+1, start-1, start+2, start-2, ...). When
  /// [startPageNumber] is null (or out of range), the order starts from the first page, i.e. plain page order.
  static List<int> _unloadedPageIndicesOrderedFrom(List<PdfPage> pages, int? startPageNumber) {
    final pageCount = pages.length;
    final startIndex = startPageNumber == null ? 0 : min(max(startPageNumber - 1, 0), max(pageCount - 1, 0));
    final indices = <int>[];
    void addIfUnloaded(int index) {
      if (index >= 0 && index < pageCount && !pages[index].isLoaded) indices.add(index);
    }

    addIfUnloaded(startIndex);
    for (var distance = 1; startIndex + distance < pageCount || startIndex - distance >= 0; distance++) {
      addIfUnloaded(startIndex + distance);
      addIfUnloaded(startIndex - distance);
    }
    return indices;
  }

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) => _reloadPages(pageNumbersToReload);

  @override
  Future<void> loadPageMetadata({required List<int> pageNumbers}) => _reloadPages(pageNumbers, metadataOnly: true);

  Future<void> _reloadPages(List<int>? pageNumbers, {bool metadataOnly = false}) async {
    if (isDisposed) return;
    final requested = pageNumbers?.toList(growable: false);
    await synchronized(() async {
      if (isDisposed) return;
      final pageSnapshot = pages;
      if (metadataOnly) {
        for (final pageNumber in requested!) {
          if (pageNumber < 1 || pageNumber > pageSnapshot.length) {
            throw ArgumentError.value(pageNumber, 'pageNumbers', 'Page number is outside the document');
          }
        }
      }
      final pageIndices = requested
          ?.where((n) => !metadataOnly || !pageSnapshot[n - 1].isLoaded)
          .map((n) => n - 1)
          .toSet()
          .toList();
      if (metadataOnly && pageIndices!.isEmpty) return;
      final result = await _runIfOpen(
        () => _sendCommand(
          'reloadPages',
          parameters: {..._workerParameters, 'pageIndices': ?pageIndices, 'currentPagesCount': pages.length},
        ),
      );
      if (result == null) return;
      final reloadedPages = parsePages(this, result['pages'] as List<dynamic>);
      final newPages = pages.toList();
      for (final page in reloadedPages) {
        final pageIndex = page.pageNumber - 1;
        if (metadataOnly &&
            (pageIndex >= newPages.length ||
                pageIndex >= pageSnapshot.length ||
                !identical(newPages[pageIndex], pageSnapshot[pageIndex]))) {
          continue;
        }
        if (pageIndex < newPages.length) {
          newPages[pageIndex] = page;
        } else {
          newPages.add(page);
        }
      }
      _setPages(newPages, isContentChanged: !metadataOnly);

      updateMissingFonts(result['missingFonts']);
    });
  }

  /// Don't handle [_pages] directly unless you really understand what you're doing; use [pages] getter/setter instead.
  ///
  /// [pages] automatically keeps consistency and also notifies page changes.
  late List<PdfPage> _pages;
  var _hasPageEdits = false;
  var _hasAnnotationEdits = false;

  @override
  bool get hasUnsavedChanges => _hasPageEdits || _hasAnnotationEdits;

  @override
  List<PdfPage> get pages => _pages;

  @override
  set pages(Iterable<PdfPage> newPages) {
    if (_assembling) {
      throw StateError('Cannot change pages while assembly is in progress');
    }
    _hasPageEdits = true;
    _setPages(newPages);
  }

  static bool _samePageSource(PdfPage previous, PdfPage next) {
    final oldSource = previous.unwrap<_PdfPageWasm>();
    final newSource = next.unwrap<_PdfPageWasm>();
    return oldSource != null &&
        newSource != null &&
        identical(oldSource.document, newSource.document) &&
        oldSource.pageNumber == newSource.pageNumber;
  }

  void _setPages(Iterable<PdfPage> newPages, {bool isContentChanged = true}) {
    final previousPageCount = _pages.length;
    final pages = <PdfPage>[];
    final changes = <int, PdfPageStatusChange>{};
    late final oldPageIndices = Map<PdfPage, int>.identity()
      ..addEntries([for (var i = 0; i < _pages.length; i++) MapEntry(_pages[i], i)]);

    for (final newPage in newPages) {
      if (pages.length < _pages.length) {
        final old = _pages[pages.length];
        if (identical(newPage, old)) {
          pages.add(newPage);
          continue;
        }
      }

      if (newPage.unwrap<_PdfPageWasm>() == null) {
        throw ArgumentError('Unsupported PdfPage instances found at [${pages.length}]', 'newPages');
      }

      final newPageNumber = pages.length + 1;
      final updated = newPage.withPageNumber(newPageNumber);
      pages.add(updated);

      final oldPageIndex = oldPageIndices[newPage] ?? -1;
      if (oldPageIndex != -1) {
        changes[newPageNumber] = PdfPageStatusChange.moved(page: updated, oldPageNumber: oldPageIndex + 1);
      } else {
        changes[newPageNumber] = PdfPageStatusChange.modified(
          page: updated,
          isContentChanged:
              isContentChanged || newPageNumber > _pages.length || !_samePageSource(_pages[newPageNumber - 1], updated),
        );
      }
    }

    _pages = List.unmodifiable(pages);
    if (changes.isNotEmpty || pages.length != previousPageCount) {
      _documentLoadCompleteNotified = false;
      if (!isDisposed) {
        _statusChangeBatcher.emitOrBuffer(changes, _emitPageStatusChanged);
      }
    }
  }

  final _statusChangeBatcher = PdfPageStatusChangeBatcher();

  void _emitPageStatusChanged(Map<int, PdfPageStatusChange> changes) {
    if (!isDisposed) {
      subject.add(PdfDocumentPageStatusChangedEvent(this, changes: changes));
    }
  }

  @override
  Future<T> batchUpdates<T>(FutureOr<T> Function() action) => _statusChangeBatcher.run(action, _emitPageStatusChanged);

  void _notifyPageContentChanged(_PdfPageWasm page) {
    _hasAnnotationEdits = true;
    for (final doc in _openDocuments.toList()) {
      doc._notifyOwnPageContentChanged(page);
    }
  }

  void _notifyPagesContentChanged(Set<int> affectedPageIndices) {
    if (affectedPageIndices.isEmpty) return;
    _hasAnnotationEdits = true;
    for (final doc in _openDocuments.toList()) {
      doc._notifyOwnPagesContentChanged(this, affectedPageIndices);
    }
  }

  void _notifyOwnPagesContentChanged(_PdfDocumentWasm sourceDoc, Set<int> affectedPageIndices) {
    if (isDisposed) return;
    final changes = <int, PdfPageStatusChange>{};
    for (var i = 0; i < _pages.length; i++) {
      final raw = _pages[i].unwrap<_PdfPageWasm>();
      if (raw != null && identical(raw.document, sourceDoc) && affectedPageIndices.contains(raw.pageNumber - 1)) {
        changes[i + 1] = PdfPageStatusChange.modified(page: _pages[i], isContentChanged: true, isTextChanged: false);
      }
    }
    if (changes.isNotEmpty) {
      _statusChangeBatcher.emitOrBuffer(changes, _emitPageStatusChanged);
    }
  }

  void _notifyOwnPageContentChanged(_PdfPageWasm page) {
    if (isDisposed) return;
    final changes = <int, PdfPageStatusChange>{};
    for (var i = 0; i < _pages.length; i++) {
      if (identical(_pages[i].unwrap<_PdfPageWasm>(), page)) {
        changes[i + 1] = PdfPageStatusChange.modified(page: _pages[i], isContentChanged: true, isTextChanged: false);
      }
    }
    if (changes.isNotEmpty) {
      _hasAnnotationEdits = true;
      _statusChangeBatcher.emitOrBuffer(changes, _emitPageStatusChanged);
    }
  }

  void updateMissingFonts(Map<dynamic, dynamic>? missingFonts) {
    if (isDisposed || missingFonts == null || missingFonts.isEmpty) {
      return;
    }
    final fontQueries = <PdfFontQuery>[];
    for (final entry in missingFonts.entries) {
      final font = entry.value as Map<Object?, dynamic>;
      fontQueries.add(
        PdfFontQuery(
          face: font['face'] as String,
          weight: (font['weight'] as num).toInt(),
          isItalic: (font['italic'] as bool),
          charset: PdfFontCharset.fromPdfiumCharsetId((font['charset'] as num).toInt()),
          pitchFamily: (font['pitchFamily'] as num).toInt(),
        ),
      );
    }
    subject.add(PdfDocumentMissingFontsEvent(this, fontQueries));
  }

  static PdfPermissions? parsePermissions(Map<Object?, dynamic> document) {
    final perms = (document['permissions'] as num).toInt();
    final securityHandlerRevision = (document['securityHandlerRevision'] as num).toInt();
    if (perms >= 0 && securityHandlerRevision >= 0) {
      return PdfPermissions(perms, securityHandlerRevision);
    } else {
      return null;
    }
  }

  static List<PdfPage> parsePages(_PdfDocumentWasm doc, List<dynamic> pageList) {
    return pageList
        .map(
          (page) => _PdfPageWasm(
            doc,
            (page['pageIndex'] as num).toInt(),
            page['width'],
            page['height'],
            (page['rotation'] as num).toInt(),
            (page['isLoaded'] as bool?) ?? false,
            (page['bbLeft'] as num).toDouble(),
            (page['bbBottom'] as num).toDouble(),
          ),
        )
        .toList();
  }

  @override
  Future<bool> assemble() => synchronized(_assemble);

  Future<bool> _assemble() async {
    if (isDisposed) return false;
    final pageSnapshot = pages;
    // Build the indices, imported pages map, and rotations
    final indices = <int>[];
    final importedPages = <int, Map<String, dynamic>>{};
    final rotations = <int?>[];
    var modifiedCount = pageSnapshot.length == _nativePageCount ? 0 : 1;

    for (var i = 0; i < pageSnapshot.length; i++) {
      final page = pageSnapshot[i];
      final wasmPage = page.unwrap<_PdfPageWasm>()!;
      if (wasmPage.document.isDisposed) {
        throw StateError('Cannot assemble pages from a disposed PDF document');
      }
      // if rotation is different, we need to modify the page
      if (page.rotation.index != wasmPage.rotation.index) {
        rotations.add(page.rotation.index);
        modifiedCount++;
      } else {
        rotations.add(null);
      }
      if (page.document != this) {
        // the page is from another document; need to import
        final importId = -(i + 1);
        indices.add(importId);
        importedPages[importId] = {
          ...wasmPage.document._workerParameters,
          'pageNumber': wasmPage.pageNumber - 1, // 0-based
        };
        modifiedCount++;
      } else {
        indices.add(wasmPage.pageNumber - 1);
        if (wasmPage.pageNumber - 1 != i) {
          modifiedCount++;
        }
      }
    }
    if (modifiedCount == 0) {
      // No changes
      return false;
    }

    _assembling = true;
    try {
      final result = await _runIfOpen(
        () => _sendCommand(
          'assemble',
          parameters: {
            ..._workerParameters,
            'pageIndices': indices,
            'rotations': rotations,
            if (importedPages.isNotEmpty) 'importedPages': importedPages,
          },
        ),
      );
      if (result == null) return false;

      // Assembly preserves each page's geometry, but changes its native document/index. Rebase the
      // pages without a second worker call that could fail after the mutation already succeeded.
      _assemblyRevision++;
      final assembled = <PdfPage>[
        for (var i = 0; i < pageSnapshot.length; i++)
          _PdfPageWasm(
            this,
            i,
            pageSnapshot[i].width,
            pageSnapshot[i].height,
            pageSnapshot[i].rotation.index,
            pageSnapshot[i].isLoaded,
            pageSnapshot[i].unwrap<_PdfPageWasm>()!.bbLeft,
            pageSnapshot[i].unwrap<_PdfPageWasm>()!.bbBottom,
          ),
      ];
      _nativePageCount = assembled.length;
      _setPages(assembled);
      return result['modified'] as bool;
    } finally {
      _assembling = false;
    }
  }

  @override
  Future<Uint8List> encodePdf({bool incremental = false, bool removeSecurity = false}) =>
      synchronized(() => _encodePdf(incremental: incremental, removeSecurity: removeSecurity));

  Future<Uint8List> _encodePdf({required bool incremental, required bool removeSecurity}) async {
    if (isDisposed) throw StateError('Cannot encode a disposed PDF document');
    await _assemble();
    final result = await _runIfOpen(
      () => _sendCommand(
        'encodePdf',
        parameters: {..._workerParameters, 'incremental': incremental, 'removeSecurity': removeSecurity},
      ),
    );
    if (result == null) throw StateError('Cannot encode a disposed PDF document');
    final bb = result['data'] as ByteBuffer;
    return Uint8List.view(bb.asByteData().buffer, 0, bb.lengthInBytes);
  }

  @override
  Future<T> useNativeDocumentHandle<T>(FutureOr<T> Function(int nativeDocumentHandle) task) {
    throw UnimplementedError('PdfDocument.useNativeDocumentHandle is not implemented for WASM backend.');
  }
}

class _PdfPageRenderCancellationTokenWasm extends PdfPageRenderCancellationToken {
  _PdfPageRenderCancellationTokenWasm();

  bool _isCanceled = false;
  final _renderIds = <int>{};

  @override
  Future<void> cancel() async {
    if (_isCanceled) return;
    _isCanceled = true;
    if (_renderIds.isEmpty) return;
    try {
      await _sendCommand('cancelRender', parameters: {'renderIds': _renderIds.toList()});
    } catch (_) {
      // The render future reports worker failures; cancel() is commonly called without awaiting it.
    }
  }

  @override
  bool get isCanceled => _isCanceled;
}

/// Whether this page and its built-in wrappers preserve the worker render hint.
bool supportsWorkerBitmap(
  PdfPage page, {
  int? width,
  int? height,
  double? fullWidth,
  double? fullHeight,
  int? pixelSizeThreshold,
}) {
  while (page.runtimeType == PdfPageRenumbered || page.runtimeType == PdfPageRotated) {
    page = (page as PdfPageProxy).basePage;
  }
  if (page is! _PdfPageWasm) return false;
  // Built-in proxies forward unspecified render dimensions to the base page unchanged.
  return pixelSizeThreshold == null ||
      ((width ?? (fullWidth ?? page.width).toInt()) <= pixelSizeThreshold &&
          (height ?? (fullHeight ?? page.height).toInt()) <= pixelSizeThreshold);
}

class _WasmPageImage implements PdfPageImageObject {
  _WasmPageImage(this.page, this.path, this.width, this.height, this.bounds, this._clippedBounds, this._transform);
  @override
  final _PdfPageWasm page;
  final List<int> path;
  @override
  final int width;
  @override
  final int height;
  @override
  final PdfRect bounds;
  final PdfRect? _clippedBounds;
  final List<double>? _transform;

  @override
  late final PdfPageClippedImage? clipped = _clippedBounds == null
      ? null
      : PdfPageClippedImage.fromPlacement(image: this, bounds: _clippedBounds, transform: _transform);

  @override
  Future<PdfRawImage?> loadImage() async {
    if (!page._canReadPageObjects) return null;
    final reply = await page.document._runIfOpen(
      () => _sendCommandTaking<JSUint8Array>(
        'decodePageImage',
        'pixels',
        parameters: {...page._imageParameters, 'path': path, 'width': width, 'height': height},
      ),
    );
    if (reply == null || !page._canReadPageObjects) return null;
    final (meta, pixels) = reply;
    if (pixels == null) return null;
    return PdfRawImage.create(
      pixels.toDart,
      width: (meta['width'] as num).toInt(),
      height: (meta['height'] as num).toInt(),
      format: PdfPixelFormat.values[(meta['format'] as num).toInt() - 1],
    );
  }
}

class _PdfPageWasm extends PdfPage
    with PdfPageLinkCache
    implements PdfPageStructTreeSource, PdfPageAnnotationEditor, PdfPageFormEditor {
  _PdfPageWasm(
    this.document,
    int pageIndex,
    this.width,
    this.height,
    int rotation,
    this.isLoaded,
    this.bbLeft,
    this.bbBottom,
  ) : _revision = document._assemblyRevision,
      pageNumber = pageIndex + 1,
      rotation = PdfPageRotation.values[rotation];

  @override
  PdfPageRenderCancellationToken createCancellationToken() {
    return _PdfPageRenderCancellationTokenWasm();
  }

  @override
  final _PdfDocumentWasm document;

  @override
  Future<List<PdfLink>> loadLinksUncached(bool enableAutoLinkDetection) async {
    if (document.isDisposed || !isLoaded) return [];
    final result = await document._runIfOpen(
      () => _sendCommand(
        'loadLinks',
        parameters: {
          ...document._workerParameters,
          'pageIndex': pageNumber - 1,
          'enableAutoLinkDetection': enableAutoLinkDetection,
        },
      ),
    );
    if (result == null) return [];
    return List.unmodifiable(
      (result['links'] as List).map((link) {
        if (link is! Map<Object?, dynamic>) {
          throw FormatException('Unexpected link structure: $link');
        }
        final rects = (link['rects'] as List).map((r) {
          final rect = r as List;
          return PdfRect(
            (rect[0] as double) - bbLeft,
            (rect[1] as double) - bbBottom,
            (rect[2] as double) - bbLeft,
            (rect[3] as double) - bbBottom,
          );
        }).toList();

        final url = link['url'];
        final dest = link['dest'];

        final annotationData = link['annotation'] as Map<Object?, dynamic>?;
        final annotation = annotationData != null
            ? PdfAnnotation(
                title: annotationData['title'] as String?,
                content: annotationData['content'] as String?,
                subject: annotationData['subject'] as String?,
                modificationDate: PdfDateTime.fromPdfDateString(annotationData['modificationDate']),
                creationDate: PdfDateTime.fromPdfDateString(annotationData['creationDate']),
              )
            : null;

        if (url is String) {
          return PdfLink(rects, url: Uri.tryParse(url), annotation: annotation);
        }

        if (dest != null && dest is Map<Object?, dynamic>) {
          return PdfLink(rects, dest: _pdfDestFromMap(dest), annotation: annotation);
        }

        if (annotation != null) {
          return PdfLink(rects, annotation: annotation);
        }

        return PdfLink(rects);
      }),
    );
  }

  @override
  Future<List<PdfPageImageObject>> loadImages() async {
    if (!_canReadPageObjects) return const [];
    final result = await document._runIfOpen(() => _sendCommand('listPageImages', parameters: _imageParameters));
    if (result == null || !_canReadPageObjects) return const [];
    return List.unmodifiable(
      (result['images'] as List).map((value) {
        final item = value as Map;
        final rect = (item['bounds'] as List).cast<num>();
        final clippedRect = (item['clippedBounds'] as List?)?.cast<num>();
        final rawTransform = (item['transform'] as List?)?.cast<num>();
        return _WasmPageImage(
          this,
          (item['path'] as List).cast<num>().map((index) => index.toInt()).toList(),
          (item['width'] as num).toInt(),
          (item['height'] as num).toInt(),
          PdfRect(
            rect[0].toDouble() - bbLeft,
            rect[1].toDouble() - bbBottom,
            rect[2].toDouble() - bbLeft,
            rect[3].toDouble() - bbBottom,
          ),
          clippedRect == null
              ? null
              : PdfRect(
                  clippedRect[0].toDouble() - bbLeft,
                  clippedRect[1].toDouble() - bbBottom,
                  clippedRect[2].toDouble() - bbLeft,
                  clippedRect[3].toDouble() - bbBottom,
                ),
          rawTransform == null
              ? null
              : [
                  rawTransform[0].toDouble(),
                  rawTransform[1].toDouble(),
                  rawTransform[2].toDouble(),
                  rawTransform[3].toDouble(),
                  rawTransform[4].toDouble() - bbLeft,
                  rawTransform[5].toDouble() - bbBottom,
                ],
        );
      }),
    );
  }

  final int _revision;
  bool get _canReadPageObjects =>
      isLoaded &&
      !document.isDisposed &&
      !document._assembling &&
      _revision == document._assemblyRevision &&
      ((pageNumber <= document.pages.length &&
              identical(document.pages[pageNumber - 1].unwrap<_PdfPageWasm>(), this)) ||
          document.pages.any((p) => identical(p.unwrap<_PdfPageWasm>(), this)));
  Map<Object?, dynamic> get _imageParameters => {...document._workerParameters, 'pageIndex': pageNumber - 1};

  @override
  Future<PdfPageStructTree?> loadStructTree({PdfStructDetail detail = PdfStructDetail.textAndRects}) async {
    if (!_canReadPageObjects) throw StateError('Page is not available');
    final Map<Object?, dynamic>? result;
    try {
      result = await document._runIfOpen(
        () => _sendCommand(
          'loadStructTree',
          parameters: {...document._workerParameters, 'pageIndex': pageNumber - 1, 'detail': detail.name},
        ),
      );
    } catch (e) {
      throw PdfException('Could not read page structure: $e');
    }
    if (result == null || !_canReadPageObjects) throw StateError('Page is no longer available');
    document.updateMissingFonts(result['missingFonts']);
    return resolvePdfiumStructure(result, detail, pageNumber, bbLeft, bbBottom);
  }

  @override
  Future<List<PdfAnnotation>> loadAnnotations() async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    final result = await document._runIfOpen(
      () => _sendCommand('loadAnnotations', parameters: {...document._workerParameters, 'pageIndex': pageNumber - 1}),
    );
    if (result == null || !_canReadPageObjects) throw StateError('Page is no longer available.');
    return List<PdfAnnotation>.unmodifiable([
      for (final raw in result['annotations'] as List)
        _annotationFromWasmMap(raw as Map<Object?, dynamic>, bbLeft, bbBottom),
    ]);
  }

  @override
  Future<PdfAnnotation> addAnnotation(PdfAnnotation annotation) async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    _validateEditableWasmAnnotation(annotation, isAdd: true);
    final result = await document._runIfOpen(
      () => _sendCommand(
        'addAnnotation',
        parameters: {
          ...document._workerParameters,
          'pageIndex': pageNumber - 1,
          'annotation': _annotationToWasmMap(annotation, bbLeft, bbBottom),
        },
      ),
    );
    if (result == null) throw StateError('Page is no longer available.');
    document._notifyPageContentChanged(this);
    return _annotationFromWasmMap(result['annotation'] as Map<Object?, dynamic>, bbLeft, bbBottom);
  }

  @override
  Future<PdfAnnotation> updateAnnotation(int index, PdfAnnotation annotation) async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    if (index < 0) throw RangeError.value(index, 'index', 'Must be non-negative.');
    _validateEditableWasmAnnotation(annotation, isAdd: false);
    final result = await document._runIfOpen(
      () => _sendCommand(
        'updateAnnotation',
        parameters: {
          ...document._workerParameters,
          'pageIndex': pageNumber - 1,
          'index': index,
          'annotation': _annotationToWasmMap(annotation, bbLeft, bbBottom),
        },
      ),
    );
    if (result == null) throw StateError('Page is no longer available.');
    final errorKind = result['errorKind'] as String?;
    switch (errorKind) {
      case 'none':
        document._notifyPageContentChanged(this);
        return _annotationFromWasmMap(result['annotation'] as Map<Object?, dynamic>, bbLeft, bbBottom);
      case 'outOfRange':
        final count = (result['count'] as num).toInt();
        throw RangeError.range(index, 0, count - 1, 'index');
      case 'subtypeMismatch':
      case 'quadShrink':
        throw ArgumentError(result['message'] as String?);
      case 'unsupported':
        throw UnsupportedError((result['message'] as String?) ?? 'Unsupported annotation update.');
      default:
        throw PdfException((result['message'] as String?) ?? 'Failed to update annotation.');
    }
  }

  @override
  Future<PdfAnnotation> replaceAnnotation(int index, PdfAnnotation annotation) async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    if (index < 0) throw RangeError.value(index, 'index', 'Must be non-negative.');
    _validateEditableWasmAnnotation(annotation, isAdd: true);
    final result = await document._runIfOpen(
      () => _sendCommand(
        'replaceAnnotation',
        parameters: {
          ...document._workerParameters,
          'pageIndex': pageNumber - 1,
          'index': index,
          'annotation': _annotationToWasmMap(annotation, bbLeft, bbBottom),
        },
      ),
    );
    if (result == null) throw StateError('Page is no longer available.');
    final errorKind = result['errorKind'] as String?;
    switch (errorKind) {
      case 'none':
        document._notifyPageContentChanged(this);
        return _annotationFromWasmMap(result['annotation'] as Map<Object?, dynamic>, bbLeft, bbBottom);
      case 'outOfRange':
        final count = (result['count'] as num).toInt();
        throw RangeError.range(index, 0, count - 1, 'index');
      case 'subtypeMismatch':
      case 'quadShrink':
        throw ArgumentError(result['message'] as String?);
      case 'unsupported':
        throw UnsupportedError((result['message'] as String?) ?? 'Unsupported annotation replacement.');
      default:
        throw PdfException((result['message'] as String?) ?? 'Failed to replace annotation.');
    }
  }

  @override
  Future<bool> removeAnnotation(int index) async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    if (index < 0) return false;
    final result = await document._runIfOpen(
      () => _sendCommand(
        'removeAnnotation',
        parameters: {...document._workerParameters, 'pageIndex': pageNumber - 1, 'index': index},
      ),
    );
    if (result == null) throw StateError('Page is no longer available.');
    final removed = result['removed'] as bool;
    if (removed) {
      document._notifyPageContentChanged(this);
    }
    return removed;
  }

  @override
  Future<List<PdfFormField>> loadFormFields() async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    final result = await document._runIfOpen(
      () => _sendCommand('loadFormFields', parameters: {...document._workerParameters, 'pageIndex': pageNumber - 1}),
    );
    if (result == null || !_canReadPageObjects) throw StateError('Page is no longer available.');
    return List<PdfFormField>.unmodifiable([
      for (final raw in (result['fields'] as List? ?? const []))
        _formFieldFromWasmMap(raw as Map<Object?, dynamic>, bbLeft, bbBottom),
    ]);
  }

  @override
  Future<PdfFormField> updateFormField(PdfFormField field, {bool ignoreReadOnly = false}) async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    _validateEditableWasmFormField(field);
    final result = await document._runIfOpen(
      () => _sendCommand(
        'updateFormField',
        parameters: {
          ...document._workerParameters,
          'pageIndex': pageNumber - 1,
          'field': _formFieldToWasmMap(field),
          'ignoreReadOnly': ignoreReadOnly,
        },
      ),
    );
    if (result == null) throw StateError('Page is no longer available.');
    final errorKind = result['errorKind'] as String?;
    switch (errorKind) {
      case 'none':
        final rawAffected = result['affectedPageIndices'] as List?;
        if (rawAffected != null && rawAffected.length > 1) {
          document._notifyPagesContentChanged({for (final p in rawAffected) (p as num).toInt()});
        } else {
          document._notifyPageContentChanged(this);
        }
        return _formFieldFromWasmMap(result['field'] as Map<Object?, dynamic>, bbLeft, bbBottom);
      case 'outOfRange':
        if (result['message'] case final String msg) {
          throw RangeError(msg);
        }
        final count = (result['count'] as num).toInt();
        throw RangeError.range(field.annotationIndex, 0, count - 1, 'annotationIndex');
      case 'notWidget':
      case 'typeMismatch':
      case 'invalidArgument':
        throw ArgumentError((result['message'] as String?) ?? 'Invalid form field update.');
      case 'readOnly':
      case 'unsupported':
        throw UnsupportedError((result['message'] as String?) ?? 'Form field cannot be edited.');
      default:
        throw PdfException((result['message'] as String?) ?? 'Failed to update form field.');
    }
  }

  @override
  Future<PdfFormActionResult> activateFormButton(int annotationIndex) async {
    if (!_canReadPageObjects) throw StateError('Page is not available.');
    if (annotationIndex < 0) throw RangeError.value(annotationIndex, 'annotationIndex');
    final result = await document._runIfOpen(
      () => _sendCommand(
        'activateFormButton',
        parameters: {...document._workerParameters, 'pageIndex': pageNumber - 1, 'annotationIndex': annotationIndex},
      ),
    );
    if (result == null) throw StateError('Page is no longer available.');
    final map = result as Map;
    final didModify = (map['didModifyForm'] as bool?) ?? false;
    if (didModify) {
      document._notifyPageContentChanged(this);
    }
    final uriStr = map['uri'] as String?;
    final rawDest = map['dest'] as Map?;
    PdfDest? dest;
    if (rawDest != null) {
      final pageNum = (rawDest['pageNumber'] as num).toInt();
      final zoomMode = (rawDest['zoomMode'] as num?)?.toInt() ?? 0;
      final params = (rawDest['params'] as List?)?.map((e) => (e as num?)?.toDouble()).toList(growable: false);
      final command = switch (zoomMode) {
        1 => PdfDestCommand.xyz,
        2 => PdfDestCommand.fit,
        3 => PdfDestCommand.fitH,
        4 => PdfDestCommand.fitV,
        5 => PdfDestCommand.fitR,
        6 => PdfDestCommand.fitB,
        7 => PdfDestCommand.fitBH,
        8 => PdfDestCommand.fitBV,
        _ => PdfDestCommand.unknown,
      };
      dest = PdfDest(pageNum, command, params != null && params.isNotEmpty ? params : null);
    }
    return PdfFormActionResult(
      uri: uriStr != null ? Uri.tryParse(uriStr) : null,
      dest: dest,
      namedAction: map['namedAction'] as String?,
      didModifyForm: didModify,
    );
  }

  @override
  Future<PdfPageRawText?> loadText() async {
    if (document.isDisposed || !isLoaded) return null;
    final result = await document._runIfOpen(
      () => _sendCommand('loadText', parameters: {...document._workerParameters, 'pageIndex': pageNumber - 1}),
    );
    if (result == null) return null;
    final charRectsAll = (result['charRects'] as List).map((rect) {
      final r = rect as List;
      return PdfRect(
        (r[0] as double) - bbLeft,
        (r[1] as double) - bbBottom,
        (r[2] as double) - bbLeft,
        (r[3] as double) - bbBottom,
      );
    }).toList();
    document.updateMissingFonts(result['missingFonts']);
    return PdfPageRawText(result['fullText'] as String, charRectsAll);
  }

  @override
  final int pageNumber;

  @override
  final double width;

  @override
  final double height;

  @override
  final PdfPageRotation rotation;

  @override
  final bool isLoaded;

  final double bbLeft;

  final double bbBottom;

  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode = PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) async {
    if (cancellationToken != null && cancellationToken is! _PdfPageRenderCancellationTokenWasm) {
      throw ArgumentError(
        'cancellationToken must be created by PdfPage.createCancellationToken().',
        'cancellationToken',
      );
    }
    final token = cancellationToken as _PdfPageRenderCancellationTokenWasm?;
    if (document.isDisposed || (token?.isCanceled ?? false)) return null;
    fullWidth ??= this.width;
    fullHeight ??= this.height;
    width ??= fullWidth.toInt();
    height ??= fullHeight.toInt();
    final invert = (flags & PdfPageRenderFlags.invertColors) != 0;
    final dark = (flags & PdfPageRenderFlags.darkMode) != 0 && !invert;
    final curve = dark ? PdfDarkModeToneCurve.current : null;
    final backdrop = backgroundColor ?? curve?.paperColor ?? (invert ? 0xff000000 : 0xffffffff);

    // This built-in backend shares the engine scheduling zone.
    // ignore: invalid_use_of_internal_member
    final isBackground = Zone.current[Pdfrx.backgroundWorkZoneKey] == true;
    priority ??= isBackground ? PdfPageRenderPriority.low : PdfPageRenderPriority.high;
    final renderId = _pdfiumWasmCommunicator.allocateRenderId();
    token?._renderIds.add(renderId);
    try {
      final response = await document._runIfOpen(
        () => _sendCommandTaking<web.ImageBitmap>(
          'renderPage',
          'imageBitmap',
          parameters: {
            ...document._workerParameters,
            'renderId': renderId,
            'priority': priority!.index,
            'pageIndex': pageNumber - 1,
            'x': x,
            'y': y,
            'width': width,
            'height': height,
            'fullWidth': fullWidth,
            'fullHeight': fullHeight,
            'backgroundColor': invert ? backdrop ^ 0x00ffffff : backdrop,
            // A read-only typed-data view can lose indexed access when cloned into a JS worker.
            if (curve != null) 'toneCurve': Uint16List.fromList(curve.samples),
            'preserveVectorArtwork': (flags & PdfPageRenderFlags.preserveVectorArtwork) != 0,
            'invert': invert,
            'rotation': rotationOverride != null ? (rotationOverride.index - rotation.index + 4) & 3 : 0,
            'annotationRenderingMode': annotationRenderingMode.index,
            'flags': flags,
            'formHandle': document.document['formHandle'],
          },
        ),
        onDiscard: (response) => response.$2?.close(),
      );
      if (response == null) return null;
      final (result, imageBitmap) = response;
      if (result['cancelled'] == true || document.isDisposed || (token?.isCanceled ?? false)) {
        imageBitmap?.close();
        return null;
      }
      try {
        document.updateMissingFonts(result['missingFonts']);
        final bb = result['imageData'] as ByteBuffer?;
        if (bb == null) {
          if (imageBitmap == null) throw StateError('The PDFium worker returned no rendered image.');
          return PdfImageWeb.forDisplay(width: width, height: height, imageBitmap: imageBitmap);
        }
        return PdfImageWeb(width: width, height: height, pixels: Uint8List.view(bb), imageBitmap: imageBitmap);
      } catch (_) {
        imageBitmap?.close();
        rethrow;
      }
    } finally {
      token?._renderIds.remove(renderId);
    }
  }
}

class PdfImageWeb extends PdfImage {
  PdfImageWeb({required this.width, required this.height, required Uint8List this._pixels, this._imageBitmap});

  /// Internal display-only result. [PdfPage.render] without the private display hint always retains raw pixels.
  PdfImageWeb.forDisplay({required this.width, required this.height, required web.ImageBitmap this._imageBitmap})
    : _pixels = null;

  @override
  final int width;
  @override
  final int height;
  @override
  Uint8List get pixels => _pixels ?? (throw StateError('Display-only images have no raw pixel buffer.'));
  final Uint8List? _pixels;

  /// Pixels converted by the PDFium worker into an `ImageBitmap` (RGBA, non-premultiplied source).
  /// Null if the browser cannot create one in a worker or the caller requests raw output.
  web.ImageBitmap? _imageBitmap;

  /// Hands the `ImageBitmap` over to the caller, who then owns it; returns null if there is none or it was taken.
  web.ImageBitmap? takeImageBitmap() {
    final bitmap = _imageBitmap;
    _imageBitmap = null;
    return bitmap;
  }

  @override
  void dispose() {
    _imageBitmap?.close();
    _imageBitmap = null;
  }
}

PdfDest? _pdfDestFromMap(dynamic dest) {
  if (dest == null) return null;
  final params = dest['params'] as List;
  return PdfDest(
    (dest['pageIndex'] as num).toInt() + 1,
    PdfDestCommand.parse(dest['command'] as String),
    params.map((p) => p as double).toList(),
  );
}

const _wasmAnnotText = 1;
const _wasmAnnotSquare = 5;
const _wasmAnnotCircle = 6;
const _wasmAnnotHighlight = 9;
const _wasmAnnotUnderline = 10;
const _wasmAnnotSquiggly = 11;
const _wasmAnnotStrikeOut = 12;
const _wasmAnnotInk = 15;

PdfAnnotationSubtype _wasmSubtypeFromPdfium(int subtype) => switch (subtype) {
  1 => PdfAnnotationSubtype.text,
  2 => PdfAnnotationSubtype.link,
  3 => PdfAnnotationSubtype.freeText,
  4 => PdfAnnotationSubtype.line,
  5 => PdfAnnotationSubtype.square,
  6 => PdfAnnotationSubtype.circle,
  7 => PdfAnnotationSubtype.polygon,
  8 => PdfAnnotationSubtype.polyLine,
  9 => PdfAnnotationSubtype.highlight,
  10 => PdfAnnotationSubtype.underline,
  11 => PdfAnnotationSubtype.squiggly,
  12 => PdfAnnotationSubtype.strikeOut,
  13 => PdfAnnotationSubtype.stamp,
  14 => PdfAnnotationSubtype.caret,
  15 => PdfAnnotationSubtype.ink,
  16 => PdfAnnotationSubtype.popup,
  17 => PdfAnnotationSubtype.fileAttachment,
  18 => PdfAnnotationSubtype.sound,
  19 => PdfAnnotationSubtype.movie,
  20 => PdfAnnotationSubtype.widget,
  21 => PdfAnnotationSubtype.screen,
  22 => PdfAnnotationSubtype.printerMark,
  23 => PdfAnnotationSubtype.trapNet,
  24 => PdfAnnotationSubtype.watermark,
  25 => PdfAnnotationSubtype.threeD,
  26 => PdfAnnotationSubtype.richMedia,
  27 => PdfAnnotationSubtype.xfaWidget,
  28 => PdfAnnotationSubtype.redact,
  _ => PdfAnnotationSubtype.unknown,
};

int _wasmSubtypeToPdfium(PdfAnnotationSubtype subtype) => switch (subtype) {
  PdfAnnotationSubtype.text => _wasmAnnotText,
  PdfAnnotationSubtype.freeText => 3,
  PdfAnnotationSubtype.square => _wasmAnnotSquare,
  PdfAnnotationSubtype.circle => _wasmAnnotCircle,
  PdfAnnotationSubtype.highlight => _wasmAnnotHighlight,
  PdfAnnotationSubtype.underline => _wasmAnnotUnderline,
  PdfAnnotationSubtype.squiggly => _wasmAnnotSquiggly,
  PdfAnnotationSubtype.strikeOut => _wasmAnnotStrikeOut,
  PdfAnnotationSubtype.ink => _wasmAnnotInk,
  _ => throw UnsupportedError('Annotation subtype ${subtype.name} is not supported for editing.'),
};

void _validateEditableWasmAnnotation(PdfAnnotation annotation, {required bool isAdd}) {
  switch (annotation) {
    case PdfTextMarkupAnnotation():
      if (annotation.rects.isEmpty) {
        throw ArgumentError.value(annotation.rects, 'annotation.rects', 'Must contain at least one rectangle.');
      }
    case PdfInkAnnotation():
      if (annotation.strokes.isEmpty || annotation.strokes.any((s) => s.isEmpty)) {
        throw ArgumentError.value(
          annotation.strokes,
          'annotation.strokes',
          'Must contain at least one non-empty stroke.',
        );
      }
    case PdfFreeTextAnnotation():
      if (!annotation.fontSize.isFinite || annotation.fontSize <= 0) {
        throw ArgumentError.value(annotation.fontSize, 'annotation.fontSize', 'Font size must be positive and finite.');
      }
      if (!annotation.borderWidth.isFinite || annotation.borderWidth < 0) {
        throw ArgumentError.value(
          annotation.borderWidth,
          'annotation.borderWidth',
          'Border width must be non-negative and finite.',
        );
      }
    case PdfTextAnnotation():
      if (isAdd && annotation.iconName != null) {
        throw UnsupportedError(
          'PDFium does not provide an API to write sticky-note iconName as a PDF name object; '
          'omit iconName or use the CoreGraphics backend.',
        );
      }
    case PdfShapeAnnotation():
      break;
    case PdfUnknownAnnotation():
      throw UnsupportedError('Annotation subtype ${annotation.subtype.name} is not supported for editing.');
  }
}

Map<String, Object?> _annotationToWasmMap(PdfAnnotation annotation, double bbLeft, double bbBottom) {
  final rect = annotation.rect!;
  final map = <String, Object?>{
    'subtype': _wasmSubtypeToPdfium(annotation.subtype),
    'rect': [rect.left + bbLeft, rect.top + bbBottom, rect.right + bbLeft, rect.bottom + bbBottom],
    'name': annotation.name,
    'color': annotation.color,
    'flags': annotation.flags,
    'title': annotation.title,
    'content': annotation.content,
    'subject': annotation.subject,
    'modificationDate': annotation.modificationDate?.pdfDateString,
    'creationDate': annotation.creationDate?.pdfDateString,
  };
  switch (annotation) {
    case PdfTextMarkupAnnotation():
      map['rects'] = [
        for (final r in annotation.rects) [r.left + bbLeft, r.top + bbBottom, r.right + bbLeft, r.bottom + bbBottom],
      ];
    case PdfTextAnnotation():
      map['iconName'] = annotation.iconName;
    case PdfFreeTextAnnotation():
      map['textColor'] = annotation.textColor;
      map['interiorColor'] = annotation.interiorColor;
      map['borderWidth'] = annotation.borderWidth;
      map['fontSize'] = annotation.fontSize;
      map['fontFace'] = annotation.fontFace;
      map['textAlign'] = annotation.textAlign.name;
      map['textVerticalAlign'] = annotation.textVerticalAlign.name;
      if (annotation.appearanceRuns case final runs?) {
        map['appearanceRuns'] = [
          for (final line in runs)
            [
              for (final run in line)
                {
                  'text': run.text,
                  'x': run.x,
                  'fontFace': run.fontFace,
                  if (run.image case final img?)
                    'image': {
                      'width': img.width,
                      'height': img.height,
                      'scale': img.scale,
                      // Copy into a plain Uint8List so UnmodifiableUint8ListView
                      // (used by PdfFreeTextRunImage) is never passed as a Dart
                      // wrapper object across postMessage in DDC/JS builds.
                      'pixels': Uint8List.fromList(img.pixels),
                      if (img.advance != null) 'advance': img.advance,
                    },
                },
            ],
        ];
      }
    case PdfShapeAnnotation():
      map['borderWidth'] = annotation.borderWidth;
      map['interiorColor'] = annotation.interiorColor;
    case PdfInkAnnotation():
      map['borderWidth'] = annotation.borderWidth;
      map['strokes'] = [
        for (final stroke in annotation.strokes)
          [
            for (final p in stroke) [p.x + bbLeft, p.y + bbBottom],
          ],
      ];
    case PdfUnknownAnnotation():
      throw UnsupportedError('Annotation subtype ${annotation.subtype.name} is not supported for editing.');
  }
  return map;
}

PdfAnnotation _annotationFromWasmMap(Map<Object?, dynamic> raw, double bbLeft, double bbBottom) {
  final index = (raw['index'] as num).toInt();
  final name = raw['name'] as String?;
  final subtype = _wasmSubtypeFromPdfium((raw['subtype'] as num).toInt());
  final rawRect = raw['rect'] as List?;
  final rect = rawRect == null
      ? null
      : PdfRect(
          (rawRect[0] as num).toDouble() - bbLeft,
          (rawRect[1] as num).toDouble() - bbBottom,
          (rawRect[2] as num).toDouble() - bbLeft,
          (rawRect[3] as num).toDouble() - bbBottom,
        );
  final color = (raw['color'] as num?)?.toInt();
  final flags = (raw['flags'] as num?)?.toInt() ?? PdfAnnotationFlags.none;
  final title = raw['title'] as String?;
  final content = raw['content'] as String?;
  final subject = raw['subject'] as String?;
  final modificationDate = PdfDateTime.fromPdfDateString(raw['modificationDate'] as String?);
  final creationDate = PdfDateTime.fromPdfDateString(raw['creationDate'] as String?);

  switch (subtype) {
    case PdfAnnotationSubtype.highlight:
    case PdfAnnotationSubtype.underline:
    case PdfAnnotationSubtype.squiggly:
    case PdfAnnotationSubtype.strikeOut:
      final markupType = switch (subtype) {
        PdfAnnotationSubtype.highlight => PdfTextMarkupType.highlight,
        PdfAnnotationSubtype.underline => PdfTextMarkupType.underline,
        PdfAnnotationSubtype.squiggly => PdfTextMarkupType.squiggly,
        PdfAnnotationSubtype.strikeOut => PdfTextMarkupType.strikeOut,
        _ => throw StateError('Unreachable'),
      };
      final rawRects = (raw['rects'] as List?) ?? const [];
      final rects = [
        for (final item in rawRects)
          PdfRect(
            ((item as List)[0] as num).toDouble() - bbLeft,
            (item[1] as num).toDouble() - bbBottom,
            (item[2] as num).toDouble() - bbLeft,
            (item[3] as num).toDouble() - bbBottom,
          ),
      ];
      return PdfTextMarkupAnnotation(
        index: index,
        name: name,
        markupType: markupType,
        rects: rects,
        rect: rect ?? PdfRect.empty,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.text:
      return PdfTextAnnotation(
        index: index,
        name: name,
        rect: rect ?? PdfRect.empty,
        iconName: raw['iconName'] as String?,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.freeText:
      final rawRuns = raw['appearanceRuns'] as List?;
      final appearanceRuns = rawRuns == null
          ? null
          : [
              for (final line in rawRuns)
                [
                  for (final item in (line as List))
                    PdfFreeTextRun(
                      text: ((item as Map)['text'] as String?) ?? '',
                      x: ((item['x'] as num?)?.toDouble()) ?? 0.0,
                      fontFace: item['fontFace'] as String?,
                      image: _freeTextRunImageFromWasmMap(item['image'] as Map<Object?, dynamic>?),
                    ),
                ],
            ];
      final textAlign = switch (raw['textAlign'] as String?) {
        'center' => PdfTextAlignment.center,
        'right' => PdfTextAlignment.right,
        _ => PdfTextAlignment.left,
      };
      final textVerticalAlign = switch (raw['textVerticalAlign'] as String?) {
        'middle' => PdfTextVerticalAlignment.middle,
        'bottom' => PdfTextVerticalAlignment.bottom,
        _ => PdfTextVerticalAlignment.top,
      };
      return PdfFreeTextAnnotation(
        index: index,
        name: name,
        rect: rect ?? PdfRect.empty,
        textColor: (raw['textColor'] as num?)?.toInt(),
        interiorColor: (raw['interiorColor'] as num?)?.toInt(),
        borderWidth: (raw['borderWidth'] as num?)?.toDouble() ?? 0.0,
        fontSize: (raw['fontSize'] as num?)?.toDouble() ?? 12.0,
        fontFace: raw['fontFace'] as String?,
        textAlign: textAlign,
        textVerticalAlign: textVerticalAlign,
        appearanceRuns: appearanceRuns,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.square:
    case PdfAnnotationSubtype.circle:
      return PdfShapeAnnotation(
        index: index,
        name: name,
        shapeType: subtype == PdfAnnotationSubtype.square
            ? PdfShapeAnnotationType.square
            : PdfShapeAnnotationType.circle,
        rect: rect ?? PdfRect.empty,
        borderWidth: (raw['borderWidth'] as num?)?.toDouble() ?? 1.0,
        interiorColor: (raw['interiorColor'] as num?)?.toInt(),
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    case PdfAnnotationSubtype.ink:
      final rawStrokes = (raw['strokes'] as List?) ?? const [];
      final strokes = [
        for (final stroke in rawStrokes)
          [
            for (final pt in stroke as List)
              PdfPoint(((pt as List)[0] as num).toDouble() - bbLeft, (pt[1] as num).toDouble() - bbBottom),
          ],
      ];
      return PdfInkAnnotation(
        index: index,
        name: name,
        strokes: strokes,
        borderWidth: (raw['borderWidth'] as num?)?.toDouble() ?? 1.0,
        rect: rect ?? PdfRect.empty,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );

    default:
      return PdfUnknownAnnotation(
        index: index,
        name: name,
        subtype: subtype,
        rect: rect,
        color: color,
        flags: flags,
        title: title,
        content: content,
        subject: subject,
        modificationDate: modificationDate,
        creationDate: creationDate,
      );
  }
}

PdfFreeTextRunImage? _freeTextRunImageFromWasmMap(Map<Object?, dynamic>? raw) {
  if (raw == null) return null;
  final width = (raw['width'] as num?)?.toInt();
  final height = (raw['height'] as num?)?.toInt();
  final scale = (raw['scale'] as num?)?.toDouble();
  final rawPixels = raw['pixels'];
  final Uint8List pixels;
  if (rawPixels is Uint8List) {
    pixels = rawPixels;
  } else if (rawPixels is TypedData) {
    pixels = Uint8List.fromList(rawPixels.buffer.asUint8List(rawPixels.offsetInBytes, rawPixels.lengthInBytes));
  } else if (rawPixels is ByteBuffer) {
    pixels = rawPixels.asUint8List();
  } else {
    return null;
  }
  if (width == null || height == null || scale == null) return null;
  return PdfFreeTextRunImage(
    width: width,
    height: height,
    scale: scale,
    pixels: pixels,
    advance: (raw['advance'] as num?)?.toDouble(),
  );
}

PdfFormType _wasmFormTypeFromPdfium(int raw) => switch (raw) {
  1 => PdfFormType.acroForm,
  2 => PdfFormType.xfaFull,
  3 => PdfFormType.xfaForeground,
  _ => PdfFormType.none,
};

int _wasmFormFieldTypeToPdfium(PdfFormFieldType type) => switch (type) {
  PdfFormFieldType.pushButton => 1,
  PdfFormFieldType.checkBox => 2,
  PdfFormFieldType.radioButton => 3,
  PdfFormFieldType.comboBox => 4,
  PdfFormFieldType.listBox => 5,
  PdfFormFieldType.textField => 6,
  PdfFormFieldType.signature => 7,
  PdfFormFieldType.unknown => 0,
};

PdfFormFieldType _wasmFormFieldTypeFromPdfium(int raw) => switch (raw) {
  1 => PdfFormFieldType.pushButton,
  2 => PdfFormFieldType.checkBox,
  3 => PdfFormFieldType.radioButton,
  4 => PdfFormFieldType.comboBox,
  5 => PdfFormFieldType.listBox,
  6 => PdfFormFieldType.textField,
  7 => PdfFormFieldType.signature,
  _ => PdfFormFieldType.unknown,
};

void _validateEditableWasmFormField(PdfFormField field) {
  if (field.annotationIndex < 0) {
    throw RangeError.value(field.annotationIndex, 'annotationIndex', 'Must be non-negative.');
  }
  switch (field) {
    case PdfTextFormField():
    case PdfCheckBoxFormField():
    case PdfRadioButtonFormField():
      break;
    case PdfComboBoxFormField():
      if (field.selectedIndices.length > 1) {
        throw ArgumentError.value(
          field.selectedIndices,
          'selectedIndices',
          'Combo box supports at most one selected index.',
        );
      }
      if (field.selectedIndices.isNotEmpty && field.selectedIndices.first < 0) {
        throw RangeError.value(field.selectedIndices.first, 'selectedIndices', 'Option index must be non-negative.');
      }
    case PdfListBoxFormField():
      for (final idx in field.selectedIndices) {
        if (idx < 0) {
          throw RangeError.value(idx, 'selectedIndices', 'Option index must be non-negative.');
        }
      }
      if (field.selectedIndices.length > 1 && !field.isMultiSelect) {
        throw ArgumentError.value(
          field.selectedIndices,
          'selectedIndices',
          'Multiple selection is not enabled on this list box.',
        );
      }
    case PdfPushButtonFormField():
    case PdfSignatureFormField():
    case PdfUnknownFormField():
      throw UnsupportedError('Form field type ${field.type.name} is not editable.');
  }
}

Map<String, dynamic> _formFieldToWasmMap(PdfFormField field) {
  final map = <String, dynamic>{
    'annotationIndex': field.annotationIndex,
    'type': _wasmFormFieldTypeToPdfium(field.type),
  };
  switch (field) {
    case PdfTextFormField():
      map['value'] = field.value;
    case PdfCheckBoxFormField():
      map['isChecked'] = field.isChecked;
    case PdfRadioButtonFormField():
      map['isChecked'] = field.isChecked;
    case PdfComboBoxFormField():
      map['selectedIndices'] = field.selectedIndices;
      map['value'] = field.value;
    case PdfListBoxFormField():
      map['selectedIndices'] = field.selectedIndices;
    case PdfPushButtonFormField():
    case PdfSignatureFormField():
    case PdfUnknownFormField():
      throw UnsupportedError('Form field type ${field.type.name} is not editable.');
  }
  return map;
}

PdfFormField _formFieldFromWasmMap(Map<Object?, dynamic> raw, double bbLeft, double bbBottom) {
  final annotationIndex = (raw['annotationIndex'] as num).toInt();
  final type = _wasmFormFieldTypeFromPdfium((raw['type'] as num?)?.toInt() ?? 0);
  final name = (raw['name'] as String?) ?? '';
  final alternateName = raw['alternateName'] as String?;
  final rawRect = (raw['rect'] as List?)?.cast<num>();
  final rect = rawRect != null && rawRect.length == 4
      ? PdfRect(
          rawRect[0].toDouble() - bbLeft,
          rawRect[1].toDouble() - bbBottom,
          rawRect[2].toDouble() - bbLeft,
          rawRect[3].toDouble() - bbBottom,
        )
      : PdfRect.empty;
  final flags = (raw['flags'] as num?)?.toInt() ?? 0;
  final annotationFlags = (raw['annotationFlags'] as num?)?.toInt() ?? 0;
  final controlIndex = (raw['controlIndex'] as num?)?.toInt() ?? 0;
  final controlCount = (raw['controlCount'] as num?)?.toInt() ?? 1;

  final rawActions = raw['actions'] as Map?;
  final actions = rawActions == null
      ? null
      : PdfFormFieldActions(
          keystrokeScript: rawActions['keystrokeScript'] as String?,
          formatScript: rawActions['formatScript'] as String?,
          validateScript: rawActions['validateScript'] as String?,
          calculateScript: rawActions['calculateScript'] as String?,
        );

  switch (type) {
    case PdfFormFieldType.textField:
      return PdfTextFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
        value: (raw['value'] as String?) ?? '',
      );
    case PdfFormFieldType.checkBox:
      return PdfCheckBoxFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
        isChecked: (raw['isChecked'] as bool?) ?? false,
        exportValue: raw['exportValue'] as String?,
      );
    case PdfFormFieldType.radioButton:
      return PdfRadioButtonFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
        isChecked: (raw['isChecked'] as bool?) ?? false,
        exportValue: raw['exportValue'] as String?,
      );
    case PdfFormFieldType.comboBox:
    case PdfFormFieldType.listBox:
      final options = [
        for (final o in (raw['options'] as List? ?? const []))
          PdfFormFieldOption(
            index: ((o as Map)['index'] as num).toInt(),
            label: (o['label'] as String?) ?? '',
            isSelected: (o['isSelected'] as bool?) ?? false,
          ),
      ];
      final selectedIndices = [for (final idx in (raw['selectedIndices'] as List? ?? const [])) (idx as num).toInt()];
      if (type == PdfFormFieldType.comboBox) {
        return PdfComboBoxFormField(
          annotationIndex: annotationIndex,
          name: name,
          alternateName: alternateName,
          rect: rect,
          flags: flags,
          annotationFlags: annotationFlags,
          controlIndex: controlIndex,
          controlCount: controlCount,
          actions: actions,
          options: options,
          selectedIndices: selectedIndices,
          value: raw['value'] as String?,
        );
      }
      return PdfListBoxFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
        options: options,
        selectedIndices: selectedIndices,
      );
    case PdfFormFieldType.pushButton:
      return PdfPushButtonFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
      );
    case PdfFormFieldType.signature:
      return PdfSignatureFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
      );
    case PdfFormFieldType.unknown:
      return PdfUnknownFormField(
        annotationIndex: annotationIndex,
        name: name,
        alternateName: alternateName,
        rect: rect,
        flags: flags,
        annotationFlags: annotationFlags,
        controlIndex: controlIndex,
        controlCount: controlCount,
        actions: actions,
      );
  }
}
