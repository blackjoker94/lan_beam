import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/network/peer_message_transport.dart';
import 'package:lan_beam/core/network/udp_input_channel.dart';
import 'package:lan_beam/core/platform/input_control_service.dart';
import 'package:lan_beam/core/platform/input_hotkey_router.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/features/input/data/repo/input_repo_impl.dart';
import 'package:lan_beam/features/input/domain/entity/trackpad_input_models.dart';
import 'package:lan_beam/features/pairing/data/datasource/pairing_http_client_datasource.dart';
import 'package:lan_beam/features/pairing/data/datasource/trusted_device_local_datasource.dart';
import 'package:lan_beam/features/pairing/data/repo/pairing_repo_impl.dart';
import 'package:lan_beam/features/pairing/data/repo/stored_peer_connection_provider.dart';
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
  Future<String?> getPrimaryMacAddress() async => 'AA:BB:CC:DD:EE:05';
}

final class _RecordingInputControlService implements InputControlService {
  final List<String> log = [];

  @override
  Future<void> movePointerRelative({required int dx, required int dy}) async {
    log.add('move:$dx,$dy');
  }

  @override
  Future<void> pointerClick({
    required PointerButton button,
    required PointerClickAction action,
  }) async {
    log.add('click:${button.wireValue}:${action.wireValue}');
  }

  @override
  Future<void> scroll({required int dx, required int dy}) async {
    log.add('scroll:$dx,$dy');
  }

  @override
  Future<void> typeText(String text) async {
    log.add('text:$text');
  }

  @override
  Future<void> pressSpecialKey(SpecialKey key) async {
    log.add('key:${key.wireValue}');
  }

  @override
  Future<void> triggerMovieHotkey(MovieHotkey hotkey) async {
    log.add('hotkey:${hotkey.wireValue}');
  }
}

final class _InputNode {
  final PairingRepoImpl pairingRepo;
  final LanPeerMessageTransport transport;
  final InputRepoImpl inputRepo;
  final _RecordingInputControlService inputService;

  const _InputNode({
    required this.pairingRepo,
    required this.transport,
    required this.inputRepo,
    required this.inputService,
  });

  Future<void> dispose() async {
    await inputRepo.dispose();
    await pairingRepo.dispose();
    await transport.dispose();
  }
}

Future<_InputNode> _createNode({
  required String name,
  required bool isServer,
}) async {
  final store = InMemorySecureKeyValueStore();
  final certService = CertificateService(store);
  final localDs = TrustedDeviceLocalDataSource(store);
  final httpClient = PairingHttpClientDataSource(certService);
  final transport = LanPeerMessageTransport();
  final connectionProvider = StoredPeerConnectionProvider(localDs, certService);
  final udpChannel = UdpInputChannel();
  final inputService = _RecordingInputControlService();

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

  final inputRepo = InputRepoImpl(
    transport: transport,
    connectionProvider: connectionProvider,
    udpChannel: udpChannel,
    inputService: inputService,
    isServerMode: isServer,
    udpBindAddress: InternetAddress.loopbackIPv4,
    udpListenPort: 0,
  );

  return _InputNode(
    pairingRepo: pairingRepo,
    transport: transport,
    inputRepo: inputRepo,
    inputService: inputService,
  );
}

Future<void> _pairNodes(_InputNode host, _InputNode client) async {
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
  test(
    'pinned-TLS WSS negotiates HMAC-signed UDP fast path and dispatches clicks, text, and hotkeys',
    () async {
      final host = await _createNode(name: 'Gaming-PC', isServer: true);
      final phone = await _createNode(name: 'Pixel-9-Pro', isServer: false);

      try {
        await host.pairingRepo.initialize();
        await phone.pairingRepo.initialize();
        await host.inputRepo.initialize();
        await phone.inputRepo.initialize();
        await _pairNodes(host, phone);

        final phoneSessions =
            ((await phone.pairingRepo.getPeerSessions())
                    as ApiSuccess<List<PeerSessionState>>)
                .data;
        final hostDeviceId = phoneSessions.first.device.deviceId;

        final fastPathReady = phone.inputRepo.statusesStream.firstWhere(
          (map) => map[hostDeviceId]?.isUdpFastPath == true,
        );
        final prepRes = await phone.inputRepo.prepareFastPath(hostDeviceId);
        expect(prepRes, isA<ApiSuccess<void>>());

        await fastPathReady.timeout(const Duration(seconds: 3));

        await phone.inputRepo.sendPointerMove(
          targetDeviceId: hostDeviceId,
          dx: 12,
          dy: -6,
        );
        await phone.inputRepo.sendScroll(
          targetDeviceId: hostDeviceId,
          dx: 0,
          dy: 3,
        );
        await phone.inputRepo.sendPointerClick(
          targetDeviceId: hostDeviceId,
          button: InputButton.right,
        );
        await phone.inputRepo.sendText(
          targetDeviceId: hostDeviceId,
          text: 'Blade Runner',
        );
        await phone.inputRepo.sendMovieHotkey(
          targetDeviceId: hostDeviceId,
          hotkey: InputMovieHotkey.fullscreen,
        );

        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while (DateTime.now().isBefore(deadline) &&
            host.inputService.log.length < 5) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }

        expect(host.inputService.log, contains('move:12,-6'));
        expect(host.inputService.log, contains('scroll:0,3'));
        expect(host.inputService.log, contains('click:right:click'));
        expect(host.inputService.log, contains('text:Blade Runner'));
        expect(host.inputService.log, contains('hotkey:fullscreen'));

        expect(phone.inputRepo.currentStatuses[hostDeviceId], isNotNull);
        await phone.pairingRepo.unpairDevice(hostDeviceId);
        await pumpEventQueue();
        expect(phone.inputRepo.currentStatuses[hostDeviceId], isNull);
      } finally {
        await phone.dispose();
        await host.dispose();
      }
    },
  );
}
