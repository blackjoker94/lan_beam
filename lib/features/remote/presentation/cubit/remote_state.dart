import 'package:collection/collection.dart';

import '../../domain/entity/media_remote_state.dart';
import '../../domain/entity/power_timer_state.dart';

/// Pure-Dart state union for universal PC media & Sleep/Shutdown remote control.
sealed class RemoteState {
  const RemoteState();
}

final class RemoteInitial extends RemoteState {
  const RemoteInitial();
}

final class RemoteLoading extends RemoteState {
  const RemoteLoading();
}

final class RemoteLoaded extends RemoteState {
  final Map<String, RemoteMediaSnapshot> mediaByDevice;
  final Map<String, PowerTimerSnapshot> powerByDevice;
  final PowerMode selectedPowerMode;
  final int selectedDurationMinutes;
  final String? actionError;
  final String? actionSuccessMessage;

  const RemoteLoaded({
    this.mediaByDevice = const {},
    this.powerByDevice = const {},
    this.selectedPowerMode = PowerMode.sleep,
    this.selectedDurationMinutes = 30,
    this.actionError,
    this.actionSuccessMessage,
  });

  static const MapEquality<String, RemoteMediaSnapshot> _mediaEq =
      MapEquality<String, RemoteMediaSnapshot>();
  static const MapEquality<String, PowerTimerSnapshot> _powerEq =
      MapEquality<String, PowerTimerSnapshot>();

  RemoteMediaSnapshot mediaFor(String? deviceId) => deviceId == null
      ? const RemoteMediaSnapshot()
      : (mediaByDevice[deviceId] ?? const RemoteMediaSnapshot());

  PowerTimerSnapshot powerFor(String? deviceId) => deviceId == null
      ? const PowerTimerSnapshot.inactive()
      : (powerByDevice[deviceId] ?? const PowerTimerSnapshot.inactive());

  RemoteLoaded copyWith({
    Map<String, RemoteMediaSnapshot>? mediaByDevice,
    Map<String, PowerTimerSnapshot>? powerByDevice,
    PowerMode? selectedPowerMode,
    int? selectedDurationMinutes,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => RemoteLoaded(
    mediaByDevice: mediaByDevice ?? this.mediaByDevice,
    powerByDevice: powerByDevice ?? this.powerByDevice,
    selectedPowerMode: selectedPowerMode ?? this.selectedPowerMode,
    selectedDurationMinutes:
        selectedDurationMinutes ?? this.selectedDurationMinutes,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteLoaded &&
          _mediaEq.equals(other.mediaByDevice, mediaByDevice) &&
          _powerEq.equals(other.powerByDevice, powerByDevice) &&
          other.selectedPowerMode == selectedPowerMode &&
          other.selectedDurationMinutes == selectedDurationMinutes &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    _mediaEq.hash(mediaByDevice),
    _powerEq.hash(powerByDevice),
    selectedPowerMode,
    selectedDurationMinutes,
    actionError,
    actionSuccessMessage,
  );
}

final class RemoteError extends RemoteState {
  final String message;

  const RemoteError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RemoteError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
