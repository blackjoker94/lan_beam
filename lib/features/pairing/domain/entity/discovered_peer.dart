import 'package:collection/collection.dart';

/// Peer discovered via UDP LAN / Mobile Hotspot broadcast.
final class DiscoveredPeer {
  final String deviceId;
  final String deviceName;
  final String platform;
  final String host;
  final int httpsPort;
  final String certFingerprint;
  final List<String> capabilities;
  final String? macAddress;
  final bool isPaired;
  final DateTime lastSeenAt;

  const DiscoveredPeer({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.host,
    required this.httpsPort,
    required this.certFingerprint,
    required this.capabilities,
    this.macAddress,
    required this.isPaired,
    required this.lastSeenAt,
  });

  static const ListEquality<String> _listEq = ListEquality<String>();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoveredPeer &&
          other.deviceId == deviceId &&
          other.deviceName == deviceName &&
          other.platform == platform &&
          other.host == host &&
          other.httpsPort == httpsPort &&
          other.certFingerprint == certFingerprint &&
          _listEq.equals(other.capabilities, capabilities) &&
          other.macAddress == macAddress &&
          other.isPaired == isPaired &&
          other.lastSeenAt == lastSeenAt;

  @override
  int get hashCode => Object.hash(
    deviceId,
    deviceName,
    platform,
    host,
    httpsPort,
    certFingerprint,
    _listEq.hash(capabilities),
    macAddress,
    isPaired,
    lastSeenAt,
  );
}
