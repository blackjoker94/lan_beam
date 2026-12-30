import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Frosted smoked-glass card with top specular light-catch rim and soft
/// nocturnal ambient shadow matching the LanBeam v5 design system.
class LanBeamCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color color;
  final Color borderColor;
  final double borderRadius;
  final bool showTopSheen;
  final bool showShadow;

  const LanBeamCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.xl),
    this.color = AppColors.glass,
    this.borderColor = AppColors.border,
    this.borderRadius = AppRadii.xxl,
    this.showTopSheen = true,
    this.showShadow = true,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: showShadow
            ? const [
                BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 28,
                  offset: Offset(0, 12),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(borderRadius),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: color,
            gradient: showTopSheen
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color.alphaBlend(AppColors.specularTop, color),
                      color,
                    ],
                    stops: const [0, 0.22],
                  )
                : null,
            borderRadius: BorderRadius.circular(borderRadius),
            border: Border.all(color: borderColor),
          ),
          child: child,
        ),
      ),
    );
  }
}
