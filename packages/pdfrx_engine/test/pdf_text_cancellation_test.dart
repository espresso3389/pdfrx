import 'dart:io';

import 'package:pdfrx_engine/src/native/worker.dart';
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
}
