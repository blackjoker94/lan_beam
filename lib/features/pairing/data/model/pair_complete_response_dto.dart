/// DTO returned by `POST /api/v1/pair/complete`.
final class PairCompleteResponseDto {
  final String serverDeviceId;
  final String serverDeviceName;
  final String serverPlatform;
  final String serverCertFp;
  final List<String> serverCapabilities;
  final String? serverMacAddress;
  final String authToken;

  const PairCompleteResponseDto({
    required this.serverDeviceId,
    required this.serverDeviceName,
    required this.serverPlatform,
    required this.serverCertFp,
    required this.serverCapabilities,
    this.serverMacAddress,
    required this.authToken,
  });

  factory PairCompleteResponseDto.fromJson(Map<String, dynamic> json) {
    final rawCaps = json['serverCapabilities'];
    final caps = rawCaps is List
        ? rawCaps.whereType<String>().toList(growable: false)
        : const <String>[];

    return PairCompleteResponseDto(
      serverDeviceId: json['serverDeviceId'] as String? ?? '',
      serverDeviceName: json['serverDeviceName'] as String? ?? '',
      serverPlatform: json['serverPlatform'] as String? ?? 'windows',
      serverCertFp: (json['serverCertFp'] as String? ?? '').toLowerCase(),
      serverCapabilities: caps,
      serverMacAddress: json['serverMacAddress'] as String?,
      authToken: json['authToken'] as String? ?? '',
    );
  }

  @override
  String toString() =>
      'PairCompleteResponseDto(id: $serverDeviceId, name: $serverDeviceName, token: [REDACTED])';
}
