// The named constructor parameters intentionally omit private field prefixes.
// ignore_for_file: prefer_initializing_formals

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';
// ignore: implementation_imports
import 'package:pdfrx_engine/src/native/pdf_file_cache.dart';
// ignore: implementation_imports
import 'package:pdfrx_engine/src/pdf_page_proxies.dart';

part 'src/annotations.dart';

const _kPasswordErrorCode = 'wrong-password';

/// CoreGraphics backed implementation of [PdfrxEntryFunctions].
class PdfrxCoreGraphicsEntryFunctions implements PdfrxEntryFunctions {
  static final _channel = MethodChannel('pdfrx_coregraphics');
  static bool _initialized = false;

  PdfrxCoreGraphicsEntryFunctions();

  @override
  Future<void> init() async {
    if (_initialized) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('initialize');
    } on MissingPluginException {
      // Older platform code may not implement an explicit initializer; that's fine.
    }
    _initialized = true;
  }

  @override
  Future<T> suspendPdfiumWorkerDuringAction<T>(
    FutureOr<T> Function() action,
  ) async {
    return await Future.sync(action);
  }

  @override
  Future<R> compute<M, R>(
    FutureOr<R> Function(M message) callback,
    M message,
  ) async {
    throw UnimplementedError(
      'compute() is not implemented for CoreGraphics backend.',
    );
  }

  @override
  Future<void> stopBackgroundWorker() async {
    throw UnimplementedError(
      'stopBackgroundWorker() is not implemented for CoreGraphics backend.',
    );
  }

  @override
  Future<PdfDocument> openAsset(
    String name, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) async {
    if (Pdfrx.loadAsset == null) {
      throw StateError(
        'Pdfrx.loadAsset is not set. Please set it before calling openAsset.',
      );
    }
    await init();
    final data = await Pdfrx.loadAsset!(name);
    return openData(
      data,
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      useProgressiveLoading: useProgressiveLoading,
      sourceName: 'asset:$name',
    );
  }

  @override
  Future<PdfDocument> openData(
    Uint8List data, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    String? sourceName,
    bool allowDataOwnershipTransfer = false,
    bool useProgressiveLoading = false,
    int? maxSizeToCacheOnMemory,
    void Function()? onDispose,
  }) async {
    await init();
    sourceName ??= _sourceNameFromData(data);
    return _openWithPassword(
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      sourceName: sourceName,
      useProgressiveLoading: useProgressiveLoading,
      onDispose: onDispose,
      opener: (password) async {
        final result = await _channel.invokeMapMethod<Object?, Object?>(
          'openDocument',
          {
            'sourceType': 'bytes',
            'bytes': data,
            'password': password,
            'sourceName': sourceName,
          },
        );
        return result;
      },
    );
  }

  static String _sourceNameFromData(Uint8List data) {
    final hash = data.fold<int>(
      0,
      (value, element) => ((value * 31) ^ element) & 0xFFFFFFFF,
    );
    return 'memory:$hash';
  }

  @override
  Future<PdfDocument> openFile(
    String filePath, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) async {
    await init();
    return _openWithPassword(
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      sourceName: 'file:$filePath',
      useProgressiveLoading: useProgressiveLoading,
      opener: (password) =>
          _channel.invokeMapMethod<Object?, Object?>('openDocument', {
            'sourceType': 'file',
            'path': filePath,
            'password': password,
            'sourceName': 'file:$filePath',
          }),
    );
  }

  @override
  Future<PdfDocument> openCustom({
    required FutureOr<int> Function(Uint8List buffer, int position, int size)
    read,
    required int fileSize,
    required String sourceName,
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
    int? maxSizeToCacheOnMemory,
    void Function()? onDispose,
  }) async {
    Directory? directory;
    var transferred = false;
    var released = false;
    Future<void> releaseSource() async {
      if (released) return;
      released = true;
      try {
        await directory?.delete(recursive: true);
      } finally {
        onDispose?.call();
      }
    }

    try {
      if (fileSize < 0) {
        throw ArgumentError.value(
          fileSize,
          'fileSize',
          'Must not be negative.',
        );
      }
      await init();
      final inMemory =
          maxSizeToCacheOnMemory == null || fileSize <= maxSizeToCacheOnMemory;
      final bytes = inMemory ? Uint8List(fileSize) : null;
      File? file;
      RandomAccessFile? output;
      if (bytes == null) {
        directory = await Directory.systemTemp.createTemp(
          'pdfrx-coregraphics-',
        );
        file = File('${directory.path}/document.pdf');
        output = await file.open(mode: FileMode.write);
      }
      try {
        final chunk = Uint8List(min(fileSize, 128 * 1024));
        var offset = 0;
        while (offset < fileSize) {
          final currentSize = min(chunk.length, fileSize - offset);
          final readCount = await read(chunk, offset, currentSize);
          if (readCount <= 0 || readCount > currentSize) {
            throw PdfException(
              'Invalid custom read count $readCount for $currentSize bytes at offset $offset.',
            );
          }
          // Positive short reads have always been supported by this backend.
          if (bytes != null) {
            bytes.setRange(offset, offset + readCount, chunk);
          } else {
            await output!.writeFrom(chunk, 0, readCount);
          }
          offset += readCount;
        }
      } finally {
        await output?.close();
      }
      return await _openWithPassword(
        passwordProvider: passwordProvider,
        firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
        sourceName: sourceName,
        useProgressiveLoading: useProgressiveLoading,
        onDispose: releaseSource,
        opener: (password) async {
          final result = await _channel.invokeMapMethod<Object?, Object?>(
            'openDocument',
            {
              'sourceType': inMemory ? 'bytes' : 'file',
              if (bytes != null) 'bytes': bytes else 'path': file!.path,
              'password': password,
              'sourceName': sourceName,
            },
          );
          // Once native owns a handle, only a successful close may release its
          // source, even if the Dart metadata cannot be constructed.
          transferred = result?['handle'] is int;
          return result;
        },
      );
    } finally {
      if (!transferred) await releaseSource();
    }
  }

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
  }) => pdfDocumentFromUri(
    uri,
    passwordProvider: passwordProvider,
    firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
    useProgressiveLoading: useProgressiveLoading,
    progressCallback: progressCallback,
    useRangeAccess: preferRangeAccess,
    headers: headers,
    timeout: timeout,
    entryFunctions: this,
  );

  @override
  Future<PdfDocument> createNew({required String sourceName}) async {
    await init();
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'createNewDocument',
      {'sourceName': sourceName},
    );
    if (result == null) {
      throw const PdfException('Failed to create empty PDF document.');
    }
    return _CoreGraphicsPdfDocument.fromPlatformMap(
      channel: _channel,
      result: result,
      sourceName: sourceName,
      useProgressiveLoading: false,
      onDispose: null,
    );
  }

  @override
  Future<PdfDocument> createFromJpegData(
    Uint8List jpegData, {
    required double width,
    required double height,
    required String sourceName,
  }) async {
    await init();
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'createDocumentFromJpegData',
      {
        'jpegData': jpegData,
        'width': width,
        'height': height,
        'sourceName': sourceName,
      },
    );
    if (result == null) {
      throw const PdfException('Failed to create PDF document from JPEG data.');
    }
    return _CoreGraphicsPdfDocument.fromPlatformMap(
      channel: _channel,
      result: result,
      sourceName: sourceName,
      useProgressiveLoading: false,
      onDispose: null,
    );
  }

  @override
  Future<void> configureFontEnvironment({
    String? fontCachePath,
    List<String> fontPaths = const [],
  }) async {
    // Custom font registration is not currently supported by the CoreGraphics bridge.
  }

  @override
  Future<void> reloadFonts() async {
    // CoreGraphics does not use PDFium's system font info callbacks.
  }

  @override
  Future<void> addFontData({
    required String face,
    required Uint8List data,
    String? resolvedFace,
  }) async {
    // Custom font registration is not currently supported by the CoreGraphics bridge.
  }

  @override
  Future<void> addFontFile({
    required String face,
    required String filePath,
    String? resolvedFace,
  }) async {
    // Custom font registration is not currently supported by the CoreGraphics bridge.
  }

  @override
  Future<void> clearAllFontData() async {
    // Custom font registration is not currently supported by the CoreGraphics bridge.
  }

  @override
  PdfrxBackendType get backendType => PdfrxBackendType.pdfKit;

  Future<PdfDocument> _openWithPassword({
    required PdfPasswordProvider? passwordProvider,
    required bool firstAttemptByEmptyPassword,
    required String sourceName,
    required bool useProgressiveLoading,
    required Future<Map<Object?, Object?>?> Function(String? password) opener,
    FutureOr<void> Function()? onDispose,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final String? password;
      if (firstAttemptByEmptyPassword && attempt == 0) {
        password = null;
      } else {
        password = await passwordProvider?.call();
        if (password == null) {
          throw const PdfPasswordException(
            'No password supplied by PasswordProvider.',
          );
        }
      }
      try {
        final result = await opener(password);
        if (result == null) {
          throw const PdfException('Failed to open PDF document.');
        }
        try {
          return _CoreGraphicsPdfDocument.fromPlatformMap(
            channel: _channel,
            result: result,
            sourceName: sourceName,
            useProgressiveLoading: useProgressiveLoading,
            onDispose: onDispose,
          );
        } catch (_) {
          // A native handle owns its source until close succeeds, even when the
          // returned page metadata cannot be used to construct a Dart document.
          final handle = result['handle'];
          if (handle is int) {
            await _channel.invokeMethod<void>('closeDocument', {
              'handle': handle,
            });
            await onDispose?.call();
          }
          rethrow;
        }
      } on PlatformException catch (e) {
        if (e.code == _kPasswordErrorCode) {
          // try again with the next password
          continue;
        }
        throw PdfException(e.message ?? 'Platform error: ${e.code}');
      }
    }
  }
}

