import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../domain/entity/peer_session_status.dart';
import '../../domain/repo/pairing_repo.dart';
import 'session_pool_state.dart';

/// Tracks all paired peers concurrently, handles 1-tap active target switching,
/// manual reconnect, and device unpairing/revocation.
class SessionPoolCubit extends Cubit<SessionPoolState> {
  final PairingRepo _repo;
  StreamSubscription<List<PeerSessionState>>? _sessionsSub;
  StreamSubscription<String?>? _activeTargetSub;

  SessionPoolCubit(this._repo) : super(const SessionPoolInitial());

  Future<void> startWatching() async {
    emit(const SessionPoolLoading());

    final result = await _repo.getPeerSessions();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(SessionPoolError(mapFailureToMessage(failure)));
      case ApiSuccess(:final data):
        _subscribe();
        final activeId = data
            .where((s) => s.isActiveTarget)
            .map((s) => s.device.deviceId)
            .firstOrNull;
        emit(
          SessionPoolLoaded(
            sessions: data,
            activeTargetDeviceId:
                activeId ?? (data.isEmpty ? null : data.first.device.deviceId),
          ),
        );
    }
  }

  void _subscribe() {
    _sessionsSub?.cancel();
    _sessionsSub = _repo.peerSessionsStream.listen((sessions) {
      final current = state;
      if (isClosed || current is! SessionPoolLoaded) return;
      final activeFromList = sessions
          .where((s) => s.isActiveTarget)
          .map((s) => s.device.deviceId)
          .firstOrNull;
      emit(
        current.copyWith(
          sessions: sessions,
          activeTargetDeviceId: () =>
              activeFromList ??
              (sessions.isEmpty ? null : sessions.first.device.deviceId),
        ),
      );
    });

    _activeTargetSub?.cancel();
    _activeTargetSub = _repo.activeTargetDeviceIdStream.listen((targetId) {
      final current = state;
      if (isClosed || current is! SessionPoolLoaded) return;
      emit(current.copyWith(activeTargetDeviceId: () => targetId));
    });
  }

  Future<void> selectActiveTarget(String deviceId) async {
    final current = state;
    if (current is! SessionPoolLoaded) return;

    emit(current.copyWith(actionError: () => null));
    final result = await _repo.selectActiveTarget(deviceId);
    if (isClosed) return;

    final latest = state;
    if (latest is! SessionPoolLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(latest.copyWith(activeTargetDeviceId: () => deviceId));
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> reconnectDevice(String deviceId) async {
    final current = state;
    if (current is! SessionPoolLoaded) return;

    emit(current.copyWith(busyDeviceId: () => deviceId, actionError: () => null));
    final result = await _repo.reconnectDevice(deviceId);
    if (isClosed) return;

    final latest = state;
    if (latest is! SessionPoolLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(latest.copyWith(busyDeviceId: () => null));
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            busyDeviceId: () => null,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> reconnectAll() async {
    final current = state;
    if (current is! SessionPoolLoaded) return;

    emit(current.copyWith(actionError: () => null));
    final result = await _repo.reconnectAll();
    if (isClosed) return;

    final latest = state;
    if (latest is! SessionPoolLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> unpairDevice(String deviceId) async {
    final current = state;
    if (current is! SessionPoolLoaded) return;

    emit(current.copyWith(busyDeviceId: () => deviceId, actionError: () => null));
    final result = await _repo.unpairDevice(deviceId);
    if (isClosed) return;

    final latest = state;
    if (latest is! SessionPoolLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(latest.copyWith(busyDeviceId: () => null));
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            busyDeviceId: () => null,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  void clearActionError() {
    final current = state;
    if (current is! SessionPoolLoaded) return;
    emit(current.copyWith(actionError: () => null));
  }

  @override
  Future<void> close() async {
    await _sessionsSub?.cancel();
    await _activeTargetSub?.cancel();
    return super.close();
  }
}
