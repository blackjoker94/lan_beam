import '../../../../core/error/api_result.dart';
import '../entity/background_bridge_models.dart';

/// Pure-Dart repository contract for Android Always-On Background Bridge,
/// lock-screen `MediaSession`, hardware volume rocker, Quick Settings tiles,
/// and tactile Wake PC Screen control.
abstract interface class BackgroundBridgeRepo {
  Stream<BackgroundBridgeSettings> get settingsStream;
  Stream<BackgroundBridgeStatus> get statusStream;

  BackgroundBridgeSettings get currentSettings;
  BackgroundBridgeStatus get currentStatus;

  Future<ApiResult<void>> initialize();
  Future<ApiResult<void>> updateSettings(BackgroundBridgeSettings settings);
  Future<ApiResult<bool>> requestNotificationPermission();
  Future<ApiResult<void>> openBatteryOptimizationSettings();
  Future<ApiResult<void>> wakePcScreenWithVibrate(String targetDeviceId);
  Future<ApiResult<bool>> moveToBackground();
  Future<void> dispose();
}
