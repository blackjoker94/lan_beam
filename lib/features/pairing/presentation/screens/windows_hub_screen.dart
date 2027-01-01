import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/platform/tray_window_service.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/widgets/signal_bars_icon.dart';
import '../../../../core/widgets/status_pill.dart';
import '../../../clipboard/presentation/cubit/clipboard_cubit.dart';
import '../../../clipboard/presentation/cubit/clipboard_state.dart';
import '../../../clipboard/presentation/widgets/windows_clipboard_view.dart';
import '../../../continuity/presentation/cubit/continuity_cubit.dart';
import '../../../continuity/presentation/cubit/continuity_state.dart';
import '../../../hud/presentation/cubit/hud_cubit.dart';
import '../../../hud/presentation/cubit/hud_state.dart';
import '../../../input/presentation/cubit/input_cubit.dart';
import '../../../input/presentation/cubit/input_state.dart';
import '../../../remote/presentation/cubit/remote_cubit.dart';
import '../../../remote/presentation/cubit/remote_state.dart';
import '../../../remote/presentation/widgets/windows_remote_view.dart';
import '../../../transfer/presentation/cubit/transfer_cubit.dart';
import '../../../transfer/presentation/cubit/transfer_state.dart';
import '../../../transfer/presentation/widgets/windows_file_drop_view.dart';
import '../../domain/entity/discovered_peer.dart';
import '../../domain/entity/local_device_info.dart';
import '../../domain/entity/pairing_session.dart';
import '../../domain/entity/peer_session_status.dart';
import '../cubit/pairing_cubit.dart';
import '../cubit/pairing_state.dart';
import '../cubit/session_pool_cubit.dart';
import '../cubit/session_pool_state.dart';
import '../widgets/centered_hub_orb.dart';
import '../widgets/fiber_optic_beams_painter.dart';
import '../widgets/lanbeam_logo.dart';
import '../widgets/optical_studio_backdrop.dart';
import '../widgets/pairing_qr_panel.dart';
import '../widgets/spatial_device_card.dart';

/// Windows Desktop Hub v5 — Flagship Optical Signal Studio (`1440x900`).
///
/// Zero left sidebar. Dead-center `Gaming-PC` circular hub orb inside its
/// 60-tick compass ring and 45° radar sweep cone, connected via dual-layer
/// fiber-optic Bezier beams to orbital device cards, with a dismissible
/// right-edge pairing plate and floating bottom smoked-glass console dock.
class WindowsHubScreen extends StatefulWidget {
  final TrayWindowService trayWindowService;

  const WindowsHubScreen({
    super.key,
    required this.trayWindowService,
  });

  @override
  State<WindowsHubScreen> createState() => _WindowsHubScreenState();
}

class _WindowsHubScreenState extends State<WindowsHubScreen> {
  bool _showPairingPlate = true;
  int _selectedModeIndex = 0;

  void _openPairingPlate() {
    setState(() {
      _selectedModeIndex = 0;
      _showPairingPlate = true;
    });
    context.read<PairingCubit>().openPairingSession();
  }

  void _closePairingPlate() {
    setState(() => _showPairingPlate = false);
  }

