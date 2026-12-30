use lanbeam_hub_lib::core::security::url_validator::{
    extract_first_http_url, is_valid_http_url, parse_valid_http_url,
};

#[test]
fn accepts_standard_https_and_http_urls() {
    let https = parse_valid_http_url("https://github.com/blackjoker94/lan_beam?tab=readme#phase2");
    assert!(https.is_some());
    let http = parse_valid_http_url("http://192.168.1.15:8080/");
    assert_eq!(http.as_deref(), Some("http://192.168.1.15:8080/"));
}

#[test]
fn blocks_dangerous_schemes() {
    let blocked = [
        "file:///C:/Windows/System32/cmd.exe",
        "javascript:alert(1)",
        "data:text/html,<script>alert(1)</script>",
        "ftp://example.com/file.zip",
        "mailto:test@example.com",
        "lanbeam://pair?v=1",
    ];
    for raw in blocked {
        assert!(!is_valid_http_url(raw), "must block scheme: {raw}");
    }
}

#[test]
fn blocks_malformed_hosts_invalid_ports_and_phishing_userinfo() {
    let invalid = [
        "",
        "   ",
        "https://",
        "https:///path",
        "https://.example.com",
        "https://example..com",
        "https://example.com:0",
        "https://example.com:99999",
        "https://google.com@evil.example/login",
        "https://@evil.example/login",
    ];
    for raw in invalid {
        assert!(!is_valid_http_url(raw), "must reject: {raw}");
    }
}

#[test]
fn blocks_control_chars_whitespace_backslashes_and_oversized_urls() {
    let invalid = [
        "https://example.com/a\nb",
        "https://example.com/a\tb",
        "https://example.com/\u{0085}path",
        "https://example.com/\u{009F}path",
        "https://example.com/has space",
        r"https://example.com\evil",
    ];
    for raw in invalid {
        assert!(!is_valid_http_url(raw), "must reject: {raw}");
    }

    let too_long = format!("https://example.com/{}", "a".repeat(4100));
    assert!(!is_valid_http_url(&too_long));
}

#[test]
fn extracts_first_http_url_from_share_snippets_and_preserves_balanced_parens() {
    assert_eq!(
        extract_first_http_url("Watch this! https://youtu.be/dQw4w9WgXcQ?si=abc123.").as_deref(),
        Some("https://youtu.be/dQw4w9WgXcQ?si=abc123")
    );
    assert_eq!(
        extract_first_http_url("Check https://en.wikipedia.org/wiki/Dart_(programming_language).")
            .as_deref(),
        Some("https://en.wikipedia.org/wiki/Dart_(programming_language)")
    );
    assert!(extract_first_http_url("Try javascript:alert(1) or file:///a").is_none());
}
