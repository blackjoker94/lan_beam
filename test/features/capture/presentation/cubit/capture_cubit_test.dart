import 'dart:async';
import 'dart:typed_data';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/error/failures.dart';
import 'package:lan_beam/features/capture/domain/entity/capture_models.dart';
import 'package:lan_beam/features/capture/domain/repo/capture_repo.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_cubit.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_state.dart';
import 'package:mocktail/mocktail.dart';

class _MockCaptureRepo extends Mock implements CaptureRepo {}

void main() {
  late _MockCaptureRepo repo;
  late StreamController<Uint8List> peekCtrl;
  late StreamController<double> vuCtrl;
  late StreamController<double> pcAudioVuCtrl;
  late StreamController<int> camCtrl;
  late StreamController<CaptureStreamStoppedEvent> stoppedCtrl;

  const display = RemoteDisplayInfo(
    id: 'display-0',
    name: 'Primary Display',
    width: 1920,
    height: 1080,
    isPrimary: true,
  );

  final pngBytes = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]);
  final screenshot = CapturedScreenshotResult(
    bytes: pngBytes,
    width: 1280,
    height: 720,
    savedPath: '/tmp/LanBeam_1.png',
    capturedAt: DateTime(2026, 12, 30),
  );

  setUp(() {
    repo = _MockCaptureRepo();
    peekCtrl = StreamController<Uint8List>.broadcast();
    vuCtrl = StreamController<double>.broadcast();
    pcAudioVuCtrl = StreamController<double>.broadcast();
    camCtrl = StreamController<int>.broadcast();
    stoppedCtrl = StreamController<CaptureStreamStoppedEvent>.broadcast();
    when(() => repo.peekFrameStream).thenAnswer((_) => peekCtrl.stream);
    when(() => repo.micVuLevelStream).thenAnswer((_) => vuCtrl.stream);
    when(() => repo.pcAudioVuLevelStream)
        .thenAnswer((_) => pcAudioVuCtrl.stream);
    when(() => repo.pcAudioActiveStream)
        .thenAnswer((_) => const Stream<bool>.empty());
    when(() => repo.isPcAudioActive).thenReturn(false);
    when(() => repo.camFramesSentStream).thenAnswer((_) => camCtrl.stream);
    when(() => repo.streamStoppedStream).thenAnswer((_) => stoppedCtrl.stream);
    when(() => repo.stopScreenPeek()).thenAnswer((_) async {});
    when(() => repo.stopLanMic()).thenAnswer((_) async {});
    when(() => repo.stopLanCam()).thenAnswer((_) async {});
    when(() => repo.stopPcAudioListen()).thenAnswer((_) async {});
  });

  tearDown(() async {
    await peekCtrl.close();
    await vuCtrl.close();
    await pcAudioVuCtrl.close();
    await camCtrl.close();
    await stoppedCtrl.close();
  });

  blocTest<CaptureCubit, CaptureState>(
    'loadDisplays populates monitors and selects primary',
    setUp: () {
      when(() => repo.listDisplays('pc-1'))
          .thenAnswer((_) async => const ApiSuccess([display]));
    },
    build: () => CaptureCubit(repo),
    act: (cubit) => cubit.loadDisplays('pc-1'),
    expect: () => [
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        displays: [display],
        selectedDisplayId: 'display-0',
      ),
    ],
  );

  blocTest<CaptureCubit, CaptureState>(
    'grabScreenshot success clears previous actionError',
    setUp: () {
      var attempt = 0;
      when(
        () => repo.grabScreenshot(
          peerDeviceId: 'pc-1',
          displayId: any(named: 'displayId'),
          maxWidth: any(named: 'maxWidth'),
        ),
      ).thenAnswer((_) async {
        attempt++;
        if (attempt == 1) {
          return const ApiFailure(AuthFailure('Disabled on PC'));
        }
        return ApiSuccess(screenshot);
      });
    },
    build: () => CaptureCubit(repo),
    act: (cubit) async {
      await cubit.grabScreenshot('pc-1');
      await cubit.grabScreenshot('pc-1');
    },
    expect: () => [
      const CaptureLoaded(peerDeviceId: 'pc-1', isGrabbing: true),
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        isGrabbing: false,
        actionError: 'Disabled on PC',
      ),
      const CaptureLoaded(peerDeviceId: 'pc-1', isGrabbing: true),
      CaptureLoaded(
        peerDeviceId: 'pc-1',
        isGrabbing: false,
        latestFrameBytes: pngBytes,
        latestSavedPath: '/tmp/LanBeam_1.png',
        actionMessage: 'Saved screenshot (1280x720)',
      ),
    ],
  );

  blocTest<CaptureCubit, CaptureState>(
    'toggleMic starts and stops LAN Mic cleanly',
    setUp: () {
      when(() => repo.startLanMic('pc-1'))
          .thenAnswer((_) async => const ApiSuccess('UDP :45823'));
    },
    build: () => CaptureCubit(repo),
    act: (cubit) async {
      await cubit.toggleMic('pc-1');
      await cubit.toggleMic('pc-1');
    },
    expect: () => [
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: true,
        micTransport: 'UDP :45823',
        actionMessage: 'LAN Mic live (UDP :45823)',
      ),
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: false,
        micTransport: 'UDP :45823',
        micVuLevel: 0.0,
        actionMessage: 'LAN Mic stopped',
      ),
    ],
  );

  blocTest<CaptureCubit, CaptureState>(
    'remote streamStoppedStream mic event resets micActive and micVuLevel',
    setUp: () {
      when(() => repo.startLanMic('pc-1'))
          .thenAnswer((_) async => const ApiSuccess('UDP :45823'));
    },
    build: () => CaptureCubit(repo),
    act: (cubit) async {
      await cubit.toggleMic('pc-1');
      vuCtrl.add(0.6);
      stoppedCtrl.add(
        const CaptureStreamStoppedEvent(
          kind: CaptureStreamKind.mic,
          reason: 'LAN Mic stopped by PC',
        ),
      );
      await pumpEventQueue();
    },
    expect: () => [
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: true,
        micTransport: 'UDP :45823',
        actionMessage: 'LAN Mic live (UDP :45823)',
      ),
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: true,
        micTransport: 'UDP :45823',
        micVuLevel: 0.6,
        actionMessage: 'LAN Mic live (UDP :45823)',
      ),
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: false,
        micTransport: 'UDP :45823',
        micVuLevel: 0.0,
        actionMessage: 'LAN Mic stopped by PC',
      ),
    ],
  );

  blocTest<CaptureCubit, CaptureState>(
    'toggleMic(null) stops active mic even when peer is offline/null',
    setUp: () {
      when(() => repo.startLanMic('pc-1'))
          .thenAnswer((_) async => const ApiSuccess('UDP :45823'));
    },
    build: () => CaptureCubit(repo),
    act: (cubit) async {
      await cubit.toggleMic('pc-1');
      await cubit.toggleMic(null);
    },
    expect: () => [
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: true,
        micTransport: 'UDP :45823',
        actionMessage: 'LAN Mic live (UDP :45823)',
      ),
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: false,
        micTransport: 'UDP :45823',
        micVuLevel: 0.0,
        actionMessage: 'LAN Mic stopped',
      ),
    ],
    verify: (_) {
      verify(() => repo.stopLanMic()).called(greaterThanOrEqualTo(1));
    },
  );

  blocTest<CaptureCubit, CaptureState>(
    'syncActivePeer stops active captures and resets state on PC switch',
    setUp: () {
      when(() => repo.startLanMic('pc-1'))
          .thenAnswer((_) async => const ApiSuccess('UDP :45823'));
    },
    build: () => CaptureCubit(repo),
    act: (cubit) async {
      await cubit.toggleMic('pc-1');
      await cubit.syncActivePeer('pc-2');
    },
    expect: () => [
      const CaptureLoaded(
        peerDeviceId: 'pc-1',
        micActive: true,
        micTransport: 'UDP :45823',
        actionMessage: 'LAN Mic live (UDP :45823)',
      ),
      const CaptureIdle(),
    ],
  );
}
