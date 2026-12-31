import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/byte_formatter.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../domain/entity/incoming_transfer_offer.dart';
import '../../domain/entity/transfer_item.dart';
import '../cubit/transfer_cubit.dart';
import '../cubit/transfer_state.dart';
import 'transfer_item_card.dart';

/// Windows Hub Phase 3 — Streaming File Drop & Transfer Pipeline (`1440x900`).
///
/// Matches the verified Stitch v5 `WindowsFileDropV5` blueprint with
/// `DropTarget` drag-hover highlighting, multi-PC parallel target selection,
/// incoming offer `Accept` / `Decline`, live progress telemetry, and
/// configurable save folder footer.
class WindowsFileDropView extends StatefulWidget {
  const WindowsFileDropView({super.key});

  @override
  State<WindowsFileDropView> createState() => _WindowsFileDropViewState();
}

class _WindowsFileDropViewState extends State<WindowsFileDropView> {
  bool _isDragging = false;

  List<String> _resolveTargetIds(
    List<PeerSessionState> sessions,
    Set<String> selectedIds,
    bool sendToAllOnline,
    String? activeId,
  ) {
    final onlineIds = sessions
        .where((s) => s.isOnline)
        .map((s) => s.device.deviceId)
        .toList(growable: false);
    if (sendToAllOnline) return onlineIds;
    final selectedOnline = selectedIds
        .where(onlineIds.contains)
        .toList(growable: false);
    if (selectedOnline.isNotEmpty) return selectedOnline;
    if (activeId != null && onlineIds.contains(activeId)) return [activeId];
    return onlineIds.isEmpty ? const [] : [onlineIds.first];
  }

