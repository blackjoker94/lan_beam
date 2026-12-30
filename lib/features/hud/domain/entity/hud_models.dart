import '../../../../core/platform/audio_endpoint_classifier.dart';
import '../../../../core/protocol/protocol_constants.dart';

/// Pure-Dart PC system telemetry snapshot (CPU, RAM, disk free, uptime).
final class HostTelemetrySnapshot {
  final int cpuPercent;
  final int ramUsedMb;
  final int ramTotalMb;
  final int diskFreeGb;
  final int diskTotalGb;
  final int uptimeSec;
  final String hostLabel;

  const HostTelemetrySnapshot({
    this.cpuPercent = 0,
    this.ramUsedMb = 0,
    this.ramTotalMb = 0,
    this.diskFreeGb = 0,
    this.diskTotalGb = 0,
    this.uptimeSec = 0,
    this.hostLabel = '',
  });

  double get ramUsedFraction =>
      ramTotalMb <= 0 ? 0 : (ramUsedMb / ramTotalMb).clamp(0.0, 1.0);

  double get diskFreeFraction =>
      diskTotalGb <= 0 ? 0 : (diskFreeGb / diskTotalGb).clamp(0.0, 1.0);

  String get formattedRamUsedGb => '${(ramUsedMb / 1024).toStringAsFixed(1)}G';

  String get formattedRamTotalGb => '${(ramTotalMb / 1024).round()} GB';

  String get formattedUptime {
    final total = uptimeSec < 0 ? 0 : uptimeSec;
    final hours = (total ~/ 3600).toString().padLeft(2, '0');
    final minutes = ((total % 3600) ~/ 60).toString().padLeft(2, '0');
    final seconds = (total % 60).toString().padLeft(2, '0');
    return '$hours:$minutes:$seconds';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HostTelemetrySnapshot &&
          other.cpuPercent == cpuPercent &&
          other.ramUsedMb == ramUsedMb &&
          other.ramTotalMb == ramTotalMb &&
          other.diskFreeGb == diskFreeGb &&
          other.diskTotalGb == diskTotalGb &&
          other.uptimeSec == uptimeSec &&
          other.hostLabel == hostLabel;

  @override
  int get hashCode => Object.hash(
    cpuPercent,
    ramUsedMb,
    ramTotalMb,
    diskFreeGb,
    diskTotalGb,
    uptimeSec,
    hostLabel,
  );
}

/// Pure-Dart linked peer battery telemetry snapshot.
final class PeerBatterySnapshot {
  final int percent;
  final bool isCharging;
  final String deviceName;

  const PeerBatterySnapshot({
    required this.percent,
    required this.isCharging,
    required this.deviceName,
  });

  bool get isLowBattery =>
      !isCharging && percent <= ProtocolConstants.lowBatteryAlertThreshold;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PeerBatterySnapshot &&
          other.percent == percent &&
          other.isCharging == isCharging &&
          other.deviceName == deviceName;

  @override
  int get hashCode => Object.hash(percent, isCharging, deviceName);
}

/// Pure-Dart audio output endpoint model exposed to UI.
final class AudioOutputDevice {
  final String id;
  final String name;
  final AudioEndpointCategory category;
  final bool isDefault;

  const AudioOutputDevice({
    required this.id,
    required this.name,
    required this.category,
    required this.isDefault,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AudioOutputDevice &&
          other.id == id &&
          other.name == name &&
          other.category == category &&
          other.isDefault == isDefault;

  @override
  int get hashCode => Object.hash(id, name, category, isDefault);
}
