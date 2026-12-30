import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/remote/domain/entity/media_command.dart';
import 'package:lan_beam/features/remote/domain/entity/media_remote_state.dart';
import 'package:lan_beam/features/remote/domain/entity/power_timer_state.dart';
import 'package:lan_beam/features/remote/domain/repo/remote_repo.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_cubit.dart';
import 'package:lan_beam/features/remote/presentation/cubit/remote_state.dart';
import 'package:mocktail/mocktail.dart';

class MockRemoteRepo extends Mock implements RemoteRepo {}

void main() {
  late MockRemoteRepo repo;
  late StreamController<Map<String, RemoteMediaSnapshot>> mediaCtrl;
  late StreamController<Map<String, PowerTimerSnapshot>> powerCtrl;

  setUpAll(() {
    registerFallbackValue(MediaAction.playPause);
    registerFallbackValue(PowerMode.sleep);
  });

  setUp(() {
    repo = MockRemoteRepo();
    mediaCtrl = StreamController<Map<String, RemoteMediaSnapshot>>.broadcast();
    powerCtrl = StreamController<Map<String, PowerTimerSnapshot>>.broadcast();

    when(() => repo.mediaStatesStream).thenAnswer((_) => mediaCtrl.stream);
    when(() => repo.powerTimersStream).thenAnswer((_) => powerCtrl.stream);
    when(() => repo.currentMediaStates).thenReturn(const {});
    when(() => repo.currentPowerTimers).thenReturn(const {});
    when(() => repo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await mediaCtrl.close();
    await powerCtrl.close();
  });

  test('initialize transitions to RemoteLoaded and reacts to repo streams', () async {
    final cubit = RemoteCubit(repo);
    await cubit.initialize();

    expect(cubit.state, const RemoteLoaded());

    mediaCtrl.add({
      'pc-1': const RemoteMediaSnapshot(
        volumePercent: 68,
        activePlayerName: 'PotPlayer',
        activePlayerTitle: 'Blade Runner 2049',
        playerKind: 'potPlayer',
      ),
    });
    powerCtrl.add({
      'pc-1': const PowerTimerSnapshot(
        active: true,
        mode: PowerMode.sleep,
        remainingSec: 1200,
      ),
    });
    await Future<void>.delayed(Duration.zero);

    final loaded = cubit.state as RemoteLoaded;
    expect(loaded.mediaFor('pc-1').volumePercent, 68);
    expect(loaded.powerFor('pc-1').formattedRemaining, '20:00');

    await cubit.close();
  });

  test('selectDurationMinutes validates 1..1440 range', () async {
    final cubit = RemoteCubit(repo);
    await cubit.initialize();

    cubit.selectDurationMinutes(0);
    expect((cubit.state as RemoteLoaded).actionError, isNotNull);

    cubit.selectDurationMinutes(45);
    final loaded = cubit.state as RemoteLoaded;
    expect(loaded.selectedDurationMinutes, 45);
    expect(loaded.actionError, isNull);

    await cubit.close();
  });

  test('sendMediaAction clamps volumePercent to 0..100', () async {
    when(
      () => repo.sendMediaCommand(
        targetDeviceId: any(named: 'targetDeviceId'),
        action: any(named: 'action'),
        volumePercent: any(named: 'volumePercent'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    final cubit = RemoteCubit(repo);
    await cubit.initialize();

    await cubit.sendMediaAction(
      targetDeviceId: 'pc-1',
      action: MediaAction.volumeSet,
      volumePercent: 150,
    );

    verify(
      () => repo.sendMediaCommand(
        targetDeviceId: 'pc-1',
        action: MediaAction.volumeSet,
        volumePercent: 100,
      ),
    ).called(1);

    await cubit.close();
  });

  test('schedulePower emits success message and handles failure', () async {
    when(
      () => repo.schedulePowerTimer(
        targetDeviceId: 'pc-1',
        mode: PowerMode.sleep,
        durationSec: 1800,
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    final cubit = RemoteCubit(repo);
    await cubit.initialize();

    await cubit.schedulePower(
      targetDeviceId: 'pc-1',
      targetDeviceName: 'Gaming-PC',
    );
    expect(
      (cubit.state as RemoteLoaded).actionSuccessMessage,
      'Sleep scheduled on Gaming-PC in 30m.',
    );

    when(
      () => repo.schedulePowerTimer(
        targetDeviceId: 'pc-1',
        mode: PowerMode.shutdown,
        durationSec: 900,
      ),
    ).thenAnswer(
      (_) async => const ApiFailure(NetworkFailure('Peer disconnected.')),
    );

    await cubit.schedulePower(
      targetDeviceId: 'pc-1',
      targetDeviceName: 'Gaming-PC',
      modeOverride: PowerMode.shutdown,
      minutesOverride: 15,
    );
    expect((cubit.state as RemoteLoaded).actionError, 'Peer disconnected.');

    await cubit.close();
  });

  test('does not emit after close when initialize completes mid-flight', () async {
    final completer = Completer<ApiResult<void>>();
    when(() => repo.initialize()).thenAnswer((_) => completer.future);

    final cubit = RemoteCubit(repo);
    final initFuture = cubit.initialize();
    await cubit.close();

    completer.complete(const ApiSuccess(null));
    await initFuture;

    expect(cubit.isClosed, isTrue);
  });
}
