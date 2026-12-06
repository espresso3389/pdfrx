import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;
import 'package:pdfium_dart/pdfium_dart.dart' as pdfium_bindings;
import 'package:synchronized/extension.dart';

import '../pdf_document.dart';
import '../pdf_disk_cache_policy.dart';
import '../pdf_exception.dart';
import '../pdfrx.dart';
import '../pdfrx_entry_functions.dart';
import '../pdfrx_initialize_dart.dart';
import 'http_cache_control.dart';
import 'pdf_disk_cache.dart';

String _fmtBytes(int bytes) =>
    bytes >= 1024 * 1024 ? '${(bytes / (1024 * 1024)).toStringAsFixed(2)}MB' : '${(bytes / 1024).toStringAsFixed(1)}KB';

final _rafFinalizer = Finalizer<RandomAccessFile>((raf) {
  // Attempt to close the file if it hasn't been closed explicitly.
  // Use try-catch as close might fail or already be closed.
  try {
    raf.close();
    // Consider adding logging here if needed for debugging finalization.
    // print('PdfFileCache: Finalizer closed RandomAccessFile.');
  } catch (_) {
    // Ignore errors during finalization.
  }
});

/// PDF file cache backed by a file.
///
/// The cache directory used by this class is obtained using [Pdfrx.cacheDirectoryPath].
///
/// For Flutter, `pdfrxFlutterInitialize` should be called explicitly or implicitly before using this class.
/// For Dart only, call [pdfrxInitialize] or explicitly set [Pdfrx.cacheDirectoryPath].
class PdfFileCache {
  PdfFileCache(this.file);

  /// Default cache block size is 1MB.
  static const defaultBlockSize = 1024 * 1024;

  /// Cache file.
  final File file;

  late Uint8List _cacheState;
  int? _cacheBlockSize;
  int? _cacheBlockCount;
  int? _fileSize;
  int? _headerSize;
  int? _cacheStatePosition;
  HttpCacheControlState _cacheControlState = HttpCacheControlState.empty;
  bool _initialized = false;
  RandomAccessFile? _raf;
  Map<int, Uint8List>? _memoryBlocks;
  final _ioLock = Object();
  PdfDiskCacheLease? _lease;

  int get blockSize => _cacheBlockSize!;

  int get totalBlocks => _cacheBlockCount!;

  int get fileSize => _fileSize!;

  String get filePath => file.path;

  HttpCacheControlState get cacheControlState => _cacheControlState;

  /// Number of bytes cached.
  int get cachedBytes {
    if (!isInitialized) return 0;
    var bytesCached = 0;
    for (var i = 0; i < totalBlocks; i++) {
      if (isCached(i)) {
        bytesCached += min(blockSize, fileSize - i * blockSize);
      }
    }
    return bytesCached;
  }

  /// Whether every block of the file is resident, so the cache file holds the
  /// complete document rather than a sparse copy of it.
  ///
  /// Only worth asking before treating the cache file as a plain PDF. A sparse
  /// cache file is not a truncated PDF -- it is a full-length one with holes of
  /// zeroes where blocks were never fetched -- which pdfium opens without
  /// complaint and renders as blank pages.
  bool get isFullyCached {
    if (!isInitialized) return false;
    for (var i = 0; i < totalBlocks; i++) {
      if (!isCached(i)) return false;
    }
    return true;
  }

  bool get isInitialized => _initialized;

  Future<void> close() {
    final lease = _lease;
    if (lease != null) {
      return lease.close(_close, retain: isInitialized && _memoryBlocks == null);
    }
    return _close();
  }

  Future<void> _close() async {
    if (_memoryBlocks != null) {
      _memoryBlocks!.clear();
      _cacheControlState = HttpCacheControlState.empty;
      _initialized = false;
    }
    await _closeFile();
  }

  Future<void> _closeFile() => _ioLock.synchronized(_closeFileUnlocked);

  Future<void> _closeFileUnlocked() async {
    final raf = _raf;
    if (raf != null) {
      _rafFinalizer.detach(this); // Detach from finalizer since we are closing explicitly
      _raf = null;
      await raf.close();
    }
  }

  Future<void> deleteCacheFile() async {
    _initialized = false;
    await close();
    try {
      await file.delete();
    } catch (_) {}
  }

  Future<void> _ensureFileOpen() async {
    if (_lease?.isClosed ?? false) throw StateError('HTTP cache is closed');
    if (_raf == null) {
      _raf = await file.open(mode: FileMode.append);
      // Attach the file handle to the finalizer, associated with 'this' cache instance.
      _rafFinalizer.attach(this, _raf!, detach: this);
    }
  }

  Future<void> _read(List<int> buffer, int bufferPosition, int position, int size) =>
      _ioLock.synchronized(() => _readUnlocked(buffer, bufferPosition, position, size));

  Future<void> _readUnlocked(List<int> buffer, int bufferPosition, int position, int size) async {
    await _ensureFileOpen();
    await _raf!.setPosition(position);
    final bytesRead = await _raf!.readInto(buffer, bufferPosition, bufferPosition + size);
    if (bytesRead != size) throw const PdfException('Truncated cache file');
  }

