import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'pdf_page_curl_geometry.dart';

/// Paints the curled-back paper flap, cylindrical lighting, and cast shadow.
class PdfPageCurlOverlayPainter extends CustomPainter {
  const PdfPageCurlOverlayPainter({
    required this.progress,
    required this.verticalBias,
    required this.isBottomCurl,
    required this.isDark,
  });

  final double progress;
  final double verticalBias;
  final bool isBottomCurl;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0.005 || progress >= 0.995) return;

    final g = computeCurlGeometry(
      size,
      progress,
      verticalBias,
      isBottomCurl: isBottomCurl,
    );
    if (!g.isActive) return;

    final flapPath = g.buildFlapPath();
    if (flapPath.getBounds().isEmpty) return;

    // Direction perpendicular to fold ridge pointing toward the revealed page.
    final ridge = g.foldEnd - g.foldStart;
    final ridgeLen = ridge.distance;
    if (ridgeLen < 1e-3) return;
    var revealNormal = Offset(-ridge.dy / ridgeLen, ridge.dx / ridgeLen);
    final toCorner = g.reflectedCorner - g.foldStart;
    if (revealNormal.dx * toCorner.dx + revealNormal.dy * toCorner.dy > 0) {
      revealNormal = -revealNormal;
    }

    // Smoothly fade in/out only at the very start/end of the curl so shadow
    // depth and darkness stay steady while dragging across the page.
    final fade =
        (progress / 0.06).clamp(0.0, 1.0) *
        ((1.0 - progress) / 0.06).clamp(0.0, 1.0);
    const shadowDepth = 22.0;
    final shadowStart = g.foldStart + revealNormal * shadowDepth;
    final shadowEnd = g.foldEnd + revealNormal * shadowDepth;
    final shadowPath = Path()
      ..moveTo(g.foldStart.dx, g.foldStart.dy)
      ..lineTo(shadowStart.dx, shadowStart.dy)
      ..lineTo(shadowEnd.dx, shadowEnd.dy)
      ..lineTo(g.foldEnd.dx, g.foldEnd.dy)
      ..quadraticBezierTo(g.ctrl.dx, g.ctrl.dy, g.foldStart.dx, g.foldStart.dy)
      ..close();

    final ridgeMid = (g.foldStart + g.foldEnd) * 0.5;
    final shadowAlpha = 0.24 * fade;

    canvas.save();
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawPath(
      shadowPath,
      Paint()
        ..shader = ui.Gradient.linear(
          ridgeMid,
          ridgeMid + revealNormal * shadowDepth,
          [
            Colors.black.withValues(alpha: shadowAlpha),
            Colors.black.withValues(alpha: shadowAlpha * 0.30),
            Colors.transparent,
          ],
          const [0.0, 0.45, 1.0],
        ),
    );
    canvas.restore();

    // Soft blurred drop shadow under the curled flap.
    canvas.drawPath(
      flapPath,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.16 * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
    );

    final paperBase = isDark ? const Color(0xFFE5E7EB) : const Color(0xFFF8F9FA);
    final edgeShade = isDark ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0);
    final midPaper = isDark ? const Color(0xFFE5E7EB) : const Color(0xFFF6F7F9);
    final flapNormal = -revealNormal;
    final flapSpan = (size.width * 0.45).clamp(40.0, 220.0);

    // Always fill with a solid opaque paper base so the flap never blinks transparent.
    canvas.drawPath(flapPath, Paint()..color = paperBase);

    canvas.drawPath(
      flapPath,
      Paint()
        ..shader = ui.Gradient.linear(
          ridgeMid,
          ridgeMid + flapNormal * flapSpan,
          [edgeShade, Colors.white, midPaper, const Color(0xFFDCDFE6)],
          const [0.0, 0.18, 0.72, 1.0],
        ),
    );

    canvas.drawPath(
      flapPath,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.08)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant PdfPageCurlOverlayPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.verticalBias != verticalBias ||
      oldDelegate.isBottomCurl != isBottomCurl ||
      oldDelegate.isDark != isDark;
}
