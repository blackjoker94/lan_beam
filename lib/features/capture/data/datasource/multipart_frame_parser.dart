import 'dart:convert';
import 'dart:typed_data';

/// Incremental parser for `multipart/x-mixed-replace; boundary=lanbeamframe`
/// PNG streams delivered by `GET /api/v1/capture/peek`.
final class MultipartFrameParser {
  final List<int> _boundaryBytes;
  final List<int> _buffer = <int>[];
  static const int _maxBufferBytes = 8 * 1024 * 1024;

  MultipartFrameParser({String boundary = 'lanbeamframe'})
    : _boundaryBytes = ascii.encode('--$boundary');

  /// Feeds raw bytes from the HTTP response stream and returns all complete
  /// frame payloads extracted so far.
  List<Uint8List> addChunk(List<int> chunk) {
    final frames = <Uint8List>[];
    if (_buffer.length + chunk.length > _maxBufferBytes) {
      _buffer.clear();
    }
    _buffer.addAll(chunk);

    while (true) {
      final startIdx = _indexOf(_buffer, _boundaryBytes, 0);
      if (startIdx < 0) {
        if (_buffer.length > _boundaryBytes.length) {
          _buffer.removeRange(0, _buffer.length - _boundaryBytes.length);
        }
        break;
      }

      // Advance past `--boundary\r\n`
      var headerStart = startIdx + _boundaryBytes.length;
      if (headerStart + 2 > _buffer.length) break;
      if (_buffer[headerStart] == 0x0D && _buffer[headerStart + 1] == 0x0A) {
        headerStart += 2;
      } else if (_buffer[headerStart] == 0x0A) {
        headerStart += 1;
      } else if (_buffer[headerStart] == 0x2D &&
          _buffer[headerStart + 1] == 0x2D) {
        // Closing boundary `--boundary--`
        _buffer.removeRange(0, headerStart + 2);
        break;
      } else {
        _buffer.removeRange(0, headerStart);
        continue;
      }

      // Locate end of part headers (`\r\n\r\n`)
      const headerSep = [0x0D, 0x0A, 0x0D, 0x0A];
      final sepIdx = _indexOf(_buffer, headerSep, headerStart);
      if (sepIdx < 0) {
        if (startIdx > 0) _buffer.removeRange(0, startIdx);
        break;
      }

      final headersStr = ascii.decode(
        _buffer.sublist(headerStart, sepIdx),
        allowInvalid: true,
      );
      final bodyStart = sepIdx + headerSep.length;
      final contentLen = _parseContentLength(headersStr);

      if (contentLen != null) {
        if (contentLen < 0 || bodyStart + contentLen > _buffer.length) {
          if (startIdx > 0) _buffer.removeRange(0, startIdx);
          break;
        }
        frames.add(
          Uint8List.fromList(
            _buffer.sublist(bodyStart, bodyStart + contentLen),
          ),
        );
        var nextPos = bodyStart + contentLen;
        if (nextPos + 2 <= _buffer.length &&
            _buffer[nextPos] == 0x0D &&
            _buffer[nextPos + 1] == 0x0A) {
          nextPos += 2;
        }
        _buffer.removeRange(0, nextPos);
      } else {
        final nextBoundary = _indexOf(_buffer, _boundaryBytes, bodyStart);
        if (nextBoundary < 0) {
          if (startIdx > 0) _buffer.removeRange(0, startIdx);
          break;
        }
        var bodyEnd = nextBoundary;
        if (bodyEnd >= 2 &&
            _buffer[bodyEnd - 2] == 0x0D &&
            _buffer[bodyEnd - 1] == 0x0A) {
          bodyEnd -= 2;
        }
        if (bodyEnd > bodyStart) {
          frames.add(Uint8List.fromList(_buffer.sublist(bodyStart, bodyEnd)));
        }
        _buffer.removeRange(0, nextBoundary);
      }
    }

    return frames;
  }

  void reset() => _buffer.clear();

  static int? _parseContentLength(String headers) {
    for (final line in headers.split('\n')) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final key = line.substring(0, idx).trim().toLowerCase();
      if (key == 'content-length') {
        return int.tryParse(line.substring(idx + 1).trim());
      }
    }
    return null;
  }

  static int _indexOf(List<int> haystack, List<int> needle, int start) {
    final limit = haystack.length - needle.length;
    for (var i = start; i <= limit; i++) {
      var matched = true;
      for (var j = 0; j < needle.length; j++) {
        if (haystack[i + j] != needle[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    return -1;
  }
}
