import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/error/api_result.dart';
import 'package:lan_beam/core/protocol/lan_audio_frame.dart';
import 'package:lan_beam/features/capture/domain/entity/capture_models.dart';
import 'package:lan_beam/features/capture/domain/repo/capture_repo.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_cubit.dart';
import 'package:lan_beam/features/capture/presentation/cubit/capture_state.dart';
import 'package:mocktail/mocktail.dart';

class _MockCaptureRepo extends Mock implements CaptureRepo {}

void main() {
  late _MockCaptureRepo repo;
  late StreamController<Uint8List> peekCtrl;
  late StreamController<double> micVuCtrl;
  late StreamController<double> pcAudioVuCtrl;
  late StreamController<int> camCtrl;
  late StreamController<CaptureStreamStoppedEvent> stoppedCtrl;

  setUp(() {
    repo = _MockCaptureRepo();
    peekCtrl = StreamController<Uint8List>.broadcast();
    micVuCtrl = StreamController<double>.broadcast();
    pcAudioVuCtrl = StreamController<double>.broadcast();
    camCtrl = StreamController<int>.broadcast();
    stoppedCtrl = StreamController<CaptureStreamStoppedEvent>.broadcast();

    when(() => repo.peekFrameStream).thenAnswer((_) => peekCtrl.stream);
    when(() => repo.micVuLevelStream).thenAnswer((_) => micVuCtrl.stream);
    when(() => repo.pcAudioVuLevelStream)
        .thenAnswer((_) => pcAudioVuCtrl.stream);
    when(() => repo.pcAudioActiveStream)
        .thenAnswer((_) => const Stream<bool>.empty());
    when(() => repo.isPcAudioActive).thenReturn(false);
    when(() => repo.activePcAudioPeerId).thenReturn(null);
    when(() => repo.camFramesSentStream).thenAnswer((_) => camCtrl.stream);
    when(() => repo.streamStoppedStream).thenAnswer((_) => stoppedCtrl.stream);
    when(() => repo.startPcAudioListen('pc-1'))
        .thenAnswer((_) async => const ApiSuccess(null));
    when(() => repo.stopPcAudioListen()).thenAnswer((_) async {});
    when(() => repo.setPcAudioGain(any())).thenAnswer((_) async {});
    when(() => repo.stopScreenPeek()).thenAnswer((_) async {});
    when(() => repo.stopLanMic()).thenAnswer((_) async {});
    when(() => repo.stopLanCam()).thenAnswer((_) async {});
    when(() => repo.dispose()).thenAnswer((_) async {});
  });

  tearDown(() async {
    await peekCtrl.close();
    await micVuCtrl.close();
    await pcAudioVuCtrl.close();
    await camCtrl.close();
    await stoppedCtrl.close();
  });

  test('Private Listening toggles start/stop, updates VU and gain', () async {
    final cubit = CaptureCubit(repo);
    await cubit.togglePcAudioListen('pc-1');

    expect(cubit.state, isA<CaptureLoaded>());
    final started = cubit.state as CaptureLoaded;
    expect(started.pcAudioActive, isTrue);

    pcAudioVuCtrl.add(0.65);
    await Future<void>.delayed(Duration.zero);
    expect((cubit.state as CaptureLoaded).pcAudioVuLevel, closeTo(0.65, 0.001));

    await cubit.setPcAudioGain(0.4);
    expect((cubit.state as CaptureLoaded).pcAudioGain, closeTo(0.4, 0.001));
    verify(() => repo.setPcAudioGain(0.4)).called(1);

    await cubit.togglePcAudioListen('pc-1');
    final stopped = cubit.state as CaptureLoaded;
    expect(stopped.pcAudioActive, isFalse);
    expect(stopped.pcAudioVuLevel, 0.0);
    await cubit.close();
  });

  test('LanAudioFrameParser handles chunked LBA1 stereo frame', () {
    final payload = Uint8List.fromList(List<int>.generate(16, (i) => i));
    final encoded = LanAudioFrame(
      seq: 7,
      flags: 0,
      pcmBytes: payload,
    ).encode();

    final parser = LanAudioFrameParser();
    const split = 9;
    expect(parser.addChunk(encoded.sublist(0, split)), isEmpty);
    final decoded = parser.addChunk(encoded.sublist(split));
    expect(decoded, hasLength(1));
    expect(decoded.first.seq, 7);
    expect(decoded.first.flags, 0);
    expect(decoded.first.pcmBytes, payload);
  });

  test('setPcAudioGain works from CaptureIdle, loadDisplays preserves pcAudioActive, and syncActivePeer(null) stops playback', () async {
    const disp = RemoteDisplayInfo(
      id: 'd-1',
      name: 'Main',
      width: 1920,
      height: 1080,
      isPrimary: true,
    );
    when(() => repo.listDisplays('pc-1'))
        .thenAnswer((_) async => const ApiSuccess([disp]));

    final cubit = CaptureCubit(repo);
    await cubit.setPcAudioGain(0.35, 'pc-1');
    expect(cubit.state, isA<CaptureLoaded>());
    expect((cubit.state as CaptureLoaded).pcAudioGain, closeTo(0.35, 0.001));

    await cubit.togglePcAudioListen('pc-1');
    expect((cubit.state as CaptureLoaded).pcAudioActive, isTrue);

    await cubit.loadDisplays('pc-1');
    final refreshed = cubit.state as CaptureLoaded;
    expect(refreshed.pcAudioActive, isTrue);
    expect(refreshed.pcAudioGain, closeTo(0.35, 0.001));
    expect(refreshed.displays, [disp]);

    await cubit.syncActivePeer(null);
    expect(cubit.state, isA<CaptureIdle>());
    verify(() => repo.stopPcAudioListen()).called(1);

    await cubit.close();
  });

  test('pcAudioActiveStream from CaptureIdle preserves active peer and survives syncActivePeer and loadDisplays', () async {
    final activeCtrl = StreamController<bool>.broadcast();
    addTearDown(activeCtrl.close);
    when(() => repo.pcAudioActiveStream).thenAnswer((_) => activeCtrl.stream);
    when(() => repo.activePcAudioPeerId).thenReturn('pc-1');
    when(() => repo.listDisplays('pc-1')).thenAnswer(
      (_) async => const ApiSuccess([
        RemoteDisplayInfo(
          id: 'd1',
          name: 'Primary',
          width: 1920,
          height: 1080,
          isPrimary: true,
        ),
      ]),
    );

    final cubit = CaptureCubit(repo);
    addTearDown(cubit.close);

    activeCtrl.add(true);
    await Future<void>.delayed(Duration.zero);
    expect(
      cubit.state,
      isA<CaptureLoaded>()
          .having((s) => s.peerDeviceId, 'peerDeviceId', 'pc-1')
          .having((s) => s.pcAudioActive, 'pcAudioActive', isTrue),
    );

    await cubit.syncActivePeer('pc-1');
    verifyNever(() => repo.stopPcAudioListen());

    await cubit.loadDisplays('pc-1');
    expect(
      cubit.state,
      isA<CaptureLoaded>()
          .having((s) => s.peerDeviceId, 'peerDeviceId', 'pc-1')
          .having((s) => s.pcAudioActive, 'pcAudioActive', isTrue)
          .having((s) => s.displays.length, 'displays.length', 1),
    );
  });
}
