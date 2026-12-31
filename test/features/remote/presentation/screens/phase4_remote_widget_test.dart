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
import 'package:lan_beam/features/remote/domain/entity/media_command.dart';
import 'package:lan_beam/features/remote/domain/entity/media_remote_state.dart';
import 'package:lan_beam/features/remote/domain/entity/power_timer_state.dart';
import 'package:lan_beam/features/remote/domain/repo/remote_repo.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_cubit.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_cubit.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_state.dart';
import 'package:mocktail/mocktail.dart';

class MockPairingRepo extends Mock implements PairingRepo {}

class MockClipboardCubit extends Mock implements ClipboardCubit {}

class MockTransferCubit extends Mock implements TransferCubit {}

class MockRemoteRepo extends Mock implements RemoteRepo {}

class MockInputCubit extends Mock implements InputCubit {}

class MockHudCubit extends Mock implements HudCubit {}

class MockContinuityCubit extends Mock implements ContinuityCubit {}

class MockBackgroundBridgeCubit extends Mock implements BackgroundBridgeCubit {}

void main() {
  late MockPairingRepo pairingRepo;
  late MockClipboardCubit clipboardCubit;
  late MockTransferCubit transferCubit;
  late MockRemoteRepo remoteRepo;
  late MockInputCubit inputCubit;
  late MockHudCubit hudCubit;
  late MockContinuityCubit continuityCubit;
  late MockBackgroundBridgeCubit bridgeCubit;
  late StreamController<List<DiscoveredPeer>> peersCtrl;
  late StreamController<PairingSession?> sessionCtrl;
  late StreamController<List<PeerSessionState>> poolCtrl;
  late StreamController<String?> targetCtrl;
  late StreamController<Map<String, RemoteMediaSnapshot>> mediaCtrl;
  late StreamController<Map<String, PowerTimerSnapshot>> powerCtrl;

  final localInfo = LocalDeviceInfo(
    deviceId: 'pc-local',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    localIpv4s: const ['192.168.1.15'],
    httpsPort: 45821,
    isServerListening: true,
    capabilities: const [
      'pairing.v1',
      'clipboard.v1',
      'url.v1',
      'transfer.v1',
      'remote.media.v1',
      'remote.power.v1',
    ],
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

  final pc1 = PeerSessionState(
    device: TrustedDevice(
      deviceId: 'pc-1',
      deviceName: 'Gaming-PC',
      platform: 'windows',
      certFingerprint: 'b' * 64,
      lastKnownHost: '192.168.1.15',
      lastKnownPort: 45821,
      capabilities: const ['pairing.v1', 'remote.media.v1', 'remote.power.v1'],
      pairedAt: DateTime(2026, 12, 29),
    ),
    status: PeerConnectionStatus.connected,
    latencyMs: 4,
    isActiveTarget: true,
  );

  setUpAll(() {
    registerFallbackValue(MediaAction.playPause);
    registerFallbackValue(PowerMode.sleep);
  });

  setUp(() {
    pairingRepo = MockPairingRepo();
    clipboardCubit = MockClipboardCubit();
    transferCubit = MockTransferCubit();
    remoteRepo = MockRemoteRepo();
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
    when(() => bridgeCubit.wakePcScreenWithVibrate(any()))
        .thenAnswer((_) async {});
    when(() => bridgeCubit.close()).thenAnswer((_) async {});
    peersCtrl = StreamController<List<DiscoveredPeer>>.broadcast();
    sessionCtrl = StreamController<PairingSession?>.broadcast();
    poolCtrl = StreamController<List<PeerSessionState>>.broadcast();
    targetCtrl = StreamController<String?>.broadcast();
    mediaCtrl = StreamController<Map<String, RemoteMediaSnapshot>>.broadcast();
    powerCtrl = StreamController<Map<String, PowerTimerSnapshot>>.broadcast();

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
        .thenAnswer((_) async => ApiSuccess([pc1]));

    when(() => clipboardCubit.state).thenReturn(const ClipboardLoaded());
    when(() => clipboardCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => clipboardCubit.close()).thenAnswer((_) async {});

    when(() => transferCubit.state).thenReturn(const TransferLoaded());
    when(() => transferCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => transferCubit.close()).thenAnswer((_) async {});

    when(() => remoteRepo.mediaStatesStream).thenAnswer((_) => mediaCtrl.stream);
    when(() => remoteRepo.powerTimersStream).thenAnswer((_) => powerCtrl.stream);
    when(() => remoteRepo.currentMediaStates).thenReturn({
      'pc-1': const RemoteMediaSnapshot(
        volumePercent: 68,
        activePlayerName: 'PotPlayer',
        activePlayerTitle: 'Blade Runner 2049',
        playerKind: 'potPlayer',
      ),
      'local': const RemoteMediaSnapshot(
        volumePercent: 68,
        activePlayerName: 'PotPlayer',
        activePlayerTitle: 'Blade Runner 2049',
        playerKind: 'potPlayer',
      ),
    });
    when(() => remoteRepo.currentPowerTimers).thenReturn({
      'pc-1': const PowerTimerSnapshot(
        active: true,
        mode: PowerMode.sleep,
        remainingSec: 1694,
      ),
      'local': const PowerTimerSnapshot(
        active: true,
        mode: PowerMode.sleep,
        remainingSec: 1694,
      ),
    });
    when(() => remoteRepo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => remoteRepo.requestRemoteState(
        targetDeviceId: any(named: 'targetDeviceId'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => remoteRepo.sendMediaCommand(
        targetDeviceId: any(named: 'targetDeviceId'),
        action: any(named: 'action'),
        volumePercent: any(named: 'volumePercent'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => remoteRepo.schedulePowerTimer(
        targetDeviceId: any(named: 'targetDeviceId'),
        mode: any(named: 'mode'),
        durationSec: any(named: 'durationSec'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => remoteRepo.cancelPowerTimer(
        targetDeviceId: any(named: 'targetDeviceId'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await peersCtrl.close();
    await sessionCtrl.close();
    await poolCtrl.close();
    await targetCtrl.close();
    await mediaCtrl.close();
    await powerCtrl.close();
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
      BlocProvider<ClipboardCubit>.value(value: clipboardCubit),
      BlocProvider<TransferCubit>.value(value: transferCubit),
      BlocProvider(create: (_) => RemoteCubit(remoteRepo)..initialize()),
      BlocProvider<InputCubit>.value(value: inputCubit),
      BlocProvider<HudCubit>.value(value: hudCubit),
      BlocProvider<ContinuityCubit>.value(value: continuityCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
    ],
    child: MaterialApp(theme: AppTheme.darkTheme, home: home),
  );

  testWidgets('Android Remote tab renders at 390x844 and confirms Shutdown naming target PC', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(const AndroidCompanionScreen(), hostSession: false),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('Remote'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('CONTROLLING: GAMING-PC · 4 ms'), findsOneWidget);
    expect(find.text('PotPlayer'), findsOneWidget);
    expect(find.text('Blade Runner 2049'), findsOneWidget);
    expect(find.text('68%'), findsOneWidget);
    expect(find.text('Sleeping Gaming-PC in 28:14'), findsOneWidget);
    expect(find.text('Wake PC Screen'), findsOneWidget);

    await tester.ensureVisible(find.text('Wake PC Screen'));
    await tester.tap(find.text('Wake PC Screen'));
    await tester.pump();
    verify(() => bridgeCubit.wakePcScreenWithVibrate('pc-1')).called(1);

    await tester.tap(find.text('Shutdown'));
    await tester.pump();
    await tester.ensureVisible(find.text('Schedule Shutdown on Gaming-PC'));
    await tester.tap(find.text('Schedule Shutdown on Gaming-PC'));
    await tester.pumpAndSettle();

    expect(find.text('Confirm Shutdown'), findsOneWidget);
    expect(find.textContaining('Shut down Gaming-PC in 30 minutes?'), findsOneWidget);

    await tester.tap(find.text('Schedule Shutdown'));
    await tester.pumpAndSettle();

    verify(
      () => remoteRepo.schedulePowerTimer(
        targetDeviceId: 'pc-1',
        mode: PowerMode.shutdown,
        durationSec: 1800,
      ),
    ).called(1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Windows Remote tab renders cleanly at 1440x900, 1060x900, and 1200x480', (
    tester,
  ) async {
    for (final size in const [
      Size(1440, 900),
      Size(1060, 900),
      Size(1200, 480),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        buildApp(WindowsHubScreen(trayWindowService: NoopTrayWindowService())),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('Remote'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull, reason: 'Failed at $size');
      expect(find.text('Universal Media Engine'), findsOneWidget);
      expect(find.text('Sleep & Shutdown Timer'), findsOneWidget);
      expect(find.text('28:14'), findsOneWidget);
      expect(find.text('Cancel Timer'), findsOneWidget);
    }
    addTearDown(() => tester.binding.setSurfaceSize(null));
  });
}