  Future<void> _write(int position, List<int> bytes) => _ioLock.synchronized(() => _writeUnlocked(position, bytes));

  Future<void> _writeUnlocked(int position, List<int> bytes) async {
    if (_memoryBlocks != null) return;
    await _ensureFileOpen();
    await _raf!.setPosition(position);
    await _raf!.writeFrom(bytes, 0);
  }

  Future<int> _getSize() => _ioLock.synchronized(() async {
    await _ensureFileOpen();
    return await _raf!.length();
  });

  Future<void> read(List<int> buffer, int bufferPosition, int position, int size) => _ioLock.synchronized(() async {
    final memory = _memoryBlocks;
    if (memory == null) {
      await _readUnlocked(buffer, bufferPosition, _headerSize! + position, size);
      return;
    }
    while (size > 0) {
      final block = position ~/ blockSize;
      final offset = position % blockSize;
      final count = min(size, blockSize - offset);
      final bytes = memory[block];
      if (bytes == null) throw const PdfException('Missing volatile cache block');
      buffer.setRange(bufferPosition, bufferPosition + count, bytes, offset);
      position += count;
      bufferPosition += count;
      size -= count;
    }
  });

  Future<void> write(int position, List<int> bytes) => _ioLock.synchronized(() async {
    final memory = _memoryBlocks;
    if (memory == null) {
      await _writeUnlocked(_headerSize! + position, bytes);
      return;
    }
    for (var source = 0; source < bytes.length;) {
      final block = position ~/ blockSize;
      final offset = position % blockSize;
      final count = min(bytes.length - source, blockSize - offset);
      final target = memory.putIfAbsent(
        block,
        () => Uint8List(fileSize > 0 ? min(blockSize, fileSize - block * blockSize) : blockSize),
      );
      target.setRange(offset, offset + count, bytes, source);
      source += count;
      position += count;
    }
  });

  /// Keep no-store responses only in memory for the current document's lifetime.
  Future<void> _useMemoryOnly({bool preserveContents = true}) => _ioLock.synchronized(() async {
    if (_memoryBlocks != null) return;
    final blocks = <int, Uint8List>{};
    if (preserveContents && isInitialized) {
      for (var block = 0; block < totalBlocks; block++) {
        if (!isCached(block)) continue;
        final bytes = Uint8List(min(blockSize, fileSize - block * blockSize));
        await _readUnlocked(bytes, 0, _headerSize! + block * blockSize, bytes.length);
        blocks[block] = bytes;
      }
    }
    await _closeFileUnlocked();
    _memoryBlocks = blocks;
    if (await file.exists()) await file.delete();
  });

  bool isCached(int block) => _cacheState[block >> 3] & (1 << (block & 7)) != 0;

  Future<void> setCached(int startBlock, {int? lastBlock}) async {
    lastBlock ??= startBlock;
    for (var i = startBlock; i <= lastBlock; i++) {
      _cacheState[i >> 3] |= 1 << (i & 7);
    }
    await _saveCacheState();
  }

  static const header1Size = 16;
  static const headerMagic = 34567;
  // Older clients must discard strict caches before adding unconditional ranges.
  static const _pinnedHeaderMagic = 34568;
  bool _pinnedFormat = false;
  static const dataStrSizeMax = 128;

  Future<void> _saveCacheState() => _write(_cacheStatePosition!, _cacheState);

  static Future<PdfFileCache> fromFile(File file) async {
    final cache = PdfFileCache(file);
    await cache._reloadFile();
    return cache;
  }

  Future<void> _reloadFile() async {
    try {
      final header = Uint8List(header1Size);
      await _read(header, 0, 0, header.length);
      final headerInt = header.buffer.asInt32List();
      _pinnedFormat = headerInt[0] == _pinnedHeaderMagic;
      if (!_pinnedFormat && headerInt[0] != headerMagic) {
        throw const PdfException('Invalid cache file');
      }
      _fileSize = headerInt[1];
      _cacheBlockSize = headerInt[2];
      // A zero size is an unfinished unknown-length download, not a reusable PDF.
      if (_fileSize! <= 0 || _cacheBlockSize! <= 0) throw const PdfException('Invalid cache file');
      _cacheBlockCount = (_fileSize! + blockSize - 1) ~/ blockSize;
      final dataStrSize = headerInt[3];
      if (dataStrSize < 0 || dataStrSize > dataStrSizeMax) {
        throw const PdfException('Invalid cache file');
      }
      _cacheStatePosition = header1Size + dataStrSizeMax;

      if (dataStrSize != 0) {
        final dataStrBytes = Uint8List(dataStrSize);
        await _read(dataStrBytes, 0, header1Size, dataStrBytes.length);
        _cacheControlState = HttpCacheControlState.parseDataStr(utf8.decode(dataStrBytes));
      } else {
        _cacheControlState = HttpCacheControlState.empty;
      }

      final stateSize = (_cacheBlockCount! + 7) >> 3;
      final physicalSize = await _getSize();
      if (_cacheStatePosition! + stateSize > physicalSize) throw const PdfException('Truncated cache file');
      final data = _cacheState = Uint8List(stateSize);
      _headerSize = _cacheStatePosition! + data.length;
      await _read(data, 0, _cacheStatePosition!, data.length);

      for (var block = totalBlocks - 1; block >= 0; block--) {
        if (!isCached(block)) continue;
        if (_headerSize! + min((block + 1) * blockSize, fileSize) > physicalSize) {
          throw const PdfException('Truncated cache file');
        }
        break;
      }
      _initialized = true;
    } catch (_) {
      if ((_cacheBlockSize ?? 0) <= 0) _cacheBlockSize = null;
      _cacheControlState = HttpCacheControlState.empty;
      _initialized = false;
    }
  }

