import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// Geometric result of a 2D perpendicular-bisector page curl on a page of [size].
class CurlGeometry {
  const CurlGeometry({
    required this.foldStart,
    required this.foldEnd,
    required this.ctrl,
    required this.reflectedCorner,
    required this.unfoldedPolygon,
    required this.flapPolygon,
    required this.isBottomCurl,
    required this.isActive,
  });

  final Offset foldStart;
  final Offset foldEnd;
  final Offset ctrl;
  final Offset reflectedCorner;
  final List<Offset> unfoldedPolygon;
  final List<Offset> flapPolygon;
  final bool isBottomCurl;
  final bool isActive;

  /// Builds the clip path for the flat/unturned portion of the top page.
  Path buildUnfoldedPath(Size size) {
    if (!isActive) {
      return unfoldedPolygon.length < 3
          ? Path()
          : (Path()..addRect(Offset.zero & size));
    }
    if (unfoldedPolygon.length < 3) {
      return Path();
    }
    final path = Path()..moveTo(unfoldedPolygon.first.dx, unfoldedPolygon.first.dy);
    for (var i = 1; i < unfoldedPolygon.length; i++) {
      final p = unfoldedPolygon[i];
      if ((p - foldEnd).distance < 0.5 &&
          (unfoldedPolygon[i - 1] - foldStart).distance < 0.5) {
        path.quadraticBezierTo(ctrl.dx, ctrl.dy, p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    if ((unfoldedPolygon.first - foldEnd).distance < 0.5 &&
        (unfoldedPolygon.last - foldStart).distance < 0.5) {
      path.quadraticBezierTo(
        ctrl.dx,
        ctrl.dy,
        unfoldedPolygon.first.dx,
        unfoldedPolygon.first.dy,
      );
    }
    return path..close();
  }

  /// Builds the clip/paint path for the curled-back paper flap.
  Path buildFlapPath() {
    if (!isActive || flapPolygon.length < 3) return Path();
    final path = Path()..moveTo(flapPolygon.first.dx, flapPolygon.first.dy);
    for (var i = 1; i < flapPolygon.length; i++) {
      final p = flapPolygon[i];
      if ((p - foldEnd).distance < 0.5 &&
          (flapPolygon[i - 1] - foldStart).distance < 0.5) {
        path.quadraticBezierTo(ctrl.dx, ctrl.dy, p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    if ((flapPolygon.first - foldEnd).distance < 0.5 &&
        (flapPolygon.last - foldStart).distance < 0.5) {
      path.quadraticBezierTo(
        ctrl.dx,
        ctrl.dy,
        flapPolygon.first.dx,
        flapPolygon.first.dy,
      );
    }
    return path..close();
  }
}

/// Computes realistic 2D corner-fold physics using the perpendicular bisector
/// between the dragged corner and its rest position, constrained by spine length.
CurlGeometry computeCurlGeometry(
  Size size,
  double progress,
  double verticalBias, {
  bool? isBottomCurl,
}) {
  final w = size.width;
  final h = size.height;
  final t = progress.clamp(0.0, 1.0);
  final bottomCurl = isBottomCurl ?? (verticalBias >= 0.5);
  if (w <= 0 || h <= 0 || t <= 0.002) {
    return CurlGeometry(
      foldStart: Offset(w, 0),
      foldEnd: Offset(w, h),
      ctrl: Offset(w, h * 0.5),
      reflectedCorner: Offset(w, h),
      unfoldedPolygon: [Offset.zero, Offset(w, 0), Offset(w, h), Offset(0, h)],
      flapPolygon: const [],
      isBottomCurl: bottomCurl,
      isActive: false,
    );
  }

  final corner = bottomCurl ? Offset(w, h) : Offset(w, 0.0);
  final spineAnchor = bottomCurl ? Offset(0.0, h) : Offset.zero;
  final oppositeSpine = bottomCurl ? Offset.zero : Offset(0.0, h);

  final bias = verticalBias.clamp(0.08, 0.92);
  // Exact 0.50 signals a middle-edge drag (vertical fold, zero corner lift).
  // Corner drags use full vertical follow: (1 - bias) for bottom, bias for top.
  final isMiddle = (bias - 0.5).abs() < 0.001;
  final liftRatio = isMiddle ? 0.0 : (bottomCurl ? (1.0 - bias) : bias);
  final lift = liftRatio * h * 1.1 * math.sin(t * math.pi);

  var dragged = Offset(
    w * (1.0 - 2.0 * t),
    bottomCurl ? (h - lift) : lift,
  );

  // Enforce physical paper inextensibility around the left spine anchors.
  final fromSpine = dragged - spineAnchor;
  if (fromSpine.distance > w && fromSpine.distance > 1e-4) {
    dragged = spineAnchor + fromSpine * (w / fromSpine.distance);
  }
  final maxDiag = math.sqrt(w * w + h * h);
  final fromOpp = dragged - oppositeSpine;
  if (fromOpp.distance > maxDiag && fromOpp.distance > 1e-4) {
    dragged = oppositeSpine + fromOpp * (maxDiag / fromOpp.distance);
  }

  final dir = corner - dragged;
  final len = dir.distance;
  if (len < 1e-3) {
    return CurlGeometry(
      foldStart: corner,
      foldEnd: corner,
      ctrl: corner,
      reflectedCorner: corner,
      unfoldedPolygon: [Offset.zero, Offset(w, 0), Offset(w, h), Offset(0, h)],
      flapPolygon: const [],
      isBottomCurl: bottomCurl,
      isActive: false,
    );
  }

  final midpoint = (dragged + corner) * 0.5;
  final normal = dir / len; // Points from unfolded side toward curled corner.

  double signedDist(Offset p) =>
      (p.dx - midpoint.dx) * normal.dx + (p.dy - midpoint.dy) * normal.dy;

  void addUnique(List<Offset> list, Offset pt) {
    if (list.isEmpty || (list.last - pt).distance > 0.25) {
      list.add(pt);
    }
  }

  final rect = [Offset.zero, Offset(w, 0), Offset(w, h), Offset(0, h)];
  final unfolded = <Offset>[];
  final curledSide = <Offset>[];
  final intersections = <Offset>[];

  for (var i = 0; i < 4; i++) {
    final a = rect[i];
    final b = rect[(i + 1) % 4];
    final da = signedDist(a);
    final db = signedDist(b);

    if (da <= 0) {
      addUnique(unfolded, a);
    } else {
      addUnique(curledSide, a);
    }

    if ((da <= 0 && db > 0) || (da > 0 && db <= 0)) {
      final frac = (da / (da - db)).clamp(0.0, 1.0);
      final hit = Offset.lerp(a, b, frac)!;
      addUnique(unfolded, hit);
      addUnique(curledSide, hit);
      if (intersections.isEmpty || (intersections.last - hit).distance > 0.25) {
        intersections.add(hit);
      }
    }
  }
  if (unfolded.length > 1 && (unfolded.first - unfolded.last).distance <= 0.25) {
    unfolded.removeLast();
  }
  if (curledSide.length > 1 &&
      (curledSide.first - curledSide.last).distance <= 0.25) {
    curledSide.removeLast();
  }

  if (intersections.length < 2) {
    return CurlGeometry(
      foldStart: Offset.zero,
      foldEnd: Offset(0, h),
      ctrl: Offset(0, h * 0.5),
      reflectedCorner: dragged,
      unfoldedPolygon: unfolded,
      flapPolygon: const [],
      isBottomCurl: bottomCurl,
      isActive: false,
    );
  }

  // Order intersections along the unfolded polygon traversal so the Bezier ridge
  // connects foldStart -> foldEnd consistently in both paths.
  var foldStart = intersections[0];
  var foldEnd = intersections[1];
  for (var i = 0; i < unfolded.length; i++) {
    final curr = unfolded[i];
    final next = unfolded[(i + 1) % unfolded.length];
    if ((curr - intersections[0]).distance < 0.5 &&
        (next - intersections[1]).distance < 0.5) {
      foldStart = intersections[0];
      foldEnd = intersections[1];
      break;
    }
    if ((curr - intersections[1]).distance < 0.5 &&
        (next - intersections[0]).distance < 0.5) {
      foldStart = intersections[1];
      foldEnd = intersections[0];
      break;
    }
  }

  // Reflect curled-side vertices across the fold line (keep intersection points).
  final flap = <Offset>[];
  for (final p in curledSide) {
    final isHit = (p - foldStart).distance < 0.5 || (p - foldEnd).distance < 0.5;
    flap.add(isHit ? p : reflectPointAcrossLine(p, foldStart, foldEnd));
  }
  // Reverse flap order so foldStart -> foldEnd matches the unfolded edge direction.
  final orderedFlap = flap.reversed.toList();

  final bow = math.sin(t * math.pi) * w * 0.032;
  final ctrl = (foldStart + foldEnd) * 0.5 - normal * bow;

  return CurlGeometry(
    foldStart: foldStart,
    foldEnd: foldEnd,
    ctrl: ctrl,
    reflectedCorner: dragged,
    unfoldedPolygon: unfolded,
    flapPolygon: orderedFlap,
    isBottomCurl: bottomCurl,
    isActive: true,
  );
}

Offset reflectPointAcrossLine(Offset p, Offset a, Offset b) {
  final dx = b.dx - a.dx;
  final dy = b.dy - a.dy;
  final lenSq = dx * dx + dy * dy;
  if (lenSq < 1e-6) return p;
  final t = ((p.dx - a.dx) * dx + (p.dy - a.dy) * dy) / lenSq;
  final proj = Offset(a.dx + t * dx, a.dy + t * dy);
  return Offset(2 * proj.dx - p.dx, 2 * proj.dy - p.dy);
}

/// Builds the 2D reflection [Matrix4] across the fold line for page bleed-through.
Matrix4 computeCurlReflectionMatrix(
  Size size,
  double progress,
  double verticalBias, {
  bool? isBottomCurl,
}) {
  final g = computeCurlGeometry(
    size,
    progress,
    verticalBias,
    isBottomCurl: isBottomCurl,
  );
  if (!g.isActive) return Matrix4.identity();
  final dx = g.foldEnd.dx - g.foldStart.dx;
  final dy = g.foldEnd.dy - g.foldStart.dy;
  final len = math.sqrt(dx * dx + dy * dy);
  if (len < 1e-6) return Matrix4.identity();
  final nx = -dy / len;
  final ny = dx / len;
  final d = g.foldStart.dx * nx + g.foldStart.dy * ny;

  return Matrix4(
    1 - 2 * nx * nx, -2 * nx * ny, 0, 0,
    -2 * nx * ny, 1 - 2 * ny * ny, 0, 0,
    0, 0, 1, 0,
    2 * d * nx, 2 * d * ny, 0, 1,
  );
}
