use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};

use futures_util::{SinkExt, StreamExt};
use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::https_wss_server::{
    Clock, HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::protocol::constants::{
    EVENT_SESSION_ACK, EVENT_SESSION_HELLO, EVENT_SYSTEM_PING, EVENT_SYSTEM_PONG,
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS,
};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{
    fingerprint_from_der, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::hmac_verifier::{compute_pairing_proof, constant_time_eq};
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use reqwest::StatusCode;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, Error as TlsError, SignatureScheme};
use serde_json::{json, Map, Value};
use tokio::net::TcpStream;
use tokio_rustls::TlsConnector;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::HeaderValue;
use tokio_tungstenite::tungstenite::Message;
use tokio_util::sync::CancellationToken;

struct ManualClock {
    now_ms: AtomicI64,
}

impl ManualClock {
    fn new(start_ms: i64) -> Self {
        Self {
            now_ms: AtomicI64::new(start_ms),
        }
    }

    fn advance_secs(&self, secs: i64) {
        self.now_ms.fetch_add(secs * 1000, Ordering::SeqCst);
    }
}

impl Clock for ManualClock {
    fn now_ms(&self) -> i64 {
        self.now_ms.load(Ordering::SeqCst)
    }
}

struct TestCallbacks {
    clients: Mutex<HashMap<String, StoredTrustedDevice>>,
    connected: Mutex<HashSet<String>>,
}

impl TestCallbacks {
    fn new() -> Self {
        Self {
            clients: Mutex::new(HashMap::new()),
            connected: Mutex::new(HashSet::new()),
        }
    }
}

impl ServerCallbacks for TestCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        self.clients
            .lock()
            .unwrap()
            .get(device_id)
            .map(|d| d.auth_token.clone())
    }

    fn on_client_paired(&self, credential: StoredTrustedDevice) -> AppResult<()> {
        self.clients
            .lock()
            .unwrap()
            .insert(credential.device_id.clone(), credential);
        Ok(())
    }

    fn on_client_revoked(&self, device_id: &str) -> AppResult<()> {
        self.clients.lock().unwrap().remove(device_id);
        Ok(())
    }

    fn on_pairing_session_changed(&self, _session: Option<ServerPairingSessionState>) {}

    fn on_connected_clients_changed(&self, client_ids: HashSet<String>) {
        *self.connected.lock().unwrap() = client_ids;
    }
}

#[derive(Debug)]
struct PinnedCertVerifier {
    expected_fp: String,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl ServerCertVerifier for PinnedCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        let actual_fp = fingerprint_from_der(end_entity.as_ref());
        if constant_time_eq(&actual_fp, &self.expected_fp) {
            Ok(ServerCertVerified::assertion())
        } else {
            Err(TlsError::General("pin mismatch".into()))
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

#[allow(deprecated)]
fn pinned_tls_config(expected_fp: &str) -> Arc<ClientConfig> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    Arc::new(
        ClientConfig::builder_with_provider(Arc::clone(&provider))
            .with_safe_default_protocol_versions()
            .expect("tls versions")
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(PinnedCertVerifier {
                expected_fp: expected_fp.to_string(),
                provider,
            }))
            .with_no_client_auth(),
    )
}

