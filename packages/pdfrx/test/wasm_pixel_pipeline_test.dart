@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:web/web.dart' as web;

import 'fixtures/dark_mode_chart.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final server = spawnHybridCode(_assetServer);
    Pdfrx.pdfiumWasmModulesUrl = await server.stream.first as String;
    await pdfrxFlutterInitialize();
  });

  late PdfDocument document;
  late _RenderLog log;
  setUp(() async {
    document = await PdfDocument.openData(_pdf());
    log = _RenderLog()..install();
  });
  tearDown(() async {
    log.restore();
    await document.dispose();
  });

  test('extracts embedded images, including a transformed form on an offset page', () async {
    final pdf = await PdfDocument.openUri(Uri.parse(Pdfrx.pdfiumWasmModulesUrl!).resolve('embedded-images.pdf'));
    addTearDown(pdf.dispose);
    final page = pdf.pages.single;
    final images = await page.loadImages();
    expect(images.map((i) => (i.width, i.height)), [(2, 2), (2, 1), (2, 2)]);
    expect(images.last.bounds, const PdfRect(90, 200, 120, 170));
    expect(images.last.clipped?.bounds, const PdfRect(90, 200, 120, 170));
    final rgb = (await images[1].loadImage())!;
    addTearDown(rgb.dispose);
    expect(rgb.pixels, [0, 0, 255, 255, 255, 0, 0, 255]);
    final gray = (await images.last.loadImage())!;
    addTearDown(gray.dispose);
    expect(gray.pixels, [0, 0, 0, 255, 64, 64, 64, 255, 128, 128, 128, 255, 255, 255, 255, 255]);
    await pdf.dispose();
    expect(await images.first.loadImage(), isNull);
    expect(await page.loadImages(), isEmpty);
  });

  test('clipped exposes clipped bounds and null for completely clipped images', () async {
    final pdf = await PdfDocument.openData(_clippedImagesPdf());
    addTearDown(pdf.dispose);
    final images = await pdf.pages.single.loadImages();
    expect(images, hasLength(2));

    expect(images[0].bounds.left, closeTo(49.5, 0.01));
    expect(images[0].bounds.top, closeTo(659.7, 0.01));
    expect(images[0].bounds.right, closeTo(562.5, 0.01));
    expect(images[0].bounds.bottom, closeTo(18.45, 0.01));
    final clipped = images[0].clipped!;
    expect(clipped.bounds.left, closeTo(49.5, 0.01));
    expect(clipped.bounds.top, closeTo(659.7, 0.01));
    expect(clipped.bounds.right, closeTo(562.5, 0.01));
    expect(clipped.bounds.bottom, closeTo(110.7, 0.01));

    expect(images[1].bounds.left, closeTo(100, 0.01));
    expect(images[1].bounds.top, closeTo(140, 0.01));
    expect(images[1].bounds.right, closeTo(140, 0.01));
    expect(images[1].bounds.bottom, closeTo(100, 0.01));
    expect(images[1].clipped, isNull);
  });

  test('preserves chart hues and applies a custom curve inside forms', () => verifyDarkModeChart(expect));

  test('dark rendering preserves or inverts embedded image pixels', () async {
    final pdf = await PdfDocument.openUri(Uri.parse(Pdfrx.pdfiumWasmModulesUrl!).resolve('embedded-images.pdf'));
    addTearDown(pdf.dispose);
    for (final (flags, bgra, background) in [
      (PdfPageRenderFlags.darkMode, [0, 0, 255, 255], 0),
      (PdfPageRenderFlags.invertColors, [255, 255, 0, 255], 0),
      (PdfPageRenderFlags.none, [0, 0, 255, 255], 255),
    ]) {
      final image = (await pdf.pages.single.render(flags: flags))!;
      addTearDown(image.dispose);
      final offset = (90 * image.width + 165) * 4;
      expect(image.pixels.sublist(offset, offset + 4), bgra);
      expect(image.pixels.take(4), [background, background, background, 255]);
    }
  });

  test('replacing a page invalidates an image from its previous native slot', () async {
    final url = Uri.parse(Pdfrx.pdfiumWasmModulesUrl!).resolve('embedded-images.pdf');
    final first = await PdfDocument.openUri(url);
    addTearDown(first.dispose);
    final image = (await first.pages.single.loadImages()).first;
    final second = await PdfDocument.openUri(url);
    addTearDown(second.dispose);
    first.pages = [second.pages.single];
    await first.assemble();
    expect(await image.loadImage(), isNull);
    expect(await first.pages.single.loadImages(), hasLength(3));
  });

  for (final rotation in PdfPageRotation.values) {
    test('bitmap-only pixels match raw decoding for $rotation', () async {
      final page = document.pages.single;
      final raw = await page.render(
        x: 13,
        y: 17,
        width: 180,
        height: 120,
        fullWidth: 400,
        fullHeight: 600,
        rotationOverride: rotation,
      );
      addTearDown(raw!.dispose);
      final expected = await raw.createImage();
      addTearDown(expected.dispose);
      final displayed = await page.renderForDisplay(
        x: 13,
        y: 17,
        width: 180,
        height: 120,
        fullWidth: 400,
        fullHeight: 600,
        rotationOverride: rotation,
      );
      addTearDown(displayed!.dispose);
      expect(await _pixels(displayed), await _pixels(expected));
      expect(log.replies.map((reply) => reply.rawBytes), [180 * 120 * 4, 0]);
      expect(log.replies.map((reply) => reply.bitmap != null), [false, true]);
    });
  }

  test('dark palette and full inversion reach the worker bitmap display path', () async {
    for (final (excludeImages, rgba) in [
      (true, [255, 0, 0, 255]),
      (false, [0, 255, 255, 255]),
    ]) {
      final image = (await document.pages.single.renderForDisplay(
        darkMode: PdfDarkModeSettings(excludeImages: excludeImages),
      ))!;
      addTearDown(image.dispose);
      expect((await _pixels(image)).take(4), rgba);
      expect(log.replies.last.bitmap, isNotNull);
    }
  });

  test('raw pixels remain writable and createImage observes edits', () async {
    final raw = await document.pages.single.render(width: 50, height: 50);
    addTearDown(raw!.dispose);
    expect(raw.pixels.length, 50 * 50 * 4);
    raw.pixels.setRange(0, 4, [17, 31, 83, 255]);
    final image = await raw.createImage();
    addTearDown(image.dispose);
    expect((await _pixels(image)).take(4), [83, 31, 17, 255]);
    expect(log.replies.single.bitmap, isNull);
  });

  test('pixel threshold requests raw output and preserves raw codec behavior', () async {
    final page = document.pages.single;
    final raw = await page.render(width: 96, height: 64);
    addTearDown(raw!.dispose);
    final expected = await raw.createImage(pixelSizeThreshold: 64);
    addTearDown(expected.dispose);
    final image = await page.renderForDisplay(width: 96, height: 64, pixelSizeThreshold: 64);
    addTearDown(image!.dispose);
    // Compare the unchanged raw codec: some Flutter Web engines ignore its resize hints.
    expect((image.width, image.height), (expected.width, expected.height));
    expect(await _pixels(image), await _pixels(expected));
    expect(log.replies.map((reply) => reply.rawBytes), [96 * 64 * 4, 96 * 64 * 4]);
    expect(log.replies.map((reply) => reply.flags & 0x40000000), [0, 0]);
    expect(log.replies.map((reply) => reply.bitmap), [null, null]);
  });

  test('pixel threshold uses backend defaults through rotated and renumbered pages', () async {
    final page = document.pages.single.rotatedCW90().withPageNumber(7);
    final raw = await page.render(width: 80);
    addTearDown(raw!.dispose);
    // Proxies forward the unspecified height to the 200x300 base page.
    expect((raw.width, raw.height), (80, 300));
    final expected = await raw.createImage(pixelSizeThreshold: 240);
    addTearDown(expected.dispose);
    final image = await page.renderForDisplay(width: 80, pixelSizeThreshold: 240);
    addTearDown(image!.dispose);
    expect((image.width, image.height), (expected.width, expected.height));
    expect(await _pixels(image), await _pixels(expected));
    expect(log.replies.map((reply) => reply.rawBytes), [80 * 300 * 4, 80 * 300 * 4]);
    expect(log.replies.map((reply) => reply.flags & 0x40000000), [0, 0]);
    expect(log.replies.map((reply) => reply.bitmap), [null, null]);
  });

  test('an image already within the pixel threshold keeps the bitmap-only path', () async {
    final image = await document.pages.single.renderForDisplay(
      fullWidth: 64.9,
      fullHeight: 32.9,
      pixelSizeThreshold: 64,
    );
    addTearDown(image!.dispose);
    expect((image.width, image.height), (64, 32));
    expect(log.replies.single.rawBytes, 0);
    expect(log.replies.single.bitmap, isNotNull);
  });

  for (final flags in [0, PdfPageRenderFlags.premultipliedAlpha]) {
    test('transparent display preserves raw decoding with flags $flags', () async {
      final page = document.pages.single;
      final raw = await page.render(width: 60, height: 90, backgroundColor: 0x804080c0, flags: flags);
      addTearDown(raw!.dispose);
      final expected = await raw.createImage();
      addTearDown(expected.dispose);
      final image = await page.renderForDisplay(width: 60, height: 90, backgroundColor: 0x804080c0, flags: flags);
      addTearDown(image!.dispose);
      expect(await _pixels(image), await _pixels(expected));
      expect(log.replies.last.rawBytes, 60 * 90 * 4);
      expect(log.replies.last.bitmap, isNull);
    });
  }
}

