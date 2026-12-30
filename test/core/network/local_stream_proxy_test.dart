import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/network/local_stream_proxy.dart';
import 'package:lan_beam/core/network/peer_connection_provider.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/security/certificate_service.dart';
import 'package:lan_beam/core/security/secure_key_value_store.dart';

class _InMemoryStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete(String key) async => _data.remove(key);

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

void main() {
  test(
    'LocalStreamProxyServer forwards Range over pinned TLS and rejects bad token',
    () async {
      final store = _InMemoryStore();
      final certService = CertificateService(store);
      final identity = await certService.getOrCreateIdentity();
      final securityContext = certService.createServerSecurityContext(identity);

      final payload = List<int>.generate(1024, (i) => i % 251);
      String? seenDeviceId;
      String? seenAuth;
      String? seenRange;

      final upstream = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        securityContext,
      );
      upstream.listen((req) async {
        seenDeviceId = req.headers.value(ProtocolConstants.headerDeviceId);
        seenAuth = req.headers.value(ProtocolConstants.headerAuthorization);
        seenRange = req.headers.value(HttpHeaders.rangeHeader);

        if (seenRange == 'bytes=100-199') {
          final slice = payload.sublist(100, 200);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 100-199/1024',
          );
          req.response.headers.set(
            HttpHeaders.contentLengthHeader,
            slice.length,
          );
          req.response.add(slice);
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.add(payload);
        }
        await req.response.close();
      });

      final proxy = LocalStreamProxyServer(certificateService: certService);
      final localUri = await proxy.registerStreamSession(
        endpoint: PeerHttpsEndpoint(
          deviceId: 'pc-1',
          deviceName: 'Gaming-PC',
          host: '127.0.0.1',
          port: upstream.port,
          certFingerprint: identity.certFingerprint,
          authToken: 'tok_proxy_secret',
        ),
        localDeviceId: 'phone-1',
        rootId: 'root-movies',
        relativePath: 'sample.mkv',
        fileName: 'sample.mkv',
      );

      final client = HttpClient();
      try {
        // Valid token with Range returns 206 and exact slice.
        final req = await client.getUrl(localUri);
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=100-199');
        final res = await req.close();
        final bytes = await res.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(res.statusCode, HttpStatus.partialContent);
        expect(
          res.headers.value(HttpHeaders.contentRangeHeader),
          'bytes 100-199/1024',
        );
        expect(bytes, payload.sublist(100, 200));
        expect(seenDeviceId, 'phone-1');
        expect(seenAuth, 'Bearer tok_proxy_secret');
        expect(seenRange, 'bytes=100-199');

        // Invalid token returns 404.
        final badUri = localUri.replace(path: '/stream/invalid-token/x.mkv');
        final badReq = await client.getUrl(badUri);
        final badRes = await badReq.close();
        await badRes.drain<void>();
        expect(badRes.statusCode, HttpStatus.notFound);
      } finally {
        client.close(force: true);
        await proxy.dispose();
        await upstream.close(force: true);
      }
    },
  );
}
