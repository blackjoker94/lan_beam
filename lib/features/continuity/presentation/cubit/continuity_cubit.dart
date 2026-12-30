import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../../../core/protocol/protocol_constants.dart';
import '../../domain/entity/continuity_models.dart';
import '../../domain/repo/continuity_repo.dart';
import 'continuity_state.dart';

/// Orchestrates Phase 7 Call Auto-Pause, OTP Mirror & Find My Phone locator.
class ContinuityCubit extends Cubit<ContinuityState> {
  final ContinuityRepo _repo;

  StreamSubscription<ContinuitySettings>? _settingsSub;
  StreamSubscription<ContinuityStatus>? _statusSub;
  StreamSubscription<List<MirroredNotification>>? _notificationsSub;

  ContinuityCubit(this._repo) : super(const ContinuityInitial());

  Future<void> initialize() async {
    emit(const ContinuityLoading());
    _subscribe();

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(ContinuityError(mapFailureToMessage(failure)));
      case ApiSuccess():
        emit(
          ContinuityLoaded(
            settings: _repo.currentSettings,
            status: _repo.currentStatus,
            notifications: _repo.currentNotifications,
          ),
        );
    }
  }

  void _subscribe() {
    _settingsSub?.cancel();
    _settingsSub = _repo.settingsStream.listen((settings) {
      final current = state;
      if (isClosed || current is! ContinuityLoaded) return;
      emit(current.copyWith(settings: settings));
    });

    _statusSub?.cancel();
    _statusSub = _repo.statusStream.listen((status) {
      final current = state;
      if (isClosed || current is! ContinuityLoaded) return;
      emit(current.copyWith(status: status));
    });

    _notificationsSub?.cancel();
    _notificationsSub = _repo.notificationsStream.listen((items) {
      final current = state;
      if (isClosed || current is! ContinuityLoaded) return;
      emit(current.copyWith(notifications: items));
    });
  }

  Future<void> toggleAutoPauseOnCall() async {
    final current = state;
    if (current is! ContinuityLoaded) return;
    await _saveSettings(
      current.settings.copyWith(
        autoPauseOnCall: !current.settings.autoPauseOnCall,
      ),
    );
  }

  Future<void> toggleAutoResumeAfterCall() async {
    final current = state;
    if (current is! ContinuityLoaded) return;
    await _saveSettings(
      current.settings.copyWith(
        autoResumeAfterCall: !current.settings.autoResumeAfterCall,
      ),
    );
  }

  Future<void> toggleAutoCopyOtp() async {
    final current = state;
    if (current is! ContinuityLoaded) return;
    await _saveSettings(
      current.settings.copyWith(autoCopyOtp: !current.settings.autoCopyOtp),
    );
  }

  Future<void> toggleMirrorNotifications() async {
    final current = state;
    if (current is! ContinuityLoaded) return;
    await _saveSettings(
      current.settings.copyWith(
        mirrorNotifications: !current.settings.mirrorNotifications,
      ),
    );
  }

  Future<void> _saveSettings(ContinuitySettings next) async {
    final result = await _repo.updateSettings(next);
    if (isClosed) return;
    final latest = state;
    if (latest is! ContinuityLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> ringPhone({
    required String targetDeviceId,
    required String targetDeviceName,
    int durationSec = ProtocolConstants.defaultLocatorRingDurationSec,
  }) async {
    final current = state;
    if (current is! ContinuityLoaded) return;
    final result = await _repo.ringPhone(
      targetDeviceId: targetDeviceId,
      durationSec: durationSec,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! ContinuityLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            actionError: () => null,
            actionSuccessMessage: () => 'Ringing $targetDeviceName…',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> stopPhoneRing({String? targetDeviceId}) async {
    await _repo.stopPhoneRing(targetDeviceId: targetDeviceId);
  }

  Future<void> copyOtp({
    required String rawOtp,
    required String formattedOtp,
  }) async {
    final result = await _repo.copyOtpToClipboard(rawOtp);
    if (isClosed) return;
    final latest = state;
    if (latest is! ContinuityLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            actionError: () => null,
            actionSuccessMessage: () => 'Copied OTP $formattedOtp.',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  void clearNotifications() {
    _repo.clearNotifications();
  }

  Future<void> refreshPermissions() async {
    await _repo.refreshPermissions();
  }

  Future<void> requestPhoneStatePermission() async {
    await _repo.requestPhoneStatePermission();
  }

  Future<void> openNotificationAccessSettings() async {
    await _repo.openNotificationAccessSettings();
  }

  void clearActionMessages() {
    final current = state;
    if (current is! ContinuityLoaded) return;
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
    await _notificationsSub?.cancel();
    return super.close();
  }
}