  Future<void> invalidateCache() async {
    if (_memoryBlocks != null) {
      _memoryBlocks!.clear();
    } else {
      await _ioLock.synchronized(() async {
        await _ensureFileOpen();
        await _raf!.truncate(0);
      });
    }
    _fileSize = 0;
    _cacheControlState = HttpCacheControlState.empty;
    _cacheBlockCount = 0;
    _cacheState = Uint8List(0);
    _cacheStatePosition = 0;
    _headerSize = 0;
    _initialized = false;
  }

  /// Forces the next open to revalidate after the server reported a different representation.
  Future<void> _markStale() => setCacheControlState(
    HttpCacheControlState(
      cacheControl: _cacheControlState.cacheControl,
      etag: _cacheControlState.etag,
      lastModified: _cacheControlState.lastModified,
    ),
  );

  Future<void> resetAll() async {
    await invalidateCache();
    await _reloadFile();
  }

  bool setBlockSize(int cacheBlockSize) {
    if (_cacheBlockSize != null) return false;
    _cacheBlockSize = cacheBlockSize;
    return true;
  }

  Future<void> initializeWithFileSize(int fileSize, {required bool truncateExistingContent}) async {
    if (truncateExistingContent) {
      await invalidateCache();
    }

    final blockCount = max(1, (fileSize + blockSize - 1) ~/ blockSize);
    final newHeaderSize = header1Size + dataStrSizeMax + ((blockCount + 7) >> 3);
    final oldHeaderSize = _headerSize;
    if (_memoryBlocks == null && !truncateExistingContent && oldHeaderSize != null && newHeaderSize > oldHeaderSize) {
      await _ioLock.synchronized(() async {
        await _ensureFileOpen();
        final raf = _raf!;
        var remaining = max(0, await raf.length() - oldHeaderSize);
        // Copy backwards because the new bitmap overlaps the start of the downloaded PDF.
        while (remaining > 0) {
          final count = min(remaining, 1024 * 1024);
          remaining -= count;
          await raf.setPosition(oldHeaderSize + remaining);
          final bytes = await raf.read(count);
          await raf.setPosition(newHeaderSize + remaining);
          await raf.writeFrom(bytes);
        }
      });
    }

    _cacheBlockCount = blockCount;
    _fileSize = fileSize;

    _cacheState = Uint8List((_cacheBlockCount! + 7) >> 3);
    _cacheStatePosition = header1Size + dataStrSizeMax;
    _headerSize = _cacheStatePosition! + _cacheState.length;

    final header = Int32List(3);
    header[0] = _pinnedFormat ? _pinnedHeaderMagic : headerMagic;
    header[1] = fileSize;
    header[2] = blockSize;

    await _write(0, header.buffer.asUint8List());
    await _saveCacheControlState();
    await _saveCacheState();
    _initialized = true;
  }

  Future<void> _saveCacheControlState() async {
    if (_memoryBlocks != null) return;
    var dataStrEncoded = utf8.encode(_cacheControlState.dataStr);
    if (dataStrEncoded.length > dataStrSizeMax) {
      // A validator is optional. Dropping an oversized ETag requires a full
      // response (or Last-Modified validation) once this entry becomes stale.
      dataStrEncoded = utf8.encode(_cacheControlState.dataStrWithoutEtag);
    }
    if (dataStrEncoded.length > dataStrSizeMax) {
      dataStrEncoded = utf8.encode(HttpCacheControlState.empty.dataStr);
    }
    final sizeBuf = Int32List(1);
    sizeBuf[0] = dataStrEncoded.length;
    await _write(header1Size - 4, sizeBuf.buffer.asUint8List());
    await _write(header1Size, dataStrEncoded);
  }

  Future<void> setCacheControlState(HttpCacheControlState cacheControlState) async {
    _cacheControlState = cacheControlState;
    await _saveCacheControlState();
  }

  /// Authentication-specific headers must not reuse another user's disk cache.
  /// Managed entries live in a versioned namespace; caller-owned files and legacy
  /// caches are never evicted by the native HTTP cache's retention policy.
  static Future<File> getCacheFilePathForUri(Uri uri, {Map<String, String>? headers}) async {
    final identity = _cacheIdentity(uri, headers);
    return await _existingLegacyFile(identity) ?? await PdfDiskCacheLease.entryFile(identity);
  }

