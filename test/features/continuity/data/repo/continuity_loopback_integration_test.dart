import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/platform/continuity_platform_service.dart';
import 'package:lan_beam/core/platform/media_control_service.dart';
import 'package:lan_beam/core/platform/media_player_router.dart';
import 'package:lan_beam/core/platform/system_clipboard_service.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/features/continuity/data/datasource/continuity_prefs_datasource.dart';
import 'package:lan_beam/features/continuity/data/repo/continuity_repo_impl.dart';
import 'package:lan_beam/features/continuity/domain/entity/continuity_models.dart';
import 'package:lan_beam/features/pairing/data/datasource/pairing_http_client_datasource.dart';
import 'package:lan_beam/features/pairing/data/datasource/trusted_device_local_datasource.dart';
import 'package:lan_beam/features/pairing/data/repo/pairing_repo_impl.dart';
import 'package:lan_beam/features/pairing/domain/entity/pairing_session.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';

import '../../../../helpers/in_memory_secure_store.dart';

final class _LoopbackNetworkHelper implements NetworkInterfaceHelper {
  const _LoopbackNetworkHelper();

  @override
  Future<List<NetworkInterfaceEndpoint>> getActiveIpv4Endpoints() async =>
      const [];

  @override
  Future<List<String>> getLocalIpv4Addresses() async => const ['127.0.0.1'];

  @override
  Future<String?> getPrimaryMacAddress() async => 'A4:BB:6D:11:22:33';
}

final class _FakeContinuityPlatform implements ContinuityPlatformService {
  final StreamController<LocalContinuityEvent> ctrl =
      StreamController<LocalContinuityEvent>.broadcast();
  int startRingCalls = 0;
  int stopRingCalls = 0;

  @override
  Stream<LocalContinuityEvent> get events => ctrl.stream;

  @override
  Future<ContinuityPermissionsStatus> getPermissionsStatus() async =>
      const ContinuityPermissionsStatus(
        phoneStateGranted: true,
        notificationAccessGranted: true,
      );

  @override
  Future<bool> requestPhoneStatePermission() async => true;

  @override
  Future<bool> openNotificationAccessSettings() async => true;

  @override
  Future<bool> startLocatorRing({required int durationSec}) async {
    startRingCalls++;
    ctrl.add(const LocalLocatorStateEvent(true));
    return true;
  }

  @override
  Future<bool> stopLocatorRing() async {
    stopRingCalls++;
    ctrl.add(const LocalLocatorStateEvent(false));
    return true;
  }

  @override
  Future<void> dispose() async {
    await ctrl.close();
  }
}

final class _FakeMediaService implements MediaControlService {
  final List<String> commands = [];

  @override
  Future<LocalMediaState> readMediaState() async => const LocalMediaState(
    volumePercent: 50,
    isMuted: false,
    activePlayerName: 'PotPlayer',
    activePlayerTitle: 'Movie',
    playerKind: MediaPlayerKind.potPlayer,
  );

  @override
  Future<LocalMediaState> executeCommand({
    required String action,
    int? value,
  }) async {
    commands.add(action);
    return readMediaState();
  }
}

final class _FakeClipboard implements SystemClipboardService {
  String? lastWritten;

  @override
  Future<String?> readText() async => lastWritten;

  @override
  Future<void> writeText(String text) async {
    lastWritten = text;
  }

  @override
  Future<ClipboardImagePayload?> readImagePng() async => null;

  @override
  Future<void> writeImagePng(Uint8List pngBytes) async {}

  @override
  Future<ClipboardImagePayload?> pickImageAsPng() async => null;
}

final class _MemoryPrefs implements ContinuityPrefsDataSource {
  ContinuitySettings settings;

  _MemoryPrefs(this.settings);

  @override
  Future<ContinuitySettings> loadSettings() async => settings;

  @override
  Future<void> saveSettings(ContinuitySettings next) async {
    settings = next;
  }
}

final class _ContinuityNode {
  final PairingRepoImpl pairingRepo;
  final LanPeerMessageTransport transport;
  final ContinuityRepoImpl repo;
  final _FakeContinuityPlatform platform;
  final _FakeMediaService media;
  final _FakeClipboard clipboard;

  const _ContinuityNode({
    required this.pairingRepo,
    required this.transport,
    required this.repo,
    required this.platform,
    required this.media,
    required this.clipboard,
  });

  Future<void> dispose() async {
    await repo.dispose();
    await pairingRepo.dispose();
    await transport.dispose();
  }
}

