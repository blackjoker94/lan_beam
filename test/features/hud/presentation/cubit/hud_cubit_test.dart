import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/core/platform/audio_endpoint_classifier.dart';
import 'package:lan_beam/features/hud/domain/entity/hud_models.dart';
import 'package:lan_beam/features/hud/domain/repo/hud_repo.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_cubit.dart';
import 'package:lan_beam/features/hud/presentation/cubit/hud_state.dart';
import 'package:mocktail/mocktail.dart';

class MockHudRepo extends Mock implements HudRepo {}

void main() {
  late MockHudRepo repo;
  late StreamController<Map<String, HostTelemetrySnapshot>> telCtrl;
  late StreamController<Map<String, List<AudioOutputDevice>>> audioCtrl;
  late StreamController<Map<String, PeerBatterySnapshot>> batCtrl;

  setUp(() {
    repo = MockHudRepo();
    telCtrl = StreamController<Map<String, HostTelemetrySnapshot>>.broadcast();
    audioCtrl =
        StreamController<Map<String, List<AudioOutputDevice>>>.broadcast();
    batCtrl = StreamController<Map<String, PeerBatterySnapshot>>.broadcast();

    when(() => repo.telemetryStream).thenAnswer((_) => telCtrl.stream);
    when(() => repo.audioOutputsStream).thenAnswer((_) => audioCtrl.stream);
    when(() => repo.peerBatteriesStream).thenAnswer((_) => batCtrl.stream);
    when(() => repo.currentTelemetry).thenReturn(const {});
    when(() => repo.currentAudioOutputs).thenReturn(const {});
    when(() => repo.currentPeerBatteries).thenReturn(const {});
    when(() => repo.initialize())
        .thenAnswer((_) async => const ApiSuccess(null));
  });

  tearDown(() async {
    await telCtrl.close();
    await audioCtrl.close();
    await batCtrl.close();
  });

  test('initialize transitions to HudLoaded and reflects repo streams', () async {
    final cubit = HudCubit(repo);
    await cubit.initialize();

    expect(cubit.state, const HudLoaded());

    telCtrl.add({
      'local': const HostTelemetrySnapshot(
        cpuPercent: 24,
        ramUsedMb: 14500,
        ramTotalMb: 32768,
        diskFreeGb: 412,
        diskTotalGb: 1000,
        uptimeSec: 15502,
      ),
    });
    audioCtrl.add({
      'local': const [
        AudioOutputDevice(
          id: 'ep-1',
          name: 'Headphones (XM5)',
          category: AudioEndpointCategory.headphones,
          isDefault: true,
        ),
      ],
    });
    batCtrl.add({
      'phone-1': const PeerBatterySnapshot(
        percent: 18,
        isCharging: false,
        deviceName: 'Pixel 9 Pro',
      ),
    });
    await Future<void>.delayed(Duration.zero);

    final loaded = cubit.state as HudLoaded;
    expect(loaded.telemetryFor('local').cpuPercent, 24);
    expect(loaded.telemetryFor('local').formattedUptime, '04:18:22');
    expect(loaded.audioOutputsFor('local').single.id, 'ep-1');
    expect(loaded.batteryFor('phone-1')?.isLowBattery, isTrue);

    await cubit.close();
  });

  test('switchAudioOutput emits success and handles failure', () async {
    when(
      () => repo.switchAudioOutput(
        targetDeviceId: 'local',
        endpointId: 'ep-2',
      ),
    ).thenAnswer((_) async => const ApiSuccess(null));

    final cubit = HudCubit(repo);
    await cubit.initialize();

    await cubit.switchAudioOutput(
      targetDeviceId: 'local',
      endpointId: 'ep-2',
      endpointName: 'HDMI TV',
    );
    expect(
      (cubit.state as HudLoaded).actionSuccessMessage,
      'Switched audio to HDMI TV.',
    );

    when(
      () => repo.switchAudioOutput(
        targetDeviceId: 'local',
        endpointId: 'ep-bad',
      ),
    ).thenAnswer(
      (_) async => const ApiFailure(ValidationFailure('Unavailable output.')),
    );
    await cubit.switchAudioOutput(
      targetDeviceId: 'local',
      endpointId: 'ep-bad',
      endpointName: 'Unknown',
    );
    expect((cubit.state as HudLoaded).actionError, 'Unavailable output.');

    await cubit.close();
  });

  test('wakeDevice clears wakingDeviceId and reports success', () async {
    when(
      () => repo.wakeDevice(
        macAddress: 'A4:BB:6D:11:22:33',
        lastKnownHost: '192.168.1.40',
      ),
    ).thenAnswer((_) async => const ApiSuccess(2));

    final cubit = HudCubit(repo);
    await cubit.initialize();

    await cubit.wakeDevice(
      deviceId: 'htpc',
      deviceName: 'HTPC',
      macAddress: 'A4:BB:6D:11:22:33',
      lastKnownHost: '192.168.1.40',
    );

    final loaded = cubit.state as HudLoaded;
    expect(loaded.wakingDeviceId, isNull);
    expect(
      loaded.actionSuccessMessage,
      'Wake-on-LAN magic packet sent to HTPC.',
    );

    await cubit.close();
  });

  test('does not emit after close when initialize resolves mid-flight', () async {
    final completer = Completer<ApiResult<void>>();
    when(() => repo.initialize()).thenAnswer((_) => completer.future);

    final cubit = HudCubit(repo);
    final future = cubit.initialize();
    await cubit.close();

    completer.complete(const ApiSuccess(null));
    await future;

    expect(cubit.isClosed, isTrue);
  });
}
