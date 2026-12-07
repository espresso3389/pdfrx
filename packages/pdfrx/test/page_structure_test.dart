import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';

import 'fixtures/structure_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (kIsWeb) {
      final server = spawnHybridCode(_assetServer);
      Pdfrx.pdfiumWasmModulesUrl = await server.stream.first as String;
      await pdfrxFlutterInitialize();
    } else {
      await pdfrxInitialize();
    }
  });
  final fixtures = structureFixtures();
  Future<PdfPage> open(String name) async {
    final document = await PdfDocument.openData(fixtures[name]!);
    addTearDown(document.dispose);
    return document.pages.single;
  }

  for (final name in ['mixed', 'mixedreverse', 'emptyFormReference']) {
    test('$name retains both ambiguous Form references without a navigation target', () async {
      final page = await open(name);
      final heading = (await page.loadStructTree())!.headings.single;
      expect(heading.headingLevel, 1);
      expect(heading.children, hasLength(2));
      for (final slot in heading.children.cast<PdfStructContent>()) {
        expect(slot.markedContentId, 0);
        expect((slot.result as PdfStructUnresolved).reason, PdfStructUnresolvedReason.ambiguousScope);
      }
      expect(heading.displayText, isNull);
      expect(heading.firstContentRect, isNull);
    });
  }
  test('partial heading retains metadata and its first established target through page proxies', () async {
    final page = await open('partial');
    final wrapped = page.withPageNumber(7).rotatedTo(PdfPageRotation.clockwise90);
    final tree = (await wrapped.loadStructTree())!;
    expect(tree.pageNumber, 7);
    final heading = tree.headings.single;
    expect(heading.actualText, 'Accessible label');
    expect(heading.altText, 'Summary');
    expect(heading.language, 'en');
    expect(heading.displayText, isNull);
    expect(heading.firstContentRect!.bottom, closeTo(750, 2));
    expect(heading.firstContentRect, (await page.loadStructTree())!.headings.single.firstContentRect);
  });
  test('PDFium exposes a custom role mapped to H2 as a heading', () async {
    final page = await open('role');
    final h = (await page.loadStructTree())!.headings.single;
    expect(h.standardType, 'H2');
    expect(h.headingLevel, 2);
    expect(h.displayText, 'Title');
  });
  test('an unresolved leading slot preserves the known sibling without a guessed target', () async {
    final page = await open('missingFirst');
    final heading = (await page.loadStructTree())!.headings.single;
    final slots = heading.children.cast<PdfStructContent>();
    expect((slots.first.result as PdfStructUnresolved).reason, PdfStructUnresolvedReason.unavailable);
    expect((slots.last.result as PdfStructResolved).runs.single.text, 'Known');
    expect(heading.displayText, isNull);
    expect(heading.firstContentRect, isNull);
  });
  test('marked drawing has a resolved empty slot and a standard non-heading role', () async {
    final page = await open('nonText');
    final tree = (await page.loadStructTree())!;
    final figure = tree.roots.single.children.single as PdfStructElement;
    expect(figure.standardType, 'Figure');
    expect(tree.headings, isEmpty);
    expect(((figure.children.single as PdfStructContent).result as PdfStructResolved).runs, isEmpty);
    expect(figure.displayText, '');
    expect(figure.firstContentRect, isNull);
  });
  test('unsupported and disposed pages are distinct from absent structure', () async {
    final PdfPage unsupported = _UnsupportedPage();
    await expectLater(unsupported.loadStructTree(), throwsUnsupportedError);
    final doc = await PdfDocument.openData(fixtures['order']!);
    final page = doc.pages.single;
    final snapshot = (await page.loadStructTree())!;
    await doc.dispose();
    await expectLater(page.loadStructTree(), throwsStateError);
    expect(snapshot.headings.single.displayText, 'One Two Three');
    expect(() => snapshot.roots.clear(), throwsUnsupportedError);
  });
  test('untagged page has no structure snapshot', () async {
    expect(await (await open('untagged')).loadStructTree(), isNull);
  });
  test('progressive pages independently resolve reused MCIDs in page-relative coordinates', () async {
    final doc = await PdfDocument.openData(fixtures['twoPages']!, useProgressiveLoading: true);
    addTearDown(doc.dispose);
    final placeholder = doc.pages.last;
    expect(placeholder.isLoaded, isFalse);
    await expectLater(placeholder.loadStructTree(), throwsStateError);
    await doc.loadPagesProgressively<void>();
    final labels = <String?>[];
    for (final page in doc.pages) {
      final tree = (await page.loadStructTree())!;
      final heading = tree.headings.single;
      expect(tree.pageNumber, page.pageNumber);
      expect(heading.headingLevel, page.pageNumber);
      expect(heading.firstContentRect, (await page.loadText())!.charRects.first);
      labels.add(heading.displayText);
    }
    expect(labels, ['First', 'Next']);
  });
  test('nested structure order governs text and rectangles', () async {
    final page = await open('order');
    expect((await page.loadText())!.fullText, 'Three\r\nBody\r\nTwo\r\nOne');
    final tree = (await page.loadStructTree())!;
    expect(tree.pageNumber, 1);
    final h = tree.headings.single;
    expect(h.displayText, 'One Two Three');
    expect(h.firstContentRect!.bottom, closeTo(600, 2));
    expect((h.children[1] as PdfStructElement).displayText, 'Two');
    final text = (await page.loadStructTree(detail: PdfStructDetail.text))!.headings.single;
    expect(text.displayText, h.displayText);
    expect(text.firstContentRect, isNull);
    final hierarchy = (await page.loadStructTree(detail: PdfStructDetail.hierarchy))!.headings.single;
    expect((hierarchy.children.first as PdfStructContent).result, isA<PdfStructNotRequested>());
    expect(hierarchy.displayText, isNull);
  });
  test('each marked invocation owns its nested unmarked text', () async {
    final page = await open('invoked');
    final h = (await page.loadStructTree())!.headings.last;
    expect(h.displayText, 'FORM FORM');
    final boxes = h.children.cast<PdfStructContent>().map(
      (c) => (c.result as PdfStructResolved).runs.single.rects!.first,
    );
    expect(boxes.first.bottom - boxes.last.bottom, closeTo(200, 0.1));
  });
  test('generated separators within one MCID are preserved in source runs', () async {
    final page = await open('single');
    final h = (await page.loadStructTree())!.headings.single;
    final result = (h.children.single as PdfStructContent).result as PdfStructResolved;
    expect(result.runs.single.text, 'Three\r\nOne');
    expect(h.displayText, 'Three One');
  });
}

class _UnsupportedPage extends Fake implements PdfPage {}

const _assetServer = '''
import 'dart:io';
import 'package:stream_channel/stream_channel.dart';

Future<void> hybridMain(StreamChannel<Object?> channel) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final name = request.uri.pathSegments.last;
    final file = File('assets/\$name');
    request.response.headers.set('Access-Control-Allow-Origin', '*');
    if (!file.existsSync()) {
      request.response.statusCode = HttpStatus.notFound;
    } else {
      request.response.headers.contentType = file.path.endsWith('.wasm')
          ? ContentType('application', 'wasm')
          : ContentType('text', 'javascript', charset: 'utf-8');
      await request.response.addStream(file.openRead());
    }
    await request.response.close();
  });
  channel.sink.add(Uri(scheme: 'http', host: 'localhost', port: server.port, path: '/').toString());
}
''';
