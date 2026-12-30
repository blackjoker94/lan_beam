import 'dart:async';
import 'dart:io';

import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/io.dart';

import '../protocol/protocol_constants.dart';
import '../protocol/wire_envelope.dart';
import '../security/certificate_service.dart';
import 'peer_message_transport.dart';

/// Connection lifecycle for each paired PC in the concurrent WSS pool.
enum PoolConnectionStatus {
  disconnected,
  connecting,
  connected,
  reconnecting,
  unauthorized,
}

/// Token-free peer session snapshot emitted to upper layers.
final class PeerSessionSnapshot {
  final String deviceId;
  final String host;
  final int port;
  final PoolConnectionStatus status;
  final int? latencyMs;
  final DateTime? lastSeenAt;

  const PeerSessionSnapshot({
    required this.deviceId,
    required this.host,
    required this.port,
    required this.status,
    this.latencyMs,
    this.lastSeenAt,
  });
}

/// Aggregate snapshot of the multi-PC session pool.
final class PeerPoolSnapshot {
  final Map<String, PeerSessionSnapshot> sessions;
  final String? activeTargetDeviceId;

  const PeerPoolSnapshot({
    required this.sessions,
    required this.activeTargetDeviceId,
  });
}

final class _PeerEntry {
  final String deviceId;
  String host;
  int port;
  final String certFp;
  final String authToken;

  PoolConnectionStatus status = PoolConnectionStatus.disconnected;
  int? latencyMs;
  DateTime? lastSeenAt;

  IOWebSocketChannel? channel;
  HttpClient? httpClient;
  StreamSubscription<dynamic>? sub;
  Timer? pingTimer;
  Timer? pongTimeoutTimer;
  Timer? reconnectTimer;
  int reconnectAttempt = 0;
  DateTime? pendingPingSentAt;
  bool disposed = false;

  _PeerEntry({
    required this.deviceId,
    required this.host,
    required this.port,
    required this.certFp,
    required this.authToken,
  });
}

/// Concurrent multi-PC pinned-TLS `WSS` connection pool with heartbeat latency
/// tracking, exponential backoff reconnect, and DHCP IP-drift healing.
final class PeerSessionPool {
  final CertificateService _certificateService;
  final String Function() _localDeviceIdProvider;
  final String Function() _localDeviceNameProvider;
  final String _localPlatform;
  final Duration pingInterval;
  final Duration pongTimeout;
  final List<Duration> reconnectBackoff;
  final DateTime Function() _now;
  final Uuid _uuid;

  final Map<String, _PeerEntry> _entries = {};
  String? _activeTargetDeviceId;
  bool _disposed = false;

  final StreamController<PeerPoolSnapshot> _snapshotController =
      StreamController<PeerPoolSnapshot>.broadcast();
  final StreamController<IncomingPeerEnvelope> _incomingMessagesController =
      StreamController<IncomingPeerEnvelope>.broadcast();

  PeerSessionPool({
    required this._certificateService,
    required this._localDeviceIdProvider,
    required this._localDeviceNameProvider,
    required this._localPlatform,
    this.pingInterval = ProtocolConstants.wsPingInterval,
    this.pongTimeout = ProtocolConstants.wsPongTimeout,
    this.reconnectBackoff = ProtocolConstants.reconnectBackoffSchedule,
    this._now = DateTime.now,
    this._uuid = const Uuid(),
  });

  Stream<PeerPoolSnapshot> get snapshotStream => _snapshotController.stream;

  /// Broadcast stream of authenticated application-level WSS envelopes
  /// received from connected host PCs.
  Stream<IncomingPeerEnvelope> get incomingMessagesStream =>
      _incomingMessagesController.stream;

  PeerPoolSnapshot get currentSnapshot => PeerPoolSnapshot(
    sessions: Map<String, PeerSessionSnapshot>.unmodifiable(
      _entries.map(
        (id, entry) => MapEntry(
          id,
          PeerSessionSnapshot(
            deviceId: entry.deviceId,
            host: entry.host,
            port: entry.port,
            status: entry.status,
            latencyMs: entry.latencyMs,
            lastSeenAt: entry.lastSeenAt,
          ),
        ),
      ),
    ),
    activeTargetDeviceId: _activeTargetDeviceId,
  );

