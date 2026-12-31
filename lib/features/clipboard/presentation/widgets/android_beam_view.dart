import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/protocol/protocol_constants.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../pairing/domain/entity/peer_session_status.dart';
import '../../../pairing/presentation/cubit/pairing_cubit.dart';
import '../../../pairing/presentation/cubit/pairing_state.dart';
import '../../../pairing/presentation/cubit/session_pool_cubit.dart';
import '../../../pairing/presentation/cubit/session_pool_state.dart';
import '../../../transfer/presentation/cubit/transfer_cubit.dart';
import '../../../transfer/presentation/cubit/transfer_state.dart';
import '../../../transfer/presentation/widgets/android_file_drop_section.dart';
import '../../domain/entity/beam_item.dart';
import '../../domain/entity/beam_target.dart';
import '../../domain/entity/shared_beam_draft.dart';
import '../cubit/clipboard_cubit.dart';
import '../cubit/clipboard_state.dart';
import 'beam_history_card.dart';
import 'target_picker_sheet.dart';

enum _AndroidBeamMode { clipboard, url, fileDrop }

/// Android Companion Phase 2 — Clipboard, URL Beam & Share Sheet Staging (`390x844`).
///
/// Matches the verified Stitch v5 `AndroidBeamV5` design with `>= 48dp` touch
/// targets and a calm Phase 3 preview on the File Drop tab.
class AndroidBeamView extends StatefulWidget {
  const AndroidBeamView({super.key});

  @override
  State<AndroidBeamView> createState() => _AndroidBeamViewState();
}

class _AndroidBeamViewState extends State<AndroidBeamView> {
  final TextEditingController _composerController = TextEditingController();
  _AndroidBeamMode _mode = _AndroidBeamMode.clipboard;
  int _byteCount = 0;

  @override
  void initState() {
    super.initState();
    _composerController.addListener(_onTextChanged);
    final transferState = context.read<TransferCubit>().state;
    if (transferState is TransferLoaded &&
        transferState.pendingSharedFilesDraft != null) {
      _mode = _AndroidBeamMode.fileDrop;
    }
  }

  void _onTextChanged() {
    final nextBytes = utf8.encode(_composerController.text).length;
    if (nextBytes != _byteCount) {
      setState(() => _byteCount = nextBytes);
    }
  }

  @override
  void dispose() {
    _composerController
      ..removeListener(_onTextChanged)
      ..dispose();
    super.dispose();
  }

  Future<void> _pasteFromPhone() async {
    final text = await context.read<ClipboardCubit>().readLocalClipboardText();
    if (!mounted || text == null) return;
    _composerController.text = text;
  }

  void _submitPrimary(BeamTarget target) {
    final cubit = context.read<ClipboardCubit>();
    if (_mode == _AndroidBeamMode.url) {
      cubit.beamUrl(_composerController.text, target: target);
    } else {
      cubit.beamClipboardText(_composerController.text, target: target);
    }
  }

