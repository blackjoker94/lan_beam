import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../bridge/presentation/cubit/background_bridge_cubit.dart';
import '../../../input/domain/entity/trackpad_input_models.dart';
import '../../../input/presentation/cubit/input_cubit.dart';
import '../../../input/presentation/widgets/android_trackpad_view.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../domain/entity/media_command.dart';
import '../../domain/entity/media_remote_state.dart';
import '../../domain/entity/power_timer_state.dart';
import '../cubit/remote_cubit.dart';
import '../cubit/remote_state.dart';
import 'remote_dialogs.dart';

/// Android Mobile Companion — Phase 4 Universal Media & Sleep/Shutdown Remote.
///
/// Mirrors the Stitch `AndroidMediaRemoteV5` layout with `>= 48dp` touch
/// targets, an explicit target PC safety pill, sculptural pearl-white Play/Pause
/// orb, 4 seek keycaps, Master Volume slider, and synced Sleep/Shutdown timer.
class AndroidRemoteView extends StatefulWidget {
  const AndroidRemoteView({super.key});

  @override
  State<AndroidRemoteView> createState() => _AndroidRemoteViewState();
}

class _AndroidRemoteViewState extends State<AndroidRemoteView> {
  static const List<int> _presetMinutes = [15, 30, 60, 90];

  String? _lastRequestedTargetId;
  bool _lastRequestedOnline = false;
  double? _draggingVolume;
  int _remoteSubTab = 0; // 0 = Media & Power, 1 = Trackpad

