import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/byte_formatter.dart';
import '../../domain/entity/transfer_item.dart';

/// Frosted transfer pipeline card matching LanBeam v5 optical glass design.
class TransferItemCard extends StatelessWidget {
  final TransferItem item;
  final bool compact;
  final VoidCallback onCancel;
  final VoidCallback? onResume;
  final VoidCallback? onOpen;
  final VoidCallback? onShowInFolder;

  const TransferItemCard({
    super.key,
    required this.item,
    required this.onCancel,
    this.onResume,
    this.compact = false,
    this.onOpen,
    this.onShowInFolder,
  });

  @override
  Widget build(BuildContext context) {
    final actionHeight = compact ? 48.0 : 44.0;
    final isOutgoing = item.direction == TransferDirection.outgoing;
    final isCompleted = item.status == TransferStatus.completed;
    final isPaused = item.status == TransferStatus.paused;
    final isFailed = item.status == TransferStatus.failed;
    final isCancelled = item.status == TransferStatus.cancelled;
    final isActive = item.isActive;
    final hasRelativePath =
        item.relativePath != null && item.relativePath!.isNotEmpty;

    final accentColor = isFailed
        ? AppColors.danger
        : isPaused
        ? const Color(0xFFF59E0B)
        : isCancelled
        ? AppColors.textMuted
        : AppColors.signal;

    final borderColor = isActive
        ? AppColors.signalBorder
        : isPaused
        ? const Color(0x66F59E0B)
        : isFailed
        ? const Color(0x57F87171)
        : AppColors.border;

    final percent = (item.progress * 100).round();
    final speedLabel = item.speedBps > 0
        ? ByteFormatter.formatSpeed(item.speedBps)
        : '';
    final etaLabel = ByteFormatter.formatEta(item.etaSeconds);
    final dirLabel = isOutgoing
        ? 'To ${item.peerDeviceName}'
        : 'From ${item.peerDeviceName}';

    final subtitleParts = <String>[
      if (isActive || isPaused)
        '${ByteFormatter.formatBytes(item.bytesTransferred)} / ${ByteFormatter.formatBytes(item.sizeBytes)}'
      else
        ByteFormatter.formatBytes(item.sizeBytes),
      dirLabel,
      if (isActive && item.status == TransferStatus.awaitingAccept)
        'Waiting for accept…'
      else if (isActive && speedLabel.isNotEmpty)
        speedLabel,
      if (isActive && etaLabel.isNotEmpty) etaLabel,
      if (isPaused) 'Paused${item.resumable ? ' · Resumable' : ''}',
      if (isCompleted && item.sha256Hex != null) 'Verified SHA-256',
      if (isCancelled) 'Cancelled',
      if (isFailed) (item.errorMessage ?? 'Failed'),
    ];

    return Container(
      padding: EdgeInsets.all(compact ? AppSpacing.md : AppSpacing.lg),
      decoration: BoxDecoration(
        color: AppColors.recessed,
        borderRadius: BorderRadius.circular(AppRadii.xl),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (!compact) ...[
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: isCompleted
                        ? AppColors.signalTint
                        : isFailed
                        ? AppColors.dangerTint
                        : AppColors.elevated,
                    borderRadius: BorderRadius.circular(AppRadii.md),
                    border: Border.all(
                      color: isCompleted
                          ? AppColors.signalBorder
                          : AppColors.border,
                    ),
                  ),
                  child: Icon(
                    item.isApk
                        ? Icons.android_rounded
                        : isOutgoing
                        ? Icons.upload_rounded
                        : Icons.download_rounded,
                    size: 18,
                    color: accentColor,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (hasRelativePath) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        margin: const EdgeInsets.only(bottom: 3),
                        decoration: BoxDecoration(
                          color: AppColors.elevated,
                          borderRadius: BorderRadius.circular(AppRadii.sm),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Text(
                          item.relativePath!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.mono(
                            fontSize: 10,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                    Text(
                      subtitleParts.join(' · '),
                      maxLines: isFailed ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.mono(
                        fontSize: 11.5,
                        color: isFailed ? AppColors.danger : AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              if (isActive)
                Text(
                  '$percent%',
                  style: AppTextStyles.mono(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.signal,
                  ),
                )
              else if (isPaused)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0x26F59E0B),
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                    border: Border.all(color: const Color(0x66F59E0B)),
                  ),
                  child: Text(
                    'Paused $percent%',
                    style: AppTextStyles.mono(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFFF59E0B),
                    ),
                  ),
                )
              else if (isCompleted)
                const Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: AppColors.signal,
                ),
            ],
          ),
          if (isActive) ...[
            const SizedBox(height: AppSpacing.sm + 2),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.pill),
              child: LinearProgressIndicator(
                minHeight: 6,
                value: item.status == TransferStatus.awaitingAccept
                    ? null
                    : item.progress,
                backgroundColor: AppColors.elevated,
                valueColor: const AlwaysStoppedAnimation<Color>(
                  AppColors.signal,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                height: actionHeight,
                child: TextButton(
                  onPressed: onCancel,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.danger,
                  ),
                  child: const Text('Cancel'),
                ),
              ),
            ),
          ] else if (isPaused) ...[
            const SizedBox(height: AppSpacing.sm + 2),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.pill),
              child: LinearProgressIndicator(
                minHeight: 6,
                value: item.progress,
                backgroundColor: AppColors.elevated,
                valueColor: const AlwaysStoppedAnimation<Color>(
                  Color(0xFFF59E0B),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                if (item.resumable && onResume != null)
                  SizedBox(
                    height: actionHeight,
                    child: FilledButton.icon(
                      onPressed: onResume,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.pearl,
                        foregroundColor: AppColors.textOnPearl,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                        ),
                      ),
                      icon: const Icon(Icons.play_arrow_rounded, size: 17),
                      label: const Text('Resume'),
                    ),
                  ),
                SizedBox(
                  height: actionHeight,
                  child: TextButton(
                    onPressed: onCancel,
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.danger,
                    ),
                    child: const Text('Cancel'),
                  ),
                ),
              ],
            ),
          ] else if (isCompleted && item.savedPath != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                if (onShowInFolder != null)
                  SizedBox(
                    height: actionHeight,
                    child: OutlinedButton(
                      onPressed: onShowInFolder,
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.elevated,
                        foregroundColor: AppColors.textPrimary,
                        side: const BorderSide(color: AppColors.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                        ),
                      ),
                      child: const Text('Show in Folder'),
                    ),
                  ),
                if (onOpen != null)
                  SizedBox(
                    height: actionHeight,
                    child: item.isApk
                        ? FilledButton.icon(
                            onPressed: onOpen,
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.pearl,
                              foregroundColor: AppColors.textOnPearl,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppRadii.md,
                                ),
                              ),
                            ),
                            icon: const Icon(Icons.install_mobile_rounded, size: 16),
                            label: const Text('Install APK'),
                          )
                        : OutlinedButton(
                            onPressed: onOpen,
                            style: OutlinedButton.styleFrom(
                              backgroundColor: AppColors.elevated,
                              foregroundColor: AppColors.textPrimary,
                              side: const BorderSide(color: AppColors.border),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppRadii.md,
                                ),
                              ),
                            ),
                            child: const Text('Open'),
                          ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
