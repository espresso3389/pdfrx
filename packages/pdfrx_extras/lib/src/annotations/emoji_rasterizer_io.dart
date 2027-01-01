import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Rasterizes a single emoji or symbol grapheme cluster into a straight RGBA8888
/// [PdfFreeTextRunImage] using Flutter's [TextPainter].
Future<PdfFreeTextRunImage?> renderEmojiForFreeText(String grapheme, double fontSize) async {
  const scale = 3.0;
  final tp = TextPainter(
    text: TextSpan(
      text: grapheme,
      style: TextStyle(fontSize: fontSize),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final logicalW = math.max(fontSize, tp.width + 2.0);
  final logicalH = math.max(fontSize * 1.2, tp.height);
  final pixelW = math.max(1, (logicalW * scale).ceil());
  final pixelH = math.max(1, (logicalH * scale).ceil());
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(scale, scale);
  tp.paint(canvas, Offset.zero);
  final picture = recorder.endRecording();
  final image = await picture.toImage(pixelW, pixelH);
  try {
    final byteData =
        await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba) ??
        await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return null;
    final pixels = Uint8List.fromList(byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes));
    return PdfFreeTextRunImage(width: pixelW, height: pixelH, scale: scale, pixels: pixels, advance: logicalW);
  } finally {
    image.dispose();
    picture.dispose();
  }
}
