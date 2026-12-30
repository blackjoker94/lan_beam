import '../../domain/entity/trusted_device.dart';

/// Data-layer model holding `authToken` strictly inside `data/`.
/// Maps to token-free [TrustedDevice] when crossing into `domain/`.
final class StoredTrustedDeviceModel {
  final String deviceId;
  final String deviceName;
  final String platform;
  final String certFingerprint;
  final String authToken;
  final String lastKnownHost;
  final int lastKnownPort;
  final List<String> capabilities;
  final String? macAddress;
  final DateTime pairedAt;
  final DateTime? lastSeenAt;

  const StoredTrustedDeviceModel({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.certFingerprint,
    required this.authToken,
    required this.lastKnownHost,
    required this.lastKnownPort,
    required this.capabilities,
    this.macAddress,
    required this.pairedAt,
    this.lastSeenAt,
  });

  StoredTrustedDeviceModel copyWith({
    String? deviceName,
    String? lastKnownHost,
    int? lastKnownPort,
    List<String>? capabilities,
    String? macAddress,
    DateTime? lastSeenAt,
  }) => StoredTrustedDeviceModel(
    deviceId: deviceId,
    deviceName: deviceName ?? this.deviceName,
    platform: platform,
    certFingerprint: certFingerprint,
    authToken: authToken,
    lastKnownHost: lastKnownHost ?? this.lastKnownHost,
    lastKnownPort: lastKnownPort ?? this.lastKnownPort,
    capabilities: capabilities ?? this.capabilities,
    macAddress: macAddress ?? this.macAddress,
    pairedAt: pairedAt,
    lastSeenAt: lastSeenAt ?? this.lastSeenAt,
  );

  Map<String, Object?> toJson() => {
    'deviceId': deviceId,
    'deviceName': deviceName,
    'platform': platform,
    'certFingerprint': certFingerprint,
    'authToken': authToken,
    'lastKnownHost': lastKnownHost,
    'lastKnownPort': lastKnownPort,
    'capabilities': capabilities,
    if (macAddress != null) 'macAddress': macAddress,
    'pairedAtMs': pairedAt.millisecondsSinceEpoch,
    if (lastSeenAt != null) 'lastSeenAtMs': lastSeenAt!.millisecondsSinceEpoch,
  };

  factory StoredTrustedDeviceModel.fromJson(Map<String, dynamic> json) {
    final rawCaps = json['capabilities'];
    final caps = rawCaps is List
        ? rawCaps.whereType<String>().toList(growable: false)
        : const <String>[];

    final pairedAtMs = json['pairedAtMs'] as int? ?? 0;
    final lastSeenAtMs = json['lastSeenAtMs'] as int?;

    return StoredTrustedDeviceModel(
      deviceId: json['deviceId'] as String,
      deviceName: json['deviceName'] as String,
      platform: json['platform'] as String? ?? 'unknown',
      certFingerprint: (json['certFingerprint'] as String).toLowerCase(),
      authToken: json['authToken'] as String,
      lastKnownHost: json['lastKnownHost'] as String,
      lastKnownPort: json['lastKnownPort'] as int,
      capabilities: caps,
      macAddress: json['macAddress'] as String?,
      pairedAt: DateTime.fromMillisecondsSinceEpoch(pairedAtMs),
      lastSeenAt: lastSeenAtMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lastSeenAtMs)
          : null,
    );
  }

  TrustedDevice toDomainEntity() => TrustedDevice(
    deviceId: deviceId,
    deviceName: deviceName,
    platform: platform,
    certFingerprint: certFingerprint,
    lastKnownHost: lastKnownHost,
    lastKnownPort: lastKnownPort,
    capabilities: capabilities,
    macAddress: macAddress,
    pairedAt: pairedAt,
    lastSeenAt: lastSeenAt,
  );

  @override
  String toString() =>
      'StoredTrustedDeviceModel(id: $deviceId, name: $deviceName, token: [REDACTED])';
}
