import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/features/continuity/domain/entity/continuity_models.dart';
import 'package:lan_beam/features/continuity/domain/repo/continuity_repo.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_cubit.dart';
import 'package:lan_beam/features/continuity/presentation/cubit/continuity_state.dart';
import 'package:mocktail/mocktail.dart';

class MockContinuityRepo extends Mock implements ContinuityRepo {}

void main() {
  late MockContinuityRepo repo;
  late StreamController<ContinuitySettings> settingsCtrl;
  late StreamController<ContinuityStatus> statusCtrl;
  late StreamController<List<MirroredNotification>> notifCtrl;

  setUpAll(() {
    registerFallbackValue(const ContinuitySettings());
  });

  setUp(() {
    repo = MockContinuityRepo();
    settingsCtrl = StreamController<ContinuitySettings>.broadcast();
    statusCtrl = StreamController<ContinuityStatus>.broadcast();
    notifCtrl = StreamController<List<MirroredNotification>>.broadcast();

    when(() => repo.settingsStream).thenAnswer((_) => settingsCtrl.stream);
    when(() => repo.statusStream).thenAnswer((_) => statusCtrl.stream);
    when(() => repo.notificationsStream).thenAnswer((_) => notifCtrl.stream);
    when(() => repo.currentSettings).thenReturn(const ContinuitySettings());
    when(() => repo.currentStatus).thenReturn(const ContinuityStatus());
    when(() => repo.currentNotifications).thenReturn(const []);
    when(() => repo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.updateSettings(any()))
        .thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await settingsCtrl.close();
    await statusCtrl.close();
    await notifCtrl.close();
  });

  test('initialize transitions to ContinuityLoaded and reflects streams', () async {
    final cubit = ContinuityCubit(repo);
    await cubit.initialize();

    expect(cubit.state, const ContinuityLoaded());

    notifCtrl.add([
      MirroredNotification(
        id: 'n1',
        peerDeviceId: 'phone-1',
        peerDeviceName: 'Pixel 9 Pro',
        appName: 'SMS',
        title: 'Bank',
        body: 'Code 492 815',
        otpCode: '492815',
        formattedOtp: '492 815',
        receivedAt: DateTime(2026, 12, 29),
      ),
    ]);
    await Future<void>.delayed(Duration.zero);

    final loaded = cubit.state as ContinuityLoaded;
    expect(loaded.latestOtpNotification?.formattedOtp, '492 815');
    expect(
      loaded.latestOtpNotification.toString(),
      isNot(contains('492815')),
    );

    await cubit.close();
  });

  test('ringPhone and copyOtp emit confirmation messages', () async {
    when(
      () => repo.ringPhone(
        targetDeviceId: 'phone-1',
        durationSec: any(named: 'durationSec'),
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.copyOtpToClipboard('492815'))
        .thenAnswer((_) async => const ApiSuccess(null));

    final cubit = ContinuityCubit(repo);
    await cubit.initialize();

    await cubit.ringPhone(
      targetDeviceId: 'phone-1',
      targetDeviceName: 'Pixel 9 Pro',
    );
    expect(
      (cubit.state as ContinuityLoaded).actionSuccessMessage,
      'Ringing Pixel 9 Pro…',
    );

    await cubit.copyOtp(rawOtp: '492815', formattedOtp: '492 815');
    expect(
      (cubit.state as ContinuityLoaded).actionSuccessMessage,
      'Copied OTP 492 815.',
    );

    await cubit.close();
  });

  test('does not emit after close when initialize completes mid-flight', () async {
    final completer = Completer<ApiResult<void>>();
    when(() => repo.initialize()).thenAnswer((_) => completer.future);

    final cubit = ContinuityCubit(repo);
    final future = cubit.initialize();
    await cubit.close();

    completer.complete(const ApiSuccess(null));
    await future;

    expect(cubit.isClosed, isTrue);
  });
}
