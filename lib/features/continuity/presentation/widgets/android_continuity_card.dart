import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../cubit/continuity_cubit.dart';
import '../cubit/continuity_state.dart';

/// Android Mobile Companion — Smart Continuity settings & locator banner card.
class AndroidContinuityCard extends StatelessWidget {
  const AndroidContinuityCard({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<ContinuityCubit, ContinuityState>(
      builder: (context, continuityState) {
        final ContinuityLoaded loaded;
        switch (continuityState) {
          case ContinuityInitial() || ContinuityLoading():
            return const SizedBox.shrink();
          case ContinuityError(:final message):
            return LanBeamCard(
              padding: const EdgeInsets.all(AppSpacing.lg),
              borderRadius: AppRadii.xxl,
              child: Text(
                message,
                style: const TextStyle(color: AppColors.danger, fontSize: 13),
              ),
            );
          case final ContinuityLoaded value:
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
              const Row(
                children: [
                  Expanded(
                    child: Text(
                      'Smart Continuity',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  StatusPill.beacon(label: 'v1.3', showDot: false),
                ],
              ),
              if (status.isPhoneRinging) ...[
                const SizedBox(height: AppSpacing.sm + 2),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: AppColors.dangerTint,
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                    border: Border.all(color: const Color(0x57F87171)),
                  ),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Phone Locator Ringing',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.danger,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 48,
                        child: FilledButton(
                          onPressed: () => context
                              .read<ContinuityCubit>()
                              .stopPhoneRing(),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.danger,
                            foregroundColor: AppColors.textOnPearl,
                          ),
                          child: const Text(
                            'Stop',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm + 2),
              _MobileSwitchRow(
                label: 'Call Auto-Pause Signal',
                subtitle: 'Pause PC movies on incoming calls',
                value: settings.autoPauseOnCall,
                onChanged: (_) =>
                    context.read<ContinuityCubit>().toggleAutoPauseOnCall(),
              ),
              const SizedBox(height: AppSpacing.xs + 2),
              _MobileSwitchRow(
                label: 'Mirror Notifications & OTPs',
                subtitle: 'Forward SMS 2FA codes over pinned TLS',
                value: settings.mirrorNotifications,
                onChanged: (_) =>
                    context.read<ContinuityCubit>().toggleMirrorNotifications(),
              ),
              const SizedBox(height: AppSpacing.sm + 2),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  SizedBox(
                    height: 48,
                    child: OutlinedButton.icon(
                      onPressed: () => context
                          .read<ContinuityCubit>()
                          .requestPhoneStatePermission(),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: status.phoneStatePermissionGranted
                            ? AppColors.signalTint
                            : AppColors.elevated,
                        foregroundColor: status.phoneStatePermissionGranted
                            ? AppColors.signal
                            : AppColors.textPrimary,
                        side: BorderSide(
                          color: status.phoneStatePermissionGranted
                              ? AppColors.signalBorder
                              : AppColors.borderStrong,
                        ),
                      ),
                      icon: Icon(
                        status.phoneStatePermissionGranted
                            ? Icons.check_circle_rounded
                            : Icons.phone_in_talk_rounded,
                        size: 16,
                      ),
                      label: Text(
                        status.phoneStatePermissionGranted
                            ? 'Phone Access On'
                            : 'Grant Phone Access',
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 48,
                    child: OutlinedButton.icon(
                      onPressed: () => context
                          .read<ContinuityCubit>()
                          .openNotificationAccessSettings(),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: status.notificationAccessGranted
                            ? AppColors.signalTint
                            : AppColors.elevated,
                        foregroundColor: status.notificationAccessGranted
                            ? AppColors.signal
                            : AppColors.textPrimary,
                        side: BorderSide(
                          color: status.notificationAccessGranted
                              ? AppColors.signalBorder
                              : AppColors.borderStrong,
                        ),
                      ),
                      icon: Icon(
                        status.notificationAccessGranted
                            ? Icons.check_circle_rounded
                            : Icons.notifications_outlined,
                        size: 16,
                      ),
                      label: Text(
                        status.notificationAccessGranted
                            ? 'Notifications On'
                            : 'Notification Access',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MobileSwitchRow extends StatelessWidget {
  final String label;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _MobileSwitchRow({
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
