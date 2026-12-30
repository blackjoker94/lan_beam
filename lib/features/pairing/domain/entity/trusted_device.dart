import 'package:collection/collection.dart';

/// Domain entity representing a paired peer.
///
/// Security invariant: NEVER contains raw `authToken` material.
final class TrustedDevice {
  final String deviceId;
  final String deviceName;
  final String platform;
  final String certFingerprint;
  final String lastKnownHost;
  final int lastKnownPort;
  final List<String> capabilities;
  final String? macAddress;
  final DateTime pairedAt;
  final DateTime? lastSeenAt;

  const TrustedDevice({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.certFingerprint,
    required this.lastKnownHost,
    required this.lastKnownPort,
    required this.capabilities,
    this.macAddress,
    required this.pairedAt,
    this.lastSeenAt,
  });

  static const ListEquality<String> _listEq = ListEquality<String>();

  String get shortFingerprint => certFingerprint.length >= 12
      ? '${certFingerprint.substring(0, 4)}…${certFingerprint.substring(certFingerprint.length - 4)}'
      : certFingerprint;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrustedDevice &&
          other.deviceId == deviceId &&
          other.deviceName == deviceName &&
          other.platform == platform &&
          other.certFingerprint == certFingerprint &&
          other.lastKnownHost == lastKnownHost &&
          other.lastKnownPort == lastKnownPort &&
          _listEq.equals(other.capabilities, capabilities) &&
          other.macAddress == macAddress &&
          other.pairedAt == pairedAt &&
          other.lastSeenAt == lastSeenAt;

  @override
  int get hashCode => Object.hash(
    deviceId,
    deviceName,
    platform,
    certFingerprint,
    lastKnownHost,
    lastKnownPort,
    _listEq.hash(capabilities),
    macAddress,
    pairedAt,
    lastSeenAt,
  );

  @override
  String toString() =>
      'TrustedDevice(id: $deviceId, name: $deviceName, host: $lastKnownHost:$lastKnownPort, fp: $shortFingerprint)';
}
