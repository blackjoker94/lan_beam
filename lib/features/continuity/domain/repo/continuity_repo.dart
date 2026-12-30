import '../../../../core/error/api_result.dart';
import '../entity/continuity_models.dart';

/// Domain contract for Phase 7 Call Auto-Pause, OTP Mirror & Find My Phone.
abstract interface class ContinuityRepo {
  Stream<ContinuitySettings> get settingsStream;
  Stream<ContinuityStatus> get statusStream;
  Stream<List<MirroredNotification>> get notificationsStream;

  ContinuitySettings get currentSettings;
  ContinuityStatus get currentStatus;
  List<MirroredNotification> get currentNotifications;

  Future<ApiResult<void>> initialize();
  Future<ApiResult<void>> updateSettings(ContinuitySettings settings);
  Future<ApiResult<void>> ringPhone({
    required String targetDeviceId,
    int durationSec,
  });
  Future<ApiResult<void>> stopPhoneRing({String? targetDeviceId});
  Future<ApiResult<void>> copyOtpToClipboard(String otpCode);
  void clearNotifications();
  Future<ApiResult<void>> refreshPermissions();
  Future<ApiResult<void>> requestPhoneStatePermission();
  Future<ApiResult<void>> openNotificationAccessSettings();
  Future<void> dispose();
}
