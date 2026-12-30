import '../../../../core/error/api_result.dart';
import '../entity/hud_models.dart';

/// Domain contract for Phase 6 Wake-on-LAN, Audio Output Switcher, and
/// System / Battery HUD telemetry.
abstract interface class HudRepo {
  Stream<Map<String, HostTelemetrySnapshot>> get telemetryStream;
  Stream<Map<String, List<AudioOutputDevice>>> get audioOutputsStream;
  Stream<Map<String, PeerBatterySnapshot>> get peerBatteriesStream;

  Map<String, HostTelemetrySnapshot> get currentTelemetry;
  Map<String, List<AudioOutputDevice>> get currentAudioOutputs;
  Map<String, PeerBatterySnapshot> get currentPeerBatteries;

  Future<ApiResult<void>> initialize();
  Future<ApiResult<void>> refreshTarget(String targetDeviceId);
  Future<ApiResult<void>> switchAudioOutput({
    required String targetDeviceId,
    required String endpointId,
  });
  Future<ApiResult<int>> wakeDevice({
    required String macAddress,
    String? lastKnownHost,
  });
  Future<void> dispose();
}
