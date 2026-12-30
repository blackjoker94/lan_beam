import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// Minimalist LanBeam v5 mark: concentric pearl signal rings around a luminous
/// emerald core dot inside a smoked glass squircle.
class LanBeamLogo extends StatelessWidget {
  final double size;

  const LanBeamLogo({super.key, this.size = 30});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppColors.elevated,
        border: Border.all(color: AppColors.borderStrong),
      ),
      child: Center(
        child: CustomPaint(
          size: Size.square(size * 0.62),
          painter: const _LogoRingsPainter(),
        ),
      ),
    );
  }
}

class _LogoRingsPainter extends CustomPainter {
  const _LogoRingsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final ringPaint = Paint()
      ..color = AppColors.pearl.withAlpha(200)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    canvas.drawCircle(center, size.width * 0.45, ringPaint);
    canvas.drawCircle(
      center,
      size.width * 0.25,
      ringPaint..color = AppColors.pearl.withAlpha(140),
    );
    canvas.drawCircle(center, size.width * 0.11, Paint()..color = AppColors.signal);
  }

  @override
  bool shouldRepaint(covariant _LogoRingsPainter oldDelegate) => false;
}
