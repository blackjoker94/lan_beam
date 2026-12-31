import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/error/api_result.dart';
import '../../../../core/error/failure_message_mapper.dart';
import '../../../../core/platform/input_hotkey_router.dart';
import '../../domain/entity/trackpad_input_models.dart';
import '../../domain/repo/input_repo.dart';
import 'input_state.dart';

/// Orchestrates Phase 5 Couch Trackpad, Air-Scroll, Keyboard & Movie Hotkeys.
class InputCubit extends Cubit<InputState> {
  final InputRepo _repo;

  StreamSubscription<Map<String, InputChannelStatus>>? _statusSub;
  StreamSubscription<Map<String, List<CustomMacroTile>>>? _macrosSub;

  InputCubit(this._repo) : super(const InputInitial());

  Future<void> initialize() async {
    emit(const InputLoading());
    _subscribe();

    final result = await _repo.initialize();
    if (isClosed) return;

    switch (result) {
      case ApiFailure(:final failure):
        emit(InputError(mapFailureToMessage(failure)));
      case ApiSuccess():
        emit(
          InputLoaded(
            statusesByDevice: _repo.currentStatuses,
            macrosByPeer: _repo.currentMacros,
          ),
        );
    }
  }

  void _subscribe() {
    _statusSub?.cancel();
    _statusSub = _repo.statusesStream.listen((statuses) {
      final current = state;
      if (isClosed || current is! InputLoaded) return;
      emit(current.copyWith(statusesByDevice: statuses));
    });
    _macrosSub?.cancel();
    _macrosSub = _repo.macrosStream.listen((macros) {
      final current = state;
      if (isClosed || current is! InputLoaded) return;
      emit(current.copyWith(macrosByPeer: macros));
    });
  }

  Future<void> requestMacros(String targetDeviceId) async {
    if (targetDeviceId.trim().isEmpty) return;
    await _repo.requestMacros(targetDeviceId);
  }

