import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/input/domain/entity/trackpad_input_models.dart';
import 'package:lan_beam/features/input/domain/repo/input_repo.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_cubit.dart';
import 'package:lan_beam/features/input/presentation/cubit/input_state.dart';
import 'package:mocktail/mocktail.dart';

class _MockInputRepo extends Mock implements InputRepo {}

void main() {
  late _MockInputRepo repo;
  late StreamController<Map<String, InputChannelStatus>> statusCtrl;
  late StreamController<Map<String, List<CustomMacroTile>>> macrosCtrl;

  const tile = CustomMacroTile(
    id: 'macro-lock-pc',
    label: 'Lock PC',
    icon: 'lock',
    accent: 'danger',
    actionSummary: 'System · Lock',
  );

  setUp(() {
    repo = _MockInputRepo();
    statusCtrl = StreamController<Map<String, InputChannelStatus>>.broadcast();
    macrosCtrl = StreamController<Map<String, List<CustomMacroTile>>>.broadcast();

    when(() => repo.initialize()).thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.statusesStream).thenAnswer((_) => statusCtrl.stream);
    when(() => repo.currentStatuses).thenReturn(const {});
    when(() => repo.macrosStream).thenAnswer((_) => macrosCtrl.stream);
    when(() => repo.currentMacros).thenReturn(const {'pc-1': [tile]});
    when(() => repo.requestMacros('pc-1'))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(
      () => repo.triggerMacro(
        targetDeviceId: 'pc-1',
        macroId: 'macro-lock-pc',
      ),
    ).thenAnswer((_) async => const ApiSuccess('Triggered Lock PC.'));
    when(
      () => repo.triggerMacro(
        targetDeviceId: 'pc-1',
        macroId: 'macro-missing',
      ),
    ).thenAnswer(
      (_) async => const ApiFailure(ValidationFailure('Unknown macro ID.')),
    );
  });

  tearDown(() async {
    await statusCtrl.close();
    await macrosCtrl.close();
  });

  test('syncs macros, triggers by ID, and surfaces unknown ID errors', () async {
    final cubit = InputCubit(repo);
    await cubit.initialize();

    await cubit.requestMacros('pc-1');
    verify(() => repo.requestMacros('pc-1')).called(1);

    macrosCtrl.add(const {'pc-1': [tile]});
    await Future<void>.delayed(Duration.zero);
    expect((cubit.state as InputLoaded).macrosFor('pc-1'), [tile]);

    await cubit.triggerMacro(
      targetDeviceId: 'pc-1',
      macroId: 'macro-lock-pc',
    );
    var loaded = cubit.state as InputLoaded;
    expect(loaded.triggeringMacroId, isNull);
    expect(loaded.actionSuccessMessage, 'Triggered Lock PC.');

    await cubit.triggerMacro(
      targetDeviceId: 'pc-1',
      macroId: 'macro-missing',
    );
    loaded = cubit.state as InputLoaded;
    expect(loaded.triggeringMacroId, isNull);
    expect(loaded.actionError, contains('Unknown macro ID.'));

    await cubit.close();
  });
}
