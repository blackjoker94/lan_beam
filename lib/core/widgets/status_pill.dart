import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Compact frosted telemetry pill supporting live LED dots or custom leading
/// widgets (e.g. `SignalBarsIcon`).
class StatusPill extends StatelessWidget {
  final String label;
  final Color color;
  final Color? backgroundColor;
  final Color? borderColor;
  final bool showDot;
  final bool monospace;
  final Widget? leading;
  final EdgeInsetsGeometry padding;

  const StatusPill({
    super.key,
    required this.label,
    required this.color,
    this.backgroundColor,
    this.borderColor,
    this.showDot = true,
    this.monospace = false,
    this.leading,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  });

  const StatusPill.success({
    super.key,
    required this.label,
    this.showDot = true,
    this.monospace = false,
    this.leading,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  }) : color = AppColors.signal,
       backgroundColor = AppColors.signalTint,
       borderColor = AppColors.signalBorder;

  const StatusPill.beacon({
    super.key,
    required this.label,
    this.showDot = true,
    this.monospace = false,
    this.leading,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  }) : color = AppColors.beaconCyan,
       backgroundColor = AppColors.beaconTint,
       borderColor = AppColors.beaconBorder;

  const StatusPill.warning({
    super.key,
    required this.label,
    this.showDot = true,
    this.monospace = false,
    this.leading,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  }) : color = AppColors.warning,
       backgroundColor = AppColors.warningTint,
       borderColor = const Color(0x57FBBF24);

  const StatusPill.danger({
    super.key,
    required this.label,
    this.showDot = true,
    this.monospace = false,
    this.leading,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  }) : color = AppColors.danger,
       backgroundColor = AppColors.dangerTint,
       borderColor = const Color(0x57F87171);

  const StatusPill.muted({
    super.key,
    required this.label,
    this.showDot = true,
    this.monospace = false,
    this.leading,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  }) : color = AppColors.textMuted,
       backgroundColor = AppColors.elevated,
       borderColor = AppColors.border;

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ?? color.withAlpha(28);
    final border = borderColor ?? color.withAlpha(64);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadii.pill),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: 6),
          ] else if (showDot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: monospace
                  ? AppTextStyles.mono(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: color,
                    )
                  : TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: color,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
