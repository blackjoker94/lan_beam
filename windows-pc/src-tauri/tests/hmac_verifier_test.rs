use lanbeam_hub_lib::core::protocol::constants::is_valid_pin;
use lanbeam_hub_lib::core::security::hmac_verifier::{
    compute_pairing_proof, constant_time_eq, generate_auth_token, generate_pin,
    verify_pairing_proof,
};

#[test]
fn verifies_valid_pairing_hmac_proof() {
    let pin = "482917";
    let nonce = "test-nonce-xyz-12345";
    let client_fp = "a".repeat(64);
    let server_fp = "b".repeat(64);
    let client_id = "client-device-1";

    let proof = compute_pairing_proof(pin, nonce, &client_fp, &server_fp, client_id);
    assert!(verify_pairing_proof(
        &proof, pin, nonce, &client_fp, &server_fp, client_id
    ));
}

#[test]
fn rejects_wrong_pin() {
    let nonce = "test-nonce-xyz-12345";
    let client_fp = "a".repeat(64);
    let server_fp = "b".repeat(64);
    let client_id = "client-device-1";

    let proof = compute_pairing_proof("000000", nonce, &client_fp, &server_fp, client_id);
    assert!(!verify_pairing_proof(
        &proof, "482917", nonce, &client_fp, &server_fp, client_id
    ));
}

#[test]
fn rejects_wrong_nonce() {
    let pin = "482917";
    let client_fp = "a".repeat(64);
    let server_fp = "b".repeat(64);
    let client_id = "client-device-1";

    let proof = compute_pairing_proof(pin, "stale-nonce", &client_fp, &server_fp, client_id);
    assert!(!verify_pairing_proof(
        &proof,
        pin,
        "fresh-nonce",
        &client_fp,
        &server_fp,
        client_id
    ));
}

#[test]
fn rejects_mitm_server_cert_fp_mismatch() {
    let pin = "482917";
    let nonce = "test-nonce-xyz-12345";
    let client_fp = "a".repeat(64);
    let attacker_fp = "f".repeat(64);
    let real_fp = "b".repeat(64);
    let client_id = "client-device-1";

    let proof = compute_pairing_proof(pin, nonce, &client_fp, &attacker_fp, client_id);
    assert!(!verify_pairing_proof(
        &proof, pin, nonce, &client_fp, &real_fp, client_id
    ));
}

#[test]
fn rejects_spoofed_client_cert_fp_mismatch() {
    let pin = "482917";
    let nonce = "test-nonce-xyz-12345";
    let spoofed_client_fp = "c".repeat(64);
    let real_client_fp = "a".repeat(64);
    let server_fp = "b".repeat(64);
    let client_id = "client-device-1";

    let proof = compute_pairing_proof(pin, nonce, &spoofed_client_fp, &server_fp, client_id);
    assert!(!verify_pairing_proof(
        &proof,
        pin,
        nonce,
        &real_client_fp,
        &server_fp,
        client_id
    ));
}

#[test]
fn constant_time_eq_handles_edge_cases() {
    assert!(constant_time_eq("secret", "secret"));
    assert!(!constant_time_eq("secret", "secreT"));
    assert!(!constant_time_eq("short", "longer-token"));
    assert!(constant_time_eq("", ""));
    assert!(!constant_time_eq("", "a"));
}

#[test]
fn generates_valid_pins_and_unique_tokens() {
    for _ in 0..20 {
        let pin = generate_pin();
        assert!(is_valid_pin(&pin), "generated invalid pin: {pin}");
    }
    let t1 = generate_auth_token();
    let t2 = generate_auth_token();
    assert!(t1.len() >= 43);
    assert_ne!(t1, t2);
}