  @override
  Widget build(BuildContext context) {
    final localName = context.select<PairingCubit, String>(
      (cubit) => cubit.state is PairingLoaded
          ? (cubit.state as PairingLoaded).localInfo.deviceName
          : 'This Phone',
    );

    return BlocSelector<SessionPoolCubit, SessionPoolState,
        ({List<PeerSessionState> sessions, String? activeId})>(
      selector: (state) => state is SessionPoolLoaded
          ? (sessions: state.sessions, activeId: state.activeTargetDeviceId)
          : (sessions: const [], activeId: null),
      builder: (context, pool) {
        return BlocSelector<ClipboardCubit, ClipboardState,
            ({
              bool isLoading,
              String? error,
              bool broadcastToAll,
              String? overrideId,
              Set<String> autoSyncIds,
              SharedBeamDraft? shareDraft,
              List<ClipboardBeamItem> history,
              String? copiedId,
              bool isBeaming,
              bool isPulling,
            })>(
          selector: (state) => switch (state) {
            ClipboardInitial() || ClipboardLoading() => (
              isLoading: true,
              error: null,
              broadcastToAll: false,
              overrideId: null,
              autoSyncIds: const {},
              shareDraft: null,
              history: const [],
              copiedId: null,
              isBeaming: false,
              isPulling: false,
            ),
            ClipboardError(:final message) => (
              isLoading: false,
              error: message,
              broadcastToAll: false,
              overrideId: null,
              autoSyncIds: const {},
              shareDraft: null,
              history: const [],
              copiedId: null,
              isBeaming: false,
              isPulling: false,
            ),
            ClipboardLoaded() => (
              isLoading: false,
              error: null,
              broadcastToAll: state.broadcastToAll,
              overrideId: state.selectedPeerIdOverride,
              autoSyncIds: state.autoSyncPeerIds,
              shareDraft: state.pendingShareDraft,
              history: state.history,
              copiedId: state.lastCopiedItemId,
              isBeaming: state.isBeaming,
              isPulling: state.isPulling,
            ),
          },
          builder: (context, clip) {
            if (clip.isLoading) {
              return const Center(
                child: CircularProgressIndicator(color: AppColors.signal),
              );
            }
            if (clip.error != null) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.xxl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        clip.error!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: AppColors.textMuted),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      SizedBox(
                        height: 48,
                        child: FilledButton(
                          onPressed: () =>
                              context.read<ClipboardCubit>().initialize(),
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

            final selectedId = clip.overrideId ?? pool.activeId;
            final selectedSession = pool.sessions
                    .where((s) => s.device.deviceId == selectedId)
                    .firstOrNull ??
                pool.sessions.firstOrNull;
            final onlineCount = pool.sessions.where((s) => s.isOnline).length;
            final targetName = clip.broadcastToAll
                ? 'All Online PCs'
                : (selectedSession?.device.deviceName ?? 'PC');
            final resolvedTarget = clip.broadcastToAll
                ? const AllOnlinePeersTarget()
                : ActivePeerTarget(
                    deviceIdOverride: selectedSession?.device.deviceId,
                  );
            final fileTargetIds = clip.broadcastToAll
                ? pool.sessions
                      .where((s) => s.isOnline)
                      .map((s) => s.device.deviceId)
                      .toList(growable: false)
                : (selectedSession != null
                      ? [selectedSession.device.deviceId]
                      : const <String>[]);
            final targetSub = clip.broadcastToAll
                ? '$onlineCount online right now'
                : selectedSession == null
                ? 'Pair a PC on Signal tab'
                : '${selectedSession.device.lastKnownHost} · ${selectedSession.isOnline ? '${selectedSession.latencyMs ?? 1} ms' : 'Offline'}';
            final autoSyncEnabled = selectedSession != null &&
                clip.autoSyncIds.contains(selectedSession.device.deviceId);
            final overLimit = _byteCount > ProtocolConstants.maxWsFrameBytes;

            return BlocListener<TransferCubit, TransferState>(
              listenWhen: (prev, curr) {
                if (curr is! TransferLoaded) return false;
                final prevDraft = prev is TransferLoaded
                    ? prev.pendingSharedFilesDraft
                    : null;
                return curr.pendingSharedFilesDraft != null &&
                    curr.pendingSharedFilesDraft != prevDraft;
              },
              listener: (context, _) {
                if (_mode != _AndroidBeamMode.fileDrop) {
                  setState(() => _mode = _AndroidBeamMode.fileDrop);
                }
              },
              child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xs,
                AppSpacing.lg,
                AppSpacing.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (clip.shareDraft != null) ...[
                    _IncomingShareBanner(
                      draft: clip.shareDraft!,
                      targetName: targetName,
                      onOpenUrl: () => context
                          .read<ClipboardCubit>()
                          .beamShareDraftUrl(target: resolvedTarget),
                      onBeamText: () => context
                          .read<ClipboardCubit>()
                          .beamShareDraftText(target: resolvedTarget),
                      onDismiss: () =>
                          context.read<ClipboardCubit>().dismissShareDraft(),
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  // Active Host Target Strip
                  LanBeamCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md + 2,
                      vertical: AppSpacing.sm + 2,
                    ),
                    borderRadius: AppRadii.xl,
                    showShadow: false,
                    child: Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: (clip.broadcastToAll
                                        ? onlineCount > 0
                                        : selectedSession?.isOnline == true)
                                    ? AppColors.signal
                                    : AppColors.textMuted,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm + 2),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                targetName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                targetSub,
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
                        if (selectedSession != null && !clip.broadcastToAll) ...[
                          SizedBox(
                            height: 48,
                            child: TextButton(
                              onPressed: () => context
                                  .read<ClipboardCubit>()
                                  .toggleAutoSyncForPeer(
                                    selectedSession.device.deviceId,
                                    !autoSyncEnabled,
                                  ),
                              style: TextButton.styleFrom(
                                foregroundColor: autoSyncEnabled
                                    ? AppColors.signal
                                    : AppColors.textMuted,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.sm,
                                ),
                              ),
                              child: Text(
                                autoSyncEnabled ? 'Auto On' : 'Auto Off',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                          const SizedBox(width: 2),
                        ],
                        SizedBox(
                          height: 48,
                          child: OutlinedButton(
                            onPressed: () => TargetPickerSheet.show(context),
                            style: OutlinedButton.styleFrom(
                              backgroundColor: AppColors.elevated,
                              foregroundColor: AppColors.pearl,
                              side: const BorderSide(color: AppColors.border),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppRadii.md,
                                ),
                              ),
                            ),
                            child: const Text('Switch'),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md + 2),
                  // Quick Beam Composer Card
                  LanBeamCard(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: AppColors.recessed,
                            borderRadius: BorderRadius.circular(AppRadii.pill),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: _ModeTabButton(
                                  label: 'Clipboard',
                                  active: _mode == _AndroidBeamMode.clipboard,
                                  onTap: () => setState(
                                    () => _mode = _AndroidBeamMode.clipboard,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: _ModeTabButton(
                                  label: 'URL',
                                  active: _mode == _AndroidBeamMode.url,
                                  onTap: () => setState(
                                    () => _mode = _AndroidBeamMode.url,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: _ModeTabButton(
                                  label: 'File Drop',
                                  active: _mode == _AndroidBeamMode.fileDrop,
                                  onTap: () => setState(
                                    () => _mode = _AndroidBeamMode.fileDrop,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        if (_mode == _AndroidBeamMode.fileDrop) ...[
                          AndroidFileDropSection(
                            targetPeerIds: fileTargetIds,
                            targetLabel: targetName,
                          ),
                        ] else ...[
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Flexible(
                                child: Text(
                                  _mode == _AndroidBeamMode.url
                                      ? 'HTTP / HTTPS URL'
                                      : 'Text payload · $_byteCount B / 64 KB',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textMuted,
                                  ),
                                ),
                              ),
                              SizedBox(
                                height: 48,
                                child: TextButton(
                                  onPressed: _pasteFromPhone,
                                  style: TextButton.styleFrom(
                                    foregroundColor: AppColors.signal,
                                  ),
                                  child: const Text('Paste'),
                                ),
                              ),
                            ],
                          ),
                          Container(
                            decoration: BoxDecoration(
                              color: AppColors.recessed,
                              borderRadius: BorderRadius.circular(AppRadii.md),
                              border: Border.all(
                                color: overLimit
                                    ? AppColors.danger
                                    : AppColors.border,
                              ),
                            ),
                            child: TextField(
                              controller: _composerController,
                              maxLines: _mode == _AndroidBeamMode.url ? 2 : 3,
                              style: AppTextStyles.mono(fontSize: 13),
                              decoration: InputDecoration(
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: const EdgeInsets.all(
                                  AppSpacing.md,
                                ),
                                hintText: _mode == _AndroidBeamMode.url
                                    ? 'https://...'
                                    : 'Paste text or command to beam…',
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          SizedBox(
                            height: 48,
                            child: FilledButton.icon(
                              onPressed: clip.isBeaming || overLimit
                                  ? null
                                  : () => _submitPrimary(resolvedTarget),
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.pearl,
                                foregroundColor: AppColors.textOnPearl,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.md,
                                  ),
                                ),
                              ),
                              icon: Icon(
                                _mode == _AndroidBeamMode.url
                                    ? Icons.open_in_new_rounded
                                    : Icons.send_rounded,
                                size: 17,
                              ),
                              label: Text(
                                _mode == _AndroidBeamMode.url
                                    ? 'Open on $targetName'
                                    : 'Beam to $targetName',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Row(
                            children: [
                              Expanded(
                                child: SizedBox(
                                  height: 48,
                                  child: OutlinedButton.icon(
                                    onPressed: clip.isPulling
                                        ? null
                                        : () => context
                                              .read<ClipboardCubit>()
                                              .pullClipboardFromPeer(
                                                peerDeviceId: selectedSession
                                                    ?.device
                                                    .deviceId,
                                              ),
                                    style: OutlinedButton.styleFrom(
                                      backgroundColor: AppColors.elevated,
                                      foregroundColor: AppColors.pearl,
                                      side: const BorderSide(
                                        color: AppColors.borderStrong,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          AppRadii.md,
                                        ),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.download_rounded,
                                      size: 17,
                                    ),
                                    label: Text(
                                      clip.isPulling
                                          ? 'Pulling…'
                                          : 'Pull Clipboard',
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              SizedBox(
                                height: 48,
                                child: TextButton(
                                  onPressed: _composerController.clear,
                                  style: TextButton.styleFrom(
                                    foregroundColor: AppColors.textMuted,
                                  ),
                                  child: const Text('Clear'),
                                ),
                              ),
                            ],
                          ),
                          if (_mode == _AndroidBeamMode.clipboard) ...[
                            const SizedBox(height: AppSpacing.sm),
                            Row(
                              children: [
                                Expanded(
                                  child: SizedBox(
                                    height: 48,
                                    child: OutlinedButton.icon(
                                      onPressed: clip.isBeaming
                                          ? null
                                          : () => context
                                                .read<ClipboardCubit>()
                                                .beamClipboardImage(
                                                  target: resolvedTarget,
                                                ),
                                      style: OutlinedButton.styleFrom(
                                        backgroundColor: AppColors.recessed,
                                        foregroundColor: AppColors.textPrimary,
                                        side: const BorderSide(
                                          color: AppColors.border,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: AppSpacing.sm,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            AppRadii.md,
                                          ),
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.content_paste_rounded,
                                        size: 16,
                                        color: AppColors.beaconCyan,
                                      ),
                                      label: const Text(
                                        'Beam Image',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 12.5),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.sm),
                                Expanded(
                                  child: SizedBox(
                                    height: 48,
                                    child: OutlinedButton.icon(
                                      onPressed: clip.isBeaming
                                          ? null
                                          : () => context
                                                .read<ClipboardCubit>()
                                                .pickAndBeamClipboardImage(
                                                  target: resolvedTarget,
                                                ),
                                      style: OutlinedButton.styleFrom(
                                        backgroundColor: AppColors.recessed,
                                        foregroundColor: AppColors.textPrimary,
                                        side: const BorderSide(
                                          color: AppColors.border,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: AppSpacing.sm,
                                        ),
                                        shape: RoundedRectangleBorder(
                                          borderRadius: BorderRadius.circular(
                                            AppRadii.md,
                                          ),
                                        ),
                                      ),
                                      icon: const Icon(
                                        Icons.add_photo_alternate_outlined,
                                        size: 16,
                                        color: AppColors.beaconCyan,
                                      ),
                                      label: const Text(
                                        'Pick Image',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(fontSize: 12.5),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            SizedBox(
                              height: 48,
                              child: OutlinedButton.icon(
                                onPressed: clip.isPulling
                                    ? null
                                    : () => context
                                          .read<ClipboardCubit>()
                                          .pullClipboardImageFromPeer(
                                            peerDeviceId:
                                                selectedSession?.device.deviceId,
                                          ),
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: AppColors.recessed,
                                  foregroundColor: AppColors.beaconCyan,
                                  side: const BorderSide(
                                    color: AppColors.beaconBorder,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(
                                      AppRadii.md,
                                    ),
                                  ),
                                ),
                                icon: const Icon(
                                  Icons.image_search_rounded,
                                  size: 16,
                                ),
                                label: Text(
                                  clip.isPulling
                                      ? 'Pulling image…'
                                      : 'Pull PC Image',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md + 2),
                  // Recent Beams Card
                  LanBeamCard(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    showShadow: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'RECENT BEAMS',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 1.2,
                                color: AppColors.textMuted,
                              ),
                            ),
                            SizedBox(
                              height: 48,
                              child: TextButton(
                                onPressed: clip.history.isEmpty
                                    ? null
                                    : () => context
                                          .read<ClipboardCubit>()
                                          .clearHistory(),
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.danger,
                                ),
                                child: const Text('Clear'),
                              ),
                            ),
                          ],
                        ),
                        if (clip.history.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: AppSpacing.lg,
                            ),
                            child: Text(
                              'No beams yet. Memory-only history clears when LanBeam closes.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.textMuted,
                              ),
                            ),
                          )
                        else
                          for (final item in clip.history) ...[
                            BeamHistoryCard(
                              item: item,
                              localDeviceName: localName,
                              isCopied: clip.copiedId == item.id,
                              compact: true,
                              onCopy: () => context
                                  .read<ClipboardCubit>()
                                  .copyHistoryItem(item),
                              onOpenUrl: () => context
                                  .read<ClipboardCubit>()
                                  .openUrlLocally(item.content),
                              onRebeam: () => context
                                  .read<ClipboardCubit>()
                                  .rebeamHistoryItem(
                                    item,
                                    target: resolvedTarget,
                                  ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                          ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
          },
        );
      },
    );
  }
}

class _ModeTabButton extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ModeTabButton({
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
              fontSize: 12,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? AppColors.textPrimary : AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _IncomingShareBanner extends StatelessWidget {
  final SharedBeamDraft draft;
  final String targetName;
  final VoidCallback onOpenUrl;
  final VoidCallback onBeamText;
  final VoidCallback onDismiss;

  const _IncomingShareBanner({
    required this.draft,
    required this.targetName,
    required this.onOpenUrl,
    required this.onBeamText,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.beaconTint,
        borderRadius: BorderRadius.circular(AppRadii.xl),
        border: Border.all(color: AppColors.beaconBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.share_rounded,
                size: 16,
                color: AppColors.beaconCyan,
              ),
              const SizedBox(width: AppSpacing.sm),
              const Expanded(
                child: Text(
                  'Shared to LanBeam',
                  style: TextStyle(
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
                  onPressed: onDismiss,
                  tooltip: 'Dismiss shared item',
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
          Text(
            draft.detectedUrl ?? draft.text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyles.mono(fontSize: 12),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              if (draft.hasValidUrl)
                SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: onOpenUrl,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.pearl,
                      foregroundColor: AppColors.textOnPearl,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                      ),
                    ),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text('Open on $targetName'),
                  ),
                ),
              SizedBox(
                height: 48,
                child: OutlinedButton.icon(
                  onPressed: onBeamText,
                  style: OutlinedButton.styleFrom(
                    backgroundColor: AppColors.elevated,
                    foregroundColor: AppColors.pearl,
                    side: const BorderSide(color: AppColors.borderStrong),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.md),
                    ),
                  ),
                  icon: const Icon(Icons.content_paste_go_rounded, size: 16),
                  label: const Text('Beam Clipboard'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
