import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdfrx/pdfrx.dart';

import 'emoji_rasterizer_io.dart' as flutter_rasterizer;

@JS('document')
external _DomDocument? get _document;

extension type _DomDocument._(JSObject _) implements JSObject {
  external _HtmlCanvasElement createElement(String tagName);
}

extension type _HtmlCanvasElement._(JSObject _) implements JSObject {
  external set width(int value);
  external set height(int value);
  external _CanvasRenderingContext2D? getContext(String contextId);
}

extension type _CanvasRenderingContext2D._(JSObject _) implements JSObject {
  external set font(String value);
  external set textAlign(String value);
  external set textBaseline(String value);
  external _TextMetrics measureText(String text);
  external void clearRect(num x, num y, num w, num h);
  external void fillText(String text, num x, num y);
  external _ImageData getImageData(int sx, int sy, int sw, int sh);
}

extension type _TextMetrics._(JSObject _) implements JSObject {
  external double get width;
}

extension type _ImageData._(JSObject _) implements JSObject {
  external JSUint8ClampedArray get data;
}

/// Rasterizes a single emoji or symbol grapheme cluster on Web using an
/// offscreen HTML5 2D `<canvas>` so the browser's native color emoji engine
/// renders full-color RGBA pixels synchronously without depending on CanvasKit's
/// async fallback font downloads or WebGL readback.
Future<PdfFreeTextRunImage?> renderEmojiForFreeText(String grapheme, double fontSize) async {
  try {
    final doc = _document;
    if (doc != null) {
      const scale = 3.0;
      final fontPx = fontSize * scale;
      const emojiFontStack = '"Apple Color Emoji", "Segoe UI Emoji", "Noto Color Emoji", sans-serif';
      final fontSpec = '${fontPx.toStringAsFixed(2)}px $emojiFontStack';

      final canvas = doc.createElement('canvas');
      final ctx = canvas.getContext('2d');
      if (ctx != null) {
        ctx.font = fontSpec;
        final measuredPx = ctx.measureText(grapheme).width;
        final logicalW = math.max(fontSize, measuredPx / scale + 2.0);
        final logicalH = fontSize * 1.2;
        final pixelW = math.max(1, (logicalW * scale).ceil());
        final pixelH = math.max(1, (logicalH * scale).ceil());

        // Resizing the canvas resets 2D context state, so configure font/alignment after.
        canvas.width = pixelW;
        canvas.height = pixelH;
        ctx.font = fontSpec;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        ctx.clearRect(0, 0, pixelW, pixelH);
        ctx.fillText(grapheme, pixelW / 2.0, pixelH / 2.0);

        final clamped = ctx.getImageData(0, 0, pixelW, pixelH).data.toDart;
        var hasVisiblePixel = false;
        for (var i = 3; i < clamped.length; i += 4) {
          if (clamped[i] > 0) {
            hasVisiblePixel = true;
            break;
          }
        }
        if (hasVisiblePixel) {
          return PdfFreeTextRunImage(
            width: pixelW,
            height: pixelH,
            scale: scale,
            pixels: Uint8List.fromList(clamped),
            advance: logicalW,
          );
        }
      }
    }
  } catch (_) {
    // Fall back to Flutter TextPainter rasterization below.
  }
  return flutter_rasterizer.renderEmojiForFreeText(grapheme, fontSize);
}
