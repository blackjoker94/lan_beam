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
  final Map<String, List<CustomMacroTile>> macrosByPeer;
  final String? triggeringMacroId;
  final double sensitivity;
  final bool isDragLocked;
  final String? dragLockedDeviceId;
  final String? actionError;
  final String? actionSuccessMessage;

  const InputLoaded({
    this.statusesByDevice = const {},
    this.macrosByPeer = const {},
    this.triggeringMacroId,
    this.sensitivity = 1.6,
    this.isDragLocked = false,
    this.dragLockedDeviceId,
    this.actionError,
    this.actionSuccessMessage,
  });

  static const MapEquality<String, InputChannelStatus> _statusEq =
      MapEquality<String, InputChannelStatus>();
  static const MapEquality<String, List<CustomMacroTile>> _macrosEq =
      MapEquality<String, List<CustomMacroTile>>(
        values: ListEquality<CustomMacroTile>(),
      );

  InputChannelStatus statusFor(String? deviceId) => deviceId == null
      ? const InputChannelStatus()
      : (statusesByDevice[deviceId] ?? const InputChannelStatus());

  List<CustomMacroTile> macrosFor(String? deviceId) =>
      deviceId == null ? const [] : (macrosByPeer[deviceId] ?? const []);

  InputLoaded copyWith({
    Map<String, InputChannelStatus>? statusesByDevice,
    Map<String, List<CustomMacroTile>>? macrosByPeer,
    String? Function()? triggeringMacroId,
    double? sensitivity,
    bool? isDragLocked,
    String? Function()? dragLockedDeviceId,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => InputLoaded(
    statusesByDevice: statusesByDevice ?? this.statusesByDevice,
    macrosByPeer: macrosByPeer ?? this.macrosByPeer,
    triggeringMacroId: triggeringMacroId != null
        ? triggeringMacroId()
        : this.triggeringMacroId,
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
          _macrosEq.equals(other.macrosByPeer, macrosByPeer) &&
          other.triggeringMacroId == triggeringMacroId &&
          other.sensitivity == sensitivity &&
          other.isDragLocked == isDragLocked &&
          other.dragLockedDeviceId == dragLockedDeviceId &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    _statusEq.hash(statusesByDevice),
    _macrosEq.hash(macrosByPeer),
    triggeringMacroId,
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
