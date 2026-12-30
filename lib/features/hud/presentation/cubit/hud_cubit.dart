import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../domain/entity/hud_models.dart';
import '../../domain/repo/hud_repo.dart';
import 'hud_state.dart';

/// Orchestrates Phase 6 Wake-on-LAN, Audio Output Switcher, and System HUD.
class HudCubit extends Cubit<HudState> {
  final HudRepo _repo;

  StreamSubscription<Map<String, HostTelemetrySnapshot>>? _telemetrySub;
  StreamSubscription<Map<String, List<AudioOutputDevice>>>? _audioSub;
  StreamSubscription<Map<String, PeerBatterySnapshot>>? _batterySub;

  HudCubit(this._repo) : super(const HudInitial());

  Future<void> initialize() async {
    emit(const HudLoading());
    _subscribe();

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(HudError(mapFailureToMessage(failure)));
      case ApiSuccess():
        emit(
          HudLoaded(
            telemetryByDevice: _repo.currentTelemetry,
            audioOutputsByDevice: _repo.currentAudioOutputs,
            batteriesByDevice: _repo.currentPeerBatteries,
          ),
        );
    }
  }

  void _subscribe() {
    _telemetrySub?.cancel();
    _telemetrySub = _repo.telemetryStream.listen((map) {
      final current = state;
      if (isClosed || current is! HudLoaded) return;
      emit(current.copyWith(telemetryByDevice: map));
    });

    _audioSub?.cancel();
    _audioSub = _repo.audioOutputsStream.listen((map) {
      final current = state;
      if (isClosed || current is! HudLoaded) return;
      emit(current.copyWith(audioOutputsByDevice: map));
    });

    _batterySub?.cancel();
    _batterySub = _repo.peerBatteriesStream.listen((map) {
      final current = state;
      if (isClosed || current is! HudLoaded) return;
      emit(current.copyWith(batteriesByDevice: map));
    });
  }

  Future<void> refreshTarget(String targetDeviceId) async {
    if (targetDeviceId.trim().isEmpty) return;
    final result = await _repo.refreshTarget(targetDeviceId);
    if (isClosed) return;
    final latest = state;
    if (latest is! HudLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> switchAudioOutput({
    required String targetDeviceId,
    required String endpointId,
    required String endpointName,
  }) async {
    final current = state;
    if (current is! HudLoaded) return;
    emit(
      current.copyWith(
        busyAudioEndpointId: () => endpointId,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.switchAudioOutput(
      targetDeviceId: targetDeviceId,
      endpointId: endpointId,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! HudLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            busyAudioEndpointId: () => null,
            actionSuccessMessage: () => 'Switched audio to $endpointName.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            busyAudioEndpointId: () => null,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> wakeDevice({
    required String deviceId,
    required String deviceName,
    required String macAddress,
    String? lastKnownHost,
  }) async {
    final current = state;
    if (current is! HudLoaded) return;
    emit(
      current.copyWith(
        wakingDeviceId: () => deviceId,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );

    final result = await _repo.wakeDevice(
      macAddress: macAddress,
      lastKnownHost: lastKnownHost,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! HudLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            wakingDeviceId: () => null,
            actionSuccessMessage: () =>
                'Wake-on-LAN magic packet sent to $deviceName.',
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            wakingDeviceId: () => null,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  void clearActionMessages() {
    final current = state;
    if (current is! HudLoaded) return;
    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _telemetrySub?.cancel();
    await _audioSub?.cancel();
    await _batterySub?.cancel();
    return super.close();
  }
}
