import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/mesh/domain/entity/auto_backup_models.dart';
import 'package:lan_beam/features/mesh/domain/repo/auto_backup_repo.dart';
import 'package:lan_beam/features/mesh/presentation/cubit/auto_backup_cubit.dart';
import 'package:lan_beam/features/mesh/presentation/cubit/auto_backup_state.dart';
import 'package:mocktail/mocktail.dart';

class _MockAutoBackupRepo extends Mock implements AutoBackupRepo {}

void main() {
  late _MockAutoBackupRepo repo;
  late StreamController<List<AutoBackupRule>> rulesCtrl;
  late StreamController<AutoBackupStatus> statusCtrl;

  const sampleRule = AutoBackupRule(
    id: 'rule-1',
    label: 'DCIM/Screenshots',
    localFolders: ['/sdcard/DCIM'],
    targetDeviceId: 'pc-1',
    targetDeviceName: 'Gaming-PC',
  );

  setUp(() {
    repo = _MockAutoBackupRepo();
    rulesCtrl = StreamController<List<AutoBackupRule>>.broadcast();
    statusCtrl = StreamController<AutoBackupStatus>.broadcast();
    when(() => repo.rulesStream).thenAnswer((_) => rulesCtrl.stream);
    when(() => repo.statusStream).thenAnswer((_) => statusCtrl.stream);
    when(() => repo.currentRules).thenReturn([sampleRule]);
    when(() => repo.currentStatus).thenReturn(const AutoBackupStatus());
    when(() => repo.initialize()).thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await rulesCtrl.close();
    await statusCtrl.close();
  });

  blocTest<AutoBackupCubit, AutoBackupState>(
    'initialize emits Loading then Loaded',
    build: () => AutoBackupCubit(repo),
    act: (cubit) => cubit.initialize(),
    expect: () => [
      const AutoBackupLoading(),
      const AutoBackupLoaded(
        rules: [sampleRule],
        status: AutoBackupStatus(),
      ),
    ],
  );

  blocTest<AutoBackupCubit, AutoBackupState>(
    'runBackupNow surfaces error message on failure',
    setUp: () {
      when(() => repo.runBackupNow('rule-1')).thenAnswer(
        (_) async => const ApiFailure(NetworkFailure('Target PC is offline.')),
      );
    },
    build: () => AutoBackupCubit(repo),
    act: (cubit) async {
      await cubit.initialize();
      await cubit.runBackupNow('rule-1');
    },
    expect: () => [
      const AutoBackupLoading(),
      const AutoBackupLoaded(
        rules: [sampleRule],
        status: AutoBackupStatus(),
      ),
      const AutoBackupLoaded(
        rules: [sampleRule],
        status: AutoBackupStatus(),
        actionError: 'Target PC is offline.',
      ),
    ],
  );

  blocTest<AutoBackupCubit, AutoBackupState>(
    'runBackupNow success clears previous actionError',
    setUp: () {
      var attempt = 0;
      when(() => repo.runBackupNow('rule-1')).thenAnswer((_) async {
        attempt++;
        if (attempt == 1) {
          return const ApiFailure(NetworkFailure('Target PC is offline.'));
        }
        return const ApiSuccess(
          AutoBackupStatus(
            kind: AutoBackupStatusKind.idle,
            message: 'Backup complete.',
          ),
        );
      });
    },
    build: () => AutoBackupCubit(repo),
    act: (cubit) async {
      await cubit.initialize();
      await cubit.runBackupNow('rule-1');
      await cubit.runBackupNow('rule-1');
    },
    expect: () => [
      const AutoBackupLoading(),
      const AutoBackupLoaded(
        rules: [sampleRule],
        status: AutoBackupStatus(),
      ),
      const AutoBackupLoaded(
        rules: [sampleRule],
        status: AutoBackupStatus(),
        actionError: 'Target PC is offline.',
      ),
      const AutoBackupLoaded(
        rules: [sampleRule],
        status: AutoBackupStatus(
          kind: AutoBackupStatusKind.idle,
          message: 'Backup complete.',
        ),
        actionMessage: 'Backup complete.',
      ),
    ],
  );
}
