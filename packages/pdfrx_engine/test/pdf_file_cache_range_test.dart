import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as path;
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:pdfrx_engine/src/native/pdf_file_cache.dart';
import 'package:pdfrx_engine/src/native/http_cache_control.dart';
import 'package:test/test.dart';

class _Document implements PdfDocument {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Reads the whole document through the [openCustom] callback, as PDFium would.
class _ReadingBackend implements PdfrxEntryFunctions {
  Uint8List? received;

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
    final data = Uint8List(fileSize);
    await read(data, 0, fileSize);
    received = data;
    onDispose?.call();
    return _Document();
  }

  @override
  Future<PdfDocument> openFile(
    String filePath, {
    PdfPasswordProvider? passwordProvider,
    bool firstAttemptByEmptyPassword = true,
    bool useProgressiveLoading = false,
  }) async => _Document();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Keeps the read callback so a test can read again after the document opened.
class _CapturingBackend implements PdfrxEntryFunctions {
  FutureOr<int> Function(Uint8List buffer, int position, int size)? read;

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
    this.read = read;
    return _Document();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final uri = Uri.parse('https://example.org/book.pdf');
  final content = ascii.encode('ABCDEFGH');

  http.StreamedResponse ranged(int start, int last, {List<int>? body, String? etag = '"stable"'}) =>
      http.StreamedResponse(
        Stream.value(body ?? content.sublist(start, last + 1)),
        206,
        headers: {'content-range': 'bytes $start-$last/${content.length}', 'etag': ?etag},
      );

  Future<({PdfFileCache cache, _ReadingBackend backend})> fixture(
    Future<http.StreamedResponse> Function(String? range) respond, {
    void Function(http.BaseRequest)? onRequest,
  }) async {
    final directory = await Directory.systemTemp.createTemp('pdfrx-range-test-');
    final cache = await PdfFileCache.fromFile(File(path.join(directory.path, 'book.cache')));
    final oldClientFactory = Pdfrx.createHttpClient;
    Pdfrx.createHttpClient = () => MockClient.streaming((request, _) {
      onRequest?.call(request);
      return respond(request.headers['range']);
    });
    addTearDown(() async {
      Pdfrx.createHttpClient = oldClientFactory;
      await cache.close();
      await directory.delete(recursive: true);
    });
    return (cache: cache, backend: _ReadingBackend());
  }

  Future<void> open(({PdfFileCache cache, _ReadingBackend backend}) f) =>
      pdfDocumentFromUri(uri, cache: f.cache, blockSize: 4, entryFunctions: f.backend);