  // Existing keys retain the old storage and HTTP validation lifecycle. Never
  // create the legacy directory or search entries belonging to other headers.
  static Future<File?> _existingLegacyFile(String identity) async {
    final root = Pdfrx.cacheDirectoryPath;
    if (root == null) throw StateError('Pdfrx.cacheDirectoryPath is not set');
    var directory = root;
    for (final part in ['pdfrx.cache', identity.substring(0, 2), identity.substring(2, 4)]) {
      directory = path.join(directory, part);
      if (await FileSystemEntity.type(directory, followLinks: false) != FileSystemEntityType.directory) return null;
    }
    final file = File(path.join(directory, '${identity.substring(4)}.pdf'));
    return await FileSystemEntity.type(file.path, followLinks: false) == FileSystemEntityType.file ? file : null;
  }

  static String _cacheIdentity(Uri uri, Map<String, String>? headers) {
    final normalizedHeaders = <String, String>{};
    headers?.forEach((name, value) => normalizedHeaders[name.toLowerCase()] = value);
    final names = normalizedHeaders.keys.toList()..sort();
    // HTTP header lines cannot contain CR/LF, so the joined identity is unambiguous.
    final identity = [uri.toString(), for (final name in names) '$name: ${normalizedHeaders[name]}'].join('\n');
    return sha1.convert(utf8.encode(identity)).toString();
  }

  static Future<PdfFileCache> fromUri(Uri uri, {Map<String, String>? headers}) async {
    final identity = _cacheIdentity(uri, headers);
    final legacy = await _existingLegacyFile(identity);
    if (legacy != null) return fromFile(legacy);
    final lease = await PdfDiskCacheLease.acquire(identity);
    final cache = PdfFileCache(lease.file).._lease = lease;
    await cache._reloadFile();
    return cache;
  }

  /// Applies [Pdfrx.diskCachePolicy] without opening a document.
  /// Only inactive package-owned HTTP entries can be evicted.
  static Future<PdfDiskCacheStats> trimCache({PdfDiskCachePolicy? policy}) => PdfDiskCacheLease.trim(policy: policy);
}

class _HttpClientWrapper {
  _HttpClientWrapper(this.createHttpClient, {required this.pinRepresentation});
  final http.Client Function() createHttpClient;

  /// [Pdfrx.pinHttpRangeRepresentation] captured when the document opened.
  final bool pinRepresentation;

  http.Client? _client;
  bool closed = false;
  _HttpDownload? active;
  final pendingBlocks = <int, Future<void>>{};
  http.Client get client {
    checkOpen();
    return _client ??= createHttpClient();
  }

  void checkOpen() {
    if (closed) throw const PdfException('HTTP document is closed');
  }

  void close() {
    if (closed) return;
    closed = true;
    active?.cancel();
    reset();
  }

  void reset() {
    _client?.close();
    _client = null;
  }
}

/// Owns one response, its deadline, and the transport cancellation signal.
class _HttpDownload {
  _HttpDownload(this.client, Duration? timeout)
    : idleTimeout = timeout ?? const Duration(seconds: 5),
      totalTimeout = timeout ?? const Duration(minutes: 5);

  final _HttpClientWrapper client;
  final Duration idleTimeout;
  final Duration totalTimeout;
  final _elapsed = Stopwatch()..start();
  final _abort = Completer<void>();
  Stream<List<int>>? _stream;
  StreamIterator<List<int>>? _body;
  bool _cancelled = false;
  Object? _cancellationError;
  void Function()? _cancelWait;

  Future<void> get abortTrigger => _abort.future;
  List<int> get current => _body!.current;

  Future<T> _wait<T>(Future<T> Function() operation) {
    if (_cancelled) return Future.error(_cancellationError!);
    final remaining = totalTimeout - _elapsed.elapsed;
    if (remaining <= Duration.zero) {
      cancel();
      return Future.error(TimeoutException('PDF HTTP request exceeded its total timeout', totalTimeout));
    }
    final limit = remaining < idleTimeout ? remaining : idleTimeout;
    final pending = Completer<T>();
    void cancelWait() {
      if (!pending.isCompleted) pending.completeError(_cancellationError!);
    }

    _cancelWait = cancelWait;
    // Keep one cancellation listener, not one retained listener per body chunk.
    Future.sync(operation).then(
      (value) {
        if (!pending.isCompleted) pending.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!pending.isCompleted) pending.completeError(error, stack);
      },
    );
    return pending.future
        .timeout(
          limit,
          onTimeout: () {
            final error = TimeoutException(
              'PDF HTTP request exceeded its ${remaining < idleTimeout ? 'total' : 'idle'} timeout',
              limit,
            );
            cancel(error);
            throw error;
          },
        )
        .whenComplete(() {
          if (identical(_cancelWait, cancelWait)) _cancelWait = null;
        });
  }

  Future<http.StreamedResponse> send(http.BaseRequest request) => _wait(() async {
    final response = await client.client.send(request);
    if (_cancelled) {
      // A custom client may ignore abort/close and return headers after the deadline.
      await response.stream.listen(null, onError: (Object _, StackTrace _) {}).cancel();
    } else {
      _stream = response.stream;
    }
    return response;
  });

  Future<bool> moveNext() => _wait(() => (_body ??= StreamIterator(_stream!)).moveNext());

  void cancel([Object? error]) {
    if (_cancelled) return;
    _cancelled = true;
    _cancellationError = error ?? const PdfException('HTTP download cancelled');
    _abort.complete();
    _cancelWait?.call();
    client.reset();
  }

  Future<void> close() async {
    if (_body case final body?) {
      await body.cancel();
    } else {
      await _stream?.listen(null, onError: (Object _, StackTrace _) {}).cancel();
    }
  }
}

