import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/utils/byte_formatter.dart';

void main() {
  test('formats byte sizes cleanly across units', () {
    expect(ByteFormatter.formatBytes(0), equals('0 B'));
    expect(ByteFormatter.formatBytes(512), equals('512 B'));
    expect(ByteFormatter.formatBytes(1536), equals('1.5 KB'));
    expect(ByteFormatter.formatBytes(1024 * 1024 * 46), equals('46.0 MB'));
    expect(ByteFormatter.formatBytes(1024 * 1024 * 250), equals('250 MB'));
  });

  test('formats speed and ETA concisely', () {
    expect(ByteFormatter.formatSpeed(0), equals('0 B/s'));
    expect(ByteFormatter.formatSpeed(1024 * 1024 * 94), equals('94.0 MB/s'));
    expect(ByteFormatter.formatEta(null), equals(''));
    expect(ByteFormatter.formatEta(0), equals('<1s left'));
    expect(ByteFormatter.formatEta(12), equals('~12s left'));
    expect(ByteFormatter.formatEta(125), equals('~2m 5s left'));
  });

  test('infers MIME types from common extensions', () {
    expect(
      ByteFormatter.inferMimeTypeFromName('app-release.apk'),
      equals('application/vnd.android.package-archive'),
    );
    expect(ByteFormatter.inferMimeTypeFromName('movie.MP4'), equals('video/mp4'));
    expect(ByteFormatter.inferMimeTypeFromName('photo.jpg'), equals('image/jpeg'));
    expect(
      ByteFormatter.inferMimeTypeFromName('archive.unknown'),
      equals('application/octet-stream'),
    );
  });
}
