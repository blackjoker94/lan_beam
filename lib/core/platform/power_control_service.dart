import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import '../protocol/protocol_constants.dart';

enum SystemPowerMode {
  sleep('sleep'),
  shutdown('shutdown');

  final String wireValue;
  const SystemPowerMode(this.wireValue);

  static SystemPowerMode? tryParse(String? raw) {
    if (raw == null) return null;
    for (final mode in values) {
      if (mode.wireValue == raw) return mode;
    }
    return null;
  }
}

/// Synced countdown state emitted every second while a power timer is active.
final class PowerTimerTick {
  final bool active;
  final SystemPowerMode? mode;
  final int remainingSec;
  final int? endsAtMs;

  const PowerTimerTick({
    required this.active,
    this.mode,
    this.remainingSec = 0,
    this.endsAtMs,
  });

  const PowerTimerTick.inactive()
    : active = false,
      mode = null,
      remainingSec = 0,
      endsAtMs = null;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PowerTimerTick &&
          other.active == active &&
          other.mode == mode &&
          other.remainingSec == remainingSec &&
          other.endsAtMs == endsAtMs;

  @override
  int get hashCode => Object.hash(active, mode, remainingSec, endsAtMs);
}

/// Low-level OS power action seam for deterministic testing.
abstract interface class PowerActionExecutor {
  Future<bool> sleepNow();
  Future<bool> shutdownNow();
}

/// No-op executor used on Android and non-Windows tests.
final class NoopPowerActionExecutor implements PowerActionExecutor {
  const NoopPowerActionExecutor();

  @override
  Future<bool> sleepNow() async => false;

  @override
  Future<bool> shutdownNow() async => false;
}

typedef _SetSuspendStateNative =
    Int32 Function(Int32 bHibernate, Int32 bForce, Int32 bDisableWakeEvent);
typedef _SetSuspendStateDart =
    int Function(int bHibernate, int bForce, int bDisableWakeEvent);

/// Windows power executor calling `powrprof.dll!SetSuspendState` for Sleep
/// and `shutdown.exe /s /t 0` for Shutdown.
final class WindowsPowerActionExecutor implements PowerActionExecutor {
  const WindowsPowerActionExecutor();

  @override
  Future<bool> sleepNow() async {
    if (!Platform.isWindows) return false;
    try {
      final dll = DynamicLibrary.open('powrprof.dll');
      final setSuspendState = dll
          .lookupFunction<_SetSuspendStateNative, _SetSuspendStateDart>(
            'SetSuspendState',
          );
      // bHibernate = 0 (Sleep), bForce = 0, bDisableWakeEvent = 0
      return setSuspendState(0, 0, 0) != 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> shutdownNow() async {
    if (!Platform.isWindows) return false;
    try {
      final result = await Process.run(
        'shutdown.exe',
        const ['/s', '/t', '0'],
        runInShell: false,
      );
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}

/// Pure-Dart reversible Sleep/Shutdown countdown scheduler.
///
/// Rescheduling cleanly replaces any active timer, and [cancel] guarantees
/// zero stray callbacks after cancellation.
final class PowerTimerService {
  final PowerActionExecutor _executor;
  final DateTime Function() _now;

  Timer? _timer;
  PowerTimerTick _currentTick = const PowerTimerTick.inactive();
  bool _disposed = false;

  final StreamController<PowerTimerTick> _tickController =
      StreamController<PowerTimerTick>.broadcast();

  PowerTimerService({
    required this._executor,
    this._now = DateTime.now,
  });

  Stream<PowerTimerTick> get tickStream => _tickController.stream;
  PowerTimerTick get currentTick => _currentTick;

  /// Schedules a reversible Sleep or Shutdown countdown timer.
  void schedule({
    required SystemPowerMode mode,
    required int durationSec,
  }) {
    if (_disposed) return;
    if (durationSec < 1 ||
        durationSec > ProtocolConstants.maxPowerTimerSeconds) {
      throw ArgumentError.value(
        durationSec,
        'durationSec',
        'Must be between 1 and ${ProtocolConstants.maxPowerTimerSeconds} seconds.',
      );
    }

    _timer?.cancel();
    _timer = null;

    final endsAt = _now().add(Duration(seconds: durationSec));
    _emit(
      PowerTimerTick(
        active: true,
        mode: mode,
        remainingSec: durationSec,
        endsAtMs: endsAt.millisecondsSinceEpoch,
      ),
    );

    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !_currentTick.active) {
        _timer?.cancel();
        _timer = null;
        return;
      }

      final nextRemaining = _currentTick.remainingSec - 1;
      if (nextRemaining <= 0) {
        final targetMode = mode;
        _timer?.cancel();
        _timer = null;
        _emit(const PowerTimerTick.inactive());
        unawaited(
          targetMode == SystemPowerMode.sleep
              ? _executor.sleepNow()
              : _executor.shutdownNow(),
        );
        return;
      }

      _emit(
        PowerTimerTick(
          active: true,
          mode: mode,
          remainingSec: nextRemaining,
          endsAtMs: endsAt.millisecondsSinceEpoch,
        ),
      );
    });
  }

  /// Cancels any active countdown immediately and notifies listeners.
  void cancel() {
    _timer?.cancel();
    _timer = null;
    if (_currentTick.active) {
      _emit(const PowerTimerTick.inactive());
    }
  }

  void _emit(PowerTimerTick tick) {
    _currentTick = tick;
    if (!_disposed && !_tickController.isClosed) {
      _tickController.add(tick);
    }
  }

  /// Cancels active timers and closes the tick stream.
  Future<void> dispose() async {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _currentTick = const PowerTimerTick.inactive();
    if (!_tickController.isClosed) {
      await _tickController.close();
    }
  }
}
