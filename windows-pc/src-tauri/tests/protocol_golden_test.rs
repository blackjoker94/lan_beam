use std::path::PathBuf;

use lanbeam_hub_lib::core::network::media_stream_routes::{parse_byte_range, ByteRangeParse};
use lanbeam_hub_lib::core::protocol::audio_frame::{decode_audio_frame, encode_audio_frame};
use lanbeam_hub_lib::core::protocol::constants::is_valid_ipv4;
use lanbeam_hub_lib::core::protocol::discovery_packet::{DiscoveryPacket, DiscoveryPacketType};
use lanbeam_hub_lib::core::protocol::pairing_qr::PairingQrPayload;
use lanbeam_hub_lib::core::protocol::udp_input::{UdpInputKind, UdpInputPacket};
use lanbeam_hub_lib::core::protocol::udp_mic::UdpMicPacket;
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::hmac_verifier::{compute_pairing_proof, verify_pairing_proof};
use lanbeam_hub_lib::core::security::otp_extractor::extract_otp;
use lanbeam_hub_lib::core::security::path_sanitizer::{sanitize_file_name, sanitize_relative_path};
use lanbeam_hub_lib::core::security::url_validator::is_valid_http_url;
use serde_json::Value;

fn load_vectors() -> Value {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("..")
        .join("..")
        .join("protocol")
        .join("golden_vectors_v1.json");
    let raw = std::fs::read_to_string(&path).expect("read golden_vectors_v1.json");
    serde_json::from_str(&raw).expect("parse golden_vectors_v1.json")
}

#[test]
fn discovery_request_round_trips_identically() {
    let vectors = load_vectors();
    let raw = serde_json::to_vec(&vectors["discoveryRequest"]).expect("serialize");
    let decoded = DiscoveryPacket::decode(&raw).expect("decode DISCOVER_REQ");
    assert_eq!(decoded.packet_type, DiscoveryPacketType::Request);
    assert_eq!(decoded.proto, "lanbeam/1");
    assert_eq!(
        decoded.device_id,
        vectors["discoveryRequest"]["deviceId"].as_str().unwrap()
    );
    let re_encoded = decoded.encode().expect("re-encode");
    assert_eq!(DiscoveryPacket::decode(&re_encoded).unwrap(), decoded);
}

#[test]
fn discovery_response_round_trips_identically() {
    let vectors = load_vectors();
    let raw = serde_json::to_vec(&vectors["discoveryResponse"]).expect("serialize");
    let decoded = DiscoveryPacket::decode(&raw).expect("decode DISCOVER_RES");
    assert_eq!(decoded.packet_type, DiscoveryPacketType::Response);
    assert_eq!(
        decoded.cert_fp,
        vectors["discoveryResponse"]["certFp"].as_str().unwrap()
    );
    assert_eq!(
        decoded.mac_address.as_deref(),
        vectors["discoveryResponse"]["macAddress"].as_str()
    );
    let re_encoded = decoded.encode().expect("re-encode");
    assert_eq!(DiscoveryPacket::decode(&re_encoded).unwrap(), decoded);
}

#[test]
fn pairing_qr_matches_expected_multi_ip_fields() {
    let vectors = load_vectors();
    let uri = vectors["pairingQr"]["uri"].as_str().unwrap();
    let expected = &vectors["pairingQr"]["expected"];

    let parsed = PairingQrPayload::parse(uri).expect("parse golden QR");
    assert_eq!(parsed.version, expected["version"].as_str().unwrap());
    assert_eq!(parsed.device_id, expected["deviceId"].as_str().unwrap());
    assert_eq!(parsed.device_name, expected["deviceName"].as_str().unwrap());
    let expected_ips: Vec<String> = expected["ips"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| v.as_str().unwrap().to_string())
        .collect();
    assert_eq!(parsed.ips, expected_ips);
    assert_eq!(parsed.port, expected["port"].as_u64().unwrap() as u16);
    assert_eq!(parsed.cert_fp, expected["certFp"].as_str().unwrap());
    assert_eq!(parsed.nonce, expected["nonce"].as_str().unwrap());
    assert_eq!(parsed.pin, expected["pin"].as_str().unwrap());

    let re_uri = parsed.to_uri().expect("to_uri");
    assert_eq!(PairingQrPayload::parse(&re_uri).unwrap(), parsed);
    assert!(format!("{parsed:?}").contains("[REDACTED]"));
}

#[test]
fn wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["wireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode envelope");
        let re_encoded = decoded.encode().expect("encode envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn hmac_pairing_proof_matches_canonical_hex_digest() {
    let vectors = load_vectors();
    let v = &vectors["hmacPairingProof"];
    let pin = v["pin"].as_str().unwrap();
    let nonce = v["nonce"].as_str().unwrap();
    let client_fp = v["clientCertFp"].as_str().unwrap();
    let server_fp = v["serverCertFp"].as_str().unwrap();
    let client_id = v["clientDeviceId"].as_str().unwrap();
    let expected = v["expectedProofHex"].as_str().unwrap();

    let actual = compute_pairing_proof(pin, nonce, client_fp, server_fp, client_id);
    assert_eq!(actual, expected);
    assert!(verify_pairing_proof(
        &actual, pin, nonce, client_fp, server_fp, client_id
    ));
}

