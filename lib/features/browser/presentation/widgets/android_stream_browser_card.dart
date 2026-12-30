import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/byte_formatter.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../cubit/stream_browser_cubit.dart';
import '../cubit/stream_browser_state.dart';

/// Optical Glass v5 Android Zero-Copy Movie & File Browser card (`HTTP 206`).
/// Matches Stitch v5 `AndroidStreamPeekV5` (`node_8684097936684353055`).
class AndroidStreamBrowserCard extends StatelessWidget {
  const AndroidStreamBrowserCard({super.key});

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
        context.read<StreamBrowserCubit>().syncActivePeer(nextId);
      },
      child: BlocSelector<
        SessionPoolCubit,
        SessionPoolState,
        ({String? deviceId, bool isOnline})
      >(
      selector: (poolState) {
        final activeSession = poolState is SessionPoolLoaded
            ? poolState.activeSession
            : null;
        return (
          deviceId: activeSession?.device.deviceId,
          isOnline: activeSession?.isOnline ?? false,
        );
      },
      builder: (context, activePeer) {
        final activeDeviceId = activePeer.deviceId;
        final isOnline = activePeer.isOnline && activeDeviceId != null;

        return BlocBuilder<StreamBrowserCubit, StreamBrowserState>(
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
                          'Zero-Copy Browser',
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
                        label: 'HTTP 206',
                        showDot: false,
                        monospace: true,
                      ),
                      SizedBox(
                        width: 48,
                        height: 48,
                        child: IconButton(
                          onPressed: isOnline
                              ? () => context
                                    .read<StreamBrowserCubit>()
                                    .loadRoots(activeDeviceId)
                              : null,
                          tooltip: 'Refresh PC shares',
                          icon: const Icon(
                            Icons.refresh_rounded,
                            size: 20,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  switch (state) {
                    StreamBrowserInitial() => const Text(
                      'Tap refresh to browse pinned PC folders and stream via HTTP 206.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                    StreamBrowserLoading() => const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                      child: Center(
                        child: CircularProgressIndicator(
                          color: AppColors.signal,
                        ),
                      ),
                    ),
                    StreamBrowserError(:final message) => Text(
                      message,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.danger,
                      ),
                    ),
                    StreamBrowserLoaded(
                      :final roots,
                      :final activeRootId,
                      :final relativePath,
                      :final entries,
                      :final peerDeviceId,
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
                          if (roots.isEmpty)
                            const Text(
                              'No folders pinned on the PC yet. Pin a folder in Mesh → HTTP 206 & Shares.',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.textMuted,
                              ),
                            )
                          else ...[
                            Wrap(
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.xs,
                              children: [
                                for (final root in roots)
                                  ChoiceChip(
                                    label: Text(
                                      root.label,
                                      style: AppTextStyles.mono(fontSize: 11.5),
                                    ),
                                    selected: root.id == activeRootId,
                                    onSelected: (_) => context
                                        .read<StreamBrowserCubit>()
                                        .selectRoot(root.id),
                                  ),
                              ],
                            ),
                            if (relativePath.isNotEmpty) ...[
                              const SizedBox(height: AppSpacing.sm),
                              Row(
                                children: [
                                  SizedBox(
                                    height: 48,
                                    child: TextButton.icon(
                                      onPressed: () => context
                                          .read<StreamBrowserCubit>()
                                          .goUp(),
                                      icon: const Icon(
                                        Icons.arrow_upward_rounded,
                                        size: 16,
                                      ),
                                      label: const Text('Up'),
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      relativePath,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyles.mono(
                                        fontSize: 11.5,
                                        color: AppColors.textMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                            const SizedBox(height: AppSpacing.sm),
                            if (entries.isEmpty)
                              const Text(
                                'Folder is empty.',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: AppColors.textMuted,
                                ),
                              )
                            else
                              for (final entry in entries.take(12)) ...[
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.md,
                                    vertical: AppSpacing.sm,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.recessed,
                                    borderRadius: BorderRadius.circular(
                                      AppRadii.lg,
                                    ),
                                    border: Border.all(color: AppColors.border),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        entry.isDir
                                            ? Icons.folder_rounded
                                            : entry.isStreamableMedia
                                            ? Icons.play_circle_outline_rounded
                                            : Icons.insert_drive_file_outlined,
                                        size: 20,
                                        color: entry.isStreamableMedia
                                            ? AppColors.signal
                                            : AppColors.textMuted,
                                      ),
                                      const SizedBox(width: AppSpacing.sm),
                                      Expanded(
                                        child: InkWell(
                                          onTap:
                                              entry.isDir &&
                                                  activeRootId != null
                                              ? () => context
                                                    .read<StreamBrowserCubit>()
                                                    .browseDirectory(
                                                      peerDeviceId:
                                                          peerDeviceId,
                                                      rootId: activeRootId,
                                                      relativePath:
                                                          entry.relativePath,
                                                    )
                                              : null,
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                entry.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: AppTextStyles.mono(
                                                  fontSize: 12,
                                                  color: AppColors.textPrimary,
                                                ),
                                              ),
                                              Text(
                                                entry.isDir
                                                    ? 'Folder'
                                                    : ByteFormatter.formatBytes(
                                                        entry.sizeBytes,
                                                      ),
                                                style: AppTextStyles.mono(
                                                  fontSize: 11,
                                                  color: AppColors.textMuted,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      if (!entry.isDir) ...[
                                        SizedBox(
                                          width: 48,
                                          height: 48,
                                          child: IconButton(
                                            tooltip: 'Copy local stream URL',
                                            icon: const Icon(
                                              Icons.link_rounded,
                                              size: 18,
                                              color: AppColors.textMuted,
                                            ),
                                            onPressed: () => context
                                                .read<StreamBrowserCubit>()
                                                .copyStreamUrl(entry),
                                          ),
                                        ),
                                        SizedBox(
                                          height: 48,
                                          child: FilledButton(
                                            onPressed: () => context
                                                .read<StreamBrowserCubit>()
                                                .openStream(entry),
                                            style: FilledButton.styleFrom(
                                              backgroundColor:
                                                  AppColors.signalTint,
                                              foregroundColor: AppColors.signal,
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      AppRadii.md,
                                                    ),
                                              ),
                                            ),
                                            child: const Text(
                                              'Stream 206',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(height: AppSpacing.xs + 2),
                              ],
                          ],
                        ],
                      ),
                  },
                  const SizedBox(height: AppSpacing.xs),
                  const Text(
                    'Zero copy · Authenticated Range streaming',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AppColors.textMuted,
                    ),
                  ),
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