  /// Adds or updates a paired PC in the pool and optionally connects immediately.
  Future<void> upsertPeer({
    required String deviceId,
    required String host,
    required int port,
    required String certFp,
    required String authToken,
    bool autoConnect = true,
  }) async {
    if (_disposed) return;

    final existing = _entries[deviceId];
    if (existing != null) {
      await _teardownEntry(existing);
    }

    final entry = _PeerEntry(
      deviceId: deviceId,
      host: host,
      port: port,
      certFp: certFp.toLowerCase(),
      authToken: authToken,
    );
    _entries[deviceId] = entry;
    _activeTargetDeviceId ??= deviceId;
    _emit();

    if (autoConnect) {
      await _connectEntry(entry, isReconnect: false);
    }
  }

  /// Removes a paired PC from the pool, optionally notifying it via `session.unpair`.
  Future<void> removePeer(
    String deviceId, {
    bool sendUnpairFrame = false,
  }) async {
    final entry = _entries.remove(deviceId);
    if (entry == null) return;

    if (sendUnpairFrame && entry.channel != null) {
      try {
        entry.channel!.sink.add(
          WireEnvelope(
            id: _uuid.v4(),
            type: ProtocolConstants.eventSessionUnpair,
            ts: _now().millisecondsSinceEpoch,
          ).encode(),
        );
      } catch (_) {}
    }

    entry.disposed = true;
    await _teardownEntry(entry);

    if (_activeTargetDeviceId == deviceId) {
      _activeTargetDeviceId = _entries.keys.isEmpty ? null : _entries.keys.first;
    }
    _emit();
  }

  /// Selects the active target PC for commands and single-target actions.
  void setActiveTarget(String? deviceId) {
    if (deviceId != null && !_entries.containsKey(deviceId)) return;
    if (_activeTargetDeviceId == deviceId) return;
    _activeTargetDeviceId = deviceId;
    _emit();
  }

  /// Manually forces a reconnect attempt for a specific paired PC.
  Future<void> reconnectPeer(String deviceId) async {
    final entry = _entries[deviceId];
    if (entry == null || _disposed) return;
    entry.reconnectAttempt = 0;
    await _teardownEntry(entry);
    await _connectEntry(entry, isReconnect: false);
  }

  /// Reconnects all paired PCs that are not currently connected.
  Future<void> reconnectAll() async {
    if (_disposed) return;
    final targets = _entries.values
        .where((e) => e.status != PoolConnectionStatus.connected)
        .toList(growable: false);
    await Future.wait(
      targets.map((e) {
        e.reconnectAttempt = 0;
        return _connectEntry(e, isReconnect: false);
      }),
    );
  }

  /// DHCP IP-drift healing: updates host/port ONLY when BOTH `deviceId` and
  /// the pinned SHA-256 `certFp` match the stored peer identity.
  Future<bool> updatePeerHostFromDiscovery({
    required String deviceId,
    required String discoveredCertFp,
    required String newHost,
    required int newPort,
  }) async {
    final entry = _entries[deviceId];
    if (entry == null || _disposed) return false;
    if (entry.certFp != discoveredCertFp.toLowerCase()) return false;
    if (entry.host == newHost && entry.port == newPort) return false;

    entry.host = newHost;
    entry.port = newPort;
    _emit();

    if (entry.status != PoolConnectionStatus.connected &&
        entry.status != PoolConnectionStatus.unauthorized) {
      entry.reconnectAttempt = 0;
      await _teardownEntry(entry);
      await _connectEntry(entry, isReconnect: true);
    }
    return true;
  }

