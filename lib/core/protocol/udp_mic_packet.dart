import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'protocol_constants.dart';

/// Authenticated binary UDP PCM audio packet for Phase 10 (`v2.0`) LAN Mic.
///
/// Mirrors `windows-pc/src-tauri/src/core/protocol/udp_mic.rs` byte-for-byte.
final class UdpMicPacket {
  static const List<int> magic = [0x4C, 0x42, 0x4D, 0x31]; // "LBM1"
  static const int headerLen = 17;
  static const int macLen = 32;
  static const int maxIdLen = 64;
  static const int maxPcmPayloadBytes = 1200;

  final int seq;
  final int sampleRate;
  final String deviceId;
  final String sessionId;
  final Uint8List pcmLe;
  final Uint8List mac;

  const UdpMicPacket({
    required this.seq,
    required this.sampleRate,
    required this.deviceId,
    required this.sessionId,
    required this.pcmLe,
    required this.mac,
  });

  static bool isValidSampleRate(int sampleRate) =>
      sampleRate == 16000 || sampleRate == 48000;

  /// Signs and constructs a new [UdpMicPacket], returning `null` if bounds fail.
  static UdpMicPacket? sign({
    required String authToken,
    required String deviceId,
    required String sessionId,
    required int seq,
    required int sampleRate,
    required Uint8List pcmLe,
  }) {
    final devBytes = utf8.encode(deviceId);
    final sessBytes = utf8.encode(sessionId);
    if (authToken.isEmpty ||
        seq < 1 ||
        seq > 0xFFFFFFFF ||
        !isValidSampleRate(sampleRate) ||
        devBytes.isEmpty ||
        devBytes.length > maxIdLen ||
        sessBytes.isEmpty ||
        sessBytes.length > maxIdLen ||
        pcmLe.length < 2 ||
        pcmLe.length > maxPcmPayloadBytes ||
        pcmLe.length.isOdd) {
      return null;
    }

    final body = _encodeBody(seq, sampleRate, devBytes, sessBytes, pcmLe);
    if (body == null) return null;
    final digest = _computeMac(authToken, body);
    return UdpMicPacket(
      seq: seq,
      sampleRate: sampleRate,
      deviceId: deviceId,
      sessionId: sessionId,
      pcmLe: Uint8List.fromList(pcmLe),
      mac: digest,
    );
  }

  /// Encodes header, payload, and trailing 32-byte HMAC-SHA256 to raw bytes.
  Uint8List? encode() {
    final devBytes = utf8.encode(deviceId);
    final sessBytes = utf8.encode(sessionId);
    if (seq < 1 ||
        seq > 0xFFFFFFFF ||
        !isValidSampleRate(sampleRate) ||
        devBytes.isEmpty ||
        devBytes.length > maxIdLen ||
        sessBytes.isEmpty ||
        sessBytes.length > maxIdLen ||
        pcmLe.length < 2 ||
        pcmLe.length > maxPcmPayloadBytes ||
        pcmLe.length.isOdd ||
        mac.length != macLen) {
      return null;
    }
    final body = _encodeBody(seq, sampleRate, devBytes, sessBytes, pcmLe);
    if (body == null) return null;
    final total = body.length + macLen;
    if (total > ProtocolConstants.maxMicUdpPacketBytes) return null;
    final out = Uint8List(total);
    out.setRange(0, body.length, body);
    out.setRange(body.length, total, mac);
    return out;
  }

