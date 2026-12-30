import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/security/certificate_service.dart';

import '../../helpers/in_memory_secure_store.dart';

void main() {
  group('CertificateService & Pinned TLS', () {
    test('generates valid ECDSA X.509 cert with 64-char SHA-256 fingerprint and persists it', () async {
      final store = InMemorySecureKeyValueStore();
      final service1 = CertificateService(store);

      final first = await service1.getOrCreateIdentity();
      expect(first.deviceId, isNotEmpty);
      expect(
        ProtocolConstants.sha256HexRegex.hasMatch(first.certFingerprint),
        isTrue,
      );
      expect(first.certificatePem, contains('BEGIN CERTIFICATE'));
      expect(first.privateKeyPem, contains('PRIVATE KEY'));
      expect(first.toString(), contains('[REDACTED]'));

      final service2 = CertificateService(store);
      final reloaded = await service2.getOrCreateIdentity();
      expect(reloaded.deviceId, equals(first.deviceId));
      expect(reloaded.certFingerprint, equals(first.certFingerprint));
      expect(reloaded.certificatePem, equals(first.certificatePem));
    });

    test('pinned HttpClient succeeds against real loopback TLS server with matching fingerprint', () async {
      final store = InMemorySecureKeyValueStore();
      final service = CertificateService(store);
      final identity = await service.getOrCreateIdentity();

      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        service.createServerSecurityContext(identity),
      );
      addTearDown(() => server.close(force: true));

      server.listen((request) {
        request.response
          ..statusCode = HttpStatus.ok
          ..write('tls-ok')
          ..close();
      });

      final client = service.createPinnedHttpClient(identity.certFingerprint);
      addTearDown(() => client.close(force: true));

      final req = await client.getUrl(
        Uri(scheme: 'https', host: '127.0.0.1', port: server.port, path: '/'),
      );
      final res = await req.close();
      final body = await utf8.decodeStream(res);

      expect(res.statusCode, equals(HttpStatus.ok));
      expect(body, equals('tls-ok'));
    });

    test('pinned HttpClient rejects real loopback TLS server with HandshakeException on wrong fingerprint', () async {
      final store = InMemorySecureKeyValueStore();
      final service = CertificateService(store);
      final identity = await service.getOrCreateIdentity();

      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        service.createServerSecurityContext(identity),
      );
      addTearDown(() => server.close(force: true));

      server.listen((request) {
        request.response
          ..statusCode = HttpStatus.ok
          ..close();
      });

      final wrongFp = '0' * 64;
      final client = service.createPinnedHttpClient(wrongFp);
      addTearDown(() => client.close(force: true));

      await expectLater(
        () => client.getUrl(
          Uri(scheme: 'https', host: '127.0.0.1', port: server.port, path: '/'),
        ),
        throwsA(isA<HandshakeException>()),
      );
    });
  });
}
