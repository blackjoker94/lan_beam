import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../domain/entity/auto_backup_models.dart';
import '../cubit/auto_backup_cubit.dart';
import '../cubit/auto_backup_state.dart';

/// Optical Glass v5 Android Auto-Backup Rules card mounted inside the `More` tab.
class AndroidAutoBackupCard extends StatelessWidget {
  const AndroidAutoBackupCard({super.key});

  static const List<String> _defaultFolders = [
    '/storage/emulated/0/DCIM/Camera',
    '/storage/emulated/0/Pictures/Screenshots',
  ];

  @override
  Widget build(BuildContext context) {
    final poolState = context.watch<SessionPoolCubit>().state;
    final activeSession = poolState is SessionPoolLoaded
        ? poolState.activeSession
        : null;

    return BlocBuilder<AutoBackupCubit, AutoBackupState>(
      builder: (context, state) {
        final AutoBackupLoaded loaded;
        switch (state) {
          case AutoBackupInitial() || AutoBackupLoading():
            return const LanBeamCard(
              padding: EdgeInsets.all(AppSpacing.lg),
              borderRadius: AppRadii.xxl,
              child: Center(
                child: CircularProgressIndicator(color: AppColors.signal),
              ),
            );
          case AutoBackupError(:final message):
            return LanBeamCard(
              padding: const EdgeInsets.all(AppSpacing.lg),
              borderRadius: AppRadii.xxl,
              child: Text(
                message,
                style: const TextStyle(color: AppColors.danger, fontSize: 12.5),
              ),
            );
          case final AutoBackupLoaded value:
            loaded = value;
        }

        final isBusy =
            loaded.status.kind == AutoBackupStatusKind.scanning ||
            loaded.status.kind == AutoBackupStatusKind.syncing;

        return LanBeamCard(
          padding: const EdgeInsets.all(AppSpacing.lg),
          borderRadius: AppRadii.xxl,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Auto-Backup Rules',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  StatusPill.muted(
                    label: '${loaded.rules.where((r) => r.enabled).length} ON',
                    showDot: false,
                    monospace: true,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                loaded.status.message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textMuted,
                ),
              ),
              if (loaded.actionError != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  loaded.actionError!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.danger,
                  ),
                ),
              ] else if (loaded.actionMessage != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  loaded.actionMessage!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.signal,
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              if (loaded.rules.isEmpty)
                SizedBox(
                  height: 48,
                  child: FilledButton(
                    onPressed: activeSession == null
                        ? null
                        : () => context.read<AutoBackupCubit>().saveRule(
                            AutoBackupRule(
                              id: 'dcim-screenshots-${activeSession.device.deviceId}',
                              label: 'DCIM/Screenshots',
                              localFolders: _defaultFolders,
                              targetDeviceId: activeSession.device.deviceId,
                              targetDeviceName: activeSession.device.deviceName,
                            ),
                          ),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.pearl,
                      foregroundColor: AppColors.textOnPearl,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: Text(
                      activeSession == null
                          ? 'Pair a PC to Enable Auto-Backup'
                          : 'Enable DCIM & Screenshots Backup',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                )
              else
                for (final rule in loaded.rules) ...[
                  Container(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: AppColors.recessed,
                      borderRadius: BorderRadius.circular(AppRadii.lg),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${rule.label} → ${rule.targetDeviceName}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                  Text(
                                    'Backed up: ${rule.backedUpCount} · Skipped: ${rule.skippedCount}',
                                    style: AppTextStyles.mono(
                                      fontSize: 11,
                                      color: AppColors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: rule.enabled,
                              activeThumbColor: AppColors.signal,
                              onChanged: (v) => context
                                  .read<AutoBackupCubit>()
                                  .toggleRule(rule.id, v),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            SizedBox(
                              height: 48,
                              child: TextButton(
                                onPressed: () => context
                                    .read<AutoBackupCubit>()
                                    .removeRule(rule.id),
                                child: const Text(
                                  'Remove',
                                  style: TextStyle(color: AppColors.danger),
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            SizedBox(
                              height: 48,
                              child: FilledButton(
                                onPressed: isBusy || !rule.enabled
                                    ? null
                                    : () => context
                                          .read<AutoBackupCubit>()
                                          .runBackupNow(rule.id),
                                style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.pearl,
                                  foregroundColor: AppColors.textOnPearl,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppRadii.md,
                                    ),
                                  ),
                                ),
                                child: const Text(
                                  'Backup Now',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
            ],
          ),
        );
      },
    );
  }
}
