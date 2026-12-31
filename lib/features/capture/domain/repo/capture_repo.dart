import 'dart:typed_data';

import '../../../../core/error/api_result.dart';
import '../entity/capture_models.dart';

/// Pure-Dart repository contract for Phase 10 (`v2.0`) Screen Peek,
/// Screenshot Grab, LAN Mic, and LAN Cam.
abstract interface class CaptureRepo {
  Stream<Uint8List> get peekFrameStream;
  Stream<double> get micVuLevelStream;
  Stream<double> get pcAudioVuLevelStream;
  Stream<bool> get pcAudioActiveStream;
  bool get isPcAudioActive;
  String? get activePcAudioPeerId;
  Stream<int> get camFramesSentStream;
  Stream<CaptureStreamStoppedEvent> get streamStoppedStream;

  Future<ApiResult<List<RemoteDisplayInfo>>> listDisplays(String peerDeviceId);
  Future<ApiResult<CapturedScreenshotResult>> grabScreenshot({
    required String peerDeviceId,
    String? displayId,
    int maxWidth,
  });
  Future<ApiResult<void>> startScreenPeek({
    required String peerDeviceId,
    String? displayId,
    int fps,
    int maxWidth,
  });
  Future<void> stopScreenPeek();

  Future<ApiResult<String>> startLanMic(String peerDeviceId);
  Future<void> stopLanMic();

  Future<ApiResult<void>> startLanCam({
    required String peerDeviceId,
    bool useFrontCamera,
  });
  Future<void> stopLanCam();

  Future<ApiResult<void>> startPcAudioListen(String peerDeviceId);
  Future<void> setPcAudioGain(double gain);
  Future<void> stopPcAudioListen();

  Future<ApiResult<void>> openSavedScreenshot(String path);
  Future<void> dispose();
}
