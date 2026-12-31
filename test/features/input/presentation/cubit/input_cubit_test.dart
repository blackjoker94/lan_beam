import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/input/domain/entity/trackpad_input_models.dart';
import 'package:lan_beam/features/input/domain/repo/input_repo.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_cubit.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_state.dart';
import 'package:mocktail/mocktail.dart';

class MockInputRepo extends Mock implements InputRepo {}

void main() {
  late MockInputRepo repo;
  late StreamController<Map<String, InputChannelStatus>> statusCtrl;

  setUpAll(() {
    registerFallbackValue(InputButton.left);
    registerFallbackValue(InputClickKind.click);
    registerFallbackValue(InputSpecialKey.enter);
    registerFallbackValue(InputMovieHotkey.fullscreen);
  });

  setUp(() {
    repo = MockInputRepo();
    statusCtrl = StreamController<Map<String, InputChannelStatus>>.broadcast();
    when(() => repo.statusesStream).thenAnswer((_) => statusCtrl.stream);
    when(() => repo.currentStatuses).thenReturn(const {});
    when(() => repo.macrosStream).thenAnswer((_) => const Stream.empty());
    when(() => repo.currentMacros).thenReturn(const {});
    when(() => repo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await statusCtrl.close();
  });

  test('initialize transitions to InputLoaded and tracks repo stream', () async {
    final cubit = InputCubit(repo);
    await cubit.initialize();

    expect(cubit.state, const InputLoaded());

    statusCtrl.add({
      'pc-1': const InputChannelStatus(
        transportMode: InputTransportMode.udpFastPath,
        udpPort: 45822,
        eventsHandledCount: 5,
        lastEventSummary: 'UDP move (4, 2)',
      ),
    });
    await Future<void>.delayed(Duration.zero);

    final loaded = cubit.state as InputLoaded;
    expect(loaded.statusFor('pc-1').isUdpFastPath, isTrue);
    expect(loaded.statusFor('pc-1').udpPort, 45822);

    await cubit.close();
  });

  test('toggleDragLock sends left down/up and rolls back on failure', () async {
    when(
      () => repo.sendPointerClick(
        targetDeviceId: 'pc-1',
        button: InputButton.left,
        kind: InputClickKind.down,
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    final cubit = InputCubit(repo);
    await cubit.initialize();

    await cubit.toggleDragLock('pc-1');
    expect((cubit.state as InputLoaded).isDragLocked, isTrue);

    when(
      () => repo.sendPointerClick(
        targetDeviceId: 'pc-1',
        button: InputButton.left,
        kind: InputClickKind.up,
      ),
    ).thenAnswer(
      (_) async => const ApiFailure(NetworkFailure('Peer disconnected.')),
    );

    await cubit.toggleDragLock('pc-1');
    final loaded = cubit.state as InputLoaded;
    expect(loaded.isDragLocked, isTrue);
    expect(loaded.actionError, 'Peer disconnected.');

    await cubit.close();
  });

  test('sendText returns true on success and emits message', () async {
    when(
      () => repo.sendText(targetDeviceId: 'pc-1', text: 'hello world'),
    ).thenAnswer((_) async => const ApiSuccess(null));

    final cubit = InputCubit(repo);
    await cubit.initialize();

    final ok = await cubit.sendText(
      targetDeviceId: 'pc-1',
      text: 'hello world',
    );
    expect(ok, isTrue);
    expect(
      (cubit.state as InputLoaded).actionSuccessMessage,
      'Sent text to PC.',
    );

    await cubit.close();
  });

  test('does not emit after close when initialize resolves mid-flight', () async {
    final completer = Completer<ApiResult<void>>();
    when(() => repo.initialize()).thenAnswer((_) => completer.future);

    final cubit = InputCubit(repo);
    final future = cubit.initialize();
    await cubit.close();

    completer.complete(const ApiSuccess(null));
    await future;

    expect(cubit.isClosed, isTrue);
  });

  test('syncActiveTarget releases left mouse-down on previous PC when switching', () async {
    when(
      () => repo.sendPointerClick(
        targetDeviceId: 'pc-1',
        button: InputButton.left,
        kind: InputClickKind.down,
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => repo.sendPointerClick(
        targetDeviceId: 'pc-1',
        button: InputButton.left,
        kind: InputClickKind.up,
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    final cubit = InputCubit(repo);
    await cubit.initialize();
    await cubit.toggleDragLock('pc-1');
    expect((cubit.state as InputLoaded).isDragLocked, isTrue);

    await cubit.syncActiveTarget('pc-2');
    final loaded = cubit.state as InputLoaded;
    expect(loaded.isDragLocked, isFalse);
    expect(loaded.dragLockedDeviceId, isNull);
    verify(
      () => repo.sendPointerClick(
        targetDeviceId: 'pc-1',
        button: InputButton.left,
        kind: InputClickKind.up,
      ),
    ).called(1);

    await cubit.close();
  });
}
