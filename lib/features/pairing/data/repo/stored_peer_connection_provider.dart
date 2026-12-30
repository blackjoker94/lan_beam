import '../../../../core/network/peer_connection_provider.dart';
import '../../../../core/security/certificate_service.dart';
import '../datasource/trusted_device_local_datasource.dart';

/// Resolves paired peers' pinned-TLS HTTPS endpoint credentials from secure
/// storage for streaming file uploads and downloads.
final class StoredPeerConnectionProvider implements PeerConnectionProvider {
  final TrustedDeviceLocalDataSource _localDataSource;
  final CertificateService _certificateService;

  const StoredPeerConnectionProvider(
    this._localDataSource,
    this._certificateService,
  );

  @override
  Future<PeerHttpsEndpoint?> resolveEndpoint(String peerDeviceId) async {
    final stored = await _localDataSource.getById(peerDeviceId);
    if (stored == null) return null;
    return PeerHttpsEndpoint(
      deviceId: stored.deviceId,
      deviceName: stored.deviceName,
      host: stored.lastKnownHost,
      port: stored.lastKnownPort,
      certFingerprint: stored.certFingerprint,
      authToken: stored.authToken,
    );
  }

  @override
  Future<String> getLocalDeviceId() async {
    final identity = await _certificateService.getOrCreateIdentity();
    return identity.deviceId;
  }
}
