import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../domain/entity/trackpad_input_models.dart';
import '../cubit/input_cubit.dart';
import '../cubit/input_state.dart';

/// Windows Desktop Hub — Phase 5 Couch Trackpad Receiver & Movie Hotkeys Panel.
class WindowsInputPanel extends StatelessWidget {
  static const String _localTargetId = 'local';

  const WindowsInputPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final onlinePhones = context.select<SessionPoolCubit, int>(
      (cubit) => cubit.state is SessionPoolLoaded
          ? (cubit.state as SessionPoolLoaded).onlineCount
          : 0,
    );

    return BlocBuilder<InputCubit, InputState>(
      builder: (context, inputState) {
        final InputLoaded loaded;
        switch (inputState) {
          case InputInitial() || InputLoading():
            return const Center(
              child: CircularProgressIndicator(color: AppColors.signal),
            );
          case InputError(:final message):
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
                      message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AppColors.textMuted),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    SizedBox(
                      height: 44,
                      child: FilledButton(
                        onPressed: () =>
                            context.read<InputCubit>().initialize(),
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
          case final InputLoaded value:
            loaded = value;
        }
        final status = loaded.statusFor(_localTargetId);

        final receiverCard = _ReceiverStatusCard(
          status: status,
          onlinePhones: onlinePhones,
        );

        final hotkeysCard = _MovieHotkeysCard(
          onTrigger: (hotkey) => context.read<InputCubit>().triggerHotkey(
            targetDeviceId: _localTargetId,
            hotkey: hotkey,
          ),
        );

        return LayoutBuilder(
          builder: (context, constraints) {
            final isWide =
                constraints.hasBoundedHeight &&
                constraints.maxWidth >= 1140 &&
                constraints.maxHeight >= 540;
            if (isWide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: receiverCard),
                  const SizedBox(width: AppSpacing.xl),
                  Expanded(child: hotkeysCard),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                receiverCard,
                const SizedBox(height: AppSpacing.lg),
                hotkeysCard,
              ],
            );
          },
        );
      },
    );
  }
}

class _ReceiverStatusCard extends StatelessWidget {
  final InputChannelStatus status;
  final int onlinePhones;

  const _ReceiverStatusCard({
    required this.status,
    required this.onlinePhones,
  });

  @override
  Widget build(BuildContext context) {
    final badgeLabel = status.isUdpFastPath && status.udpPort != null
        ? 'UDP :${status.udpPort} · HMAC-SHA256'
        : 'TLS WSS Fallback';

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
                  'Couch Trackpad & Keyboard Receiver',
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
              const SizedBox(width: AppSpacing.sm),
              status.isUdpFastPath
                  ? StatusPill.success(label: badgeLabel, monospace: true)
                  : StatusPill.warning(label: badgeLabel, monospace: true),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text(
            'Authenticated low-latency UDP for moves & scroll; reliable pinned-TLS WSS for clicks & typing.',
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
                  'LAST INPUT EVENT',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs + 2),
                Text(
                  status.lastEventSummary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.mono(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.md,
            children: [
              _MetricTile(
                label: 'EVENTS HANDLED',
                value: '${status.eventsHandledCount}',
              ),
              _MetricTile(
                label: 'CONNECTED PHONES',
                value: '$onlinePhones',
              ),
              _MetricTile(
                label: 'REPLAY GUARD',
                value: 'Seq + HMAC',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  final String label;
  final String value;

  const _MetricTile({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 140),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md + 2,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: AppColors.elevated,
        borderRadius: BorderRadius.circular(AppRadii.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.1,
              color: AppColors.textMuted,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: AppTextStyles.mono(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppColors.signal,
            ),
          ),
        ],
      ),
    );
  }
}

class _MovieHotkeysCard extends StatelessWidget {
  final ValueChanged<InputMovieHotkey> onTrigger;

  const _MovieHotkeysCard({required this.onTrigger});

  @override
  Widget build(BuildContext context) {
    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xxl),
      borderRadius: AppRadii.plate,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Expanded(
                child: Text(
                  'Quick Movie Hotkeys & Monitor',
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
              StatusPill.muted(label: 'Player-Aware', showDot: false),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text(
            'Automatically maps to PotPlayer, MPC-HC/BE, VLC, MPV, and browser video shortcuts.',
            style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
          ),
          const SizedBox(height: AppSpacing.xl),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.md,
            children: [
              for (final hotkey in InputMovieHotkey.values)
                SizedBox(
                  height: 48,
                  width: 170,
                  child: OutlinedButton.icon(
                    onPressed: () => onTrigger(hotkey),
                    style: OutlinedButton.styleFrom(
                      backgroundColor: hotkey == InputMovieHotkey.screenOff
                          ? AppColors.dangerTint
                          : AppColors.elevated,
                      foregroundColor: hotkey == InputMovieHotkey.screenOff
                          ? AppColors.danger
                          : AppColors.pearl,
                      side: BorderSide(
                        color: hotkey == InputMovieHotkey.screenOff
                            ? const Color(0x57F87171)
                            : AppColors.borderStrong,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    icon: Icon(_iconFor(hotkey), size: 18),
                    label: Text(
                      hotkey.label,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xl),
          Container(
            padding: const EdgeInsets.all(AppSpacing.md + 2),
            decoration: BoxDecoration(
              color: AppColors.recessed,
              borderRadius: BorderRadius.circular(AppRadii.xl),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'KEY MAP SUMMARY',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.2,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Fullscreen: Enter (PotPlayer) · Alt+Enter (MPC) · F (VLC/MPV/Browser)\n'
                  'Subtitles:  L (PotPlayer) · S (MPC) · V (VLC) · J (MPV) · C (Browser)\n'
                  'Audio:      Alt+A (PotPlayer) · A (MPC) · B (VLC) · Shift+3 (MPV)',
                  style: AppTextStyles.mono(
                    fontSize: 11.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static IconData _iconFor(InputMovieHotkey hotkey) => switch (hotkey) {
    InputMovieHotkey.fullscreen => Icons.fullscreen_rounded,
    InputMovieHotkey.subtitles => Icons.subtitles_outlined,
    InputMovieHotkey.audioTrack => Icons.audiotrack_rounded,
    InputMovieHotkey.screenOff => Icons.monitor_rounded,
    InputMovieHotkey.screenWake => Icons.wb_sunny_outlined,
  };
}
