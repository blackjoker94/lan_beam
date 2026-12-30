import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/features/capture/data/datasource/multipart_frame_parser.dart';

void main() {
  test('MultipartFrameParser extracts complete frames across arbitrary chunk splits', () {
    final parser = MultipartFrameParser(boundary: 'lanbeamframe');
    final f1 = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x01, 0x02]);
    final f2 = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x03, 0x04, 0x05]);

    final raw = <int>[
      ...ascii.encode(
        '--lanbeamframe\r\nContent-Type: image/png\r\nContent-Length: ${f1.length}\r\n\r\n',
      ),
      ...f1,
      ...ascii.encode(
        '\r\n--lanbeamframe\r\nContent-Type: image/png\r\nContent-Length: ${f2.length}\r\n\r\n',
      ),
      ...f2,
      ...ascii.encode('\r\n'),
    ];

    final out = <Uint8List>[];
    for (var i = 0; i < raw.length; i += 7) {
      final end = (i + 7 < raw.length) ? i + 7 : raw.length;
      out.addAll(parser.addChunk(raw.sublist(i, end)));
    }

    expect(out.length, equals(2));
    expect(out[0], equals(f1));
    expect(out[1], equals(f2));
  });
}
