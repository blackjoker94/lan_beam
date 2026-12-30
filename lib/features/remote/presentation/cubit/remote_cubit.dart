import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../domain/entity/media_command.dart';
import '../../domain/entity/media_remote_state.dart';
import '../../domain/entity/power_timer_state.dart';
import '../../domain/repo/remote_repo.dart';
import 'remote_state.dart';

/// Orchestrates Phase 4 universal media playback, master volume, and
/// Sleep/Shutdown countdown controls across paired PCs.
class RemoteCubit extends Cubit<RemoteState> {
  final RemoteRepo _repo;

  StreamSubscription<Map<String, RemoteMediaSnapshot>>? _mediaSub;
  StreamSubscription<Map<String, PowerTimerSnapshot>>? _powerSub;

  RemoteCubit(this._repo) : super(const RemoteInitial());

  Future<void> initialize() async {
    emit(const RemoteLoading());
    _subscribe();

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(RemoteError(mapFailureToMessage(failure)));
      case ApiSuccess():
        emit(
          RemoteLoaded(
            mediaByDevice: _repo.currentMediaStates,
            powerByDevice: _repo.currentPowerTimers,
          ),
        );
    }
  }

  void _subscribe() {
    _mediaSub?.cancel();
    _mediaSub = _repo.mediaStatesStream.listen((map) {
      final current = state;
      if (isClosed || current is! RemoteLoaded) return;
      emit(current.copyWith(mediaByDevice: map));
    });

    _powerSub?.cancel();
    _powerSub = _repo.powerTimersStream.listen((map) {
      final current = state;
      if (isClosed || current is! RemoteLoaded) return;
      emit(current.copyWith(powerByDevice: map));
    });
  }

  void selectPowerMode(PowerMode mode) {
    final current = state;
    if (current is! RemoteLoaded) return;
    emit(current.copyWith(selectedPowerMode: mode));
  }

  void selectDurationMinutes(int minutes) {
    final current = state;
    if (current is! RemoteLoaded) return;
    if (minutes < 1 || minutes > 1440) {
      emit(
        current.copyWith(
          actionError: () => 'Enter a duration between 1 and 1440 minutes.',
        ),
      );
      return;
    }
    emit(
      current.copyWith(
        selectedDurationMinutes: minutes,
        actionError: () => null,
      ),
    );
  }

  Future<void> requestState(String targetDeviceId) async {
    if (targetDeviceId.trim().isEmpty) return;
    await _repo.requestRemoteState(targetDeviceId: targetDeviceId);
  }

  Future<void> sendMediaAction({
    required String targetDeviceId,
    required MediaAction action,
    int? volumePercent,
  }) async {
    final current = state;
    if (current is! RemoteLoaded) return;
    if (targetDeviceId.trim().isEmpty) {
      emit(current.copyWith(actionError: () => 'Select a PC to control.'));
      return;
    }

    final clamped = action == MediaAction.volumeSet
        ? (volumePercent ?? 0).clamp(0, 100)
        : null;
    final result = await _repo.sendMediaCommand(
      targetDeviceId: targetDeviceId,
      action: action,
      volumePercent: clamped,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! RemoteLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> schedulePower({
    required String targetDeviceId,
    required String targetDeviceName,
    PowerMode? modeOverride,
    int? minutesOverride,
  }) async {
    final current = state;
    if (current is! RemoteLoaded) return;
    if (targetDeviceId.trim().isEmpty) {
      emit(current.copyWith(actionError: () => 'Select a PC first.'));
      return;
    }

    final mode = modeOverride ?? current.selectedPowerMode;
    final minutes = minutesOverride ?? current.selectedDurationMinutes;
    if (minutes < 1 || minutes > 1440) {
      emit(
        current.copyWith(
          actionError: () => 'Timer must be between 1 and 1440 minutes.',
        ),
      );
      return;
    }

    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.schedulePowerTimer(
      targetDeviceId: targetDeviceId,
      mode: mode,
      durationSec: minutes * 60,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! RemoteLoaded) return;
    switch (result) {
      case ApiSuccess():
        final verb = mode == PowerMode.sleep ? 'Sleep' : 'Shutdown';
        emit(
          latest.copyWith(
            actionSuccessMessage: () =>
                '$verb scheduled on $targetDeviceName in ${minutes}m.',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> cancelPower({required String targetDeviceId}) async {
    final current = state;
    if (current is! RemoteLoaded) return;
    if (targetDeviceId.trim().isEmpty) return;

    final result = await _repo.cancelPowerTimer(targetDeviceId: targetDeviceId);
    if (isClosed) return;

    final latest = state;
    if (latest is! RemoteLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(actionSuccessMessage: () => 'Power timer cancelled.'),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  void clearActionMessages() {
    final current = state;
    if (current is! RemoteLoaded) return;
    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _mediaSub?.cancel();
    await _powerSub?.cancel();
    return super.close();
  }
}