  @override
  Widget build(BuildContext context) {
    return BlocSelector<TransferCubit, TransferState,
        ({bool isLoading, String? error})>(
      selector: (state) => switch (state) {
        TransferInitial() ||
        TransferLoading() => (isLoading: true, error: null),
        TransferError(:final message) => (isLoading: false, error: message),
        TransferLoaded() => (isLoading: false, error: null),
      },
      builder: (context, status) {
        if (status.isLoading) {
          return const Center(
            child: CircularProgressIndicator(color: AppColors.signal),
          );
        }
        if (status.error != null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  status.error!,
                  style: const TextStyle(color: AppColors.textMuted),
                ),
                const SizedBox(height: AppSpacing.md),
                SizedBox(
                  height: 44,
                  child: FilledButton(
                    onPressed: () => context.read<TransferCubit>().initialize(),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.pearl,
                      foregroundColor: AppColors.textOnPearl,
                    ),
                    child: const Text('Retry'),
                  ),
                ),
              ],
            ),
          );
        }

        return BlocSelector<SessionPoolCubit, SessionPoolState,
            ({List<PeerSessionState> sessions, String? activeId})>(
          selector: (state) => state is SessionPoolLoaded
              ? (sessions: state.sessions, activeId: state.activeTargetDeviceId)
              : (sessions: const [], activeId: null),
          builder: (context, pool) {
            return BlocSelector<TransferCubit, TransferState,
                ({
                  List<TransferItem> transfers,
                  List<IncomingTransferOffer> offers,
                  String downloadDir,
                  Set<String> selectedIds,
                  bool sendToAll,
                  bool isPicking,
                  double peakSpeedBps,
                })>(
              selector: (state) => state is TransferLoaded
                  ? (
                      transfers: state.transfers,
                      offers: state.incomingOffers,
                      downloadDir: state.downloadDirectory,
                      selectedIds: state.selectedTargetPeerIds,
                      sendToAll: state.sendToAllOnline,
                      isPicking: state.isPicking,
                      peakSpeedBps: state.peakSpeedBps,
                    )
                  : (
                      transfers: const [],
                      offers: const [],
                      downloadDir: '',
                      selectedIds: const {},
                      sendToAll: false,
                      isPicking: false,
                      peakSpeedBps: 0,
                    ),
              builder: (context, data) {
                final targetIds = _resolveTargetIds(
                  pool.sessions,
                  data.selectedIds,
                  data.sendToAll,
                  pool.activeId,
                );

                return LayoutBuilder(
                  builder: (context, constraints) {
                    final isWide =
                        constraints.maxWidth >= 1140 &&
                        constraints.maxHeight >= 540;

                    final dropPanel = _DropZonePanel(
                      sessions: pool.sessions,
                      activeId: pool.activeId,
                      selectedIds: data.selectedIds,
                      sendToAll: data.sendToAll,
                      isPicking: data.isPicking,
                      isDragging: _isDragging,
                      peakSpeedBps: data.peakSpeedBps,
                      expandZone: isWide,
                      onDragChanged: (dragging) {
                        if (_isDragging != dragging) {
                          setState(() => _isDragging = dragging);
                        }
                      },
                      onFilesDropped: (paths) => context
                          .read<TransferCubit>()
                          .sendDroppedFilePaths(
                            filePaths: paths,
                            targetPeerIds: targetIds,
                          ),
                      onChooseFiles: () => context
                          .read<TransferCubit>()
                          .pickAndSendFiles(targetPeerIds: targetIds),
                      onChooseFolder: () => context
                          .read<TransferCubit>()
                          .pickAndSendFolder(targetPeerIds: targetIds),
                    );

                    final pipelinePanel = _TransferPipelinePanel(
                      transfers: data.transfers,
                      offers: data.offers,
                      downloadDir: data.downloadDir,
                      expandList: isWide,
                    );

                    if (!isWide) {
                      return SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xxl,
                          vertical: AppSpacing.md,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            dropPanel,
                            const SizedBox(height: AppSpacing.xl),
                            pipelinePanel,
                          ],
                        ),
                      );
                    }

                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xxl + 4,
                        vertical: AppSpacing.md,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(flex: 5, child: dropPanel),
                          const SizedBox(width: AppSpacing.xxl),
                          Expanded(flex: 7, child: pipelinePanel),
                        ],
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

class _DropZonePanel extends StatelessWidget {
  final List<PeerSessionState> sessions;
  final String? activeId;
  final Set<String> selectedIds;
  final bool sendToAll;
  final bool isPicking;
  final bool isDragging;
  final double peakSpeedBps;
  final bool expandZone;
  final ValueChanged<bool> onDragChanged;
  final ValueChanged<List<String>> onFilesDropped;
  final VoidCallback onChooseFiles;
  final VoidCallback onChooseFolder;

  const _DropZonePanel({
    required this.sessions,
    required this.activeId,
    required this.selectedIds,
    required this.sendToAll,
    required this.isPicking,
    required this.isDragging,
    required this.peakSpeedBps,
    required this.expandZone,
    required this.onDragChanged,
    required this.onFilesDropped,
    required this.onChooseFiles,
    required this.onChooseFolder,
  });

  @override
  Widget build(BuildContext context) {
    final speedText = peakSpeedBps > 0
        ? ByteFormatter.formatSpeed(peakSpeedBps)
        : 'LAN Speed';

    final dropArea = DropTarget(
      onDragEntered: (_) => onDragChanged(true),
      onDragExited: (_) => onDragChanged(false),
      onDragDone: (details) {
        onDragChanged(false);
        final paths = details.files
            .map((f) => f.path)
            .where((p) => p.trim().isNotEmpty)
            .toList(growable: false);
        if (paths.isNotEmpty) {
          onFilesDropped(paths);
        }
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: 220),
        padding: const EdgeInsets.all(AppSpacing.xxl),
        decoration: BoxDecoration(
          color: isDragging ? AppColors.signalTint : AppColors.recessed,
          borderRadius: BorderRadius.circular(AppRadii.xxl),
          border: Border.all(
            color: isDragging ? AppColors.signal : AppColors.borderStrong,
            width: isDragging ? 1.6 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: AppColors.glass,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.signalBorder),
              ),
              child: const Icon(
                Icons.upload_rounded,
                size: 26,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              isDragging
                  ? 'Release to stream files'
                  : 'Drop files or folders to beam',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Zero-RAM streaming over TLS 1.3 with live SHA-256 verification',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
            ),
            const SizedBox(height: AppSpacing.xl),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: AppSpacing.md,
              runSpacing: AppSpacing.sm,
              children: [
                SizedBox(
                  height: 44,
                  child: FilledButton(
                    onPressed: isPicking ? null : onChooseFiles,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.pearl,
                      foregroundColor: AppColors.textOnPearl,
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.xl,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: const Text(
                      'Choose Files',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                SizedBox(
                  height: 44,
                  child: OutlinedButton(
                    onPressed: isPicking ? null : onChooseFolder,
                    style: OutlinedButton.styleFrom(
                      backgroundColor: AppColors.elevated,
                      foregroundColor: AppColors.pearl,
                      side: const BorderSide(color: AppColors.border),
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.lg,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    child: const Text('Send Folder'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );

    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xxl),
      child: Column(
        mainAxisSize: expandZone ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Streaming File Drop',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.3,
                      ),
                    ),
                    SizedBox(height: 2),
                    Text(
                      'Direct chunked LAN pipe · Zero cloud staging',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              StatusPill.success(
                label: 'TLS 1.3',
                showDot: false,
                monospace: true,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              color: AppColors.recessed,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: Border.all(color: AppColors.border),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final session in sessions) ...[
                    _TargetSelectChip(
                      label: session.device.deviceName,
                      isOnline: session.isOnline,
                      selected:
                          !sendToAll &&
                          (selectedIds.contains(session.device.deviceId) ||
                              (selectedIds.isEmpty &&
                                  session.device.deviceId == activeId)),
                      onTap: () => context
                          .read<TransferCubit>()
                          .toggleTargetPeer(session.device.deviceId),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  _TargetSelectChip(
                    label: 'All Online',
                    isOnline: sessions.any((s) => s.isOnline),
                    selected: sendToAll,
                    onTap: () => context
                        .read<TransferCubit>()
                        .setSendToAllOnline(!sendToAll),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          if (expandZone) Expanded(child: dropArea) else dropArea,
          const SizedBox(height: AppSpacing.lg),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: AppColors.recessed,
              borderRadius: BorderRadius.circular(AppRadii.md),
              border: Border.all(color: AppColors.border),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _TelemetryItem(
                  label: 'Throughput',
                  value: speedText,
                  valueColor: AppColors.signal,
                ),
                _TelemetryItem(
                  label: 'RAM Footprint',
                  value: '< 4 MB',
                  valueColor: AppColors.textPrimary,
                ),
                _TelemetryItem(
                  label: 'Integrity',
                  value: 'SHA-256',
                  valueColor: AppColors.textPrimary,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TransferPipelinePanel extends StatelessWidget {
  final List<TransferItem> transfers;
  final List<IncomingTransferOffer> offers;
  final String downloadDir;
  final bool expandList;

  const _TransferPipelinePanel({
    required this.transfers,
    required this.offers,
    required this.downloadDir,
    required this.expandList,
  });

  @override
  Widget build(BuildContext context) {
    final activeCount = transfers.where((t) => t.isActive).length;
    final completedCount = transfers
        .where((t) => t.status == TransferStatus.completed)
        .length;

    final listContent = (offers.isEmpty && transfers.isEmpty)
        ? const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.xxxl),
            child: Text(
              'No active transfers.\nDrop files or send photos/APKs from your phone to stream directly over LAN.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.textMuted,
                height: 1.5,
              ),
            ),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final offer in offers) ...[
                _IncomingOfferCard(
                  offer: offer,
                  onAccept: () =>
                      context.read<TransferCubit>().acceptOffer(offer.batchId),
                  onDecline: () =>
                      context.read<TransferCubit>().declineOffer(offer.batchId),
                ),
                const SizedBox(height: AppSpacing.md),
              ],
              for (final item in transfers) ...[
                TransferItemCard(
                  item: item,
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
                const SizedBox(height: AppSpacing.md),
              ],
            ],
          );

    return LanBeamCard(
      padding: const EdgeInsets.all(AppSpacing.xxl),
      child: Column(
        mainAxisSize: expandList ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Transfer Pipeline',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$activeCount active · ${offers.length} incoming · $completedCount completed',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (completedCount > 0)
                SizedBox(
                  height: 44,
                  child: TextButton(
                    onPressed: () =>
                        context.read<TransferCubit>().clearCompleted(),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textMuted,
                    ),
                    child: const Text('Clear Done'),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (expandList)
            Expanded(child: SingleChildScrollView(child: listContent))
          else
            listContent,
          const Padding(
            padding: EdgeInsets.only(top: AppSpacing.md),
            child: Divider(color: AppColors.border, height: 1),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              const Text(
                'Save to: ',
                style: TextStyle(fontSize: 12, color: AppColors.textMuted),
              ),
              Expanded(
                child: Text(
                  downloadDir.isEmpty ? 'Downloads/LanBeam' : downloadDir,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.mono(fontSize: 12),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(
                height: 44,
                child: OutlinedButton(
                  onPressed: () =>
                      context.read<TransferCubit>().changeDownloadDirectory(),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppColors.elevated,
                    foregroundColor: AppColors.textPrimary,
                    side: const BorderSide(color: AppColors.border),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  child: const Text('Change Folder'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _IncomingOfferCard extends StatelessWidget {
  final IncomingTransferOffer offer;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  const _IncomingOfferCard({
    required this.offer,
    required this.onAccept,
    required this.onDecline,
  });

  @override
  Widget build(BuildContext context) {
    final previewNames = offer.files.take(2).map((f) => f.name).join(', ');
    final moreSuffix = offer.files.length > 2
        ? ', +${offer.files.length - 2} more'
        : '';

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: AppColors.beaconTint,
        borderRadius: BorderRadius.circular(AppRadii.xl),
        border: Border.all(color: AppColors.beaconBorder),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.sm,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      '${offer.peerDeviceName} wants to send ${offer.files.length} item${offer.files.length == 1 ? '' : 's'}',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  StatusPill.beacon(
                    label: ByteFormatter.formatBytes(offer.totalBytes),
                    showDot: false,
                    monospace: true,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '$previewNames$moreSuffix',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.mono(
                  fontSize: 11.5,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 44,
                child: FilledButton(
                  onPressed: onAccept,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.pearl,
                    foregroundColor: AppColors.textOnPearl,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  child: const Text('Accept'),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              SizedBox(
                height: 44,
                child: TextButton(
                  onPressed: onDecline,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.danger,
                  ),
                  child: const Text('Decline'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TargetSelectChip extends StatelessWidget {
  final String label;
  final bool isOnline;
  final bool selected;
  final VoidCallback onTap;

  const _TargetSelectChip({
    required this.label,
    required this.isOnline,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.signalTint : AppColors.elevated,
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.sm),
        onTap: onTap,
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.sm),
            border: Border.all(
              color: selected ? AppColors.signalBorder : AppColors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: isOnline ? AppColors.signal : AppColors.textMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? AppColors.textPrimary : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TelemetryItem extends StatelessWidget {
  final String label;
  final String value;
  final Color valueColor;

  const _TelemetryItem({
    required this.label,
    required this.value,
    required this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11.5, color: AppColors.textMuted),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: AppTextStyles.mono(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: valueColor,
          ),
        ),
      ],
    );
  }
}