class _CoreGraphicsPdfDocument extends PdfDocument
    implements PdfDocumentUpdateBatcher, PdfDocumentFormInfo {
  _CoreGraphicsPdfDocument._({
    required this.channel,
    required this.handle,
    required super.sourceName,
    required this.isEncrypted,
    required this.permissions,
    required this.formType,
    required this.useProgressiveLoading,
    this.onDispose,
  }) : subject = StreamController<PdfDocumentEvent>.broadcast();

  factory _CoreGraphicsPdfDocument.fromPlatformMap({
    required MethodChannel channel,
    required Map<Object?, Object?> result,
    required String sourceName,
    required bool useProgressiveLoading,
    FutureOr<void> Function()? onDispose,
  }) {
    final map = result.cast<String, Object?>();
    final handle =
        map['handle'] as int? ??
        (throw const PdfException(
          'Platform response missing document handle.',
        ));
    final isEncrypted = map['isEncrypted'] as bool? ?? false;
    final permissionsValue = map['permissions'] as Map<Object?, Object?>?;
    final permissions = permissionsValue == null
        ? null
        : PdfPermissions(
            (permissionsValue['flags'] as int?) ?? 0,
            (permissionsValue['revision'] as int?) ?? -1,
          );
    final formType = _formTypeFromCoreGraphics(map['formType'] as String?);
    final doc = _CoreGraphicsPdfDocument._(
      channel: channel,
      handle: handle,
      sourceName: sourceName,
      isEncrypted: isEncrypted,
      permissions: permissions,
      formType: formType,
      useProgressiveLoading: useProgressiveLoading,
      onDispose: onDispose,
    );
    final pageInfos = (map['pages'] as List<Object?>? ?? const <Object?>[])
        .map((e) => (e as Map<Object?, Object?>).cast<String, Object?>())
        .toList(growable: false);
    doc._pages = List.unmodifiable([
      for (var i = 0; i < pageInfos.length; i++)
        _CoreGraphicsPdfPage(
          document: doc,
          index: i,
          width: (pageInfos[i]['width'] as num?)?.toDouble() ?? 0.0,
          height: (pageInfos[i]['height'] as num?)?.toDouble() ?? 0.0,
          rotation: _rotationFromDegrees(pageInfos[i]['rotation'] as int? ?? 0),
        ),
    ]);
    doc._originalPageCount = doc._pages.length;
    // CoreGraphics loads all pages immediately, so notify load complete
    if (!useProgressiveLoading) {
      doc._notifyDocumentLoadComplete();
    }
    return doc;
  }

  void _notifyDocumentLoadComplete() {
    if (_disposed || _loadCompleteNotified) return;
    _loadCompleteNotified = true;
    subject.add(PdfDocumentLoadCompleteEvent(this));
  }

  static PdfPageRotation _rotationFromDegrees(int degrees) {
    switch (degrees % 360) {
      case 90:
        return PdfPageRotation.clockwise90;
      case 180:
        return PdfPageRotation.clockwise180;
      case 270:
        return PdfPageRotation.clockwise270;
      default:
        return PdfPageRotation.none;
    }
  }

  final MethodChannel channel;
  final int handle;
  final bool useProgressiveLoading;
  final FutureOr<void> Function()? onDispose;
  final StreamController<PdfDocumentEvent> subject;
  bool _disposed = false;
  Future<void>? _disposeFuture;
  bool _loadCompleteNotified = false;

  List<PdfPage> _pages = const [];
  int? _originalPageCount;

  @override
  final bool isEncrypted;

  @override
  final PdfPermissions? permissions;

  @override
  final PdfFormType formType;

  @override
  Stream<PdfDocumentEvent> get events => subject.stream;

  @override
  List<PdfPage> get pages => _pages;

  @override
  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    unawaited(subject.close());
    try {
      await channel.invokeMethod<void>('closeDocument', {'handle': handle});
    } on MissingPluginException {
      // Ignore if the platform does not provide explicit disposal.
    }
    // The native barrier has finished the active call and released PDFKit before
    // deleting an owned file or allowing the caller to release its input source.
    await onDispose?.call();
  }

  @override
  Future<void> loadPagesProgressively<T>({
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    Duration loadUnitDuration = const Duration(milliseconds: 250),
    int? startPageNumber,
  }) async {
    // PDFKit has already materialized all pages. In progressive mode the
    // completion event must be delivered here, after clients have subscribed.
    if (useProgressiveLoading) _notifyDocumentLoadComplete();
  }

  @override
  Future<List<PdfOutlineNode>> loadOutline() async {
    if (_disposed) return const [];
    try {
      final result = await channel.invokeListMethod<Object?>('loadOutline', {
        'handle': handle,
      });
      if (_disposed || result == null) {
        return const [];
      }
      return _parseOutline(result);
    } on MissingPluginException {
      return const [];
    }
  }

  List<PdfOutlineNode> _parseOutline(List<Object?> nodes) {
    return List.unmodifiable(
      nodes.map((node) {
        final map = (node as Map<Object?, Object?>).cast<String, Object?>();
        return PdfOutlineNode(
          title: map['title'] as String? ?? '',
          dest: _parseDest(map['dest'] as Map<Object?, Object?>?),
          children: _parseOutline(
            (map['children'] as List<Object?>?) ?? const [],
          ),
        );
      }),
    );
  }

  @override
  bool isIdenticalDocumentHandle(Object? other) {
    return other is _CoreGraphicsPdfDocument && other.handle == handle;
  }

  @override
  set pages(List<PdfPage> newPages) {
    final previousPageCount = _pages.length;
    final pages = <PdfPage>[];
    final changes = <int, PdfPageStatusChange>{};
    late final oldPageIndices = Map<PdfPage, int>.identity()
      ..addEntries([
        for (var i = 0; i < _pages.length; i++) MapEntry(_pages[i], i),
      ]);
    for (final newPage in newPages) {
      if (pages.length < _pages.length) {
        final old = _pages[pages.length];
        if (identical(newPage, old)) {
          pages.add(newPage);
          continue;
        }
      }

      if (newPage.unwrap<_CoreGraphicsPdfPage>() == null) {
        throw ArgumentError(
          'Unsupported PdfPage instances found at [${pages.length}]',
          'newPages',
        );
      }

      final newPageNumber = pages.length + 1;
      final updated = newPage.withPageNumber(newPageNumber);
      pages.add(updated);

      final oldPageIndex = oldPageIndices[newPage] ?? -1;
      if (oldPageIndex != -1) {
        changes[newPageNumber] = PdfPageStatusChange.moved(
          page: updated,
          oldPageNumber: oldPageIndex + 1,
        );
      } else {
        changes[newPageNumber] = PdfPageStatusChange.modified(page: updated);
      }
    }

    _pages = pages;
    if (changes.isNotEmpty || pages.length != previousPageCount) {
      _hasUnsavedChanges = true;
      _statusChangeBatcher.emitOrBuffer(changes, _emitPageStatusChanged);
    }
  }

  final _statusChangeBatcher = PdfPageStatusChangeBatcher();

  void _emitPageStatusChanged(Map<int, PdfPageStatusChange> changes) {
    if (!_disposed) {
      subject.add(PdfDocumentPageStatusChangedEvent(this, changes: changes));
    }
  }

  @override
  Future<T> batchUpdates<T>(FutureOr<T> Function() action) =>
      _statusChangeBatcher.run(action, _emitPageStatusChanged);

  bool _hasUnsavedChanges = false;

  @override
  bool get hasUnsavedChanges => _hasUnsavedChanges;

  @override
  Future<bool> assemble() async {
    throw UnimplementedError(
      'assemble() is not implemented for CoreGraphics backend.',
    );
  }

  @override
  Future<Uint8List> encodePdf({
    bool incremental = false,
    bool removeSecurity = false,
  }) async {
    if (_disposed) throw StateError('Document is disposed.');
    if (incremental) {
      throw UnsupportedError('PDFKit does not support incremental encoding.');
    }
    if (isEncrypted) {
      throw UnsupportedError(
        'Encoding encrypted documents is not supported by this backend.',
      );
    }
    if (_pages.length != _originalPageCount) {
      throw UnsupportedError('Encoding rearranged pages is not supported.');
    }
    for (var i = 0; i < _pages.length; i++) {
      final page = _pages[i];
      if (page is! _CoreGraphicsPdfPage ||
          !identical(page._document, this) ||
          page.index != i) {
        throw UnsupportedError(
          'Encoding rearranged pages requires assemble(), which is not supported.',
        );
      }
    }
    final Uint8List? result;
    try {
      result = await channel.invokeMethod<Uint8List>('encodePdf', {
        'handle': handle,
      });
    } on PlatformException catch (e) {
      if (e.code == 'unsupported') {
        throw UnsupportedError(e.message ?? 'Unsupported PDF.');
      }
      throw PdfException(e.message ?? e.code);
    }
    if (_disposed || result == null) {
      throw StateError('Document is no longer available.');
    }
    return result;
  }

  @override
  Future<T> useNativeDocumentHandle<T>(
    FutureOr<T> Function(int nativeDocumentHandle) task,
  ) {
    throw UnimplementedError(
      'useNativeDocumentHandle() is not implemented for CoreGraphics backend.',
    );
  }

  @override
  Future<void> reloadPages({List<int>? pageNumbersToReload}) {
    throw UnimplementedError(
      'reloadPages() is not implemented for CoreGraphics backend.',
    );
  }
}