#[test]
fn udp_input_mac_matches_canonical_message_and_hex_digest() {
    let vectors = load_vectors();
    let v = &vectors["udpInputMac"];
    let kind = UdpInputKind::try_parse(v["kind"].as_str().unwrap()).expect("valid kind");
    let msg = UdpInputPacket::signature_message(
        v["senderDeviceId"].as_str().unwrap(),
        v["sessionId"].as_str().unwrap(),
        v["seq"].as_i64().unwrap(),
        kind,
        v["dx"].as_i64().unwrap() as i32,
        v["dy"].as_i64().unwrap() as i32,
    );
    assert_eq!(msg, v["expectedMessage"].as_str().unwrap());

    let mac = UdpInputPacket::compute_mac(
        v["authToken"].as_str().unwrap(),
        v["senderDeviceId"].as_str().unwrap(),
        v["sessionId"].as_str().unwrap(),
        v["seq"].as_i64().unwrap(),
        kind,
        v["dx"].as_i64().unwrap() as i32,
        v["dy"].as_i64().unwrap() as i32,
    );
    assert_eq!(mac, v["expectedMacHex"].as_str().unwrap());
}

#[test]
fn rejects_all_invalid_ipv4s_and_qr_uris() {
    let vectors = load_vectors();
    for ip in vectors["invalidIpv4s"].as_array().unwrap() {
        let s = ip.as_str().unwrap();
        assert!(!is_valid_ipv4(s), "expected invalid ipv4: {s}");
    }
    for uri in vectors["invalidQrUris"].as_array().unwrap() {
        let s = uri.as_str().unwrap();
        assert!(
            PairingQrPayload::parse(s).is_err(),
            "expected invalid QR URI: {s}"
        );
    }
}

#[test]
fn phase2_wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["phase2WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase2 envelope");
        let re_encoded = decoded.encode().expect("encode phase2 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn url_validator_matches_golden_vectors() {
    let vectors = load_vectors();
    for url in vectors["validHttpUrls"].as_array().unwrap() {
        let s = url.as_str().unwrap();
        assert!(is_valid_http_url(s), "expected valid URL: {s}");
    }
    for url in vectors["invalidHttpUrls"].as_array().unwrap() {
        let s = url.as_str().unwrap();
        assert!(!is_valid_http_url(s), "expected invalid URL: {s}");
    }
}

#[test]
fn phase3_wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["phase3WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase3 envelope");
        let re_encoded = decoded.encode().expect("encode phase3 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn path_sanitizer_matches_golden_vectors() {
    let vectors = load_vectors();
    let cases = &vectors["pathSanitizerCases"];
    for entry in cases["valid"].as_array().unwrap() {
        let input = entry["input"].as_str().unwrap();
        let expected = entry["expected"].as_str().unwrap();
        assert_eq!(
            sanitize_file_name(input).expect("valid sanitized name"),
            expected,
            "input={input:?}"
        );
    }
    for bad in cases["invalid"].as_array().unwrap() {
        let input = bad.as_str().unwrap();
        assert!(
            sanitize_file_name(input).is_err(),
            "expected invalid filename: {input:?}"
        );
    }
}

