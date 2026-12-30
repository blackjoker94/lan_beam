import '../../../../core/error/api_result.dart';
import '../entity/media_command.dart';
import '../entity/media_remote_state.dart';
import '../entity/power_timer_state.dart';

/// Pure-Dart repository contract for universal PC media & power remote control.
abstract interface class RemoteRepo {
  Stream<Map<String, RemoteMediaSnapshot>> get mediaStatesStream;
  Stream<Map<String, PowerTimerSnapshot>> get powerTimersStream;

  Map<String, RemoteMediaSnapshot> get currentMediaStates;
  Map<String, PowerTimerSnapshot> get currentPowerTimers;

  Future<ApiResult<void>> initialize();
  Future<ApiResult<void>> requestRemoteState({required String targetDeviceId});

  Future<ApiResult<void>> sendMediaCommand({
    required String targetDeviceId,
    required MediaAction action,
    int? volumePercent,
  });

  Future<ApiResult<void>> schedulePowerTimer({
    required String targetDeviceId,
    required PowerMode mode,
    required int durationSec,
  });

  Future<ApiResult<void>> cancelPowerTimer({required String targetDeviceId});

  Future<void> dispose();
}