  /// Strictly decodes raw bytes into a [UdpMicPacket] without verifying HMAC.
  static UdpMicPacket? decode(Uint8List bytes) {
    if (bytes.length < headerLen + macLen ||
        bytes.length > ProtocolConstants.maxMicUdpPacketBytes) {
      return null;
    }
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != magic[i]) return null;
    }
    final bd = ByteData.sublistView(bytes);
    final seq = bd.getUint32(4, Endian.big);
    if (seq < 1) return null;
    final sampleRate = bd.getUint32(8, Endian.big);
    if (!isValidSampleRate(sampleRate)) return null;
    final flags = bytes[12];
    if (flags != 0) return null;

    final devLen = bytes[13];
    final sessLen = bytes[14];
    final pcmLen = bd.getUint16(15, Endian.big);
    if (devLen == 0 ||
        devLen > maxIdLen ||
        sessLen == 0 ||
        sessLen > maxIdLen ||
        pcmLen < 2 ||
        pcmLen > maxPcmPayloadBytes ||
        pcmLen.isOdd) {
      return null;
    }

    final expectedLen = headerLen + devLen + sessLen + pcmLen + macLen;
    if (bytes.length != expectedLen) return null;

    final devStart = headerLen;
    final devEnd = devStart + devLen;
    final sessEnd = devEnd + sessLen;
    final pcmEnd = sessEnd + pcmLen;

    try {
      final deviceId = utf8.decode(
        bytes.sublist(devStart, devEnd),
        allowMalformed: false,
      );
      final sessionId = utf8.decode(
        bytes.sublist(devEnd, sessEnd),
        allowMalformed: false,
      );
      if (deviceId.isEmpty || sessionId.isEmpty) return null;
      return UdpMicPacket(
        seq: seq,
        sampleRate: sampleRate,
        deviceId: deviceId,
        sessionId: sessionId,
        pcmLe: Uint8List.fromList(bytes.sublist(sessEnd, pcmEnd)),
        mac: Uint8List.fromList(bytes.sublist(pcmEnd, expectedLen)),
      );
    } on FormatException {
      return null;
    }
  }

  /// Verifies the trailing 32-byte HMAC-SHA256 in constant time.
  bool verifyMac(String authToken) {
    if (authToken.isEmpty || mac.length != macLen) return false;
    final devBytes = utf8.encode(deviceId);
    final sessBytes = utf8.encode(sessionId);
    final body = _encodeBody(seq, sampleRate, devBytes, sessBytes, pcmLe);
    if (body == null) return false;
    final expected = _computeMac(authToken, body);
    var diff = 0;
    for (var i = 0; i < macLen; i++) {
      diff |= mac[i] ^ expected[i];
    }
    return diff == 0;
  }

  @override
  String toString() =>
      'UdpMicPacket(seq: $seq, sampleRate: $sampleRate, deviceId: $deviceId, '
      'sessionId: [REDACTED], pcmBytes: ${pcmLe.length}, mac: [REDACTED])';

  static Uint8List? _encodeBody(
    int seq,
    int sampleRate,
    List<int> devBytes,
    List<int> sessBytes,
    Uint8List pcmLe,
  ) {
    final totalBody =
        headerLen + devBytes.length + sessBytes.length + pcmLe.length;
    if (totalBody + macLen > ProtocolConstants.maxMicUdpPacketBytes) {
      return null;
    }
    final out = Uint8List(totalBody);
    final bd = ByteData.sublistView(out);
    for (var i = 0; i < 4; i++) {
      out[i] = magic[i];
    }
    bd.setUint32(4, seq, Endian.big);
    bd.setUint32(8, sampleRate, Endian.big);
    out[12] = 0; // flags: mono 16-bit LE
    out[13] = devBytes.length;
    out[14] = sessBytes.length;
    bd.setUint16(15, pcmLe.length, Endian.big);
    var offset = headerLen;
    out.setRange(offset, offset + devBytes.length, devBytes);
    offset += devBytes.length;
    out.setRange(offset, offset + sessBytes.length, sessBytes);
    offset += sessBytes.length;
    out.setRange(offset, offset + pcmLe.length, pcmLe);
    return out;
  }

  static Uint8List _computeMac(String authToken, Uint8List body) {
    final hmac = Hmac(sha256, utf8.encode(authToken));
    final digest = hmac.convert(body);
    return Uint8List.fromList(digest.bytes);
  }
}
