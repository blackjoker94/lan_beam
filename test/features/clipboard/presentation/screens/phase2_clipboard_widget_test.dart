import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/platform/tray_window_service.dart';
import 'package:lan_beam/core/theme/app_theme.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_item.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_target.dart';
import 'package:lan_beam/features/clipboard/domain/entity/shared_beam_draft.dart';
import 'package:lan_beam/features/clipboard/domain/repo/clipboard_repo.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_cubit.dart';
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

class MockClipboardRepo extends Mock implements ClipboardRepo {}

class MockTransferCubit extends Mock implements TransferCubit {}

class MockRemoteCubit extends Mock implements RemoteCubit {}

class MockInputCubit extends Mock implements InputCubit {}

class MockHudCubit extends Mock implements HudCubit {}

class MockContinuityCubit extends Mock implements ContinuityCubit {}

class MockBackgroundBridgeCubit extends Mock implements BackgroundBridgeCubit {}

void main() {
  late MockPairingRepo pairingRepo;
  late MockClipboardRepo clipboardRepo;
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
  late StreamController<List<ClipboardBeamItem>> historyCtrl;
  late StreamController<Set<String>> autoSyncCtrl;
  late StreamController<SharedBeamDraft> shareCtrl;

  final localInfo = LocalDeviceInfo(
    deviceId: 'pc-local',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    localIpv4s: const ['192.168.1.15'],
    httpsPort: 45821,
    isServerListening: true,
    capabilities: const ['pairing.v1', 'clipboard.v1', 'url.v1'],
  );

  final activePairing = PairingSession(
    qrUri:
        'lanbeam://pair?v=1&id=pc-local&name=Gaming-PC&ips=192.168.1.15&port=45821&fp=${'a' * 64}&nonce=n1&pin=482917',
    pin: '482917',
    nonce: 'n1',
    expiresAt: DateTime.now().add(const Duration(minutes: 2)),
    failedAttempts: 0,
    maxAttempts: 5,
    isLocked: false,
  );

  final peer1 = PeerSessionState(
    device: TrustedDevice(
      deviceId: 'phone-1',
      deviceName: 'Pixel 9 Pro',
      platform: 'android',
      certFingerprint: 'b' * 64,
      lastKnownHost: '192.168.1.22',
      lastKnownPort: 45821,
      capabilities: const ['pairing.v1', 'clipboard.v1', 'url.v1'],
      pairedAt: DateTime(2026, 12, 29),
    ),
    status: PeerConnectionStatus.connected,
    latencyMs: 4,
    isActiveTarget: true,
  );

  final sampleUrlItem = ClipboardBeamItem(
    id: 'h1',
    kind: BeamItemKind.url,
    direction: BeamDirection.incoming,
    content: 'https://github.com/blackjoker94/lan_beam',
    sha256: 'c' * 64,
    peerDeviceId: 'phone-1',
    peerDeviceName: 'Pixel 9 Pro',
    timestamp: DateTime.now().subtract(const Duration(seconds: 12)),
  );

  setUpAll(() {
    registerFallbackValue(const ActivePeerTarget());
  });

  setUp(() {
    pairingRepo = MockPairingRepo();
    clipboardRepo = MockClipboardRepo();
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
    historyCtrl = StreamController<List<ClipboardBeamItem>>.broadcast();
    autoSyncCtrl = StreamController<Set<String>>.broadcast();
    shareCtrl = StreamController<SharedBeamDraft>.broadcast();

    when(() => pairingRepo.discoveredPeersStream)
        .thenAnswer((_) => peersCtrl.stream);
    when(() => pairingRepo.activePairingSessionStream)
        .thenAnswer((_) => sessionCtrl.stream);
    when(() => pairingRepo.peerSessionsStream)
        .thenAnswer((_) => poolCtrl.stream);
    when(() => pairingRepo.activeTargetDeviceIdStream)
        .thenAnswer((_) => targetCtrl.stream);
    when(() => pairingRepo.initialize())
        .thenAnswer((_) async => ApiSuccess(localInfo));
    when(() => pairingRepo.openPairingSession())
        .thenAnswer((_) async => ApiSuccess(activePairing));
    when(() => pairingRepo.getPeerSessions())
        .thenAnswer((_) async => ApiSuccess([peer1]));

    when(() => clipboardRepo.historyStream)
        .thenAnswer((_) => historyCtrl.stream);
    when(() => clipboardRepo.autoSyncPeerIdsStream)
        .thenAnswer((_) => autoSyncCtrl.stream);
    when(() => clipboardRepo.incomingShareStream)
        .thenAnswer((_) => shareCtrl.stream);
    when(() => clipboardRepo.currentHistory).thenReturn([sampleUrlItem]);
    when(() => clipboardRepo.currentAutoSyncPeerIds).thenReturn(const {});
    when(() => clipboardRepo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await peersCtrl.close();
    await sessionCtrl.close();
    await poolCtrl.close();
    await targetCtrl.close();
    await historyCtrl.close();
    await autoSyncCtrl.close();
    await shareCtrl.close();
  });

  Widget buildApp(Widget home, {bool hostSession = true}) => MultiBlocProvider(
    providers: [
      BlocProvider(
        create: (_) =>
            PairingCubit(pairingRepo)
              ..initialize(openHostPairingSession: hostSession),
      ),
      BlocProvider(
        create: (_) => SessionPoolCubit(pairingRepo)..startWatching(),
      ),
      BlocProvider(create: (_) => ClipboardCubit(clipboardRepo)..initialize()),
      BlocProvider<TransferCubit>.value(value: transferCubit),
      BlocProvider<RemoteCubit>.value(value: remoteCubit),
      BlocProvider<InputCubit>.value(value: inputCubit),
      BlocProvider<HudCubit>.value(value: hudCubit),
      BlocProvider<ContinuityCubit>.value(value: continuityCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
    ],
    child: MaterialApp(theme: AppTheme.darkTheme, home: home),
  );

  testWidgets('Windows Clipboard tab renders cleanly at 1440x900 and beams text', (
    tester,
  ) async {
    when(
      () => clipboardRepo.pushClipboard(
        text: any(named: 'text'),
        target: any(named: 'target'),
      ),
    ).thenAnswer((_) async => ApiSuccess(sampleUrlItem));

    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(WindowsHubScreen(trayWindowService: NoopTrayWindowService())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('Clipboard'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Clipboard Beam'), findsOneWidget);
    expect(find.text('Recent Beams'), findsOneWidget);
    expect(find.text('Quick URL & Deep-Link Beam'), findsOneWidget);
    expect(find.text('Open in Browser'), findsOneWidget);
    expect(find.text('Memory-only buffer · 0 bytes written to disk'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'hello windows beam');
    await tester.pump();
    await tester.tap(find.text('Beam to Pixel 9 Pro'));
    await tester.pump();

    verify(
      () => clipboardRepo.pushClipboard(
        text: 'hello windows beam',
        target: const ActivePeerTarget(deviceIdOverride: 'phone-1'),
      ),
    ).called(1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows Clipboard tab has zero overflow at 1200x480 short-wide desktop size', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(WindowsHubScreen(trayWindowService: NoopTrayWindowService())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('Clipboard'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Clipboard Beam'), findsOneWidget);
  });

  testWidgets('Windows Clipboard tab has zero overflow at 1060x900 medium width', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1060, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(WindowsHubScreen(trayWindowService: NoopTrayWindowService())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('Clipboard'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Clipboard Beam'), findsOneWidget);
  });

  testWidgets('Android Beam tab switches cleanly at 390x844, opens target picker, and shows incoming Share Sheet banner', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(const AndroidCompanionScreen(), hostSession: false),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Incoming Android Share Sheet draft auto-switches to Beam tab.
    shareCtrl.add(
      SharedBeamDraft(
        text: 'Watch https://youtu.be/abc123',
        detectedUrl: 'https://youtu.be/abc123',
        receivedAt: DateTime.now(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Shared to LanBeam'), findsOneWidget);
    expect(find.text('Open on Pixel 9 Pro'), findsOneWidget);
    expect(find.text('Pull Clipboard'), findsOneWidget);

    // Open Target Picker sheet and verify All Online PCs option exists.
    await tester.tap(find.text('Switch'));
    await tester.pumpAndSettle();
    expect(find.text('Select Beam Target'), findsOneWidget);
    expect(find.text('All Online PCs'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
