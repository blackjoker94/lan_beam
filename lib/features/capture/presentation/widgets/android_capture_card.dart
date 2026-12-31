import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../cubit/capture_cubit.dart';
import '../cubit/capture_state.dart';

/// Optical Glass v5 Android Screen Peek, Screenshot Grab & LAN Mic/Cam card.
/// Matches Stitch v5 `AndroidStreamPeekV5` (`node_8684097936684353055`).
class AndroidCaptureCard extends StatelessWidget {
  const AndroidCaptureCard({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocListener<SessionPoolCubit, SessionPoolState>(
      listenWhen: (prev, curr) {
        final prevId = prev is SessionPoolLoaded
            ? prev.activeSession?.device.deviceId
            : null;
        final currId = curr is SessionPoolLoaded
            ? curr.activeSession?.device.deviceId
            : null;
        return prevId != currId;
      },
      listener: (context, poolState) {
        final nextId = poolState is SessionPoolLoaded
            ? poolState.activeSession?.device.deviceId
            : null;
        context.read<CaptureCubit>().syncActivePeer(nextId);
      },
      child: BlocSelector<
        SessionPoolCubit,
        SessionPoolState,
        ({String? deviceId, bool isOnline})
      >(
      selector: (poolState) {
        final active = poolState is SessionPoolLoaded
            ? poolState.activeSession
            : null;
        return (
          deviceId: active?.device.deviceId,
          isOnline: active?.isOnline ?? false,
        );
      },
      builder: (context, peer) {
        final peerId = peer.deviceId;
        final isOnline = peer.isOnline && peerId != null;

        return BlocBuilder<CaptureCubit, CaptureState>(
          builder: (context, state) {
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
                          'Screen Peek & LAN Cam',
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
                      const StatusPill.muted(
                        label: 'v2.1',
                        showDot: false,
                        monospace: true,
                      ),
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: IconButton(
                          onPressed: isOnline
                              ? () => context.read<CaptureCubit>().loadDisplays(
                                  peerId,
                                )
                              : null,
                          tooltip: 'Refresh PC displays',
                          icon: const Icon(
                            Icons.monitor_rounded,
                            size: 20,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  switch (state) {
                    CaptureIdle() => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'Grab PNG screenshots, peek your PC monitor, stream phone Mic/Cam, or use Private Listening.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        _ActionRow(
                          isOnline: isOnline,
                          isGrabbing: false,
                          isPeeking: false,
                          micActive: false,
                          camActive: false,
                          pcAudioActive: false,
                          pcAudioVuLevel: 0.0,
                          pcAudioGain: 1.0,
                          useFrontCamera: false,
                          micVuLevel: 0.0,
                          micTransport: null,
                          camFramesSent: 0,
                          latestSavedPath: null,
                          peerId: peerId,
                        ),
                      ],
                    ),
                    CaptureLoaded(
                      :final displays,
                      :final selectedDisplayId,
                      :final latestFrameBytes,
                      :final latestSavedPath,
                      :final isPeeking,
                      :final isGrabbing,
                      :final micActive,
                      :final micTransport,
                      :final micVuLevel,
                      :final pcAudioActive,
                      :final pcAudioVuLevel,
                      :final pcAudioGain,
                      :final camActive,
                      :final useFrontCamera,
                      :final camFramesSent,
                      :final actionError,
                      :final actionMessage,
                    ) =>
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (actionError != null) ...[
                            Text(
                              actionError,
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: AppColors.danger,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xs),
                          ] else if (actionMessage != null) ...[
                            Text(
                              actionMessage,
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: AppColors.signal,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.xs),
                          ],
                          if (displays.length > 1) ...[
                            Wrap(
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.xs,
                              children: [
                                for (final disp in displays)
                                  ChoiceChip(
                                    label: Text(
                                      disp.name,
                                      style: AppTextStyles.mono(fontSize: 11.5),
                                    ),
                                    selected: disp.id == selectedDisplayId,
                                    onSelected: (_) => context
                                        .read<CaptureCubit>()
                                        .selectDisplay(disp.id),
                                  ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                          if (latestFrameBytes != null) ...[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(AppRadii.lg),
                              child: AspectRatio(
                                aspectRatio: 16 / 9,
                                child: Container(
                                  color: AppColors.recessed,
                                  child: Image.memory(
                                    latestFrameBytes,
                                    gaplessPlayback: true,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                          _ActionRow(
                            isOnline: isOnline,
                            isGrabbing: isGrabbing,
                            isPeeking: isPeeking,
                            micActive: micActive,
                            camActive: camActive,
                            pcAudioActive: pcAudioActive,
                            pcAudioVuLevel: pcAudioVuLevel,
                            pcAudioGain: pcAudioGain,
                            useFrontCamera: useFrontCamera,
                            micVuLevel: micVuLevel,
                            micTransport: micTransport,
                            camFramesSent: camFramesSent,
                            latestSavedPath: latestSavedPath,
                            peerId: peerId,
                          ),
                        ],
                      ),
                  },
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

class _ActionRow extends StatelessWidget {
  final bool isOnline;
  final bool isGrabbing;
  final bool isPeeking;
  final bool micActive;
  final bool camActive;
  final bool pcAudioActive;
  final double pcAudioVuLevel;
  final double pcAudioGain;
  final bool useFrontCamera;
  final double micVuLevel;
  final String? micTransport;
  final int camFramesSent;
  final String? latestSavedPath;
  final String? peerId;

  const _ActionRow({
    required this.isOnline,
    required this.isGrabbing,
    required this.isPeeking,
    required this.micActive,
    required this.camActive,
    required this.pcAudioActive,
    required this.pcAudioVuLevel,
    required this.pcAudioGain,
    required this.useFrontCamera,
    required this.micVuLevel,
    required this.micTransport,
    required this.camFramesSent,
    required this.latestSavedPath,
    required this.peerId,
  });

  @override
  Widget build(BuildContext context) {
    final activeId = peerId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            SizedBox(
              height: 48,
              child: FilledButton.icon(
                onPressed: isOnline && !isGrabbing && activeId != null
                    ? () =>
                          context.read<CaptureCubit>().grabScreenshot(activeId)
                    : null,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.pearl,
                  foregroundColor: AppColors.textOnPearl,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.md),
                  ),
                ),
                icon: const Icon(Icons.screenshot_monitor_rounded, size: 18),
                label: Text(isGrabbing ? 'Grabbing…' : 'Grab PNG'),
              ),
            ),
            SizedBox(
              height: 48,
              child: FilledButton.icon(
                onPressed: isPeeking
                    ? () => context.read<CaptureCubit>().togglePeek(activeId)
                    : (isOnline && activeId != null
                          ? () => context.read<CaptureCubit>().togglePeek(
                              activeId,
                            )
                          : null),
                style: FilledButton.styleFrom(
                  backgroundColor: isPeeking
                      ? AppColors.dangerTint
                      : AppColors.signalTint,
                  foregroundColor: isPeeking
                      ? AppColors.danger
                      : AppColors.signal,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.md),
                  ),
                ),
                icon: Icon(
                  isPeeking ? Icons.stop_rounded : Icons.visibility_rounded,
                  size: 18,
                ),
                label: Text(isPeeking ? 'Stop Peek' : 'Live Peek'),
              ),
            ),
            if (latestSavedPath != null)
              SizedBox(
                height: 48,
                child: OutlinedButton(
                  onPressed: () =>
                      context.read<CaptureCubit>().openLastScreenshot(),
                  child: const Text('Open PNG'),
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: AppColors.recessed,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: micActive || camActive
                  ? AppColors.signalBorder
                  : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: FilledButton.icon(
                        onPressed: micActive
                            ? () => context.read<CaptureCubit>().toggleMic(
                                activeId,
                              )
                            : (isOnline && activeId != null
                                  ? () => context
                                        .read<CaptureCubit>()
                                        .toggleMic(activeId)
                                  : null),
                        style: FilledButton.styleFrom(
                          backgroundColor: micActive
                              ? AppColors.dangerTint
                              : AppColors.elevated,
                          foregroundColor: micActive
                              ? AppColors.danger
                              : AppColors.textPrimary,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadii.md),
                          ),
                        ),
                        icon: Icon(
                          micActive ? Icons.mic_off_rounded : Icons.mic_rounded,
                          size: 18,
                        ),
                        label: Text(micActive ? 'Stop Mic' : 'LAN Mic'),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: SizedBox(
                      height: 48,
                      child: FilledButton.icon(
                        onPressed: camActive
                            ? () => context.read<CaptureCubit>().toggleCam(
                                activeId,
                              )
                            : (isOnline && activeId != null
                                  ? () => context
                                        .read<CaptureCubit>()
                                        .toggleCam(activeId)
                                  : null),
                        style: FilledButton.styleFrom(
                          backgroundColor: camActive
                              ? AppColors.dangerTint
                              : AppColors.elevated,
                          foregroundColor: camActive
                              ? AppColors.danger
                              : AppColors.textPrimary,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadii.md),
                          ),
                        ),
                        icon: Icon(
                          camActive
                              ? Icons.videocam_off_rounded
                              : Icons.videocam_rounded,
                          size: 18,
                        ),
                        label: Text(camActive ? 'Stop Cam' : 'LAN Cam'),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: IconButton(
                      onPressed: isOnline && activeId != null
                          ? () => context.read<CaptureCubit>().flipCamera(
                              activeId,
                            )
                          : null,
                      tooltip: useFrontCamera
                          ? 'Switch to back camera'
                          : 'Switch to front camera',
                      icon: const Icon(
                        Icons.cameraswitch_rounded,
                        size: 20,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
              if (micActive) ...[
                const SizedBox(height: AppSpacing.sm),
                LinearProgressIndicator(
                  value: micVuLevel.clamp(0.0, 1.0),
                  color: AppColors.signal,
                  backgroundColor: AppColors.elevated,
                  minHeight: 5,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Mic streaming · ${micTransport ?? 'UDP'}',
                  style: AppTextStyles.mono(
                    fontSize: 11,
                    color: AppColors.signal,
                  ),
                ),
              ],
              if (camActive) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Cam streaming · $camFramesSent frames (${useFrontCamera ? 'Front' : 'Back'})',
                  style: AppTextStyles.mono(
                    fontSize: 11,
                    color: AppColors.signal,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: AppColors.recessed,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: pcAudioActive ? AppColors.signalBorder : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      'Private Listening',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  const StatusPill.muted(
                    label: '48 kHz Stereo',
                    showDot: false,
                    monospace: true,
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              SizedBox(
                height: 48,
                child: FilledButton.icon(
                  onPressed: pcAudioActive
                      ? () => context
                            .read<CaptureCubit>()
                            .togglePcAudioListen(activeId)
                      : (isOnline && activeId != null
                            ? () => context
                                  .read<CaptureCubit>()
                                  .togglePcAudioListen(activeId)
                            : null),
                  style: FilledButton.styleFrom(
                    backgroundColor: pcAudioActive
                        ? AppColors.dangerTint
                        : AppColors.elevated,
                    foregroundColor: pcAudioActive
                        ? AppColors.danger
                        : AppColors.textPrimary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  icon: Icon(
                    pcAudioActive
                        ? Icons.headset_off_rounded
                        : Icons.headphones_rounded,
                    size: 18,
                  ),
                  label: Text(
                    pcAudioActive ? 'Stop Listening' : 'Listen to PC Audio',
                  ),
                ),
              ),
              if (pcAudioActive) ...[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    Text(
                      'L',
                      style: AppTextStyles.mono(
                        fontSize: 10.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: pcAudioVuLevel.clamp(0.0, 1.0),
                        color: AppColors.signal,
                        backgroundColor: AppColors.elevated,
                        minHeight: 5,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                Row(
                  children: [
                    Text(
                      'R',
                      style: AppTextStyles.mono(
                        fontSize: 10.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: (pcAudioVuLevel * 0.96).clamp(0.0, 1.0),
                        color: AppColors.beaconCyan,
                        backgroundColor: AppColors.elevated,
                        minHeight: 5,
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  const Text(
                    'Phone Gain',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textMuted,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: pcAudioGain.clamp(0.0, 1.0),
                      onChanged: (val) => context
                          .read<CaptureCubit>()
                          .setPcAudioGain(val, activeId),
                      activeColor: AppColors.signal,
                      inactiveColor: AppColors.elevated,
                    ),
                  ),
                  Text(
                    '${(pcAudioGain * 100).round()}%',
                    style: AppTextStyles.mono(
                      fontSize: 11,
                      color: AppColors.signal,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
