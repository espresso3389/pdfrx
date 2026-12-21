import 'package:material_ui/material_ui.dart';

/// Paints a realistic open-book spine crease on the left and stepped,
/// crisp layered page sheets along the right edge of the active page.
class PdfBookEdgePainter extends CustomPainter {
  const PdfBookEdgePainter({
    required this.hasPrevious,
    required this.hasNext,
    required this.isDark,
  });

  final bool hasPrevious;
  final bool hasNext;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (hasPrevious) {
      _paintSpineGutter(canvas, size);
    }
    if (hasNext) {
      _paintStackedSheets(canvas, size);
    }
  }

  void _paintSpineGutter(Canvas canvas, Size size) {
    final gutterRect = Rect.fromLTWH(0, 0, 24, size.height);
    canvas.drawRect(
      gutterRect,
      Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.black.withValues(alpha: isDark ? 0.34 : 0.20),
            Colors.black.withValues(alpha: isDark ? 0.14 : 0.08),
            Colors.white.withValues(alpha: isDark ? 0.05 : 0.16),
            Colors.transparent,
          ],
          stops: const [0.0, 0.22, 0.48, 1.0],
        ).createShader(gutterRect),
    );
  }

  void _paintStackedSheets(Canvas canvas, Size size) {
    const sheetOffsets = [10.0, 7.5, 5.0, 2.5];
    const verticalInsets = [6.0, 4.2, 2.6, 1.2];
    const sheetFillsLight = [
      Color(0xFFDAD5CC),
      Color(0xFFE5E1D9),
      Color(0xFFF0EDE7),
      Color(0xFFF9F8F5),
    ];
    const sheetFillsDark = [
      Color(0xFF9E9990),
      Color(0xFFB3AEA5),
      Color(0xFFC8C3BA),
      Color(0xFFDCD8D0),
    ];

    final fills = isDark ? sheetFillsDark : sheetFillsLight;
    final edgeStroke = Paint()
      ..color = Colors.black.withValues(alpha: isDark ? 0.32 : 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;

    // Soft cast shadow beneath the whole page stack.
    final outerRect = Rect.fromLTWH(
      size.width - 1,
      verticalInsets.first,
      sheetOffsets.first + 2,
      (size.height - verticalInsets.first * 2).clamp(0.0, size.height),
    );
    canvas.drawShadow(
      Path()..addRect(outerRect),
      Colors.black.withValues(alpha: 0.32),
      6,
      false,
    );

    // Draw deepest sheet first so each upper sheet overlaps cleanly.
    for (var i = 0; i < sheetOffsets.length; i++) {
      final insetY = verticalInsets[i];
      final rightX = size.width + sheetOffsets[i];
      final h = (size.height - insetY * 2).clamp(0.0, size.height);
      final sheetRect = Rect.fromLTRB(size.width - 1, insetY, rightX, insetY + h);

      canvas.drawRect(sheetRect, Paint()..color = fills[i]);
      canvas.drawLine(
        Offset(rightX, insetY),
        Offset(rightX, insetY + h),
        edgeStroke,
      );
      canvas.drawLine(
        Offset(size.width, insetY),
        Offset(rightX, insetY),
        edgeStroke,
      );
      canvas.drawLine(
        Offset(size.width, insetY + h),
        Offset(rightX, insetY + h),
        edgeStroke,
      );
    }

    // Crisp right border of the active top page.
    canvas.drawLine(
      Offset(size.width, 0),
      Offset(size.width, size.height),
      Paint()
        ..color = Colors.black.withValues(alpha: isDark ? 0.35 : 0.20)
        ..strokeWidth = 0.9,
    );
  }

  @override
  bool shouldRepaint(covariant PdfBookEdgePainter oldDelegate) =>
      oldDelegate.hasPrevious != hasPrevious ||
      oldDelegate.hasNext != hasNext ||
      oldDelegate.isDark != isDark;
}