/// Open PDF file from [uri].
///
/// Uses HTTP range requests and [PdfFileCache] for demand loading.
/// Responses with `no-store` use volatile blocks until the document is disposed;
/// a server that sends the entire document therefore requires that payload in memory.
///
/// With [Pdfrx.pinHttpRangeRepresentation] enabled, range reads are pinned with `If-Match` to the strong `ETag` of the first response. A `412` or a
/// different ETag fails the read and marks the cache stale, so the next open revalidates it and
/// never reuses blocks of the old representation. A server that sends no ETag, only `Last-Modified`
/// or a weak ETag (as some CDNs and compressing proxies do) cannot be pinned: the whole file is
/// downloaded before the document opens, partial caches from such servers are replaced on the next
/// open, and with `no-store` the entire PDF stays in memory while the document is open. A file of at
/// most one block is fetched once. Unconditional range requests remain the default.
///
/// [timeout] bounds each complete HTTP request, including its response body.
/// When omitted, headers and body inactivity are limited to five seconds, with
/// a five-minute total limit. Expiration aborts the request and discards incomplete blocks.
Future<PdfDocument> pdfDocumentFromUri(
  Uri uri, {
  PdfPasswordProvider? passwordProvider,
  bool firstAttemptByEmptyPassword = true,
  bool useProgressiveLoading = false,
  int? blockSize,
  PdfFileCache? cache,
  PdfDownloadProgressCallback? progressCallback,
  bool useRangeAccess = true,
  Map<String, String>? headers,
  Duration? timeout,
  PdfrxEntryFunctions? entryFunctions,
}) async {
  final maxRangeBlocks = RangeError.checkValueInInterval(Pdfrx.maxHttpRangeBlocks, 1, 4, 'Pdfrx.maxHttpRangeBlocks');
  entryFunctions ??= PdfrxEntryFunctions.instance;
  progressCallback?.call(0);
  // Keep the cache in a non-null local variable. Some Dart backends used by Windows ARM64 builds do not
  // promote the nullable parameter reliably after `??=` once it is captured by the read/onDispose callbacks.
  final pinRepresentation = Pdfrx.pinHttpRangeRepresentation;
  final resolvedCache = cache ?? await PdfFileCache.fromUri(uri, headers: headers);
  final httpClientWrapper = _HttpClientWrapper(
    Pdfrx.createHttpClient ?? () => http.Client(),
    pinRepresentation: pinRepresentation,
  );
  Future<void>? closing;
  Future<void> close() {
    httpClientWrapper.close();
    return closing ??= httpClientWrapper.synchronized(resolvedCache.close);
  }

  try {
    final requestPolicy = HttpCacheControlState.fromHeaders(headers ?? {}).cacheControl;
    if (requestPolicy.noStore || resolvedCache.cacheControlState.cacheControl.noStore) {
      await resolvedCache._useMemoryOnly(preserveContents: false);
      await resolvedCache.invalidateCache();
    }
    if (httpClientWrapper.pinRepresentation && resolvedCache.isInitialized && !resolvedCache._pinnedFormat) {
      // Even a complete legacy cache may have combined blocks from different responses.
      useRangeAccess = useRangeAccess && _isStrongEtag(resolvedCache.cacheControlState.etag);
      await resolvedCache.invalidateCache();
    } else if (!httpClientWrapper.pinRepresentation && resolvedCache._pinnedFormat && resolvedCache.isInitialized) {
      await resolvedCache._write(0, Int32List.fromList([PdfFileCache.headerMagic]).buffer.asUint8List());
    }
    resolvedCache._pinnedFormat = httpClientWrapper.pinRepresentation;
    if (!resolvedCache.isInitialized) {
      resolvedCache.setBlockSize(blockSize ?? PdfFileCache.defaultBlockSize);
      await _downloadBlock(
        httpClientWrapper,
        uri,
        resolvedCache,
        progressCallback,
        0,
        useRangeAccess: useRangeAccess,
        headers: headers,
        timeout: timeout,
      );
    } else if (requestPolicy.noCache ||
        !resolvedCache.cacheControlState.canReuse(now: DateTime.now(), maxAge: requestPolicy.maxAge)) {
      await _downloadBlock(
        httpClientWrapper,
        uri,
        resolvedCache,
        progressCallback,
        0,
        addCacheControlHeaders: true,
        useRangeAccess: useRangeAccess,
        headers: headers,
        timeout: timeout,
      );
    }

    if (httpClientWrapper.pinRepresentation &&
        !resolvedCache.isFullyCached &&
        !_isStrongEtag(resolvedCache.cacheControlState.etag)) {
      // Ranges cannot be pinned to this representation; replace any partial cache with the whole file.
      await _downloadBlock(
        httpClientWrapper,
        uri,
        resolvedCache,
        progressCallback,
        0,
        useRangeAccess: false,
        headers: headers,
        timeout: timeout,
      );
    }

    // Even complete disk caches have a header and bitmap before the PDF payload.
    final fullyCached = resolvedCache.isFullyCached;
    final document = await entryFunctions.openCustom(
      read: (buffer, position, size) async {
        httpClientWrapper.checkOpen();
        if (position < 0 || size < 0 || position + size > resolvedCache.fileSize) {
          throw const PdfException('Read outside PDF file');
        }
        if (fullyCached) {
          await resolvedCache.read(buffer, 0, position, size);
          return size;
        }
        final totalSize = size;
        final end = position + size;
        var bufferPosition = 0;
        for (var p = position; p < end;) {
          final blockId = p ~/ resolvedCache.blockSize;
          final isAvailable = resolvedCache.isCached(blockId);
          if (!isAvailable) {
            // Coalesce only blocks already demanded by this read, never look
            // ahead into another page. Keep one bounded HTTP operation per turn
            // so unrelated queued reads can run between chunks.
            final lastNeeded = (end - 1) ~/ resolvedCache.blockSize;
            final maxBlocks = min(maxRangeBlocks, max(1, 4 * 1024 * 1024 ~/ resolvedCache.blockSize));
            var blockCount = 1;
            while (blockCount < maxBlocks &&
                blockId + blockCount <= lastNeeded &&
                !resolvedCache.isCached(blockId + blockCount)) {
              blockCount++;
            }
            await _downloadBlock(
              httpClientWrapper,
              uri,
              resolvedCache,
              progressCallback,
              blockId,
              blockCount: blockCount,
              skipCached: true,
              headers: headers,
              timeout: timeout,
            );
          }
          httpClientWrapper.checkOpen();
          final readEnd = min(p + size, (blockId + 1) * resolvedCache.blockSize);
          final sizeToRead = readEnd - p;
          await resolvedCache.read(buffer, bufferPosition, p, sizeToRead);
          p += sizeToRead;
          bufferPosition += sizeToRead;
          size -= sizeToRead;
        }
        return totalSize;
      },
      passwordProvider: passwordProvider,
      firstAttemptByEmptyPassword: firstAttemptByEmptyPassword,
      useProgressiveLoading: useProgressiveLoading,
      fileSize: resolvedCache.fileSize,
      sourceName: uri.toString(),
      onDispose: () => close().ignore(),
    );
    // Custom backends may release their source before returning the document.
    await closing;
    return document;
  } catch (e) {
    if (e is PdfException && e.errorCode == pdfium_bindings.FPDF_ERR_FORMAT) {
      // the file seems broken; delete the cache file.
      // NOTE: the trick does not work on Windows :(
      await resolvedCache.deleteCacheFile();
    }
    await close();
    rethrow;
  }
}

