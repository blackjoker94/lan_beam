import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/platform/audio_endpoint_classifier.dart';

void main() {
  group('classifyAudioEndpoint', () {
    test('classifies headphones, speakers, HDMI TV, bluetooth, and USB', () {
      expect(
        classifyAudioEndpoint('Headphones (WH-1000XM5 Stereo)'),
        AudioEndpointCategory.headphones,
      );
      expect(
        classifyAudioEndpoint('Speakers (Realtek High Definition Audio)'),
        AudioEndpointCategory.speakers,
      );
      expect(
        classifyAudioEndpoint('LG OLED C3 (NVIDIA High Definition Audio)'),
        AudioEndpointCategory.hdmiTv,
      );
      expect(
        classifyAudioEndpoint('Bluetooth Device'),
        AudioEndpointCategory.bluetooth,
      );
      expect(
        classifyAudioEndpoint('USB DAC Audio'),
        AudioEndpointCategory.usb,
      );
    });
  });

  group('splitAudioEndpointName', () {
    test('splits title and parenthesized driver subtitle', () {
      final split = splitAudioEndpointName(
        'Speakers (Realtek High Definition Audio)',
      );
      expect(split.title, 'Speakers');
      expect(split.subtitle, 'Realtek High Definition Audio');
    });

    test('returns full string as title when no parentheses exist', () {
      final split = splitAudioEndpointName('HDMI TV');
      expect(split.title, 'HDMI TV');
      expect(split.subtitle, '');
    });
  });

  group('computeCpuPercentFromDeltas', () {
    test('computes accurate busy percentage from GetSystemTimes deltas', () {
      // Windows kernelTime includes idleTime: total = 800 + 200 = 1000, busy = 1000 - 750 = 250 -> 25%
      expect(
        computeCpuPercentFromDeltas(
          idleDelta: 750,
          kernelDelta: 800,
          userDelta: 200,
        ),
        25,
      );
      expect(
        computeCpuPercentFromDeltas(
          idleDelta: 0,
          kernelDelta: 0,
          userDelta: 0,
        ),
        0,
      );
      expect(
        computeCpuPercentFromDeltas(
          idleDelta: 0,
          kernelDelta: 500,
          userDelta: 500,
        ),
        100,
      );
    });
  });
}
