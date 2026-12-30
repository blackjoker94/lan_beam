// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/platform/power_control_service.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';

final class _FakePowerExecutor implements PowerActionExecutor {
  int sleepCalls = 0;
  int shutdownCalls = 0;

  @override
  Future<bool> sleepNow() async {
    sleepCalls++;
    return true;
  }

  @override
  Future<bool> shutdownNow() async {
    shutdownCalls++;
    return true;
  }
}

void main() {
  test('counts down each second and executes sleep at zero', () {
    fakeAsync((async) {
      final executor = _FakePowerExecutor();
      final service = PowerTimerService(
        executor: executor,
        now: () => DateTime.utc(2026, 12, 29, 20, 0),
      );
      final ticks = <PowerTimerTick>[];
      final sub = service.tickStream.listen(ticks.add);

      service.schedule(mode: SystemPowerMode.sleep, durationSec: 3);
      expect(service.currentTick.active, isTrue);
      expect(service.currentTick.remainingSec, 3);

      async.elapse(const Duration(seconds: 1));
      expect(service.currentTick.remainingSec, 2);

      async.elapse(const Duration(seconds: 1));
      expect(service.currentTick.remainingSec, 1);

      async.elapse(const Duration(seconds: 1));
      expect(service.currentTick.active, isFalse);
      expect(executor.sleepCalls, 1);
      expect(executor.shutdownCalls, 0);
      expect(ticks.map((t) => t.remainingSec).toList(), [3, 2, 1, 0]);

      sub.cancel();
      service.dispose();
    });
  });

  test('cancel stops countdown and prevents power action execution', () {
    fakeAsync((async) {
      final executor = _FakePowerExecutor();
      final service = PowerTimerService(executor: executor);

      service.schedule(mode: SystemPowerMode.shutdown, durationSec: 5);
      async.elapse(const Duration(seconds: 2));
      expect(service.currentTick.remainingSec, 3);

      service.cancel();
      expect(service.currentTick.active, isFalse);

      async.elapse(const Duration(seconds: 10));
      expect(executor.shutdownCalls, 0);
      expect(executor.sleepCalls, 0);

      service.dispose();
    });
  });

  test('rescheduling replaces previous timer cleanly', () {
    fakeAsync((async) {
      final executor = _FakePowerExecutor();
      final service = PowerTimerService(executor: executor);

      service.schedule(mode: SystemPowerMode.sleep, durationSec: 2);
      async.elapse(const Duration(seconds: 1));
      service.schedule(mode: SystemPowerMode.shutdown, durationSec: 3);

      async.elapse(const Duration(seconds: 2));
      expect(executor.sleepCalls, 0);
      expect(executor.shutdownCalls, 0);
      expect(service.currentTick.mode, SystemPowerMode.shutdown);
      expect(service.currentTick.remainingSec, 1);

      async.elapse(const Duration(seconds: 1));
      expect(executor.shutdownCalls, 1);
      expect(executor.sleepCalls, 0);

      service.dispose();
    });
  });

  test('rejects durations outside valid bounds', () {
    final service = PowerTimerService(executor: _FakePowerExecutor());
    expect(
      () => service.schedule(mode: SystemPowerMode.sleep, durationSec: 0),
      throwsArgumentError,
    );
    expect(
      () => service.schedule(
        mode: SystemPowerMode.sleep,
        durationSec: ProtocolConstants.maxPowerTimerSeconds + 1,
      ),
      throwsArgumentError,
    );
    service.dispose();
  });
}
