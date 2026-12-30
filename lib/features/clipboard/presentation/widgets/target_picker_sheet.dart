import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../cubit/clipboard_cubit.dart';
import '../cubit/clipboard_state.dart';

/// Modal bottom sheet allowing Android users to choose a target PC, broadcast
/// to all online PCs, and toggle per-PC clipboard Auto-Sync.
class TargetPickerSheet extends StatelessWidget {
  const TargetPickerSheet({super.key});

  static Future<void> show(BuildContext context) {
    final clipboardCubit = context.read<ClipboardCubit>();
    final sessionPoolCubit = context.read<SessionPoolCubit>();
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadii.xxl)),
      ),
      builder: (_) => MultiBlocProvider(
        providers: [
          BlocProvider.value(value: clipboardCubit),
          BlocProvider.value(value: sessionPoolCubit),
        ],
        child: const TargetPickerSheet(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: BlocSelector<SessionPoolCubit, SessionPoolState,
            ({List<PeerSessionState> sessions, String? activeId})>(
          selector: (state) => state is SessionPoolLoaded
              ? (
                  sessions: state.sessions,
                  activeId: state.activeTargetDeviceId,
                )
              : (sessions: const [], activeId: null),
          builder: (context, pool) {
            return BlocSelector<ClipboardCubit, ClipboardState,
                ({
                  bool broadcastToAll,
                  String? overrideId,
                  Set<String> autoSyncIds,
                })>(
              selector: (state) => state is ClipboardLoaded
                  ? (
                      broadcastToAll: state.broadcastToAll,
                      overrideId: state.selectedPeerIdOverride,
                      autoSyncIds: state.autoSyncPeerIds,
                    )
                  : (
                      broadcastToAll: false,
                      overrideId: null,
                      autoSyncIds: const {},
                    ),
              builder: (context, clip) {
                final onlineCount = pool.sessions
                    .where((s) => s.isOnline)
                    .length;
                final currentTargetId = clip.overrideId ?? pool.activeId;

                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: AppColors.borderStrong,
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                        ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    const Text(
                      'Select Beam Target',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    const Text(
                      'Send to one active PC or broadcast to every online PC.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    _TargetOptionTile(
                      title: 'All Online PCs',
                      subtitle: '$onlineCount connected right now',
                      isOnline: onlineCount > 0,
                      selected: clip.broadcastToAll,
                      onTap: () {
                        context.read<ClipboardCubit>().setBroadcastToAll(true);
                        Navigator.of(context).pop();
                      },
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Flexible(
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: pool.sessions.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.sm),
                        itemBuilder: (context, index) {
                          final session = pool.sessions[index];
                          final id = session.device.deviceId;
                          final isSelected =
                              !clip.broadcastToAll && currentTargetId == id;
                          final autoSyncOn = clip.autoSyncIds.contains(id);

                          return _TargetOptionTile(
                            title: session.device.deviceName,
                            subtitle:
                                '${session.device.lastKnownHost} · ${session.isOnline ? '${session.latencyMs ?? 1} ms' : 'Offline'}',
                            isOnline: session.isOnline,
                            selected: isSelected,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Text(
                                  'Auto',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: AppColors.textMuted,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Switch(
                                  value: autoSyncOn,
                                  activeThumbColor: AppColors.signal,
                                  onChanged: (value) => context
                                      .read<ClipboardCubit>()
                                      .toggleAutoSyncForPeer(id, value),
                                ),
                              ],
                            ),
                            onTap: () {
                              context
                                  .read<ClipboardCubit>()
                                  .selectPeerOverride(id);
                              context
                                  .read<SessionPoolCubit>()
                                  .selectActiveTarget(id);
                              Navigator.of(context).pop();
                            },
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class _TargetOptionTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool isOnline;
  final bool selected;
  final Widget? trailing;
  final VoidCallback onTap;

  const _TargetOptionTile({
    required this.title,
    required this.subtitle,
    required this.isOnline,
    required this.selected,
    required this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.signalTint : AppColors.recessed,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md + 2,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: Border.all(
              color: selected ? AppColors.signalBorder : AppColors.border,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: isOnline ? AppColors.signal : AppColors.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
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
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}
