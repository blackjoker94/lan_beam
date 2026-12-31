import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/platform/tray_window_service.dart';
import 'package:lan_beam/core/theme/app_theme.dart';
import 'package:lan_beam/features/browser/presentation/cubit/stream_browser_cubit.dart';
import 'package:lan_beam/features/browser/presentation/cubit/stream_browser_state.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_cubit.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_state.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_cubit.dart';
import 'package:lan_beam/features/clipboard/presentation/cubit/clipboard_state.dart';
import 'package:lan_beam/features/continuity/domain/entity/continuity_models.dart';
import 'package:lan_beam/features/continuity/domain/repo/continuity_repo.dart';
import 'package:lan_beam/features/bridge/domain/entity/background_bridge_models.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_cubit.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_state.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_cubit.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_cubit.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_state.dart';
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

class MockHudCubit extends Mock implements HudCubit {}

class MockContinuityRepo extends Mock implements ContinuityRepo {}

class MockAutoBackupCubit extends Mock implements AutoBackupCubit {}

class MockStreamBrowserCubit extends Mock implements StreamBrowserCubit {}

class MockCaptureCubit extends Mock implements CaptureCubit {}

class MockBackgroundBridgeCubit extends Mock implements BackgroundBridgeCubit {}

void main() {
  late MockPairingRepo pairingRepo;
  late MockClipboardCubit clipboardCubit;
  late MockTransferCubit transferCubit;
  late MockRemoteCubit remoteCubit;
  late MockInputCubit inputCubit;
  late MockHudCubit hudCubit;
  late MockContinuityRepo continuityRepo;
  late MockAutoBackupCubit autoBackupCubit;
  late MockStreamBrowserCubit streamBrowserCubit;
  late MockCaptureCubit captureCubit;
  late MockBackgroundBridgeCubit bridgeCubit;
  late StreamController<List<DiscoveredPeer>> peersCtrl;
  late StreamController<PairingSession?> sessionCtrl;
  late StreamController<List<PeerSessionState>> poolCtrl;
  late StreamController<String?> targetCtrl;
  late StreamController<ContinuitySettings> settingsCtrl;
  late StreamController<ContinuityStatus> statusCtrl;
  late StreamController<List<MirroredNotification>> notifCtrl;

  final localInfo = LocalDeviceInfo(
    deviceId: 'pc-local',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    localIpv4s: const ['192.168.1.15'],
    httpsPort: 45821,
    isServerListening: true,
    capabilities: const ['pairing.v1', 'continuity.call.v1', 'continuity.otp.v1', 'continuity.locator.v1'],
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

  final onlinePhone = PeerSessionState(
    device: TrustedDevice(
      deviceId: 'phone-1',
      deviceName: 'Pixel 9 Pro',
      platform: 'android',
      certFingerprint: 'b' * 64,
      lastKnownHost: '192.168.1.22',
      lastKnownPort: 45821,
      capabilities: const ['pairing.v1', 'continuity.call.v1', 'continuity.otp.v1', 'continuity.locator.v1'],
      pairedAt: DateTime(2026, 12, 29),
    ),
    status: PeerConnectionStatus.connected,
    latencyMs: 4,
    isActiveTarget: true,
  );

  final sampleOtp = MirroredNotification(
    id: 'otp-1',
    peerDeviceId: 'phone-1',
    peerDeviceName: 'Pixel 9 Pro',
    appName: 'SMS Mirror',
    title: 'Bank Alert',
    body: 'Bank Alert: Your login code is 492 815',
    otpCode: '492815',
    formattedOtp: '492 815',
    receivedAt: DateTime(2026, 12, 29),
  );

  setUpAll(() {
    registerFallbackValue(const ContinuitySettings());
  });

  setUp(() {
    pairingRepo = MockPairingRepo();
    clipboardCubit = MockClipboardCubit();
    transferCubit = MockTransferCubit();
    remoteCubit = MockRemoteCubit();
    inputCubit = MockInputCubit();
    hudCubit = MockHudCubit();
    continuityRepo = MockContinuityRepo();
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
    settingsCtrl = StreamController<ContinuitySettings>.broadcast();
    statusCtrl = StreamController<ContinuityStatus>.broadcast();
    notifCtrl = StreamController<List<MirroredNotification>>.broadcast();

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
        .thenAnswer((_) async => ApiSuccess([onlinePhone]));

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

    when(() => hudCubit.state).thenReturn(const HudLoaded());
    when(() => hudCubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => hudCubit.refreshTarget(any())).thenAnswer((_) async {});
    when(() => hudCubit.close()).thenAnswer((_) async {});

    when(() => continuityRepo.settingsStream)
        .thenAnswer((_) => settingsCtrl.stream);
    when(() => continuityRepo.statusStream)
        .thenAnswer((_) => statusCtrl.stream);
    when(() => continuityRepo.notificationsStream)
        .thenAnswer((_) => notifCtrl.stream);
    when(() => continuityRepo.currentSettings)
        .thenReturn(const ContinuitySettings());
    when(() => continuityRepo.currentStatus)
        .thenReturn(const ContinuityStatus(isPhoneRinging: false));
    when(() => continuityRepo.currentNotifications).thenReturn([sampleOtp]);
    when(() => continuityRepo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => continuityRepo.copyOtpToClipboard('492815'))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => continuityRepo.ringPhone(
        targetDeviceId: 'phone-1',
        durationSec: any(named: 'durationSec'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await peersCtrl.close();
    await sessionCtrl.close();
    await poolCtrl.close();
    await targetCtrl.close();
    await settingsCtrl.close();
    await statusCtrl.close();
    await notifCtrl.close();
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
      BlocProvider<HudCubit>.value(value: hudCubit),
      BlocProvider(create: (_) => ContinuityCubit(continuityRepo)..initialize()),
      BlocProvider<AutoBackupCubit>.value(value: autoBackupCubit),
      BlocProvider<StreamBrowserCubit>.value(value: streamBrowserCubit),
      BlocProvider<CaptureCubit>.value(value: captureCubit),
      BlocProvider<BackgroundBridgeCubit>.value(value: bridgeCubit),
    ],
    child: MaterialApp(theme: AppTheme.darkTheme, home: home),
  );

  testWidgets('Windows Continuity card renders OTP copy and Find My Phone cleanly across sizes', (
    tester,
  ) async {
    for (final size in const [
      Size(1440, 900),
      Size(1200, 580),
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
      expect(find.text('Smart Continuity & OTP Mirror'), findsOneWidget);
      expect(find.text('Find My Phone'), findsOneWidget);
      expect(find.text('Copy OTP 492 815'), findsOneWidget);
    }

    await tester.ensureVisible(find.text('Copy OTP 492 815'));
    await tester.tap(find.text('Copy OTP 492 815'));
    await tester.pump();
    verify(() => continuityRepo.copyOtpToClipboard('492815')).called(1);

    await tester.ensureVisible(find.text('Find My Phone'));
    await tester.tap(find.text('Find My Phone'));
    await tester.pump();
    verify(
      () => continuityRepo.ringPhone(
        targetDeviceId: 'phone-1',
        durationSec: any(named: 'durationSec'),
      ),
    ).called(1);

    addTearDown(() => tester.binding.setSurfaceSize(null));
  });

  testWidgets('Android More tab shows Smart Continuity card and ringing stop banner', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      buildApp(const AndroidCompanionScreen(), hostSession: false),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('More'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    statusCtrl.add(const ContinuityStatus(isPhoneRinging: true));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Smart Continuity'), findsOneWidget);
    expect(find.text('Phone Locator Ringing'), findsOneWidget);
    expect(find.text('Stop'), findsOneWidget);
    expect(find.text('Call Auto-Pause Signal'), findsOneWidget);
    expect(find.text('Mirror Notifications & OTPs'), findsOneWidget);
  });
}
