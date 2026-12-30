import 'dart:async';
import 'dart:io';

import '../protocol/discovery_packet.dart';
import '../protocol/protocol_constants.dart';
import 'network_interface_helper.dart';

/// Raw discovered peer record emitted by [UdpDiscoveryService].
final class DiscoveredPeerRecord {
  final String deviceId;
  final String deviceName;
  final String platform;
  final String host;
  final int httpsPort;
  final String certFp;
  final List<String> capabilities;
  final String? macAddress;
  final DateTime lastSeenAt;

  const DiscoveredPeerRecord({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.host,
    required this.httpsPort,
    required this.certFp,
    required this.capabilities,
    this.macAddress,
    required this.lastSeenAt,
  });
}

/// Pure-Dart UDP LAN & Mobile Hotspot discovery service (`:45820`).
///
/// Uses directed `/24` broadcasts, global `255.255.255.255`, multicast group
/// `239.255.76.66`, and `.1` hotspot gateway probing.
/// Never passes `reusePort: true` (unsupported on Windows).
final class UdpDiscoveryService {
  final int port;
  final NetworkInterfaceHelper _networkHelper;
  final Duration pruneAfter;
  final Duration broadcastInterval;
  final DateTime Function() _now;

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _socketSub;
  Timer? _broadcastTimer;
  Timer? _pruneTimer;

  String? _selfDeviceId;
  String? _selfDeviceName;
  String? _selfPlatform;
  int? _selfHttpsPort;
  String? _selfCertFp;
  List<String> _selfCapabilities = ProtocolConstants.supportedCapabilities;
  String? _selfMacAddress;

  final Map<String, DiscoveredPeerRecord> _peers = {};
  final StreamController<List<DiscoveredPeerRecord>> _peersController =
      StreamController<List<DiscoveredPeerRecord>>.broadcast();

  UdpDiscoveryService({
    this.port = ProtocolConstants.discoveryPort,
    this._networkHelper = const SystemNetworkInterfaceHelper(),
    this.pruneAfter = ProtocolConstants.discoveryPruneAfter,
    this.broadcastInterval = ProtocolConstants.discoveryBroadcastInterval,
    this._now = DateTime.now,
  });

  Stream<List<DiscoveredPeerRecord>> get peersStream => _peersController.stream;

  List<DiscoveredPeerRecord> get currentPeers =>
      List<DiscoveredPeerRecord>.unmodifiable(_peers.values);

  bool get isRunning => _socket != null;

  /// Binds UDP socket and starts periodic discovery announcements.
  Future<void> start({
    required String deviceId,
    required String deviceName,
    required String platform,
    required int httpsPort,
    required String certFp,
    List<String> capabilities = ProtocolConstants.supportedCapabilities,
    String? macAddress,
  }) async {
    _selfDeviceId = deviceId;
    _selfDeviceName = deviceName;
    _selfPlatform = platform;
    _selfHttpsPort = httpsPort;
    _selfCertFp = certFp.toLowerCase();
    _selfCapabilities = capabilities;
    _selfMacAddress = macAddress;

    if (_socket != null) return;

    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
    );
    socket.broadcastEnabled = true;
    _socket = socket;

