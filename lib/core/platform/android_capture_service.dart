import 'dart:async';

import 'package:flutter/services.dart';

/// Typed event emitted from Android native LAN Mic (`AudioRecord`) or LAN Cam (`Camera2`).
sealed class NativeCaptureEvent {
  const NativeCaptureEvent();
}

final class NativeMicPcmChunk extends NativeCaptureEvent {
  final int sampleRate;
  final Uint8List pcmBytes;

  const NativeMicPcmChunk({required this.sampleRate, required this.pcmBytes});
}

final class NativeCamJpegFrame extends NativeCaptureEvent {
  final Uint8List jpegBytes;
  final int width;
  final int height;

  const NativeCamJpegFrame({
    required this.jpegBytes,
    required this.width,
    required this.height,
  });
}

/// Platform adapter for Android microphone & Camera2 capture.
abstract interface class AndroidCaptureService {
  Stream<NativeCaptureEvent> get eventsStream;
  Future<({bool micGranted, bool cameraGranted})> getPermissions();
  Future<bool> requestMicPermission();
  Future<bool> requestCameraPermission();
  Future<bool> startMicCapture();
  Future<void> stopMicCapture();
  Future<bool> startCamCapture({bool useFrontCamera = false});
  Future<void> stopCamCapture();
  Future<bool> startAudioPlayback({int sampleRate = 48000, int channels = 2});
  Future<void> writeAudioPcm(Uint8List pcmBytes);
  Future<void> setAudioPlaybackGain(double gain);
  Future<void> stopAudioPlayback();
  Future<void> dispose();
}

/// Production Android implementation backed by `MainActivity.kt` channels.
final class MethodChannelAndroidCaptureService
    implements AndroidCaptureService {
  static const MethodChannel _method = MethodChannel(
    'dev.lanbeam.lan_beam/capture',
  );
  static const EventChannel _events = EventChannel(
    'dev.lanbeam.lan_beam/capture_events',
  );

  Stream<NativeCaptureEvent>? _cachedStream;

  @override
  Stream<NativeCaptureEvent> get eventsStream {
    return _cachedStream ??= _events
        .receiveBroadcastStream()
        .map((raw) {
          if (raw is! Map) return null;
          final type = raw['type'] as String?;
          if (type == 'mic_pcm') {
            final pcm = raw['pcm'];
            final sr = (raw['sampleRate'] as num?)?.toInt() ?? 16000;
            if (pcm is Uint8List) {
              return NativeMicPcmChunk(sampleRate: sr, pcmBytes: pcm);
            }
          } else if (type == 'cam_frame') {
            final jpeg = raw['jpeg'];
            final w = (raw['width'] as num?)?.toInt() ?? 640;
            final h = (raw['height'] as num?)?.toInt() ?? 480;
            if (jpeg is Uint8List) {
              return NativeCamJpegFrame(jpegBytes: jpeg, width: w, height: h);
            }
          }
          return null;
        })
        .where((e) => e != null)
        .cast<NativeCaptureEvent>();
  }

  @override
  Future<({bool micGranted, bool cameraGranted})> getPermissions() async {
    try {
      final res = await _method.invokeMapMethod<String, dynamic>(
        'getCapturePermissions',
      );
      return (
        micGranted: res?['micGranted'] == true,
        cameraGranted: res?['cameraGranted'] == true,
      );
    } on PlatformException {
      return (micGranted: false, cameraGranted: false);
    } on MissingPluginException {
      return (micGranted: false, cameraGranted: false);
    }
  }

  @override
  Future<bool> requestMicPermission() async {
    try {
      return await _method.invokeMethod<bool>('requestMicPermission') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> requestCameraPermission() async {
    try {
      return await _method.invokeMethod<bool>('requestCameraPermission') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> startMicCapture() async {
    try {
      return await _method.invokeMethod<bool>('startMicCapture') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> stopMicCapture() async {
    try {
      await _method.invokeMethod<bool>('stopMicCapture');
    } on PlatformException {
      // Ignore teardown errors when channel is unavailable.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<bool> startCamCapture({bool useFrontCamera = false}) async {
    try {
      return await _method.invokeMethod<bool>('startCamCapture', {
            'facing': useFrontCamera ? 'front' : 'back',
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> stopCamCapture() async {
    try {
      await _method.invokeMethod<bool>('stopCamCapture');
    } on PlatformException {
      // Ignore teardown errors when channel is unavailable.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<bool> startAudioPlayback({
    int sampleRate = 48000,
    int channels = 2,
  }) async {
    try {
      return await _method.invokeMethod<bool>('startAudioPlayback', {
            'sampleRate': sampleRate,
            'channels': channels,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> writeAudioPcm(Uint8List pcmBytes) async {
    try {
      await _method.invokeMethod<bool>('writeAudioPcm', {'pcm': pcmBytes});
    } on PlatformException {
      // Ignore audio write drop errors.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<void> setAudioPlaybackGain(double gain) async {
    try {
      await _method.invokeMethod<bool>('setAudioPlaybackGain', {
        'gain': gain.clamp(0.0, 1.0),
      });
    } on PlatformException {
      // Ignore gain update errors.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<void> stopAudioPlayback() async {
    try {
      await _method.invokeMethod<bool>('stopAudioPlayback');
    } on PlatformException {
      // Ignore teardown errors.
    } on MissingPluginException {
      // Ignore on unsupported platforms.
    }
  }

  @override
  Future<void> dispose() async {
    await stopMicCapture();
    await stopAudioPlayback();
    await stopCamCapture();
  }
}

/// Safe no-op implementation used on desktop platforms and unit tests.
final class NoopAndroidCaptureService implements AndroidCaptureService {
  const NoopAndroidCaptureService();

  @override
  Stream<NativeCaptureEvent> get eventsStream => const Stream.empty();

  @override
  Future<({bool micGranted, bool cameraGranted})> getPermissions() async =>
      (micGranted: false, cameraGranted: false);

  @override
  Future<bool> requestMicPermission() async => false;

  @override
  Future<bool> requestCameraPermission() async => false;

  @override
  Future<bool> startMicCapture() async => false;

  @override
  Future<void> stopMicCapture() async {}

  @override
  Future<bool> startCamCapture({bool useFrontCamera = false}) async => false;

  @override
  Future<void> stopCamCapture() async {}

  @override
  Future<bool> startAudioPlayback({
    int sampleRate = 48000,
    int channels = 2,
  }) async => true;

  @override
  Future<void> writeAudioPcm(Uint8List pcmBytes) async {}

  @override
  Future<void> setAudioPlaybackGain(double gain) async {}

  @override
  Future<void> stopAudioPlayback() async {}

  @override
  Future<void> dispose() async {}
}
