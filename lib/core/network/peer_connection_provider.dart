/// Pinned-TLS HTTPS connection details for a paired peer (data-layer only).
///
/// Redacts [authToken] in [toString] so credentials never leak into logs.
final class PeerHttpsEndpoint {
  final String deviceId;
  final String deviceName;
  final String host;
  final int port;
  final String certFingerprint;
  final String authToken;

  const PeerHttpsEndpoint({
    required this.deviceId,
    required this.deviceName,
    required this.host,
    required this.port,
    required this.certFingerprint,
    required this.authToken,
  });

  @override
  String toString() =>
      'PeerHttpsEndpoint(id: $deviceId, host: $host:$port, token: [REDACTED])';
}

/// Provides pinned HTTPS endpoint credentials to streaming data repositories
/// without exposing `authToken` inside domain entities or presentation layers.
abstract interface class PeerConnectionProvider {
  Future<PeerHttpsEndpoint?> resolveEndpoint(String peerDeviceId);
  Future<String> getLocalDeviceId();
}
