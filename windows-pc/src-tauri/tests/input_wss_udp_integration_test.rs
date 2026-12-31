use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::https_wss_server::{
    Clock, HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::network::udp_input_listener::UdpInputListener;
use lanbeam_hub_lib::core::platform::input_send_win::{
    InMemoryInputControlService, InputControlService, MovieHotkey, PointerButton,
    PointerClickAction, RecordedInputAction, SpecialKey,
};
use lanbeam_hub_lib::core::protocol::constants::{
    EVENT_INPUT_HOTKEY, EVENT_INPUT_KEY_SPECIAL, EVENT_INPUT_KEY_TEXT, EVENT_INPUT_POINTER_CLICK,
    EVENT_INPUT_UDP_READY, EVENT_INPUT_UDP_REQ, HEADER_AUTHORIZATION, HEADER_DEVICE_ID,
    PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS,
};
use lanbeam_hub_lib::core::protocol::udp_input::{UdpInputDatagram, UdpInputKind};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{
    fingerprint_from_der, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::hmac_verifier::constant_time_eq;
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use lanbeam_hub_lib::domain::input_service::{InputPeerContext, InputService};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, Error as TlsError, SignatureScheme};
use serde_json::{json, Map};
use tokio::net::{TcpStream, UdpSocket};
use tokio::sync::RwLock;
use tokio_rustls::TlsConnector;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::HeaderValue;
use tokio_tungstenite::tungstenite::Message;
use tokio_util::sync::CancellationToken;

struct ManualClock(AtomicI64);
impl Clock for ManualClock {
    fn now_ms(&self) -> i64 {
        self.0.load(Ordering::SeqCst)
    }
}

struct FakePeerCtx {
    online: Mutex<HashSet<String>>,
    tokens: Mutex<HashMap<String, String>>,
}
impl InputPeerContext for FakePeerCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        self.online.lock().unwrap().iter().cloned().collect()
    }
    fn lookup_peer_auth_token(&self, device_id: &str) -> Option<String> {
        self.tokens.lock().unwrap().get(device_id).cloned()
    }
}

struct TestCallbacks {
    peer_ctx: Arc<FakePeerCtx>,
    input: Arc<InputService>,
}
impl ServerCallbacks for TestCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        self.peer_ctx.lookup_peer_auth_token(device_id)
    }
    fn on_client_paired(&self, _credential: StoredTrustedDevice) -> AppResult<()> {
        Ok(())
    }
    fn on_client_revoked(&self, _device_id: &str) -> AppResult<()> {
        Ok(())
    }
    fn on_pairing_session_changed(&self, _session: Option<ServerPairingSessionState>) {}
    fn on_connected_clients_changed(&self, client_ids: HashSet<String>) {
        *self.peer_ctx.online.lock().unwrap() = client_ids;
    }
    fn on_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        let input = Arc::clone(&self.input);
        tokio::spawn(async move {
            input
                .handle_incoming_envelope(peer_device_id, envelope)
                .await;
        });
    }
}

#[derive(Debug)]
struct FingerprintVerifier {
    expected_fp: String,
}
impl ServerCertVerifier for FingerprintVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        let actual = fingerprint_from_der(end_entity.as_ref());
        if constant_time_eq(&actual, &self.expected_fp) {
            Ok(ServerCertVerified::assertion())
        } else {
            Err(TlsError::General("cert fingerprint mismatch".into()))
        }
    }
    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        Ok(HandshakeSignatureValid::assertion())
    }
    fn verify_tls13_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        Ok(HandshakeSignatureValid::assertion())
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        vec![
            SignatureScheme::ECDSA_NISTP256_SHA256,
            SignatureScheme::RSA_PSS_SHA256,
            SignatureScheme::ED25519,
        ]
    }
}

