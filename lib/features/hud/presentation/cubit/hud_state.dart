import 'package:collection/collection.dart';

import '../../domain/entity/hud_models.dart';

/// Pure-Dart state union for Phase 6 Wake-on-LAN, Audio Switcher & System HUD.
sealed class HudState {
  const HudState();
}

final class HudInitial extends HudState {
  const HudInitial();
}

final class HudLoading extends HudState {
  const HudLoading();
}

final class HudLoaded extends HudState {
  final Map<String, HostTelemetrySnapshot> telemetryByDevice;
  final Map<String, List<AudioOutputDevice>> audioOutputsByDevice;
  final Map<String, PeerBatterySnapshot> batteriesByDevice;
  final String? busyAudioEndpointId;
  final String? wakingDeviceId;
  final String? actionError;
  final String? actionSuccessMessage;

  const HudLoaded({
    this.telemetryByDevice = const {},
    this.audioOutputsByDevice = const {},
    this.batteriesByDevice = const {},
    this.busyAudioEndpointId,
    this.wakingDeviceId,
    this.actionError,
    this.actionSuccessMessage,
  });

  static const DeepCollectionEquality _deepEq = DeepCollectionEquality();

  HostTelemetrySnapshot telemetryFor(String? deviceId) => deviceId == null
      ? const HostTelemetrySnapshot()
      : (telemetryByDevice[deviceId] ?? const HostTelemetrySnapshot());

  List<AudioOutputDevice> audioOutputsFor(String? deviceId) => deviceId == null
      ? const []
      : (audioOutputsByDevice[deviceId] ?? const []);

  PeerBatterySnapshot? batteryFor(String? deviceId) =>
      deviceId == null ? null : batteriesByDevice[deviceId];

  HudLoaded copyWith({
    Map<String, HostTelemetrySnapshot>? telemetryByDevice,
    Map<String, List<AudioOutputDevice>>? audioOutputsByDevice,
    Map<String, PeerBatterySnapshot>? batteriesByDevice,
    String? Function()? busyAudioEndpointId,
    String? Function()? wakingDeviceId,
    String? Function()? actionError,
    String? Function()? actionSuccessMessage,
  }) => HudLoaded(
    telemetryByDevice: telemetryByDevice ?? this.telemetryByDevice,
    audioOutputsByDevice: audioOutputsByDevice ?? this.audioOutputsByDevice,
    batteriesByDevice: batteriesByDevice ?? this.batteriesByDevice,
    busyAudioEndpointId: busyAudioEndpointId != null
        ? busyAudioEndpointId()
        : this.busyAudioEndpointId,
    wakingDeviceId: wakingDeviceId != null
        ? wakingDeviceId()
        : this.wakingDeviceId,
    actionError: actionError != null ? actionError() : this.actionError,
    actionSuccessMessage: actionSuccessMessage != null
        ? actionSuccessMessage()
        : this.actionSuccessMessage,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HudLoaded &&
          _deepEq.equals(other.telemetryByDevice, telemetryByDevice) &&
          _deepEq.equals(other.audioOutputsByDevice, audioOutputsByDevice) &&
          _deepEq.equals(other.batteriesByDevice, batteriesByDevice) &&
          other.busyAudioEndpointId == busyAudioEndpointId &&
          other.wakingDeviceId == wakingDeviceId &&
          other.actionError == actionError &&
          other.actionSuccessMessage == actionSuccessMessage;

  @override
  int get hashCode => Object.hash(
    _deepEq.hash(telemetryByDevice),
    _deepEq.hash(audioOutputsByDevice),
    _deepEq.hash(batteriesByDevice),
    busyAudioEndpointId,
    wakingDeviceId,
    actionError,
    actionSuccessMessage,
  );
}

final class HudError extends HudState {
  final String message;

  const HudError(this.message);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HudError && other.message == message;

  @override
  int get hashCode => message.hashCode;
}
