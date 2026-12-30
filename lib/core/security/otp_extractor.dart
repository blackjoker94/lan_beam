/// Pure-Dart OTP / 2FA verification code extracted from a mirrored notification.
///
/// Security invariant: [toString] redacts the code so secrets never leak to logs.
final class ExtractedOtp {
  final String rawCode;
  final String formattedCode;

  const ExtractedOtp({
    required this.rawCode,
    required this.formattedCode,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExtractedOtp &&
          other.rawCode == rawCode &&
          other.formattedCode == formattedCode;

  @override
  int get hashCode => Object.hash(rawCode, formattedCode);

  @override
  String toString() => 'ExtractedOtp(code: [REDACTED])';
}

/// High-precision pure-Dart extractor for 4–8 digit OTP / 2FA codes.
///
/// Requires explicit OTP/verification context keywords (or `<#>` / `G-` SMS
/// retriever prefixes) so phone numbers, prices, URLs, and dates are ignored.
abstract final class OtpExtractor {
  static final RegExp _rawCodeRegex = RegExp(r'^\d{4,8}$');
  static final RegExp _googlePrefixRegex = RegExp(r'\bG-(\d{6})\b');
  static final RegExp _urlRegex = RegExp(r'https?://\S+', caseSensitive: false);
  static final RegExp _candidateRegex = RegExp(
    r'(?<![\d$€£¥+\-/])(\d{3,4}[\s-]\d{3,4}|\d{4,8})(?![\d])',
  );
  static final RegExp _contextKeywordRegex = RegExp(
    r'(?:\botp\b|\bcode\b|\bverification\b|\bverify\b|\bpasscode\b|\bpin\b|\b2fa\b|one[- ]time|\blogin\b|sign[- ]in|\bsecurity\b|\bconfirm\b|\bauth\b|\btoken\b|كود|رمز|تحقق|<#>)',
    caseSensitive: false,
  );
  static final RegExp _yearRegex = RegExp(r'^(19|20)\d{2}$');

  /// Validates that [raw] is strictly 4–8 ASCII digits.
  static bool isValidRawCode(String raw) => _rawCodeRegex.hasMatch(raw.trim());

  /// Formats a raw digit string for human-friendly display.
  static String formatCode(String raw) {
    final digits = raw.trim();
    if (digits.length == 6) {
      return '${digits.substring(0, 3)} ${digits.substring(3)}';
    }
    if (digits.length == 8) {
      return '${digits.substring(0, 4)} ${digits.substring(4)}';
    }
    return digits;
  }

  /// Extracts an [ExtractedOtp] from [text], or `null` when no confident OTP
  /// code is found.
  static ExtractedOtp? extract(String text) {
    if (text.trim().isEmpty) return null;

    // Strip URLs so path IDs or query tokens don't masquerade as OTPs.
    final sanitized = text.replaceAll(_urlRegex, ' ');

    final gMatch = _googlePrefixRegex.firstMatch(sanitized);
    if (gMatch != null) {
      final raw = gMatch.group(1)!;
      return ExtractedOtp(rawCode: raw, formattedCode: formatCode(raw));
    }

    if (!_contextKeywordRegex.hasMatch(sanitized)) {
      return null;
    }

    for (final match in _candidateRegex.allMatches(sanitized)) {
      final token = match.group(1)!;
      final digits = token.replaceAll(RegExp(r'[\s-]'), '');
      if (!_rawCodeRegex.hasMatch(digits)) continue;

      // Reject probable currency amounts immediately preceded by a symbol.
      if (match.start > 0) {
        final prevChar = sanitized[match.start - 1];
        if (prevChar == r'$' || prevChar == '€' || prevChar == '£' || prevChar == '¥') {
          continue;
        }
      }

      // Reject standalone years (1900..2099) unless directly preceded by an OTP label.
      if (digits.length == 4 && _yearRegex.hasMatch(digits)) {
        final prefixStart = match.start > 16 ? match.start - 16 : 0;
        final prefix = sanitized.substring(prefixStart, match.start);
        if (!_contextKeywordRegex.hasMatch(prefix)) {
          continue;
        }
      }

      return ExtractedOtp(rawCode: digits, formattedCode: formatCode(digits));
    }

    return null;
  }
}