    // Defensively join multicast group per interface; ignore unsupported OS errors.
    final multicastAddr = InternetAddress(ProtocolConstants.multicastAddress);
    try {
      socket.joinMulticast(multicastAddr);
    } catch (_) {
      // Fallback broadcasts still function across Wi-Fi and Mobile Hotspot.
    }
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        try {
          socket.joinMulticast(multicastAddr, iface);
        } catch (_) {}
      }
    } catch (_) {}

    _socketSub = socket.listen(
      (event) {
        if (event == RawSocketEvent.read) {
          _drainIncomingDatagrams();
        }
      },
      onError: (_) {},
    );

    _broadcastTimer = Timer.periodic(broadcastInterval, (_) {
      unawaited(broadcastProbe());
    });
    _pruneTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _pruneStalePeers();
    });

    await broadcastProbe();
  }

  /// Sends a `DISCOVER_REQ` probe across all active IPv4 subnet targets.
  Future<void> broadcastProbe() async {
    final socket = _socket;
    if (socket == null || _selfDeviceId == null) return;

    final packet = DiscoveryPacket(
      type: DiscoveryPacketType.request,
      deviceId: _selfDeviceId!,
      deviceName: _selfDeviceName ?? 'LanBeam',
      platform: _selfPlatform ?? 'unknown',
      httpsPort: _selfHttpsPort ?? ProtocolConstants.defaultHttpsPort,
      certFp: _selfCertFp ?? '',
      capabilities: _selfCapabilities,
      macAddress: _selfMacAddress,
      ts: _now().millisecondsSinceEpoch,
    );

    List<int> bytes;
    try {
      bytes = packet.encode();
    } catch (_) {
      return;
    }

    final targets = <String>{
      '255.255.255.255',
      ProtocolConstants.multicastAddress,
    };

    try {
      final endpoints = await _networkHelper.getActiveIpv4Endpoints();
      for (final ep in endpoints) {
        targets.add(ep.broadcastAddress);
        targets.add(ep.gatewayCandidate);
      }
    } catch (_) {
      // Global broadcast + multicast remain active.
    }

    for (final target in targets) {
      try {
        socket.send(bytes, InternetAddress(target), port);
      } catch (_) {
        // Ignore unreachable subnet targets (e.g. disconnected virtual adapter).
      }
    }
  }

  void _drainIncomingDatagrams() {
    final socket = _socket;
    if (socket == null) return;

    while (true) {
      final datagram = socket.receive();
      if (datagram == null) break;
      _handleDatagram(datagram);
    }
  }

  void _handleDatagram(Datagram datagram) {
    DiscoveryPacket packet;
    try {
      packet = DiscoveryPacket.decode(datagram.data);
    } catch (_) {
      return;
    }

    if (packet.deviceId == _selfDeviceId) return;

    final senderIp = datagram.address.address;
    if (packet.type == DiscoveryPacketType.request) {
      _replyWithResponse(datagram.address, datagram.port);
      if (ProtocolConstants.sha256HexRegex.hasMatch(packet.certFp)) {
        _upsertPeer(packet, senderIp);
      }
      return;
    }

    _upsertPeer(packet, senderIp);
  }

  void _replyWithResponse(InternetAddress address, int targetPort) {
    final socket = _socket;
    final deviceId = _selfDeviceId;
    final certFp = _selfCertFp;
    if (socket == null || deviceId == null || certFp == null) return;

    final response = DiscoveryPacket(
      type: DiscoveryPacketType.response,
      deviceId: deviceId,
      deviceName: _selfDeviceName ?? 'LanBeam',
      platform: _selfPlatform ?? 'unknown',
      httpsPort: _selfHttpsPort ?? ProtocolConstants.defaultHttpsPort,
      certFp: certFp,
      capabilities: _selfCapabilities,
      macAddress: _selfMacAddress,
      ts: _now().millisecondsSinceEpoch,
    );

    try {
      socket.send(response.encode(), address, targetPort);
    } catch (_) {
      // Ignore send error for transient peers.
    }
  }

  void _upsertPeer(DiscoveryPacket packet, String host) {
    _peers[packet.deviceId] = DiscoveredPeerRecord(
      deviceId: packet.deviceId,
      deviceName: packet.deviceName,
      platform: packet.platform,
      host: host,
      httpsPort: packet.httpsPort,
      certFp: packet.certFp,
      capabilities: packet.capabilities,
      macAddress: packet.macAddress,
      lastSeenAt: _now(),
    );
    _emitPeers();
  }

  void _pruneStalePeers() {
    final cutoff = _now().subtract(pruneAfter);
    var changed = false;
    _peers.removeWhere((_, record) {
      final stale = record.lastSeenAt.isBefore(cutoff);
      if (stale) changed = true;
      return stale;
    });
    if (changed) _emitPeers();
  }

  void _emitPeers() {
    if (!_peersController.isClosed) {
      final list = _peers.values.toList(growable: false)
        ..sort((a, b) => a.deviceName.compareTo(b.deviceName));
      _peersController.add(List<DiscoveredPeerRecord>.unmodifiable(list));
    }
  }

  /// Stops timers and closes the UDP socket.
  Future<void> stop() async {
    _broadcastTimer?.cancel();
    _broadcastTimer = null;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    await _socketSub?.cancel();
    _socketSub = null;
    _socket?.close();
    _socket = null;
    _peers.clear();
  }

  /// Fully disposes socket, timers, and broadcast stream controller.
  Future<void> dispose() async {
    await stop();
    if (!_peersController.isClosed) {
      await _peersController.close();
    }
  }
}
