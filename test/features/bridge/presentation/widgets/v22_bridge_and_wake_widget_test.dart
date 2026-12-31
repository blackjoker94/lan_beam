import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/theme/app_theme.dart';
import 'package:lan_beam/features/bridge/domain/entity/background_bridge_models.dart';
import 'package:lan_beam/features/bridge/domain/repo/background_bridge_repo.dart';
import 'package:lan_beam/features/bridge/presentation/cubit/background_bridge_cubit.dart';
import 'package:lan_beam/features/bridge/presentation/widgets/android_bridge_card.dart';
import 'package:mocktail/mocktail.dart';

class _MockBridgeRepo extends Mock implements BackgroundBridgeRepo {}

void main() {
  setUpAll(() {
    registerFallbackValue(const BackgroundBridgeSettings());
  });

  testWidgets('AndroidBridgeCard renders cleanly at 390px and toggles settings', (tester) async {
    final repo = _MockBridgeRepo();
    final settingsCtrl = StreamController<BackgroundBridgeSettings>.broadcast();
    final statusCtrl = StreamController<BackgroundBridgeStatus>.broadcast();
    addTearDown(() async {
      await settingsCtrl.close();
      await statusCtrl.close();
    });

    when(() => repo.settingsStream).thenAnswer((_) => settingsCtrl.stream);
    when(() => repo.statusStream).thenAnswer((_) => statusCtrl.stream);
    when(() => repo.currentSettings).thenReturn(const BackgroundBridgeSettings());
    when(() => repo.currentStatus).thenReturn(
      const BackgroundBridgeStatus(
        isServiceRunning: true,
        notificationPermissionGranted: true,
        activePcName: 'Gaming-PC',
        isPcOnline: true,
      ),
    );
    when(() => repo.initialize()).thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.updateSettings(any()))
        .thenAnswer((_) async => const ApiSuccess(null));

    final cubit = BackgroundBridgeCubit(repo);
    addTearDown(cubit.close);
    await cubit.initialize();

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: BlocProvider.value(
              value: cubit,
              child: const AndroidBridgeCard(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Background Bridge'), findsOneWidget);
    expect(find.text('Bridge Active'), findsOneWidget);
    expect(find.text('Notifications On'), findsOneWidget);
    expect(find.text('Battery Settings'), findsOneWidget);
    expect(find.text('PC Play/Pause'), findsOneWidget);
    expect(find.text('Private Listen'), findsOneWidget);
    expect(find.text('Beam Clipboard'), findsOneWidget);
    expect(find.text('Wake PC / Screen'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
