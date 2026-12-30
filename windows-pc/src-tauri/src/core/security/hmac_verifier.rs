use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use hmac::{Hmac, Mac};
use rand::rngs::OsRng;
use rand::RngCore;
use sha2::Sha256;
use subtle::ConstantTimeEq;

type HmacSha256 = Hmac<Sha256>;

/// Generates a CSPRNG 6-digit zero-padded pairing PIN (e.g. `048291`) using
/// rejection sampling to avoid modulo bias.
pub fn generate_pin() -> String {
    const RANGE: u32 = 1_000_000;
    const LIMIT: u32 = u32::MAX - (u32::MAX % RANGE);
    let mut buf = [0u8; 4];
    loop {
        OsRng.fill_bytes(&mut buf);
        let value = u32::from_le_bytes(buf);
        if value < LIMIT {
            return format!("{:06}", value % RANGE);
        }
    }
}

/// Generates a CSPRNG URL-safe base64 nonce without padding.
pub fn generate_nonce(byte_len: usize) -> String {
    let mut bytes = vec![0u8; byte_len];
    OsRng.fill_bytes(&mut bytes);
    URL_SAFE_NO_PAD.encode(bytes)
}

/// Generates a CSPRNG 256-bit (32-byte) URL-safe bearer auth token.
pub fn generate_auth_token() -> String {
    generate_nonce(32)
}

/// Computes HMAC-SHA256 proof binding PIN, nonce, both cert fingerprints, and
/// client device ID to defeat active MITM and replay attacks.
pub fn compute_pairing_proof(
    pin: &str,
    nonce: &str,
    client_cert_fp: &str,
    server_cert_fp: &str,
    client_device_id: &str,
) -> String {
    let key = format!("{pin}:{nonce}");
    let message = format!(
        "{}|{}|{client_device_id}",
        client_cert_fp.to_ascii_lowercase(),
        server_cert_fp.to_ascii_lowercase()
    );
    let Ok(mut mac) = HmacSha256::new_from_slice(key.as_bytes()) else {
        return String::new();
    };
    mac.update(message.as_bytes());
    hex::encode(mac.finalize().into_bytes())
}

/// Verifies a pairing HMAC proof in constant time.
pub fn verify_pairing_proof(
    provided_proof: &str,
    pin: &str,
    nonce: &str,
    client_cert_fp: &str,
    server_cert_fp: &str,
    client_device_id: &str,
) -> bool {
    let trimmed = provided_proof.trim();
    if trimmed.is_empty() {
        return false;
    }
    let expected =
        compute_pairing_proof(pin, nonce, client_cert_fp, server_cert_fp, client_device_id);
    constant_time_eq(&trimmed.to_ascii_lowercase(), &expected)
}

/// Constant-time UTF-8 string comparison using `subtle::ConstantTimeEq` to
/// prevent timing side-channel leaks.
pub fn constant_time_eq(a: &str, b: &str) -> bool {
    let a_bytes = a.as_bytes();
    let b_bytes = b.as_bytes();
    if a_bytes.len() != b_bytes.len() {
        // Still perform a dummy comparison to keep branchless behavior clear.
        let _ = a_bytes.ct_eq(a_bytes);
        return false;
    }
    bool::from(a_bytes.ct_eq(b_bytes))
}
