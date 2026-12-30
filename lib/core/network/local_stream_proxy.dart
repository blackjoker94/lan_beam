import 'dart:async';
import 'dart:io';

import '../protocol/protocol_constants.dart';
import '../security/certificate_service.dart';
import '../security/hmac_verifier.dart';
import 'peer_connection_provider.dart';

final class _ProxySession {
  final String token;
  final PeerHttpsEndpoint endpoint;
  final String localDeviceId;
  final String rootId;
  final String relativePath;
  final String fileName;
  final DateTime expiresAt;

  const _ProxySession({
    required this.token,
    required this.endpoint,
    required this.localDeviceId,
    required this.rootId,
    required this.relativePath,
    required this.fileName,
    required this.expiresAt,
  });
}

/// Localhost-only (`127.0.0.1:0`) zero-copy `HTTP 206` streaming proxy.
///
/// External Android video players (VLC, MX Player, system player) connect to a
/// random unguessable loopback token URL while this proxy forwards `Range`
/// requests upstream over pinned TLS 1.3 with `x-device-id` and `Bearer` auth.
/// Never binds to a LAN interface and never buffers media files in RAM or disk.
final class LocalStreamProxyServer {
  static const int _maxSessions = 32;
  static const Duration _sessionTtl = Duration(hours: 4);

  final CertificateService _certificateService;
  final DateTime Function() _now;

  HttpServer? _server;
  final Map<String, _ProxySession> _sessions = {};

  LocalStreamProxyServer({
    required this._certificateService,
    this._now = DateTime.now,
  });

  int? get port => _server?.port;

  Future<Uri> registerStreamSession({
    required PeerHttpsEndpoint endpoint,
    required String localDeviceId,
    required String rootId,
    required String relativePath,
    required String fileName,
  }) async {
    final server = await _ensureStarted();
    _purgeExpired();
    while (_sessions.length >= _maxSessions) {
      _sessions.remove(_sessions.keys.first);
    }

    final token = HmacVerifier.generateNonce(byteLength: 24);
    _sessions[token] = _ProxySession(
      token: token,
      endpoint: endpoint,
      localDeviceId: localDeviceId,
      rootId: rootId,
      relativePath: relativePath,
      fileName: fileName,
      expiresAt: _now().add(_sessionTtl),
    );

    final encodedName = Uri.encodeComponent(fileName);
    return Uri.parse(
      'http://127.0.0.1:${server.port}/stream/$token/$encodedName',
    );
  }

  Future<HttpServer> _ensureStarted() async {
    final existing = _server;
    if (existing != null) return existing;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    unawaited(_serveLoop(server));
    return server;
  }

  Future<void> _serveLoop(HttpServer server) async {
    await for (final request in server) {
      unawaited(_handleRequest(request));
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      await request.response.close();
      return;
    }

    final segments = request.uri.pathSegments;
    if (segments.length < 2 || segments[0] != 'stream') {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    _purgeExpired();
    final providedToken = segments[1];
    _ProxySession? matched;
    for (final entry in _sessions.values) {
      if (HmacVerifier.constantTimeEquals(entry.token, providedToken)) {
        matched = entry;
        break;
      }
    }
    if (matched == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    HttpClient? client;
    try {
      client = _certificateService.createPinnedHttpClient(
        matched.endpoint.certFingerprint,
      );
      final upstreamUri = Uri(
        scheme: 'https',
        host: matched.endpoint.host,
        port: matched.endpoint.port,
        path: ProtocolConstants.routeStreamFile,
        queryParameters: {
          'rootId': matched.rootId,
          'path': matched.relativePath,
        },
      );
      final upstreamReq = await client.openUrl(request.method, upstreamUri);
      upstreamReq.headers.set(
        ProtocolConstants.headerDeviceId,
        matched.localDeviceId,
      );
      upstreamReq.headers.set(
        ProtocolConstants.headerAuthorization,
        '${ProtocolConstants.bearerPrefix}${matched.endpoint.authToken}',
      );
      final incomingRange = request.headers.value(HttpHeaders.rangeHeader);
      if (incomingRange != null && incomingRange.trim().isNotEmpty) {
        upstreamReq.headers.set(HttpHeaders.rangeHeader, incomingRange.trim());
      }

      final upstreamRes = await upstreamReq.close();
      request.response.statusCode = upstreamRes.statusCode;
      request.response.bufferOutput = false;

      for (final headerName in const [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.cacheControlHeader,
      ]) {
        final value = upstreamRes.headers.value(headerName);
        if (value != null && value.isNotEmpty) {
          request.response.headers.set(headerName, value);
        }
      }

      if (request.method == 'HEAD') {
        await upstreamRes.drain<void>();
        await request.response.close();
        return;
      }

      await request.response.addStream(upstreamRes);
      await request.response.close();
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {
        // Client may have disconnected mid-seek.
      }
    } finally {
      client?.close(force: false);
    }
  }

  void _purgeExpired() {
    final now = _now();
    _sessions.removeWhere((_, s) => now.isAfter(s.expiresAt));
  }

  Future<void> dispose() async {
    _sessions.clear();
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }
}
