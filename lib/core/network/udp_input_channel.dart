import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../platform/input_hotkey_router.dart';
import '../protocol/protocol_constants.dart';
import '../security/hmac_verifier.dart';

enum UdpInputKind {
  move('m'),
  scroll('s');

  final String wireValue;
  const UdpInputKind(this.wireValue);

  static UdpInputKind? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in values) {
      if (value.wireValue == raw) return value;
    }
    return null;
  }
}

/// Authenticated low-latency UDP input datagram for relative pointer move or
/// scroll deltas.
final class UdpInputPacket {
  final String protocol;
  final String senderDeviceId;
  final String sessionId;
  final int seq;
  final UdpInputKind kind;
  final int dx;
  final int dy;
  final String mac;

  const UdpInputPacket({
    required this.protocol,
    required this.senderDeviceId,
    required this.sessionId,
    required this.seq,
    required this.kind,
    required this.dx,
    required this.dy,
    required this.mac,
  });

  /// Canonical HMAC-SHA256 input string binding identity, session, sequence,
  /// event kind, and deltas.
  static String signatureMessage({
    required String senderDeviceId,
    required String sessionId,
    required int seq,
    required UdpInputKind kind,
    required int dx,
    required int dy,
  }) =>
      '${ProtocolConstants.protocolVersion}|input|$senderDeviceId|$sessionId|$seq|${kind.wireValue}|$dx|$dy';

  /// Computes the lowercase hex HMAC-SHA256 tag using [authToken].
  static String computeMac({
    required String authToken,
    required String senderDeviceId,
    required String sessionId,
    required int seq,
    required UdpInputKind kind,
    required int dx,
    required int dy,
  }) {
    final key = utf8.encode(authToken);
    final message = utf8.encode(
      signatureMessage(
        senderDeviceId: senderDeviceId,
        sessionId: sessionId,
        seq: seq,
        kind: kind,
        dx: dx,
        dy: dy,
      ),
    );
    return Hmac(sha256, key).convert(message).toString();
  }

  /// Creates a signed [UdpInputPacket] with clamped deltas.
  factory UdpInputPacket.signed({
    required String senderDeviceId,
    required String sessionId,
    required String authToken,
    required int seq,
    required UdpInputKind kind,
    required int dx,
    required int dy,
  }) {
    final clampedX = InputHotkeyRouter.clampDelta(dx);
    final clampedY = InputHotkeyRouter.clampDelta(dy);
    final mac = computeMac(
      authToken: authToken,
      senderDeviceId: senderDeviceId,
      sessionId: sessionId,
      seq: seq,
      kind: kind,
      dx: clampedX,
      dy: clampedY,
    );
    return UdpInputPacket(
      protocol: ProtocolConstants.protocolVersion,
      senderDeviceId: senderDeviceId,
      sessionId: sessionId,
      seq: seq,
      kind: kind,
      dx: clampedX,
      dy: clampedY,
      mac: mac,
    );
  }

  /// Encodes this packet as compact UTF-8 JSON bytes.
  List<int> toBytes() => utf8.encode(
    jsonEncode({
      'p': protocol,
      'd': senderDeviceId,
      'sid': sessionId,
      'seq': seq,
      't': kind.wireValue,
      'dx': dx,
      'dy': dy,
      'mac': mac,
    }),
  );

