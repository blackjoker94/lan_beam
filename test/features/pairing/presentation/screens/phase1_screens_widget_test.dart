import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/platform/tray_window_service.dart';
import 'package:lan_beam/core/theme/app_theme.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_cubit.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_state.dart';
import 'package:lan_beam/features/bridge/domain/entity/background_bridge_models.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_cubit.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_state.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_cubit.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_state.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_cubit.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_state.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_cubit.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_state.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_cubit.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_state.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_cubit.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_state.dart';
import 'package:lan_beam/features/pairing/domain/entity/discovered_peer.dart';
import 'package:lan_beam/features/pairing/domain/entity/local_device_info.dart';
import 'package:lan_beam/features/pairing/domain/entity/pairing_session.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';
import 'package:lan_beam/features/pairing/domain/repo/pairing_repo.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/pairing_cubit.dart';
import 'package:lan_beam/features/pairing/presentation/cubit/session_pool_cubit.dart';
import 'package:lan_beam/features/pairing/presentation/screens/android_companion_screen.dart';
import 'package:lan_beam/features/pairing/presentation/screens/windows_hub_screen.dart';
import 'package:mocktail/mocktail.dart';

class MockPairingRepo extends Mock implements PairingRepo {}

class MockClipboardCubit extends Mock implements ClipboardCubit {}

class MockTransferCubit extends Mock implements TransferCubit {}

class MockRemoteCubit extends Mock implements RemoteCubit {}

class MockInputCubit extends Mock implements InputCubit {}

class MockHudCubit extends Mock implements HudCubit {}

class MockContinuityCubit extends Mock implements ContinuityCubit {}

class MockBackgroundBridgeCubit extends Mock implements BackgroundBridgeCubit {}

