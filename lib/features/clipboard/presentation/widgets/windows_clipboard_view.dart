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
import '../../domain/entity/beam_item.dart';
import '../../domain/entity/beam_target.dart';
import '../cubit/clipboard_cubit.dart';
import '../cubit/clipboard_state.dart';
import 'beam_history_card.dart';

/// Windows Hub Phase 2 — Clipboard Beam & Quick URL Links (`1440x900`).
///
/// Matches the verified Stitch v5 `WindowsClipboardV5` layout with a balanced
/// 2-column smoked-glass stage and responsive stacked fallback below 980px.
class WindowsClipboardView extends StatefulWidget {
  const WindowsClipboardView({super.key});

  @override
  State<WindowsClipboardView> createState() => _WindowsClipboardViewState();
}

class _WindowsClipboardViewState extends State<WindowsClipboardView> {
  final TextEditingController _textController = TextEditingController();
  final TextEditingController _urlController = TextEditingController();
  int _byteCount = 0;

  @override
  void initState() {
    super.initState();
    _textController.addListener(_onTextChanged);
  }

  void _onTextChanged() {
    final nextBytes = utf8.encode(_textController.text).length;
    if (nextBytes != _byteCount) {
      setState(() => _byteCount = nextBytes);
    }
  }

  @override
  void dispose() {
    _textController
      ..removeListener(_onTextChanged)
      ..dispose();
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _pasteFromLocalPc() async {
    final text = await context.read<ClipboardCubit>().readLocalClipboardText();
    if (!mounted || text == null) return;
    _textController.text = text;
  }

  void _clearComposer() {
    _textController.clear();
  }

  @override
  Widget build(BuildContext context) {
    return BlocSelector<ClipboardCubit, ClipboardState,
        ({bool isLoading, String? error})>(
      selector: (state) => switch (state) {
        ClipboardInitial() ||
        ClipboardLoading() => (isLoading: true, error: null),
        ClipboardError(:final message) => (isLoading: false, error: message),
        ClipboardLoaded() => (isLoading: false, error: null),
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
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final isWide =
                constraints.maxWidth >= 1140 && constraints.maxHeight >= 540;
            final composerPanel = _ClipboardComposerPanel(
              textController: _textController,
              urlController: _urlController,
              byteCount: _byteCount,
              expandEditor: isWide,
              onPaste: _pasteFromLocalPc,
              onClear: _clearComposer,
            );
            const historyPanel = _RecentBeamsPanel();

            if (!isWide) {
              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xxl,
                  vertical: AppSpacing.md,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    composerPanel,
                    const SizedBox(height: AppSpacing.xl),
                    const SizedBox(height: 480, child: historyPanel),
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
                  Expanded(child: composerPanel),
                  const SizedBox(width: AppSpacing.xxl),
                  const Expanded(child: historyPanel),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _ClipboardComposerPanel extends StatelessWidget {
  final TextEditingController textController;
  final TextEditingController urlController;
  final int byteCount;
  final bool expandEditor;
  final VoidCallback onPaste;
  final VoidCallback onClear;

  const _ClipboardComposerPanel({
    required this.textController,
    required this.urlController,
    required this.byteCount,
    required this.expandEditor,
    required this.onPaste,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return BlocSelector<SessionPoolCubit, SessionPoolState,
        ({List<PeerSessionState> sessions, String? activeId})>(
      selector: (state) => state is SessionPoolLoaded
          ? (sessions: state.sessions, activeId: state.activeTargetDeviceId)
          : (sessions: const [], activeId: null),
      builder: (context, pool) {
        return BlocSelector<ClipboardCubit, ClipboardState,
            ({
              bool broadcastToAll,
              String? overrideId,
              Set<String> autoSyncIds,
              bool isBeaming,
              bool isPulling,
            })>(
          selector: (state) => state is ClipboardLoaded
              ? (
                  broadcastToAll: state.broadcastToAll,
                  overrideId: state.selectedPeerIdOverride,
                  autoSyncIds: state.autoSyncPeerIds,
                  isBeaming: state.isBeaming,
                  isPulling: state.isPulling,
                )
              : (
                  broadcastToAll: false,
                  overrideId: null,
                  autoSyncIds: const {},
                  isBeaming: false,
                  isPulling: false,
                ),
          builder: (context, clip) {
            final selectedId = clip.overrideId ?? pool.activeId;
            final selectedSession = pool.sessions
                    .where((s) => s.device.deviceId == selectedId)
                    .firstOrNull ??
                pool.sessions.firstOrNull;
            final targetLabel = clip.broadcastToAll
                ? 'All Online'
                : (selectedSession?.device.deviceName ?? 'Phone');
            final resolvedTarget = clip.broadcastToAll
                ? const AllOnlinePeersTarget()
                : ActivePeerTarget(
                    deviceIdOverride: selectedSession?.device.deviceId,
                  );
            final autoSyncEnabled = selectedSession != null &&
                clip.autoSyncIds.contains(selectedSession.device.deviceId);
            final overLimit = byteCount > ProtocolConstants.maxWsFrameBytes;

            final editorField = Container(
              height: expandEditor ? null : 180,
              constraints: const BoxConstraints(minHeight: 140),
              decoration: BoxDecoration(
                color: AppColors.recessed,
                borderRadius: BorderRadius.circular(AppRadii.xl),
                border: Border.all(
                  color: overLimit ? AppColors.danger : AppColors.border,
                ),
              ),
              child: TextField(
                controller: textController,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                style: AppTextStyles.mono(fontSize: 13.5),
                decoration: const InputDecoration(
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.all(AppSpacing.lg),
                  hintText:
                      'Type or paste text, terminal commands, or links to beam…',
                ),
              ),
            );

            return LanBeamCard(
              padding: const EdgeInsets.all(AppSpacing.xxl),
              child: Column(
                mainAxisSize: expandEditor
                    ? MainAxisSize.max
                    : MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Clipboard Beam',
                              style: TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                                letterSpacing: -0.3,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'Instant UTF-8 text & deep-link relay over TLS 1.3',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      SizedBox(
                        height: 44,
                        child: OutlinedButton.icon(
                          onPressed: selectedSession == null
                              ? null
                              : () => context
                                    .read<ClipboardCubit>()
                                    .toggleAutoSyncForPeer(
                                      selectedSession.device.deviceId,
                                      !autoSyncEnabled,
                                    ),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: autoSyncEnabled
                                ? AppColors.signalTint
                                : AppColors.elevated,
                            foregroundColor: autoSyncEnabled
                                ? AppColors.signal
                                : AppColors.textMuted,
                            side: BorderSide(
                              color: autoSyncEnabled
                                  ? AppColors.signalBorder
                                  : AppColors.border,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadii.md),
                            ),
                          ),
                          icon: Icon(
                            Icons.circle,
                            size: 8,
                            color: autoSyncEnabled
                                ? AppColors.signal
                                : AppColors.textMuted,
                          ),
                          label: Text(
                            autoSyncEnabled ? 'Auto-Sync: On' : 'Auto-Sync: Off',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.sm,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.recessed,
                      borderRadius: BorderRadius.circular(AppRadii.md),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Row(
                      children: [
                        const Text(
                          'Target:',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textMuted,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (final session in pool.sessions) ...[
                                  _TargetChip(
                                    label: session.device.deviceName,
                                    latencyLabel: session.isOnline
                                        ? '${session.latencyMs ?? 1} ms'
                                        : null,
                                    isOnline: session.isOnline,
                                    selected:
                                        !clip.broadcastToAll &&
                                        selectedSession?.device.deviceId ==
                                            session.device.deviceId,
                                    onTap: () => context
                                        .read<ClipboardCubit>()
                                        .selectPeerOverride(
                                          session.device.deviceId,
                                        ),
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                ],
                                _TargetChip(
                                  label: 'All Online',
                                  isOnline: pool.sessions.any(
                                    (s) => s.isOnline,
                                  ),
                                  selected: clip.broadcastToAll,
                                  onTap: () => context
                                      .read<ClipboardCubit>()
                                      .setBroadcastToAll(true),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(
                          'Max 64 KB',
                          style: AppTextStyles.mono(
                            fontSize: 11.5,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Payload buffer',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.textMuted,
                        ),
                      ),
                      Text(
                        '$byteCount B / 64 KB',
                        style: AppTextStyles.mono(
                          fontSize: 11.5,
                          color: overLimit
                              ? AppColors.danger
                              : AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  if (expandEditor) Expanded(child: editorField) else editorField,
                  const SizedBox(height: AppSpacing.md),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            height: 44,
                            child: OutlinedButton(
                              onPressed: onPaste,
                              style: OutlinedButton.styleFrom(
                                backgroundColor: AppColors.elevated,
                                foregroundColor: AppColors.textPrimary,
                                side: const BorderSide(color: AppColors.border),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.md,
                                  ),
                                ),
                              ),
                              child: const Text('Paste from PC'),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          SizedBox(
                            height: 44,
                            child: OutlinedButton(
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
                                foregroundColor: AppColors.textPrimary,
                                side: const BorderSide(color: AppColors.border),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.md,
                                  ),
                                ),
                              ),
                              child: clip.isPulling
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: AppColors.signal,
                                      ),
                                    )
                                  : const Text('Pull'),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          SizedBox(
                            height: 44,
                            child: TextButton(
                              onPressed: onClear,
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.textMuted,
                              ),
                              child: const Text('Clear'),
                            ),
                          ),
                        ],
                      ),
                      Container(
                        height: 44,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          boxShadow: const [
                            BoxShadow(
                              color: AppColors.pearlGlow,
                              blurRadius: 18,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: FilledButton.icon(
                          onPressed: clip.isBeaming || overLimit
                              ? null
                              : () => context
                                    .read<ClipboardCubit>()
                                    .beamClipboardText(
                                      textController.text,
                                      target: resolvedTarget,
                                    ),
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.pearl,
                            foregroundColor: AppColors.textOnPearl,
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.lg + 2,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadii.md),
                            ),
                          ),
                          icon: const Icon(Icons.send_rounded, size: 16),
                          label: Text(
                            'Beam to $targetLabel',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
                    child: Divider(color: AppColors.border, height: 1),
                  ),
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
                      const SizedBox(width: AppSpacing.sm),
                      const Expanded(
                        child: Text(
                          'Quick URL & Deep-Link Beam',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      const Flexible(
                        child: Text(
                          'Opens directly in mobile browser',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: TextField(
                            controller: urlController,
                            style: AppTextStyles.mono(fontSize: 12.5),
                            decoration: const InputDecoration(
                              hintText: 'https://example.com/...',
                            ),
                            onSubmitted: (value) => context
                                .read<ClipboardCubit>()
                                .beamUrl(value, target: resolvedTarget),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm + 2),
                      SizedBox(
                        height: 44,
                        child: OutlinedButton.icon(
                          onPressed: clip.isBeaming
                              ? null
                              : () => context.read<ClipboardCubit>().beamUrl(
                                  urlController.text,
                                  target: resolvedTarget,
                                ),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: AppColors.beaconTint,
                            foregroundColor: AppColors.textPrimary,
                            side: const BorderSide(
                              color: AppColors.beaconBorder,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.lg,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadii.md),
                            ),
                          ),
                          icon: const Icon(
                            Icons.open_in_new_rounded,
                            size: 16,
                            color: AppColors.beaconCyan,
                          ),
                          label: const Text(
                            'Open on Phone',
                            style: TextStyle(fontWeight: FontWeight.w500),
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
      },
    );
  }
}

class _TargetChip extends StatelessWidget {
  final String label;
  final String? latencyLabel;
  final bool isOnline;
  final bool selected;
  final VoidCallback onTap;

  const _TargetChip({
    required this.label,
    required this.isOnline,
    required this.selected,
    required this.onTap,
    this.latencyLabel,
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
              if (latencyLabel != null) ...[
                const SizedBox(width: 6),
                Text(
                  latencyLabel!,
                  style: AppTextStyles.mono(
                    fontSize: 11,
                    color: AppColors.signal,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RecentBeamsPanel extends StatelessWidget {
  const _RecentBeamsPanel();

  @override
  Widget build(BuildContext context) {
    final localName = context.select<PairingCubit, String>(
      (cubit) => cubit.state is PairingLoaded
          ? (cubit.state as PairingLoaded).localInfo.deviceName
          : 'This PC',
    );

    return BlocSelector<ClipboardCubit, ClipboardState,
        ({
          BeamHistoryFilter filter,
          List<ClipboardBeamItem> items,
          String? copiedId,
          int totalCount,
        })>(
      selector: (state) => state is ClipboardLoaded
          ? (
              filter: state.historyFilter,
              items: state.filteredHistory,
              copiedId: state.lastCopiedItemId,
              totalCount: state.history.length,
            )
          : (
              filter: BeamHistoryFilter.all,
              items: const <ClipboardBeamItem>[],
              copiedId: null,
              totalCount: 0,
            ),
      builder: (context, history) {
        final typedItems = history.items;

        return LanBeamCard(
          padding: const EdgeInsets.all(AppSpacing.xxl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.sm,
                children: [
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Recent Beams',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                          letterSpacing: -0.3,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Bidirectional session feed',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: AppColors.recessed,
                      borderRadius: BorderRadius.circular(AppRadii.pill),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _FilterPill(
                          label: 'All',
                          active: history.filter == BeamHistoryFilter.all,
                          onTap: () => context
                              .read<ClipboardCubit>()
                              .setHistoryFilter(BeamHistoryFilter.all),
                        ),
                        _FilterPill(
                          label: 'Incoming',
                          active: history.filter == BeamHistoryFilter.incoming,
                          onTap: () => context
                              .read<ClipboardCubit>()
                              .setHistoryFilter(BeamHistoryFilter.incoming),
                        ),
                        _FilterPill(
                          label: 'Links',
                          active: history.filter == BeamHistoryFilter.links,
                          onTap: () => context
                              .read<ClipboardCubit>()
                              .setHistoryFilter(BeamHistoryFilter.links),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              Expanded(
                child: typedItems.isEmpty
                    ? const Center(
                        child: Text(
                          'No clipboard or URL beams yet in this session.\nItems stay in memory only and clear on exit.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppColors.textMuted,
                            height: 1.5,
                          ),
                        ),
                      )
                    : ListView.separated(
                        itemCount: typedItems.length,
                        separatorBuilder: (_, _) =>
                            const SizedBox(height: AppSpacing.sm + 2),
                        itemBuilder: (context, index) {
                          final item = typedItems[index];
                          return BeamHistoryCard(
                            item: item,
                            localDeviceName: localName,
                            isCopied: history.copiedId == item.id,
                            onCopy: () => context
                                .read<ClipboardCubit>()
                                .copyHistoryItem(item),
                            onOpenUrl: () => context
                                .read<ClipboardCubit>()
                                .openUrlLocally(item.content),
                            onRebeam: () {
                              final poolState = context
                                  .read<SessionPoolCubit>()
                                  .state;
                              final clipState = context
                                  .read<ClipboardCubit>()
                                  .state;
                              BeamTarget? target;
                              if (clipState is ClipboardLoaded &&
                                  clipState.broadcastToAll) {
                                target = const AllOnlinePeersTarget();
                              } else if (poolState is SessionPoolLoaded) {
                                final overrideId = clipState is ClipboardLoaded
                                    ? clipState.selectedPeerIdOverride
                                    : null;
                                final selectedId =
                                    overrideId ??
                                    poolState.activeTargetDeviceId;
                                final selected =
                                    poolState.sessions
                                        .where(
                                          (s) =>
                                              s.device.deviceId == selectedId,
                                        )
                                        .firstOrNull ??
                                    poolState.sessions.firstOrNull;
                                target = ActivePeerTarget(
                                  deviceIdOverride: selected?.device.deviceId,
                                );
                              }
                              context.read<ClipboardCubit>().rebeamHistoryItem(
                                item,
                                target: target,
                              );
                            },
                          );
                        },
                      ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: AppSpacing.md),
                child: Divider(color: AppColors.border, height: 1),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  const Icon(
                    Icons.lock_outline_rounded,
                    size: 14,
                    color: AppColors.signal,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  const Expanded(
                    child: Text(
                      'Memory-only buffer · 0 bytes written to disk',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 44,
                    child: TextButton(
                      onPressed: history.totalCount == 0
                          ? null
                          : () => context.read<ClipboardCubit>().clearHistory(),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.danger,
                      ),
                      child: const Text('Clear History'),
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

class _FilterPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _FilterPill({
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
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md + 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.pill),
            border: active ? Border.all(color: AppColors.borderStrong) : null,
          ),
          child: Text(
            label,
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
