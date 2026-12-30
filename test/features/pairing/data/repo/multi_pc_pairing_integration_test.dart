import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/core/network/network_interface_helper.dart';
import 'package:lan_beam/core/protocol/pairing_qr_payload.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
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
  Future<String?> getPrimaryMacAddress() async => 'AA:BB:CC:DD:EE:01';
}

final class _TestNode {
  final PairingRepoImpl repo;
  final TrustedDeviceLocalDataSource localDs;
  final CertificateService certService;

  const _TestNode({
    required this.repo,
    required this.localDs,
    required this.certService,
  });
}

Future<_TestNode> _createNode({
  required String name,
  required String platform,
  required bool startServer,
}) async {
  final store = InMemorySecureKeyValueStore();
  final certService = CertificateService(store);
  final localDs = TrustedDeviceLocalDataSource(store);
  final httpDs = PairingHttpClientDataSource(certService);

  final repo = PairingRepoImpl(
    certificateService: certService,
    localDataSource: localDs,
    httpClientDataSource: httpDs,
    networkHelper: const _LoopbackNetworkHelper(),
    startServer: startServer,
    enableDiscovery: false,
    serverPort: 0,
    serverBindAddress: InternetAddress.loopbackIPv4,
    deviceNameOverride: name,
    platformOverride: platform,
    wsPingInterval: const Duration(milliseconds: 80),
    wsPongTimeout: const Duration(seconds: 2),
    reconnectBackoff: const [Duration(milliseconds: 100)],
  );

  final initResult = await repo.initialize();
  expect(initResult, isA<ApiSuccess>());
  return _TestNode(repo: repo, localDs: localDs, certService: certService);
}

Future<List<PeerSessionState>> _waitForCondition(
  PairingRepoImpl repo,
  bool Function(List<PeerSessionState>) predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final initial = await repo.getPeerSessions();
  if (initial case ApiSuccess(:final data) when predicate(data)) {
    return data;
  }

  final completer = Completer<List<PeerSessionState>>();
  late StreamSubscription<List<PeerSessionState>> sub;
  sub = repo.peerSessionsStream.listen((sessions) {
    if (predicate(sessions) && !completer.isCompleted) {
      completer.complete(sessions);
    }
  });

  try {
    return await completer.future.timeout(timeout);
  } finally {
    await sub.cancel();
  }
}

