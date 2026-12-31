import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/platform/audio_endpoint_classifier.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../bridge/presentation/widgets/android_bridge_card.dart';
import '../../../browser/presentation/widgets/android_stream_browser_card.dart';
import '../../../capture/presentation/widgets/android_capture_card.dart';
import '../../../continuity/presentation/widgets/android_continuity_card.dart';
import '../../../mesh/presentation/widgets/android_auto_backup_card.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../domain/entity/hud_models.dart';
import '../cubit/hud_cubit.dart';
import '../cubit/hud_state.dart';
import 'hud_telemetry_gauge.dart';

/// Android Mobile Companion — Phase 6 `More` Tab (PC HUD, Audio Output Switcher
/// & Wake-on-LAN).
class AndroidHudView extends StatefulWidget {
  const AndroidHudView({super.key});

  @override
  State<AndroidHudView> createState() => _AndroidHudViewState();
}

class _AndroidHudViewState extends State<AndroidHudView> {
  String? _lastRefreshedTargetId;
  bool _lastRefreshedOnline = false;

  @override
  void initState() {
    super.initState();
    final poolState = context.read<SessionPoolCubit>().state;
    if (poolState is SessionPoolLoaded) {
      final active = poolState.activeSession;
      _lastRefreshedTargetId = active?.device.deviceId;
      _lastRefreshedOnline = active?.isOnline ?? false;
      if (active != null && active.isOnline) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          context.read<HudCubit>().refreshTarget(active.device.deviceId);
        });
      }
    }
  }

  void _onPoolChanged(SessionPoolState state) {
    if (state is! SessionPoolLoaded) return;
    final active = state.activeSession;
    final targetId = active?.device.deviceId;
    final isOnline = active?.isOnline ?? false;
    if (targetId == null) {
      _lastRefreshedTargetId = null;
      _lastRefreshedOnline = false;
      return;
    }
    final changedTarget = targetId != _lastRefreshedTargetId;
    final cameOnline = isOnline && !_lastRefreshedOnline;
    if (!changedTarget && !cameOnline) return;
    _lastRefreshedTargetId = targetId;
    _lastRefreshedOnline = isOnline;
    if (!isOnline) return;
    context.read<HudCubit>().refreshTarget(targetId);
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<SessionPoolCubit, SessionPoolState>(
      listener: (context, state) => _onPoolChanged(state),
      child: BlocSelector<SessionPoolCubit, SessionPoolState,
        ({List<PeerSessionState> sessions, PeerSessionState? active})>(
      selector: (state) => state is SessionPoolLoaded
          ? (sessions: state.sessions, active: state.activeSession)
          : (sessions: const [], active: null),
      builder: (context, pool) {
        final active = pool.active;

        final offlineWolPeers = pool.sessions
            .where((s) => !s.isOnline && (s.device.macAddress?.isNotEmpty ?? false))
            .toList(growable: false);

        return BlocBuilder<HudCubit, HudState>(
          builder: (context, hudState) {
            final HudLoaded loaded;
            switch (hudState) {
              case HudInitial() || HudLoading():
                return const Center(
                  child: CircularProgressIndicator(color: AppColors.signal),
                );
              case HudError(:final message):
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xxl),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 32,
                          color: AppColors.danger,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: AppColors.textMuted),
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        SizedBox(
                          height: 48,
                          child: FilledButton(
                            onPressed: () =>
                                context.read<HudCubit>().initialize(),
                            style: FilledButton.styleFrom(
                              backgroundColor: AppColors.pearl,
                              foregroundColor: AppColors.textOnPearl,
                            ),
                            child: const Text('Retry'),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              case final HudLoaded value:
                loaded = value;
            }

            final targetId = active?.device.deviceId;
            final targetName = active?.device.deviceName ?? 'No PC';
            final telemetry = loaded.telemetryFor(targetId);
            final outputs = loaded.audioOutputsFor(targetId);

            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xs,
                AppSpacing.lg,
                AppSpacing.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: StatusPill(
                          label: active != null
                              ? '${targetName.toUpperCase()} · ${active.isOnline ? 'HUD LIVE' : 'OFFLINE'}'
                              : 'NO PC PAIRED',
                          color: active?.isOnline == true
                              ? AppColors.signal
                              : AppColors.textMuted,
                          backgroundColor: active?.isOnline == true
                              ? AppColors.signalTint
                              : AppColors.elevated,
                          borderColor: active?.isOnline == true
                              ? AppColors.signalBorder
                              : AppColors.border,
                          monospace: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md,
                            vertical: AppSpacing.sm,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: IconButton(
                          onPressed: active?.isOnline == true
                              ? () => context.read<HudCubit>().refreshTarget(
                                  targetId!,
                                )
                              : null,
                          tooltip: 'Refresh PC HUD',
                          style: IconButton.styleFrom(
                            backgroundColor: AppColors.glass,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadii.pill),
                              side: const BorderSide(color: AppColors.border),
                            ),
                          ),
                          icon: const Icon(
                            Icons.refresh_rounded,
                            size: 20,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // PC Telemetry HUD Card
                  LanBeamCard(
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
                                'PC Telemetry HUD',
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
                            Text(
                              'Uptime ${telemetry.formattedUptime}',
                              style: AppTextStyles.mono(
                                fontSize: 11.5,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: [
                            Expanded(
                              child: HudTelemetryGauge(
                                fraction: telemetry.cpuPercent / 100.0,
                                valueLabel: '${telemetry.cpuPercent}%',
                                caption: 'CPU',
                                color: AppColors.signal,
                                size: 68,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: HudTelemetryGauge(
                                fraction: telemetry.ramUsedFraction,
                                valueLabel: telemetry.ramTotalMb > 0
                                    ? telemetry.formattedRamUsedGb
                                    : '—',
                                caption: 'RAM',
                                color: AppColors.beaconCyan,
                                size: 68,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: HudTelemetryGauge(
                                fraction: telemetry.diskFreeFraction,
                                valueLabel: telemetry.diskTotalGb > 0
                                    ? '${telemetry.diskFreeGb}G'
                                    : '—',
                                caption: 'Disk Free',
                                color: AppColors.signalTeal,
                                size: 68,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Audio Output Switcher Card
                  LanBeamCard(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    borderRadius: AppRadii.xxl,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Audio Output Switcher',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm + 2),
                        if (outputs.isEmpty)
                          const Text(
                            'Connect to a paired PC to switch its audio outputs.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textMuted,
                            ),
                          )
                        else
                          for (final device in outputs) ...[
                            _MobileAudioTile(
                              device: device,
                              isBusy: loaded.busyAudioEndpointId == device.id,
                              enabled: active?.isOnline == true,
                              onTap: () => context
                                  .read<HudCubit>()
                                  .switchAudioOutput(
                                    targetDeviceId: targetId!,
                                    endpointId: device.id,
                                    endpointName: device.name,
                                  ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Wake-on-LAN Card
                  LanBeamCard(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    borderRadius: AppRadii.xxl,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                'Wake-on-LAN',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                            ),
                            SizedBox(width: AppSpacing.sm),
                            StatusPill.muted(
                              label: 'UDP :9',
                              showDot: false,
                              monospace: true,
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm + 2),
                        if (offlineWolPeers.isEmpty)
                          const Text(
                            'Offline paired PCs with a saved MAC address appear here for 1-tap wake.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: AppColors.textMuted,
                            ),
                          )
                        else
                          for (final session in offlineWolPeers) ...[
                            Container(
                              padding: const EdgeInsets.all(AppSpacing.md),
                              decoration: BoxDecoration(
                                color: AppColors.recessed,
                                borderRadius: BorderRadius.circular(
                                  AppRadii.lg,
                                ),
                                border: Border.all(color: AppColors.border),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          session.device.deviceName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          session.device.macAddress!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTextStyles.mono(
                                            fontSize: 11.5,
                                            color: AppColors.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                  SizedBox(
                                    height: 48,
                                    child: FilledButton(
                                      onPressed:
                                          loaded.wakingDeviceId ==
                                              session.device.deviceId
                                          ? null
                                          : () => context
                                                .read<HudCubit>()
                                                .wakeDevice(
                                                  deviceId:
                                                      session.device.deviceId,
                                                  deviceName:
                                                      session.device.deviceName,
                                                  macAddress:
                                                      session.device.macAddress!,
                                                  lastKnownHost: session
                                                      .device
                                                      .lastKnownHost,
                                                ),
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
                                        'Wake PC',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  const AndroidBridgeCard(),
                  const SizedBox(height: AppSpacing.md),
                  const AndroidContinuityCard(),
                  const SizedBox(height: AppSpacing.md),
                  const AndroidAutoBackupCard(),
                  const SizedBox(height: AppSpacing.md),
                  const AndroidStreamBrowserCard(),
                  const SizedBox(height: AppSpacing.md),
                  const AndroidCaptureCard(),
                ],
              ),
            );
          },
        );
      },
    ),
    );
  }
}

class _MobileAudioTile extends StatelessWidget {
  final AudioOutputDevice device;
  final bool isBusy;
  final bool enabled;
  final VoidCallback onTap;

  const _MobileAudioTile({
    required this.device,
    required this.isBusy,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final split = splitAudioEndpointName(device.name);
    final active = device.isDefault;

    return Material(
      color: active ? const Color(0x2834D399) : AppColors.recessed,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        onTap: enabled && !isBusy ? onTap : null,
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: active ? AppColors.signalBorder : AppColors.border,
            ),
          ),
          child: Row(
            children: [
              Icon(
                switch (device.category) {
                  AudioEndpointCategory.speakers => Icons.speaker_rounded,
                  AudioEndpointCategory.headphones => Icons.headphones_rounded,
                  AudioEndpointCategory.hdmiTv => Icons.tv_rounded,
                  AudioEndpointCategory.bluetooth =>
                    Icons.bluetooth_audio_rounded,
                  AudioEndpointCategory.usb => Icons.usb_rounded,
                  AudioEndpointCategory.other => Icons.volume_up_rounded,
                },
                size: 20,
                color: active ? AppColors.signal : AppColors.textMuted,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      split.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    if (split.subtitle.isNotEmpty)
                      Text(
                        split.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
              if (isBusy)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.signal,
                  ),
                )
              else if (active)
                const Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: AppColors.signal,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
