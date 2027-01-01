import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdfrx/pdfrx.dart';

import 'emoji_rasterizer_io.dart' as flutter_rasterizer;

/// Rasterizes a single emoji or symbol grapheme cluster on Web using an
/// offscreen HTML5 2D `<canvas>` so the browser's native color emoji engine
/// renders full-color RGBA pixels synchronously without depending on CanvasKit's
/// async fallback font downloads or WebGL readback.
Future<PdfFreeTextRunImage?> renderEmojiForFreeText(String grapheme, double fontSize) async {
  try {
    final doc = globalContext['document'] as JSObject?;
    if (doc != null) {
      const scale = 3.0;
      final fontPx = fontSize * scale;
      const emojiFontStack = '"Apple Color Emoji", "Segoe UI Emoji", "Noto Color Emoji", sans-serif';
      final fontSpec = '${fontPx.toStringAsFixed(2)}px $emojiFontStack';

      final canvas = doc.callMethod<JSObject>('createElement'.toJS, 'canvas'.toJS);
      final ctx = canvas.callMethod<JSObject?>('getContext'.toJS, '2d'.toJS);
      if (ctx != null) {
        ctx['font'] = fontSpec.toJS;
        final metrics = ctx.callMethod<JSObject>('measureText'.toJS, grapheme.toJS);
        final measuredPx = (metrics['width'] as JSNumber?)?.toDartDouble ?? fontPx;
        final logicalW = math.max(fontSize, measuredPx / scale + 2.0);
        final logicalH = fontSize * 1.2;
        final pixelW = math.max(1, (logicalW * scale).ceil());
        final pixelH = math.max(1, (logicalH * scale).ceil());

        // Resizing the canvas resets 2D context state, so configure font/alignment after.
        canvas['width'] = pixelW.toJS;
        canvas['height'] = pixelH.toJS;
        ctx['font'] = fontSpec.toJS;
        ctx['textAlign'] = 'center'.toJS;
        ctx['textBaseline'] = 'middle'.toJS;
        ctx.callMethod<JSAny?>('clearRect'.toJS, 0.toJS, 0.toJS, pixelW.toJS, pixelH.toJS);
        ctx.callMethod<JSAny?>('fillText'.toJS, grapheme.toJS, (pixelW / 2.0).toJS, (pixelH / 2.0).toJS);

        final imageData = ctx.callMethod<JSObject>('getImageData'.toJS, 0.toJS, 0.toJS, pixelW.toJS, pixelH.toJS);
        final data = imageData['data'] as JSUint8ClampedArray?;
        if (data != null) {
          final clamped = data.toDart;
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
    }
  } catch (_) {
    // Fall back to Flutter TextPainter rasterization below.
  }
  return flutter_rasterizer.renderEmojiForFreeText(grapheme, fontSize);
}