#[tokio::test]
async fn full_pairing_lockout_ttl_wss_and_unpair_lifecycle() {
    install_crypto_provider();
    let identity = generate_identity().expect("identity");
    let clock = Arc::new(ManualClock::new(1_767_012_000_000));
    let callbacks = Arc::new(TestCallbacks::new());
    let cancel = CancellationToken::new();

    let server = HttpsWssServer::new(
        identity.clone(),
        "Gaming-PC".to_string(),
        "windows".to_string(),
        Some("AA:BB:CC:DD:EE:FF".to_string()),
        PAIRING_SESSION_TTL_SECS,
        PAIRING_MAX_ATTEMPTS,
        clock.clone(),
        callbacks.clone(),
    );

    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");
    let base = format!("https://127.0.0.1:{port}");
    let tls_cfg = pinned_tls_config(&identity.cert_fingerprint);
    let client = reqwest::Client::builder()
        .use_preconfigured_tls((*tls_cfg).clone())
        .build()
        .expect("reqwest");

    // 1. Unauthenticated protected routes MUST return 401.
    assert_eq!(
        client
            .get(format!("{base}/api/v1/ping"))
            .send()
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        client
            .post(format!("{base}/api/v1/unpair"))
            .send()
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        client
            .get(format!("{base}/api/v1/ws"))
            .send()
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );

    let client_fp = "c".repeat(64);
    let client_id = "phone-uuid-test";

    // 2. Pairing with no open session returns 403.
    let no_session_res = client
        .post(format!("{base}/api/v1/pair/complete"))
        .json(&json!({
            "clientDeviceId": client_id,
            "clientDeviceName": "Pixel-8",
            "clientPlatform": "android",
            "clientCertFp": client_fp,
            "hmacProof": "deadbeef"
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(no_session_res.status(), StatusCode::FORBIDDEN);

    // 3. 5 wrong HMAC attempts lock the session with 423.
    let sess = server.open_pairing_session().await;
    for attempt in 1..=PAIRING_MAX_ATTEMPTS {
        let wrong_proof = compute_pairing_proof(
            "000000",
            &sess.nonce,
            &client_fp,
            &identity.cert_fingerprint,
            client_id,
        );
        let res = client
            .post(format!("{base}/api/v1/pair/complete"))
            .json(&json!({
                "clientDeviceId": client_id,
                "clientDeviceName": "Pixel-8",
                "clientPlatform": "android",
                "clientCertFp": client_fp,
                "hmacProof": wrong_proof
            }))
            .send()
            .await
            .unwrap();
        let body: Value = res.json().await.unwrap();
        let expected_remaining = PAIRING_MAX_ATTEMPTS - attempt;
        assert_eq!(
            body["remainingAttempts"].as_u64().unwrap() as u32,
            expected_remaining
        );
    }

    // Even valid PIN after lockout must return 423.
    let valid_after_lock = compute_pairing_proof(
        &sess.pin,
        &sess.nonce,
        &client_fp,
        &identity.cert_fingerprint,
        client_id,
    );
    let locked_res = client
        .post(format!("{base}/api/v1/pair/complete"))
        .json(&json!({
            "clientDeviceId": client_id,
            "clientDeviceName": "Pixel-8",
            "clientPlatform": "android",
            "clientCertFp": client_fp,
            "hmacProof": valid_after_lock
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(locked_res.status(), StatusCode::LOCKED);

    // 4. Expired session (clock > 120s) returns 423.
    let expiring = server.open_pairing_session().await;
    clock.advance_secs(121);
    let expired_proof = compute_pairing_proof(
        &expiring.pin,
        &expiring.nonce,
        &client_fp,
        &identity.cert_fingerprint,
        client_id,
    );
    let expired_res = client
        .post(format!("{base}/api/v1/pair/complete"))
        .json(&json!({
            "clientDeviceId": client_id,
            "clientDeviceName": "Pixel-8",
            "clientPlatform": "android",
            "clientCertFp": client_fp,
            "hmacProof": expired_proof
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(expired_res.status(), StatusCode::LOCKED);

    // 5. Fresh pairing succeeds, issues token, closes session, replay fails.
    let fresh = server.open_pairing_session().await;
    let good_proof = compute_pairing_proof(
        &fresh.pin,
        &fresh.nonce,
        &client_fp,
        &identity.cert_fingerprint,
        client_id,
    );
    let pair_res = client
        .post(format!("{base}/api/v1/pair/complete"))
        .json(&json!({
            "clientDeviceId": client_id,
            "clientDeviceName": "Pixel-8",
            "clientPlatform": "android",
            "clientCertFp": client_fp,
            "hmacProof": good_proof
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(pair_res.status(), StatusCode::OK);
    let pair_json: Value = pair_res.json().await.unwrap();
    let token = pair_json["authToken"].as_str().unwrap().to_string();
    assert!(token.len() >= 43);

    // Replay returns 403.
    let replay = client
        .post(format!("{base}/api/v1/pair/complete"))
        .json(&json!({
            "clientDeviceId": client_id,
            "clientDeviceName": "Pixel-8",
            "clientPlatform": "android",
            "clientCertFp": client_fp,
            "hmacProof": good_proof
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(replay.status(), StatusCode::FORBIDDEN);

    // Authenticated /ping returns 200.
    let ping_res = client
        .get(format!("{base}/api/v1/ping"))
        .header(HEADER_DEVICE_ID, client_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .unwrap();
    assert_eq!(ping_res.status(), StatusCode::OK);

    // 6. Authenticated pinned TLS WSS handshake + session.hello/ack + system.ping/pong.
    let ws_url = format!("wss://127.0.0.1:{port}/api/v1/ws");
    let mut bad_req = ws_url.clone().into_client_request().unwrap();
    bad_req
        .headers_mut()
        .insert(HEADER_DEVICE_ID, HeaderValue::from_str(client_id).unwrap());
    bad_req.headers_mut().insert(
        HEADER_AUTHORIZATION,
        HeaderValue::from_static("Bearer wrong-token"),
    );
    let tcp_bad = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    let tls_bad = TlsConnector::from(Arc::clone(&tls_cfg))
        .connect(ServerName::try_from("localhost").unwrap(), tcp_bad)
        .await
        .unwrap();
    assert!(tokio_tungstenite::client_async(bad_req, tls_bad)
        .await
        .is_err());

    let mut good_req = ws_url.into_client_request().unwrap();
    good_req
        .headers_mut()
        .insert(HEADER_DEVICE_ID, HeaderValue::from_str(client_id).unwrap());
    good_req.headers_mut().insert(
        HEADER_AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {token}")).unwrap(),
    );
    let tcp_good = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    let tls_good = TlsConnector::from(Arc::clone(&tls_cfg))
        .connect(ServerName::try_from("localhost").unwrap(), tcp_good)
        .await
        .unwrap();
    let (mut ws, _) = tokio_tungstenite::client_async(good_req, tls_good)
        .await
        .expect("WSS upgrade");

    let hello = WireEnvelope::new("h1", EVENT_SESSION_HELLO, clock.now_ms(), Map::new())
        .encode()
        .unwrap();
    ws.send(Message::Text(hello.into())).await.unwrap();
    let ack_msg = ws.next().await.unwrap().unwrap();
    let ack_env = WireEnvelope::decode(ack_msg.to_text().unwrap()).unwrap();
    assert_eq!(ack_env.event_type, EVENT_SESSION_ACK);
    assert_eq!(ack_env.payload["deviceId"], identity.device_id);

    let ping = WireEnvelope::new("p1", EVENT_SYSTEM_PING, 123456, Map::new())
        .encode()
        .unwrap();
    ws.send(Message::Text(ping.into())).await.unwrap();
    let pong_msg = ws.next().await.unwrap().unwrap();
    let pong_env = WireEnvelope::decode(pong_msg.to_text().unwrap()).unwrap();
    assert_eq!(pong_env.event_type, EVENT_SYSTEM_PONG);
    assert_eq!(pong_env.payload["echoTs"], 123456);

    assert!(callbacks.connected.lock().unwrap().contains(client_id));

    // 7. POST /api/v1/unpair revokes trust and blocks future /ping and /ws.
    let unpair_res = client
        .post(format!("{base}/api/v1/unpair"))
        .header(HEADER_DEVICE_ID, client_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .unwrap();
    assert_eq!(unpair_res.status(), StatusCode::OK);

    assert_eq!(
        client
            .get(format!("{base}/api/v1/ping"))
            .header(HEADER_DEVICE_ID, client_id)
            .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
            .send()
            .await
            .unwrap()
            .status(),
        StatusCode::UNAUTHORIZED
    );

    cancel.cancel();
}
