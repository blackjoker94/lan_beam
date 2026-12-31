import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/protocol/discovery_packet.dart';
import 'package:lan_beam/core/protocol/lan_audio_frame.dart';
import 'package:lan_beam/core/protocol/pairing_qr_payload.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/protocol/wire_envelope.dart';

Uint8List _hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _bytesToHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  final validFp = 'a1b2c3d4' * 8;

  group('PairingQrPayload', () {
    test('round-trips multi-IP QR URI accurately', () {
      final payload = PairingQrPayload(
        deviceId: 'pc-uuid-1',
        deviceName: 'Gaming PC',
        ips: const ['192.168.1.15', '192.168.137.1'],
        port: 45821,
        certFp: validFp,
        nonce: 'nonce-abc123',
        pin: '482917',
      );

      final uri = payload.toUri();
      final parsed = PairingQrPayload.parse(uri);

      expect(parsed, equals(payload));
      expect(parsed.ips, equals(['192.168.1.15', '192.168.137.1']));
      expect(parsed.toString(), contains('[REDACTED]'));
    });

    test('rejects non-lanbeam URI schemes', () {
      expect(
        () => PairingQrPayload.parse('https://example.com/pair?v=1'),
        throwsFormatException,
      );
    });

    test('rejects malformed IPv4 addresses or invalid ports', () {
      expect(
        () => PairingQrPayload.parse(
          'lanbeam://pair?v=1&id=1&name=PC&ips=999.1.1.1&port=45821&fp=$validFp&nonce=n&pin=123456',
        ),
        throwsFormatException,
      );
      expect(
        () => PairingQrPayload.parse(
          'lanbeam://pair?v=1&id=1&name=PC&ips=192.168.1.10&port=70000&fp=$validFp&nonce=n&pin=123456',
        ),
        throwsFormatException,
      );
    });

    test('rejects invalid fingerprint, non-6-digit PIN, or oversized URI', () {
      expect(
        () => PairingQrPayload.parse(
          'lanbeam://pair?v=1&id=1&name=PC&ips=192.168.1.10&port=45821&fp=short&nonce=n&pin=123456',
        ),
        throwsFormatException,
      );
      expect(
        () => PairingQrPayload.parse(
          'lanbeam://pair?v=1&id=1&name=PC&ips=192.168.1.10&port=45821&fp=$validFp&nonce=n&pin=12ab56',
        ),
        throwsFormatException,
      );
      expect(
        () => PairingQrPayload.parse('lanbeam://pair?${'a' * 2100}'),
        throwsFormatException,
      );
    });
  });

  group('DiscoveryPacket', () {
    test('round-trips DISCOVER_RES including capabilities and macAddress', () {
      final packet = DiscoveryPacket(
        type: DiscoveryPacketType.response,
        deviceId: 'pc-1',
        deviceName: 'Work-Laptop',
        platform: 'windows',
        httpsPort: 45821,
        certFp: validFp,
        capabilities: const ['pairing.v1'],
        macAddress: 'AA:BB:CC:DD:EE:FF',
        ts: 1767012000000,
      );

      final bytes = packet.encode();
      final decoded = DiscoveryPacket.decode(bytes);
      expect(decoded, equals(packet));
    });

    test('rejects oversized packets (> 1024 bytes) and wrong protocol version', () {
      final oversized = List<int>.filled(
        ProtocolConstants.maxDiscoveryPacketBytes + 1,
        65,
      );
      expect(() => DiscoveryPacket.decode(oversized), throwsFormatException);

      final wrongProto = utf8.encode(
        jsonEncode({
          'proto': 'unknown/9',
          'type': 'DISCOVER_RES',
          'deviceId': '1',
          'deviceName': 'PC',
          'platform': 'windows',
          'httpsPort': 45821,
          'certFp': validFp,
          'ts': 1,
        }),
      );
      expect(() => DiscoveryPacket.decode(wrongProto), throwsFormatException);
    });
  });

  group('WireEnvelope', () {
    test('round-trips valid control frame', () {
      const env = WireEnvelope(
        id: 'msg-1',
        type: ProtocolConstants.eventSystemPing,
        ts: 1767012345000,
        payload: {'seq': 1},
      );

      final decoded = WireEnvelope.decode(env.encode());
      expect(decoded, equals(env));
    });

    test('rejects oversized frames (> 64 KB) and invalid JSON', () {
      final huge = jsonEncode({
        'id': '1',
        'type': 'system.ping',
        'ts': 1,
        'payload': {'blob': 'x' * (ProtocolConstants.maxWsFrameBytes + 100)},
      });
      expect(() => WireEnvelope.decode(huge), throwsFormatException);
      expect(() => WireEnvelope.decode('{invalid'), throwsFormatException);
    });
  });

  group('LanAudioFrame & LanAudioFrameParser (v2.1)', () {
    test('matches golden LBA1 frame hex byte-for-byte', () {
      const expectedHex = '4c4241310000002a0008000000010002fffefe01';
      final pcm = _hexToBytes('00010002fffefe01');
      final frame = LanAudioFrame(seq: 42, flags: 0, pcmBytes: pcm);
      final encoded = frame.encode();
      expect(_bytesToHex(encoded), equals(expectedHex));

      final decoded = LanAudioFrame.decode(encoded);
      expect(decoded.seq, equals(42));
      expect(decoded.flags, equals(0));
      expect(decoded.pcmBytes, equals(pcm));
    });

    test('parses fragmented TCP chunks across frame boundaries', () {
      final f1 = LanAudioFrame(
        seq: 1,
        flags: 0,
        pcmBytes: Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
      ).encode();
      final f2 = LanAudioFrame(
        seq: 2,
        flags: LanAudioFrame.flagSilent,
        pcmBytes: Uint8List(0),
      ).encode();

      final combined = <int>[...f1, ...f2];
      final parser = LanAudioFrameParser();
      final parsed = <LanAudioFrame>[];
      for (var i = 0; i < combined.length; i += 3) {
        final end = (i + 3).clamp(0, combined.length);
        parsed.addAll(parser.addChunk(combined.sublist(i, end)));
      }
      expect(parsed.length, equals(2));
      expect(parsed[0].seq, equals(1));
      expect(parsed[0].pcmBytes.length, equals(8));
      expect(parsed[1].seq, equals(2));
      expect(parsed[1].isSilent, isTrue);
    });
  });
}
