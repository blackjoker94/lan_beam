import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/platform/background_bridge_service.dart';
import 'package:lan_beam/features/bridge/data/datasource/background_bridge_prefs_datasource.dart';
import 'package:lan_beam/features/bridge/data/repo/background_bridge_repo_impl.dart';
import 'package:lan_beam/features/bridge/domain/entity/background_bridge_models.dart';
import 'package:lan_beam/features/capture/domain/repo/capture_repo.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_item.dart';
import 'package:lan_beam/features/clipboard/domain/entity/beam_target.dart';
import 'package:lan_beam/features/clipboard/domain/repo/clipboard_repo.dart';
import 'package:lan_beam/features/hud/domain/repo/hud_repo.dart';
import 'package:lan_beam/features/input/domain/entity/trackpad_input_models.dart';
import 'package:lan_beam/features/input/domain/repo/input_repo.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';
import 'package:lan_beam/features/pairing/domain/repo/pairing_repo.dart';
import 'package:lan_beam/features/remote/domain/entity/media_command.dart';
import 'package:lan_beam/features/remote/domain/entity/media_remote_state.dart';
import 'package:lan_beam/features/remote/domain/repo/remote_repo.dart';
import 'package:mocktail/mocktail.dart';

class _MockPairingRepo extends Mock implements PairingRepo {}

class _MockRemoteRepo extends Mock implements RemoteRepo {}

class _MockCaptureRepo extends Mock implements CaptureRepo {}

class _MockInputRepo extends Mock implements InputRepo {}

class _MockClipboardRepo extends Mock implements ClipboardRepo {}

class _MockHudRepo extends Mock implements HudRepo {}

final class _FakeBridgeService implements BackgroundBridgeService {
  final StreamController<BackgroundBridgeCommand> commands =
      StreamController<BackgroundBridgeCommand>.broadcast();
  bool notifGranted = true;
  int startCalls = 0;
  int syncRuntimeCalls = 0;
  int stopCalls = 0;
  int moveToBackgroundCalls = 0;
  int vibrateCalls = 0;
  int lastVolumePercent = 0;
  bool lastLockScreen = false;
  bool lastVolumeRocker = false;

  @override
  Stream<BackgroundBridgeCommand> get commandsStream => commands.stream;

  @override
  Future<bool> getNotificationPermission() async => notifGranted;

  @override
  Future<bool> requestNotificationPermission() async => notifGranted;

  @override
  Future<bool> startOrUpdateBridge({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  }) async {
    startCalls++;
    lastVolumePercent = volumePercent;
    lastLockScreen = lockScreenMediaEnabled;
    lastVolumeRocker = volumeRockerControlsPc;
    return true;
  }

  @override
  Future<void> syncRuntimeState({
    required String activePcName,
    required bool isPcOnline,
    required String playerName,
    required String playerTitle,
    required int volumePercent,
    required bool isMuted,
    required bool isPrivateListening,
    required bool lockScreenMediaEnabled,
    required bool volumeRockerControlsPc,
  }) async {
    syncRuntimeCalls++;
    lastVolumePercent = volumePercent;
    lastLockScreen = lockScreenMediaEnabled;
    lastVolumeRocker = volumeRockerControlsPc;
  }

  @override
  Future<void> stopBridge() async {
    stopCalls++;
  }

  @override
  Future<bool> isBridgeRunning() async => startCalls > stopCalls;

  @override
  Future<bool> moveToBackground() async {
    moveToBackgroundCalls++;
    return true;
  }

  @override
  Future<void> triggerWakeVibrate() async {
    vibrateCalls++;
  }

  @override
  Future<void> openBatteryOptimizationSettings() async {}

  @override
  Future<void> dispose() async {
    await commands.close();
  }
}

