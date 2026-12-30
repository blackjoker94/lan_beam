import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/security/url_validator.dart';

void main() {
  group('UrlValidator.parseValidHttpUrl', () {
    test('accepts standard https and http URLs with paths and queries', () {
      final https = UrlValidator.parseValidHttpUrl(
        'https://github.com/blackjoker94/lan_beam?tab=readme#phase2',
      );
      final http = UrlValidator.parseValidHttpUrl('http://192.168.1.15:8080/');

      expect(https, isNotNull);
      expect(https!.scheme, equals('https'));
      expect(https.host, equals('github.com'));

      expect(http, isNotNull);
      expect(http!.scheme, equals('http'));
      expect(http.port, equals(8080));
    });

    test('blocks dangerous schemes such as file, javascript, data, ftp, mailto, and lanbeam', () {
      const blocked = [
        'file:///C:/Windows/System32/cmd.exe',
        'javascript:alert(1)',
        'data:text/html,<script>alert(1)</script>',
        'ftp://example.com/file.zip',
        'mailto:test@example.com',
        'lanbeam://pair?v=1',
      ];

      for (final raw in blocked) {
        expect(UrlValidator.parseValidHttpUrl(raw), isNull, reason: raw);
        expect(UrlValidator.isValidHttpUrl(raw), isFalse, reason: raw);
      }
    });

    test('blocks empty host, malformed host, and invalid port', () {
      const invalid = [
        '',
        '   ',
        'https://',
        'https:///path',
        'https://.example.com',
        'https://example..com',
        'https://example.com:0',
        'https://example.com:99999',
      ];

      for (final raw in invalid) {
        expect(UrlValidator.parseValidHttpUrl(raw), isNull, reason: raw);
      }
    });

    test('blocks credentialed and empty-userinfo phishing URLs', () {
      expect(
        UrlValidator.parseValidHttpUrl('https://google.com@evil.example/login'),
        isNull,
      );
      expect(
        UrlValidator.parseValidHttpUrl('https://@evil.example/login'),
        isNull,
      );
    });

    test('blocks control characters, C1 controls, internal whitespace, and backslashes', () {
      const invalid = [
        'https://example.com/a\nb',
        'https://example.com/a\tb',
        'https://example.com/\u0085path',
        'https://example.com/\u009Fpath',
        'https://example.com/has space',
        r'https://example.com\evil',
      ];

      for (final raw in invalid) {
        expect(UrlValidator.parseValidHttpUrl(raw), isNull, reason: raw);
      }
    });

    test('blocks URLs exceeding max length (4096 chars)', () {
      final tooLong = 'https://example.com/${'a' * 4100}';
      expect(UrlValidator.parseValidHttpUrl(tooLong), isNull);
    });
  });

  group('UrlValidator.extractFirstHttpUrl', () {
    test('extracts clean URL from YouTube share snippet and strips trailing punctuation', () {
      final extracted = UrlValidator.extractFirstHttpUrl(
        'Watch this! https://youtu.be/dQw4w9WgXcQ?si=abc123.',
      );

      expect(
        extracted.toString(),
        equals('https://youtu.be/dQw4w9WgXcQ?si=abc123'),
      );
    });

    test('preserves balanced parentheses in Wikipedia-style URLs', () {
      final extracted = UrlValidator.extractFirstHttpUrl(
        'Check https://en.wikipedia.org/wiki/Dart_(programming_language).',
      );

      expect(
        extracted.toString(),
        equals('https://en.wikipedia.org/wiki/Dart_(programming_language)'),
      );
    });

    test('returns null when shared text contains only non-http schemes', () {
      expect(
        UrlValidator.extractFirstHttpUrl('Try javascript:alert(1) or file:///a'),
        isNull,
      );
    });
  });
}
