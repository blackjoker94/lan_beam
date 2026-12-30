/// DTO returned by `GET /api/v1/info`.
final class ServerInfoDto {
  final String proto;
  final String deviceId;
  final String deviceName;
  final String platform;
  final int httpsPort;
  final String certFp;
  final List<String> capabilities;
  final String? macAddress;
  final bool pairingOpen;
  final String? pairingNonce;
  final int? expiresAtMs;

  const ServerInfoDto({
    required this.proto,
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.httpsPort,
    required this.certFp,
    required this.capabilities,
    this.macAddress,
    required this.pairingOpen,
    this.pairingNonce,
    this.expiresAtMs,
  });

  factory ServerInfoDto.fromJson(Map<String, dynamic> json) {
    final rawCaps = json['capabilities'];
    final caps = rawCaps is List
        ? rawCaps.whereType<String>().toList(growable: false)
        : const <String>[];

    return ServerInfoDto(
      proto: json['proto'] as String? ?? '',
      deviceId: json['deviceId'] as String? ?? '',
      deviceName: json['deviceName'] as String? ?? '',
      platform: json['platform'] as String? ?? 'unknown',
      httpsPort: json['httpsPort'] as int? ?? 0,
      certFp: (json['certFp'] as String? ?? '').toLowerCase(),
      capabilities: caps,
      macAddress: json['macAddress'] as String?,
      pairingOpen: json['pairingOpen'] as bool? ?? false,
      pairingNonce: json['pairingNonce'] as String?,
      expiresAtMs: json['expiresAtMs'] as int?,
    );
  }
}
