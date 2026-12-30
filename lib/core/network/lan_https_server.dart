import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../protocol/protocol_constants.dart';
import '../protocol/wire_envelope.dart';
import '../security/certificate_service.dart';
import '../security/hmac_verifier.dart';
import 'file_transfer_server_bridge.dart';
import 'peer_message_transport.dart';

/// Server-side representation of a trusted client's stored auth token.
final class TrustedClientAuth {
  final String deviceId;
  final String authToken;

  const TrustedClientAuth({
    required this.deviceId,
    required this.authToken,
  });
}

/// Newly paired client credential issued by `/api/v1/pair/complete`.
final class PairedClientCredential {
  final String deviceId;
  final String deviceName;
  final String platform;
  final String certFp;
  final String authToken;
  final String lastKnownHost;
  final int lastKnownPort;
  final List<String> capabilities;
  final DateTime pairedAt;

  const PairedClientCredential({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.certFp,
    required this.authToken,
    required this.lastKnownHost,
    required this.lastKnownPort,
    required this.capabilities,
    required this.pairedAt,
  });
}

/// Active ephemeral pairing session state held in memory by [LanHttpsServer].
final class ServerPairingSessionState {
  final String pin;
  final String nonce;
  final DateTime expiresAt;
  final int failedAttempts;
  final int maxAttempts;
  final bool isLocked;
  final bool isOpen;

  const ServerPairingSessionState({
    required this.pin,
    required this.nonce,
    required this.expiresAt,
    required this.failedAttempts,
    required this.maxAttempts,
    required this.isLocked,
    required this.isOpen,
  });
}

/// Embedded Shelf TLS 1.3 HTTPS + WSS server (`:45821` default, `0` for tests).
final class LanHttpsServer {
  final DeviceIdentityMaterial identity;
  final String deviceName;
  final String platform;
  final List<String> capabilities;
  final String? macAddress;
  final CertificateService certificateService;
  final Future<TrustedClientAuth?> Function(String deviceId) onLookupClientAuth;
  final Future<void> Function(PairedClientCredential credential)
  onClientPaired;
  final Future<void> Function(String deviceId) onClientRevoked;
  final FileTransferServerBridge? fileTransferBridge;
  final Duration pairingTtl;
  final int maxPairingAttempts;
  final DateTime Function() _now;
  final Uuid _uuid;

  HttpServer? _server;
  ServerPairingSessionState? _pairingSession;

  final Map<String, WebSocketChannel> _activeSockets = {};
  final StreamController<Set<String>> _connectedClientsController =
      StreamController<Set<String>>.broadcast();
  final StreamController<ServerPairingSessionState?> _pairingController =
      StreamController<ServerPairingSessionState?>.broadcast();
  final StreamController<IncomingPeerEnvelope> _incomingMessagesController =
      StreamController<IncomingPeerEnvelope>.broadcast();