class _CoreGraphicsPageImage implements PdfPageImageObject {
  _CoreGraphicsPageImage(
    this.page,
    this.path,
    this.width,
    this.height,
    this.bounds,
    this._clippedBounds,
    this._transform,
  );
  @override
  final _CoreGraphicsPdfPage page;
  final List<String> path;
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
      : PdfPageClippedImage.fromPlacement(
          image: this,
          bounds: _clippedBounds,
          transform: _transform,
        );

  @override
  Future<PdfRawImage?> loadImage() async {
    if (!page._canReadImages) return null;
    final reply = await page._document.channel.invokeMapMethod<String, Object?>(
      'decodePageImage',
      {'handle': page._document.handle, 'pageIndex': page.index, 'path': path},
    );
    if (!page._canReadImages || reply == null) return null;
    return PdfRawImage.create(
      reply['pixels'] as Uint8List,
      width: width,
      height: height,
      format: PdfPixelFormat.values.byName(reply['format'] as String),
    );
  }
}

class _CoreGraphicsPdfPage extends PdfPage
    with PdfPageLinkCache
    implements PdfPageAnnotationEditor, PdfPageFormEditor {
  _CoreGraphicsPdfPage({
    required _CoreGraphicsPdfDocument document,
    required this.index,
    required double width,
    required double height,
    required PdfPageRotation rotation,
  }) : _document = document,
       _width = width,
       _height = height,
       _rotation = rotation;

  final _CoreGraphicsPdfDocument _document;
  final int index;
  final double _width;
  final double _height;
  final PdfPageRotation _rotation;

  @override
  PdfDocument get document => _document;

  @override
  double get width => _width;

  @override
  double get height => _height;

  @override
  PdfPageRotation get rotation => _rotation;

  @override
  int get pageNumber => index + 1;

  @override
  bool get isLoaded => !_document._disposed;

  Future<T?> _annotationCall<T>(
    String method, [
    Map<String, Object?> parameters = const {},
  ]) async {
    if (_document._disposed) throw StateError('Document is disposed.');
    try {
      final result = await _document.channel.invokeMethod<T>(method, {
        'handle': _document.handle,
        'pageIndex': index,
        ...parameters,
      });
      if (_document._disposed) throw StateError('Document is disposed.');
      return result;
    } on PlatformException catch (e) {
      switch (e.code) {
        case 'annotation-index':
          throw RangeError(e.message);
        case 'annotation-argument':
          throw ArgumentError(e.message);
        case 'annotation-unsupported':
          throw UnsupportedError(e.message ?? 'Unsupported annotation.');
        default:
          throw PdfException(e.message ?? e.code);
      }
    }
  }

  void _annotationsChanged() {
    if (_document._disposed) return;
    _document._hasUnsavedChanges = true;
    final changes = <int, PdfPageStatusChange>{};
    for (var i = 0; i < _document.pages.length; i++) {
      final page = _document.pages[i];
      if (identical(page.unwrap<_CoreGraphicsPdfPage>(), this)) {
        changes[i + 1] = PdfPageStatusChange.modified(
          page: page,
          isContentChanged: true,
          isTextChanged: false,
        );
      }
    }
    if (changes.isNotEmpty) {
      _document._statusChangeBatcher.emitOrBuffer(
        changes,
        _document._emitPageStatusChanged,
      );
    }
  }

  @override
  Future<List<PdfAnnotation>> loadAnnotations() async {
    final result = await _annotationCall<List<Object?>>('loadAnnotations');
    if (result == null) throw StateError('Page is no longer available.');
    return List.unmodifiable(
      result.map(
        (raw) => _annotationFromCoreGraphicsMap(raw as Map<Object?, dynamic>),
      ),
    );
  }

  @override
  Future<PdfAnnotation> addAnnotation(PdfAnnotation annotation) =>
      _writeAnnotation('addAnnotation', annotation);

  @override
  Future<PdfAnnotation> updateAnnotation(int index, PdfAnnotation annotation) {
    if (index < 0) throw RangeError.value(index, 'index');
    return _writeAnnotation('updateAnnotation', annotation, index: index);
  }

  @override
  Future<PdfAnnotation> replaceAnnotation(int index, PdfAnnotation annotation) {
    if (index < 0) throw RangeError.value(index, 'index');
    return _writeAnnotation('replaceAnnotation', annotation, index: index);
  }

  Future<PdfAnnotation> _writeAnnotation(
    String method,
    PdfAnnotation annotation, {
    int? index,
  }) async {
    _validateEditableCoreGraphicsAnnotation(annotation);
    final result = await _annotationCall<Map<Object?, dynamic>>(method, {
      'annotation': _annotationToCoreGraphicsMap(annotation),
      'index': ?index,
    });
    if (result == null) throw StateError('Page is no longer available.');
    _annotationsChanged();
    return _annotationFromCoreGraphicsMap(result);
  }

  @override
  Future<bool> removeAnnotation(int index) async {
    final removed = await _annotationCall<bool>('removeAnnotation', {
      'index': index,
    });
    if (removed == null) throw StateError('Page is no longer available.');
    if (removed) _annotationsChanged();
    return removed;
  }

  Future<T?> _formCall<T>(
    String method, [
    Map<String, Object?> parameters = const {},
  ]) async {
    if (_document._disposed) throw StateError('Document is disposed.');
    try {
      final result = await _document.channel.invokeMethod<T>(method, {
        'handle': _document.handle,
        'pageIndex': index,
        ...parameters,
      });
      if (_document._disposed) throw StateError('Document is disposed.');
      return result;
    } on PlatformException catch (e) {
      switch (e.code) {
        case 'form-index':
          throw RangeError(e.message);
        case 'form-argument':
          throw ArgumentError(e.message);
        case 'form-readonly':
          throw UnsupportedError(e.message ?? 'Form field is read-only.');
        case 'form-unsupported':
          throw UnsupportedError(e.message ?? 'Unsupported form field.');
        default:
          throw PdfException(e.message ?? e.code);
      }
    }
  }

  @override
  Future<List<PdfFormField>> loadFormFields() async {
    final result = await _formCall<List<Object?>>('loadFormFields');
    if (result == null) throw StateError('Page is no longer available.');
    return List.unmodifiable(
      result.map(
        (raw) => _formFieldFromCoreGraphicsMap(raw as Map<Object?, dynamic>),
      ),
    );
  }

  @override
  Future<PdfFormField> updateFormField(
    PdfFormField field, {
    bool ignoreReadOnly = false,
  }) async {
    _validateEditableCoreGraphicsFormField(field);
    final payload = _formFieldToCoreGraphicsMap(field);
    if (ignoreReadOnly) payload['ignoreReadOnly'] = true;
    final result = await _formCall<Map<Object?, dynamic>>('updateFormField', {
      'field': payload,
    });
    if (result == null) throw StateError('Page is no longer available.');
    _annotationsChanged();
    return _formFieldFromCoreGraphicsMap(result);
  }

  @override
  Future<PdfFormActionResult> activateFormButton(int annotationIndex) async {
    if (annotationIndex < 0) {
      throw RangeError.value(annotationIndex, 'annotationIndex');
    }
    final result = await _formCall<Map<Object?, dynamic>>(
      'activateFormButton',
      {'annotationIndex': annotationIndex},
    );
    if (result == null) throw StateError('Page is no longer available.');
    final map = result.cast<String, Object?>();
    final didModify = map['didModifyForm'] as bool? ?? false;
    if (didModify) _annotationsChanged();
    final uriStr = map['uri'] as String?;
    final destPage = (map['destPageNumber'] as num?)?.toInt();
    return PdfFormActionResult(
      uri: uriStr != null ? Uri.tryParse(uriStr) : null,
      dest: destPage != null
          ? PdfDest(destPage, PdfDestCommand.xyz, null)
          : null,
      namedAction: map['namedAction'] as String?,
      didModifyForm: didModify,
    );
  }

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
    PdfAnnotationRenderingMode annotationRenderingMode =
        PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) async {
    if (_document._disposed) {
      return null;
    }
    final token = cancellationToken as _CoreGraphicsCancellationToken?;
    if (token?.isCanceled == true) {
      return null;
    }

    // PDFKit renders a flattened page, so both dark modes invert the full bitmap.
    final invert =
        (flags &
            (PdfPageRenderFlags.darkMode | PdfPageRenderFlags.invertColors)) !=
        0;
    final backdrop = backgroundColor ?? (invert ? 0xff000000 : 0xffffffff);
    final targetFullWidth = max(1, (fullWidth ?? width ?? this.width).round());
    final targetFullHeight = max(
      1,
      (fullHeight ?? height ?? this.height).round(),
    );
    final targetWidth = max(1, (width ?? targetFullWidth));
    final targetHeight = max(1, (height ?? targetFullHeight));

    final requestId = _CoreGraphicsCancellationToken.nextRequestId();
    token?._attach(requestId, _document.channel);
    final Map<Object?, Object?>? result;
    try {
      result = await _document.channel.invokeMapMethod<Object?, Object?>(
        'renderPage',
        {
          'handle': _document.handle,
          'requestId': requestId,
          'priority': (priority ?? PdfPageRenderPriority.normal).index,
          'pageIndex': index,
          'x': x,
          'y': y,
          'width': targetWidth,
          'height': targetHeight,
          'fullWidth': targetFullWidth,
          'fullHeight': targetFullHeight,
          'backgroundColor': invert ? backdrop ^ 0x00ffffff : backdrop,
          'invert': invert,
          'rotation': rotationOverride != null
              ? (rotationOverride.index - rotation.index + 4) & 3
              : 0,
          'flags': flags,
          'renderAnnotations':
              annotationRenderingMode != PdfAnnotationRenderingMode.none,
          'renderForms':
              annotationRenderingMode ==
              PdfAnnotationRenderingMode.annotationAndForms,
        },
      );
    } on MissingPluginException {
      return null;
    } finally {
      token?._detach(requestId);
    }
    if (_document._disposed || token?.isCanceled == true) {
      return null;
    }
    if (result == null) {
      return null;
    }
    final map = result.cast<String, Object?>();
    final pixels = map['pixels'];
    if (pixels is! Uint8List) {
      throw const PdfException('renderPage did not return pixel data.');
    }
    final renderedWidth = map['width'] as int? ?? targetWidth;
    final renderedHeight = map['height'] as int? ?? targetHeight;
    return _CoreGraphicsPdfImage(
      width: renderedWidth,
      height: renderedHeight,
      pixels: pixels,
    );
  }

  @override
  PdfPageRenderCancellationToken createCancellationToken() =>
      _CoreGraphicsCancellationToken._();

  @override
  Future<List<PdfPageImageObject>> loadImages() async {
    if (!_canReadImages) return const [];
    final rows = await _document.channel.invokeListMethod<Object?>(
      'listPageImages',
      {'handle': _document.handle, 'pageIndex': index},
    );
    if (!_canReadImages || rows == null) return const [];
    return List.unmodifiable(
      rows.map((row) {
        final item = row as Map;
        final bounds = (item['bounds'] as List).cast<num>();
        final clippedBounds = (item['clippedBounds'] as List?)?.cast<num>();
        final transform = (item['transform'] as List?)?.cast<num>();
        return _CoreGraphicsPageImage(
          this,
          (item['path'] as List).cast<String>(),
          item['width'] as int,
          item['height'] as int,
          PdfRect(
            bounds[0].toDouble(),
            bounds[1].toDouble(),
            bounds[2].toDouble(),
            bounds[3].toDouble(),
          ),
          clippedBounds == null
              ? null
              : PdfRect(
                  clippedBounds[0].toDouble(),
                  clippedBounds[1].toDouble(),
                  clippedBounds[2].toDouble(),
                  clippedBounds[3].toDouble(),
                ),
          transform?.map((v) => v.toDouble()).toList(),
        );
      }),
    );
  }

  bool get _canReadImages =>
      isLoaded &&
      ((index < _document.pages.length &&
              identical(
                _document.pages[index].unwrap<_CoreGraphicsPdfPage>(),
                this,
              )) ||
          _document.pages.any(
            (p) => identical(p.unwrap<_CoreGraphicsPdfPage>(), this),
          ));

  @override
  Future<PdfPageRawText?> loadText() async {
    if (_document._disposed) return null;
    try {
      final result = await _document.channel.invokeMapMethod<Object?, Object?>(
        'loadPageText',
        {'handle': _document.handle, 'pageIndex': index},
      );
      if (_document._disposed || result == null) {
        return null;
      }
      final map = result.cast<String, Object?>();
      final text = map['text'] as String?;
      final rects = (map['rects'] as List<Object?>?)
          ?.map((e) => (e as Map<Object?, Object?>).cast<String, Object?>())
          .map(
            (rect) => PdfRect(
              (rect['left'] as num).toDouble(),
              (rect['top'] as num).toDouble(),
              (rect['right'] as num).toDouble(),
              (rect['bottom'] as num).toDouble(),
            ),
          )
          .toList(growable: false);
      if (text == null || rects == null) {
        return null;
      }
      return PdfPageRawText(text, rects);
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<List<PdfLink>> loadLinksUncached(bool enableAutoLinkDetection) async {
    if (_document._disposed) return const [];
    try {
      final result = await _document.channel.invokeListMethod<Object?>(
        'loadPageLinks',
        {
          'handle': _document.handle,
          'pageIndex': index,
          'enableAutoLinkDetection': enableAutoLinkDetection,
        },
      );
      if (_document._disposed || result == null) {
        return const [];
      }
      final links = result
          .map((entry) {
            final map = (entry as Map<Object?, Object?>)
                .cast<String, Object?>();
            final rects =
                (map['rects'] as List<Object?>?)
                    ?.map(
                      (rect) => (rect as Map<Object?, Object?>)
                          .cast<String, Object?>(),
                    )
                    .map(
                      (rect) => PdfRect(
                        (rect['left'] as num).toDouble(),
                        (rect['top'] as num).toDouble(),
                        (rect['right'] as num).toDouble(),
                        (rect['bottom'] as num).toDouble(),
                      ),
                    )
                    .toList(growable: false) ??
                const <PdfRect>[];
            final url = map['url'] as String?;
            final destMap = map['dest'] as Map<Object?, Object?>?;

            final annotationData = map['annotation'] as Map<Object?, Object?>?;
            final annotation = annotationData != null
                ? PdfAnnotation(
                    title: annotationData['title'] as String?,
                    content: annotationData['content'] as String?,
                    subject: annotationData['subject'] as String?,
                    modificationDate: PdfDateTime.fromPdfDateString(
                      annotationData['modificationDate'] as String?,
                    ),
                    creationDate: PdfDateTime.fromPdfDateString(
                      annotationData['creationDate'] as String?,
                    ),
                  )
                : null;

            return PdfLink(
              rects,
              url: url == null ? null : Uri.tryParse(url),
              dest: _parseDest(destMap, defaultPageNumber: pageNumber),
              annotation: annotation,
            );
          })
          .toList(growable: false);
      return List.unmodifiable(links);
    } on MissingPluginException {
      return const [];
    }
  }
}

class _CoreGraphicsPdfImage implements PdfImage {
  _CoreGraphicsPdfImage({
    required int width,
    required int height,
    required Uint8List pixels,
  }) : _width = width,
       _height = height,
       _pixels = pixels;

  final int _width;
  final int _height;
  Uint8List _pixels;
  bool _disposed = false;

  @override
  int get width => _width;

  @override
  int get height => _height;

  @override
  Uint8List get pixels {
    if (_disposed) {
      throw StateError('PdfImage has been disposed.');
    }
    return _pixels;
  }

  @override
  void dispose() {
    _disposed = true;
    _pixels = Uint8List(0);
  }
}

class _CoreGraphicsCancellationToken implements PdfPageRenderCancellationToken {
  _CoreGraphicsCancellationToken._();

  bool _isCanceled = false;
  final _requests = <String, MethodChannel>{};
  static final _requestPrefix =
      '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(0x100000000)}';
  static int _nextRequest = 0;

  static String nextRequestId() => '$_requestPrefix-${_nextRequest++}';

  void _attach(String requestId, MethodChannel channel) =>
      _requests[requestId] = channel;

  void _detach(String requestId) => _requests.remove(requestId);

  @override
  void cancel() {
    if (_isCanceled) return;
    _isCanceled = true;
    for (final entry in _requests.entries) {
      unawaited(_cancelNative(entry.value, entry.key));
    }
  }

  Future<void> _cancelNative(MethodChannel channel, String requestId) async {
    try {
      await channel.invokeMethod<void>('cancelRequest', {
        'requestId': requestId,
      });
    } on MissingPluginException {
      // Older platform bridges still discard canceled results on the Dart side.
    } on PlatformException {
      // Cancellation is best-effort if the engine is already shutting down.
    }
  }

  @override
  bool get isCanceled => _isCanceled;
}

PdfDest? _parseDest(Map<Object?, Object?>? dest, {int defaultPageNumber = 1}) {
  if (dest == null) return null;
  final map = dest.cast<String, Object?>();
  return PdfDest(
    map['page'] as int? ?? defaultPageNumber,
    _tryParseDestCommand(map['command'] as String?),
    (map['params'] as List<Object?>?)
        ?.map((value) {
          if (value == null) return null;
          if (value is num) return value.toDouble();
          return null;
        })
        .toList(growable: false),
  );
}

PdfDestCommand _tryParseDestCommand(String? commandName) {
  try {
    if (commandName == null) {
      return PdfDestCommand.unknown;
    }
    return PdfDestCommand.parse(commandName);
  } catch (e) {
    return PdfDestCommand.unknown;
  }
}

PdfFormType _formTypeFromCoreGraphics(String? raw) => switch (raw) {
  'acroForm' => PdfFormType.acroForm,
  'xfaFull' => PdfFormType.xfaFull,
  'xfaForeground' => PdfFormType.xfaForeground,
  _ => PdfFormType.none,
};

void _validateEditableCoreGraphicsFormField(PdfFormField field) {
  if (field.annotationIndex < 0) {
    throw RangeError.value(field.annotationIndex, 'annotationIndex');
  }
  switch (field) {
    case PdfPushButtonFormField():
    case PdfSignatureFormField():
    case PdfUnknownFormField():
      throw UnsupportedError(
        'Form field type ${field.type.name} is not editable.',
      );
    case PdfComboBoxFormField():
      if (field.selectedIndices.length > 1) {
        throw ArgumentError(
          'Combo box supports at most one selected index.',
          'selectedIndices',
        );
      }
    case PdfTextFormField():
    case PdfCheckBoxFormField():
    case PdfRadioButtonFormField():
    case PdfListBoxFormField():
      break;
  }
}

Map<String, Object?> _formFieldToCoreGraphicsMap(PdfFormField field) {
  final base = <String, Object?>{
    'annotationIndex': field.annotationIndex,
    'type': field.type.name,
  };
  switch (field) {
    case PdfTextFormField():
      base['value'] = field.value;
    case PdfCheckBoxFormField():
      base['isChecked'] = field.isChecked;
    case PdfRadioButtonFormField():
      base['isChecked'] = field.isChecked;
    case PdfComboBoxFormField():
      base['selectedIndices'] = field.selectedIndices;
      if (field.value != null) base['value'] = field.value;
    case PdfListBoxFormField():
      base['selectedIndices'] = field.selectedIndices;
    case PdfPushButtonFormField():
    case PdfSignatureFormField():
    case PdfUnknownFormField():
      break;
  }
  return base;
}

PdfFormField _formFieldFromCoreGraphicsMap(Map<Object?, dynamic> raw) {
  final m = raw.cast<String, Object?>();
  final annotationIndex = (m['annotationIndex'] as num).toInt();
  final typeName = m['type'] as String? ?? 'unknown';
  final name = m['name'] as String? ?? '';
  final alternateName = m['alternateName'] as String?;
  final rectList = (m['rect'] as List<Object?>)
      .map((e) => (e as num).toDouble())
      .toList(growable: false);
  final rect = PdfRect(rectList[0], rectList[1], rectList[2], rectList[3]);
  final flags = (m['flags'] as num?)?.toInt() ?? 0;
  final annotationFlags = (m['annotationFlags'] as num?)?.toInt() ?? 0;
  final controlIndex = (m['controlIndex'] as num?)?.toInt() ?? 0;
  final controlCount = (m['controlCount'] as num?)?.toInt() ?? 1;

  List<PdfFormFieldOption> parseOptions() {
    final rawOpts = m['options'] as List<Object?>? ?? const [];
    return List<PdfFormFieldOption>.unmodifiable(
      rawOpts.map((item) {
        final o = (item as Map<Object?, Object?>).cast<String, Object?>();
        return PdfFormFieldOption(
          index: (o['index'] as num).toInt(),
          label: o['label'] as String? ?? '',
          isSelected: o['isSelected'] as bool? ?? false,
        );
      }),
    );
  }

  List<int> parseSelectedIndices() {
    final rawSel = m['selectedIndices'] as List<Object?>? ?? const [];
    return List<int>.unmodifiable(rawSel.map((e) => (e as num).toInt()));
  }

  final rawActions = m['actions'] as Map<Object?, Object?>?;
  final actions = rawActions == null
      ? null
      : PdfFormFieldActions(
          keystrokeScript: rawActions['keystrokeScript'] as String?,
          formatScript: rawActions['formatScript'] as String?,
          validateScript: rawActions['validateScript'] as String?,
          calculateScript: rawActions['calculateScript'] as String?,
        );

  return switch (typeName) {
    'textField' => PdfTextFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
      value: m['value'] as String? ?? '',
    ),
    'checkBox' => PdfCheckBoxFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
      isChecked: m['isChecked'] as bool? ?? false,
      exportValue: m['exportValue'] as String?,
    ),
    'radioButton' => PdfRadioButtonFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
      isChecked: m['isChecked'] as bool? ?? false,
      exportValue: m['exportValue'] as String?,
    ),
    'comboBox' => PdfComboBoxFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
      options: parseOptions(),
      selectedIndices: parseSelectedIndices(),
      value: m['value'] as String?,
    ),
    'listBox' => PdfListBoxFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
      options: parseOptions(),
      selectedIndices: parseSelectedIndices(),
    ),
    'pushButton' => PdfPushButtonFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
    ),
    'signature' => PdfSignatureFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
    ),
    _ => PdfUnknownFormField(
      annotationIndex: annotationIndex,
      name: name,
      alternateName: alternateName,
      rect: rect,
      flags: flags,
      annotationFlags: annotationFlags,
      controlIndex: controlIndex,
      controlCount: controlCount,
      actions: actions,
    ),
  };
}