extension MapExtension<K, V> on Map<K, V> {
  void copyFrom(Map<K, V> source, Iterable<K> keys, {bool override = true}) {
    for (final key in keys) {
      if (override || !containsKey(key)) {
        this[key] = source[key] as V;
      }
    }
  }
}

// Download blocks of the file and cache the data to file.
Future<void> _downloadBlock(
  _HttpClientWrapper httpClientWrapper,
  Uri uri,
  PdfFileCache cache,
  PdfDownloadProgressCallback? progressCallback,
  int blockId, {
  int blockCount = 1,
  bool skipCached = false,
  bool addCacheControlHeaders = false,
  bool useRangeAccess = true,
  Map<String, String>? headers,
  Duration? timeout,
}) {
  if (skipCached) {
    if (httpClientWrapper.pendingBlocks[blockId] case final pending?) return pending;
    for (var i = 1; i < blockCount; i++) {
      if (httpClientWrapper.pendingBlocks.containsKey(blockId + i)) {
        blockCount = i;
        break;
      }
    }
  }
  final firstBlock = blockId;
  final blocksRequested = blockCount;
  final future = _downloadBlocks(
    httpClientWrapper,
    uri,
    cache,
    progressCallback,
    blockId,
    blockCount: blockCount,
    skipCached: skipCached,
    addCacheControlHeaders: addCacheControlHeaders,
    useRangeAccess: useRangeAccess,
    headers: headers,
    timeout: timeout,
  );
  if (skipCached) {
    for (var i = 0; i < blocksRequested; i++) {
      httpClientWrapper.pendingBlocks[firstBlock + i] = future;
    }
    future.whenComplete(() {
      for (var i = 0; i < blocksRequested; i++) {
        if (identical(httpClientWrapper.pendingBlocks[firstBlock + i], future)) {
          httpClientWrapper.pendingBlocks.remove(firstBlock + i);
        }
      }
    }).ignore();
  }
  return future;
}

