import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../domain/entity/beam_item.dart';

/// Recessed history entry card matching LanBeam v5 optical glass design tokens.
class BeamHistoryCard extends StatelessWidget {
  final ClipboardBeamItem item;
  final String localDeviceName;
  final bool isCopied;
  final bool compact;
  final VoidCallback onCopy;
  final VoidCallback? onOpenUrl;
  final VoidCallback? onRebeam;

  const BeamHistoryCard({
    super.key,
    required this.item,
    required this.localDeviceName,
    required this.isCopied,
    required this.onCopy,
    this.compact = false,
    this.onOpenUrl,
    this.onRebeam,
  });

  String _formatRelativeTime(DateTime timestamp) {
    final diff = DateTime.now().difference(timestamp);
    if (diff.inSeconds < 5) return 'Just now';
    if (diff.inSeconds < 60) return '${diff.inSeconds}s ago';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  @override
  Widget build(BuildContext context) {
    final isIncoming = item.direction == BeamDirection.incoming;
    final isUrl = item.kind == BeamItemKind.url;
    final dotColor = isUrl ? AppColors.beaconCyan : AppColors.signal;
    final fromName = isIncoming ? item.peerDeviceName : localDeviceName;
    final toName = isIncoming ? localDeviceName : item.peerDeviceName;
    final actionHeight = compact ? 48.0 : 44.0;

    return Container(
      padding: EdgeInsets.all(compact ? AppSpacing.md : AppSpacing.md + 2),
      decoration: BoxDecoration(
        color: AppColors.recessed,
        borderRadius: BorderRadius.circular(AppRadii.xl),
        border: Border.all(
          color: isIncoming && isUrl ? AppColors.beaconBorder : AppColors.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '$fromName → $toName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              if (isUrl)
                const StatusPill.beacon(
                  label: 'URL',
                  showDot: false,
                  monospace: true,
                  padding: EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                )
              else if (item.isAutoSync)
                const StatusPill.success(
                  label: 'AUTO',
                  showDot: false,
                  monospace: true,
                  padding: EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                )
              else
                const StatusPill.success(
                  label: 'TEXT',
                  showDot: false,
                  monospace: true,
                  padding: EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                _formatRelativeTime(item.timestamp),
                style: AppTextStyles.mono(
                  fontSize: 11,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          SelectableText(
            item.content,
            maxLines: compact ? 2 : 4,
            style: AppTextStyles.mono(
              fontSize: 12.5,
              color: AppColors.textPrimary,
            ),
          ),
          const SizedBox(height: AppSpacing.sm + 2),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              if (isUrl && onOpenUrl != null)
                SizedBox(
                  height: actionHeight,
                  child: OutlinedButton(
                    onPressed: onOpenUrl,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.beaconTint,
                      foregroundColor: AppColors.textPrimary,
                      side: const BorderSide(color: AppColors.beaconBorder),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: const Text(
                      'Open in Browser',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
              if (!isIncoming && onRebeam != null)
                SizedBox(
                  height: actionHeight,
                  child: OutlinedButton(
                    onPressed: onRebeam,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.elevated,
                      foregroundColor: AppColors.textPrimary,
                      side: const BorderSide(color: AppColors.border),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: const Text(
                      'Re-beam',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                ),
              SizedBox(
                height: actionHeight,
                child: OutlinedButton(
                  onPressed: onCopy,
                  style: OutlinedButton.styleFrom(
                    backgroundColor: isCopied
                        ? AppColors.signalTint
                        : AppColors.elevated,
                    foregroundColor: isCopied
                        ? AppColors.signal
                        : AppColors.textPrimary,
                    side: BorderSide(
                      color: isCopied
                          ? AppColors.signalBorder
                          : AppColors.border,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md + 2,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  child: Text(
                    isCopied ? 'Copied' : 'Copy',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
