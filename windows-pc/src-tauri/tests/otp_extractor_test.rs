use lanbeam_hub_lib::core::security::otp_extractor::{extract_otp, format_code, is_valid_raw_code};

#[test]
fn extracts_spaced_hyphen_google_arabic_and_hash_prefix_codes() {
    let bank = extract_otp("Bank Alert: Your login code is 492 815. Do not share.")
        .expect("spaced 6-digit OTP");
    assert_eq!(bank.raw_code, "492815");
    assert_eq!(bank.formatted_code, "492 815");
    assert!(!format!("{bank:?}").contains("492815"));
    assert!(format!("{bank:?}").contains("[REDACTED]"));

    let hyphen =
        extract_otp("Use verification code 123-456 to sign in.").expect("hyphen 6-digit OTP");
    assert_eq!(hyphen.raw_code, "123456");
    assert_eq!(hyphen.formatted_code, "123 456");

    let google = extract_otp("G-654321 is your Google code.").expect("Google retriever OTP");
    assert_eq!(google.raw_code, "654321");
    assert_eq!(google.formatted_code, "654 321");

    let arabic = extract_otp("رمز التحقق الخاص بك هو 8842").expect("Arabic 4-digit OTP");
    assert_eq!(arabic.raw_code, "8842");
    assert_eq!(arabic.formatted_code, "8842");

    let hash_prefix = extract_otp("<#> Your passcode is 1234 5678").expect("8-digit retriever OTP");
    assert_eq!(hash_prefix.raw_code, "12345678");
    assert_eq!(hash_prefix.formatted_code, "1234 5678");
}

#[test]
fn ignores_unrelated_numbers_prices_urls_years_and_overlong_digits() {
    assert!(extract_otp("See you at 1234 Main Street tomorrow!").is_none());
    assert!(extract_otp("Your order total is $1299 from Store").is_none());
    assert!(extract_otp("Verify invoice €4500 right away").is_none());
    assert!(extract_otp("Check https://example.com/verify/987654 for details").is_none());
    assert!(extract_otp("Your 2026 security summary is ready.").is_none());
    assert!(extract_otp("Your verification code is 123456789").is_none());
    assert!(extract_otp("   ").is_none());
}

#[test]
fn accepts_year_like_code_directly_preceded_by_context_keyword() {
    let extracted =
        extract_otp("Your login code is 2026").expect("year-like OTP directly after keyword");
    assert_eq!(extracted.raw_code, "2026");
    assert_eq!(extracted.formatted_code, "2026");
}

#[test]
fn validates_raw_code_bounds_and_formats_properly() {
    assert!(is_valid_raw_code("1234"));
    assert!(is_valid_raw_code("12345678"));
    assert!(is_valid_raw_code("  492815  "));
    assert!(!is_valid_raw_code("123"));
    assert!(!is_valid_raw_code("123456789"));
    assert!(!is_valid_raw_code("12ab56"));

    assert_eq!(format_code("8842"), "8842");
    assert_eq!(format_code("492815"), "492 815");
    assert_eq!(format_code("1234567"), "1234567");
    assert_eq!(format_code("12345678"), "1234 5678");
}