Future<_ContinuityNode> _createNode({
  required String name,
  required bool isServer,
  required ContinuitySettings initialSettings,
}) async {
  final store = InMemorySecureKeyValueStore();
  final certService = CertificateService(store);
  final localDs = TrustedDeviceLocalDataSource(store);
  final httpClient = PairingHttpClientDataSource(certService);
  final transport = LanPeerMessageTransport();
  final platform = _FakeContinuityPlatform();
  final media = _FakeMediaService();
  final clipboard = _FakeClipboard();

  final pairingRepo = PairingRepoImpl(
    certificateService: certService,
    localDataSource: localDs,
    httpClientDataSource: httpClient,
    networkHelper: const _LoopbackNetworkHelper(),
    messageTransport: transport,
    startServer: isServer,
    enableDiscovery: false,
    serverPort: 0,
    serverBindAddress: InternetAddress.loopbackIPv4,
    deviceNameOverride: name,
    platformOverride: isServer ? 'windows' : 'android',
    wsPingInterval: const Duration(milliseconds: 80),
    wsPongTimeout: const Duration(seconds: 2),
    reconnectBackoff: const [Duration(milliseconds: 100)],
  );

  final repo = ContinuityRepoImpl(
    transport: transport,
    platformService: platform,
    mediaService: media,
    clipboardService: clipboard,
    prefsDataSource: _MemoryPrefs(initialSettings),
    isServerMode: isServer,
  );

  return _ContinuityNode(
    pairingRepo: pairingRepo,
    transport: transport,
    repo: repo,
    platform: platform,
    media: media,
    clipboard: clipboard,
  );
}

Future<void> _pairNodes(_ContinuityNode host, _ContinuityNode client) async {
  final sessionRes = await host.pairingRepo.openPairingSession();
  final session = (sessionRes as ApiSuccess<PairingSession>).data;
  final pairRes = await client.pairingRepo.pairWithQrUri(session.qrUri);
  expect(pairRes, isA<ApiSuccess<TrustedDevice>>());

  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final hostRes = await host.pairingRepo.getPeerSessions();
    final clientRes = await client.pairingRepo.getPeerSessions();
    final hostOnline =
        hostRes is ApiSuccess<List<PeerSessionState>> &&
        hostRes.data.any((s) => s.status == PeerConnectionStatus.connected);
    final clientOnline =
        clientRes is ApiSuccess<List<PeerSessionState>> &&
        clientRes.data.any((s) => s.status == PeerConnectionStatus.connected);
    if (hostOnline && clientOnline) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('Loopback WSS nodes did not reach connected state in time.');
}

void main() {
  test('pinned-TLS WSS pauses once per call, mirrors OTP with auto-copy, and rings/stops phone', () async {
    final host = await _createNode(
      name: 'Gaming-PC',
      isServer: true,
      initialSettings: const ContinuitySettings(
        autoPauseOnCall: true,
        autoResumeAfterCall: true,
        autoCopyOtp: true,
      ),
    );
    final phone = await _createNode(
      name: 'Pixel-9-Pro',
      isServer: false,
      initialSettings: const ContinuitySettings(
        autoPauseOnCall: true,
        mirrorNotifications: true,
      ),
    );

    try {
      await host.pairingRepo.initialize();
      await phone.pairingRepo.initialize();
      await host.repo.initialize();
      await phone.repo.initialize();
      await _pairNodes(host, phone);

      final phoneDeviceId = ((await host.pairingRepo.getPeerSessions())
              as ApiSuccess<List<PeerSessionState>>)
          .data
          .first
          .device
          .deviceId;

      // Call ringing -> offhook pauses once, idle resumes once.
      final pausedFuture = host.repo.statusStream.firstWhere(
        (s) => s.activeCallState == PhoneCallState.ringing && s.pausedByCall,
      );
      phone.platform.ctrl.add(
        const LocalCallStateEvent(CallLifecycleState.ringing),
      );
      await pausedFuture.timeout(const Duration(seconds: 3));
      phone.platform.ctrl.add(
        const LocalCallStateEvent(CallLifecycleState.offhook),
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(host.media.commands.length, 1);

      final idleFuture = host.repo.statusStream.firstWhere(
        (s) => s.activeCallState == PhoneCallState.idle && !s.pausedByCall,
      );
      phone.platform.ctrl.add(
        const LocalCallStateEvent(CallLifecycleState.idle),
      );
      await idleFuture.timeout(const Duration(seconds: 3));
      expect(host.media.commands.length, 2);

      // Notification with OTP mirrors and auto-copies.
      final notifFuture = host.repo.notificationsStream.firstWhere(
        (list) => list.isNotEmpty && list.first.otpCode == '492815',
      );
      phone.platform.ctrl.add(
        const LocalNotificationEvent(
          appName: 'Messages',
          title: 'Bank Alert',
          body: 'Your login code is 492 815',
          timestampMs: 1767012345000,
        ),
      );
      await notifFuture.timeout(const Duration(seconds: 3));
      expect(host.clipboard.lastWritten, '492815');

      // Find My Phone start & stop.
      final phoneRingingFuture = phone.repo.statusStream.firstWhere(
        (s) => s.isPhoneRinging,
      );
      await host.repo.ringPhone(targetDeviceId: phoneDeviceId);
      await phoneRingingFuture.timeout(const Duration(seconds: 3));
      expect(phone.platform.startRingCalls, 1);

      final phoneStoppedFuture = phone.repo.statusStream.firstWhere(
        (s) => !s.isPhoneRinging,
      );
      await host.repo.stopPhoneRing(targetDeviceId: phoneDeviceId);
      await phoneStoppedFuture.timeout(const Duration(seconds: 3));
      expect(phone.platform.stopRingCalls, 1);
    } finally {
      await phone.dispose();
      await host.dispose();
    }
  });
}
