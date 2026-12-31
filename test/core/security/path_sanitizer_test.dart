import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/security/path_sanitizer.dart';
import 'package:path/path.dart' as p;

void main() {
  group('PathSanitizer.sanitizeFileName', () {
    test('strips POSIX and Windows directory traversal prefixes', () {
      expect(
        PathSanitizer.sanitizeFileName('../../Windows/System32/evil.exe'),
        equals('evil.exe'),
      );
      expect(
        PathSanitizer.sanitizeFileName(r'..\..\secret\notes.txt'),
        equals('notes.txt'),
      );
    });

    test('rejects empty, dot, dot-dot, and control-character filenames', () {
      const invalid = [
        '',
        '   ',
        '.',
        '..',
        '../../..',
        'bad\x00name.txt',
        'bad\nname.txt',
        'bad\u0085name.txt',
        'bad\u009Fname.txt',
      ];
      for (final raw in invalid) {
        expect(
          () => PathSanitizer.sanitizeFileName(raw),
          throwsFormatException,
          reason: 'Expected FormatException for "$raw"',
        );
      }
    });

    test('replaces NTFS forbidden characters and strips trailing dots/spaces', () {
      expect(
        PathSanitizer.sanitizeFileName('movie<4K>:2026?.mkv . .'),
        equals('movie_4K__2026_.mkv'),
      );
    });

    test('neutralizes Windows reserved device names case-insensitively', () {
      expect(PathSanitizer.sanitizeFileName('CON'), equals('_CON'));
      expect(PathSanitizer.sanitizeFileName('CON.txt'), equals('_CON.txt'));
      expect(
        PathSanitizer.sanitizeFileName('nul.tar.gz'),
        equals('_nul.tar.gz'),
      );
      expect(PathSanitizer.sanitizeFileName('com1.log'), equals('_com1.log'));
      expect(PathSanitizer.sanitizeFileName('LPT9.bin'), equals('_LPT9.bin'));
    });

    test('caps overly long filenames while preserving extension', () {
      final longName = '${'a' * 240}.mp4';
      final sanitized = PathSanitizer.sanitizeFileName(longName);

      expect(sanitized.length, lessThanOrEqualTo(180));
      expect(sanitized.endsWith('.mp4'), isTrue);
    });

    test('caps long emoji filenames without splitting UTF-16 surrogate pairs', () {
      final longEmoji = '${'📸' * 220}.jpg';
      final sanitized = PathSanitizer.sanitizeFileName(longEmoji);

      expect(sanitized.runes.length, lessThanOrEqualTo(180));
      expect(sanitized.endsWith('.jpg'), isTrue);
      // Verify no lone UTF-16 surrogates exist.
      expect(
        sanitized.runes.every((r) => r < 0xD800 || r > 0xDFFF),
        isTrue,
      );
    });
  });

  group('PathSanitizer.resolveSafeTargetPath', () {
    test('suffixes collisions checking both target and .lanbeam.part files', () {
      final existing = <String>{
        p.normalize(p.absolute('downloads/movie.mkv')),
        p.normalize(p.absolute('downloads/movie (1).mkv.lanbeam.part')),
      };

      final resolved = PathSanitizer.resolveSafeTargetPath(
        downloadRoot: 'downloads',
        rawName: 'movie.mkv',
        existsCheck: existing.contains,
      );

      expect(resolved.fileName, equals('movie (2).mkv'));
      expect(
        p.isWithin(p.normalize(p.absolute('downloads')), resolved.targetPath),
        isTrue,
      );
      expect(
        p.isWithin(p.normalize(p.absolute('downloads')), resolved.partPath),
        isTrue,
      );
    });

    test('neutralizes traversal + reserved name strictly inside downloadRoot', () {
      final root = p.normalize(p.absolute('sandbox_downloads'));
      final resolved = PathSanitizer.resolveSafeTargetPath(
        downloadRoot: root,
        rawName: '../../Windows/System32/CON.txt',
        existsCheck: (_) => false,
      );

      expect(resolved.fileName, equals('_CON.txt'));
      expect(p.isWithin(root, resolved.targetPath), isTrue);
      expect(p.dirname(resolved.targetPath), equals(root));
      expect(p.isWithin(root, resolved.partPath), isTrue);
    });
  });

  group('PathSanitizer.sanitizeRelativePath & resolveSafeRelativeTargetPath', () {
    test('sanitizes valid nested folder paths and neutralizes reserved names', () {
      expect(
        PathSanitizer.sanitizeRelativePath('Trip/Day 1/photo.jpg'),
        equals(['Trip', 'Day 1', 'photo.jpg']),
      );
      expect(
        PathSanitizer.sanitizeRelativePath(r'A\CON\file.txt'),
        equals(['A', '_CON', 'file.txt']),
      );
    });

    test('rejects traversal, absolute paths, drive prefixes, and depth > 16', () {
      const invalid = [
        '../escape/a.txt',
        '/abs/a.txt',
        r'C:\Windows\a.txt',
        'a/./b.txt',
        'a/../b.txt',
        'bad:name/a.txt',
        'd1/d2/d3/d4/d5/d6/d7/d8/d9/d10/d11/d12/d13/d14/d15/d16/d17.txt',
      ];
      for (final raw in invalid) {
        expect(
          () => PathSanitizer.sanitizeRelativePath(raw),
          throwsFormatException,
          reason: 'Expected FormatException for "$raw"',
        );
      }
    });

    test('preserves subdirectories strictly within downloadRoot with collision suffixing', () {
      final root = p.normalize(p.absolute('sandbox_folder'));
      final existing = <String>{
        p.normalize(p.join(root, 'Trip', 'Day 1', 'photo.jpg')),
      };
      final target = PathSanitizer.resolveSafeRelativeTargetPath(
        downloadRoot: root,
        rawName: 'photo.jpg',
        rawRelativePath: 'Trip/Day 1/photo.jpg',
        existsCheck: existing.contains,
      );
      expect(target.fileName, equals('photo (1).jpg'));
      expect(p.isWithin(root, target.targetPath), isTrue);
      expect(p.isWithin(root, target.partPath), isTrue);
    });
  });
}