void main() {
  late MockPairingRepo repo;
  late MockClipboardCubit clipboardCubit;
  late MockTransferCubit transferCubit;
  late MockRemoteCubit remoteCubit;
  late MockInputCubit inputCubit;
  late MockHudCubit hudCubit;
  late MockContinuityCubit continuityCubit;
  late MockBackgroundBridgeCubit bridgeCubit;
  late StreamController<List<DiscoveredPeer>> peersCtrl;
  late StreamController<PairingSession?> sessionCtrl;
  late StreamController<List<PeerSessionState>> poolCtrl;
  late StreamController<String?> targetCtrl;

  final localInfo = LocalDeviceInfo(
    deviceId: 'local-1',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    localIpv4s: const ['192.168.1.15', '192.168.137.1'],
    httpsPort: 45821,
    isServerListening: true,
    capabilities: const ['pairing.v1'],
  );

  final activePairing = PairingSession(
    qrUri:
        'lanbeam://pair?v=1&id=local-1&name=Gaming-PC&ips=192.168.1.15&port=45821&fp=${'a' * 64}&nonce=n1&pin=482917',
    pin: '482917',
    nonce: 'n1',
    expiresAt: DateTime.now().add(const Duration(minutes: 2)),
    failedAttempts: 0,
    maxAttempts: 5,
    isLocked: false,
  );

  final pc1 = PeerSessionState(
    device: TrustedDevice(
      deviceId: 'pc-1',
      deviceName: 'Gaming-PC',
      platform: 'windows',
      certFingerprint: 'a' * 64,
      lastKnownHost: '192.168.1.15',
      lastKnownPort: 45821,
      capabilities: const ['pairing.v1'],
      pairedAt: DateTime(2026, 12, 29),
    ),
    status: PeerConnectionStatus.connected,
    latencyMs: 4,
    isActiveTarget: true,
  );

  final nearbyPc = DiscoveredPeer(
    deviceId: 'pc-2',
    deviceName: 'LivingRoom-PC',
    platform: 'windows',
    host: '192.168.1.27',
    httpsPort: 45821,
    certFingerprint: 'b' * 64,
    capabilities: const ['pairing.v1'],
    isPaired: false,
    lastSeenAt: DateTime(2026, 12, 29),
  );

  void expectDeadCenterAlignment(WidgetTester tester) {
    final ringsCenter = tester.getCenter(find.byKey(const Key('hub_orb_rings')));
    final discCenter = tester.getCenter(find.byKey(const Key('hub_orb_disc')));
    final iconCenter = tester.getCenter(find.byKey(const Key('hub_orb_icon')));

    expect((discCenter.dx - ringsCenter.dx).abs(), lessThan(0.5));
    expect((discCenter.dy - ringsCenter.dy).abs(), lessThan(0.5));
    expect((iconCenter.dx - ringsCenter.dx).abs(), lessThan(0.5));
    expect((iconCenter.dy - ringsCenter.dy).abs(), lessThan(0.5));
  }

  setUp(() {
    repo = MockPairingRepo();
    clipboardCubit = MockClipboardCubit();
    when(() => clipboardCubit.state).thenReturn(const ClipboardLoaded());
    when(() => clipboardCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => clipboardCubit.close()).thenAnswer((_) async {});
    transferCubit = MockTransferCubit();
    when(() => transferCubit.state).thenReturn(const TransferLoaded());
    when(() => transferCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => transferCubit.close()).thenAnswer((_) async {});
    remoteCubit = MockRemoteCubit();
    when(() => remoteCubit.state).thenReturn(const RemoteLoaded());
    when(() => remoteCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => remoteCubit.close()).thenAnswer((_) async {});
    inputCubit = MockInputCubit();
    when(() => inputCubit.state).thenReturn(const InputLoaded());
    when(() => inputCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => inputCubit.close()).thenAnswer((_) async {});
    hudCubit = MockHudCubit();
    when(() => hudCubit.state).thenReturn(const HudLoaded());
    when(() => hudCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => hudCubit.close()).thenAnswer((_) async {});
    continuityCubit = MockContinuityCubit();
    when(() => continuityCubit.state).thenReturn(const ContinuityLoaded());
    when(() => continuityCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => continuityCubit.close()).thenAnswer((_) async {});
    bridgeCubit = MockBackgroundBridgeCubit();
    when(() => bridgeCubit.state).thenReturn(
      const BackgroundBridgeLoaded(
        settings: BackgroundBridgeSettings(),
        status: BackgroundBridgeStatus(),
      ),
    );
    when(() => bridgeCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => bridgeCubit.close()).thenAnswer((_) async {});
    peersCtrl = StreamController<List<DiscoveredPeer>>.broadcast();
    sessionCtrl = StreamController<PairingSession?>.broadcast();
    poolCtrl = StreamController<List<PeerSessionState>>.broadcast();
    targetCtrl = StreamController<String?>.broadcast();

    when(() => repo.discoveredPeersStream).thenAnswer((_) => peersCtrl.stream);
    when(() => repo.activePairingSessionStream)
        .thenAnswer((_) => sessionCtrl.stream);
    when(() => repo.peerSessionsStream).thenAnswer((_) => poolCtrl.stream);
    when(() => repo.activeTargetDeviceIdStream)
        .thenAnswer((_) => targetCtrl.stream);
    when(() => repo.initialize()).thenAnswer((_) async => ApiSuccess(localInfo));
    when(() => repo.openPairingSession())
        .thenAnswer((_) async => ApiSuccess(activePairing));
    when(() => repo.getPeerSessions()).thenAnswer((_) async => ApiSuccess([pc1]));
  });

  tearDown(() async {
    await peersCtrl.close();
    await sessionCtrl.close();
    await poolCtrl.close();
    await targetCtrl.close();
  });

  testWidgets('WindowsHubScreen v5 renders cleanly at 1440x900 with dead-center hub orb', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider(
            create: (_) =>
                PairingCubit(repo)..initialize(openHostPairingSession: true),
          ),
          BlocProvider(
            create: (_) => SessionPoolCubit(repo)..startWatching(),
          ),
          BlocProvider<ClipboardCubit>.value(value: clipboardCubit),
          BlocProvider<TransferCubit>.value(value: transferCubit),
          BlocProvider<RemoteCubit>.value(value: remoteCubit),
          BlocProvider<InputCubit>.value(value: inputCubit),
          BlocProvider<HudCubit>.value(value: hudCubit),
          BlocProvider<ContinuityCubit>.value(value: continuityCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: WindowsHubScreen(
            trayWindowService: NoopTrayWindowService(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expectDeadCenterAlignment(tester);
    expect(find.text('TLS 1.3 · Local Mesh'), findsOneWidget);
    expect(find.text('In System Tray'), findsOneWidget);
    expect(find.text('Quit LanBeam'), findsOneWidget);
    expect(find.text('Signal'), findsOneWidget);
    expect(find.text('Pair Device'), findsOneWidget);
    expect(find.text('Pair a Device'), findsOneWidget);

    // Dismiss and reopen floating Pairing Plate cleanly.
    await tester.tap(find.byTooltip('Close pairing plate'));
    await tester.pump();
    expect(find.text('Pair a Device'), findsNothing);

    await tester.tap(find.text('Pair Device'));
    await tester.pump();
    expect(find.text('Pair a Device'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('WindowsHubScreen v5 does not throw ArgumentError at 1060x900 medium width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1060, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider(
            create: (_) =>
                PairingCubit(repo)..initialize(openHostPairingSession: true),
          ),
          BlocProvider(
            create: (_) => SessionPoolCubit(repo)..startWatching(),
          ),
          BlocProvider<ClipboardCubit>.value(value: clipboardCubit),
          BlocProvider<TransferCubit>.value(value: transferCubit),
          BlocProvider<RemoteCubit>.value(value: remoteCubit),
          BlocProvider<InputCubit>.value(value: inputCubit),
          BlocProvider<HudCubit>.value(value: hudCubit),
          BlocProvider<ContinuityCubit>.value(value: continuityCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: WindowsHubScreen(
            trayWindowService: NoopTrayWindowService(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Pair a Device'), findsOneWidget);
  });

  testWidgets('AndroidCompanionScreen v5 renders cleanly at 390x844 with dead-center orb and on-demand PIN sheet', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => PairingCubit(repo)..initialize()),
          BlocProvider(create: (_) => SessionPoolCubit(repo)..startWatching()),
          BlocProvider<ClipboardCubit>.value(value: clipboardCubit),
          BlocProvider<TransferCubit>.value(value: transferCubit),
          BlocProvider<RemoteCubit>.value(value: remoteCubit),
          BlocProvider<InputCubit>.value(value: inputCubit),
          BlocProvider<HudCubit>.value(value: hudCubit),
          BlocProvider<ContinuityCubit>.value(value: continuityCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
        ],
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          home: const AndroidCompanionScreen(),
        ),
      ),
    );
    await tester.pump();
    peersCtrl.add([nearbyPc]);
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expectDeadCenterAlignment(tester);
    expect(find.text('PAIRED HUBS'), findsOneWidget);
    expect(find.text('NEARBY ON LAN'), findsOneWidget);
    expect(find.text('LivingRoom-PC'), findsOneWidget);
    expect(find.text('Scan PC QR'), findsOneWidget);
    expect(find.text('Enter PIN'), findsOneWidget);

    // Open on-demand manual pairing bottom sheet.
    await tester.tap(find.text('Enter PIN'));
    await tester.pumpAndSettle();
    expect(find.text('Enter Pairing PIN'), findsOneWidget);
    expect(find.text('Pair with PIN'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
