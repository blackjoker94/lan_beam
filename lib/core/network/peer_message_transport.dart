import 'dart:async';

import '../protocol/wire_envelope.dart';
import 'lan_https_server.dart';
import 'peer_session_pool.dart';

/// Authenticated control envelope received from a connected peer over WSS.
final class IncomingPeerEnvelope {
  final String peerDeviceId;
  final WireEnvelope envelope;

  const IncomingPeerEnvelope({
    required this.peerDeviceId,
    required this.envelope,
  });
}

/// Shared pure-Dart bidirectional messaging seam over active WSS sessions.
///
/// Decouples feature repositories (clipboard, transfer, remote) from the
/// concrete server vs. client socket ownership inside `pairing`.
abstract interface class PeerMessageTransport {
  Stream<IncomingPeerEnvelope> get incomingEnvelopes;
  bool sendToPeer(String peerDeviceId, WireEnvelope envelope);
  int broadcastToOnlinePeers(WireEnvelope envelope);
  Set<String> get onlinePeerIds;
  String? get activeTargetPeerId;
  String get localDeviceId;
  String get localDeviceName;
  String? resolvePeerName(String peerDeviceId);
}

/// Concrete [PeerMessageTransport] bridging [LanHttpsServer] (Windows host)
/// and/or [PeerSessionPool] (Android client).
final class LanPeerMessageTransport implements PeerMessageTransport {
  LanHttpsServer? _server;
  PeerSessionPool? _pool;
  StreamSubscription<IncomingPeerEnvelope>? _serverSub;
  StreamSubscription<IncomingPeerEnvelope>? _poolSub;

  String _localDeviceId = '';
  String _localDeviceName = 'LanBeam';
  String? _hostActiveTargetPeerId;
  final Map<String, String> _peerNames = {};

  final StreamController<IncomingPeerEnvelope> _incomingController =
      StreamController<IncomingPeerEnvelope>.broadcast();

  @override
  Stream<IncomingPeerEnvelope> get incomingEnvelopes =>
      _incomingController.stream;

  @override
  String get localDeviceId => _localDeviceId;

  @override
  String get localDeviceName => _localDeviceName;

  @override
  String? get activeTargetPeerId =>
      _pool?.currentSnapshot.activeTargetDeviceId ?? _hostActiveTargetPeerId;

  @override
  Set<String> get onlinePeerIds {
    final ids = <String>{};
    final pool = _pool;
    if (pool != null) {
      for (final entry in pool.currentSnapshot.sessions.entries) {
        if (entry.value.status == PoolConnectionStatus.connected) {
          ids.add(entry.key);
        }
      }
    }
    final server = _server;
    if (server != null) {
      ids.addAll(server.connectedClientIds);
    }
    return Set<String>.unmodifiable(ids);
  }

  /// Updates the local device identity announced in outbound feature envelopes.
  void setLocalIdentity({
    required String deviceId,
    required String deviceName,
  }) {
    _localDeviceId = deviceId;
    _localDeviceName = deviceName;
  }

  /// Updates known peer display names synced from paired device records.
  void updatePeerNames(Map<String, String> names) {
    _peerNames
      ..clear()
      ..addAll(names);
  }

  /// Updates the active target peer ID when running in server/host mode.
  void setHostActiveTargetPeerId(String? deviceId) {
    _hostActiveTargetPeerId = deviceId;
  }

  /// Notifies all feature subscribers that [peerDeviceId] was unpaired locally
  /// so per-peer caches, UDP targets, and active capture streams clean up.
  void notifyPeerUnpaired(String peerDeviceId) {
    if (_incomingController.isClosed) return;
    _incomingController.add(
      IncomingPeerEnvelope(
        peerDeviceId: peerDeviceId,
        envelope: WireEnvelope(
          id: 'local-unpair-$peerDeviceId',
          type: 'session.unpair',
          ts: DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
  }

  /// Attaches an active [LanHttpsServer] and/or [PeerSessionPool] to merge
  /// incoming application-level WSS envelopes into [incomingEnvelopes].
  void attach({
    LanHttpsServer? server,
    PeerSessionPool? pool,
  }) {
    unawaited(_serverSub?.cancel());
    unawaited(_poolSub?.cancel());
    _serverSub = null;
    _poolSub = null;

    _server = server;
    _pool = pool;

    if (server != null) {
      _serverSub = server.incomingMessagesStream.listen((msg) {
        if (!_incomingController.isClosed) {
          _incomingController.add(msg);
        }
      });
    }
    if (pool != null) {
      _poolSub = pool.incomingMessagesStream.listen((msg) {
        if (!_incomingController.isClosed) {
          _incomingController.add(msg);
        }
      });
    }
  }

  @override
  String? resolvePeerName(String peerDeviceId) => _peerNames[peerDeviceId];

  @override
  bool sendToPeer(String peerDeviceId, WireEnvelope envelope) {
    final pool = _pool;
    if (pool != null && pool.sendToPeer(peerDeviceId, envelope)) {
      return true;
    }
    final server = _server;
    if (server != null && server.sendToClient(peerDeviceId, envelope)) {
      return true;
    }
    return false;
  }

  @override
  int broadcastToOnlinePeers(WireEnvelope envelope) {
    var sent = 0;
    for (final peerId in onlinePeerIds) {
      if (sendToPeer(peerId, envelope)) sent++;
    }
    return sent;
  }

  /// Detaches socket subscriptions without closing [incomingEnvelopes].
  Future<void> detach() async {
    await _serverSub?.cancel();
    await _poolSub?.cancel();
    _serverSub = null;
    _poolSub = null;
    _server = null;
    _pool = null;
  }

  /// Detaches all listeners and closes the broadcast controller.
  Future<void> dispose() async {
    await detach();
    if (!_incomingController.isClosed) {
      await _incomingController.close();
    }
  }
}