  LanHttpsServer({
    required this.identity,
    required this.deviceName,
    required this.platform,
    required this.certificateService,
    required this.onLookupClientAuth,
    required this.onClientPaired,
    required this.onClientRevoked,
    this.fileTransferBridge,
    this.capabilities = ProtocolConstants.supportedCapabilities,
    this.macAddress,
    this.pairingTtl = ProtocolConstants.pairingSessionTtl,
    this.maxPairingAttempts = ProtocolConstants.pairingMaxAttempts,
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  bool get isRunning => _server != null;
  int get port => _server?.port ?? 0;

  Set<String> get connectedClientIds =>
      Set<String>.unmodifiable(_activeSockets.keys);

  Stream<Set<String>> get connectedClientsStream =>
      _connectedClientsController.stream;

  ServerPairingSessionState? get currentPairingSession => _pairingSession;

  Stream<ServerPairingSessionState?> get pairingSessionStream =>
      _pairingController.stream;

  /// Broadcast stream of authenticated application-level WSS envelopes
  /// received from connected clients.
  Stream<IncomingPeerEnvelope> get incomingMessagesStream =>
      _incomingMessagesController.stream;

  /// Sends a control envelope to a specific connected client socket.
  bool sendToClient(String deviceId, WireEnvelope envelope) {
    final channel = _activeSockets[deviceId];
    if (channel == null) return false;
    try {
      channel.sink.add(envelope.encode());
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Broadcasts a control envelope to every currently connected client.
  int broadcastToConnectedClients(WireEnvelope envelope) {
    var sent = 0;
    for (final deviceId in _activeSockets.keys.toList(growable: false)) {
      if (sendToClient(deviceId, envelope)) sent++;
    }
    return sent;
  }

  /// Binds the HTTPS/WSS server using the device's self-signed TLS context.
  Future<int> start({
    Object? bindAddress,
    int port = ProtocolConstants.defaultHttpsPort,
  }) async {
    if (_server != null) return _server!.port;

    final router = Router()
      ..get(ProtocolConstants.routeInfo, _handleInfo)
      ..post(ProtocolConstants.routePairComplete, _handlePairComplete)
      ..get(ProtocolConstants.routePing, _handlePing)
      ..post(ProtocolConstants.routeUnpair, _handleUnpair)
      ..get(ProtocolConstants.routeWs, _handleWebSocketUpgrade)
      ..post(ProtocolConstants.routeFilesUpload, _handleFileUpload)
      ..get(
        '${ProtocolConstants.routeFilesDownloadPrefix}<ticket>',
        _handleFileDownload,
      );

    final handler = const Pipeline().addHandler(router.call);
    final securityContext = certificateService.createServerSecurityContext(
      identity,
    );

    final server = await shelf_io.serve(
      handler,
      bindAddress ?? InternetAddress.anyIPv4,
      port,
      securityContext: securityContext,
    );
    server.autoCompress = false;
    _server = server;
    return server.port;
  }

  /// Opens a fresh ephemeral pairing session with CSPRNG PIN & nonce.
  ServerPairingSessionState openPairingSession() {
    final session = ServerPairingSessionState(
      pin: HmacVerifier.generatePin(),
      nonce: HmacVerifier.generateNonce(),
      expiresAt: _now().add(pairingTtl),
      failedAttempts: 0,
      maxAttempts: maxPairingAttempts,
      isLocked: false,
      isOpen: true,
    );
    _pairingSession = session;
    _emitPairingSession();
    return session;
  }

  /// Closes the currently active pairing session.
  void closePairingSession() {
    _pairingSession = null;
    _emitPairingSession();
  }

  /// Immediately disconnects and drops any live WSS socket for [deviceId].
  Future<void> disconnectAndRevokeClient(String deviceId) async {
    final socket = _activeSockets.remove(deviceId);
    if (socket != null) {
      _emitConnectedClients();
      try {
        socket.sink.add(
          WireEnvelope(
            id: _uuid.v4(),
            type: ProtocolConstants.eventSessionUnpair,
            ts: _now().millisecondsSinceEpoch,
          ).encode(),
        );
      } catch (_) {}
      try {
        await socket.sink.close(4008, 'Unpaired');
      } catch (_) {}
    }
  }

  bool _isSessionValid(ServerPairingSessionState? session) {
    if (session == null) return false;
    if (!session.isOpen || session.isLocked) return false;
    if (_now().isAfter(session.expiresAt)) return false;
    return true;
  }

  Response _jsonResponse(int statusCode, Map<String, Object?> body) => Response(
    statusCode,
    body: jsonEncode(body),
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );

  Future<Response> _handleInfo(Request request) async {
    final session = _pairingSession;
    final open = _isSessionValid(session);

    return _jsonResponse(200, {
      'proto': ProtocolConstants.protocolVersion,
      'deviceId': identity.deviceId,
      'deviceName': deviceName,
      'platform': platform,
      'httpsPort': port,
      'certFp': identity.certFingerprint,
      'capabilities': capabilities,
      if (macAddress != null) 'macAddress': macAddress,
      'pairingOpen': open,
      if (open) 'pairingNonce': session!.nonce,
      if (open) 'expiresAtMs': session!.expiresAt.millisecondsSinceEpoch,
    });
  }

  Future<Response> _handlePairComplete(Request request) async {
    final session = _pairingSession;
    if (session == null || !session.isOpen) {
      return _jsonResponse(403, {'error': 'No active pairing session.'});
    }
    if (session.isLocked) {
      return _jsonResponse(423, {
        'error': 'Pairing session locked after too many failed attempts.',
      });
    }
    if (_now().isAfter(session.expiresAt)) {
      _pairingSession = ServerPairingSessionState(
        pin: session.pin,
        nonce: session.nonce,
        expiresAt: session.expiresAt,
        failedAttempts: session.failedAttempts,
        maxAttempts: session.maxAttempts,
        isLocked: true,
        isOpen: false,
      );
      _emitPairingSession();
      return _jsonResponse(423, {'error': 'Pairing session has expired.'});
    }

    Map<String, dynamic> body;
    try {
      const maxPairBodyBytes = 8192;
      final declaredLen = request.contentLength;
      if (declaredLen != null && declaredLen > maxPairBodyBytes) {
        return Response(
          400,
          body: jsonEncode({'error': 'Request body too large.'}),
          headers: const {
            'content-type': 'application/json; charset=utf-8',
            'connection': 'close',
          },
        );
      }
      final chunks = <int>[];
      await for (final chunk in request.read()) {
        if (chunks.length + chunk.length > maxPairBodyBytes) {
          return Response(
            400,
            body: jsonEncode({'error': 'Request body too large.'}),
            headers: const {
              'content-type': 'application/json; charset=utf-8',
              'connection': 'close',
            },
          );
        }
        chunks.addAll(chunk);
      }
      final raw = utf8.decode(chunks);
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) {
        return _jsonResponse(400, {'error': 'Invalid JSON payload.'});
      }
      body = parsed;
    } catch (_) {
      return _jsonResponse(400, {'error': 'Malformed JSON body.'});
    }

    final clientId = body['clientDeviceId'];
    final clientName = body['clientDeviceName'];
    final clientPlatform = body['clientPlatform'];
    final clientCertFp = body['clientCertFp'];
    final clientPort = body['clientHttpsPort'];
    final hmacProof = body['hmacProof'];
    final rawCapabilities = body['capabilities'];

    if (clientId is! String ||
        clientId.trim().isEmpty ||
        clientName is! String ||
        clientName.trim().isEmpty ||
        clientPlatform is! String ||
        clientPlatform.trim().isEmpty ||
        clientCertFp is! String ||
        !ProtocolConstants.sha256HexRegex.hasMatch(clientCertFp.toLowerCase()) ||
        hmacProof is! String ||
        hmacProof.trim().isEmpty) {
      return _jsonResponse(400, {'error': 'Missing required pairing fields.'});
    }

    final proofValid = HmacVerifier.verifyPairingProof(
      providedProof: hmacProof,
      pin: session.pin,
      nonce: session.nonce,
      clientCertFp: clientCertFp,
      serverCertFp: identity.certFingerprint,
      clientDeviceId: clientId,
    );

    if (!proofValid) {
      final nextAttempts = session.failedAttempts + 1;
      final locked = nextAttempts >= session.maxAttempts;
      _pairingSession = ServerPairingSessionState(
        pin: session.pin,
        nonce: session.nonce,
        expiresAt: session.expiresAt,
        failedAttempts: nextAttempts,
        maxAttempts: session.maxAttempts,
        isLocked: locked,
        isOpen: !locked,
      );
      _emitPairingSession();

      return _jsonResponse(locked ? 423 : 403, {
        'error': locked
            ? 'Pairing locked after $nextAttempts failed attempts.'
            : 'Invalid pairing PIN.',
        'remainingAttempts': (session.maxAttempts - nextAttempts).clamp(
          0,
          session.maxAttempts,
        ),
      });
    }

    final authToken = HmacVerifier.generateAuthToken();
    final remoteInfo =
        request.context['shelf.io.connection_info'] as HttpConnectionInfo?;
    final remoteHost = remoteInfo?.remoteAddress.address ?? '127.0.0.1';
    final parsedPort = clientPort is int && ProtocolConstants.isValidPort(clientPort)
        ? clientPort
        : ProtocolConstants.defaultHttpsPort;
    final clientCaps = rawCapabilities is List
        ? rawCapabilities.whereType<String>().toList(growable: false)
        : ProtocolConstants.supportedCapabilities;

    final credential = PairedClientCredential(
      deviceId: clientId.trim(),
      deviceName: clientName.trim(),
      platform: clientPlatform.trim(),
      certFp: clientCertFp.toLowerCase(),
      authToken: authToken,
      lastKnownHost: remoteHost,
      lastKnownPort: parsedPort,
      capabilities: clientCaps,
      pairedAt: _now(),
    );

    await onClientPaired(credential);

    // Invalidate pairing session immediately after successful pairing.
    _pairingSession = null;
    _emitPairingSession();

    return _jsonResponse(200, {
      'serverDeviceId': identity.deviceId,
      'serverDeviceName': deviceName,
      'serverPlatform': platform,
      'serverCertFp': identity.certFingerprint,
      'serverCapabilities': capabilities,
      if (macAddress != null) 'serverMacAddress': macAddress,
      'authToken': authToken,
    });
  }

  Future<String?> _authenticateRequest(Request request) async {
    final deviceId = request.headers[ProtocolConstants.headerDeviceId]?.trim();
    final authHeader =
        request.headers[ProtocolConstants.headerAuthorization]?.trim();
    if (deviceId == null ||
        deviceId.isEmpty ||
        authHeader == null ||
        !authHeader.startsWith(ProtocolConstants.bearerPrefix)) {
      return null;
    }

    final token = authHeader.substring(ProtocolConstants.bearerPrefix.length);
    if (token.isEmpty) return null;

    final stored = await onLookupClientAuth(deviceId);
    if (stored == null) return null;

    if (!HmacVerifier.constantTimeEquals(token, stored.authToken)) {
      return null;
    }
    return deviceId;
  }

  Future<Response> _handlePing(Request request) async {
    final deviceId = await _authenticateRequest(request);
    if (deviceId == null) {
      return _jsonResponse(401, {'error': 'Unauthorized'});
    }
    return _jsonResponse(200, {
      'ok': true,
      'deviceId': identity.deviceId,
      'ts': _now().millisecondsSinceEpoch,
    });
  }

  Future<Response> _handleUnpair(Request request) async {
    final deviceId = await _authenticateRequest(request);
    if (deviceId == null) {
      return _jsonResponse(401, {'error': 'Unauthorized'});
    }
    await onClientRevoked(deviceId);
    await disconnectAndRevokeClient(deviceId);
    return _jsonResponse(200, {'ok': true});
  }

  Future<Response> _handleFileUpload(Request request) async {
    final deviceId = await _authenticateRequest(request);
    if (deviceId == null) {
      return _jsonResponse(401, {'error': 'Unauthorized'});
    }
    final bridge = fileTransferBridge;
    if (bridge == null) {
      return _jsonResponse(503, {'error': 'File transfer service unavailable.'});
    }
    return bridge.handleUpload(deviceId, request);
  }

  Future<Response> _handleFileDownload(Request request, String ticket) async {
    final deviceId = await _authenticateRequest(request);
    if (deviceId == null) {
      return _jsonResponse(401, {'error': 'Unauthorized'});
    }
    final bridge = fileTransferBridge;
    if (bridge == null) {
      return _jsonResponse(503, {'error': 'File transfer service unavailable.'});
    }
    return bridge.handleDownload(deviceId, ticket, request);
  }

  Future<Response> _handleWebSocketUpgrade(Request request) async {
    // CRITICAL: Authenticate the HTTP upgrade request BEFORE delegating to webSocketHandler.
    final deviceId = await _authenticateRequest(request);
    if (deviceId == null) {
      return _jsonResponse(401, {'error': 'Unauthorized'});
    }

    final wsHandler = webSocketHandler(
      (WebSocketChannel channel, String? protocol) {
        _attachClientSocket(deviceId, channel);
      },
      pingInterval: ProtocolConstants.wsPingInterval,
    );
    return wsHandler(request);
  }

  void _attachClientSocket(String deviceId, WebSocketChannel channel) {
    final previous = _activeSockets.putIfAbsent(deviceId, () => channel);
    if (!identical(previous, channel)) {
      unawaited(previous.sink.close());
      _activeSockets[deviceId] = channel;
    }
    _emitConnectedClients();

    channel.stream.listen(
      (dynamic rawMessage) {
        if (rawMessage is! String) return;
        _handleSocketMessage(deviceId, channel, rawMessage);
      },
      onDone: () {
        if (identical(_activeSockets[deviceId], channel)) {
          _activeSockets.remove(deviceId);
          _emitConnectedClients();
        }
      },
      onError: (_) {
        if (identical(_activeSockets[deviceId], channel)) {
          _activeSockets.remove(deviceId);
          _emitConnectedClients();
        }
      },
      cancelOnError: true,
    );
  }

  void _handleSocketMessage(
    String deviceId,
    WebSocketChannel channel,
    String rawMessage,
  ) {
    WireEnvelope envelope;
    try {
      envelope = WireEnvelope.decode(rawMessage);
    } catch (_) {
      unawaited(
        channel.sink.close(4009, 'Invalid frame'),
      );
      return;
    }

    switch (envelope.type) {
      case ProtocolConstants.eventSessionHello:
        _sendEnvelope(
          channel,
          WireEnvelope(
            id: _uuid.v4(),
            type: ProtocolConstants.eventSessionAck,
            ts: _now().millisecondsSinceEpoch,
            payload: {
              'deviceId': identity.deviceId,
              'deviceName': deviceName,
              'platform': platform,
              'capabilities': capabilities,
              if (macAddress != null) 'macAddress': macAddress,
            },
          ),
        );
      case ProtocolConstants.eventSystemPing:
        _sendEnvelope(
          channel,
          WireEnvelope(
            id: envelope.id,
            type: ProtocolConstants.eventSystemPong,
            ts: _now().millisecondsSinceEpoch,
            payload: {
              'echoTs': envelope.ts,
            },
          ),
        );
      case ProtocolConstants.eventSessionUnpair:
        if (!_incomingMessagesController.isClosed) {
          _incomingMessagesController.add(
            IncomingPeerEnvelope(peerDeviceId: deviceId, envelope: envelope),
          );
        }
        unawaited(() async {
          await onClientRevoked(deviceId);
          await disconnectAndRevokeClient(deviceId);
        }());
      default:
        if (!_incomingMessagesController.isClosed) {
          _incomingMessagesController.add(
            IncomingPeerEnvelope(peerDeviceId: deviceId, envelope: envelope),
          );
        }
        break;
    }
  }

  void _sendEnvelope(WebSocketChannel channel, WireEnvelope envelope) {
    try {
      channel.sink.add(envelope.encode());
    } catch (_) {}
  }

  void _emitConnectedClients() {
    if (!_connectedClientsController.isClosed) {
      _connectedClientsController.add(connectedClientIds);
    }
  }

  void _emitPairingSession() {
    if (!_pairingController.isClosed) {
      _pairingController.add(_pairingSession);
    }
  }

  /// Gracefully closes all active sockets and stops the TLS server.
  Future<void> stop() async {
    final sockets = _activeSockets.values.toList(growable: false);
    _activeSockets.clear();
    _emitConnectedClients();
    for (final socket in sockets) {
      try {
        await socket.sink.close();
      } catch (_) {}
    }

    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
  }

  /// Stops server and closes internal broadcast stream controllers.
  Future<void> dispose() async {
    await stop();
    if (!_connectedClientsController.isClosed) {
      await _connectedClientsController.close();
    }
    if (!_pairingController.isClosed) {
      await _pairingController.close();
    }
    if (!_incomingMessagesController.isClosed) {
      await _incomingMessagesController.close();
    }
  }
}
