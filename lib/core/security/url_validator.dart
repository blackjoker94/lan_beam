import '../protocol/protocol_constants.dart';

/// Strict allowlist validator for external HTTP/HTTPS URLs.
///
/// Pure Dart — zero Flutter imports. Blocks `file://`, `javascript:`, `data:`,
/// `ftp:`, `mailto:`, `lanbeam://`, credentialed phishing URLs (`user@host`),
/// control characters, backslashes, and oversized inputs.
abstract final class UrlValidator {
  static final RegExp _httpUrlCandidateRegex = RegExp(
    r'https?://[^\s<>"{}|\\^`]+',
    caseSensitive: false,
  );

  static const Set<String> _trailingTrimChars = {
    '.',
    ',',
    ';',
    ':',
    '!',
    '?',
    "'",
    '"',
    ']',
    ')',
    '}',
  };

  /// Parses [raw] into a validated `http` or `https` [Uri], or returns `null`.
  static Uri? parseValidHttpUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > ProtocolConstants.maxUrlLength) {
      return null;
    }

    if (trimmed.contains(r'\')) return null;

    for (var i = 0; i < trimmed.length; i++) {
      final code = trimmed.codeUnitAt(i);
      if (code <= 0x20 || code == 0x7F || (code >= 0x80 && code <= 0x9F)) {
        return null;
      }
    }

    // Reject any '@' in the raw authority segment to block empty-userinfo
    // phishing tricks like `https://@evil.com`.
    final schemeEnd = trimmed.indexOf('://');
    if (schemeEnd == -1) {
      return null;
    }
    final authorityStart = schemeEnd + 3;
    var authorityEnd = trimmed.length;
    for (var i = authorityStart; i < trimmed.length; i++) {
      final ch = trimmed[i];
      if (ch == '/' || ch == '?' || ch == '#') {
        authorityEnd = i;
        break;
      }
    }
    final rawAuthority = trimmed.substring(authorityStart, authorityEnd);
    if (rawAuthority.contains('@')) {
      return null;
    }

    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || !parsed.hasScheme || !parsed.hasAuthority) {
      return null;
    }

    final scheme = parsed.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return null;
    }

    if (parsed.userInfo.isNotEmpty) {
      return null;
    }

    final host = parsed.host;
    if (host.isEmpty ||
        host.startsWith('.') ||
        host.endsWith('.') ||
        host.contains('..')) {
      return null;
    }

    for (var i = 0; i < host.length; i++) {
      final code = host.codeUnitAt(i);
      if (code <= 0x20 || code == 0x7F || (code >= 0x80 && code <= 0x9F)) {
        return null;
      }
    }

    if (parsed.hasPort && !ProtocolConstants.isValidPort(parsed.port)) {
      return null;
    }

    return parsed;
  }

  /// Returns `true` if [raw] is a strictly validated `http`/`https` URL.
  static bool isValidHttpUrl(String raw) => parseValidHttpUrl(raw) != null;

  /// Extracts and validates the first `http`/`https` URL inside freeform text
  /// (for example Android Share Sheet text from YouTube or Brave).
  static Uri? extractFirstHttpUrl(String text) {
    if (text.trim().isEmpty) return null;

    for (final match in _httpUrlCandidateRegex.allMatches(text)) {
      var candidate = match.group(0);
      if (candidate == null || candidate.isEmpty) continue;

      candidate = _stripTrailingPunctuation(candidate);
      final parsed = parseValidHttpUrl(candidate);
      if (parsed != null) return parsed;
    }
    return null;
  }

  static String _stripTrailingPunctuation(String candidate) {
    var result = candidate;
    while (result.isNotEmpty) {
      final last = result[result.length - 1];
      if (!_trailingTrimChars.contains(last)) break;

      // Preserve balanced closing parentheses such as Wikipedia URLs.
      if (last == ')') {
        final opens = '('.allMatches(result).length;
        final closes = ')'.allMatches(result).length;
        if (closes <= opens) break;
      }
      if (last == ']') {
        final opens = '['.allMatches(result).length;
        final closes = ']'.allMatches(result).length;
        if (closes <= opens) break;
      }
      result = result.substring(0, result.length - 1);
    }
    return result;
  }
}
