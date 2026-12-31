import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../domain/entity/background_bridge_models.dart';
import '../../domain/repo/background_bridge_repo.dart';
import 'background_bridge_state.dart';

/// Orchestrates the Android Always-On Background Bridge, lock-screen controls,
/// hardware volume rocker mapping, and tactile Wake PC Screen action.
class BackgroundBridgeCubit extends Cubit<BackgroundBridgeState> {
  final BackgroundBridgeRepo _repo;

  StreamSubscription<BackgroundBridgeSettings>? _settingsSub;
  StreamSubscription<BackgroundBridgeStatus>? _statusSub;

  BackgroundBridgeCubit(this._repo) : super(const BackgroundBridgeInitial());

  Future<void> initialize() async {
    emit(const BackgroundBridgeLoading());
    _subscribe();

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(BackgroundBridgeError(mapFailureToMessage(failure)));
      case ApiSuccess():
        emit(
          BackgroundBridgeLoaded(
            settings: _repo.currentSettings,
            status: _repo.currentStatus,
          ),
        );
    }
  }

  void _subscribe() {
    _settingsSub?.cancel();
    _settingsSub = _repo.settingsStream.listen((settings) {
      final current = state;
      if (isClosed || current is! BackgroundBridgeLoaded) return;
      emit(current.copyWith(settings: settings));
    });

    _statusSub?.cancel();
    _statusSub = _repo.statusStream.listen((status) {
      final current = state;
      if (isClosed || current is! BackgroundBridgeLoaded) return;
      emit(current.copyWith(status: status));
    });
  }

  Future<void> toggleKeepAlive() async {
    final current = state;
    if (current is! BackgroundBridgeLoaded) return;
    final next = current.settings.copyWith(
      keepAliveEnabled: !current.settings.keepAliveEnabled,
    );
    await _saveSettings(next);
  }

  Future<void> toggleLockScreenRemote() async {
    final current = state;
    if (current is! BackgroundBridgeLoaded) return;
    final next = current.settings.copyWith(
      lockScreenRemoteEnabled: !current.settings.lockScreenRemoteEnabled,
    );
    await _saveSettings(next);
  }

  Future<void> toggleVolumeRocker() async {
    final current = state;
    if (current is! BackgroundBridgeLoaded) return;
    final next = current.settings.copyWith(
      volumeRockerControlsPc: !current.settings.volumeRockerControlsPc,
    );
    await _saveSettings(next);
  }

  Future<void> _saveSettings(BackgroundBridgeSettings next) async {
    final result = await _repo.updateSettings(next);
    if (isClosed) return;
    final latest = state;
    if (latest is! BackgroundBridgeLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> requestNotificationPermission() async {
    final current = state;
    if (current is! BackgroundBridgeLoaded) return;
    final result = await _repo.requestNotificationPermission();
    if (isClosed) return;
    final latest = state;
    if (latest is! BackgroundBridgeLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            actionError: () => null,
            actionSuccessMessage: () => data
                ? 'Notification permission granted.'
                : 'Notifications disabled in Android settings.',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> openBatteryOptimizationSettings() async {
    final result = await _repo.openBatteryOptimizationSettings();
    if (isClosed) return;
    final latest = state;
    if (latest is! BackgroundBridgeLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> wakePcScreenWithVibrate(String targetDeviceId) async {
    final result = await _repo.wakePcScreenWithVibrate(targetDeviceId);
    if (isClosed) return;
    final latest = state;
    if (latest is! BackgroundBridgeLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            actionError: () => null,
            actionSuccessMessage: () => 'Sent wake pulse to PC display.',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> moveToBackground() async {
    await _repo.moveToBackground();
  }

  void clearActionMessages() {
    final current = state;
    if (current is! BackgroundBridgeLoaded) return;
    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _settingsSub?.cancel();
    await _statusSub?.cancel();
    return super.close();
  }
}
