import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../cubit/background_bridge_cubit.dart';
import '../cubit/background_bridge_state.dart';

/// Optical Glass v5 card configuring the Android Always-On Background Bridge,
/// lock-screen `MediaSession`, hardware volume rocker mapping, and
/// Quick Settings tiles (`node_15709031321377524620`).
class AndroidBridgeCard extends StatelessWidget {
  const AndroidBridgeCard({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<BackgroundBridgeCubit, BackgroundBridgeState>(
      builder: (context, bridgeState) {
        final BackgroundBridgeLoaded loaded;
        switch (bridgeState) {
          case BackgroundBridgeInitial() || BackgroundBridgeLoading():
            return const SizedBox.shrink();
          case BackgroundBridgeError(:final message):
            return LanBeamCard(
              padding: const EdgeInsets.all(AppSpacing.lg),
              borderRadius: AppRadii.xxl,
              child: Text(
                message,
                style: const TextStyle(color: AppColors.danger, fontSize: 13),
              ),
            );
          case final BackgroundBridgeLoaded value:
            loaded = value;
        }

        final settings = loaded.settings;
        final status = loaded.status;

        return LanBeamCard(
          padding: const EdgeInsets.all(AppSpacing.lg),
          borderRadius: AppRadii.xxl,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Background Bridge',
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
                  status.isServiceRunning
                      ? const StatusPill.success(label: 'Bridge Active')
                      : const StatusPill.muted(label: 'Idle'),
                ],
              ),
              const SizedBox(height: AppSpacing.sm + 2),
              _BridgeSwitchRow(
                label: 'Always-On Background Bridge',
                subtitle: 'Keeps TLS, Audio & OTP alive when locked',
                value: settings.keepAliveEnabled,
                onChanged: (_) =>
                    context.read<BackgroundBridgeCubit>().toggleKeepAlive(),
              ),
              const SizedBox(height: AppSpacing.xs + 2),
              _BridgeSwitchRow(
                label: 'Lock-Screen Media Remote',
                subtitle: 'MediaSession controls on lock screen',
                value: settings.lockScreenRemoteEnabled,
                onChanged: (_) => context
                    .read<BackgroundBridgeCubit>()
                    .toggleLockScreenRemote(),
              ),
              const SizedBox(height: AppSpacing.xs + 2),
              _BridgeSwitchRow(
                label: 'Volume Rocker → PC Volume',
                subtitle: 'Step PC volume ±5% with hardware keys',
                value: settings.volumeRockerControlsPc,
                onChanged: (_) =>
                    context.read<BackgroundBridgeCubit>().toggleVolumeRocker(),
              ),
              const SizedBox(height: AppSpacing.sm + 2),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: OutlinedButton.icon(
                        onPressed: () => context
                            .read<BackgroundBridgeCubit>()
                            .requestNotificationPermission(),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: status.notificationPermissionGranted
                              ? AppColors.signalTint
                              : AppColors.elevated,
                          foregroundColor: status.notificationPermissionGranted
                              ? AppColors.signal
                              : AppColors.textPrimary,
                          side: BorderSide(
                            color: status.notificationPermissionGranted
                                ? AppColors.signalBorder
                                : AppColors.borderStrong,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                        ),
                        icon: Icon(
                          status.notificationPermissionGranted
                              ? Icons.check_circle_rounded
                              : Icons.notifications_active_outlined,
                          size: 16,
                        ),
                        label: Text(
                          status.notificationPermissionGranted
                              ? 'Notifications On'
                              : 'Grant Notifs',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: OutlinedButton.icon(
                        onPressed: () => context
                            .read<BackgroundBridgeCubit>()
                            .openBatteryOptimizationSettings(),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: AppColors.elevated,
                          foregroundColor: AppColors.textPrimary,
                          side: const BorderSide(color: AppColors.borderStrong),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                          ),
                        ),
                        icon: const Icon(Icons.battery_saver_rounded, size: 16),
                        label: const Text(
                          'Battery Settings',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              const Text(
                'Android Quick Settings Tiles',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                  color: AppColors.textMuted,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              LayoutBuilder(
                builder: (context, constraints) {
                  const gap = AppSpacing.sm;
                  final tileWidth = (constraints.maxWidth - gap) / 2;
                  final tiles = const [
                    (Icons.play_arrow_rounded, 'PC Play/Pause', AppColors.signal),
                    (
                      Icons.headphones_rounded,
                      'Private Listen',
                      AppColors.signal,
                    ),
                    (
                      Icons.content_paste_rounded,
                      'Beam Clipboard',
                      AppColors.beaconCyan,
                    ),
                    (
                      Icons.wb_sunny_outlined,
                      'Wake PC / Screen',
                      AppColors.pearl,
                    ),
                  ];
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final tile in tiles)
                        SizedBox(
                          width: tileWidth,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 48),
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.sm + 2,
                              vertical: AppSpacing.sm,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.recessed,
                              borderRadius: BorderRadius.circular(AppRadii.md),
                              border: Border.all(color: AppColors.border),
                            ),
                            child: Row(
                              children: [
                                Icon(tile.$1, size: 16, color: tile.$3),
                                const SizedBox(width: AppSpacing.xs + 2),
                                Expanded(
                                  child: Text(
                                    tile.$2,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _BridgeSwitchRow extends StatelessWidget {
  final String label;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _BridgeSwitchRow({
    required this.label,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: AppColors.recessed,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: AppColors.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            activeThumbColor: AppColors.signal,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
