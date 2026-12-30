use url::Url;

use crate::core::protocol::constants::MAX_URL_LENGTH;

const TRAILING_TRIM_CHARS: &[char] = &['.', ',', ';', ':', '!', '?', '\'', '"', ']', ')', '}'];

/// Strictly validates `raw` as an `http` or `https` URL with a non-empty host.
/// Mirrors `lib/core/security/url_validator.dart` to block `file://`,
/// `javascript:`, `data:`, `ftp:`, `mailto:`, `lanbeam://`, credentialed /
/// empty-userinfo phishing URLs (`@`), control chars, C1 controls, internal
/// whitespace, backslashes, and oversized inputs.
pub fn parse_valid_http_url(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > MAX_URL_LENGTH {
        return None;
    }

    if trimmed.contains('\\') {
        return None;
    }

    for ch in trimmed.chars() {
        let code = ch as u32;
        if code <= 0x20 || code == 0x7F || (0x80..=0x9F).contains(&code) {
            return None;
        }
    }

    // Reject any '@' in the raw authority segment to block empty-userinfo
    // phishing tricks like `https://@evil.com`.
    let scheme_end = trimmed.find("://")?;
    let authority_start = scheme_end + 3;
    let rest = trimmed.get(authority_start..)?;
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let raw_authority = rest.get(..authority_end)?;
    if raw_authority.is_empty() || raw_authority.contains('@') {
        return None;
    }

    let parsed = Url::parse(trimmed).ok()?;
    let scheme = parsed.scheme();
    if scheme != "http" && scheme != "https" {
        return None;
    }

    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }

    let host = parsed.host_str()?;
    if host.is_empty() || host.starts_with('.') || host.ends_with('.') || host.contains("..") {
        return None;
    }

    for ch in host.chars() {
        let code = ch as u32;
        if code <= 0x20 || code == 0x7F || (0x80..=0x9F).contains(&code) {
            return None;
        }
    }

    if parsed.port() == Some(0) {
        return None;
    }

    Some(parsed.to_string())
}

/// Returns `true` if `raw` is a strictly validated `http://` or `https://` URL.
pub fn is_valid_http_url(raw: &str) -> bool {
    parse_valid_http_url(raw).is_some()
}

/// Extracts and validates the first `http://` or `https://` URL from freeform text.
pub fn extract_first_http_url(text: &str) -> Option<String> {
    if text.trim().is_empty() {
        return None;
    }

    for token in text.split_whitespace() {
        let lower = token.to_ascii_lowercase();
        let start = lower.find("https://").or_else(|| lower.find("http://"));
        let Some(idx) = start else {
            continue;
        };
        let Some(slice) = token.get(idx..) else {
            continue;
        };
        let trimmed = slice.trim_matches(|c| matches!(c, '<' | '>' | '"' | '{' | '|' | '^' | '`'));
        let cleaned = strip_trailing_punctuation(trimmed);
        if let Some(valid) = parse_valid_http_url(&cleaned) {
            return Some(valid);
        }
    }

    None
}

fn strip_trailing_punctuation(candidate: &str) -> String {
    let mut result = candidate.to_string();
    while let Some(last) = result.chars().last() {
        if !TRAILING_TRIM_CHARS.contains(&last) {
            break;
        }
        // Preserve balanced closing delimiters such as Wikipedia URLs.
        if last == ')' {
            let opens = result.chars().filter(|&c| c == '(').count();
            let closes = result.chars().filter(|&c| c == ')').count();
            if closes <= opens {
                break;
            }
        }
        if last == ']' {
            let opens = result.chars().filter(|&c| c == '[').count();
            let closes = result.chars().filter(|&c| c == ']').count();
            if closes <= opens {
                break;
            }
        }
        result.pop();
    }
    result
}
