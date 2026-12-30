import 'package:collection/collection.dart';

/// Public identity and listening metadata for the local LanBeam node.
final class LocalDeviceInfo {
  final String deviceId;
  final String deviceName;
  final String platform;
  final String certFingerprint;
  final List<String> localIpv4s;
  final int httpsPort;
  final bool isServerListening;
  final List<String> capabilities;
  final String? macAddress;

  const LocalDeviceInfo({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.certFingerprint,
    required this.localIpv4s,
    required this.httpsPort,
    required this.isServerListening,
    required this.capabilities,
    this.macAddress,
  });

  static const ListEquality<String> _listEq = ListEquality<String>();

  String get shortFingerprint => certFingerprint.length >= 12
      ? '${certFingerprint.substring(0, 4)}…${certFingerprint.substring(certFingerprint.length - 4)}'
      : certFingerprint;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalDeviceInfo &&
          other.deviceId == deviceId &&
          other.deviceName == deviceName &&
          other.platform == platform &&
          other.certFingerprint == certFingerprint &&
          _listEq.equals(other.localIpv4s, localIpv4s) &&
          other.httpsPort == httpsPort &&
          other.isServerListening == isServerListening &&
          _listEq.equals(other.capabilities, capabilities) &&
          other.macAddress == macAddress;

  @override
  int get hashCode => Object.hash(
    deviceId,
    deviceName,
    platform,
    certFingerprint,
    _listEq.hash(localIpv4s),
    httpsPort,
    isServerListening,
    _listEq.hash(capabilities),
    macAddress,
  );
}
