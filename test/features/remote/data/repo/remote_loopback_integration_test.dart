import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/platform/media_control_service.dart';
import 'package:lan_beam/core/platform/media_player_router.dart';
import 'package:lan_beam/core/platform/power_control_service.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/features/pairing/data/datasource/pairing_http_client_datasource.dart';
import 'package:lan_beam/features/pairing/data/datasource/trusted_device_local_datasource.dart';
import 'package:lan_beam/features/pairing/data/repo/pairing_repo_impl.dart';
import 'package:lan_beam/features/pairing/domain/entity/pairing_session.dart';
import 'package:lan_beam/features/pairing/domain/entity/peer_session_status.dart';
import 'package:lan_beam/features/pairing/domain/entity/trusted_device.dart';
import 'package:lan_beam/features/remote/data/repo/remote_repo_impl.dart';
import 'package:lan_beam/features/remote/domain/entity/media_command.dart';
import 'package:lan_beam/features/remote/domain/entity/power_timer_state.dart';

import '../../../../helpers/in_memory_secure_store.dart';

final class _LoopbackNetworkHelper implements NetworkInterfaceHelper {
  const _LoopbackNetworkHelper();

  @override
  Future<List<NetworkInterfaceEndpoint>> getActiveIpv4Endpoints() async =>
      const [];

  @override
  Future<List<String>> getLocalIpv4Addresses() async => const ['127.0.0.1'];

  @override
  Future<String?> getPrimaryMacAddress() async => 'AA:BB:CC:DD:EE:04';
}

final class _FakeMediaControlService implements MediaControlService {
  int volume = 45;
  bool muted = false;
  final List<String> executedActions = [];

  LocalMediaState get _snapshot => LocalMediaState(
    volumePercent: volume,
    isMuted: muted,
    activePlayerName: 'PotPlayer',
    activePlayerTitle: 'Blade Runner 2049',
    playerKind: MediaPlayerKind.potPlayer,
  );

  @override
  Future<LocalMediaState> readMediaState() async => _snapshot;

  @override
  Future<LocalMediaState> executeCommand({
    required String action,
    int? value,
  }) async {
    executedActions.add(action);
    if (action == 'volume_set' && value != null) {
      volume = value.clamp(0, 100);
    } else if (action == 'mute_toggle') {
      muted = !muted;
    }
    return _snapshot;
  }
}

final class _FakePowerExecutor implements PowerActionExecutor {
  int sleepCalls = 0;
  int shutdownCalls = 0;

  @override
  Future<bool> sleepNow() async {
    sleepCalls++;
    return true;
  }

  @override
  Future<bool> shutdownNow() async {
    shutdownCalls++;
    return true;
  }
}

final class _RemoteNode {
  final PairingRepoImpl pairingRepo;
  final LanPeerMessageTransport transport;
  final RemoteRepoImpl remoteRepo;
  final _FakeMediaControlService mediaService;
  final PowerTimerService powerTimerService;
  final _FakePowerExecutor powerExecutor;

  const _RemoteNode({
    required this.pairingRepo,
    required this.transport,
    required this.remoteRepo,
    required this.mediaService,
    required this.powerTimerService,
    required this.powerExecutor,
  });

  Future<void> dispose() async {
    await remoteRepo.dispose();
    await powerTimerService.dispose();
    await pairingRepo.dispose();
    await transport.dispose();
  }
}

Future<_RemoteNode> _createNode({
  required String name,
  required bool isServer,
}) async {
  final store = InMemorySecureKeyValueStore();
  final certService = CertificateService(store);
  final localDataSource = TrustedDeviceLocalDataSource(store);
  final httpClient = PairingHttpClientDataSource(certService);
  final transport = LanPeerMessageTransport();

  final pairingRepo = PairingRepoImpl(
    certificateService: certService,
    localDataSource: localDataSource,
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

  final mediaService = _FakeMediaControlService();
  final powerExecutor = _FakePowerExecutor();
  final powerTimerService = PowerTimerService(executor: powerExecutor);
  final remoteRepo = RemoteRepoImpl(
    transport: transport,
    mediaService: mediaService,
    powerTimerService: powerTimerService,
    isServerMode: isServer,
    statePollInterval: const Duration(seconds: 30),
  );

  return _RemoteNode(
    pairingRepo: pairingRepo,
    transport: transport,
    remoteRepo: remoteRepo,
    mediaService: mediaService,
    powerTimerService: powerTimerService,
    powerExecutor: powerExecutor,
  );
}

Future<void> _pairNodes(_RemoteNode host, _RemoteNode client) async {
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
  test('pinned-TLS loopback WSS syncs media state, commands, power timer, and 2-way cancel', () async {
    final host = await _createNode(name: 'Gaming-PC', isServer: true);
    final phone = await _createNode(name: 'Pixel-9-Pro', isServer: false);

    try {
      await host.pairingRepo.initialize();
      await phone.pairingRepo.initialize();
      await host.remoteRepo.initialize();
      await phone.remoteRepo.initialize();
      await _pairNodes(host, phone);

      final phoneSessionsRes = await phone.pairingRepo.getPeerSessions();
      final phoneSessions =
          (phoneSessionsRes as ApiSuccess<List<PeerSessionState>>).data;
      final hostDeviceId = phoneSessions.isEmpty
          ? fail('Phone has no peer session')
          : phoneSessions.first.device.deviceId;

      final mediaFuture = phone.remoteRepo.mediaStatesStream.firstWhere(
        (m) =>
            m[hostDeviceId]?.volumePercent == 78 &&
            m[hostDeviceId]?.activePlayerName == 'PotPlayer',
      );

      final cmdRes = await phone.remoteRepo.sendMediaCommand(
        targetDeviceId: hostDeviceId,
        action: MediaAction.volumeSet,
        volumePercent: 78,
      );
      expect(cmdRes, isA<ApiSuccess<void>>());

      final syncedMedia = (await mediaFuture.timeout(
        const Duration(seconds: 3),
      ))[hostDeviceId]!;
      expect(syncedMedia.activePlayerName, 'PotPlayer');
      expect(syncedMedia.volumePercent, 78);
      expect(host.mediaService.executedActions, contains('volume_set'));

      final activePowerFuture = phone.remoteRepo.powerTimersStream.firstWhere(
        (m) => m[hostDeviceId]?.active == true,
      );
      final scheduleRes = await phone.remoteRepo.schedulePowerTimer(
        targetDeviceId: hostDeviceId,
        mode: PowerMode.sleep,
        durationSec: 120,
      );
      expect(scheduleRes, isA<ApiSuccess<void>>());

      final syncedPower = (await activePowerFuture.timeout(
        const Duration(seconds: 3),
      ))[hostDeviceId]!;
      expect(syncedPower.mode, PowerMode.sleep);
      expect(syncedPower.remainingSec, inInclusiveRange(118, 120));

      final cancelFuture = phone.remoteRepo.powerTimersStream.firstWhere(
        (m) => m[hostDeviceId]?.active == false,
      );
      // Cancel from host PC side and confirm phone syncs immediately.
      await host.remoteRepo.cancelPowerTimer(
        targetDeviceId: RemoteRepoImpl.localKey,
      );
      final afterCancel = (await cancelFuture.timeout(
        const Duration(seconds: 3),
      ))[hostDeviceId]!;
      expect(afterCancel.active, isFalse);
      expect(host.powerExecutor.sleepCalls, 0);
    } finally {
      await phone.dispose();
      await host.dispose();
    }
  });
}
