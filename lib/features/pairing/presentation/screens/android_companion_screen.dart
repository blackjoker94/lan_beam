import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/lanbeam_card.dart';
import '../../../../core/widgets/signal_bars_icon.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../bridge/presentation/cubit/background_bridge_cubit.dart';
import '../../../bridge/presentation/cubit/background_bridge_state.dart';
import '../../../clipboard/presentation/cubit/clipboard_cubit.dart';
import '../../../clipboard/presentation/cubit/clipboard_state.dart';
import '../../../clipboard/presentation/widgets/android_beam_view.dart';
import '../../../continuity/presentation/cubit/continuity_cubit.dart';
import '../../../continuity/presentation/cubit/continuity_state.dart';
import '../../../hud/presentation/cubit/hud_cubit.dart';
import '../../../hud/presentation/cubit/hud_state.dart';
import '../../../hud/presentation/widgets/android_hud_view.dart';
import '../../../input/presentation/cubit/input_cubit.dart';
import '../../../input/presentation/cubit/input_state.dart';
import '../../../remote/presentation/cubit/remote_cubit.dart';
import '../../../remote/presentation/cubit/remote_state.dart';
import '../../../remote/presentation/widgets/android_remote_view.dart';
import '../../../transfer/presentation/cubit/transfer_cubit.dart';
import '../../../transfer/presentation/cubit/transfer_state.dart';
import '../../domain/entity/discovered_peer.dart';
import '../../domain/entity/peer_session_status.dart';
import '../cubit/pairing_cubit.dart';
import '../cubit/pairing_state.dart';
import '../cubit/session_pool_cubit.dart';
import '../cubit/session_pool_state.dart';
import '../widgets/centered_hub_orb.dart';
import '../widgets/confirm_unpair_dialog.dart';
import '../widgets/lanbeam_logo.dart';
import '../widgets/manual_pair_sheet.dart';
import '../widgets/optical_studio_backdrop.dart';
import 'qr_scanner_screen.dart';

/// Android Mobile Companion v5 — Flagship Presence & Live Beam Stage (`390x844`).
///
/// Features a mathematically dead-center sculpted Presence Orb over a dual-layer
/// studio bloom, borderless editorial telemetry, swipeable Multi-PC switching,
/// nearby LAN beacon tiles, and a bottom thumb-zone dock with on-demand
/// `ManualPairSheet`.
class AndroidCompanionScreen extends StatefulWidget {
  const AndroidCompanionScreen({super.key});

  @override
  State<AndroidCompanionScreen> createState() => _AndroidCompanionScreenState();
}

class _AndroidCompanionScreenState extends State<AndroidCompanionScreen> {
  final PageController _pageController = PageController();
  int _selectedTabIndex = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _selectTab(int index) {
    if (index == 0 || index == 1 || index == 2 || index == 3) {
      setState(() => _selectedTabIndex = index);
      return;
    }
  }

  Future<void> _openQrScanner() async {
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (!mounted || scanned == null || scanned.isEmpty) return;
    await context.read<PairingCubit>().pairWithQrUri(scanned);
  }

  void _openManualSheet({String? host, int? port}) {
    ManualPairSheet.show(context, initialHost: host, initialPort: port);
  }

