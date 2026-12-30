import 'dart:ui' show PathMetric;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// Endpoint descriptor for a single fiber-optic signal beam leaving the hub.
final class SignalBeamTarget {
  final Offset end;
  final bool isOnline;
  final bool isNearby;

  const SignalBeamTarget({
    required this.end,
    required this.isOnline,
    this.isNearby = false,
  });
}

/// Draws dual-layer luminous fiber-optic cubic Bezier signal beams from the
/// exact right perimeter of the `Gaming-PC` circular hub to each device card's
/// exact left-edge center, with glowing terminal jack dots on both ends.
class FiberOpticBeamsPainter extends CustomPainter {
  final Offset start;
  final List<SignalBeamTarget> targets;

  const FiberOpticBeamsPainter({
    required this.start,
    required this.targets,
  });

  /// Returns a point along the same cubic Bezier geometry at parameter [t]
  /// (`0..1`) so callers can place the frosted `4 ms` pill right on the curve.
  static Offset bezierPoint(Offset p0, Offset p3, double t) {
    final dx = (p3.dx - p0.dx) * 0.48;
    final p1 = Offset(p0.dx + dx, p0.dy);
    final p2 = Offset(p3.dx - dx, p3.dy);
    final u = 1 - t;
    final x =
        u * u * u * p0.dx +
        3 * u * u * t * p1.dx +
        3 * u * t * t * p2.dx +
        t * t * t * p3.dx;
    final y =
        u * u * u * p0.dy +
        3 * u * u * t * p1.dy +
        3 * u * t * t * p2.dy +
        t * t * t * p3.dy;
    return Offset(x, y);
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final target in targets) {
      final path = _buildCurve(start, target.end);

      if (target.isOnline) {
        // Outer blurred emerald-teal glow beam.
        final glowPaint = Paint()
          ..color = AppColors.signalTeal.withAlpha(65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 6
          ..strokeCap = StrokeCap.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
        canvas.drawPath(path, glowPaint);

        // Crisp dashed emerald core.
        final corePaint = Paint()
          ..color = AppColors.signal.withAlpha(225)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.8
          ..strokeCap = StrokeCap.round;
        _drawDashedPath(canvas, path, corePaint, dashLength: 7, gapLength: 5);

        // Glowing terminal jack dots at exact start & end anchors.
        _drawJackDot(canvas, start, AppColors.signal, glowing: true);
        _drawJackDot(canvas, target.end, AppColors.signal, glowing: true);
      } else {
        final color = target.isNearby
            ? AppColors.beaconCyan.withAlpha(115)
            : const Color(0x38FFFFFF);
        final mutedPaint = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..strokeCap = StrokeCap.round;
        _drawDashedPath(canvas, path, mutedPaint, dashLength: 3, gapLength: 6);
        _drawJackDot(canvas, start, color, glowing: false);
        _drawJackDot(canvas, target.end, color, glowing: false);
      }
    }
  }

  Path _buildCurve(Offset p0, Offset p3) {
    final dx = (p3.dx - p0.dx) * 0.48;
    return Path()
      ..moveTo(p0.dx, p0.dy)
      ..cubicTo(p0.dx + dx, p0.dy, p3.dx - dx, p3.dy, p3.dx, p3.dy);
  }

  void _drawDashedPath(
    Canvas canvas,
    Path path,
    Paint paint, {
    required double dashLength,
    required double gapLength,
  }) {
    for (final PathMetric metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = (distance + dashLength).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashLength + gapLength;
      }
    }
  }

  void _drawJackDot(
    Canvas canvas,
    Offset center,
    Color color, {
    required bool glowing,
  }) {
    if (glowing) {
      canvas.drawCircle(
        center,
        6,
        Paint()
          ..color = color.withAlpha(80)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      );
      canvas.drawCircle(center, 3.2, Paint()..color = color);
      canvas.drawCircle(center, 1.3, Paint()..color = AppColors.pearl);
    } else {
      canvas.drawCircle(center, 2.4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant FiberOpticBeamsPainter oldDelegate) {
    if (oldDelegate.start != start ||
        oldDelegate.targets.length != targets.length) {
      return true;
    }
    for (var i = 0; i < targets.length; i++) {
      final a = oldDelegate.targets[i];
      final b = targets[i];
      if (a.end != b.end ||
          a.isOnline != b.isOnline ||
          a.isNearby != b.isNearby) {
        return true;
      }
    }
    return false;
  }
}