Future<void> _downloadBlocks(
  _HttpClientWrapper httpClientWrapper,
  Uri uri,
  PdfFileCache cache,
  PdfDownloadProgressCallback? progressCallback,
  int blockId, {
  required int blockCount,
  required bool skipCached,
  required bool addCacheControlHeaders,
  required bool useRangeAccess,
  Map<String, String>? headers,
  Duration? timeout,
}) => httpClientWrapper.synchronized(() async {
  httpClientWrapper.checkOpen();
  if (skipCached) {
    // A queued overlapping read may have filled some or all of this run while
    // we waited. Recheck under the request lock to avoid duplicate downloads.
    while (blockCount > 0 && cache.isCached(blockId)) {
      blockId++;
      blockCount--;
    }
    if (blockCount == 0) return;
    for (var i = 1; i < blockCount; i++) {
      if (cache.isCached(blockId + i)) {
        blockCount = i;
        break;
      }
    }
  }
  int? fileSize;
  final blockOffset = blockId * cache.blockSize;
  final end = blockOffset + cache.blockSize * blockCount;
  final download = _HttpDownload(httpClientWrapper, timeout);
  httpClientWrapper.active = download;
  final storedEtag = cache.cacheControlState.etag;
  final pinnedEtag =
      httpClientWrapper.pinRepresentation &&
          useRangeAccess &&
          !addCacheControlHeaders &&
          cache.cachedBytes > 0 &&
          _isStrongEtag(storedEtag)
      ? storedEtag
      : null;
  final request = http.AbortableRequest('GET', uri, abortTrigger: download.abortTrigger)
    ..headers.addAll({
      if (useRangeAccess) 'Range': 'bytes=$blockOffset-${end - 1}',
      if (addCacheControlHeaders) ...cache.cacheControlState.getHeadersForFetch(),
      'If-Match': ?pinnedEtag,
      // Preserve caller preconditions; the response validator is independently checked below.
      ...?headers,
    });
  try {
    final requestTime = DateTime.now();
    late final http.StreamedResponse response;
    try {
      response = await download.send(request);
    } on TimeoutException {
      rethrow;
    } catch (e) {
      throw PdfException('Failed to download PDF file: $e');
    }
    final responseTime = DateTime.now();
    if (response.statusCode == 304) {
      while (await download.moveNext()) {}
      final validators = cache.cacheControlState.getHeadersForFetch();
      if (!addCacheControlHeaders ||
          !cache.isInitialized ||
          validators.isEmpty ||
          !validators.entries.every((entry) => request.headers[entry.key] == entry.value) ||
          (cache.cacheControlState.etag == null && request.headers.containsKey('if-none-match'))) {
        throw const PdfException('Unexpected 304 response without a cached representation to validate');
      }
      final responseHeaders = {for (final entry in response.headers.entries) entry.key.toLowerCase(): entry.value};
      final receivedEtag = responseHeaders['etag']?.trim();
      final storedEtag = cache.cacheControlState.etag?.trim();
      if (receivedEtag != null) {
        // RFC 9111 section 4.3.4: a returned strong validator must identify the
        // stored representation. Only a weak returned tag permits weak comparison.
        final matches = receivedEtag.startsWith('W/')
            ? storedEtag != null &&
                  receivedEtag.substring(2) == (storedEtag.startsWith('W/') ? storedEtag.substring(2) : storedEtag)
            : receivedEtag == storedEtag;
        if (!matches) throw const PdfException('304 ETag does not match the cached representation');
      }
      final state = cache.cacheControlState.revalidated(
        responseHeaders,
        requestTime: requestTime,
        responseTime: responseTime,
      );
      if (receivedEtag == null &&
          responseHeaders.containsKey('last-modified') &&
          cache.cacheControlState.etag == null &&
          state.lastModified != cache.cacheControlState.lastModified) {
        throw const PdfException('304 Last-Modified does not match the cached representation');
      }
      // Retain compatibility with servers omitting validators on 304, but only
      // after the exact stored conditional above, never a caller's different condition.
      if (state.cacheControl.noStore) await cache._useMemoryOnly();
      await cache.setCacheControlState(state);
      return;
    }

    final isSuccess = response.statusCode == 200 || response.statusCode == 206;
    if (pinnedEtag != null && (response.statusCode == 412 || (isSuccess && response.headers['etag'] != pinnedEtag))) {
      // Keep the current document from mixing representations, but revalidate on the next open.
      await cache._markStale();
      throw PdfException('PDF representation changed during a range download: ${response.statusCode}');
    }

    if (!isSuccess) {
      throw PdfException('Failed to download PDF file: ${response.statusCode} ${response.reasonPhrase}');
    }

    if (httpClientWrapper.pinRepresentation && !useRangeAccess && response.statusCode != 200) {
      throw const PdfException('Expected a complete response for a pinned PDF download');
    }
    if (addCacheControlHeaders || (httpClientWrapper.pinRepresentation && !useRangeAccess)) {
      await cache.invalidateCache();
    }

    final isFullDownload = response.statusCode == 200;
    if (isFullDownload) {
      // The server does not support range request and returns the whole file, which starts at byte 0.
      if (blockOffset != 0) {
        throw const PdfException('Server ignored the byte-range request for a later block');
      }
      // IOClient decodes gzip but keeps the compressed Content-Length header.
      // Derive the decoded size from the completed stream instead.
      fileSize = response.headers['content-encoding']?.trim().toLowerCase() == 'gzip' ? null : response.contentLength;
    } else {
      final contentRange = response.headers['content-range'];
      final m = contentRange == null ? null : RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(contentRange.trim());
      if (m == null) {
        throw PdfException('Invalid Content-Range: $contentRange');
      }
      fileSize = int.parse(m.group(3)!);
      // Bytes written at the wrong offset would be served from the cache as if they were valid.
      if (int.parse(m.group(1)!) != blockOffset ||
          int.parse(m.group(2)!) != min(end, fileSize) - 1 ||
          (cache.isInitialized && cache.fileSize != fileSize)) {
        throw PdfException('Content-Range $contentRange does not match the requested bytes $blockOffset-${end - 1}');
      }
    }
    final state = HttpCacheControlState.fromHeaders(
      response.headers,
      requestTime: requestTime,
      responseTime: responseTime,
    );
    if (state.cacheControl.noStore) await cache._useMemoryOnly();
    if (!cache.isInitialized) {
      await cache.initializeWithFileSize(fileSize ?? 0, truncateExistingContent: true);
    }
    await cache.setCacheControlState(state);

    var offset = blockOffset;
    var cachedBytesSoFar = cache.cachedBytes;
    var bytesThisRequest = 0;
    const maxWriteBatch = 256 * 1024;
    final pendingWrite = BytesBuilder();
    Future<void> flushWrite() async {
      if (pendingWrite.isEmpty) return;
      final bytes = pendingWrite.takeBytes();
      await cache.write(offset, bytes);
      offset += bytes.length;
    }

    while (await download.moveNext()) {
      final bytes = download.current;
      if (!isFullDownload && bytesThisRequest + bytes.length > min(end, cache.fileSize) - blockOffset) {
        throw const PdfException('Range response exceeds the requested bytes');
      }
      // Fast transports often deliver many small chunks for one coalesced
      // range. Batch disk seeks/writes without retaining a whole range body.
      if (bytes.length >= maxWriteBatch) {
        await flushWrite();
        await cache.write(offset, bytes);
        offset += bytes.length;
      } else {
        if (pendingWrite.length + bytes.length > maxWriteBatch) await flushWrite();
        pendingWrite.add(bytes);
      }
      cachedBytesSoFar += bytes.length;
      bytesThisRequest += bytes.length;
      Pdfrx.debugBytesFetched += bytes.length;
      progressCallback?.call(cachedBytesSoFar, fileSize);
    }
    await flushWrite();

    if (isFullDownload) {
      if (fileSize != null) {
        if (fileSize != bytesThisRequest) {
          throw PdfException('File size mismatch after full download: expected $fileSize, got $bytesThisRequest');
        }
      } else {
        fileSize = cachedBytesSoFar;
      }
      await cache.initializeWithFileSize(fileSize, truncateExistingContent: false);
      await cache.setCached(0, lastBlock: cache.totalBlocks - 1);
    } else {
      // Mark only what actually arrived. A block marked resident on bytes that
      // never landed is unrecoverable: every later read is served from the cache
      // file, returns the zeroes sitting in the hole, and the page renders blank
      // with no error and no retry. Short responses should not happen against a
      // well-behaved server, which is exactly why this needs to be loud.
      final bytesExpected = min(cache.blockSize * blockCount, cache.fileSize - blockOffset);
      if (bytesThisRequest < bytesExpected) {
        final blocksFilled = bytesThisRequest ~/ cache.blockSize;
        if (Pdfrx.debugLazyLoading) {
          pdfrxLazyLog(
            'FETCH block $blockId SHORT -- asked for ${_fmtBytes(bytesExpected)}, got '
            '${_fmtBytes(bytesThisRequest)}; marking $blocksFilled of $blockCount block(s) resident '
            'so the rest is re-fetched rather than read back as zeroes',
          );
        }
        if (blocksFilled > 0) {
          await cache.setCached(blockId, lastBlock: blockId + blocksFilled - 1);
        }
        // The pending read must not consume the hole either.
        throw PdfException(
          'Short range response for block $blockId: expected $bytesExpected bytes, got $bytesThisRequest',
        );
      } else {
        await cache.setCached(blockId, lastBlock: blockId + blockCount - 1);
      }
    }

    if (Pdfrx.debugLazyLoading) {
      if (isFullDownload) {
        pdfrxLazyLog(
          'FETCH whole file ${_fmtBytes(bytesThisRequest)} -- the server ignored '
          'the Range header, so demand paging is NOT in effect',
        );
      } else {
        final resident = cache.fileSize > 0 ? cache.cachedBytes * 100 ~/ cache.fileSize : 0;
        pdfrxLazyLog(
          'FETCH block $blockId  bytes=$blockOffset-${end - 1}  HTTP ${response.statusCode}  '
          'got ${_fmtBytes(bytesThisRequest)}  '
          'resident ${_fmtBytes(cache.cachedBytes)}/${_fmtBytes(cache.fileSize)} ($resident%)',
        );
      }
    }
  } catch (_) {
    download.cancel();
    rethrow;
  } finally {
    if (identical(httpClientWrapper.active, download)) httpClientWrapper.active = null;
    if (download._cancelled) {
      // The old client is detached. A custom stream may never finish cancelling.
      download.close().ignore();
    } else {
      await download.close();
    }
  }
});

final _strongEtag = RegExp(r'^"[\x21\x23-\x7e\x80-\xff]*"$');
bool _isStrongEtag(String? value) => value != null && _strongEtag.hasMatch(value);
