import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/network/wol_service.dart';
import 'package:lan_beam/core/platform/audio_endpoint_classifier.dart';
import 'package:lan_beam/core/platform/audio_output_service.dart';
import 'package:lan_beam/core/platform/system_telemetry_service.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/features/hud/data/repo/hud_repo_impl.dart';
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

final class _FakeAudioOutputService implements AudioOutputService {
  String activeId = 'ep-spk';

  @override
  Future<List<LocalAudioEndpoint>> listOutputs() async => [
    LocalAudioEndpoint(
      id: 'ep-spk',
      name: 'Speakers (Realtek)',
      category: AudioEndpointCategory.speakers,
      isDefault: activeId == 'ep-spk',
    ),
    LocalAudioEndpoint(
      id: 'ep-hp',
      name: 'Headphones (XM5)',
      category: AudioEndpointCategory.headphones,
      isDefault: activeId == 'ep-hp',
    ),
  ];

  @override
  Future<bool> setDefaultOutput(String endpointId) async {
    if (endpointId != 'ep-spk' && endpointId != 'ep-hp') return false;
    activeId = endpointId;
    return true;
  }
}

final class _FakeTelemetryService implements SystemTelemetryService {
  final bool isServer;

  const _FakeTelemetryService(this.isServer);

  @override
  Future<LocalHostTelemetry?> readHostTelemetry() async => isServer
      ? const LocalHostTelemetry(
          cpuPercent: 32,
          ramUsedMb: 12288,
          ramTotalMb: 32768,
          diskFreeGb: 412,
          diskTotalGb: 1000,
          uptimeSec: 3600,
          hostLabel: 'Gaming-PC',
        )
      : null;

  @override
  Future<LocalBatteryStatus?> readBatteryStatus() async => isServer
      ? null
      : const LocalBatteryStatus(percent: 82, isCharging: false);
}

final class _FakeWolService implements WolService {
  final List<String> wokenMacs = [];

  @override
  Future<int> sendMagicPacket({
    required String macAddress,
    String? lastKnownHost,
    int port = 9,
    List<String>? targetAddressesOverride,
  }) async {
    wokenMacs.add(macAddress);
    return 1;
  }
}

final class _HudNode {
  final PairingRepoImpl pairingRepo;
  final LanPeerMessageTransport transport;
  final HudRepoImpl hudRepo;
  final _FakeAudioOutputService audioService;
  final _FakeWolService wolService;

  const _HudNode({
    required this.pairingRepo,
    required this.transport,
    required this.hudRepo,
    required this.audioService,
    required this.wolService,
  });

  Future<void> dispose() async {
    await hudRepo.dispose();
    await pairingRepo.dispose();
    await transport.dispose();
  }
}

Future<_HudNode> _createNode({
  required String name,
  required bool isServer,
}) async {
  final store = InMemorySecureKeyValueStore();
  final certService = CertificateService(store);
  final localDs = TrustedDeviceLocalDataSource(store);
  final httpClient = PairingHttpClientDataSource(certService);
  final transport = LanPeerMessageTransport();
  final audioService = _FakeAudioOutputService();
  final wolService = _FakeWolService();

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

  final hudRepo = HudRepoImpl(
    transport: transport,
    wolService: wolService,
    audioService: audioService,
    telemetryService: _FakeTelemetryService(isServer),
    isServerMode: isServer,
    telemetryPollInterval: const Duration(seconds: 30),
    batteryPollInterval: const Duration(seconds: 30),
  );

  return _HudNode(
    pairingRepo: pairingRepo,
    transport: transport,
    hudRepo: hudRepo,
    audioService: audioService,
    wolService: wolService,
  );
}

Future<void> _pairNodes(_HudNode host, _HudNode client) async {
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
  test('pinned-TLS WSS syncs telemetry, phone battery, and remote audio output switching', () async {
    final host = await _createNode(name: 'Gaming-PC', isServer: true);
    final phone = await _createNode(name: 'Pixel-9-Pro', isServer: false);

    try {
      await host.pairingRepo.initialize();
      await phone.pairingRepo.initialize();
      await host.hudRepo.initialize();
      await phone.hudRepo.initialize();
      await _pairNodes(host, phone);

      final hostDeviceId = ((await phone.pairingRepo.getPeerSessions())
              as ApiSuccess<List<PeerSessionState>>)
          .data
          .first
          .device
          .deviceId;
      final phoneDeviceId = ((await host.pairingRepo.getPeerSessions())
              as ApiSuccess<List<PeerSessionState>>)
          .data
          .first
          .device
          .deviceId;

      final telFuture = phone.hudRepo.telemetryStream.firstWhere(
        (m) => m[hostDeviceId]?.cpuPercent == 32,
      );
      final batteryFuture = host.hudRepo.peerBatteriesStream.firstWhere(
        (m) => m[phoneDeviceId]?.percent == 82,
      );
      await phone.hudRepo.refreshTarget(hostDeviceId);

      final tel = (await telFuture.timeout(const Duration(seconds: 3)))[hostDeviceId]!;
      expect(tel.diskFreeGb, 412);
      final bat = (await batteryFuture.timeout(const Duration(seconds: 3)))[phoneDeviceId]!;
      expect(bat.percent, 82);

      final switchedFuture = phone.hudRepo.audioOutputsStream.firstWhere(
        (m) =>
            m[hostDeviceId]?.any((e) => e.id == 'ep-hp' && e.isDefault) == true,
      );
      await phone.hudRepo.switchAudioOutput(
        targetDeviceId: hostDeviceId,
        endpointId: 'ep-hp',
      );
      await switchedFuture.timeout(const Duration(seconds: 3));
      expect(host.audioService.activeId, 'ep-hp');
    } finally {
      await phone.dispose();
      await host.dispose();
    }
  });
}
