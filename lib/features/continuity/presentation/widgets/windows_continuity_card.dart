import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../domain/entity/continuity_models.dart';
import '../cubit/continuity_cubit.dart';
import '../cubit/continuity_state.dart';

/// Windows Desktop Hub — Card 4 matching Stitch v5 `WindowsSystemHudV5`
/// (`node_4229042290316704004`): Call Auto-Pause, OTP Mirror & Find My Phone.
class WindowsContinuityCard extends StatelessWidget {
  const WindowsContinuityCard({super.key});

  @override
  Widget build(BuildContext context) {
    final targetPhone = context.select<SessionPoolCubit, PeerSessionState?>((
      cubit,
    ) {
      final st = cubit.state;
      if (st is! SessionPoolLoaded) return null;
      final active = st.activeSession;
      if (active != null && active.isOnline) return active;
      for (final s in st.sessions) {
        if (s.isOnline) return s;
      }
      return active;
    });

    return BlocBuilder<ContinuityCubit, ContinuityState>(
      builder: (context, continuityState) {
        final ContinuityLoaded loaded;
        switch (continuityState) {
          case ContinuityInitial() || ContinuityLoading():
            return const LanBeamCard(
              padding: EdgeInsets.all(AppSpacing.xl),
              borderRadius: AppRadii.plate,
              child: Center(
                child: CircularProgressIndicator(color: AppColors.signal),
              ),
            );
          case ContinuityError(:final message):
            return LanBeamCard(
              padding: const EdgeInsets.all(AppSpacing.xl),
              borderRadius: AppRadii.plate,
              child: Center(
                child: Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.textMuted),
                ),
              ),
            );
          case final ContinuityLoaded value:
            loaded = value;
        }

        final settings = loaded.settings;
        final status = loaded.status;
        final latest = loaded.latestOtpNotification;
        final phoneOnline = targetPhone?.isOnline == true;

        return LanBeamCard(
          padding: const EdgeInsets.all(AppSpacing.xl),
          borderRadius: AppRadii.plate,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Smart Continuity & OTP Mirror',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                            letterSpacing: -0.2,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Call-aware pause, live SMS codes & phone locator',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  SizedBox(
                    height: 44,
                    child: OutlinedButton.icon(
                      onPressed: status.isPhoneRinging
                          ? () => context.read<ContinuityCubit>().stopPhoneRing(
                              targetDeviceId: status.ringingPeerDeviceId,
                            )
                          : (phoneOnline
                                ? () =>
                                      context.read<ContinuityCubit>().ringPhone(
                                        targetDeviceId:
                                            targetPhone!.device.deviceId,
                                        targetDeviceName:
                                            targetPhone.device.deviceName,
                                      )
                                : null),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: status.isPhoneRinging
                            ? AppColors.dangerTint
                            : AppColors.elevated,
                        foregroundColor: status.isPhoneRinging
                            ? AppColors.danger
                            : AppColors.textPrimary,
                        side: BorderSide(
                          color: status.isPhoneRinging
                              ? const Color(0x57F87171)
                              : AppColors.borderStrong,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                        ),
                      ),
                      icon: Icon(
                        status.isPhoneRinging
                            ? Icons.notifications_off_rounded
                            : Icons.notifications_active_outlined,
                        size: 16,
                        color: status.isPhoneRinging
                            ? AppColors.danger
                            : AppColors.beaconCyan,
                      ),
                      label: Text(
                        status.isPhoneRinging
                            ? 'Stop Ringing'
                            : 'Find My Phone',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),

              // Auto-Pause Movie Row
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.md,
                  vertical: AppSpacing.xs + 2,
                ),
                decoration: BoxDecoration(
                  color: AppColors.recessed,
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  border: Border.all(
                    color: status.activeCallState != PhoneCallState.idle
                        ? const Color(0x57FBBF24)
                        : AppColors.border,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        status.activeCallState != PhoneCallState.idle
                            ? 'Call active (${status.activeCallPeerName ?? 'Phone'}) · Auto-paused'
                            : 'Auto-Pause Movie on Incoming Call',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    _TogglePill(
                      label: settings.autoPauseOnCall ? 'ON' : 'OFF',
                      active: settings.autoPauseOnCall,
                      onTap: () => context
                          .read<ContinuityCubit>()
                          .toggleAutoPauseOnCall(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.sm),

              // Compact secondary toggles
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: [
                  _MiniToggleChip(
                    label: 'Auto-Resume',
                    active: settings.autoResumeAfterCall,
                    onTap: () => context
                        .read<ContinuityCubit>()
                        .toggleAutoResumeAfterCall(),
                  ),
                  _MiniToggleChip(
                    label: 'Auto-Copy OTP',
                    active: settings.autoCopyOtp,
                    onTap: () =>
                        context.read<ContinuityCubit>().toggleAutoCopyOtp(),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),

              // Latest Mirrored Notification / OTP Card
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: AppColors.recessed,
                  borderRadius: BorderRadius.circular(AppRadii.xl),
                  border: Border.all(
                    color: latest?.hasOtp == true
                        ? AppColors.signalBorder
                        : AppColors.border,
                  ),
                ),
                child: latest == null
                    ? const Text(
                        'Waiting for mirrored SMS codes or notifications from your phone.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textMuted,
                        ),
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: const BoxDecoration(
                                        color: AppColors.beaconCyan,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        '${latest.peerDeviceName} · ${latest.appName}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          color: AppColors.textMuted,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  latest.body.isNotEmpty
                                      ? latest.body
                                      : latest.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (latest.hasOtp) ...[
                            const SizedBox(width: AppSpacing.sm),
                            SizedBox(
                              height: 44,
                              child: OutlinedButton(
                                onPressed: () =>
                                    context.read<ContinuityCubit>().copyOtp(
                                      rawOtp: latest.otpCode!,
                                      formattedOtp:
                                          latest.formattedOtp ??
                                          latest.otpCode!,
                                    ),
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: AppColors.signalTint,
                                  foregroundColor: AppColors.signal,
                                  side: const BorderSide(
                                    color: AppColors.signalBorder,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppRadii.md,
                                    ),
                                  ),
                                ),
                                child: Text(
                                  'Copy OTP ${latest.formattedOtp ?? latest.otpCode!}',
                                  style: AppTextStyles.mono(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.signal,
                                  ),
                                ),
                              ),
                            ),
                          ],
                          SizedBox(
                            width: 44,
                            height: 44,
                            child: IconButton(
                              tooltip: 'Clear mirrored notifications',
                              onPressed: () => context
                                  .read<ContinuityCubit>()
                                  .clearNotifications(),
                              icon: const Icon(
                                Icons.close_rounded,
                                size: 17,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _TogglePill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _TogglePill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? AppColors.signalTint : AppColors.elevated,
      borderRadius: BorderRadius.circular(AppRadii.pill),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.pill),
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.pill),
            border: Border.all(
              color: active ? AppColors.signalBorder : AppColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: active ? AppColors.signal : AppColors.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: active ? AppColors.signal : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniToggleChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _MiniToggleChip({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: FilterChip(
        selected: active,
        onSelected: (_) => onTap(),
        label: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: active ? AppColors.signal : AppColors.textMuted,
          ),
        ),
        backgroundColor: AppColors.recessed,
        selectedColor: AppColors.signalTint,
        checkmarkColor: AppColors.signal,
        side: BorderSide(
          color: active ? AppColors.signalBorder : AppColors.border,
        ),
      ),
    );
  }
}
