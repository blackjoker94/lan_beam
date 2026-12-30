use std::fmt;

/// Pure-Rust OTP / 2FA verification code extracted from a mirrored notification.
///
/// Security invariant: `Debug` redacts the code so secrets never leak to logs.
#[derive(Clone, PartialEq, Eq)]
pub struct ExtractedOtp {
    pub raw_code: String,
    pub formatted_code: String,
}

impl fmt::Debug for ExtractedOtp {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("ExtractedOtp(code: [REDACTED])")
    }
}

/// Validates that `raw` is strictly 4..=8 ASCII digits after trimming.
pub fn is_valid_raw_code(raw: &str) -> bool {
    let trimmed = raw.trim();
    (4..=8).contains(&trimmed.len()) && trimmed.bytes().all(|b| b.is_ascii_digit())
}

/// Formats a raw digit string for human-friendly display.
/// - 6 digits -> `"123 456"`
/// - 8 digits -> `"1234 5678"`
/// - otherwise unchanged (trimmed)
pub fn format_code(raw: &str) -> String {
    let digits = raw.trim();
    if digits.len() == 6 {
        if let (Some(a), Some(b)) = (digits.get(..3), digits.get(3..)) {
            return format!("{a} {b}");
        }
    }
    if digits.len() == 8 {
        if let (Some(a), Some(b)) = (digits.get(..4), digits.get(4..)) {
            return format!("{a} {b}");
        }
    }
    digits.to_string()
}

/// High-precision pure-Rust extractor for 4..=8 digit OTP / 2FA codes.
///
/// Mirrors `lib/core/security/otp_extractor.dart` 1:1 without any external
/// `regex` crate. Requires explicit OTP/verification context keywords (or
/// `<#>` / `G-` SMS retriever prefixes) so phone numbers, prices, URLs, and
/// dates are ignored.
pub fn extract_otp(text: &str) -> Option<ExtractedOtp> {
    if text.trim().is_empty() {
        return None;
    }

    let sanitized = strip_urls(text);
    let chars: Vec<(usize, char)> = sanitized.char_indices().collect();

    if let Some(raw) = find_google_prefix_code(&chars) {
        let formatted_code = format_code(&raw);
        return Some(ExtractedOtp {
            raw_code: raw,
            formatted_code,
        });
    }

    if !has_context_keyword(&sanitized) {
        return None;
    }

    let mut i = 0;
    while i < chars.len() {
        if !chars[i].1.is_ascii_digit() {
            i += 1;
            continue;
        }

        // Lookbehind: reject if preceded by a digit, currency symbol, +, -, or /.
        if i > 0 {
            let prev = chars[i - 1].1;
            if prev.is_ascii_digit() || matches!(prev, '$' | '€' | '£' | '¥' | '+' | '-' | '/')
            {
                i += 1;
                continue;
            }
        }

        // Measure first contiguous ASCII digit run.
        let mut j = i;
        while j < chars.len() && chars[j].1.is_ascii_digit() {
            j += 1;
        }
        let len1 = j - i;

        // Branch A: split `\d{3,4}[\s-]\d{3,4}`
        if (3..=4).contains(&len1)
            && j + 1 < chars.len()
            && (chars[j].1.is_whitespace() || chars[j].1 == '-')
            && chars[j + 1].1.is_ascii_digit()
        {
            let mut k = j + 1;
            while k < chars.len() && chars[k].1.is_ascii_digit() {
                k += 1;
            }
            let len2 = k - (j + 1);
            if (3..=4).contains(&len2) {
                let mut combined = String::with_capacity(len1 + len2);
                for &(_, c) in &chars[i..j] {
                    combined.push(c);
                }
                for &(_, c) in &chars[j + 1..k] {
                    combined.push(c);
                }
                if is_valid_raw_code(&combined) {
                    let formatted_code = format_code(&combined);
                    return Some(ExtractedOtp {
                        raw_code: combined,
                        formatted_code,
                    });
                }
                i = k;
                continue;
            }
        }

        // Branch B: contiguous `\d{4,8}` (not followed by another digit, guaranteed by j loop)
        if (4..=8).contains(&len1) {
            let mut digits = String::with_capacity(len1);
            for &(_, c) in &chars[i..j] {
                digits.push(c);
            }

            // Reject standalone 4-digit years (1900..=2099) unless directly preceded by context.
            if len1 == 4 && (digits.starts_with("19") || digits.starts_with("20")) {
                let prefix_idx = i.saturating_sub(16);
                let start_byte = chars[prefix_idx].0;
                let end_byte = chars[i].0;
                let prefix = sanitized.get(start_byte..end_byte).unwrap_or("");
                if !has_context_keyword(prefix) {
                    i = j;
                    continue;
                }
            }

            let formatted_code = format_code(&digits);
            return Some(ExtractedOtp {
                raw_code: digits,
                formatted_code,
            });
        }

        i = j;
    }

    None
}

/// Replaces `http://\S+` and `https://\S+` (ASCII case-insensitive) with spaces,
/// walking strictly on UTF-8 char boundaries.
fn strip_urls(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut i = 0;

    while i < chars.len() {
        let byte_idx = chars[i].0;
        let tail = text.get(byte_idx..).unwrap_or("");
        if starts_with_http_scheme_ci(tail) {
            out.push(' ');
            while i < chars.len() && !chars[i].1.is_whitespace() {
                i += 1;
            }
            continue;
        }
        out.push(chars[i].1);
        i += 1;
    }

    out
}

fn starts_with_http_scheme_ci(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.len() >= 7 && bytes[..7].eq_ignore_ascii_case(b"http://") {
        return true;
    }
    if bytes.len() >= 8 && bytes[..8].eq_ignore_ascii_case(b"https://") {
        return true;
    }
    false
}

fn is_ascii_word_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_'
}

/// Matches Google SMS Retriever `\bG-(\d{6})\b` (exact uppercase `G-`).
fn find_google_prefix_code(chars: &[(usize, char)]) -> Option<String> {
    if chars.len() < 8 {
        return None;
    }
    let mut i = 0;
    while i + 8 <= chars.len() {
        let prev_is_word = i > 0 && is_ascii_word_char(chars[i - 1].1);
        let next_is_word = i + 8 < chars.len() && is_ascii_word_char(chars[i + 8].1);
        if !prev_is_word && !next_is_word && chars[i].1 == 'G' && chars[i + 1].1 == '-' {
            let digits_slice = &chars[i + 2..i + 8];
            if digits_slice.iter().all(|&(_, c)| c.is_ascii_digit()) {
                let raw: String = digits_slice.iter().map(|&(_, c)| c).collect();
                return Some(raw);
            }
        }
        i += 1;
    }
    None
}

fn has_context_keyword(text: &str) -> bool {
    if text.contains("<#>") || text.contains("كود") || text.contains("رمز") || text.contains("تحقق")
    {
        return true;
    }

    let lower = text.to_ascii_lowercase();
    if lower.contains("one-time")
        || lower.contains("one time")
        || lower.contains("sign-in")
        || lower.contains("sign in")
    {
        return true;
    }

    for word in lower.split(|c: char| !is_ascii_word_char(c)) {
        if matches!(
            word,
            "otp"
                | "code"
                | "verification"
                | "verify"
                | "passcode"
                | "pin"
                | "2fa"
                | "login"
                | "security"
                | "confirm"
                | "auth"
                | "token"
        ) {
            return true;
        }
    }

    false
}
