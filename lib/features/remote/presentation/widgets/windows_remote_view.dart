import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../hud/presentation/widgets/windows_hud_view.dart';
import '../../../input/presentation/widgets/windows_input_panel.dart';
import '../../../pairing/presentation/cubit/pairing_cubit.dart';
import '../../../pairing/presentation/cubit/pairing_state.dart';
import '../../domain/entity/media_command.dart';
import '../../domain/entity/media_remote_state.dart';
import '../../domain/entity/power_timer_state.dart';
import '../cubit/remote_cubit.dart';
import '../cubit/remote_state.dart';
import 'remote_dialogs.dart';

/// Windows Desktop Hub — Phase 4 Universal Media Engine & Sleep/Shutdown Timer.
///
/// Uses a 2-column smoked-glass layout on wide viewports (`>= 1140x540`) and
/// cleanly stacks vertically on compact or short-wide windows.
class WindowsRemoteView extends StatefulWidget {
  const WindowsRemoteView({super.key});

  @override
  State<WindowsRemoteView> createState() => _WindowsRemoteViewState();
}

class _WindowsRemoteViewState extends State<WindowsRemoteView> {
  static const String _localTargetId = 'local';
  static const List<int> _presetMinutes = [15, 30, 60, 90];

  double? _draggingVolume;
  int _remoteSubTab = 0; // 0 = Media & Power, 1 = Trackpad & Hotkeys

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<RemoteCubit>().requestState(_localTargetId);
    });
  }

  Future<void> _onSchedulePressed(
    BuildContext context, {
    required String localDeviceName,
    required PowerMode mode,
    required int minutes,
  }) async {
    if (mode == PowerMode.shutdown) {
      final confirmed = await showConfirmShutdownDialog(
        context,
        targetDeviceName: localDeviceName,
        minutes: minutes,
      );
      if (!confirmed || !context.mounted) return;
    }
    await context.read<RemoteCubit>().schedulePower(
      targetDeviceId: _localTargetId,
      targetDeviceName: localDeviceName,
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
    final localDeviceName = context.select<PairingCubit, String>(
      (cubit) => cubit.state is PairingLoaded
          ? (cubit.state as PairingLoaded).localInfo.deviceName
          : 'This PC',
    );

    final modeSwitcher = Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: AppColors.recessed,
            borderRadius: BorderRadius.circular(AppRadii.pill),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _DesktopRemoteModePill(
                label: 'Media & Power',
                active: _remoteSubTab == 0,
                onTap: () => setState(() => _remoteSubTab = 0),
              ),
              const SizedBox(width: 4),
              _DesktopRemoteModePill(
                label: 'Trackpad & Hotkeys',
                active: _remoteSubTab == 1,
                onTap: () => setState(() => _remoteSubTab = 1),
              ),
              const SizedBox(width: 4),
              _DesktopRemoteModePill(
                label: 'HUD & WoL',
                active: _remoteSubTab == 2,
                onTap: () => setState(() => _remoteSubTab = 2),
              ),
            ],
          ),
        ),
      ),
    );

    if (_remoteSubTab == 2) {
      return Column(
        children: [
          modeSwitcher,
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide =
                    constraints.maxWidth >= 1140 &&
                    constraints.maxHeight >= 680;
                if (isWide) {
                  return const Padding(
                    padding: EdgeInsets.fromLTRB(28, 8, 28, 12),
                    child: WindowsHudView(),
                  );
                }
                return const SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(28, 8, 28, 16),
                  child: WindowsHudView(),
                );
              },
            ),
          ),
        ],
      );
    }

    if (_remoteSubTab == 1) {
      return Column(
        children: [
          modeSwitcher,
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide =
                    constraints.maxWidth >= 1140 &&
                    constraints.maxHeight >= 540;
                if (isWide) {
                  return const Padding(
                    padding: EdgeInsets.fromLTRB(28, 8, 28, 12),
                    child: WindowsInputPanel(),
                  );
                }
                return const SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(28, 8, 28, 16),
                  child: WindowsInputPanel(),
                );
              },
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        modeSwitcher,
        Expanded(
          child: BlocBuilder<RemoteCubit, RemoteState>(
      builder: (context, remoteState) {
        if (remoteState is RemoteInitial || remoteState is RemoteLoading) {
          return const Center(
            child: CircularProgressIndicator(color: AppColors.signal),
          );
        }
        if (remoteState is RemoteError) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 36,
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
                    height: 44,
                    child: FilledButton(
                      onPressed: () => context.read<RemoteCubit>().initialize(),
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
        final media = loaded.mediaFor(_localTargetId);
        final power = loaded.powerFor(_localTargetId);
        final displayedVolume =
            (_draggingVolume ?? media.volumePercent.toDouble()).clamp(
              0.0,
              100.0,
            );

        final mediaCard = _WindowsMediaCard(
          media: media,
          volumePercent: displayedVolume,
          onAction: (action) => context.read<RemoteCubit>().sendMediaAction(
            targetDeviceId: _localTargetId,
            action: action,
          ),
          onVolumeChanged: (value) => setState(() => _draggingVolume = value),
          onVolumeChangeEnd: (value) {
            setState(() => _draggingVolume = null);
            context.read<RemoteCubit>().sendMediaAction(
              targetDeviceId: _localTargetId,
              action: MediaAction.volumeSet,
              volumePercent: value.round(),
            );
          },
        );

        final timerCard = _WindowsPowerTimerCard(
          localDeviceName: localDeviceName,
          power: power,
          selectedMode: loaded.selectedPowerMode,
          selectedMinutes: loaded.selectedDurationMinutes,
          presetMinutes: _presetMinutes,
          onSelectMode: (mode) =>
              context.read<RemoteCubit>().selectPowerMode(mode),
          onSelectMinutes: (minutes) =>
              context.read<RemoteCubit>().selectDurationMinutes(minutes),
          onCustomMinutes: () => _onCustomMinutesPressed(
            context,
            loaded.selectedDurationMinutes,
          ),
          onSchedule: () => _onSchedulePressed(
            context,
            localDeviceName: localDeviceName,
            mode: loaded.selectedPowerMode,
            minutes: loaded.selectedDurationMinutes,
          ),
          onCancel: () => context.read<RemoteCubit>().cancelPower(
            targetDeviceId: _localTargetId,
          ),
        );

        return LayoutBuilder(
          builder: (context, constraints) {
            final isWide =
                constraints.maxWidth >= 1140 && constraints.maxHeight >= 580;
            if (isWide) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(28, 12, 28, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: mediaCard),
                    const SizedBox(width: AppSpacing.xl),
                    Expanded(child: timerCard),
                  ],
                ),
              );
            }
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 12, 28, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  mediaCard,
                  const SizedBox(height: AppSpacing.lg),
                  timerCard,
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

class _DesktopRemoteModePill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _DesktopRemoteModePill({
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
          padding: const EdgeInsets.symmetric(horizontal: 16),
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

class _WindowsMediaCard extends StatelessWidget {
  final RemoteMediaSnapshot media;
  final double volumePercent;
  final ValueChanged<MediaAction> onAction;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<double> onVolumeChangeEnd;

  const _WindowsMediaCard({
    required this.media,
    required this.volumePercent,
    required this.onAction,
    required this.onVolumeChanged,
    required this.onVolumeChangeEnd,
  });

  @override
  Widget build(BuildContext context) {
    final rounded = volumePercent.round();
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xxl),
      borderRadius: AppRadii.plate,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Universal Media Engine',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              StatusPill.success(
                label: media.activePlayerName,
                showDot: false,
                monospace: true,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text(
            'Tier 1 Global Keys · Tier 2 Targeted Seek · Tier 3 Core Audio',
            style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
          ),
          const SizedBox(height: AppSpacing.xl),
          Container(
            padding: const EdgeInsets.all(AppSpacing.lg),
            decoration: BoxDecoration(
              color: AppColors.recessed,
              borderRadius: BorderRadius.circular(AppRadii.xl),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'NOW DETECTED',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs + 2),
                Text(
                  media.activePlayerTitle,
                  maxLines: 2,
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
          ),
          const SizedBox(height: AppSpacing.xl),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 48,
                height: 48,
                child: IconButton(
                  onPressed: () => onAction(MediaAction.prev),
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
              const SizedBox(width: AppSpacing.xl),
              Container(
                width: 64,
                height: 64,
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.pearlGlow,
                      blurRadius: 24,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: IconButton(
                  onPressed: () => onAction(MediaAction.playPause),
                  tooltip: 'Play or pause',
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.pearl,
                    foregroundColor: AppColors.textOnPearl,
                    shape: const CircleBorder(),
                  ),
                  icon: const Icon(Icons.play_arrow_rounded, size: 30),
                ),
              ),
              const SizedBox(width: AppSpacing.xl),
              SizedBox(
                width: 48,
                height: 48,
                child: IconButton(
                  onPressed: () => onAction(MediaAction.next),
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
          const SizedBox(height: AppSpacing.lg),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _DesktopSeekButton(
                label: '-30s',
                onTap: () => onAction(MediaAction.seekBackLong),
              ),
              _DesktopSeekButton(
                label: '-5s',
                onTap: () => onAction(MediaAction.seekBack),
              ),
              _DesktopSeekButton(
                label: '+5s',
                onTap: () => onAction(MediaAction.seekForward),
              ),
              _DesktopSeekButton(
                label: '+30s',
                onTap: () => onAction(MediaAction.seekForwardLong),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: AppColors.recessed,
              borderRadius: BorderRadius.circular(AppRadii.xl),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    onPressed: () => onAction(MediaAction.muteToggle),
                    tooltip: 'Toggle mute',
                    style: IconButton.styleFrom(
                      backgroundColor: media.isMuted
                          ? AppColors.dangerTint
                          : AppColors.elevated,
                      foregroundColor: media.isMuted
                          ? AppColors.danger
                          : AppColors.textPrimary,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                        side: BorderSide(
                          color: media.isMuted
                              ? const Color(0x57F87171)
                              : AppColors.borderStrong,
                        ),
                      ),
                    ),
                    icon: Icon(
                      media.isMuted || rounded == 0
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
                            media.isMuted ? 'Muted' : '$rounded%',
                            style: AppTextStyles.mono(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: media.isMuted
                                  ? AppColors.danger
                                  : AppColors.signal,
                            ),
                          ),
                        ],
                      ),
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: media.isMuted
                              ? AppColors.danger
                              : AppColors.signal,
                          inactiveTrackColor: AppColors.elevated,
                          thumbColor: AppColors.pearl,
                          overlayColor: AppColors.signalTint,
                          trackHeight: 6,
                        ),
                        child: Slider(
                          value: volumePercent,
                          min: 0,
                          max: 100,
                          onChanged: onVolumeChanged,
                          onChangeEnd: onVolumeChangeEnd,
                        ),
                      ),
                    ],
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

class _DesktopSeekButton extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _DesktopSeekButton({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      width: 78,
      child: OutlinedButton(
        onPressed: onTap,
        style: OutlinedButton.styleFrom(
          backgroundColor: AppColors.elevated,
          foregroundColor: AppColors.textPrimary,
          side: const BorderSide(color: AppColors.borderStrong),
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.md),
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

class _WindowsPowerTimerCard extends StatelessWidget {
  final String localDeviceName;
  final PowerTimerSnapshot power;
  final PowerMode selectedMode;
  final int selectedMinutes;
  final List<int> presetMinutes;
  final ValueChanged<PowerMode> onSelectMode;
  final ValueChanged<int> onSelectMinutes;
  final VoidCallback onCustomMinutes;
  final VoidCallback onSchedule;
  final VoidCallback onCancel;

  const _WindowsPowerTimerCard({
    required this.localDeviceName,
    required this.power,
    required this.selectedMode,
    required this.selectedMinutes,
    required this.presetMinutes,
    required this.onSelectMode,
    required this.onSelectMinutes,
    required this.onCustomMinutes,
    required this.onSchedule,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final isShutdownActive = power.mode == PowerMode.shutdown;
    final activeAccent = isShutdownActive
        ? AppColors.danger
        : AppColors.warning;

    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xxl),
      borderRadius: AppRadii.plate,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Sleep & Shutdown Timer',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.2,
                  ),
                ),
              ),
              if (power.active)
                isShutdownActive
                    ? const StatusPill.danger(label: 'Shutdown Armed')
                    : const StatusPill.warning(label: 'Sleep Armed')
              else
                const StatusPill.muted(label: 'Idle', showDot: false),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Synced live with all connected phones for $localDeviceName.',
            style: const TextStyle(fontSize: 12.5, color: AppColors.textMuted),
          ),
          const SizedBox(height: AppSpacing.xl),

          // Synced Live Countdown Display
          Container(
            padding: const EdgeInsets.all(AppSpacing.xl),
            decoration: BoxDecoration(
              color: AppColors.recessed,
              borderRadius: BorderRadius.circular(AppRadii.xl),
              border: Border.all(
                color: power.active
                    ? (isShutdownActive
                          ? const Color(0x57F87171)
                          : const Color(0x57FBBF24))
                    : AppColors.border,
              ),
            ),
            child: Column(
              children: [
                Text(
                  power.active
                      ? (isShutdownActive
                            ? 'SHUTTING DOWN IN'
                            : 'SLEEPING IN')
                      : 'NO ACTIVE TIMER',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.4,
                    color: power.active ? activeAccent : AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  power.active ? power.formattedRemaining : '00:00',
                  style: AppTextStyles.mono(
                    fontSize: 40,
                    fontWeight: FontWeight.w600,
                    color: power.active
                        ? AppColors.textPrimary
                        : AppColors.textMuted,
                  ),
                ),
                if (power.active) ...[
                  const SizedBox(height: AppSpacing.md),
                  SizedBox(
                    height: 44,
                    child: OutlinedButton.icon(
                      onPressed: onCancel,
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.dangerTint,
                        foregroundColor: AppColors.danger,
                        side: const BorderSide(color: Color(0x57F87171)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                        ),
                      ),
                      icon: const Icon(Icons.close_rounded, size: 17),
                      label: const Text(
                        'Cancel Timer',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),

          // Local Mode Toggle
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: OutlinedButton(
                    onPressed: () => onSelectMode(PowerMode.sleep),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: selectedMode == PowerMode.sleep
                          ? AppColors.elevated
                          : AppColors.recessed,
                      foregroundColor: selectedMode == PowerMode.sleep
                          ? AppColors.textPrimary
                          : AppColors.textMuted,
                      side: BorderSide(
                        color: selectedMode == PowerMode.sleep
                            ? AppColors.borderStrong
                            : AppColors.border,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: const Text(
                      'Sleep',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: SizedBox(
                  height: 44,
                  child: OutlinedButton(
                    onPressed: () => onSelectMode(PowerMode.shutdown),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: selectedMode == PowerMode.shutdown
                          ? AppColors.dangerTint
                          : const Color(0x662C191C),
                      foregroundColor: AppColors.danger,
                      side: BorderSide(
                        color: selectedMode == PowerMode.shutdown
                            ? AppColors.danger
                            : const Color(0x57F87171),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: const Text(
                      'Shutdown',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),

          // Presets
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final minutes in presetMinutes)
                SizedBox(
                  height: 44,
                  child: OutlinedButton(
                    onPressed: () => onSelectMinutes(minutes),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: selectedMinutes == minutes
                          ? AppColors.elevated
                          : AppColors.recessed,
                      foregroundColor: selectedMinutes == minutes
                          ? AppColors.textPrimary
                          : AppColors.textMuted,
                      side: BorderSide(
                        color: selectedMinutes == minutes
                            ? AppColors.borderStrong
                            : AppColors.border,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: Text(
                      '${minutes}m',
                      style: AppTextStyles.mono(fontSize: 12.5),
                    ),
                  ),
                ),
              SizedBox(
                height: 44,
                child: OutlinedButton(
                  onPressed: onCustomMinutes,
                  style: OutlinedButton.styleFrom(
                    backgroundColor: !presetMinutes.contains(selectedMinutes)
                        ? AppColors.elevated
                        : AppColors.recessed,
                    foregroundColor: !presetMinutes.contains(selectedMinutes)
                        ? AppColors.textPrimary
                        : AppColors.textMuted,
                    side: BorderSide(
                      color: !presetMinutes.contains(selectedMinutes)
                          ? AppColors.borderStrong
                          : AppColors.border,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  child: Text(
                    presetMinutes.contains(selectedMinutes)
                        ? 'Custom'
                        : '${selectedMinutes}m',
                    style: AppTextStyles.mono(fontSize: 12.5),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),

          SizedBox(
            height: 44,
            child: FilledButton.icon(
              onPressed: onSchedule,
              style: FilledButton.styleFrom(
                backgroundColor: selectedMode == PowerMode.shutdown
                    ? AppColors.dangerTint
                    : AppColors.pearl,
                foregroundColor: selectedMode == PowerMode.shutdown
                    ? AppColors.danger
                    : AppColors.textOnPearl,
                side: selectedMode == PowerMode.shutdown
                    ? const BorderSide(color: Color(0x57F87171))
                    : null,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadii.md),
                ),
              ),
              icon: Icon(
                selectedMode == PowerMode.shutdown
                    ? Icons.power_settings_new_rounded
                    : Icons.bedtime_rounded,
                size: 18,
              ),
              label: Text(
                selectedMode == PowerMode.shutdown
                    ? 'Schedule Shutdown ($selectedMinutes m)'
                    : 'Schedule Sleep ($selectedMinutes m)',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
