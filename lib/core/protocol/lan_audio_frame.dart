import 'dart:typed_data';

import 'protocol_constants.dart';

/// Framed binary stereo 16-bit LE PCM packet for v2.1 Private Listening
/// (`PC Audio -> Phone` over pinned TLS 1.3 `GET /api/v1/audio/listen`).
///
/// Big-endian 12-byte header:
/// - `[0..4]` magic `"LBA1"`
/// - `[4..8]` `seq: u32` (`>= 1`)
/// - `[8..10]` `pcmLen: u16` (`4..=15360`, multiple of 4; `0` allowed when silent flag set)
/// - `[10..12]` `flags: u16` (bit 0 = silent)
/// - `[12..12+pcmLen]` interleaved stereo signed 16-bit LE PCM bytes
final class LanAudioFrame {
  static const List<int> magic = [0x4C, 0x42, 0x41, 0x31]; // "LBA1"
  static const int headerLength = 12;
  static const int flagSilent = 0x0001;

  final int seq;
  final int flags;
  final Uint8List pcmBytes;

  const LanAudioFrame({
    required this.seq,
    required this.flags,
    required this.pcmBytes,
  });

  bool get isSilent => (flags & flagSilent) != 0;

  static bool validateHeader({
    required int seq,
    required int pcmLen,
    required int flags,
  }) {
    if (seq < 1 || seq > 0xFFFFFFFF) return false;
    if (pcmLen < 0 || pcmLen > ProtocolConstants.maxAudioFramePcmBytes) {
      return false;
    }
    if ((flags & flagSilent) != 0 && pcmLen == 0) return true;
    return pcmLen >= 4 && pcmLen % 4 == 0;
  }

  /// Encodes this frame into its canonical big-endian wire representation.
  Uint8List encode() {
    if (!validateHeader(seq: seq, pcmLen: pcmBytes.length, flags: flags)) {
      throw const FormatException('Invalid LBA1 audio frame header or payload.');
    }
    final out = Uint8List(headerLength + pcmBytes.length);
    final bd = ByteData.sublistView(out);
    out[0] = magic[0];
    out[1] = magic[1];
    out[2] = magic[2];
    out[3] = magic[3];
    bd.setUint32(4, seq, Endian.big);
    bd.setUint16(8, pcmBytes.length, Endian.big);
    bd.setUint16(10, flags, Endian.big);
    out.setRange(headerLength, headerLength + pcmBytes.length, pcmBytes);
    return out;
  }

  /// Strictly decodes a single complete `LBA1` frame buffer.
  static LanAudioFrame decode(Uint8List bytes) {
    if (bytes.length < headerLength) {
      throw const FormatException('Truncated LBA1 audio frame.');
    }
    if (bytes[0] != magic[0] ||
        bytes[1] != magic[1] ||
        bytes[2] != magic[2] ||
        bytes[3] != magic[3]) {
      throw const FormatException('Invalid LBA1 magic header.');
    }
    final bd = ByteData.sublistView(bytes);
    final seq = bd.getUint32(4, Endian.big);
    final pcmLen = bd.getUint16(8, Endian.big);
    final flags = bd.getUint16(10, Endian.big);
    if (!validateHeader(seq: seq, pcmLen: pcmLen, flags: flags)) {
      throw const FormatException('Invalid LBA1 frame bounds or alignment.');
    }
    final expected = headerLength + pcmLen;
    if (bytes.length != expected) {
      throw const FormatException('LBA1 frame length mismatch.');
    }
    return LanAudioFrame(
      seq: seq,
      flags: flags,
      pcmBytes: Uint8List.fromList(bytes.sublist(headerLength, expected)),
    );
  }
}

/// Incremental streaming parser for `LBA1` frames split across arbitrary TCP chunks.
final class LanAudioFrameParser {
  static const int _maxBufferBytes =
      LanAudioFrame.headerLength + ProtocolConstants.maxAudioFramePcmBytes * 4;

  final List<int> _buffer = [];

  /// Appends [chunk] and returns all complete decoded [LanAudioFrame]s.
  /// Throws [FormatException] on invalid magic or malformed header bounds.
  List<LanAudioFrame> addChunk(List<int> chunk) {
    if (_buffer.length + chunk.length > _maxBufferBytes) {
      _buffer.clear();
      throw const FormatException('LBA1 audio stream buffer overflow.');
    }
    _buffer.addAll(chunk);
    final frames = <LanAudioFrame>[];
    var offset = 0;

    while (_buffer.length - offset >= LanAudioFrame.headerLength) {
      if (_buffer[offset] != LanAudioFrame.magic[0] ||
          _buffer[offset + 1] != LanAudioFrame.magic[1] ||
          _buffer[offset + 2] != LanAudioFrame.magic[2] ||
          _buffer[offset + 3] != LanAudioFrame.magic[3]) {
        _buffer.clear();
        throw const FormatException('Invalid LBA1 magic header in stream.');
      }

      final headerBytes = Uint8List.fromList(
        _buffer.sublist(offset, offset + LanAudioFrame.headerLength),
      );
      final bd = ByteData.sublistView(headerBytes);
      final seq = bd.getUint32(4, Endian.big);
      final pcmLen = bd.getUint16(8, Endian.big);
      final flags = bd.getUint16(10, Endian.big);

      if (!LanAudioFrame.validateHeader(
        seq: seq,
        pcmLen: pcmLen,
        flags: flags,
      )) {
        _buffer.clear();
        throw const FormatException('Invalid LBA1 frame header in stream.');
      }

      final totalLen = LanAudioFrame.headerLength + pcmLen;
      if (_buffer.length - offset < totalLen) {
        break;
      }

      final pcm = Uint8List.fromList(
        _buffer.sublist(
          offset + LanAudioFrame.headerLength,
          offset + totalLen,
        ),
      );
      frames.add(LanAudioFrame(seq: seq, flags: flags, pcmBytes: pcm));
      offset += totalLen;
    }

    if (offset > 0) {
      _buffer.removeRange(0, offset);
    }
    return frames;
  }

  void reset() => _buffer.clear();
}
