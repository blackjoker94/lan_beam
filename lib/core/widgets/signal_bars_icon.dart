import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Crisp 4-bar live LAN signal strength meter rendered via `CustomPainter`.
class SignalBarsIcon extends StatelessWidget {
  final int activeBars;
  final Color color;
  final double width;
  final double height;

  const SignalBarsIcon({
    super.key,
    this.activeBars = 4,
    this.color = AppColors.signal,
    this.width = 14,
    this.height = 11,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(width, height),
      painter: _SignalBarsPainter(activeBars: activeBars, color: color),
    );
  }
}

class _SignalBarsPainter extends CustomPainter {
  final int activeBars;
  final Color color;

  const _SignalBarsPainter({
    required this.activeBars,
    required this.color,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const barCount = 4;
    final gap = size.width * 0.12;
    final barWidth = (size.width - gap * (barCount - 1)) / barCount;
    final inactivePaint = Paint()..color = AppColors.borderStrong;
    final activePaint = Paint()..color = color;

    for (var i = 0; i < barCount; i++) {
      final fraction = 0.35 + (i * 0.215);
      final barHeight = size.height * fraction;
      final left = i * (barWidth + gap);
      final top = size.height - barHeight;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, barWidth, barHeight),
        const Radius.circular(1),
      );
      canvas.drawRRect(rect, i < activeBars ? activePaint : inactivePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignalBarsPainter oldDelegate) =>
      oldDelegate.activeBars != activeBars || oldDelegate.color != color;
}
