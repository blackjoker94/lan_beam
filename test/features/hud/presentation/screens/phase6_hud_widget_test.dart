import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/platform/audio_endpoint_classifier.dart';
import 'package:lan_beam/core/platform/tray_window_service.dart';
import 'package:lan_beam/core/theme/app_theme.dart';
import 'package:lan_beam/features/browser/presentation/cubit/stream_browser_cubit.dart';
import 'package:lan_beam/features/browser/presentation/cubit/stream_browser_state.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_cubit.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_state.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_cubit.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_state.dart';
import 'package:lan_beam/features/bridge/domain/entity/background_bridge_models.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_cubit.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_state.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_cubit.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_state.dart';
import 'package:lan_beam/features/hud/domain/entity/hud_models.dart';
import 'package:lan_beam/features/hud/domain/repo/hud_repo.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_cubit.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_cubit.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_state.dart';
import 'package:lan_beam/features/mesh/domain/entity/auto_backup_models.dart';
import 'package:lan_beam/features/mesh/presentation/cubit/auto_backup_cubit.dart';
import 'package:lan_beam/features/mesh/presentation/cubit/auto_backup_state.dart';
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
import 'package:lan_beam/features/remote/presentation/cubit/remote_cubit.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_state.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_cubit.dart';
import 'package:lan_beam/features/transfer/presentation/cubit/transfer_state.dart';
import 'package:mocktail/mocktail.dart';

class MockPairingRepo extends Mock implements PairingRepo {}

class MockClipboardCubit extends Mock implements ClipboardCubit {}

class MockTransferCubit extends Mock implements TransferCubit {}

class MockRemoteCubit extends Mock implements RemoteCubit {}

class MockInputCubit extends Mock implements InputCubit {}

class MockHudRepo extends Mock implements HudRepo {}

class MockContinuityCubit extends Mock implements ContinuityCubit {}

class MockBackgroundBridgeCubit extends Mock implements BackgroundBridgeCubit {}

class MockAutoBackupCubit extends Mock implements AutoBackupCubit {}

class MockStreamBrowserCubit extends Mock implements StreamBrowserCubit {}

class MockCaptureCubit extends Mock implements CaptureCubit {}