Future<Uint8List> _pixels(ui.Image image) async =>
    (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();

class _RenderLog {
  _RenderLog() {
    // Capture before install replaces sendCommand; a lazy initializer would capture the wrapper itself.
    original = communicator.getProperty<JSFunction>('sendCommand'.toJS);
  }

  final communicator = globalContext.getProperty<JSObject>('PdfiumWasmCommunicator'.toJS);
  late final JSFunction original;
  final replies = <({int flags, int rawBytes, web.ImageBitmap? bitmap})>[];

  void install() {
    JSAny? sendCommand(JSString command, JSAny? parameters, [JSAny? transfer]) {
      final response = original.callAsFunction(communicator, command, parameters, transfer);
      if (command.toDart != 'renderPage') return response;
      final flags = (parameters as JSObject).getProperty<JSNumber>('flags'.toJS).toDartInt;
      return (() async {
        final result = (await (response as JSPromise<JSAny?>).toDart)! as JSObject;
        final pixels = result.getProperty<JSArrayBuffer?>('imageData'.toJS);
        replies.add((
          flags: flags,
          rawBytes: pixels?.toDart.lengthInBytes ?? 0,
          bitmap: result.getProperty<web.ImageBitmap?>('imageBitmap'.toJS),
        ));
        return result;
      })().toJS;
    }

    communicator.setProperty('sendCommand'.toJS, sendCommand.toJS);
  }

  void restore() => communicator.setProperty('sendCommand'.toJS, original);
}

const _assetServer = '''
import 'dart:io';
import 'package:stream_channel/stream_channel.dart';

Future<void> hybridMain(StreamChannel<Object?> channel) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    final name = request.uri.pathSegments.last;
    final file = File(name == 'embedded-images.pdf' ? '../pdfrx_engine/test/assets/embedded-images.pdf' : 'assets/\$name');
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

Uint8List _pdf() {
  const content = '1 0 0 rg 0 0 100 300 re f\n0 0.5 0 rg 100 0 100 150 re f';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Contents 4 0 R >>',
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[0];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    buffer.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = buffer.length;
  buffer.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write('trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF');
  return Uint8List.fromList(ascii.encode(buffer.toString()));
}

Uint8List _clippedImagesPdf() {
  const imageData = '00 40 80 FF>';
  const content =
      'q 0.24 0 0 -0.24 0 792 cm '
      '206.25 551.25 2137.5 2287.5 re W* n '
      'q 2137.5 0 0 -2671.875 206.25 3223.125 cm /Im0 Do Q Q '
      'q 10 10 30 30 re W n q 40 0 0 40 100 100 cm /Im0 Do Q Q';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceGray /BitsPerComponent 8 '
        '/Filter /ASCIIHexDecode /Length ${imageData.length} >>\nstream\n$imageData\nendstream',
    '<< /Length ${content.length} >>\nstream\n$content\nendstream',
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[0];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buffer.length);
    buffer.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = buffer.length;
  buffer.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write('trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF');
  return Uint8List.fromList(ascii.encode(buffer.toString()));
}