  /// Sends a control envelope to a specific connected peer.
  bool sendToPeer(String deviceId, WireEnvelope envelope) {
    final entry = _entries[deviceId];
    final channel = entry?.channel;
    if (entry == null ||
        channel == null ||
        entry.status != PoolConnectionStatus.connected) {
      return false;
    }
    try {
      channel.sink.add(envelope.encode());
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Broadcasts a control envelope to every currently online PC.
  int broadcastToOnlinePeers(WireEnvelope envelope) {
    var sent = 0;
    for (final id in _entries.keys) {
      if (sendToPeer(id, envelope)) sent++;
    }
    return sent;
  }

  Future<void> _connectEntry(
    _PeerEntry entry, {
    required bool isReconnect,
  }) async {
    if (_disposed || entry.disposed) return;

    entry.reconnectTimer?.cancel();
    entry.reconnectTimer = null;
    entry.status = isReconnect
        ? PoolConnectionStatus.reconnecting
        : PoolConnectionStatus.connecting;
    _emit();

    final client = _certificateService.createPinnedHttpClient(entry.certFp);
    entry.httpClient = client;

    try {
      final uri = Uri(
        scheme: 'wss',
        host: entry.host,
        port: entry.port,
        path: ProtocolConstants.routeWs,
      );

      final socket = await WebSocket.connect(
        uri.toString(),
        headers: {
          ProtocolConstants.headerDeviceId: _localDeviceIdProvider(),
          ProtocolConstants.headerAuthorization:
              '${ProtocolConstants.bearerPrefix}${entry.authToken}',
        },
        customClient: client,
      ).timeout(const Duration(seconds: 6));

      if (_disposed || entry.disposed) {
        await socket.close();
        client.close(force: true);
        return;
      }

      final channel = IOWebSocketChannel(socket);
      entry.channel = channel;
      entry.status = PoolConnectionStatus.connected;
      entry.reconnectAttempt = 0;
      entry.lastSeenAt = _now();
      _emit();

      // Send session.hello immediately.
      sendToPeer(
        entry.deviceId,
        WireEnvelope(
          id: _uuid.v4(),
          type: ProtocolConstants.eventSessionHello,
          ts: _now().millisecondsSinceEpoch,
          payload: {
            'deviceId': _localDeviceIdProvider(),
            'deviceName': _localDeviceNameProvider(),
            'platform': _localPlatform,
            'capabilities': ProtocolConstants.supportedCapabilities,
          },
        ),
      );

      _startHeartbeat(entry);

      entry.sub = channel.stream.listen(
        (dynamic raw) {
          if (raw is! String) return;
          _handleIncoming(entry, raw);
        },
        onDone: () => _handleDisconnect(entry),
        onError: (_) => _handleDisconnect(entry),
        cancelOnError: true,
      );
    } on WebSocketException catch (e) {
      await _teardownEntry(entry);
      if (e.message.contains('401')) {
        entry.status = PoolConnectionStatus.unauthorized;
        _emit();
        return;
      }
      _scheduleReconnect(entry);
    } on HandshakeException {
      await _teardownEntry(entry);
      entry.status = PoolConnectionStatus.unauthorized;
      _emit();
    } catch (_) {
      await _teardownEntry(entry);
      _scheduleReconnect(entry);
    }
  }

  void _startHeartbeat(_PeerEntry entry) {
    entry.pingTimer?.cancel();
    _sendPing(entry);
    entry.pingTimer = Timer.periodic(pingInterval, (_) => _sendPing(entry));
  }

  void _sendPing(_PeerEntry entry) {
    if (_disposed ||
        entry.disposed ||
        entry.status != PoolConnectionStatus.connected) {
      return;
    }
    entry.pendingPingSentAt = _now();
    final sent = sendToPeer(
      entry.deviceId,
      WireEnvelope(
        id: _uuid.v4(),
        type: ProtocolConstants.eventSystemPing,
        ts: entry.pendingPingSentAt!.millisecondsSinceEpoch,
      ),
    );
    if (!sent) return;

    entry.pongTimeoutTimer?.cancel();
    entry.pongTimeoutTimer = Timer(pongTimeout, () {
      if (entry.status == PoolConnectionStatus.connected) {
        unawaited(_teardownEntry(entry));
        _scheduleReconnect(entry);
      }
    });
  }

  void _handleIncoming(_PeerEntry entry, String raw) {
    WireEnvelope envelope;
    try {
      envelope = WireEnvelope.decode(raw);
    } catch (_) {
      return;
    }

    entry.lastSeenAt = _now();

    switch (envelope.type) {
      case ProtocolConstants.eventSystemPong:
        entry.pongTimeoutTimer?.cancel();
        entry.pongTimeoutTimer = null;
        final sentAt = entry.pendingPingSentAt;
        if (sentAt != null) {
          final rtt = _now().difference(sentAt).inMilliseconds;
          entry.latencyMs = rtt < 1 ? 1 : rtt;
          entry.pendingPingSentAt = null;
        }
        _emit();
      case ProtocolConstants.eventSessionAck:
        _emit();
        if (!_incomingMessagesController.isClosed) {
          _incomingMessagesController.add(
            IncomingPeerEnvelope(
              peerDeviceId: entry.deviceId,
              envelope: envelope,
            ),
          );
        }
      case ProtocolConstants.eventSessionUnpair:
        if (!_incomingMessagesController.isClosed) {
          _incomingMessagesController.add(
            IncomingPeerEnvelope(
              peerDeviceId: entry.deviceId,
              envelope: envelope,
            ),
          );
        }
        unawaited(() async {
          await _teardownEntry(entry);
          entry.status = PoolConnectionStatus.unauthorized;
          _emit();
        }());
      default:
        if (!_incomingMessagesController.isClosed) {
          _incomingMessagesController.add(
            IncomingPeerEnvelope(
              peerDeviceId: entry.deviceId,
              envelope: envelope,
            ),
          );
        }
        break;
    }
  }

  void _handleDisconnect(_PeerEntry entry) {
    if (_disposed || entry.disposed) return;
    if (entry.status == PoolConnectionStatus.unauthorized) return;
    unawaited(_teardownEntry(entry));
    _scheduleReconnect(entry);
  }

  void _scheduleReconnect(_PeerEntry entry) {
    if (_disposed || entry.disposed) return;
    entry.status = PoolConnectionStatus.reconnecting;
    _emit();

    final index = entry.reconnectAttempt.clamp(0, reconnectBackoff.length - 1);
    final delay = reconnectBackoff[index];
    entry.reconnectAttempt++;

    entry.reconnectTimer?.cancel();
    entry.reconnectTimer = Timer(delay, () {
      if (!_disposed && !entry.disposed) {
        unawaited(_connectEntry(entry, isReconnect: true));
      }
    });
  }

  Future<void> _teardownEntry(_PeerEntry entry) async {
    entry.pingTimer?.cancel();
    entry.pingTimer = null;
    entry.pongTimeoutTimer?.cancel();
    entry.pongTimeoutTimer = null;
    entry.reconnectTimer?.cancel();
    entry.reconnectTimer = null;

    await entry.sub?.cancel();
    entry.sub = null;

    final channel = entry.channel;
    entry.channel = null;
    if (channel != null) {
      try {
        await channel.sink.close();
      } catch (_) {}
    }

    final client = entry.httpClient;
    entry.httpClient = null;
    client?.close(force: true);
  }

  void _emit() {
    if (!_snapshotController.isClosed) {
      _snapshotController.add(currentSnapshot);
    }
  }

  /// Disposes every peer connection, timer, and stream controller cleanly.
  Future<void> dispose() async {
    _disposed = true;
    final entries = _entries.values.toList(growable: false);
    _entries.clear();
    for (final entry in entries) {
      entry.disposed = true;
      await _teardownEntry(entry);
    }
    if (!_snapshotController.isClosed) {
      await _snapshotController.close();
    }
    if (!_incomingMessagesController.isClosed) {
      await _incomingMessagesController.close();
    }
  }
}