#[test]
fn phase4_wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["phase4WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase4 envelope");
        let re_encoded = decoded.encode().expect("encode phase4 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn phase5_wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["phase5WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase5 envelope");
        let re_encoded = decoded.encode().expect("encode phase5 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn phase6_wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["phase6WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase6 envelope");
        let re_encoded = decoded.encode().expect("encode phase6 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn phase7_wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["phase7WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase7 envelope");
        let re_encoded = decoded.encode().expect("encode phase7 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn otp_extractor_matches_golden_vectors() {
    let vectors = load_vectors();
    let cases = &vectors["otpExtractorCases"];
    for entry in cases["valid"].as_array().unwrap() {
        let input = entry["input"].as_str().unwrap();
        let expected_raw = entry["rawCode"].as_str().unwrap();
        let expected_fmt = entry["formattedCode"].as_str().unwrap();
        let extracted = extract_otp(input).unwrap_or_else(|| panic!("expected OTP for {input:?}"));
        assert_eq!(extracted.raw_code, expected_raw, "input={input:?}");
        assert_eq!(extracted.formatted_code, expected_fmt, "input={input:?}");
        assert!(
            !format!("{extracted:?}").contains(expected_raw),
            "Debug must redact OTP code"
        );
    }
    for ignored in cases["ignored"].as_array().unwrap() {
        let input = ignored.as_str().unwrap();
        assert!(
            extract_otp(input).is_none(),
            "expected ignored input: {input:?}"
        );
    }
}

#[test]
fn phase8_wire_envelopes_round_trip_identically() {
    let vectors = load_vectors();
    for item in vectors["phase8WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase8 envelope");
        let re_encoded = decoded.encode().expect("encode phase8 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
}

#[test]
fn phase9_byte_range_and_wire_envelopes() {
    let vectors = load_vectors();
    for item in vectors["phase9WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase9 envelope");
        let re_encoded = decoded.encode().expect("encode phase9 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }

    for case in vectors["phase9ByteRangeCases"].as_array().unwrap() {
        let header = case["header"].as_str().unwrap();
        let total = case["totalSize"].as_u64().unwrap();
        let kind = case["kind"].as_str().unwrap();
        let actual = parse_byte_range(header, total);
        match kind {
            "partial" => {
                let start = case["start"].as_u64().unwrap();
                let end = case["end"].as_u64().unwrap();
                assert_eq!(
                    actual,
                    ByteRangeParse::Partial { start, end },
                    "header={header} total={total}"
                );
            }
            "unsatisfiable" => {
                assert_eq!(
                    actual,
                    ByteRangeParse::Unsatisfiable,
                    "header={header} total={total}"
                );
            }
            _ => assert_eq!(actual, ByteRangeParse::Full),
        }
    }
}

#[test]
fn phase10_capture_envelopes_and_udp_mic_packet() {
    let vectors = load_vectors();
    for item in vectors["phase10WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode phase10 envelope");
        let re_encoded = decoded.encode().expect("encode phase10 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }

    let mic_vec = &vectors["phase10UdpMicVector"];
    let auth_token = mic_vec["authToken"].as_str().unwrap();
    let device_id = mic_vec["deviceId"].as_str().unwrap();
    let session_id = mic_vec["sessionId"].as_str().unwrap();
    let seq = mic_vec["seq"].as_u64().unwrap() as u32;
    let sample_rate = mic_vec["sampleRate"].as_u64().unwrap() as u32;
    let pcm_le = hex::decode(mic_vec["pcmHex"].as_str().unwrap()).unwrap();
    let expected_hex = mic_vec["expectedPacketHex"].as_str().unwrap();

    let pkt = UdpMicPacket::sign(auth_token, device_id, session_id, seq, sample_rate, pcm_le)
        .expect("sign mic packet");
    let encoded = pkt.encode().expect("encode mic packet");
    assert_eq!(hex::encode(&encoded), expected_hex);
    assert!(!format!("{pkt:?}").contains(session_id));

    let decoded = UdpMicPacket::decode(&encoded).expect("decode mic packet");
    assert!(decoded.verify_mac(auth_token));
    assert!(!decoded.verify_mac("wrong_token"));

    let mut tampered = encoded.clone();
    let last = tampered.len() - 1;
    tampered[last] ^= 0x01;
    let decoded_tampered = UdpMicPacket::decode(&tampered).expect("decode tampered frame");
    assert!(!decoded_tampered.verify_mac(auth_token));
}

#[test]
fn v21_envelopes_audio_frame_and_relative_paths_match_golden_vectors() {
    let vectors = load_vectors();
    for item in vectors["v21WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode v21 envelope");
        let re_encoded = decoded.encode().expect("encode v21 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }

    let af = &vectors["v21AudioFrameVector"];
    let seq = af["seq"].as_u64().unwrap() as u32;
    let flags = af["flags"].as_u64().unwrap() as u16;
    let pcm = hex::decode(af["pcmHex"].as_str().unwrap()).unwrap();
    let expected_hex = af["expectedFrameHex"].as_str().unwrap();

    let encoded = encode_audio_frame(seq, flags, &pcm).expect("encode LBA1 frame");
    assert_eq!(hex::encode(&encoded), expected_hex);
    let decoded = decode_audio_frame(&encoded).expect("decode LBA1 frame");
    assert_eq!(decoded.seq, seq);
    assert_eq!(decoded.flags, flags);
    assert_eq!(decoded.pcm_le, pcm);

    let rel = &vectors["v21RelativePathCases"];
    for entry in rel["valid"].as_array().unwrap() {
        let input = entry["input"].as_str().unwrap();
        let expected: Vec<String> = entry["expected"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_str().unwrap().to_string())
            .collect();
        assert_eq!(
            sanitize_relative_path(input).expect("valid relative path"),
            expected,
            "input={input:?}"
        );
    }
    for bad in rel["invalid"].as_array().unwrap() {
        let input = bad.as_str().unwrap();
        assert!(
            sanitize_relative_path(input).is_err(),
            "expected invalid relative path: {input:?}"
        );
    }
}

#[test]
fn v22_wire_envelopes_and_screen_wake_hotkey() {
    use lanbeam_hub_lib::core::platform::input_send_win::MovieHotkey;

    let vectors = load_vectors();
    for item in vectors["v22WireEnvelopes"].as_array().unwrap() {
        let raw = serde_json::to_string(item).unwrap();
        let decoded = WireEnvelope::decode(&raw).expect("decode v22 envelope");
        let re_encoded = decoded.encode().expect("encode v22 envelope");
        assert_eq!(WireEnvelope::decode(&re_encoded).unwrap(), decoded);
    }
    assert_eq!(
        MovieHotkey::try_parse("screen_wake"),
        Some(MovieHotkey::ScreenWake)
    );
}
