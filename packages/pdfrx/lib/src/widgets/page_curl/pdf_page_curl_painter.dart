import 'dart:math' as math;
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

    final shadowDepth = 32.0 * math.sin(progress * math.pi).clamp(0.35, 1.0);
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
    final shadowAlpha = 0.38 * (1.0 - progress * 0.30);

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
            Colors.black.withValues(alpha: shadowAlpha * 0.35),
            Colors.transparent,
          ],
          const [0.0, 0.48, 1.0],
        ),
    );
    canvas.restore();

    canvas.drawShadow(flapPath, Colors.black.withValues(alpha: 0.48), 18, false);

    final paperBase = isDark ? const Color(0xFFE5E7EB) : const Color(0xFFF8F9FA);
    final edgeShade = isDark ? const Color(0xFFCBD5E1) : const Color(0xFFE2E8F0);
    final midPaper = isDark ? const Color(0xFFE5E7EB) : const Color(0xFFF6F7F9);
    final bounds = flapPath.getBounds();
    final center = bounds.center;
    final dx = center.dx - ridgeMid.dx;
    final dy = center.dy - ridgeMid.dy;
    final dist = math.sqrt(dx * dx + dy * dy);
    final ux = dist > 1e-3 ? dx / dist : 1.0;
    final uy = dist > 1e-3 ? dy / dist : 0.0;

    // Always fill with a solid opaque paper base so the flap never blinks transparent.
    canvas.drawPath(flapPath, Paint()..color = paperBase);

    canvas.drawPath(
      flapPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment(-ux, -uy),
          end: Alignment(ux, uy),
          colors: [edgeShade, Colors.white, midPaper, const Color(0xFFDCDFE6)],
          stops: const [0.0, 0.18, 0.72, 1.0],
        ).createShader(bounds),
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
