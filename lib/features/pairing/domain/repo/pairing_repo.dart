import '../../../../core/error/api_result.dart';
import '../entity/discovered_peer.dart';
import '../entity/local_device_info.dart';
import '../entity/pairing_session.dart';
import '../entity/peer_session_status.dart';
import '../entity/trusted_device.dart';

/// Pure-Dart repository contract for discovery, pairing, and multi-PC pool state.
abstract interface class PairingRepo {
  Stream<List<DiscoveredPeer>> get discoveredPeersStream;
  Stream<PairingSession?> get activePairingSessionStream;
  Stream<List<PeerSessionState>> get peerSessionsStream;
  Stream<String?> get activeTargetDeviceIdStream;

  Future<ApiResult<LocalDeviceInfo>> initialize();
  Future<ApiResult<void>> refreshDiscovery();
  Future<ApiResult<PairingSession>> openPairingSession();
  Future<ApiResult<void>> closePairingSession();

  Future<ApiResult<TrustedDevice>> pairWithQrUri(String qrUri);
  Future<ApiResult<TrustedDevice>> pairManually({
    required String host,
    required int port,
    required String pin,
  });

  Future<ApiResult<void>> selectActiveTarget(String deviceId);
  Future<ApiResult<void>> reconnectDevice(String deviceId);
  Future<ApiResult<void>> reconnectAll();
  Future<ApiResult<void>> unpairDevice(String deviceId);

  Future<ApiResult<List<PeerSessionState>>> getPeerSessions();
  Future<void> dispose();
}