void main() {
  late MockPairingRepo pairingRepo;
  late MockClipboardCubit clipboardCubit;
  late MockTransferCubit transferCubit;
  late MockRemoteCubit remoteCubit;
  late MockInputCubit inputCubit;
  late MockHudRepo hudRepo;
  late MockContinuityCubit continuityCubit;
  late MockBackgroundBridgeCubit bridgeCubit;
  late MockAutoBackupCubit autoBackupCubit;
  late MockStreamBrowserCubit streamBrowserCubit;
  late MockCaptureCubit captureCubit;
  late StreamController<List<DiscoveredPeer>> peersCtrl;
  late StreamController<PairingSession?> sessionCtrl;
  late StreamController<List<PeerSessionState>> poolCtrl;
  late StreamController<String?> targetCtrl;
  late StreamController<Map<String, HostTelemetrySnapshot>> telCtrl;
  late StreamController<Map<String, List<AudioOutputDevice>>> audioCtrl;
  late StreamController<Map<String, PeerBatterySnapshot>> batCtrl;

  final localInfo = LocalDeviceInfo(
    deviceId: 'pc-local',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    localIpv4s: const ['192.168.1.15'],
    httpsPort: 45821,
    isServerListening: true,
    capabilities: const ['pairing.v1', 'hud.telemetry.v1', 'hud.audio.v1', 'wol.v1'],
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

  final offlineHtpc = PeerSessionState(
    device: TrustedDevice(
      deviceId: 'htpc-1',
      deviceName: 'HTPC',
      platform: 'windows',
      certFingerprint: 'b' * 64,
      lastKnownHost: '192.168.1.40',
      lastKnownPort: 45821,
      capabilities: const ['pairing.v1', 'wol.v1'],
      macAddress: 'A4:BB:6D:11:22:33',
      pairedAt: DateTime(2026, 12, 29),
    ),
    status: PeerConnectionStatus.disconnected,
    isActiveTarget: true,
  );

  setUp(() {
    pairingRepo = MockPairingRepo();
    clipboardCubit = MockClipboardCubit();
    transferCubit = MockTransferCubit();
    remoteCubit = MockRemoteCubit();
    inputCubit = MockInputCubit();
    hudRepo = MockHudRepo();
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
    autoBackupCubit = MockAutoBackupCubit();
    when(() => autoBackupCubit.state).thenReturn(
      const AutoBackupLoaded(rules: [], status: AutoBackupStatus()),
    );
    when(() => autoBackupCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => autoBackupCubit.close()).thenAnswer((_) async {});
    streamBrowserCubit = MockStreamBrowserCubit();
    when(() => streamBrowserCubit.state)
        .thenReturn(const StreamBrowserInitial());
    when(() => streamBrowserCubit.stream)
        .thenAnswer((_) => const Stream.empty());
    when(() => streamBrowserCubit.close()).thenAnswer((_) async {});
    captureCubit = MockCaptureCubit();
    when(() => captureCubit.state).thenReturn(const CaptureIdle());
    when(() => captureCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => captureCubit.close()).thenAnswer((_) async {});
    peersCtrl = StreamController<List<DiscoveredPeer>>.broadcast();
    sessionCtrl = StreamController<PairingSession?>.broadcast();
    poolCtrl = StreamController<List<PeerSessionState>>.broadcast();
    targetCtrl = StreamController<String?>.broadcast();
    telCtrl = StreamController<Map<String, HostTelemetrySnapshot>>.broadcast();
    audioCtrl =
        StreamController<Map<String, List<AudioOutputDevice>>>.broadcast();
    batCtrl = StreamController<Map<String, PeerBatterySnapshot>>.broadcast();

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
        .thenAnswer((_) async => ApiSuccess([offlineHtpc]));

    when(() => clipboardCubit.state).thenReturn(const ClipboardLoaded());
    when(() => clipboardCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => clipboardCubit.close()).thenAnswer((_) async {});

    when(() => transferCubit.state).thenReturn(const TransferLoaded());
    when(() => transferCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => transferCubit.close()).thenAnswer((_) async {});

    when(() => remoteCubit.state).thenReturn(const RemoteLoaded());
    when(() => remoteCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => remoteCubit.requestState(any())).thenAnswer((_) async {});
    when(() => remoteCubit.close()).thenAnswer((_) async {});

    when(() => inputCubit.state).thenReturn(const InputLoaded());
    when(() => inputCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => inputCubit.close()).thenAnswer((_) async {});

    when(() => hudRepo.telemetryStream).thenAnswer((_) => telCtrl.stream);
    when(() => hudRepo.audioOutputsStream).thenAnswer((_) => audioCtrl.stream);
    when(() => hudRepo.peerBatteriesStream).thenAnswer((_) => batCtrl.stream);
    when(() => hudRepo.currentTelemetry).thenReturn(const {
      'local': HostTelemetrySnapshot(
        cpuPercent: 24,
        ramUsedMb: 14540,
        ramTotalMb: 32768,
        diskFreeGb: 412,
        diskTotalGb: 1000,
        uptimeSec: 15502,
        hostLabel: 'Gaming-PC',
      ),
    });
    when(() => hudRepo.currentAudioOutputs).thenReturn(const {
      'local': [
        AudioOutputDevice(
          id: 'ep-1',
          name: 'Speakers (Realtek Line)',
          category: AudioEndpointCategory.speakers,
          isDefault: false,
        ),
        AudioOutputDevice(
          id: 'ep-2',
          name: 'Headphones (XM5)',
          category: AudioEndpointCategory.headphones,
          isDefault: true,
        ),
      ],
    });
    when(() => hudRepo.currentPeerBatteries).thenReturn(const {
      'phone-1': PeerBatterySnapshot(
        percent: 82,
        isCharging: false,
        deviceName: 'Pixel 9 Pro',
      ),
    });
    when(() => hudRepo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => hudRepo.wakeDevice(
        macAddress: any(named: 'macAddress'),
        lastKnownHost: any(named: 'lastKnownHost'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(2));
  });

  tearDown(() async {
    await peersCtrl.close();
    await sessionCtrl.close();
    await poolCtrl.close();
    await targetCtrl.close();
    await telCtrl.close();
    await audioCtrl.close();
    await batCtrl.close();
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
      BlocProvider<RemoteCubit>.value(value: remoteCubit),
      BlocProvider<InputCubit>.value(value: inputCubit),
      BlocProvider(create: (_) => HudCubit(hudRepo)..initialize()),
      BlocProvider<ContinuityCubit>.value(value: continuityCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
      BlocProvider<AutoBackupCubit>.value(value: autoBackupCubit),
      BlocProvider<StreamBrowserCubit>.value(value: streamBrowserCubit),
      BlocProvider<CaptureCubit>.value(value: captureCubit),
    ],
    child: MaterialApp(theme: AppTheme.darkTheme, home: home),
  );

  testWidgets('Windows HUD & WoL tab renders 2x2 grid cleanly at 1440x900, 1060x900, and 1200x480', (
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
      await tester.tap(find.text('HUD & WoL'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull, reason: 'Failed at $size');
      expect(find.text('System Telemetry HUD'), findsOneWidget);
      expect(find.text('Audio Output Switcher'), findsOneWidget);
      expect(find.text('Wake-on-LAN'), findsOneWidget);
      expect(find.text('Send Magic Packet'), findsOneWidget);
    }
    addTearDown(() => tester.binding.setSurfaceSize(null));
  });

  testWidgets('Android shows Wake HTPC on offline Signal card and opens More HUD tab', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(const AndroidCompanionScreen(), hostSession: false),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Wake HTPC'), findsOneWidget);

    await tester.tap(find.text('Wake HTPC'));
    await tester.pump();
    verify(
      () => hudRepo.wakeDevice(
        macAddress: 'A4:BB:6D:11:22:33',
        lastKnownHost: '192.168.1.40',
      ),
    ).called(1);

    await tester.tap(find.text('More'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('PC Telemetry HUD'), findsOneWidget);
    expect(find.text('Audio Output Switcher'), findsOneWidget);
    expect(find.text('Wake-on-LAN'), findsOneWidget);
    expect(find.text('Wake PC'), findsOneWidget);
  });
}
