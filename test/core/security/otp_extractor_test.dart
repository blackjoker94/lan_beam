import 'package:flutter_test/flutter_test.dart';
import 'package:lan_beam/core/security/otp_extractor.dart';

void main() {
  group('OtpExtractor', () {
    test('extracts 6-digit, split, Google G-, and Arabic OTP messages', () {
      final bank = OtpExtractor.extract(
        'Bank Alert: Your login code is 492 815. Do not share.',
      );
      expect(bank?.rawCode, '492815');
      expect(bank?.formattedCode, '492 815');
      expect(bank.toString(), isNot(contains('492815')));

      final hyphen = OtpExtractor.extract(
        'Use verification code 123-456 to sign in.',
      );
      expect(hyphen?.rawCode, '123456');
      expect(hyphen?.formattedCode, '123 456');

      final google = OtpExtractor.extract('G-654321 is your Google code.');
      expect(google?.rawCode, '654321');
      expect(google?.formattedCode, '654 321');

      final arabic = OtpExtractor.extract('رمز التحقق الخاص بك هو 8842');
      expect(arabic?.rawCode, '8842');
      expect(arabic?.formattedCode, '8842');
    });

    test('ignores unrelated numbers, prices, URLs, and years without OTP context', () {
      expect(
        OtpExtractor.extract('See you at 1234 Main Street tomorrow!'),
        isNull,
      );
      expect(
        OtpExtractor.extract('Your order total is \$1299 from Store'),
        isNull,
      );
      expect(
        OtpExtractor.extract('Check https://example.com/verify/987654 for details'),
        isNull,
      );
      expect(
        OtpExtractor.extract('Your 2026 security summary is ready.'),
        isNull,
      );
    });

    test('validates raw OTP length bounds strictly', () {
      expect(OtpExtractor.isValidRawCode('1234'), isTrue);
      expect(OtpExtractor.isValidRawCode('12345678'), isTrue);
      expect(OtpExtractor.isValidRawCode('123'), isFalse);
      expect(OtpExtractor.isValidRawCode('123456789'), isFalse);
      expect(OtpExtractor.isValidRawCode('12ab56'), isFalse);
    });
  });
}
