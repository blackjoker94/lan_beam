import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/network/udp_input_channel.dart';
import 'package:lan_beam/core/platform/input_hotkey_router.dart';
import 'package:lan_beam/core/protocol/discovery_packet.dart';
import 'package:lan_beam/core/protocol/pairing_qr_payload.dart';
import 'package:lan_beam/core/protocol/protocol_constants.dart';
import 'package:lan_beam/core/protocol/udp_mic_packet.dart';
import 'package:lan_beam/core/protocol/wire_envelope.dart';
import 'package:lan_beam/core/security/hmac_verifier.dart';
import 'package:lan_beam/core/security/otp_extractor.dart';
import 'package:lan_beam/core/security/path_sanitizer.dart';
import 'package:lan_beam/core/security/url_validator.dart';

void main() {
  late Map<String, dynamic> vectors;

  setUpAll(() {
    final file = File('protocol/golden_vectors_v1.json');
    expect(file.existsSync(), isTrue, reason: 'Golden vector file must exist.');
    vectors = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  });

  group('lanbeam/1 golden vectors', () {
    test('discoveryRequest round-trips identically', () {
      final raw = vectors['discoveryRequest'] as Map<String, dynamic>;
      final bytes = utf8.encode(jsonEncode(raw));
      final decoded = DiscoveryPacket.decode(bytes);
      expect(decoded.type, equals(DiscoveryPacketType.request));
      expect(decoded.proto, equals(ProtocolConstants.protocolVersion));
      expect(decoded.deviceId, equals(raw['deviceId']));
      expect(decoded.deviceName, equals(raw['deviceName']));
      expect(decoded.httpsPort, equals(raw['httpsPort']));
      expect(DiscoveryPacket.decode(decoded.encode()), equals(decoded));
    });

    test('discoveryResponse round-trips identically', () {
      final raw = vectors['discoveryResponse'] as Map<String, dynamic>;
      final bytes = utf8.encode(jsonEncode(raw));
      final decoded = DiscoveryPacket.decode(bytes);
      expect(decoded.type, equals(DiscoveryPacketType.response));
      expect(decoded.certFp, equals(raw['certFp']));
      expect(decoded.macAddress, equals(raw['macAddress']));
      expect(decoded.capabilities, equals(raw['capabilities']));
      expect(DiscoveryPacket.decode(decoded.encode()), equals(decoded));
    });

    test('pairingQr parses and matches expected multi-IP fields', () {
      final qr = vectors['pairingQr'] as Map<String, dynamic>;
      final uri = qr['uri'] as String;
      final expected = qr['expected'] as Map<String, dynamic>;
      final parsed = PairingQrPayload.parse(uri);

      expect(parsed.version, equals(expected['version']));
      expect(parsed.deviceId, equals(expected['deviceId']));
      expect(parsed.deviceName, equals(expected['deviceName']));
      expect(parsed.ips, equals(List<String>.from(expected['ips'] as List)));
      expect(parsed.port, equals(expected['port']));
      expect(parsed.certFp, equals(expected['certFp']));
      expect(parsed.nonce, equals(expected['nonce']));
      expect(parsed.pin, equals(expected['pin']));
      expect(PairingQrPayload.parse(parsed.toUri()), equals(parsed));
    });

    test('wireEnvelopes round-trip identically', () {
      final list = vectors['wireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('hmacPairingProof matches canonical hex digest', () {
      final v = vectors['hmacPairingProof'] as Map<String, dynamic>;
      final actual = HmacVerifier.computePairingProof(
        pin: v['pin'] as String,
        nonce: v['nonce'] as String,
        clientCertFp: v['clientCertFp'] as String,
        serverCertFp: v['serverCertFp'] as String,
        clientDeviceId: v['clientDeviceId'] as String,
      );
      expect(actual, equals(v['expectedProofHex']));
      expect(
        HmacVerifier.verifyPairingProof(
          providedProof: actual,
          pin: v['pin'] as String,
          nonce: v['nonce'] as String,
          clientCertFp: v['clientCertFp'] as String,
          serverCertFp: v['serverCertFp'] as String,
          clientDeviceId: v['clientDeviceId'] as String,
        ),
        isTrue,
      );
    });

    test('udpInputMac matches canonical message and hex digest', () {
      final v = vectors['udpInputMac'] as Map<String, dynamic>;
      final kind = UdpInputKind.tryParse(v['kind'] as String);
      expect(kind, isNotNull);

      final msg = UdpInputPacket.signatureMessage(
        senderDeviceId: v['senderDeviceId'] as String,
        sessionId: v['sessionId'] as String,
        seq: v['seq'] as int,
        kind: kind!,
        dx: v['dx'] as int,
        dy: v['dy'] as int,
      );
      expect(msg, equals(v['expectedMessage']));

      final mac = UdpInputPacket.computeMac(
        authToken: v['authToken'] as String,
        senderDeviceId: v['senderDeviceId'] as String,
        sessionId: v['sessionId'] as String,
        seq: v['seq'] as int,
        kind: kind,
        dx: v['dx'] as int,
        dy: v['dy'] as int,
      );
      expect(mac, equals(v['expectedMacHex']));
    });

    test('rejects all invalid IPv4 strings and QR URIs', () {
      final invalidIps = List<String>.from(vectors['invalidIpv4s'] as List);
      for (final ip in invalidIps) {
        expect(ProtocolConstants.isValidIpv4(ip), isFalse, reason: 'ip="$ip"');
      }

      final invalidQrs = List<String>.from(vectors['invalidQrUris'] as List);
      for (final uri in invalidQrs) {
        expect(() => PairingQrPayload.parse(uri), throwsFormatException);
      }
    });

    test('phase2WireEnvelopes round-trip identically', () {
      final list = vectors['phase2WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('validHttpUrls and invalidHttpUrls match UrlValidator', () {
      final valid = List<String>.from(vectors['validHttpUrls'] as List);
      for (final url in valid) {
        expect(UrlValidator.isValidHttpUrl(url), isTrue, reason: url);
      }
      final invalid = List<String>.from(vectors['invalidHttpUrls'] as List);
      for (final url in invalid) {
        expect(UrlValidator.isValidHttpUrl(url), isFalse, reason: url);
      }
    });

    test('phase3WireEnvelopes round-trip identically', () {
      final list = vectors['phase3WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('pathSanitizerCases match PathSanitizer', () {
      final cases = vectors['pathSanitizerCases'] as Map<String, dynamic>;
      final valid = List<Map<String, dynamic>>.from(
        (cases['valid'] as List).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      for (final entry in valid) {
        final input = entry['input'] as String;
        final expected = entry['expected'] as String;
        expect(
          PathSanitizer.sanitizeFileName(input),
          equals(expected),
          reason: 'input="$input"',
        );
      }

      final invalid = List<String>.from(cases['invalid'] as List);
      for (final input in invalid) {
        expect(
          () => PathSanitizer.sanitizeFileName(input),
          throwsFormatException,
          reason: 'input="$input"',
        );
      }
    });

    test('phase4WireEnvelopes round-trip identically', () {
      final list = vectors['phase4WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('phase5WireEnvelopes round-trip identically', () {
      final list = vectors['phase5WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('phase6WireEnvelopes round-trip identically', () {
      final list = vectors['phase6WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('phase7WireEnvelopes round-trip identically', () {
      final list = vectors['phase7WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('otpExtractorCases match OtpExtractor', () {
      final cases = vectors['otpExtractorCases'] as Map<String, dynamic>;
      final valid = List<Map<String, dynamic>>.from(
        (cases['valid'] as List).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      for (final entry in valid) {
        final input = entry['input'] as String;
        final extracted = OtpExtractor.extract(input);
        expect(extracted, isNotNull, reason: 'input="$input"');
        expect(extracted!.rawCode, equals(entry['rawCode']));
        expect(extracted.formattedCode, equals(entry['formattedCode']));
        expect(
          extracted.toString(),
          isNot(contains(entry['rawCode'] as String)),
        );
      }

      final ignored = List<String>.from(cases['ignored'] as List);
      for (final input in ignored) {
        expect(OtpExtractor.extract(input), isNull, reason: 'input="$input"');
      }
    });

    test('phase8WireEnvelopes round-trip identically', () {
      final list = vectors['phase8WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('phase9WireEnvelopes round-trip identically', () {
      final list = vectors['phase9WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
    });

    test('phase10WireEnvelopes and UdpMicPacket match golden vectors', () {
      final list = vectors['phase10WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }

      Uint8List hexToBytes(String hexStr) {
        final out = Uint8List(hexStr.length ~/ 2);
        for (var i = 0; i < out.length; i++) {
          out[i] = int.parse(hexStr.substring(i * 2, i * 2 + 2), radix: 16);
        }
        return out;
      }

      String bytesToHex(Uint8List bytes) =>
          bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

      final micVec = vectors['phase10UdpMicVector'] as Map<String, dynamic>;
      final authToken = micVec['authToken'] as String;
      final deviceId = micVec['deviceId'] as String;
      final sessionId = micVec['sessionId'] as String;
      final seq = micVec['seq'] as int;
      final sampleRate = micVec['sampleRate'] as int;
      final pcmLe = hexToBytes(micVec['pcmHex'] as String);
      final expectedHex = micVec['expectedPacketHex'] as String;

      final pkt = UdpMicPacket.sign(
        authToken: authToken,
        deviceId: deviceId,
        sessionId: sessionId,
        seq: seq,
        sampleRate: sampleRate,
        pcmLe: pcmLe,
      );
      expect(pkt, isNotNull);
      final encoded = pkt!.encode();
      expect(encoded, isNotNull);
      expect(bytesToHex(encoded!), equals(expectedHex));
      expect(pkt.toString(), isNot(contains(sessionId)));

      final decoded = UdpMicPacket.decode(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.verifyMac(authToken), isTrue);
      expect(decoded.verifyMac('wrong_token'), isFalse);

      final tampered = Uint8List.fromList(encoded);
      tampered[tampered.length - 1] ^= 0x01;
      final decodedTampered = UdpMicPacket.decode(tampered);
      expect(decodedTampered, isNotNull);
      expect(decodedTampered!.verifyMac(authToken), isFalse);
    });

    test('v22WireEnvelopes round-trip and screen_wake parses', () {
      final list = vectors['v22WireEnvelopes'] as List<dynamic>;
      for (final item in list) {
        final rawJson = jsonEncode(item);
        final decoded = WireEnvelope.decode(rawJson);
        expect(WireEnvelope.decode(decoded.encode()), equals(decoded));
      }
      expect(
        MovieHotkey.tryParse('screen_wake'),
        equals(MovieHotkey.screenWake),
      );
    });
  });
}