  Future<void> _confirmUnpair(String deviceId, String deviceName) async {
    final confirmed = await showConfirmUnpairDialog(
      context,
      deviceName: deviceName,
      description:
          'This disconnects immediately and removes the saved TLS certificate pin.',
    );
    if (confirmed && mounted) {
      await context.read<SessionPoolCubit>().unpairDevice(deviceId);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocSelector<BackgroundBridgeCubit, BackgroundBridgeState, bool>(
      selector: (state) =>
          state is BackgroundBridgeLoaded && state.status.isServiceRunning,
      builder: (context, isBridgeActive) => PopScope(
        canPop: !isBridgeActive,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) {
            context.read<BackgroundBridgeCubit>().moveToBackground();
          }
        },
        child: Scaffold(
      backgroundColor: AppColors.canvas,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const OpticalStudioBackdrop(
            bloomAlignment: Alignment(0, -0.45),
            bloomRadius: 0.78,
          ),
          SafeArea(
            child: MultiBlocListener(
              listeners: [
                BlocListener<PairingCubit, PairingState>(
                  listenWhen: (prev, curr) {
                    if (curr is! PairingLoaded) return false;
                    if (curr.actionSuccessMessage != null) return true;
                    return curr.actionError != null &&
                        (ModalRoute.of(context)?.isCurrent ?? true);
                  },
                  listener: (context, state) {
                    if (state is! PairingLoaded) return;
                    final msg = state.actionSuccessMessage ?? state.actionError;
                    if (msg == null) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(msg)),
                    );
                    context.read<PairingCubit>().clearActionMessages();
                  },
                ),
                BlocListener<SessionPoolCubit, SessionPoolState>(
                  listenWhen: (prev, curr) =>
                      curr is SessionPoolLoaded && curr.actionError != null,
                  listener: (context, state) {
                    if (state is! SessionPoolLoaded) return;
                    final err = state.actionError;
                    if (err == null) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(err)),
                    );
                    context.read<SessionPoolCubit>().clearActionError();
                  },
                ),
                BlocListener<ClipboardCubit, ClipboardState>(
                  listenWhen: (prev, curr) {
                    if (curr is! ClipboardLoaded) return false;
                    final prevDraft = prev is ClipboardLoaded
                        ? prev.pendingShareDraft
                        : null;
                    final hasNewDraft =
                        curr.pendingShareDraft != null &&
                        curr.pendingShareDraft != prevDraft;
                    return hasNewDraft ||
                        curr.actionError != null ||
                        curr.actionSuccessMessage != null;
                  },
                  listener: (context, state) {
                    if (state is! ClipboardLoaded) return;
                    if (state.pendingShareDraft != null &&
                        _selectedTabIndex != 1) {
                      setState(() => _selectedTabIndex = 1);
                    }
                    final msg = state.actionError ?? state.actionSuccessMessage;
                    if (msg != null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(msg)),
                      );
                      context.read<ClipboardCubit>().clearActionMessages();
                    }
                  },
                ),
                BlocListener<TransferCubit, TransferState>(
                  listenWhen: (prev, curr) {
                    if (curr is! TransferLoaded) return false;
                    final prevDraft = prev is TransferLoaded
                        ? prev.pendingSharedFilesDraft
                        : null;
                    final hasNewDraft =
                        curr.pendingSharedFilesDraft != null &&
                        curr.pendingSharedFilesDraft != prevDraft;
                    return hasNewDraft ||
                        curr.actionError != null ||
                        curr.actionSuccessMessage != null;
                  },
                  listener: (context, state) {
                    if (state is! TransferLoaded) return;
                    if (state.pendingSharedFilesDraft != null &&
                        _selectedTabIndex != 1) {
                      setState(() => _selectedTabIndex = 1);
                    }
                    final msg = state.actionError ?? state.actionSuccessMessage;
                    if (msg != null) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(msg)),
                      );
                      context.read<TransferCubit>().clearActionMessages();
                    }
                  },
                ),
                BlocListener<RemoteCubit, RemoteState>(
                  listenWhen: (prev, curr) =>
                      curr is RemoteLoaded &&
                      (curr.actionError != null ||
                          curr.actionSuccessMessage != null),
                  listener: (context, state) {
                    if (state is! RemoteLoaded) return;
                    final msg = state.actionError ?? state.actionSuccessMessage;
                    if (msg == null) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(msg)),
                    );
                    context.read<RemoteCubit>().clearActionMessages();
                  },
                ),
                BlocListener<InputCubit, InputState>(
                  listenWhen: (prev, curr) =>
                      curr is InputLoaded &&
                      (curr.actionError != null ||
                          curr.actionSuccessMessage != null),
                  listener: (context, state) {
                    if (state is! InputLoaded) return;
                    final msg = state.actionError ?? state.actionSuccessMessage;
                    if (msg == null) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(msg)),
                    );
                    context.read<InputCubit>().clearActionMessages();
                  },
                ),
                BlocListener<HudCubit, HudState>(
                  listenWhen: (prev, curr) =>
                      curr is HudLoaded &&
                      (curr.actionError != null ||
                          curr.actionSuccessMessage != null),
                  listener: (context, state) {
                    if (state is! HudLoaded) return;
                    final msg = state.actionError ?? state.actionSuccessMessage;
                    if (msg == null) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(msg)),
                    );
                    context.read<HudCubit>().clearActionMessages();
                  },
                ),
                BlocListener<ContinuityCubit, ContinuityState>(
                  listenWhen: (prev, curr) =>
                      curr is ContinuityLoaded &&
                      (curr.actionError != null ||
                          curr.actionSuccessMessage != null),
                  listener: (context, state) {
                    if (state is! ContinuityLoaded) return;
                    final msg = state.actionError ?? state.actionSuccessMessage;
                    if (msg == null) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(msg)),
                    );
                    context.read<ContinuityCubit>().clearActionMessages();
                  },
                ),
                BlocListener<BackgroundBridgeCubit, BackgroundBridgeState>(
                  listenWhen: (prev, curr) =>
                      curr is BackgroundBridgeLoaded &&
                      (curr.actionError != null ||
                          curr.actionSuccessMessage != null),
                  listener: (context, state) {
                    if (state is! BackgroundBridgeLoaded) return;
                    final msg = state.actionError ?? state.actionSuccessMessage;
                    if (msg == null) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(msg)),
                    );
                    context.read<BackgroundBridgeCubit>().clearActionMessages();
                  },
                ),
              ],
              child: Column(
                children: [
                  const _MobileWhisperBar(),
                  Expanded(
                    child: _selectedTabIndex == 1
                        ? const AndroidBeamView()
                        : _selectedTabIndex == 2
                        ? const AndroidRemoteView()
                        : _selectedTabIndex == 3
                        ? const AndroidHudView()
                        : BlocSelector<PairingCubit, PairingState,
                            ({bool isLoading, String? error})>(
                            selector: (state) => switch (state) {
                              PairingInitial() ||
                              PairingLoading() => (isLoading: true, error: null),
                              PairingError(:final message) => (
                                isLoading: false,
                                error: message,
                              ),
                              PairingLoaded() => (isLoading: false, error: null),
                            },
                            builder: (context, status) {
                              if (status.isLoading) {
                                return const Center(
                                  child: CircularProgressIndicator(
                                    color: AppColors.signal,
                                  ),
                                );
                              }
                              if (status.error != null) {
                                return Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(AppSpacing.xxl),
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
                                          status.error!,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            color: AppColors.textMuted,
                                          ),
                                        ),
                                        const SizedBox(height: AppSpacing.lg),
                                        SizedBox(
                                          height: 48,
                                          child: FilledButton(
                                            onPressed: () => context
                                                .read<PairingCubit>()
                                                .initialize(),
                                            style: FilledButton.styleFrom(
                                              backgroundColor: AppColors.pearl,
                                              foregroundColor:
                                                  AppColors.textOnPearl,
                                            ),
                                            child: const Text('Retry'),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              }
                              return SingleChildScrollView(
                                padding: const EdgeInsets.fromLTRB(
                                  AppSpacing.lg,
                                  AppSpacing.xs,
                                  AppSpacing.lg,
                                  AppSpacing.lg,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    _PresenceHeroSection(
                                      pageController: _pageController,
                                      onConfirmUnpair: _confirmUnpair,
                                    ),
                                    const SizedBox(height: AppSpacing.xl),
                                    _PairedHubsStrip(
                                      onSelectIndex: (index) {
                                        if (_pageController.hasClients) {
                                          _pageController.animateToPage(
                                            index,
                                            duration: const Duration(
                                              milliseconds: 280,
                                            ),
                                            curve: Curves.easeOutCubic,
                                          );
                                        }
                                      },
                                    ),
                                    const SizedBox(height: AppSpacing.xl),
                                    _NearbyLanSection(
                                      onFillPeer: (peer) => _openManualSheet(
                                        host: peer.host,
                                        port: peer.httpsPort,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                  if (_selectedTabIndex == 0)
                    _BottomThumbDock(
                      onScanQr: _openQrScanner,
                      onEnterPin: () => _openManualSheet(),
                    ),
                  _MobileBottomNavDock(
                    selectedIndex: _selectedTabIndex,
                    onSelectIndex: _selectTab,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
        ),
      ),
    );
  }
}

class _MobileWhisperBar extends StatelessWidget {
  const _MobileWhisperBar();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm + 2,
      ),
      child: Row(
        children: [
          const LanBeamLogo(size: 32),
          const SizedBox(width: AppSpacing.sm + 2),
          const Expanded(
            child: Text(
              'LanBeam',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17.5,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
                letterSpacing: -0.25,
              ),
            ),
          ),
          BlocSelector<SessionPoolCubit, SessionPoolState, bool>(
            selector: (state) =>
                state is SessionPoolLoaded && state.onlineCount > 0,
            builder: (context, hasOnline) => hasOnline
                ? const StatusPill.success(label: 'TLS · LAN')
                : const StatusPill.muted(label: 'TLS · Offline'),
          ),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 48,
            height: 48,
            child: IconButton(
              onPressed: () => context.read<PairingCubit>().refreshDiscovery(),
              tooltip: 'Refresh LAN discovery',
              style: IconButton.styleFrom(
                backgroundColor: AppColors.glass,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                  side: const BorderSide(color: AppColors.border),
                ),
              ),
              icon: const Icon(
                Icons.refresh_rounded,
                size: 20,
                color: AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PresenceHeroSection extends StatelessWidget {
  final PageController pageController;
  final Future<void> Function(String deviceId, String deviceName)
  onConfirmUnpair;

  const _PresenceHeroSection({
    required this.pageController,
    required this.onConfirmUnpair,
  });

  @override
  Widget build(BuildContext context) {
    return BlocSelector<SessionPoolCubit, SessionPoolState,
        ({
          List<PeerSessionState> sessions,
          String? activeId,
          String? busyDeviceId,
        })>(
      selector: (state) => state is SessionPoolLoaded
          ? (
              sessions: state.sessions,
              activeId: state.activeTargetDeviceId,
              busyDeviceId: state.busyDeviceId,
            )
          : (sessions: const [], activeId: null, busyDeviceId: null),
      builder: (context, pool) {
        if (pool.sessions.isEmpty) {
          return const Column(
            children: [
              CenteredHubOrb(
                ringDiameter: 210,
                hubSize: 108,
                isLive: false,
              ),
              SizedBox(height: AppSpacing.md),
              Text(
                'No PC Paired Yet',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                  letterSpacing: -0.4,
                ),
              ),
              SizedBox(height: 6),
              Text(
                'Tap Scan PC QR or Enter PIN below to bridge your first Windows PC over local Wi-Fi.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: AppColors.textMuted,
                  height: 1.4,
                ),
              ),
            ],
          );
        }

        final activeSession = pool.sessions
                .where((s) => s.device.deviceId == pool.activeId)
                .firstOrNull ??
            pool.sessions.first;

        return Column(
          children: [
            // Swipeable dead-center orb stage.
            SizedBox(
              height: 214,
              child: PageView.builder(
                controller: pageController,
                itemCount: pool.sessions.length,
                onPageChanged: (index) {
                  final id = pool.sessions[index].device.deviceId;
                  context.read<SessionPoolCubit>().selectActiveTarget(id);
                },
                itemBuilder: (context, index) => Center(
                  child: CenteredHubOrb(
                    ringDiameter: 210,
                    hubSize: 108,
                    isLive: pool.sessions[index].isOnline,
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            // Borderless editorial typography strictly BELOW the orb ring container.
            Text(
              activeSession.device.deviceName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: AppSpacing.sm + 2),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.sm + 2,
              runSpacing: 6,
              children: [
                switch (activeSession.status) {
                  PeerConnectionStatus.connected => StatusPill.success(
                    label: activeSession.latencyMs != null
                        ? 'Connected · ${activeSession.latencyMs} ms'
                        : 'Connected',
                    leading: const SignalBarsIcon(
                      activeBars: 4,
                      width: 12,
                      height: 9,
                    ),
                  ),
                  PeerConnectionStatus.connecting => const StatusPill.beacon(
                    label: 'Connecting…',
                  ),
                  PeerConnectionStatus.reconnecting => const StatusPill.warning(
                    label: 'Reconnecting…',
                  ),
                  PeerConnectionStatus.unauthorized => const StatusPill.danger(
                    label: 'Revoked',
                  ),
                  PeerConnectionStatus.disconnected => const StatusPill.muted(
                    label: 'Offline',
                  ),
                },
                Text(
                  '${activeSession.device.lastKnownHost}:${activeSession.device.lastKnownPort}',
                  style: AppTextStyles.mono(
                    fontSize: 12.5,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm + 2),
            StatusPill.muted(
              label:
                  'Verified SHA-256 · ${activeSession.device.shortFingerprint}',
              monospace: true,
              showDot: false,
              leading: const Icon(
                Icons.verified_user_outlined,
                size: 13,
                color: AppColors.signal,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (!activeSession.isOnline &&
                (activeSession.device.macAddress?.isNotEmpty ?? false)) ...[
              SizedBox(
                height: 48,
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () => context.read<HudCubit>().wakeDevice(
                    deviceId: activeSession.device.deviceId,
                    deviceName: activeSession.device.deviceName,
                    macAddress: activeSession.device.macAddress!,
                    lastKnownHost: activeSession.device.lastKnownHost,
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.pearl,
                    foregroundColor: AppColors.textOnPearl,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadii.lg),
                    ),
                  ),
                  icon: const Icon(Icons.power_settings_new_rounded, size: 18),
                  label: Text(
                    'Wake ${activeSession.device.deviceName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: OutlinedButton(
                      onPressed: pool.busyDeviceId == activeSession.device.deviceId
                          ? null
                          : () => context
                                .read<SessionPoolCubit>()
                                .reconnectDevice(
                                  activeSession.device.deviceId,
                                ),
                      style: OutlinedButton.styleFrom(
                        backgroundColor: AppColors.glass,
                        foregroundColor: AppColors.pearl,
                        side: const BorderSide(color: AppColors.borderStrong),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.lg),
                        ),
                      ),
                      child: pool.busyDeviceId == activeSession.device.deviceId
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.signal,
                              ),
                            )
                          : const Text(
                              'Reconnect',
                              style: TextStyle(fontWeight: FontWeight.w500),
                            ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: TextButton(
                      onPressed: pool.busyDeviceId == activeSession.device.deviceId
                          ? null
                          : () => onConfirmUnpair(
                              activeSession.device.deviceId,
                              activeSession.device.deviceName,
                            ),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.danger,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppRadii.lg),
                        ),
                      ),
                      child: const Text(
                        'Unpair',
                        style: TextStyle(fontWeight: FontWeight.w500),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _PairedHubsStrip extends StatelessWidget {
  final ValueChanged<int> onSelectIndex;

  const _PairedHubsStrip({required this.onSelectIndex});

  @override
  Widget build(BuildContext context) {
    return BlocSelector<SessionPoolCubit, SessionPoolState,
        ({List<PeerSessionState> sessions, String? activeId})>(
      selector: (state) => state is SessionPoolLoaded
          ? (sessions: state.sessions, activeId: state.activeTargetDeviceId)
          : (sessions: const [], activeId: null),
      builder: (context, pool) {
        if (pool.sessions.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'PAIRED HUBS',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.2,
                color: AppColors.textMuted,
              ),
            ),
            const SizedBox(height: AppSpacing.sm + 2),
            SizedBox(
              height: 48,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: pool.sessions.length,
                separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
                itemBuilder: (context, index) {
                  final session = pool.sessions[index];
                  final selected = session.device.deviceId == pool.activeId;
                  final dotColor = session.isOnline
                      ? AppColors.signal
                      : session.status == PeerConnectionStatus.reconnecting
                      ? AppColors.warning
                      : AppColors.textMuted;

                  return Material(
                    color: selected ? AppColors.signalTint : AppColors.glass,
                    borderRadius: BorderRadius.circular(AppRadii.pill),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(AppRadii.pill),
                      onTap: () {
                        context.read<SessionPoolCubit>().selectActiveTarget(
                          session.device.deviceId,
                        );
                        onSelectIndex(index);
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md + 2,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(AppRadii.pill),
                          border: Border.all(
                            color: selected
                                ? AppColors.signalBorder
                                : AppColors.border,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: dotColor,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Text(
                              session.device.deviceName,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: selected
                                    ? AppColors.pearl
                                    : AppColors.textMuted,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              session.isOnline
                                  ? '${session.latencyMs ?? 1}ms'
                                  : 'Off',
                              style: AppTextStyles.mono(
                                fontSize: 11.5,
                                color: selected
                                    ? AppColors.signal
                                    : AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _NearbyLanSection extends StatelessWidget {
  final ValueChanged<DiscoveredPeer> onFillPeer;

  const _NearbyLanSection({required this.onFillPeer});

  @override
  Widget build(BuildContext context) {
    return BlocSelector<PairingCubit, PairingState, List<DiscoveredPeer>>(
      selector: (state) =>
          state is PairingLoaded ? state.discoveredPeers : const [],
      builder: (context, allPeers) {
        final peers = allPeers.where((p) => !p.isPaired).toList(growable: false);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'NEARBY ON LAN',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.2,
                color: AppColors.textMuted,
              ),
            ),
            const SizedBox(height: AppSpacing.sm + 2),
            if (peers.isEmpty)
              const LanBeamCard(
                padding: EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.md + 2,
                ),
                borderRadius: AppRadii.xl,
                showShadow: false,
                child: Text(
                  'Scanning local Wi-Fi and hotspot subnets…',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: AppColors.textMuted),
                ),
              )
            else
              for (final peer in peers) ...[
                LanBeamCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md + 2,
                    vertical: AppSpacing.md,
                  ),
                  borderRadius: AppRadii.xl,
                  showShadow: false,
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.beaconTint,
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          border: Border.all(color: AppColors.beaconBorder),
                        ),
                        child: const Icon(
                          Icons.desktop_windows_rounded,
                          size: 18,
                          color: AppColors.beaconCyan,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              peer.deviceName,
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
                              '${peer.host}:${peer.httpsPort}',
                              style: AppTextStyles.mono(
                                fontSize: 11.5,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        height: 48,
                        child: OutlinedButton(
                          onPressed: () => onFillPeer(peer),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: AppColors.elevated,
                            foregroundColor: AppColors.pearl,
                            side: const BorderSide(
                              color: AppColors.borderStrong,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadii.md),
                            ),
                          ),
                          child: const Text('Fill IP'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
          ],
        );
      },
    );
  }
}

class _BottomThumbDock extends StatelessWidget {
  final VoidCallback onScanQr;
  final VoidCallback onEnterPin;

  const _BottomThumbDock({
    required this.onScanQr,
    required this.onEnterPin,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      decoration: const BoxDecoration(
        color: AppColors.glass,
        border: Border(top: BorderSide(color: AppColors.borderStrong)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Container(
              height: 52,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadii.lg),
                boxShadow: const [
                  BoxShadow(
                    color: AppColors.pearlGlow,
                    blurRadius: 18,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: FilledButton.icon(
                onPressed: onScanQr,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.pearl,
                  foregroundColor: AppColors.textOnPearl,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                  ),
                ),
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 19),
                label: const Text(
                  'Scan PC QR',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm + 2),
          Expanded(
            child: SizedBox(
              height: 52,
              child: OutlinedButton.icon(
                onPressed: onEnterPin,
                style: OutlinedButton.styleFrom(
                  backgroundColor: AppColors.elevated,
                  foregroundColor: AppColors.pearl,
                  side: const BorderSide(color: AppColors.borderStrong),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadii.lg),
                  ),
                ),
                icon: const Icon(Icons.password_rounded, size: 18),
                label: const Text(
                  'Enter PIN',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileBottomNavDock extends StatelessWidget {
  final int selectedIndex;
  final ValueChanged<int> onSelectIndex;

  const _MobileBottomNavDock({
    required this.selectedIndex,
    required this.onSelectIndex,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      decoration: const BoxDecoration(
        color: AppColors.glass,
        border: Border(top: BorderSide(color: AppColors.borderStrong)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _MobileNavTab(
              label: 'Signal',
              active: selectedIndex == 0,
              onTap: () => onSelectIndex(0),
            ),
          ),
          Expanded(
            child: _MobileNavTab(
              label: 'Beam',
              active: selectedIndex == 1,
              onTap: () => onSelectIndex(1),
            ),
          ),
          Expanded(
            child: _MobileNavTab(
              label: 'Remote',
              active: selectedIndex == 2,
              onTap: () => onSelectIndex(2),
            ),
          ),
          Expanded(
            child: _MobileNavTab(
              label: 'More',
              active: selectedIndex == 3,
              onTap: () => onSelectIndex(3),
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileNavTab extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _MobileNavTab({
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? AppColors.elevated : Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadii.lg),
        onTap: onTap,
        child: Container(
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.lg),
            border: active ? Border.all(color: AppColors.borderStrong) : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (active) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: const BoxDecoration(
                    color: AppColors.signal,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? AppColors.textPrimary : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
