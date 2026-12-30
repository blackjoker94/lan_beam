import 'package:collection/collection.dart';

import '../../domain/entity/trackpad_input_models.dart';

/// Pure-Dart state union for Phase 5 Couch Trackpad, Air-Scroll & Keyboard.
sealed class InputState {
  const InputState();
}

final class InputInitial extends InputState {
  const InputInitial();
}

final class InputLoading extends InputState {
  const InputLoading();
}

final class InputLoaded extends InputState {
  final Map<String, InputChannelStatus> statusesByDevice;
  final double sensitivity;
  final bool isDragLocked;
  final String? dragLockedDeviceId;
  final String? actionError;
  final String? actionSuccessMessage;

  const InputLoaded({
    this.statusesByDevice = const {},
    this.sensitivity = 1.6,
    this.isDragLocked = false,
    this.dragLockedDeviceId,
    this.actionError,
    this.actionSuccessMessage,
  });

  static const MapEquality<String, InputChannelStatus> _statusEq =
      MapEquality<String, InputChannelStatus>();

  InputChannelStatus statusFor(String? deviceId) => deviceId == null
      ? const InputChannelStatus()
      : (statusesByDevice[deviceId] ?? const InputChannelStatus());

  InputLoaded copyWith({
    Map<String, InputChannelStatus>? statusesByDevice,
    double? sensitivity,
    bool? isDragLocked,
    String? Function()? dragLockedDeviceId,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => InputLoaded(
    statusesByDevice: statusesByDevice ?? this.statusesByDevice,
    sensitivity: sensitivity ?? this.sensitivity,
    isDragLocked: isDragLocked ?? this.isDragLocked,
    dragLockedDeviceId: dragLockedDeviceId != null
        ? dragLockedDeviceId()
        : this.dragLockedDeviceId,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InputLoaded &&
          _statusEq.equals(other.statusesByDevice, statusesByDevice) &&
          other.sensitivity == sensitivity &&
          other.isDragLocked == isDragLocked &&
          other.dragLockedDeviceId == dragLockedDeviceId &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    _statusEq.hash(statusesByDevice),
    sensitivity,
    isDragLocked,
    dragLockedDeviceId,
    actionError,
    actionSuccessMessage,
  );
}

final class InputError extends InputState {
  final String message;

  const InputError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InputError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