void main() {
  group('Multi-PC Real Loopback TLS 1.3 Pairing & WSS Integration', () {
    late _TestNode pc1;
    late _TestNode pc2;
    late _TestNode phone;
    late CertificateService rawCertHelper;

    setUp(() async {
      pc1 = await _createNode(
        name: 'PC-1-Gaming',
        platform: 'windows',
        startServer: true,
      );
      pc2 = await _createNode(
        name: 'PC-2-Laptop',
        platform: 'windows',
        startServer: true,
      );
      phone = await _createNode(
        name: 'Android-Phone',
        platform: 'android',
        startServer: false,
      );
      rawCertHelper = CertificateService(InMemorySecureKeyValueStore());
    });

    tearDown(() async {
      await phone.repo.dispose();
      await pc1.repo.dispose();
      await pc2.repo.dispose();
    });

    test('returns 401 Unauthorized on unauthenticated ping and WSS upgrade', () async {
      final pc1Fp = pc1.repo.serverForTesting!.identity.certFingerprint;
      final client = rawCertHelper.createPinnedHttpClient(pc1Fp);
      addTearDown(() => client.close(force: true));

      final req = await client.getUrl(
        Uri(
          scheme: 'https',
          host: '127.0.0.1',
          port: pc1.repo.boundServerPort,
          path: ProtocolConstants.routePing,
        ),
      );
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, equals(HttpStatus.unauthorized));

      await expectLater(
        () => WebSocket.connect(
          'wss://127.0.0.1:${pc1.repo.boundServerPort}${ProtocolConstants.routeWs}',
          customClient: client,
        ),
        throwsA(isA<WebSocketException>()),
      );
    });

    test('locks pairing session after 5 failed PIN attempts even if attempt 6 uses valid PIN', () async {
      final sessionRes = await pc1.repo.openPairingSession();
      final session = (sessionRes as ApiSuccess<PairingSession>).data;
      final wrongPin = session.pin == '000000' ? '111111' : '000000';

      for (var i = 0; i < 4; i++) {
        final attempt = await phone.repo.pairManually(
          host: '127.0.0.1',
          port: pc1.repo.boundServerPort,
          pin: wrongPin,
        );
        expect(attempt, isA<ApiFailure<TrustedDevice>>());
        expect((attempt as ApiFailure).failure, isA<AuthFailure>());
      }

      // 5th wrong PIN triggers lockout (423 -> PairingLockedFailure).
      final fifth = await phone.repo.pairManually(
        host: '127.0.0.1',
        port: pc1.repo.boundServerPort,
        pin: wrongPin,
      );
      expect(fifth, isA<ApiFailure<TrustedDevice>>());
      expect((fifth as ApiFailure).failure, isA<PairingLockedFailure>());

      // 6th attempt with the real PIN is STILL rejected because session locked.
      final sixth = await phone.repo.pairManually(
        host: '127.0.0.1',
        port: pc1.repo.boundServerPort,
        pin: session.pin,
      );
      expect(sixth, isA<ApiFailure<TrustedDevice>>());
      expect((sixth as ApiFailure).failure, isA<PairingLockedFailure>());
    });

    test('pairs PC-1 via multi-IP QR race and PC-2 via Manual PIN concurrently, switches active target, and revokes exact token on unpair', () async {
      final s1 =
          (await pc1.repo.openPairingSession() as ApiSuccess<PairingSession>)
              .data;
      final s2 =
          (await pc2.repo.openPairingSession() as ApiSuccess<PairingSession>)
              .data;

      // Craft multi-IP QR URI with a dead TEST-NET-1 IP + 127.0.0.1 to prove parallel race.
      final parsedS1 = PairingQrPayload.parse(s1.qrUri);
      final multiIpQr = PairingQrPayload(
        deviceId: parsedS1.deviceId,
        deviceName: parsedS1.deviceName,
        ips: const ['192.0.2.254', '127.0.0.1'],
        port: parsedS1.port,
        certFp: parsedS1.certFp,
        nonce: parsedS1.nonce,
        pin: parsedS1.pin,
      ).toUri();

      final pair1 = await phone.repo.pairWithQrUri(multiIpQr);
      expect(pair1, isA<ApiSuccess<TrustedDevice>>());
      final pc1Device = (pair1 as ApiSuccess<TrustedDevice>).data;

      final pair2 = await phone.repo.pairManually(
        host: '127.0.0.1',
        port: pc2.repo.boundServerPort,
        pin: s2.pin,
      );
      expect(pair2, isA<ApiSuccess<TrustedDevice>>());
      final pc2Device = (pair2 as ApiSuccess<TrustedDevice>).data;

      // Wait until BOTH PCs are connected concurrently with measured latencyMs.
      final bothConnected = await _waitForCondition(
        phone.repo,
        (list) =>
            list.length == 2 &&
            list.every(
              (s) =>
                  s.status == PeerConnectionStatus.connected &&
                  s.latencyMs != null &&
                  s.latencyMs! > 0,
            ),
      );
      expect(bothConnected.length, equals(2));

      // Verify 1-tap active target switching between PC-1 and PC-2.
      final switchRes = await phone.repo.selectActiveTarget(pc1Device.deviceId);
      expect(switchRes, isA<ApiSuccess<void>>());
      final afterSwitch =
          (await phone.repo.getPeerSessions()
                  as ApiSuccess<List<PeerSessionState>>)
              .data;
      expect(
        afterSwitch.firstWhere((s) => s.isActiveTarget).device.deviceId,
        equals(pc1Device.deviceId),
      );

      // Capture the REAL issued phone deviceId and PC-1 authToken BEFORE unpairing.
      final phoneIdentity = await phone.certService.getOrCreateIdentity();
      final savedPc1 = await phone.localDs.getById(pc1Device.deviceId);
      expect(savedPc1, isNotNull);
      final realAuthToken = savedPc1!.authToken;
      final pc1Fp = pc1.repo.serverForTesting!.identity.certFingerprint;

      // Confirm the real token IS accepted (200 OK) before unpair.
      final beforeClient = rawCertHelper.createPinnedHttpClient(pc1Fp);
      addTearDown(() => beforeClient.close(force: true));
      final beforeReq = await beforeClient.getUrl(
        Uri(
          scheme: 'https',
          host: '127.0.0.1',
          port: pc1.repo.boundServerPort,
          path: ProtocolConstants.routePing,
        ),
      );
      beforeReq.headers.set(
        ProtocolConstants.headerDeviceId,
        phoneIdentity.deviceId,
      );
      beforeReq.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}$realAuthToken',
      );
      final beforeRes = await beforeReq.close();
      await beforeRes.drain<void>();
      expect(beforeRes.statusCode, equals(HttpStatus.ok));

      // Unpair PC-1 and confirm active target falls back cleanly to PC-2.
      final unpairRes = await phone.repo.unpairDevice(pc1Device.deviceId);
      expect(unpairRes, isA<ApiSuccess<void>>());

      final remaining =
          (await phone.repo.getPeerSessions()
                  as ApiSuccess<List<PeerSessionState>>)
              .data;
      expect(remaining.length, equals(1));
      expect(remaining.single.device.deviceId, equals(pc2Device.deviceId));
      expect(remaining.single.isActiveTarget, isTrue);

      // Confirm the EXACT old deviceId + authToken is NOW rejected with 401.
      final afterClient = rawCertHelper.createPinnedHttpClient(pc1Fp);
      addTearDown(() => afterClient.close(force: true));
      final afterReq = await afterClient.getUrl(
        Uri(
          scheme: 'https',
          host: '127.0.0.1',
          port: pc1.repo.boundServerPort,
          path: ProtocolConstants.routePing,
        ),
      );
      afterReq.headers.set(
        ProtocolConstants.headerDeviceId,
        phoneIdentity.deviceId,
      );
      afterReq.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}$realAuthToken',
      );
      final afterRes = await afterReq.close();
      await afterRes.drain<void>();
      expect(afterRes.statusCode, equals(HttpStatus.unauthorized));
    });

    test('rejects oversized /api/v1/pair/complete body (> 8192 bytes) with 400', () async {
      await pc1.repo.openPairingSession();
      final pc1Fp = pc1.repo.serverForTesting!.identity.certFingerprint;
      final client = CertificateService(InMemorySecureKeyValueStore())
          .createPinnedHttpClient(pc1Fp);
      addTearDown(() => client.close(force: true));

      final req = await client.postUrl(
        Uri(
          scheme: 'https',
          host: '127.0.0.1',
          port: pc1.repo.boundServerPort,
          path: ProtocolConstants.routePairComplete,
        ),
      );
      final bodyBytes = utf8.encode('{"junk":"${'x' * 9000}"}');
      req.headers.contentType = ContentType.json;
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, equals(HttpStatus.badRequest));
    });
  });
}