  void _ensureStateRequested(String? targetId, bool isOnline) {
    if (targetId == null) {
      _lastRequestedTargetId = null;
      _lastRequestedOnline = false;
      return;
    }
    final changedTarget = targetId != _lastRequestedTargetId;
    final cameOnline = isOnline && !_lastRequestedOnline;
    if (!changedTarget && !cameOnline) return;
    _lastRequestedTargetId = targetId;
    _lastRequestedOnline = isOnline;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<RemoteCubit>().requestState(targetId);
    });
  }

  Future<void> _openTargetPicker(
    BuildContext context,
    List<PeerSessionState> sessions,
    String? activeId,
  ) async {
    final selectedId = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppRadii.plate),
        ),
        side: BorderSide(color: AppColors.borderStrong),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.borderStrong,
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              const Text(
                'Select PC to Control',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final session in sessions) ...[
                Material(
                  color: session.device.deviceId == activeId
                      ? AppColors.signalTint
                      : AppColors.elevated,
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                    onTap: () => Navigator.of(sheetContext)
                        .pop(session.device.deviceId),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 56),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(AppRadii.lg),
                        border: Border.all(
                          color: session.device.deviceId == activeId
                              ? AppColors.signalBorder
                              : AppColors.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: session.isOnline
                                  ? AppColors.signal
                                  : AppColors.textMuted,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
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
                                  session.isOnline
                                      ? 'Online · ${session.latencyMs ?? 1} ms'
                                      : 'Offline',
                                  style: AppTextStyles.mono(
                                    fontSize: 11.5,
                                    color: AppColors.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (session.device.deviceId == activeId)
                            const Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: AppColors.signal,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
            ],
          ),
        ),
      ),
    );
    if (selectedId != null && context.mounted) {
      context.read<SessionPoolCubit>().selectActiveTarget(selectedId);
      setState(() => _draggingVolume = null);
      context.read<RemoteCubit>().requestState(selectedId);
    }
  }

  Future<void> _onSchedulePressed(
    BuildContext context, {
    required String targetDeviceId,
    required String targetDeviceName,
    required PowerMode mode,
    required int minutes,
  }) async {
    if (mode == PowerMode.shutdown) {
      final confirmed = await showConfirmShutdownDialog(
        context,
        targetDeviceName: targetDeviceName,
        minutes: minutes,
      );
      if (!confirmed || !context.mounted) return;
    }
    await context.read<RemoteCubit>().schedulePower(
      targetDeviceId: targetDeviceId,
      targetDeviceName: targetDeviceName,
      modeOverride: mode,
      minutesOverride: minutes,
    );
  }

  Future<void> _onCustomMinutesPressed(
    BuildContext context,
    int currentMinutes,
  ) async {
    final chosen = await showCustomMinutesDialog(
      context,
      initialMinutes: currentMinutes,
    );
    if (chosen != null && context.mounted) {
      context.read<RemoteCubit>().selectDurationMinutes(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final modeSwitcher = Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xs,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: AppColors.recessed,
          borderRadius: BorderRadius.circular(AppRadii.pill),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            Expanded(
              child: _RemoteModePill(
                label: 'Media & Power',
                active: _remoteSubTab == 0,
                onTap: () => setState(() => _remoteSubTab = 0),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: _RemoteModePill(
                label: 'Trackpad',
                active: _remoteSubTab == 1,
                onTap: () => setState(() => _remoteSubTab = 1),
              ),
            ),
          ],
        ),
      ),
    );

    if (_remoteSubTab == 1) {
      return Column(
        children: [
          modeSwitcher,
          const Expanded(child: AndroidTrackpadView()),
        ],
      );
    }

    return Column(
      children: [
        modeSwitcher,
        Expanded(
          child: BlocSelector<SessionPoolCubit, SessionPoolState,
        ({List<PeerSessionState> sessions, PeerSessionState? active})>(
      selector: (state) => state is SessionPoolLoaded
          ? (sessions: state.sessions, active: state.activeSession)
          : (sessions: const [], active: null),
      builder: (context, pool) {
        final active = pool.active;
        _ensureStateRequested(
          active?.device.deviceId,
          active?.isOnline ?? false,
        );

        if (active == null) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(AppSpacing.xxl),
              child: LanBeamCard(
                padding: EdgeInsets.all(AppSpacing.xxl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.settings_remote_rounded,
                      size: 36,
                      color: AppColors.textMuted,
                    ),
                    SizedBox(height: AppSpacing.md),
                    Text(
                      'No PC Paired Yet',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    SizedBox(height: AppSpacing.xs + 2),
                    Text(
                      'Pair a Windows PC from the Signal tab to control media playback, master volume, and sleep timers.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppColors.textMuted,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        final targetId = active.device.deviceId;
        final targetName = active.device.deviceName;
        final latencyLabel = active.isOnline
            ? '${active.latencyMs ?? 1} ms'
            : 'Offline';

        return BlocBuilder<RemoteCubit, RemoteState>(
          builder: (context, remoteState) {
            if (remoteState is RemoteInitial || remoteState is RemoteLoading) {
              return const Center(
                child: CircularProgressIndicator(color: AppColors.signal),
              );
            }
            if (remoteState is RemoteError) {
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
                        remoteState.message,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.textMuted),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      SizedBox(
                        height: 48,
                        child: FilledButton(
                          onPressed: () =>
                              context.read<RemoteCubit>().initialize(),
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
            }

            final loaded = remoteState as RemoteLoaded;
            final media = loaded.mediaFor(targetId);
            final power = loaded.powerFor(targetId);
            final displayedVolume =
                (_draggingVolume ?? media.volumePercent.toDouble()).clamp(
                  0.0,
                  100.0,
                );
            final controlsEnabled = active.isOnline;
            final canWakeScreen =
                active.isOnline || (active.device.macAddress?.isNotEmpty ?? false);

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
                  // Top PC Safety Pill (tappable to switch PC)
                  Center(
                    child: Material(
                      color: active.isOnline
                          ? AppColors.signalTint
                          : AppColors.elevated,
                      borderRadius: BorderRadius.circular(AppRadii.pill),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                        onTap: () =>
                            _openTargetPicker(context, pool.sessions, targetId),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.md + 2,
                            vertical: AppSpacing.sm,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                            border: Border.all(
                              color: active.isOnline
                                  ? AppColors.signalBorder
                                  : AppColors.borderStrong,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: active.isOnline
                                      ? AppColors.signal
                                      : AppColors.textMuted,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              Flexible(
                                child: Text(
                                  'CONTROLLING: ${targetName.toUpperCase()} · $latencyLabel',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.mono(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ),
                              if (pool.sessions.length > 1) ...[
                                const SizedBox(width: 4),
                                const Icon(
                                  Icons.expand_more_rounded,
                                  size: 16,
                                  color: AppColors.textMuted,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Active Player Detection Card
                  _ActivePlayerCard(media: media),
                  const SizedBox(height: AppSpacing.md),

                  // Sculptural Media Transport Deck
                  _TransportDeckCard(
                    enabled: controlsEnabled,
                    onAction: (action) =>
                        context.read<RemoteCubit>().sendMediaAction(
                          targetDeviceId: targetId,
                          action: action,
                        ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Tactile Display Wake Bar (v2.2)
                  _DisplayWakeBar(
                    wakeEnabled: canWakeScreen,
                    screenOffEnabled: controlsEnabled,
                    onWakeScreen: () => context
                        .read<BackgroundBridgeCubit>()
                        .wakePcScreenWithVibrate(targetId),
                    onScreenOff: () => context
                        .read<InputCubit>()
                        .triggerHotkey(
                          targetDeviceId: targetId,
                          hotkey: InputMovieHotkey.screenOff,
                        ),
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Master Volume Card
                  _MasterVolumeCard(
                    enabled: controlsEnabled,
                    volumePercent: displayedVolume,
                    isMuted: media.isMuted,
                    onToggleMute: () =>
                        context.read<RemoteCubit>().sendMediaAction(
                          targetDeviceId: targetId,
                          action: MediaAction.muteToggle,
                        ),
                    onChanged: (value) =>
                        setState(() => _draggingVolume = value),
                    onChangeEnd: (value) {
                      setState(() => _draggingVolume = null);
                      context.read<RemoteCubit>().sendMediaAction(
                        targetDeviceId: targetId,
                        action: MediaAction.volumeSet,
                        volumePercent: value.round(),
                      );
                    },
                  ),
                  const SizedBox(height: AppSpacing.md),

                  // Sleep & Shutdown Timer Card
                  LanBeamCard(
                    padding: const EdgeInsets.all(AppSpacing.md + 2),
                    borderRadius: AppRadii.xxl,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: _PowerModeButton(
                                label: 'Sleep',
                                selected:
                                    loaded.selectedPowerMode == PowerMode.sleep,
                                isDestructive: false,
                                onTap: () => context
                                    .read<RemoteCubit>()
                                    .selectPowerMode(PowerMode.sleep),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: _PowerModeButton(
                                label: 'Shutdown',
                                selected:
                                    loaded.selectedPowerMode ==
                                    PowerMode.shutdown,
                                isDestructive: true,
                                onTap: () => context
                                    .read<RemoteCubit>()
                                    .selectPowerMode(PowerMode.shutdown),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm + 2),
                        Row(
                          children: [
                            for (final minutes in _presetMinutes) ...[
                              Expanded(
                                child: _PresetMinutesButton(
                                  label: '${minutes}m',
                                  selected:
                                      loaded.selectedDurationMinutes == minutes,
                                  onTap: () => context
                                      .read<RemoteCubit>()
                                      .selectDurationMinutes(minutes),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.xs + 2),
                            ],
                            Expanded(
                              child: _PresetMinutesButton(
                                label:
                                    _presetMinutes.contains(
                                      loaded.selectedDurationMinutes,
                                    )
                                    ? 'Custom'
                                    : '${loaded.selectedDurationMinutes}m',
                                selected: !_presetMinutes.contains(
                                  loaded.selectedDurationMinutes,
                                ),
                                onTap: () => _onCustomMinutesPressed(
                                  context,
                                  loaded.selectedDurationMinutes,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm + 2),
                        SizedBox(
                          height: 48,
                          child: FilledButton.icon(
                            onPressed: controlsEnabled
                                ? () => _onSchedulePressed(
                                    context,
                                    targetDeviceId: targetId,
                                    targetDeviceName: targetName,
                                    mode: loaded.selectedPowerMode,
                                    minutes: loaded.selectedDurationMinutes,
                                  )
                                : null,
                            style: FilledButton.styleFrom(
                              backgroundColor:
                                  loaded.selectedPowerMode == PowerMode.shutdown
                                  ? AppColors.dangerTint
                                  : AppColors.pearl,
                              foregroundColor:
                                  loaded.selectedPowerMode == PowerMode.shutdown
                                  ? AppColors.danger
                                  : AppColors.textOnPearl,
                              side:
                                  loaded.selectedPowerMode == PowerMode.shutdown
                                  ? const BorderSide(color: Color(0x57F87171))
                                  : null,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppRadii.lg,
                                ),
                              ),
                            ),
                            icon: Icon(
                              loaded.selectedPowerMode == PowerMode.shutdown
                                  ? Icons.power_settings_new_rounded
                                  : Icons.bedtime_rounded,
                              size: 18,
                            ),
                            label: Text(
                              loaded.selectedPowerMode == PowerMode.shutdown
                                  ? 'Schedule Shutdown on $targetName'
                                  : 'Schedule Sleep on $targetName',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                        ),
                        if (power.active) ...[
                          const SizedBox(height: AppSpacing.sm + 2),
                          _ActiveCountdownBanner(
                            targetName: targetName,
                            power: power,
                            onCancel: () => context
                                .read<RemoteCubit>()
                                .cancelPower(targetDeviceId: targetId),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    ),
        ),
      ],
    );
  }
}

class _RemoteModePill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _RemoteModePill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? AppColors.elevated : Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadii.pill),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.pill),
        onTap: onTap,
        child: Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.pill),
            border: active ? Border.all(color: AppColors.borderStrong) : null,
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? AppColors.textPrimary : AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _ActivePlayerCard extends StatelessWidget {
  final RemoteMediaSnapshot media;

  const _ActivePlayerCard({required this.media});

  @override
  Widget build(BuildContext context) {
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.md + 2),
      borderRadius: AppRadii.xl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              StatusPill.success(
                label: media.activePlayerName,
                showDot: false,
                monospace: true,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              ),
              const SizedBox(width: AppSpacing.sm),
              const Expanded(
                child: Text(
                  '3-Tier Universal Engine',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            media.activePlayerTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
              letterSpacing: -0.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _TransportDeckCard extends StatelessWidget {
  final bool enabled;
  final ValueChanged<MediaAction> onAction;

  const _TransportDeckCard({required this.enabled, required this.onAction});

  @override
  Widget build(BuildContext context) {
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.lg),
      borderRadius: AppRadii.xxl,
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 48,
                height: 48,
                child: IconButton(
                  onPressed: enabled ? () => onAction(MediaAction.prev) : null,
                  tooltip: 'Previous track',
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.elevated,
                    foregroundColor: AppColors.textPrimary,
                    shape: const CircleBorder(
                      side: BorderSide(color: AppColors.borderStrong),
                    ),
                  ),
                  icon: const Icon(Icons.skip_previous_rounded, size: 22),
                ),
              ),
              const SizedBox(width: AppSpacing.xxl),
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: enabled
                      ? const [
                          BoxShadow(
                            color: AppColors.pearlGlow,
                            blurRadius: 28,
                            offset: Offset(0, 6),
                          ),
                        ]
                      : null,
                ),
                child: IconButton(
                  onPressed: enabled
                      ? () => onAction(MediaAction.playPause)
                      : null,
                  tooltip: 'Play or pause',
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.pearl,
                    foregroundColor: AppColors.textOnPearl,
                    disabledBackgroundColor: AppColors.elevated,
                    disabledForegroundColor: AppColors.textMuted,
                    shape: const CircleBorder(),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 32),
                ),
              ),
              const SizedBox(width: AppSpacing.xxl),
              SizedBox(
                width: 48,
                height: 48,
                child: IconButton(
                  onPressed: enabled ? () => onAction(MediaAction.next) : null,
                  tooltip: 'Next track',
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.elevated,
                    foregroundColor: AppColors.textPrimary,
                    shape: const CircleBorder(
                      side: BorderSide(color: AppColors.borderStrong),
                    ),
                  ),
                  icon: const Icon(Icons.skip_next_rounded, size: 22),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md + 2),
          Row(
            children: [
              Expanded(
                child: _SeekKeycapButton(
                  label: '-30s',
                  onTap: enabled
                      ? () => onAction(MediaAction.seekBackLong)
                      : null,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _SeekKeycapButton(
                  label: '-5s',
                  onTap: enabled ? () => onAction(MediaAction.seekBack) : null,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _SeekKeycapButton(
                  label: '+5s',
                  onTap: enabled
                      ? () => onAction(MediaAction.seekForward)
                      : null,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _SeekKeycapButton(
                  label: '+30s',
                  onTap: enabled
                      ? () => onAction(MediaAction.seekForwardLong)
                      : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SeekKeycapButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;

  const _SeekKeycapButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          backgroundColor: AppColors.elevated,
          foregroundColor: AppColors.textPrimary,
          side: const BorderSide(color: AppColors.borderStrong),
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.lg),
          ),
        ),
        child: Text(
          label,
          style: AppTextStyles.mono(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

class _DisplayWakeBar extends StatelessWidget {
  final bool wakeEnabled;
  final bool screenOffEnabled;
  final VoidCallback onWakeScreen;
  final VoidCallback onScreenOff;

  const _DisplayWakeBar({
    required this.wakeEnabled,
    required this.screenOffEnabled,
    required this.onWakeScreen,
    required this.onScreenOff,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: wakeEnabled ? onWakeScreen : null,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.pearl,
                foregroundColor: AppColors.textOnPearl,
                disabledBackgroundColor: AppColors.elevated,
                disabledForegroundColor: AppColors.textMuted,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadii.xl),
                  side: BorderSide(
                    color: wakeEnabled ? AppColors.signal : AppColors.border,
                    width: 1.2,
                  ),
                ),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.wb_sunny_outlined, size: 19),
                  SizedBox(width: AppSpacing.sm),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Wake PC Screen',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            height: 1.1,
                          ),
                        ),
                        Text(
                          'Vibrate + Wake',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w500,
                            height: 1.1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        SizedBox(
          height: 54,
          child: OutlinedButton(
            onPressed: screenOffEnabled ? onScreenOff : null,
            style: OutlinedButton.styleFrom(
              backgroundColor: AppColors.dangerTint,
              foregroundColor: AppColors.danger,
              disabledBackgroundColor: AppColors.recessed,
              disabledForegroundColor: AppColors.textMuted,
              side: BorderSide(
                color: screenOffEnabled
                    ? const Color(0x57F87171)
                    : AppColors.border,
              ),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadii.xl),
              ),
            ),
            child: const Text(
              'Screen Off',
              maxLines: 1,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ],
    );
  }
}

class _MasterVolumeCard extends StatelessWidget {
  final bool enabled;
  final double volumePercent;
  final bool isMuted;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  const _MasterVolumeCard({
    required this.enabled,
    required this.volumePercent,
    required this.isMuted,
    required this.onToggleMute,
    required this.onChanged,
    required this.onChangeEnd,
  });

  @override
  Widget build(BuildContext context) {
    final rounded = volumePercent.round();
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.md + 2),
      borderRadius: AppRadii.xl,
      child: Row(
        children: [
          SizedBox(
            width: 48,
            height: 48,
            child: IconButton(
              onPressed: enabled ? onToggleMute : null,
              tooltip: 'Toggle mute',
              style: IconButton.styleFrom(
                backgroundColor: isMuted
                    ? AppColors.dangerTint
                    : AppColors.elevated,
                foregroundColor: isMuted
                    ? AppColors.danger
                    : AppColors.textPrimary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                  side: BorderSide(
                    color: isMuted
                        ? const Color(0x57F87171)
                        : AppColors.borderStrong,
                  ),
                ),
              ),
              icon: Icon(
                isMuted || rounded == 0
                    ? Icons.volume_off_rounded
                    : Icons.volume_up_rounded,
                size: 20,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Master Volume',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    Text(
                      isMuted ? 'Muted' : '$rounded%',
                      style: AppTextStyles.mono(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: isMuted ? AppColors.danger : AppColors.signal,
                      ),
                    ),
                  ],
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    activeTrackColor: isMuted
                        ? AppColors.danger
                        : AppColors.signal,
                    inactiveTrackColor: AppColors.recessed,
                    thumbColor: AppColors.pearl,
                    overlayColor: AppColors.signalTint,
                    trackHeight: 6,
                  ),
                  child: Slider(
                    value: volumePercent,
                    min: 0,
                    max: 100,
                    onChanged: enabled ? onChanged : null,
                    onChangeEnd: enabled ? onChangeEnd : null,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PowerModeButton extends StatelessWidget {
  final String label;
  final bool selected;
  final bool isDestructive;
  final VoidCallback onTap;

  const _PowerModeButton({
    required this.label,
    required this.selected,
    required this.isDestructive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bg = isDestructive
        ? (selected ? AppColors.dangerTint : const Color(0x662C191C))
        : (selected ? AppColors.elevated : AppColors.recessed);
    final border = isDestructive
        ? (selected ? AppColors.danger : const Color(0x57F87171))
        : (selected ? AppColors.borderStrong : AppColors.border);
    final fg = isDestructive
        ? AppColors.danger
        : (selected ? AppColors.textPrimary : AppColors.textMuted);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        onTap: onTap,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(color: border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isDestructive && selected) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: AppColors.warning,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PresetMinutesButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _PresetMinutesButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          backgroundColor: selected ? AppColors.elevated : AppColors.recessed,
          foregroundColor: selected
              ? AppColors.textPrimary
              : AppColors.textMuted,
          side: BorderSide(
            color: selected ? AppColors.borderStrong : AppColors.border,
          ),
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.lg),
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.mono(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? AppColors.textPrimary : AppColors.textMuted,
          ),
        ),
      ),
    );
  }
}

class _ActiveCountdownBanner extends StatelessWidget {
  final String targetName;
  final PowerTimerSnapshot power;
  final VoidCallback onCancel;

  const _ActiveCountdownBanner({
    required this.targetName,
    required this.power,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final isShutdown = power.mode == PowerMode.shutdown;
    final accent = isShutdown ? AppColors.danger : AppColors.warning;
    final verb = isShutdown ? 'Shutting down' : 'Sleeping';

    return Container(
      padding: const EdgeInsets.only(left: AppSpacing.md, right: AppSpacing.xs),
      decoration: BoxDecoration(
        color: AppColors.recessed,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(
          color: isShutdown ? const Color(0x57F87171) : const Color(0x57FBBF24),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '$verb $targetName in ${power.formattedRemaining}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.mono(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          SizedBox(
            height: 48,
            child: TextButton(
              onPressed: onCancel,
              style: TextButton.styleFrom(
                foregroundColor: AppColors.danger,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              ),
              child: const Text(
                'Cancel',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