void main() {
  setUpAll(() {
    registerFallbackValue(MediaAction.playPause);
    registerFallbackValue(InputMovieHotkey.screenWake);
    registerFallbackValue(const ActivePeerTarget());
  });

  final sampleDevice = TrustedDevice(
    deviceId: 'pc-1',
    deviceName: 'Gaming-PC',
    platform: 'windows',
    certFingerprint: 'a' * 64,
    lastKnownHost: '192.168.1.10',
    lastKnownPort: 45821,
    capabilities: const ['pairing.v1'],
    macAddress: 'AA:BB:CC:DD:EE:FF',
    pairedAt: DateTime(2026, 1, 1),
    lastSeenAt: DateTime(2026, 1, 1),
  );

  late _FakeBridgeService bridgeService;
  late InMemoryBackgroundBridgePrefsDataSource prefs;
  late _MockPairingRepo pairingRepo;
  late _MockRemoteRepo remoteRepo;
  late _MockCaptureRepo captureRepo;
  late _MockInputRepo inputRepo;
  late _MockClipboardRepo clipboardRepo;
  late _MockHudRepo hudRepo;
  late StreamController<List<PeerSessionState>> sessionsCtrl;
  late StreamController<String?> targetCtrl;
  late StreamController<Map<String, RemoteMediaSnapshot>> mediaCtrl;
  late StreamController<bool> pcAudioCtrl;
  late BackgroundBridgeRepoImpl repo;

  setUp(() {
    bridgeService = _FakeBridgeService();
    prefs = InMemoryBackgroundBridgePrefsDataSource();
    pairingRepo = _MockPairingRepo();
    remoteRepo = _MockRemoteRepo();
    captureRepo = _MockCaptureRepo();
    inputRepo = _MockInputRepo();
    clipboardRepo = _MockClipboardRepo();
    hudRepo = _MockHudRepo();
    sessionsCtrl = StreamController<List<PeerSessionState>>.broadcast();
    targetCtrl = StreamController<String?>.broadcast();
    mediaCtrl = StreamController<Map<String, RemoteMediaSnapshot>>.broadcast();
    pcAudioCtrl = StreamController<bool>.broadcast();

    final onlineSession = PeerSessionState(
      device: sampleDevice,
      status: PeerConnectionStatus.connected,
      latencyMs: 3,
      isActiveTarget: true,
    );

    when(() => pairingRepo.getPeerSessions())
        .thenAnswer((_) async => ApiSuccess([onlineSession]));
    when(() => pairingRepo.peerSessionsStream)
        .thenAnswer((_) => sessionsCtrl.stream);
    when(() => pairingRepo.activeTargetDeviceIdStream)
        .thenAnswer((_) => targetCtrl.stream);

    when(() => remoteRepo.currentMediaStates).thenReturn({
      'pc-1': const RemoteMediaSnapshot(
        volumePercent: 60,
        isMuted: false,
        activePlayerName: 'PotPlayer',
        activePlayerTitle: 'Movie.mkv',
      ),
    });
    when(() => remoteRepo.mediaStatesStream).thenAnswer((_) => mediaCtrl.stream);
    when(
      () => remoteRepo.sendMediaCommand(
        targetDeviceId: any(named: 'targetDeviceId'),
        action: any(named: 'action'),
        volumePercent: any(named: 'volumePercent'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    when(() => captureRepo.isPcAudioActive).thenReturn(false);
    when(() => captureRepo.pcAudioActiveStream).thenAnswer((_) => pcAudioCtrl.stream);
    when(() => captureRepo.startPcAudioListen(any()))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => captureRepo.stopPcAudioListen()).thenAnswer((_) async {});

    when(
      () => inputRepo.sendMovieHotkey(
        targetDeviceId: any(named: 'targetDeviceId'),
        hotkey: any(named: 'hotkey'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    when(() => clipboardRepo.readLocalClipboard())
        .thenAnswer((_) async => const ApiSuccess('copied text'));
    when(
      () => clipboardRepo.pushClipboardImage(target: any(named: 'target')),
    ).thenAnswer(
      (_) async => ApiSuccess(
        ClipboardBeamItem(
          id: 'img-1',
          kind: BeamItemKind.image,
          direction: BeamDirection.outgoing,
          content: 'PNG 10x10',
          sha256: 'hash',
          peerDeviceId: 'pc-1',
          peerDeviceName: 'Gaming-PC',
          timestamp: DateTime(2026, 1, 1),
        ),
      ),
    );
    when(
      () => clipboardRepo.pushClipboard(
        text: any(named: 'text'),
        target: any(named: 'target'),
      ),
    ).thenAnswer(
      (_) async => ApiSuccess(
        ClipboardBeamItem(
          id: 'b-1',
          kind: BeamItemKind.text,
          direction: BeamDirection.outgoing,
          content: 'copied text',
          sha256: 'hash',
          peerDeviceId: 'pc-1',
          peerDeviceName: 'Gaming-PC',
          timestamp: DateTime(2026, 1, 1),
        ),
      ),
    );

    when(
      () => hudRepo.wakeDevice(
        macAddress: any(named: 'macAddress'),
        lastKnownHost: any(named: 'lastKnownHost'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(3));

    repo = BackgroundBridgeRepoImpl(
      bridgeService: bridgeService,
      prefs: prefs,
      pairingRepo: pairingRepo,
      remoteRepo: remoteRepo,
      captureRepo: captureRepo,
      inputRepo: inputRepo,
      clipboardRepo: clipboardRepo,
      hudRepo: hudRepo,
      isAndroidMode: true,
    );
  });

  tearDown(() async {
    await repo.dispose();
    await bridgeService.dispose();
    await sessionsCtrl.close();
    await targetCtrl.close();
    await mediaCtrl.close();
    await pcAudioCtrl.close();
  });

  test('starts bridge on initialize when keepAliveEnabled and stops when disabled', () async {
    await repo.initialize();
    expect(bridgeService.startCalls, 1);
    expect(repo.currentStatus.isServiceRunning, isTrue);

    await repo.updateSettings(
      const BackgroundBridgeSettings(keepAliveEnabled: false),
    );
    expect(bridgeService.stopCalls, 1);
    expect(repo.currentStatus.isServiceRunning, isFalse);
  });

  test('dispatches lock-screen media and volume rocker commands with clamping', () async {
    await repo.initialize();

    bridgeService.commands.add(const BridgeMediaPlayPauseCommand());
    bridgeService.commands.add(const BridgeMediaSeekBackCommand());
    bridgeService.commands.add(const BridgeMediaSeekForwardCommand());
    bridgeService.commands.add(const BridgeMediaMuteToggleCommand());
    bridgeService.commands.add(const BridgeVolumeStepCommand(5));
    bridgeService.commands.add(const BridgeVolumeSetCommand(120));
    await Future<void>.delayed(Duration.zero);

    verify(() => remoteRepo.sendMediaCommand(targetDeviceId: 'pc-1', action: MediaAction.playPause)).called(1);
    verify(() => remoteRepo.sendMediaCommand(targetDeviceId: 'pc-1', action: MediaAction.seekBack)).called(1);
    verify(() => remoteRepo.sendMediaCommand(targetDeviceId: 'pc-1', action: MediaAction.seekForward)).called(1);
    verify(() => remoteRepo.sendMediaCommand(targetDeviceId: 'pc-1', action: MediaAction.muteToggle)).called(1);
    verify(() => remoteRepo.sendMediaCommand(targetDeviceId: 'pc-1', action: MediaAction.volumeSet, volumePercent: 65)).called(1);
    verify(() => remoteRepo.sendMediaCommand(targetDeviceId: 'pc-1', action: MediaAction.volumeSet, volumePercent: 100)).called(1);
  });

  test('wakePcScreenWithVibrate triggers haptic pulse and sends screenWake hotkey', () async {
    await repo.initialize();
    final res = await repo.wakePcScreenWithVibrate('pc-1');
    expect(res, isA<ApiSuccess<void>>());
    expect(bridgeService.vibrateCalls, 1);
    verify(
      () => inputRepo.sendMovieHotkey(
        targetDeviceId: 'pc-1',
        hotkey: InputMovieHotkey.screenWake,
      ),
    ).called(1);
  });

  test('wake_pc_or_screen QS tile wakes display when online and sends WoL when offline', () async {
    await repo.initialize();
    bridgeService.commands.add(const BridgeWakePcOrScreenCommand());
    await Future<void>.delayed(Duration.zero);
    verify(
      () => inputRepo.sendMovieHotkey(
        targetDeviceId: 'pc-1',
        hotkey: InputMovieHotkey.screenWake,
      ),
    ).called(1);

    sessionsCtrl.add([
      PeerSessionState(
        device: sampleDevice,
        status: PeerConnectionStatus.disconnected,
        isActiveTarget: true,
      ),
    ]);
    await Future<void>.delayed(Duration.zero);

    bridgeService.commands.add(const BridgeWakePcOrScreenCommand());
    await Future<void>.delayed(Duration.zero);
    verify(
      () => hudRepo.wakeDevice(
        macAddress: 'AA:BB:CC:DD:EE:FF',
        lastKnownHost: '192.168.1.10',
      ),
    ).called(1);
  });

  test('beam_clipboard QS tile beams local clipboard text to active PC', () async {
    await repo.initialize();
    bridgeService.commands.add(const BridgeBeamClipboardCommand());
    await Future<void>.delayed(Duration.zero);
    verify(
      () => clipboardRepo.pushClipboard(
        text: 'copied text',
        target: any(named: 'target'),
      ),
    ).called(1);
  });

  test('beam_clipboard falls back to pushClipboardImage when text is empty', () async {
    when(() => clipboardRepo.readLocalClipboard())
        .thenAnswer((_) async => const ApiSuccess('   '));
    await repo.initialize();
    bridgeService.commands.add(const BridgeBeamClipboardCommand());
    await Future<void>.delayed(Duration.zero);
    verify(
      () => clipboardRepo.pushClipboardImage(target: any(named: 'target')),
    ).called(1);
  });

  test('cold-start QS command waits briefly for connecting peer to come online', () async {
    final connectingSession = PeerSessionState(
      device: sampleDevice,
      status: PeerConnectionStatus.connecting,
      isActiveTarget: true,
    );
    when(() => pairingRepo.getPeerSessions())
        .thenAnswer((_) async => ApiSuccess([connectingSession]));

    final coldRepo = BackgroundBridgeRepoImpl(
      bridgeService: bridgeService,
      prefs: prefs,
      pairingRepo: pairingRepo,
      remoteRepo: remoteRepo,
      captureRepo: captureRepo,
      inputRepo: inputRepo,
      clipboardRepo: clipboardRepo,
      hudRepo: hudRepo,
      isAndroidMode: true,
      coldStartConnectTimeout: const Duration(milliseconds: 250),
    );
    addTearDown(coldRepo.dispose);

    await coldRepo.initialize();
    bridgeService.commands.add(const BridgeWakePcOrScreenCommand());
    await Future<void>.delayed(const Duration(milliseconds: 20));

    sessionsCtrl.add([
      PeerSessionState(
        device: sampleDevice,
        status: PeerConnectionStatus.connected,
        latencyMs: 2,
        isActiveTarget: true,
      ),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    verify(
      () => inputRepo.sendMovieHotkey(
        targetDeviceId: 'pc-1',
        hotkey: InputMovieHotkey.screenWake,
      ),
    ).called(1);
    verifyNever(
      () => hudRepo.wakeDevice(
        macAddress: any(named: 'macAddress'),
        lastKnownHost: any(named: 'lastKnownHost'),
      ),
    );
  });

  test('stop_service while Private Listening and keepAlive are active stops both cleanly', () async {
    when(() => captureRepo.isPcAudioActive).thenReturn(true);
    await repo.initialize();
    expect(repo.currentStatus.isServiceRunning, isTrue);

    bridgeService.commands.add(const BridgeStopServiceCommand());
    await Future<void>.delayed(Duration.zero);

    verify(() => captureRepo.stopPcAudioListen()).called(1);
    expect(repo.currentSettings.keepAliveEnabled, isFalse);
    expect(repo.currentStatus.isServiceRunning, isFalse);
    expect(bridgeService.stopCalls, 1);
  });

  test('keepAlive disabled syncs runtime state without repeatedly stopping bridge', () async {
    prefs = InMemoryBackgroundBridgePrefsDataSource(
      initial: const BackgroundBridgeSettings(keepAliveEnabled: false),
    );
    final fgRepo = BackgroundBridgeRepoImpl(
      bridgeService: bridgeService,
      prefs: prefs,
      pairingRepo: pairingRepo,
      remoteRepo: remoteRepo,
      captureRepo: captureRepo,
      inputRepo: inputRepo,
      clipboardRepo: clipboardRepo,
      hudRepo: hudRepo,
      isAndroidMode: true,
    );
    addTearDown(fgRepo.dispose);

    await fgRepo.initialize();
    expect(bridgeService.syncRuntimeCalls, 1);
    expect(bridgeService.stopCalls, 1);

    mediaCtrl.add({
      'pc-1': const RemoteMediaSnapshot(
        volumePercent: 75,
        isMuted: false,
        activePlayerName: 'Brave',
        activePlayerTitle: 'Video',
      ),
    });
    await Future<void>.delayed(Duration.zero);

    expect(bridgeService.syncRuntimeCalls, 2);
    expect(bridgeService.lastVolumePercent, 75);
    expect(bridgeService.stopCalls, 1);
  });

  test('wakePcScreenWithVibrate sends WoL with vibrate when PC is offline with MAC', () async {
    when(() => pairingRepo.getPeerSessions()).thenAnswer(
      (_) async => ApiSuccess([
        PeerSessionState(
          device: sampleDevice,
          status: PeerConnectionStatus.disconnected,
          isActiveTarget: true,
        ),
      ]),
    );
    await repo.initialize();

    final res = await repo.wakePcScreenWithVibrate('pc-1');
    expect(res, isA<ApiSuccess<void>>());
    expect(bridgeService.vibrateCalls, 1);
    verify(
      () => hudRepo.wakeDevice(
        macAddress: 'AA:BB:CC:DD:EE:FF',
        lastKnownHost: '192.168.1.10',
      ),
    ).called(1);
    verifyNever(
      () => inputRepo.sendMovieHotkey(
        targetDeviceId: any(named: 'targetDeviceId'),
        hotkey: any(named: 'hotkey'),
      ),
    );
  });
}