  /// Parses raw datagram bytes, rejecting oversized or malformed payloads.
  static UdpInputPacket? tryParseBytes(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > ProtocolConstants.maxUdpInputPacketBytes) {
      return null;
    }
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) return null;

      final p = decoded['p'];
      final d = decoded['d'];
      final sid = decoded['sid'];
      final seq = decoded['seq'];
      final t = decoded['t'];
      final dx = decoded['dx'];
      final dy = decoded['dy'];
      final mac = decoded['mac'];

      if (p != ProtocolConstants.protocolVersion ||
          d is! String ||
          d.trim().isEmpty ||
          sid is! String ||
          sid.trim().isEmpty ||
          seq is! int ||
          seq <= 0 ||
          t is! String ||
          dx is! int ||
          dy is! int ||
          dx.abs() > ProtocolConstants.maxPointerDelta ||
          dy.abs() > ProtocolConstants.maxPointerDelta ||
          mac is! String ||
          !ProtocolConstants.sha256HexRegex.hasMatch(mac.toLowerCase())) {
        return null;
      }

      final kind = UdpInputKind.tryParse(t);
      if (kind == null) return null;

      return UdpInputPacket(
        protocol: p as String,
        senderDeviceId: d.trim(),
        sessionId: sid.trim(),
        seq: seq,
        kind: kind,
        dx: dx,
        dy: dy,
        mac: mac.toLowerCase(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Verifies the packet HMAC tag in constant time against [authToken].
  bool verifyMac(String authToken) {
    if (authToken.isEmpty) return false;
    final expected = computeMac(
      authToken: authToken,
      senderDeviceId: senderDeviceId,
      sessionId: sessionId,
      seq: seq,
      kind: kind,
      dx: dx,
      dy: dy,
    );
    return HmacVerifier.constantTimeEquals(mac, expected);
  }
}

/// Verified incoming UDP input event emitted by [UdpInputChannel].
final class IncomingUdpInputEvent {
  final String peerDeviceId;
  final UdpInputKind kind;
  final int dx;
  final int dy;
  final int seq;

  const IncomingUdpInputEvent({
    required this.peerDeviceId,
    required this.kind,
    required this.dx,
    required this.dy,
    required this.seq,
  });
}

final class _RegisteredUdpPeerSession {
  final String sessionId;
  final String authToken;
  int lastSeq = 0;

  _RegisteredUdpPeerSession({
    required this.sessionId,
    required this.authToken,
  });
}

/// Shared low-latency authenticated UDP input transport for Phase 5 trackpad
/// pointer moves and scroll events.
final class UdpInputChannel {
  RawDatagramSocket? _serverSocket;
  RawDatagramSocket? _clientSocket;
  StreamSubscription<RawSocketEvent>? _serverSub;
  bool Function(String peerId)? _isPeerOnline;
  bool _disposed = false;

  final Map<String, _RegisteredUdpPeerSession> _sessions = {};
  final StreamController<IncomingUdpInputEvent> _incomingController =
      StreamController<IncomingUdpInputEvent>.broadcast();

  Stream<IncomingUdpInputEvent> get incomingEvents =>
      _incomingController.stream;

  int? get boundPort => _serverSocket?.port;
  bool get isListening => _serverSocket != null && !_disposed;

  /// Starts listening for authenticated UDP input packets.
  Future<int?> startListening({
    InternetAddress? bindAddress,
    int port = ProtocolConstants.inputUdpPort,
    required bool Function(String peerId) isPeerOnline,
  }) async {
    if (_disposed) return null;
    if (_serverSocket != null) {
      _isPeerOnline = isPeerOnline;
      return _serverSocket!.port;
    }

    _isPeerOnline = isPeerOnline;
    try {
      final socket = await RawDatagramSocket.bind(
        bindAddress ?? InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
      );
      if (_disposed) {
        socket.close();
        return null;
      }
      _serverSocket = socket;
      _serverSub = socket.listen((event) {
        if (event != RawSocketEvent.read || _disposed) return;
        while (true) {
          final datagram = socket.receive();
          if (datagram == null) break;
          _handleDatagram(datagram);
        }
      });
      return socket.port;
    } catch (_) {
      return null;
    }
  }

  /// Registers or refreshes a peer's ephemeral UDP session credentials.
  void registerPeerSession({
    required String peerDeviceId,
    required String sessionId,
    required String authToken,
  }) {
    if (_disposed ||
        peerDeviceId.trim().isEmpty ||
        sessionId.trim().isEmpty ||
        authToken.isEmpty) {
      return;
    }
    _sessions[peerDeviceId] = _RegisteredUdpPeerSession(
      sessionId: sessionId,
      authToken: authToken,
    );
  }

  /// Revokes a peer's UDP session so subsequent datagrams are dropped.
  void revokePeerSession(String peerDeviceId) {
    _sessions.remove(peerDeviceId);
  }

  void _handleDatagram(Datagram datagram) {
    final packet = UdpInputPacket.tryParseBytes(datagram.data);
    if (packet == null) return;

    final session = _sessions[packet.senderDeviceId];
    if (session == null) return;

    final onlineCheck = _isPeerOnline;
    if (onlineCheck != null && !onlineCheck(packet.senderDeviceId)) return;

    if (!HmacVerifier.constantTimeEquals(packet.sessionId, session.sessionId)) {
      return;
    }
    if (packet.seq <= session.lastSeq) return;
    if (!packet.verifyMac(session.authToken)) return;

    session.lastSeq = packet.seq;
    if (!_disposed && !_incomingController.isClosed) {
      _incomingController.add(
        IncomingUdpInputEvent(
          peerDeviceId: packet.senderDeviceId,
          kind: packet.kind,
          dx: packet.dx,
          dy: packet.dy,
          seq: packet.seq,
        ),
      );
    }
  }

  /// Sends an HMAC-signed UDP input datagram to `[host]:[port]`.
  Future<bool> sendSignedPacket({
    required String host,
    required int port,
    required String senderDeviceId,
    required String sessionId,
    required String authToken,
    required int seq,
    required UdpInputKind kind,
    required int dx,
    required int dy,
  }) async {
    if (_disposed ||
        host.trim().isEmpty ||
        !ProtocolConstants.isValidPort(port) ||
        senderDeviceId.trim().isEmpty ||
        sessionId.trim().isEmpty ||
        authToken.isEmpty ||
        seq <= 0) {
      return false;
    }

    try {
      final address = InternetAddress.tryParse(host.trim());
      if (address == null) return false;

      var socket = _clientSocket;
      if (socket == null) {
        socket = await RawDatagramSocket.bind(
          address.isLoopback
              ? InternetAddress.loopbackIPv4
              : InternetAddress.anyIPv4,
          0,
          reuseAddress: true,
        );
        if (_disposed) {
          socket.close();
          return false;
        }
        _clientSocket = socket;
      }

      final packet = UdpInputPacket.signed(
        senderDeviceId: senderDeviceId,
        sessionId: sessionId,
        authToken: authToken,
        seq: seq,
        kind: kind,
        dx: dx,
        dy: dy,
      );
      final bytes = packet.toBytes();
      if (bytes.length > ProtocolConstants.maxUdpInputPacketBytes) return false;

      final sent = socket.send(bytes, address, port);
      return sent == bytes.length;
    } catch (_) {
      return false;
    }
  }

  /// Closes sockets, revokes all sessions, and closes the event stream.
  Future<void> dispose() async {
    _disposed = true;
    await _serverSub?.cancel();
    _serverSub = null;
    _serverSocket?.close();
    _serverSocket = null;
    _clientSocket?.close();
    _clientSocket = null;
    _sessions.clear();
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}
