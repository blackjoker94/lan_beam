import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// Atmospheric dual-layer studio lighting + radial-masked precision micro-dot
/// matrix backdrop matching the LanBeam v5 Flagship Optical Glass theme.
class OpticalStudioBackdrop extends StatelessWidget {
  final Alignment bloomAlignment;
  final double bloomRadius;
  final double dotSpacing;

  const OpticalStudioBackdrop({
    super.key,
    this.bloomAlignment = const Alignment(-0.55, 0),
    this.bloomRadius = 0.72,
    this.dotSpacing = 22,
  });

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: AppColors.canvas,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Primary emerald-teal live signal bloom behind active hub / orb.
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: bloomAlignment,
                radius: bloomRadius,
                colors: const [
                  AppColors.studioBloom,
                  AppColors.studioBloomSoft,
                  Colors.transparent,
                ],
                stops: const [0, 0.45, 1],
              ),
            ),
          ),
          // Secondary cool sapphire top-right gallery wash.
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(0.85, -0.85),
                radius: 0.9,
                colors: [
                  AppColors.sapphireWash,
                  Colors.transparent,
                ],
              ),
            ),
          ),
          // Radial-masked precision micro-dot grid.
          IgnorePointer(
            child: CustomPaint(
              painter: _MicroDotGridPainter(
                bloomAlignment: bloomAlignment,
                spacing: dotSpacing,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MicroDotGridPainter extends CustomPainter {
  final Alignment bloomAlignment;
  final double spacing;

  const _MicroDotGridPainter({
    required this.bloomAlignment,
    required this.spacing,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final center = Offset(
      size.width * ((bloomAlignment.x + 1) / 2),
      size.height * ((bloomAlignment.y + 1) / 2),
    );
    final maxFadeDistance = math.max(size.width, size.height) * 0.65;
    final paint = Paint()..style = PaintingStyle.fill;

    for (var y = spacing / 2; y < size.height; y += spacing) {
      for (var x = spacing / 2; x < size.width; x += spacing) {
        final dist = (Offset(x, y) - center).distance;
        if (dist >= maxFadeDistance) continue;
        final fade = 1.0 - (dist / maxFadeDistance);
        final alpha = (fade * fade * 0.095).clamp(0.0, 0.1);
        if (alpha < 0.01) continue;
        paint.color = Color.fromRGBO(245, 247, 250, alpha);
        canvas.drawCircle(Offset(x, y), 0.9, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MicroDotGridPainter oldDelegate) =>
      oldDelegate.bloomAlignment != bloomAlignment ||
      oldDelegate.spacing != spacing;
}