#[tokio::test]
async fn phase5_wss_negotiation_udp_input_typing_privacy_and_revocation() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let server_fp = identity.cert_fingerprint.clone();
    let clock = Arc::new(ManualClock(AtomicI64::new(1_767_016_000_000)));
    let cancel = CancellationToken::new();

    let mut tokens = HashMap::new();
    let token = "tok_phase5_secret_123456".to_string();
    tokens.insert("phone-1".to_string(), token.clone());
    let peer_ctx = Arc::new(FakePeerCtx {
        online: Mutex::new(HashSet::new()),
        tokens: Mutex::new(tokens),
    });

    let mock_input = Arc::new(InMemoryInputControlService::new());
    let server_slot: Arc<RwLock<Option<Arc<HttpsWssServer>>>> = Arc::new(RwLock::new(None));
    let input_svc = Arc::new(InputService::new(
        Arc::clone(&mock_input) as Arc<dyn InputControlService>,
        Arc::new(UdpInputListener::new()),
        Arc::clone(&clock) as Arc<dyn Clock>,
        Arc::clone(&server_slot),
        Arc::clone(&peer_ctx) as Arc<dyn InputPeerContext>,
    ));
    let start_snap = input_svc
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await;
    assert!(start_snap.udp_port.is_some());

    let callbacks = Arc::new(TestCallbacks {
        peer_ctx,
        input: Arc::clone(&input_svc),
    });
    let server = Arc::new(HttpsWssServer::new(
        identity,
        "Test-PC".into(),
        "windows".into(),
        None,
        PAIRING_SESSION_TTL_SECS,
        PAIRING_MAX_ATTEMPTS,
        clock,
        callbacks,
    ));
    let wss_port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");
    *server_slot.write().await = Some(server);

    #[allow(deprecated)]
    let tls_cfg = ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(FingerprintVerifier {
            expected_fp: server_fp,
        }))
        .with_no_client_auth();
    let connector = TlsConnector::from(Arc::new(tls_cfg));
    let tcp = TcpStream::connect(("127.0.0.1", wss_port)).await.unwrap();
    let tls_stream = connector
        .connect(ServerName::try_from("localhost").unwrap(), tcp)
        .await
        .unwrap();

    let mut req = format!("wss://127.0.0.1:{wss_port}/api/v1/ws")
        .into_client_request()
        .unwrap();
    req.headers_mut()
        .insert(HEADER_DEVICE_ID, HeaderValue::from_static("phone-1"));
    req.headers_mut().insert(
        HEADER_AUTHORIZATION,
        HeaderValue::from_static("Bearer tok_phase5_secret_123456"),
    );
    let (ws_stream, _) = tokio_tungstenite::client_async(req, tls_stream)
        .await
        .expect("ws connect");
    let (mut ws_tx, mut ws_rx) = ws_stream.split();

    // 1. Negotiate UDP fast-path over WSS.
    let udp_req = WireEnvelope::new("u-1", EVENT_INPUT_UDP_REQ, 1_767_016_000_001, Map::new());
    ws_tx
        .send(Message::Text(udp_req.encode().unwrap().into()))
        .await
        .unwrap();

    let msg = tokio::time::timeout(Duration::from_secs(3), ws_rx.next())
        .await
        .expect("timeout udp_ready")
        .expect("stream ended")
        .expect("ws error");
    let Message::Text(raw) = msg else {
        panic!("expected text frame");
    };
    let ready = WireEnvelope::decode(raw.as_str()).expect("valid udp_ready");
    assert_eq!(ready.event_type, EVENT_INPUT_UDP_READY);
    assert_eq!(ready.payload["enabled"], json!(true));
    let udp_port = ready.payload["udpPort"].as_u64().unwrap() as u16;
    let session_id = ready.payload["sessionId"].as_str().unwrap().to_string();

    // 2. Send signed UDP move + scroll datagrams.
    let udp_client = UdpSocket::bind(("127.0.0.1", 0)).await.unwrap();
    let dest = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), udp_port);
    let mv = UdpInputDatagram::signed(
        "phone-1",
        &session_id,
        &token,
        1,
        UdpInputKind::Move,
        12,
        -6,
    );
    let sc = UdpInputDatagram::signed(
        "phone-1",
        &session_id,
        &token,
        2,
        UdpInputKind::Scroll,
        0,
        -3,
    );
    udp_client.send_to(&mv.to_bytes(), dest).await.unwrap();
    udp_client.send_to(&sc.to_bytes(), dest).await.unwrap();

    // 3. Send WSS click, private text, special key, and movie hotkey.
    let mut click_p = Map::new();
    click_p.insert("button".into(), json!("left"));
    click_p.insert("action".into(), json!("double_click"));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("c-1", EVENT_INPUT_POINTER_CLICK, 1_767_016_000_010, click_p)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();

    let secret_typed = "SuperSecretPassword123!";
    let mut text_p = Map::new();
    text_p.insert("text".into(), json!(secret_typed));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("t-1", EVENT_INPUT_KEY_TEXT, 1_767_016_000_020, text_p)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();

    let mut key_p = Map::new();
    key_p.insert("key".into(), json!("enter"));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("k-1", EVENT_INPUT_KEY_SPECIAL, 1_767_016_000_030, key_p)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();

    let mut hk_p = Map::new();
    hk_p.insert("hotkey".into(), json!("fullscreen"));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("h-1", EVENT_INPUT_HOTKEY, 1_767_016_000_040, hk_p)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();

    let mut wake_p = Map::new();
    wake_p.insert("hotkey".into(), json!("screen_wake"));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("h-2", EVENT_INPUT_HOTKEY, 1_767_016_000_045, wake_p)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();

    // Wait briefly until all 7 actions are recorded.
    let mut actions = Vec::new();
    for _ in 0..40 {
        actions = mock_input.recorded_actions();
        if actions.len() >= 7 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }

    assert!(actions.contains(&RecordedInputAction::Move { dx: 12, dy: -6 }));
    assert!(actions.contains(&RecordedInputAction::Scroll { dx: 0, dy: -3 }));
    assert!(actions.contains(&RecordedInputAction::Click {
        button: PointerButton::Left,
        action: PointerClickAction::DoubleClick,
    }));
    assert!(actions.contains(&RecordedInputAction::TypeText(secret_typed.into())));
    assert!(actions.contains(&RecordedInputAction::SpecialKey(SpecialKey::Enter)));
    assert!(actions.contains(&RecordedInputAction::MovieHotkey(MovieHotkey::Fullscreen)));
    assert!(actions.contains(&RecordedInputAction::MovieHotkey(MovieHotkey::ScreenWake)));

    let snap = input_svc.snapshot();
    assert!(!snap.last_event_summary.contains(secret_typed));

    // 4. Revoking peer drops subsequent signed UDP packets.
    input_svc.on_peer_revoked("phone-1");
    let count_before = mock_input.recorded_actions().len();
    let after_revoke =
        UdpInputDatagram::signed("phone-1", &session_id, &token, 3, UdpInputKind::Move, 9, 9);
    udp_client
        .send_to(&after_revoke.to_bytes(), dest)
        .await
        .unwrap();
    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(mock_input.recorded_actions().len(), count_before);

    cancel.cancel();
}
