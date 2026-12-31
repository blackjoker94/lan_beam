import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/features/bridge/domain/entity/background_bridge_models.dart';
import 'package:lan_beam/features/bridge/domain/repo/background_bridge_repo.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_cubit.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_state.dart';
import 'package:mocktail/mocktail.dart';

class _MockBridgeRepo extends Mock implements BackgroundBridgeRepo {}

void main() {
  setUpAll(() {
    registerFallbackValue(const BackgroundBridgeSettings());
  });

  late _MockBridgeRepo repo;
  late StreamController<BackgroundBridgeSettings> settingsCtrl;
  late StreamController<BackgroundBridgeStatus> statusCtrl;

  setUp(() {
    repo = _MockBridgeRepo();
    settingsCtrl = StreamController<BackgroundBridgeSettings>.broadcast();
    statusCtrl = StreamController<BackgroundBridgeStatus>.broadcast();

    when(() => repo.settingsStream).thenAnswer((_) => settingsCtrl.stream);
    when(() => repo.statusStream).thenAnswer((_) => statusCtrl.stream);
    when(() => repo.currentSettings)
        .thenReturn(const BackgroundBridgeSettings());
    when(() => repo.currentStatus).thenReturn(const BackgroundBridgeStatus());
    when(() => repo.initialize()).thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.updateSettings(any()))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.wakePcScreenWithVibrate(any()))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.requestNotificationPermission())
        .thenAnswer((_) async => const ApiSuccess(true));
  });

  tearDown(() async {
    await settingsCtrl.close();
    await statusCtrl.close();
  });

  blocTest<BackgroundBridgeCubit, BackgroundBridgeState>(
    'initialize loads settings and status into Loaded state',
    build: () => BackgroundBridgeCubit(repo),
    act: (cubit) => cubit.initialize(),
    expect: () => [
      const BackgroundBridgeLoading(),
      const BackgroundBridgeLoaded(
        settings: BackgroundBridgeSettings(),
        status: BackgroundBridgeStatus(),
      ),
    ],
  );

  blocTest<BackgroundBridgeCubit, BackgroundBridgeState>(
    'toggleVolumeRocker persists inverted volumeRockerControlsPc flag',
    build: () => BackgroundBridgeCubit(repo),
    act: (cubit) async {
      await cubit.initialize();
      await cubit.toggleVolumeRocker();
    },
    verify: (_) {
      verify(
        () => repo.updateSettings(
          const BackgroundBridgeSettings(volumeRockerControlsPc: true),
        ),
      ).called(1);
    },
  );

  blocTest<BackgroundBridgeCubit, BackgroundBridgeState>(
    'wakePcScreenWithVibrate emits confirmation message on success',
    build: () => BackgroundBridgeCubit(repo),
    act: (cubit) async {
      await cubit.initialize();
      await cubit.wakePcScreenWithVibrate('pc-1');
    },
    expect: () => [
      const BackgroundBridgeLoading(),
      const BackgroundBridgeLoaded(
        settings: BackgroundBridgeSettings(),
        status: BackgroundBridgeStatus(),
      ),
      const BackgroundBridgeLoaded(
        settings: BackgroundBridgeSettings(),
        status: BackgroundBridgeStatus(),
        actionSuccessMessage: 'Sent wake pulse to PC display.',
      ),
    ],
  );
}