  Future<void> triggerMacro({
    required String targetDeviceId,
    required String macroId,
  }) async {
    final current = state;
    if (current is! InputLoaded) return;
    if (targetDeviceId.trim().isEmpty || macroId.trim().isEmpty) return;

    emit(
      current.copyWith(
        triggeringMacroId: () => macroId,
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
    final result = await _repo.triggerMacro(
      targetDeviceId: targetDeviceId,
      macroId: macroId,
    );
    if (isClosed) return;
    final latest = state;
    if (latest is! InputLoaded) return;
    switch (result) {
      case ApiSuccess(:final data):
        emit(
          latest.copyWith(
            triggeringMacroId: () => null,
            actionSuccessMessage: () => data,
          ),
        );
      case ApiFailure(:final failure):
        emit(
          latest.copyWith(
            triggeringMacroId: () => null,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
    }
  }

  Future<void> prepareFastPath(String targetDeviceId) async {
    if (targetDeviceId.trim().isEmpty) return;
    await _repo.prepareFastPath(targetDeviceId);
  }

  void setSensitivity(double value) {
    final current = state;
    if (current is! InputLoaded) return;
    emit(current.copyWith(sensitivity: value.clamp(0.5, 3.5)));
  }

  Future<void> syncActiveTarget(String? activeDeviceId) async {
    final current = state;
    if (current is! InputLoaded) return;
    final lockedId = current.dragLockedDeviceId;
    if (!current.isDragLocked || lockedId == null || lockedId == activeDeviceId) {
      return;
    }
    emit(
      current.copyWith(
        isDragLocked: false,
        dragLockedDeviceId: () => null,
      ),
    );
    await _repo.sendPointerClick(
      targetDeviceId: lockedId,
      button: InputButton.left,
      kind: InputClickKind.up,
    );
  }

  Future<void> toggleDragLock(String targetDeviceId) async {
    final current = state;
    if (current is! InputLoaded || targetDeviceId.trim().isEmpty) return;

    final prevLockedId = current.dragLockedDeviceId;
    if (current.isDragLocked &&
        prevLockedId != null &&
        prevLockedId != targetDeviceId) {
      // Release left mouse-down on the previously locked PC first.
      await _repo.sendPointerClick(
        targetDeviceId: prevLockedId,
        button: InputButton.left,
        kind: InputClickKind.up,
      );
      if (isClosed) return;
      final refreshed = state;
      if (refreshed is! InputLoaded) return;
      emit(
        refreshed.copyWith(
          isDragLocked: true,
          dragLockedDeviceId: () => targetDeviceId,
        ),
      );
      final lockResult = await _repo.sendPointerClick(
        targetDeviceId: targetDeviceId,
        button: InputButton.left,
        kind: InputClickKind.down,
      );
      if (isClosed) return;
      final latest = state;
      if (latest is! InputLoaded) return;
      if (lockResult case ApiFailure(:final failure)) {
        emit(
          latest.copyWith(
            isDragLocked: false,
            dragLockedDeviceId: () => null,
            actionError: () => mapFailureToMessage(failure),
          ),
        );
      }
      return;
    }

    final nextLocked = !current.isDragLocked;
    final effectiveTarget = nextLocked
        ? targetDeviceId
        : (prevLockedId ?? targetDeviceId);
    emit(
      current.copyWith(
        isDragLocked: nextLocked,
        dragLockedDeviceId: () => nextLocked ? targetDeviceId : null,
      ),
    );

    final result = await _repo.sendPointerClick(
      targetDeviceId: effectiveTarget,
      button: InputButton.left,
      kind: nextLocked ? InputClickKind.down : InputClickKind.up,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! InputLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(
        latest.copyWith(
          isDragLocked: !nextLocked,
          dragLockedDeviceId: () => !nextLocked ? effectiveTarget : null,
          actionError: () => mapFailureToMessage(failure),
        ),
      );
    }
  }

  Future<void> movePointer({
    required String targetDeviceId,
    required double dx,
    required double dy,
  }) async {
    final current = state;
    if (current is! InputLoaded || targetDeviceId.trim().isEmpty) return;

    final scaled = InputHotkeyRouter.scalePointerDelta(
      dx: dx,
      dy: dy,
      sensitivity: current.sensitivity,
    );
    if (scaled.dx == 0 && scaled.dy == 0) return;

    await _repo.sendPointerMove(
      targetDeviceId: targetDeviceId,
      dx: scaled.dx,
      dy: scaled.dy,
    );
  }

  Future<void> click({
    required String targetDeviceId,
    required InputButton button,
    InputClickKind kind = InputClickKind.click,
  }) async {
    final current = state;
    if (current is! InputLoaded) return;
    if (targetDeviceId.trim().isEmpty) {
      emit(current.copyWith(actionError: () => 'Select a PC to control.'));
      return;
    }

    final result = await _repo.sendPointerClick(
      targetDeviceId: targetDeviceId,
      button: button,
      kind: kind,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! InputLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    } else if (button == InputButton.left &&
        kind == InputClickKind.click &&
        latest.isDragLocked) {
      emit(
        latest.copyWith(
          isDragLocked: false,
          dragLockedDeviceId: () => null,
        ),
      );
    }
  }

  Future<void> scroll({
    required String targetDeviceId,
    required int dx,
    required int dy,
  }) async {
    final current = state;
    if (current is! InputLoaded || targetDeviceId.trim().isEmpty) return;
    if (dx == 0 && dy == 0) return;

    await _repo.sendScroll(
      targetDeviceId: targetDeviceId,
      dx: dx,
      dy: dy,
    );
  }

  Future<bool> sendText({
    required String targetDeviceId,
    required String text,
  }) async {
    final current = state;
    if (current is! InputLoaded) return false;
    if (targetDeviceId.trim().isEmpty) {
      emit(current.copyWith(actionError: () => 'Select a PC to control.'));
      return false;
    }

    final result = await _repo.sendText(
      targetDeviceId: targetDeviceId,
      text: text,
    );
    if (isClosed) return false;

    final latest = state;
    if (latest is! InputLoaded) return false;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            actionError: () => null,
            actionSuccessMessage: () => 'Sent text to PC.',
          ),
        );
        return true;
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
        return false;
    }
  }

  Future<void> pressSpecialKey({
    required String targetDeviceId,
    required InputSpecialKey key,
  }) async {
    final current = state;
    if (current is! InputLoaded) return;
    if (targetDeviceId.trim().isEmpty) {
      emit(current.copyWith(actionError: () => 'Select a PC to control.'));
      return;
    }

    final result = await _repo.sendSpecialKey(
      targetDeviceId: targetDeviceId,
      key: key,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! InputLoaded) return;
    if (result case ApiFailure(:final failure)) {
      emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  Future<void> triggerHotkey({
    required String targetDeviceId,
    required InputMovieHotkey hotkey,
  }) async {
    final current = state;
    if (current is! InputLoaded) return;
    if (targetDeviceId.trim().isEmpty) {
      emit(current.copyWith(actionError: () => 'Select a PC to control.'));
      return;
    }

    final result = await _repo.sendMovieHotkey(
      targetDeviceId: targetDeviceId,
      hotkey: hotkey,
    );
    if (isClosed) return;

    final latest = state;
    if (latest is! InputLoaded) return;
    switch (result) {
      case ApiSuccess():
        emit(
          latest.copyWith(
            actionError: () => null,
            actionSuccessMessage: () => 'Triggered ${hotkey.label}.',
          ),
        );
      case ApiFailure(:final failure):
        emit(latest.copyWith(actionError: () => mapFailureToMessage(failure)));
    }
  }

  void clearActionMessages() {
    final current = state;
    if (current is! InputLoaded) return;
    emit(
      current.copyWith(
        actionError: () => null,
        actionSuccessMessage: () => null,
      ),
    );
  }

  @override
  Future<void> close() async {
    await _statusSub?.cancel();
    await _macrosSub?.cancel();
    return super.close();
  }
}
