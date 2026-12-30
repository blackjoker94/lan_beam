import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// Mathematically dead-center circular hardware hub orb inside concentric
/// hairline rings, 60-tick precision compass ring, and 45° translucent radar
/// sweep cone.
///
/// Alignment guarantee: Text labels are strictly excluded from this widget so
/// [hub_orb_rings], [hub_orb_disc], and [hub_orb_icon] share the exact same
/// center coordinate `(ringDiameter / 2, ringDiameter / 2)` on all viewports.
class CenteredHubOrb extends StatelessWidget {
  final double ringDiameter;
  final double hubSize;
  final Color accentColor;
  final bool isLive;
  final double sweepStartAngle;
  final IconData icon;

  const CenteredHubOrb({
    super.key,
    this.ringDiameter = 248,
    this.hubSize = 96,
    this.accentColor = AppColors.signal,
    this.isLive = true,
    this.sweepStartAngle = -math.pi / 4,
    this.icon = Icons.desktop_windows_rounded,
  });

  @override
  Widget build(BuildContext context) {
    final rimColor = isLive ? accentColor : AppColors.borderStrong;
    final iconColor = isLive ? AppColors.pearl : AppColors.textMuted;

    return SizedBox(
      key: const Key('hub_orb_rings'),
      width: ringDiameter,
      height: ringDiameter,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _CompassRadarPainter(
                  accentColor: rimColor,
                  isLive: isLive,
                  sweepStartAngle: sweepStartAngle,
                  hubRadius: hubSize / 2,
                ),
              ),
            ),
          ),
          // Sculpted smoked-glass circular hub disc dead-center.
          Container(
            key: const Key('hub_orb_disc'),
            width: hubSize,
            height: hubSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: AppColors.card,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color.alphaBlend(AppColors.specularTop, AppColors.elevated),
                  AppColors.card,
                ],
              ),
              border: Border.all(
                color: isLive
                    ? rimColor.withAlpha(110)
                    : AppColors.borderStrong,
                width: 1.25,
              ),
              boxShadow: [
                if (isLive)
                  BoxShadow(
                    color: rimColor.withAlpha(42),
                    blurRadius: 32,
                    spreadRadius: 2,
                  ),
                const BoxShadow(
                  color: Color(0x80000000),
                  blurRadius: 24,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: Center(
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    icon,
                    key: const Key('hub_orb_icon'),
                    size: hubSize * 0.4,
                    color: iconColor,
                  ),
                  if (isLive)
                    Positioned(
                      top: hubSize * 0.105,
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: accentColor,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: accentColor.withAlpha(180),
                              blurRadius: 6,
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CompassRadarPainter extends CustomPainter {
  final Color accentColor;
  final bool isLive;
  final double sweepStartAngle;
  final double hubRadius;

  const _CompassRadarPainter({
    required this.accentColor,
    required this.isLive,
    required this.sweepStartAngle,
    required this.hubRadius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerRadius = math.min(size.width, size.height) / 2 - 2;
    final tickOuter = outerRadius * 0.86;
    final innerRing = (hubRadius + tickOuter) / 2 + 4;
    final haloRing = hubRadius + 9;

    // 1. Subtle 45° emerald-teal radar sweep cone.
    if (isLive) {
      final sweepRect = Rect.fromCircle(center: center, radius: tickOuter);
      final sweepPaint = Paint()
        ..shader = SweepGradient(
          startAngle: sweepStartAngle,
          endAngle: sweepStartAngle + math.pi / 3,
          colors: [
            Colors.transparent,
            accentColor.withAlpha(32),
            accentColor.withAlpha(14),
            Colors.transparent,
          ],
          stops: const [0.0, 0.45, 0.82, 1.0],
        ).createShader(sweepRect);
      canvas.drawArc(
        sweepRect,
        sweepStartAngle,
        math.pi / 3,
        true,
        sweepPaint,
      );
    }

    // 2. Concentric hairline circles.
    final outerPaint = Paint()
      ..color = const Color(0x0DFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawCircle(center, outerRadius, outerPaint);
    canvas.drawCircle(center, innerRing, outerPaint);

    // 3. Delicate inner glowing LED halo ring right around the hub disc.
    final haloPaint = Paint()
      ..color = isLive
          ? accentColor.withAlpha(85)
          : const Color(0x18FFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    canvas.drawCircle(center, haloRing, haloPaint);

    // 4. 60 precision radial compass tick marks.
    const tickCount = 60;
    final tickPaint = Paint()
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;

    for (var i = 0; i < tickCount; i++) {
      final angle = (i * 2 * math.pi) / tickCount;
      final isMajor = i % 5 == 0;
      final len = isMajor ? 7.0 : 3.5;
      tickPaint.color = isMajor
          ? (isLive ? accentColor.withAlpha(90) : const Color(0x28FFFFFF))
          : const Color(0x1AFFFFFF);

      final p1 = Offset(
        center.dx + math.cos(angle) * (tickOuter - len),
        center.dy + math.sin(angle) * (tickOuter - len),
      );
      final p2 = Offset(
        center.dx + math.cos(angle) * tickOuter,
        center.dy + math.sin(angle) * tickOuter,
      );
      canvas.drawLine(p1, p2, tickPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _CompassRadarPainter oldDelegate) =>
      oldDelegate.accentColor != accentColor ||
      oldDelegate.isLive != isLive ||
      oldDelegate.sweepStartAngle != sweepStartAngle ||
      oldDelegate.hubRadius != hubRadius;
}