  Future<({PdfFileCache cache, Uri uri})> httpFixture(
    List<int> body, {
    String? contentEncoding,
    int? contentLength,
    bool chunked = false,
  }) async {
    final directory = await Directory.systemTemp.createTemp('pdfrx-http-test-');
    final cache = await PdfFileCache.fromFile(File(path.join(directory.path, 'book.cache')));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.add(
        ascii.encode(
          [
            'HTTP/1.1 200 OK',
            if (chunked) 'Transfer-Encoding: chunked' else 'Content-Length: ${contentLength ?? body.length}',
            if (contentEncoding != null) 'Content-Encoding: $contentEncoding',
            'Connection: close',
            '',
            '',
          ].join('\r\n'),
        ),
      );
      if (chunked) socket.add(ascii.encode('${body.length.toRadixString(16)}\r\n'));
      socket.add(body);
      if (chunked) socket.add(ascii.encode('\r\n0\r\n\r\n'));
      await socket.flush();
      await socket.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      await cache.close();
      await directory.delete(recursive: true);
    });
    return (cache: cache, uri: Uri.parse('http://127.0.0.1:${server.port}/book.pdf'));
  }

  for (final encoding in [null, 'gzip']) {
    for (final chunked in [false, true]) {
      test('caches the decoded full HTTP body with encoding $encoding (chunked: $chunked)', () async {
        final body = encoding == null ? content : gzip.encode(content);
        final f = await httpFixture(body, contentEncoding: encoding, chunked: chunked);
        await pdfDocumentFromUri(f.uri, cache: f.cache, entryFunctions: _ReadingBackend());
        expect(f.cache.fileSize, content.length);
        expect(f.cache.isFullyCached, isTrue);
        final cached = Uint8List(content.length);
        await f.cache.read(cached, 0, 0, cached.length);
        expect(cached, content);
      });
    }

    test('rejects a truncated full HTTP body with encoding $encoding', () async {
      final body = encoding == null ? content : gzip.encode(content);
      final f = await httpFixture(
        body.sublist(0, body.length ~/ 2),
        contentEncoding: encoding,
        contentLength: body.length,
      );
      await expectLater(
        pdfDocumentFromUri(f.uri, cache: f.cache, entryFunctions: _ReadingBackend()),
        throwsA(anything),
      );
      expect(f.cache.isFullyCached, isFalse);
    });
  }

  test('reads adjacent ranges into the right cache blocks', () async {
    final seenRanges = <String?>[];
    final f = await fixture((range) async {
      seenRanges.add(range);
      return switch (range) {
        'bytes=0-3' => ranged(0, 3),
        'bytes=4-7' => ranged(4, 7),
        _ => throw StateError('Unexpected Range: $range'),
      };
    });

    await open(f);
    expect(ascii.decode(f.backend.received!), 'ABCDEFGH');
    expect(seenRanges, ['bytes=0-3', 'bytes=4-7']);
    expect(f.cache.isFullyCached, isTrue);
  });

  void enablePinning() {
    expect(Pdfrx.pinHttpRangeRepresentation, isFalse);
    Pdfrx.pinHttpRangeRepresentation = true;
    addTearDown(() => Pdfrx.pinHttpRangeRepresentation = false);
  }

  test('pins each later range and rejects an equal-length changed representation', () async {
    enablePinning();
    final requests = <http.BaseRequest>[];
    final f = await fixture(
      (range) async =>
          range == 'bytes=0-3' ? ranged(0, 3, etag: '"v1"') : ranged(4, 7, etag: '"v2"', body: ascii.encode('efgh')),
      onRequest: requests.add,
    );
    await expectLater(open(f), throwsA(isA<PdfException>()));
    expect(requests.last.headers['If-Match'], '"v1"');
    expect(f.cache.isCached(1), isFalse);
    expect(f.backend.received, isNull);
  });

  for (final etag in [null, 'W/"weak"', '"']) {
    test('downloads one full representation when the range validator is $etag', () async {
      enablePinning();
      final ranges = <String?>[];
      final f = await fixture((range) async {
        ranges.add(range);
        return range == null
            ? http.StreamedResponse(Stream.value(ascii.encode('abcdefgh')), 200, contentLength: 8)
            : ranged(0, 3, etag: etag);
      });
      await open(f);
      expect(ranges, ['bytes=0-3', null]);
      expect(ascii.decode(f.backend.received!), 'abcdefgh');
      expect(f.cache.isFullyCached, isTrue);
    });
  }

  test('replaces a weak-ETag partial cache before an unknown-length full download', () async {
    enablePinning();
    final f = await fixture((range) async {
      expect(range, isNull);
      return http.StreamedResponse(Stream.value(ascii.encode('abc')), 200);
    });
    f.cache.setBlockSize(4);
    await f.cache.initializeWithFileSize(8, truncateExistingContent: true);
    await f.cache.write(0, content.sublist(0, 4));
    await f.cache.setCached(0);
    final now = DateTime.now();
    await f.cache.setCacheControlState(
      HttpCacheControlState.fromHeaders(
        {'cache-control': 'max-age=3600', 'etag': 'W/"weak"'},
        requestTime: now,
        responseTime: now,
      ),
    );
    await open(f);
    expect(f.cache.fileSize, 3);
    expect(ascii.decode(f.backend.received!), 'abc');
    expect(f.cache.isFullyCached, isTrue);
  });

  /// Serves "v1" ([content]) for the first request and "v2" afterwards, as if the file were replaced
  /// on the server right after the first block. A 412 answers a stale If-Match when [honorsIfMatch].
  Future<({PdfFileCache cache, _ReadingBackend backend, List<http.BaseRequest> requests})> replacedFile({
    bool honorsIfMatch = true,
    Future<http.StreamedResponse>? Function(http.BaseRequest request)? override,
  }) async {
    var version = 1;
    final requests = <http.BaseRequest>[];
    final f = await fixture((range) async {
      final request = requests.last;
      if (override?.call(request) case final response?) return response;
      final etag = '"v$version"';
      final body = version == 1 ? content : ascii.encode('abcdefgh');
      if (requests.length == 1) version = 2;
      final ifMatch = request.headers['If-Match'];
      if (honorsIfMatch && ifMatch != null && ifMatch != etag) {
        return http.StreamedResponse(const Stream.empty(), 412);
      }
      final m = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range!)!;
      final start = int.parse(m.group(1)!);
      final last = int.parse(m.group(2)!);
      return http.StreamedResponse(
        Stream.value(body.sublist(start, last + 1)),
        206,
        headers: {'content-range': 'bytes $start-$last/8', 'etag': etag, 'cache-control': 'max-age=3600'},
      );
    }, onRequest: requests.add);
    return (cache: f.cache, backend: f.backend, requests: requests);
  }

  for (final honorsIfMatch in [true, false]) {
    test(
      honorsIfMatch ? 'recovers on reopen after a 412 to a pinned range' : 'recovers on reopen after an ETag mismatch',
      () async {
        enablePinning();
        final f = await replacedFile(honorsIfMatch: honorsIfMatch);
        await expectLater(open((cache: f.cache, backend: f.backend)), throwsA(isA<PdfException>()));
        expect(f.requests.last.headers['If-Match'], '"v1"');

        final reopened = await PdfFileCache.fromFile(f.cache.file);
        addTearDown(reopened.close);
        final firstReopenRequest = f.requests.length;
        await pdfDocumentFromUri(uri, cache: reopened, blockSize: 4, entryFunctions: f.backend);
        expect(f.requests[firstReopenRequest].headers['If-None-Match'], '"v1"');
        expect(ascii.decode(f.backend.received!), 'abcdefgh');
        expect(reopened.isFullyCached, isTrue);
      },
    );
  }

  test('keeps later reads of the open document pinned after a 412', () async {
    enablePinning();
    final f = await replacedFile();
    final backend = _CapturingBackend();
    await pdfDocumentFromUri(uri, cache: f.cache, blockSize: 4, entryFunctions: backend);
    await expectLater(backend.read!(Uint8List(4), 4, 4), throwsA(isA<PdfException>()));
    await expectLater(backend.read!(Uint8List(4), 4, 4), throwsA(isA<PdfException>()));
    expect(f.requests.map((request) => request.headers['If-Match']), [null, '"v1"', '"v1"']);
    expect(f.cache.isCached(1), isFalse);
  });

  test('reuses the cached blocks when revalidation after a 412 returns 304', () async {
    enablePinning();
    // A transient 412 (for example from another server node) while the file is unchanged.
    var transient412 = true;
    final f = await replacedFile(
      override: (request) {
        if (request.headers['range'] == 'bytes=4-7' && transient412) {
          transient412 = false;
          return Future.value(http.StreamedResponse(const Stream.empty(), 412));
        }
        if (request.headers['If-None-Match'] == '"v1"') {
          return Future.value(
            http.StreamedResponse(
              const Stream.empty(),
              304,
              headers: {'etag': '"v1"', 'cache-control': 'max-age=3600'},
            ),
          );
        }
        if (request.headers['range'] == 'bytes=4-7') {
          return Future.value(ranged(4, 7, etag: '"v1"'));
        }
        return null;
      },
    );
    await expectLater(open((cache: f.cache, backend: f.backend)), throwsA(isA<PdfException>()));

    final reopened = await PdfFileCache.fromFile(f.cache.file);
    addTearDown(reopened.close);
    final firstReopenRequest = f.requests.length;
    await pdfDocumentFromUri(uri, cache: reopened, blockSize: 4, entryFunctions: f.backend);
    expect(f.requests.skip(firstReopenRequest).map((request) => request.headers['range']), ['bytes=0-3', 'bytes=4-7']);
    expect(f.requests.last.headers['If-Match'], '"v1"');
    expect(ascii.decode(f.backend.received!), 'ABCDEFGH');
  });

  test('sends unconditional ranges like before when representation pinning is off', () async {
    expect(Pdfrx.pinHttpRangeRepresentation, isFalse);
    final f = await replacedFile();
    await open((cache: f.cache, backend: f.backend));
    expect(f.requests.every((request) => !request.headers.containsKey('If-Match')), isTrue);
    // The trade-off of turning pinning off: blocks of both versions.
    expect(ascii.decode(f.backend.received!), 'ABCDefgh');
  });

  test('strict open refreshes a complete cache populated by unconditional ranges', () async {
    final requests = <http.BaseRequest>[];
    var strict = false;
    final f = await fixture((range) async {
      final first = range == 'bytes=0-3';
      return ranged(
        first ? 0 : 4,
        first ? 3 : 7,
        etag: first && !strict ? '"old"' : '"new"',
        body: ascii.encode(first ? (strict ? 'abcd' : 'ABCD') : 'efgh'),
      );
    }, onRequest: requests.add);
    await open(f);
    expect(ascii.decode(f.backend.received!), 'ABCDefgh');
    enablePinning();
    strict = true;
    final reopened = await PdfFileCache.fromFile(f.cache.file);
    addTearDown(reopened.close);
    requests.clear();
    await pdfDocumentFromUri(uri, cache: reopened, blockSize: 4, entryFunctions: f.backend, headers: {'if-match': '*'});
    expect(ascii.decode(f.backend.received!), 'abcdefgh');
    expect(requests.map((r) => r.headers['if-match']), ['*', '*']);
  });

  test('strict open rejects a partial response to the full-file fallback', () async {
    enablePinning();
    final f = await fixture((_) async => ranged(0, 3, etag: null));
    await expectLater(open(f), throwsA(isA<PdfException>()));
    expect(f.backend.received, isNull);
  });

  test('downloads a one-block PDF without a validator once', () async {
    enablePinning();
    final ranges = <String?>[];
    final f = await fixture((range) async {
      ranges.add(range);
      return range == null
          ? http.StreamedResponse(Stream.value(ascii.encode('abc')), 200, contentLength: 3)
          : http.StreamedResponse(Stream.value(ascii.encode('abc')), 206, headers: {'content-range': 'bytes 0-2/3'});
    });
    await open(f);
    expect(ranges, ['bytes=0-3']);
    expect(ascii.decode(f.backend.received!), 'abc');
    expect(f.cache.isFullyCached, isTrue);
  });

  test('keeps range reads without a validator when representation pinning is off', () async {
    expect(Pdfrx.pinHttpRangeRepresentation, isFalse);
    final requests = <http.BaseRequest>[];
    final f = await fixture(
      (range) async => range == 'bytes=0-3' ? ranged(0, 3, etag: null) : ranged(4, 7, etag: null),
      onRequest: requests.add,
    );
    await open(f);
    expect(requests.map((request) => request.headers['range']), ['bytes=0-3', 'bytes=4-7']);
    expect(requests.every((request) => !request.headers.containsKey('If-Match')), isTrue);
    expect(ascii.decode(f.backend.received!), 'ABCDEFGH');
  });

  test('rejects a 206 response without Content-Range', () async {
    final f = await fixture((_) async => http.StreamedResponse(Stream.value(content.sublist(0, 4)), 206));
    await expectLater(open(f), throwsA(isA<PdfException>()));
    expect(f.cache.isFullyCached, isFalse);
  });

  test('rejects a short 206 body instead of reading the hole as zeroes', () async {
    final f = await fixture(
      (range) async => range == 'bytes=0-3' ? ranged(0, 3) : ranged(4, 7, body: content.sublist(4, 6)),
    );
    await expectLater(open(f), throwsA(isA<PdfException>()));
    expect(f.cache.isCached(1), isFalse);
  });

  test('rejects a 206 response for a different range than requested', () async {
    final f = await fixture((_) async => ranged(0, 3));
    await expectLater(open(f), throwsA(isA<PdfException>()));
    expect(f.cache.isCached(1), isFalse);
  });

  test('rejects a full 200 response to a request for a later block', () async {
    final f = await fixture(
      (range) async => range == 'bytes=0-3' ? ranged(0, 3) : http.StreamedResponse(Stream.value(content), 200),
    );
    await expectLater(open(f), throwsA(isA<PdfException>()));
    expect(f.cache.isCached(1), isFalse);
  });

  test('rejects a truncated full download', () async {
    final f = await fixture(
      (_) async => http.StreamedResponse(Stream.value(content.sublist(0, 4)), 200, contentLength: content.length),
    );
    await expectLater(open(f), throwsA(isA<PdfException>()));
    expect(f.cache.isFullyCached, isFalse);
  });
}
