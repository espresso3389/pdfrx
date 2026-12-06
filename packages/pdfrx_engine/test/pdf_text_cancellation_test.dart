import 'dart:io';

import 'package:pdfrx_engine/src/native/worker.dart';
import 'package:pdfrx_engine/src/pdf_page_proxies.dart';
import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(pdfrxInitialize);

  Future<PdfDocument> open() async =>
      PdfDocument.openData(await File('../pdfrx/example/viewer/assets/hello.pdf').readAsBytes());

  test('queued text cancellation releases its document lease before close', () async {
    final document = await open();
    final page = document.pages.first;
    final token = page.createCancellationToken();
    late Future<PdfPageRawText?> loading;
    await BackgroundWorker.suspendDuringAction(() async {
      loading = page.loadTextCancellable(token);
      token.cancel();
    });
    expect(await loading, isNull);
    await document.dispose();
  });

  test('uncancelled extraction preserves canonical raw text and rectangles', () async {
    final document = await open();
    addTearDown(document.dispose);
    final page = document.pages.first;
    final plain = await page.loadText();
    final cancellable = await page.loadTextCancellable(page.createCancellationToken());
    expect(cancellable!.fullText, plain!.fullText);
    expect(cancellable.charRects, plain.charRects);
    final cancelled = page.createCancellationToken();
    cancelled.cancel();
    expect(await page.loadTextCancellable(cancelled), isNull);
  });

  test('proxied pages forward queued text cancellation to the base page', () async {
    final document = await open();
    addTearDown(document.dispose);
    final base = document.pages.first;
    final plain = await base.loadText();
    final proxies = <PdfPage>[
      PdfPageRenumbered(base, pageNumber: 2),
      PdfPageRotated(base, PdfPageRotation.clockwise90),
      PdfPageRotated(PdfPageRenumbered(base, pageNumber: 2), PdfPageRotation.clockwise90),
    ];
    for (final page in proxies) {
      expect(page, isA<PdfPageCancelableTextSource>());
      final token = page.createCancellationToken();
      late Future<PdfPageRawText?> loading;
      var extracted = false;
      await BackgroundWorker.suspendDuringAction(() async {
        loading = page.loadTextCancellable(token).then((text) {
          extracted = text != null;
          return text;
        });
        token.cancel();
      });
      expect(await loading, isNull);
      expect(extracted, isFalse);
      final text = await page.loadTextCancellable(page.createCancellationToken());
      expect(text!.fullText, plain!.fullText);
      expect(text.charRects, plain.charRects);
    }
  });

  test('a token from another page is rejected', () async {
    final document = await open();
    addTearDown(document.dispose);
    final other = await open();
    addTearDown(other.dispose);
    final page = document.pages.first;
    expect(() => page.loadTextCancellable(other.pages.first.createCancellationToken()), throwsA(isA<ArgumentError>()));
  });
}
