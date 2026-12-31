import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../domain/entity/shared_files_draft.dart';
import '../../domain/entity/transfer_item.dart';
import '../cubit/transfer_cubit.dart';
import '../cubit/transfer_state.dart';
import 'transfer_item_card.dart';

/// Embedded File Drop panel inside Android Companion's `Beam` tab.
class AndroidFileDropSection extends StatelessWidget {
  final List<String> targetPeerIds;
  final String targetLabel;

  const AndroidFileDropSection({
    super.key,
    required this.targetPeerIds,
    required this.targetLabel,
  });

  @override
  Widget build(BuildContext context) {
    return BlocSelector<TransferCubit, TransferState,
        ({
          bool isLoading,
          String? error,
          List<TransferItem> transfers,
          String downloadDir,
          SharedFilesDraft? shareDraft,
          bool isPicking,
        })>(
      selector: (state) => switch (state) {
        TransferInitial() || TransferLoading() => (
          isLoading: true,
          error: null,
          transfers: const [],
          downloadDir: '',
          shareDraft: null,
          isPicking: false,
        ),
        TransferError(:final message) => (
          isLoading: false,
          error: message,
          transfers: const [],
          downloadDir: '',
          shareDraft: null,
          isPicking: false,
        ),
        TransferLoaded() => (
          isLoading: false,
          error: null,
          transfers: state.transfers,
          downloadDir: state.downloadDirectory,
          shareDraft: state.pendingSharedFilesDraft,
          isPicking: state.isPicking,
        ),
      },
      builder: (context, data) {
        if (data.isLoading) {
          return const Padding(
            padding: EdgeInsets.all(AppSpacing.xl),
            child: Center(
              child: CircularProgressIndicator(color: AppColors.signal),
            ),
          );
        }
        if (data.error != null) {
          return Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Text(
              data.error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.danger),
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (data.shareDraft != null) ...[
              Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: AppColors.beaconTint,
                  borderRadius: BorderRadius.circular(AppRadii.lg),
                  border: Border.all(color: AppColors.beaconBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.photo_library_outlined,
                          size: 16,
                          color: AppColors.beaconCyan,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '${data.shareDraft!.filePaths.length} shared file${data.shareDraft!.filePaths.length == 1 ? '' : 's'} ready',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 48,
                          height: 48,
                          child: IconButton(
                            onPressed: () => context
                                .read<TransferCubit>()
                                .dismissSharedFilesDraft(),
                            tooltip: 'Dismiss shared files',
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 18,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    SizedBox(
                      height: 48,
                      child: FilledButton.icon(
                        onPressed: () => context
                            .read<TransferCubit>()
                            .sendSharedFilesDraft(targetPeerIds: targetPeerIds),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.pearl,
                          foregroundColor: AppColors.textOnPearl,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadii.md),
                          ),
                        ),
                        icon: const Icon(Icons.send_rounded, size: 16),
                        label: Text(
                          'Send to $targetLabel',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: FilledButton.icon(
                      onPressed: data.isPicking
                          ? null
                          : () => context
                                .read<TransferCubit>()
                                .pickAndSendFiles(targetPeerIds: targetPeerIds),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.pearl,
                        foregroundColor: AppColors.textOnPearl,
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                        ),
                      ),
                      icon: const Icon(Icons.upload_file_rounded, size: 18),
                      label: const Text(
                        'Pick Files',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: OutlinedButton.icon(
                      onPressed: data.isPicking
                          ? null
                          : () => context
                                .read<TransferCubit>()
                                .pickAndSendFolder(
                                  targetPeerIds: targetPeerIds,
                                ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.elevated,
                        foregroundColor: AppColors.pearl,
                        side: const BorderSide(color: AppColors.borderStrong),
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                        ),
                      ),
                      icon: const Icon(Icons.folder_open_rounded, size: 18),
                      label: const Text(
                        'Pick Folder',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                const Text(
                  'Save: ',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textMuted),
                ),
                Expanded(
                  child: Text(
                    data.downloadDir.isEmpty
                        ? 'Download/LanBeam'
                        : data.downloadDir,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.mono(
                      fontSize: 11,
                      color: AppColors.textMuted,
                    ),
                  ),
                ),
                SizedBox(
                  height: 48,
                  child: TextButton(
                    onPressed: () => context
                        .read<TransferCubit>()
                        .changeDownloadDirectory(),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.signal,
                    ),
                    child: const Text('Change'),
                  ),
                ),
              ],
            ),
            if (data.transfers.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: Text(
                  'No transfers yet. Files stream directly over TLS 1.3 and auto-save to Download/LanBeam/.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: AppColors.textMuted),
                ),
              )
            else
              for (final item in data.transfers) ...[
                const SizedBox(height: AppSpacing.sm),
                TransferItemCard(
                  item: item,
                  compact: true,
                  onCancel: () => context.read<TransferCubit>().cancelTransfer(
                    batchId: item.batchId,
                    peerDeviceId: item.peerDeviceId,
                    fileId: item.fileId,
                  ),
                  onResume: item.status == TransferStatus.paused &&
                          item.resumable
                      ? () => context.read<TransferCubit>().resumeTransfer(
                          batchId: item.batchId,
                          peerDeviceId: item.peerDeviceId,
                          fileId: item.fileId,
                        )
                      : null,
                  onOpen: item.savedPath != null
                      ? () => context
                            .read<TransferCubit>()
                            .openFile(item.savedPath!)
                      : null,
                  onShowInFolder: item.savedPath != null
                      ? () => context
                            .read<TransferCubit>()
                            .showInFolder(item.savedPath!)
                      : null,
                ),
              ],
          ],
        );
      },
    );
  }
}