  void _selectMode(int index) {
    if (index == 0 || index == 1 || index == 2 || index == 3) {
      setState(() => _selectedModeIndex = index);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const OpticalStudioBackdrop(
            bloomAlignment: Alignment(-0.66, 0.02),
            bloomRadius: 0.65,
          ),
          MultiBlocListener(
            listeners: [
              BlocListener<PairingCubit, PairingState>(
                listenWhen: (prev, curr) =>
                    curr is PairingLoaded && curr.actionError != null,
                listener: (context, state) {
                  if (state is! PairingLoaded) return;
                  final err = state.actionError;
                  if (err == null) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(err)),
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
                listenWhen: (prev, curr) =>
                    curr is ClipboardLoaded &&
                    (curr.actionError != null ||
                        curr.actionSuccessMessage != null),
                listener: (context, state) {
                  if (state is! ClipboardLoaded) return;
                  final msg = state.actionError ?? state.actionSuccessMessage;
                  if (msg == null) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(msg)),
                  );
                  context.read<ClipboardCubit>().clearActionMessages();
                },
              ),
              BlocListener<TransferCubit, TransferState>(
                listenWhen: (prev, curr) =>
                    curr is TransferLoaded &&
                    (curr.actionError != null ||
                        curr.actionSuccessMessage != null),
                listener: (context, state) {
                  if (state is! TransferLoaded) return;
                  final msg = state.actionError ?? state.actionSuccessMessage;
                  if (msg == null) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(msg)),
                  );
                  context.read<TransferCubit>().clearActionMessages();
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
            ],
            child: Column(
              children: [
                const _WhisperTopBar(),
                Expanded(
                  child: _selectedModeIndex == 1
                      ? const WindowsClipboardView()
                      : _selectedModeIndex == 2
                      ? const WindowsFileDropView()
                      : _selectedModeIndex == 3
                      ? const WindowsRemoteView()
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
                              return _HubErrorView(
                                message: status.error!,
                                onRetry: () => context
                                    .read<PairingCubit>()
                                    .initialize(openHostPairingSession: true),
                              );
                            }
                            return _SpatialSignalStage(
                              showPairingPlate: _showPairingPlate,
                              onClosePairingPlate: _closePairingPlate,
                              onOpenPairingPlate: _openPairingPlate,
                            );
                          },
                        ),
                ),
                _FloatingBottomDock(
                  selectedModeIndex: _selectedModeIndex,
                  onSelectMode: _selectMode,
                  onQuit: widget.trayWindowService.quitApp,
                  onScanLan: () =>
                      context.read<PairingCubit>().refreshDiscovery(),
                  onPairDevice: _openPairingPlate,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WhisperTopBar extends StatelessWidget {
  const _WhisperTopBar();

  @override
  Widget build(BuildContext context) {
    return BlocSelector<PairingCubit, PairingState, LocalDeviceInfo?>(
      selector: (state) => state is PairingLoaded ? state.localInfo : null,
      builder: (context, info) {
        final primaryIp = info != null && info.localIpv4s.isNotEmpty
            ? '${info.deviceName}  ·  ${info.localIpv4s.first}:${info.httpsPort}'
            : 'Initializing LanBeam…';
        final extraIps = info != null && info.localIpv4s.length > 1
            ? info.localIpv4s.length - 1
            : 0;

        return SizedBox(
          height: 60,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxl + 4),
            child: Row(
              children: [
                const LanBeamLogo(size: 30),
                const SizedBox(width: AppSpacing.sm + 2),
                const Text(
                  'LanBeam',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textPrimary,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                const StatusPill.muted(
                  label: 'v1.0.0',
                  showDot: false,
                  monospace: true,
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                ),
                Expanded(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md + 2,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.glass,
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              primaryIp,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.mono(
                                fontSize: 12.5,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                          if (extraIps > 0) ...[
                            const SizedBox(width: AppSpacing.sm),
                            Tooltip(
                              message: info!.localIpv4s.skip(1).join('\n'),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.elevated,
                                  borderRadius: BorderRadius.circular(
                                    AppRadii.pill,
                                  ),
                                ),
                                child: Text(
                                  '+$extraIps',
                                  style: AppTextStyles.mono(
                                    fontSize: 11,
                                    color: AppColors.textMuted,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                if (info != null && info.isServerListening)
                  const StatusPill.success(label: 'TLS 1.3 · Local Mesh')
                else
                  const StatusPill.warning(label: 'Starting…'),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _SpatialSignalStage extends StatelessWidget {
  final bool showPairingPlate;
  final VoidCallback onClosePairingPlate;
  final VoidCallback onOpenPairingPlate;

  const _SpatialSignalStage({
    required this.showPairingPlate,
    required this.onClosePairingPlate,
    required this.onOpenPairingPlate,
  });

  static const double _ringDiameter = 248;
  static const double _hubSize = 96;
  static const double _cardHeight = 114;
  static const double _cardGap = 16;
  static const double _plateWidth = 344;

  @override
  Widget build(BuildContext context) {
    return BlocSelector<PairingCubit, PairingState,
        ({
          LocalDeviceInfo? info,
          PairingSession? activeSession,
          List<DiscoveredPeer> peers,
        })>(
      selector: (state) => state is PairingLoaded
          ? (
              info: state.localInfo,
              activeSession: state.activeSession,
              peers: state.discoveredPeers,
            )
          : (info: null, activeSession: null, peers: const []),
      builder: (context, pairing) {
        return BlocSelector<SessionPoolCubit, SessionPoolState,
            ({List<PeerSessionState> sessions, String? busyDeviceId})>(
          selector: (state) => state is SessionPoolLoaded
              ? (sessions: state.sessions, busyDeviceId: state.busyDeviceId)
              : (sessions: const [], busyDeviceId: null),
          builder: (context, pool) {
            final nearbyUnpaired = pairing.peers
                .where((p) => !p.isPaired)
                .toList(growable: false);

            return LayoutBuilder(
              builder: (context, constraints) {
                final minWideWidth = showPairingPlate ? 1160.0 : 860.0;
                if (constraints.maxWidth < minWideWidth) {
                  return _CompactStageFallback(
                    info: pairing.info,
                    activeSession: pairing.activeSession,
                    sessions: pool.sessions,
                    nearbyPeers: nearbyUnpaired,
                    busyDeviceId: pool.busyDeviceId,
                    showPairingPlate: showPairingPlate,
                    onClosePairingPlate: onClosePairingPlate,
                    onOpenPairingPlate: onOpenPairingPlate,
                  );
                }

                return _WideSpatialCanvas(
                  constraints: constraints,
                  info: pairing.info,
                  activeSession: pairing.activeSession,
                  sessions: pool.sessions,
                  nearbyPeers: nearbyUnpaired,
                  busyDeviceId: pool.busyDeviceId,
                  showPairingPlate: showPairingPlate,
                  onClosePairingPlate: onClosePairingPlate,
                  onOpenPairingPlate: onOpenPairingPlate,
                );
              },
            );
          },
        );
      },
    );
  }
}

class _WideSpatialCanvas extends StatelessWidget {
  final BoxConstraints constraints;
  final LocalDeviceInfo? info;
  final PairingSession? activeSession;
  final List<PeerSessionState> sessions;
  final List<DiscoveredPeer> nearbyPeers;
  final String? busyDeviceId;
  final bool showPairingPlate;
  final VoidCallback onClosePairingPlate;
  final VoidCallback onOpenPairingPlate;

  const _WideSpatialCanvas({
    required this.constraints,
    required this.info,
    required this.activeSession,
    required this.sessions,
    required this.nearbyPeers,
    required this.busyDeviceId,
    required this.showPairingPlate,
    required this.onClosePairingPlate,
    required this.onOpenPairingPlate,
  });

  @override
  Widget build(BuildContext context) {
    final stageWidth = constraints.maxWidth;
    final stageHeight = constraints.maxHeight;
    final rightReserve = showPairingPlate
        ? _SpatialSignalStage._plateWidth + 48
        : 28.0;
    final fieldWidth = stageWidth - rightReserve;

    // Exact geometric coordinates for hub orb center & fiber-optic anchors.
    final hubCenterX = (fieldWidth * 0.22).clamp(150.0, 260.0);
    final hubCenterY = stageHeight * 0.45;
    final hubRightEdge = Offset(
      hubCenterX + (_SpatialSignalStage._hubSize / 2),
      hubCenterY,
    );

    final minCardsLeft = hubCenterX + 200;
    final maxCardsLeft = fieldWidth - 320;
    final cardsLeft = maxCardsLeft >= minCardsLeft
        ? (fieldWidth * 0.56).clamp(minCardsLeft, maxCardsLeft)
        : minCardsLeft;
    final cardWidth = (fieldWidth - cardsLeft - 28).clamp(240.0, 380.0);

    final displayCount = (sessions.length + nearbyPeers.length).clamp(0, 4);
    final totalCardsHeight = displayCount > 0
        ? displayCount * _SpatialSignalStage._cardHeight +
              (displayCount - 1) * _SpatialSignalStage._cardGap
        : 0.0;
    final cardsTopStart = (stageHeight * 0.45) - (totalCardsHeight / 2);

    // Build beam targets linked cleanly to exact left-edge vertical center of each card.
    final beamTargets = <SignalBeamTarget>[];
    final cardWidgets = <Widget>[];
    int? firstOnlineLatencyMs;
    Offset? firstOnlineLabelAnchor;

    var idx = 0;
    for (final session in sessions) {
      if (idx >= 4) break;
      final cardTop =
          cardsTopStart +
          idx * (_SpatialSignalStage._cardHeight + _SpatialSignalStage._cardGap);
      final targetEnd = Offset(
        cardsLeft,
        cardTop + (_SpatialSignalStage._cardHeight / 2),
      );
      beamTargets.add(
        SignalBeamTarget(end: targetEnd, isOnline: session.isOnline),
      );
      if (session.isOnline && firstOnlineLabelAnchor == null) {
        firstOnlineLatencyMs = session.latencyMs ?? 1;
        firstOnlineLabelAnchor = FiberOpticBeamsPainter.bezierPoint(
          hubRightEdge,
          targetEnd,
          0.52,
        );
      }
      cardWidgets.add(
        Positioned(
          left: cardsLeft,
          top: cardTop,
          width: cardWidth,
          height: _SpatialSignalStage._cardHeight,
          child: SpatialDeviceCard.paired(
            session: session,
            isBusy: busyDeviceId == session.device.deviceId,
            onUnpair: () => context.read<SessionPoolCubit>().unpairDevice(
              session.device.deviceId,
            ),
          ),
        ),
      );
      idx++;
    }

    for (final peer in nearbyPeers) {
      if (idx >= 4) break;
      final cardTop =
          cardsTopStart +
          idx * (_SpatialSignalStage._cardHeight + _SpatialSignalStage._cardGap);
      final targetEnd = Offset(
        cardsLeft,
        cardTop + (_SpatialSignalStage._cardHeight / 2),
      );
      beamTargets.add(
        SignalBeamTarget(end: targetEnd, isOnline: false, isNearby: true),
      );
      cardWidgets.add(
        Positioned(
          left: cardsLeft,
          top: cardTop,
          width: cardWidth,
          height: _SpatialSignalStage._cardHeight,
          child: SpatialDeviceCard.nearby(
            peer: peer,
            onPairNearby: onOpenPairingPlate,
          ),
        ),
      );
      idx++;
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // 1. Fiber-optic beams drawn beneath cards and hub disc.
        if (beamTargets.isNotEmpty)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: FiberOpticBeamsPainter(
                  start: hubRightEdge,
                  targets: beamTargets,
                ),
              ),
            ),
          ),

        // 2. Dead-center circular Hub Orb strictly separate from its labels below.
        Positioned(
          left: hubCenterX - (_SpatialSignalStage._ringDiameter / 2),
          top: hubCenterY - (_SpatialSignalStage._ringDiameter / 2),
          child: const CenteredHubOrb(
            ringDiameter: _SpatialSignalStage._ringDiameter,
            hubSize: _SpatialSignalStage._hubSize,
          ),
        ),

        // 3. Hub labels placed strictly OUTSIDE below the concentric ring box.
        Positioned(
          left: hubCenterX - 110,
          width: 220,
          top: hubCenterY + (_SpatialSignalStage._hubSize / 2) + 18,
          child: Column(
            children: [
              Text(
                info?.deviceName ?? 'Host PC',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              const Text(
                'HOST HUB',
                style: TextStyle(
                  fontSize: 10.5,
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textMuted,
                ),
              ),
              const SizedBox(height: 8),
              StatusPill.success(
                label: 'PORT ${info?.httpsPort ?? 45821} · READY',
                showDot: false,
                monospace: true,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              ),
            ],
          ),
        ),

        // 4. Frosted `4 ms` + 4-bar signal meter pill centered on active beam curve.
        if (firstOnlineLabelAnchor != null && firstOnlineLatencyMs != null)
          Positioned(
            left: firstOnlineLabelAnchor.dx - 40,
            top: firstOnlineLabelAnchor.dy - 14,
            child: StatusPill.success(
              label: '$firstOnlineLatencyMs ms',
              monospace: true,
              leading: const SignalBarsIcon(
                activeBars: 4,
                width: 12,
                height: 9,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            ),
          ),

        // 5. Device node cards (or calm empty guidance).
        if (cardWidgets.isNotEmpty)
          ...cardWidgets
        else
          Positioned(
            left: cardsLeft,
            top: hubCenterY - 64,
            width: cardWidth,
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Waiting for a device',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                SizedBox(height: 6),
                Text(
                  'Scan the QR code on the right or enter the 6-digit PIN from LanBeam on Android. Everything stays 100% local.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AppColors.textMuted,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),

        // 6. Dismissible right-edge Floating Hardware Pairing Plate.
        if (showPairingPlate)
          Positioned(
            right: 28,
            top: stageHeight > 564 ? (stageHeight - 540) / 2 : 12,
            bottom: stageHeight > 564 ? null : 12,
            width: _SpatialSignalStage._plateWidth,
            child: SingleChildScrollView(
              child: PairingQrPanel(
                session: activeSession,
                onRegenerate: () =>
                    context.read<PairingCubit>().openPairingSession(),
                onClose: onClosePairingPlate,
              ),
            ),
          ),
      ],
    );
  }
}

class _CompactStageFallback extends StatelessWidget {
  final LocalDeviceInfo? info;
  final PairingSession? activeSession;
  final List<PeerSessionState> sessions;
  final List<DiscoveredPeer> nearbyPeers;
  final String? busyDeviceId;
  final bool showPairingPlate;
  final VoidCallback onClosePairingPlate;
  final VoidCallback onOpenPairingPlate;

  const _CompactStageFallback({
    required this.info,
    required this.activeSession,
    required this.sessions,
    required this.nearbyPeers,
    required this.busyDeviceId,
    required this.showPairingPlate,
    required this.onClosePairingPlate,
    required this.onOpenPairingPlate,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        children: [
          const CenteredHubOrb(ringDiameter: 210, hubSize: 88),
          const SizedBox(height: AppSpacing.sm),
          Text(
            info?.deviceName ?? 'Host PC',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: AppSpacing.lg),
          if (showPairingPlate)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: PairingQrPanel(
                session: activeSession,
                onRegenerate: () =>
                    context.read<PairingCubit>().openPairingSession(),
                onClose: onClosePairingPlate,
              ),
            ),
          const SizedBox(height: AppSpacing.lg),
          for (final session in sessions) ...[
            SizedBox(
              height: 114,
              child: SpatialDeviceCard.paired(
                session: session,
                isBusy: busyDeviceId == session.device.deviceId,
                onUnpair: () => context.read<SessionPoolCubit>().unpairDevice(
                  session.device.deviceId,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          for (final peer in nearbyPeers) ...[
            SizedBox(
              height: 114,
              child: SpatialDeviceCard.nearby(
                peer: peer,
                onPairNearby: onOpenPairingPlate,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ],
      ),
    );
  }
}

class _FloatingBottomDock extends StatelessWidget {
  final int selectedModeIndex;
  final ValueChanged<int> onSelectMode;
  final Future<void> Function() onQuit;
  final VoidCallback onScanLan;
  final VoidCallback onPairDevice;

  const _FloatingBottomDock({
    required this.selectedModeIndex,
    required this.onSelectMode,
    required this.onQuit,
    required this.onScanLan,
    required this.onPairDevice,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 8, 28, 20),
      child: Container(
        height: 70,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        decoration: BoxDecoration(
          color: AppColors.glass,
          borderRadius: BorderRadius.circular(AppRadii.dock),
          border: Border.all(color: AppColors.borderStrong),
          boxShadow: const [
            BoxShadow(
              color: Color(0x88000000),
              blurRadius: 32,
              offset: Offset(0, 12),
            ),
          ],
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: constraints.maxWidth),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const StatusPill(
                        label: 'In System Tray',
                        color: AppColors.signal,
                        backgroundColor: AppColors.elevated,
                        borderColor: AppColors.border,
                      ),
                      const SizedBox(width: AppSpacing.md),
                      SizedBox(
                        height: 44,
                        child: TextButton.icon(
                          onPressed: () => onQuit(),
                          style: TextButton.styleFrom(
                            foregroundColor: AppColors.danger,
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.md,
                            ),
                          ),
                          icon: const Icon(
                            Icons.power_settings_new_rounded,
                            size: 16,
                          ),
                          label: const Text(
                            'Quit LanBeam',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                    ),
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: AppColors.recessed,
                        borderRadius: BorderRadius.circular(AppRadii.pill),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _DockModeChip(
                            label: 'Signal',
                            active: selectedModeIndex == 0,
                            onTap: () => onSelectMode(0),
                          ),
                          _DockModeChip(
                            label: 'Clipboard',
                            active: selectedModeIndex == 1,
                            onTap: () => onSelectMode(1),
                          ),
                          _DockModeChip(
                            label: 'Drop',
                            active: selectedModeIndex == 2,
                            onTap: () => onSelectMode(2),
                          ),
                          _DockModeChip(
                            label: 'Remote',
                            active: selectedModeIndex == 3,
                            onTap: () => onSelectMode(3),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        height: 44,
                        child: OutlinedButton(
                          onPressed: onScanLan,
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
                          child: const Text(
                            'Scan LAN',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm + 2),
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
                          onPressed: onPairDevice,
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.pearl,
                            foregroundColor: AppColors.textOnPearl,
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.lg,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(AppRadii.md),
                            ),
                          ),
                          icon: const Icon(Icons.add_rounded, size: 17),
                          label: const Text(
                            'Pair Device',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DockModeChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _DockModeChip({
    required this.label,
    required this.onTap,
    this.active = false,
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
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.pill),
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
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? AppColors.pearl : AppColors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HubErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _HubErrorView({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.error_outline_rounded,
              size: 40,
              color: AppColors.danger,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textMuted, fontSize: 14),
            ),
            const SizedBox(height: AppSpacing.lg),
            SizedBox(
              height: 44,
              child: FilledButton(
                onPressed: onRetry,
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
}
