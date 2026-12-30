import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:win32/win32.dart';

import 'audio_endpoint_classifier.dart';

/// Snapshot of local PC system load, memory, disk free space, and uptime.
final class LocalHostTelemetry {
  final int cpuPercent;
  final int ramUsedMb;
  final int ramTotalMb;
  final int diskFreeGb;
  final int diskTotalGb;
  final int uptimeSec;
  final String hostLabel;

  const LocalHostTelemetry({
    required this.cpuPercent,
    required this.ramUsedMb,
    required this.ramTotalMb,
    required this.diskFreeGb,
    required this.diskTotalGb,
    required this.uptimeSec,
    required this.hostLabel,
  });
}

/// Snapshot of local device battery state.
final class LocalBatteryStatus {
  final int percent;
  final bool isCharging;

  const LocalBatteryStatus({
    required this.percent,
    required this.isCharging,
  });
}

/// Platform abstraction for host telemetry (Windows) and battery status (Android/Windows).
abstract interface class SystemTelemetryService {
  Future<LocalHostTelemetry?> readHostTelemetry();
  Future<LocalBatteryStatus?> readBatteryStatus();
}

/// No-op implementation used in unit tests and unsupported platforms.
final class NoopSystemTelemetryService implements SystemTelemetryService {
  const NoopSystemTelemetryService();

  @override
  Future<LocalHostTelemetry?> readHostTelemetry() async => null;

  @override
  Future<LocalBatteryStatus?> readBatteryStatus() async => null;
}

/// Windows telemetry service backed by `win32` v6 kernel32 APIs.
final class WindowsSystemTelemetryService implements SystemTelemetryService {
  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');
  static final int Function() _getTickCount64 = _kernel32
      .lookupFunction<Uint64 Function(), int Function()>('GetTickCount64');

  int? _prevIdle;
  int? _prevKernel;
  int? _prevUser;

  @override
  Future<LocalHostTelemetry?> readHostTelemetry() async {
    if (!Platform.isWindows) return null;

    final cpu = _readCpuPercent();
    final mem = _readMemoryMb();
    final disk = _readSystemDiskGb();
    final uptimeSec = _readUptimeSeconds();
    final hostLabel = Platform.localHostname;

    return LocalHostTelemetry(
      cpuPercent: cpu,
      ramUsedMb: mem.usedMb,
      ramTotalMb: mem.totalMb,
      diskFreeGb: disk.freeGb,
      diskTotalGb: disk.totalGb,
      uptimeSec: uptimeSec,
      hostLabel: hostLabel,
    );
  }

  @override
  Future<LocalBatteryStatus?> readBatteryStatus() async {
    if (!Platform.isWindows) return null;
    try {
      final battery = using((arena) {
        final status = arena<SYSTEM_POWER_STATUS>();
        if (!GetSystemPowerStatus(status).value) return null;
        final pct = status.ref.BatteryLifePercent;
        if (pct == 255 || pct > 100) return null;
        final isCharging =
            status.ref.ACLineStatus == 1 || (status.ref.BatteryFlag & 8) != 0;
        return LocalBatteryStatus(percent: pct, isCharging: isCharging);
      });
      return battery;
    } catch (_) {
      return null;
    }
  }

  int _readCpuPercent() {
    try {
      return using((arena) {
        final idle = arena<FILETIME>();
        final kernel = arena<FILETIME>();
        final user = arena<FILETIME>();
        if (!GetSystemTimes(idle, kernel, user).value) return 0;

        final idleVal = _fileTimeToInt(idle.ref);
        final kernelVal = _fileTimeToInt(kernel.ref);
        final userVal = _fileTimeToInt(user.ref);

        final prevIdle = _prevIdle;
        final prevKernel = _prevKernel;
        final prevUser = _prevUser;

        _prevIdle = idleVal;
        _prevKernel = kernelVal;
        _prevUser = userVal;

        if (prevIdle == null || prevKernel == null || prevUser == null) {
          return 0;
        }
        return computeCpuPercentFromDeltas(
          idleDelta: idleVal - prevIdle,
          kernelDelta: kernelVal - prevKernel,
          userDelta: userVal - prevUser,
        );
      });
    } catch (_) {
      return 0;
    }
  }

  ({int usedMb, int totalMb}) _readMemoryMb() {
    try {
      return using((arena) {
        final mem = arena<MEMORYSTATUSEX>();
        mem.ref.dwLength = sizeOf<MEMORYSTATUSEX>();
        if (!GlobalMemoryStatusEx(mem).value) {
          return (usedMb: 0, totalMb: 0);
        }
        final totalBytes = mem.ref.ullTotalPhys;
        final availBytes = mem.ref.ullAvailPhys;
        final usedBytes = totalBytes > availBytes ? totalBytes - availBytes : 0;
        const mb = 1024 * 1024;
        return (
          usedMb: (usedBytes ~/ mb),
          totalMb: (totalBytes ~/ mb),
        );
      });
    } catch (_) {
      return (usedMb: 0, totalMb: 0);
    }
  }

  ({int freeGb, int totalGb}) _readSystemDiskGb() {
    try {
      return using((arena) {
        final drive = Platform.environment['SystemDrive'] ?? 'C:';
        final pathPtr = PCWSTR('$drive\\'.toNativeUtf16(allocator: arena));
        final freeCaller = arena<Uint64>();
        final totalBytes = arena<Uint64>();
        final totalFree = arena<Uint64>();
        if (!GetDiskFreeSpaceEx(pathPtr, freeCaller, totalBytes, totalFree)
            .value) {
          return (freeGb: 0, totalGb: 0);
        }
        const gb = 1024 * 1024 * 1024;
        return (
          freeGb: totalFree.value ~/ gb,
          totalGb: totalBytes.value ~/ gb,
        );
      });
    } catch (_) {
      return (freeGb: 0, totalGb: 0);
    }
  }

  int _readUptimeSeconds() {
    try {
      return _getTickCount64() ~/ 1000;
    } catch (_) {
      return 0;
    }
  }

  int _fileTimeToInt(FILETIME ft) =>
      ((ft.dwHighDateTime & 0xFFFFFFFF) << 32) | (ft.dwLowDateTime & 0xFFFFFFFF);
}

/// Android battery telemetry adapter using a lightweight native `MethodChannel`.
final class AndroidBatteryTelemetryService implements SystemTelemetryService {
  static const MethodChannel _channel = MethodChannel(
    'dev.lanbeam.lan_beam/telemetry',
  );

  const AndroidBatteryTelemetryService();

  @override
  Future<LocalHostTelemetry?> readHostTelemetry() async => null;

  @override
  Future<LocalBatteryStatus?> readBatteryStatus() async {
    if (!Platform.isAndroid) return null;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'getBatteryStatus',
      );
      if (result == null) return null;
      final rawPercent = result['percent'];
      final rawCharging = result['isCharging'];
      if (rawPercent is! num) return null;
      return LocalBatteryStatus(
        percent: rawPercent.round().clamp(0, 100),
        isCharging: rawCharging == true,
      );
    } catch (_) {
      return null;
    }
  }
}
