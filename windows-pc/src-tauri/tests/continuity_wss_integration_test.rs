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
use lanbeam_hub_lib::core::platform::media_control_win::{LocalMediaState, MediaControlService};
use lanbeam_hub_lib::core::protocol::constants::{
    EVENT_CALL_STATE, EVENT_LOCATOR_RING, EVENT_LOCATOR_STATE, EVENT_NOTIFICATION_MIRROR,
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, MAX_LOCATOR_RING_DURATION_SEC,
    MAX_MIRRORED_OTP_HISTORY, PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS,
};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{
    fingerprint_from_der, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::hmac_verifier::constant_time_eq;
use lanbeam_hub_lib::domain::continuity_service::{
    ContinuityPeerContext, ContinuityService, OtpClipboardWriter,
};
use lanbeam_hub_lib::domain::entities::{ContinuitySettings, PhoneCallState, StoredTrustedDevice};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, Error as TlsError, SignatureScheme};
use serde_json::{json, Map};
use tokio::net::TcpStream;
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

struct FakeMediaControl {
    commands: Mutex<Vec<String>>,
}
impl MediaControlService for FakeMediaControl {
    fn read_media_state(&self) -> LocalMediaState {
        LocalMediaState::default()
    }
    fn execute_command(&self, action: &str, _value: Option<i32>) -> LocalMediaState {
        self.commands.lock().unwrap().push(action.to_string());
        LocalMediaState::default()
    }
}

struct FakeOtpClipboard {
    copied: Mutex<Vec<String>>,
}
impl OtpClipboardWriter for FakeOtpClipboard {
    fn write_otp(&self, raw_code: &str) -> AppResult<()> {
        self.copied.lock().unwrap().push(raw_code.to_string());
        Ok(())
    }
}

struct FakePeerCtx {
    online: Mutex<HashSet<String>>,
    active_target: Mutex<Option<String>>,
    names: Mutex<HashMap<String, String>>,
    settings: Mutex<ContinuitySettings>,
}
impl ContinuityPeerContext for FakePeerCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        self.online.lock().unwrap().iter().cloned().collect()
    }
    fn active_target_peer_id(&self) -> Option<String> {
        self.active_target.lock().unwrap().clone()
    }
    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.names.lock().unwrap().get(device_id).cloned()
    }
    fn load_continuity_settings(&self) -> ContinuitySettings {
        *self.settings.lock().unwrap()
    }
    fn save_continuity_settings(&self, settings: ContinuitySettings) -> AppResult<()> {
        *self.settings.lock().unwrap() = settings;
        Ok(())
    }
}

struct TestCallbacks {
    tokens: Mutex<HashMap<String, String>>,
    peer_ctx: Arc<FakePeerCtx>,
    continuity: Arc<ContinuityService>,
}
impl ServerCallbacks for TestCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        self.tokens.lock().unwrap().get(device_id).cloned()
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
        let continuity = Arc::clone(&self.continuity);
        tokio::spawn(async move {
            continuity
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

async fn recv_envelope(
    ws_rx: &mut (impl StreamExt<Item = Result<Message, tokio_tungstenite::tungstenite::Error>> + Unpin),
) -> WireEnvelope {
    let msg = tokio::time::timeout(Duration::from_secs(3), ws_rx.next())
        .await
        .expect("timed out waiting for WS envelope")
        .expect("stream ended")
        .expect("ws error");
    let Message::Text(raw) = msg else {
        panic!("expected text frame, got {msg:?}");
    };
    WireEnvelope::decode(raw.as_str()).expect("valid envelope")
}

#[tokio::test]
async fn continuity_wss_call_otp_locator_and_revoke_lifecycle() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let server_fp = identity.cert_fingerprint.clone();

    let clock = Arc::new(ManualClock(AtomicI64::new(1_767_018_000_000)));
    let media = Arc::new(FakeMediaControl {
        commands: Mutex::new(Vec::new()),
    });
    let clipboard = Arc::new(FakeOtpClipboard {
        copied: Mutex::new(Vec::new()),
    });
    let peer_ctx = Arc::new(FakePeerCtx {
        online: Mutex::new(HashSet::new()),
        active_target: Mutex::new(Some("phone-1".to_string())),
        names: Mutex::new(HashMap::from([(
            "phone-1".to_string(),
            "Pixel-8".to_string(),
        )])),
        settings: Mutex::new(ContinuitySettings::default()),
    });
    let server_slot = Arc::new(RwLock::new(None));
    let continuity = Arc::new(ContinuityService::new(
        Arc::clone(&media) as Arc<dyn MediaControlService>,
        Arc::clone(&clipboard) as Arc<dyn OtpClipboardWriter>,
        Arc::clone(&clock) as Arc<dyn Clock>,
        Arc::clone(&server_slot),
        Arc::clone(&peer_ctx) as Arc<dyn ContinuityPeerContext>,
    ));

    let callbacks = Arc::new(TestCallbacks {
        tokens: Mutex::new(HashMap::from([(
            "phone-1".to_string(),
            "tok_continuity_test".to_string(),
        )])),
        peer_ctx: Arc::clone(&peer_ctx),
        continuity: Arc::clone(&continuity),
    });

    let server = Arc::new(HttpsWssServer::new(
        identity,
        "Test-PC".to_string(),
        "windows".to_string(),
        None,
        PAIRING_SESSION_TTL_SECS,
        PAIRING_MAX_ATTEMPTS,
        Arc::clone(&clock) as Arc<dyn Clock>,
        callbacks,
    ));

    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");
    *server_slot.write().await = Some(Arc::clone(&server));

    // Connect pinned TLS 1.3 WSS client
    #[allow(deprecated)]
    let client_cfg = ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(FingerprintVerifier {
            expected_fp: server_fp,
        }))
        .with_no_client_auth();
    let connector = TlsConnector::from(Arc::new(client_cfg));
    let tcp = TcpStream::connect(format!("127.0.0.1:{port}"))
        .await
        .expect("tcp connect");
    let server_name = ServerName::try_from("127.0.0.1").expect("server name");
    let tls = connector
        .connect(server_name, tcp)
        .await
        .expect("tls handshake");

    let mut req = format!("wss://127.0.0.1:{port}/api/v1/ws")
        .into_client_request()
        .expect("ws request");
    req.headers_mut()
        .insert(HEADER_DEVICE_ID, HeaderValue::from_static("phone-1"));
    req.headers_mut().insert(
        HEADER_AUTHORIZATION,
        HeaderValue::from_static("Bearer tok_continuity_test"),
    );

    let (ws, _) = tokio_tungstenite::client_async(req, tls)
        .await
        .expect("ws upgrade");
    let (mut ws_tx, mut ws_rx) = ws.split();

    let mut sub = continuity.subscribe();

    // 1. Call auto-pause single-pause invariant (ringing -> offhook -> idle with auto-resume)
    let mut ring_payload = Map::new();
    ring_payload.insert("state".into(), json!("ringing"));
    ring_payload.insert("deviceName".into(), json!("Pixel-8"));
    let ring_env = WireEnvelope::new("call-1", EVENT_CALL_STATE, 1_767_018_000_001, ring_payload);
    ws_tx
        .send(Message::Text(ring_env.encode().unwrap().into()))
        .await
        .unwrap();

    tokio::time::timeout(Duration::from_secs(2), sub.changed())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        sub.borrow().status.active_call_state,
        PhoneCallState::Ringing
    );
    assert!(sub.borrow().status.paused_by_call);
    assert_eq!(media.commands.lock().unwrap().len(), 1);
    assert_eq!(media.commands.lock().unwrap()[0], "play_pause");

    let mut offhook_payload = Map::new();
    offhook_payload.insert("state".into(), json!("offhook"));
    let offhook_env = WireEnvelope::new(
        "call-2",
        EVENT_CALL_STATE,
        1_767_018_000_002,
        offhook_payload,
    );
    ws_tx
        .send(Message::Text(offhook_env.encode().unwrap().into()))
        .await
        .unwrap();

    tokio::time::timeout(Duration::from_secs(2), sub.changed())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        sub.borrow().status.active_call_state,
        PhoneCallState::Offhook
    );
    assert_eq!(
        media.commands.lock().unwrap().len(),
        1,
        "must never double-pause on ringing -> offhook"
    );

    continuity
        .update_settings(ContinuitySettings {
            auto_pause_on_call: true,
            auto_resume_after_call: true,
            auto_copy_otp: true,
        })
        .expect("update settings");
    let _ = sub.borrow_and_update();

    let mut idle_payload = Map::new();
    idle_payload.insert("state".into(), json!("idle"));
    let idle_env = WireEnvelope::new("call-3", EVENT_CALL_STATE, 1_767_018_000_003, idle_payload);
    ws_tx
        .send(Message::Text(idle_env.encode().unwrap().into()))
        .await
        .unwrap();

    tokio::time::timeout(Duration::from_secs(2), sub.changed())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(sub.borrow().status.active_call_state, PhoneCallState::Idle);
    assert!(!sub.borrow().status.paused_by_call);
    assert_eq!(media.commands.lock().unwrap().len(), 2);

    // 2. OTP mirror, auto-copy, history cap (10), and Debug redaction
    for idx in 0..12 {
        let mut np = Map::new();
        np.insert("appName".into(), json!("Messages"));
        np.insert("title".into(), json!("Bank Alert"));
        np.insert(
            "body".into(),
            json!(format!("Your login code is 492 8{:02}. Do not share.", idx)),
        );
        let env = WireEnvelope::new(
            format!("otp-{idx}"),
            EVENT_NOTIFICATION_MIRROR,
            1_767_018_000_010 + idx,
            np,
        );
        ws_tx
            .send(Message::Text(env.encode().unwrap().into()))
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(2), sub.changed())
            .await
            .unwrap()
            .unwrap();
    }

    let snap = continuity.snapshot();
    assert_eq!(snap.notifications.len(), MAX_MIRRORED_OTP_HISTORY);
    assert_eq!(snap.status.latest_otp.as_deref(), Some("492811"));
    assert_eq!(snap.status.latest_otp_formatted.as_deref(), Some("492 811"));
    assert_eq!(
        clipboard.copied.lock().unwrap().last().map(String::as_str),
        Some("492811")
    );

    let notif_dbg = format!("{:?}", snap.notifications[0]);
    assert!(!notif_dbg.contains("492811"));
    assert!(!notif_dbg.contains("Bank Alert"));
    assert!(!notif_dbg.contains("Do not share"));
    let status_dbg = format!("{:?}", snap.status);
    assert!(!status_dbg.contains("492811"));

    continuity
        .clear_notifications()
        .expect("clear notifications");
    let cleared = continuity.snapshot();
    assert!(cleared.notifications.is_empty());
    assert!(cleared.status.latest_otp.is_none());

    // 3. Find My Phone start (clamped to 60s), locator_state sync, and stop
    let ring_snap = continuity
        .ring_phone(None, Some(999))
        .await
        .expect("ring phone");
    assert!(ring_snap.status.is_phone_ringing);
    let rx_start = recv_envelope(&mut ws_rx).await;
    assert_eq!(rx_start.event_type, EVENT_LOCATOR_RING);
    assert_eq!(rx_start.payload["action"], "start");
    assert_eq!(
        rx_start.payload["durationSec"],
        MAX_LOCATOR_RING_DURATION_SEC
    );

    let _ = sub.borrow_and_update();
    let mut loc_payload = Map::new();
    loc_payload.insert("ringing".into(), json!(false));
    let loc_env = WireEnvelope::new("loc-1", EVENT_LOCATOR_STATE, 1_767_018_000_050, loc_payload);
    ws_tx
        .send(Message::Text(loc_env.encode().unwrap().into()))
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(2), sub.changed())
        .await
        .unwrap()
        .unwrap();
    assert!(!sub.borrow().status.is_phone_ringing);

    let _ = continuity
        .ring_phone(None, Some(15))
        .await
        .expect("ring phone 15s");
    let _ = recv_envelope(&mut ws_rx).await;
    let stop_snap = continuity.stop_phone_ring(None).await.expect("stop ring");
    assert!(!stop_snap.status.is_phone_ringing);
    let rx_stop = recv_envelope(&mut ws_rx).await;
    assert_eq!(rx_stop.event_type, EVENT_LOCATOR_RING);
    assert_eq!(rx_stop.payload["action"], "stop");

    // 4. Peer revocation cleanup
    let _ = sub.borrow_and_update();
    let mut call_again = Map::new();
    call_again.insert("state".into(), json!("ringing"));
    let call_env = WireEnvelope::new("call-4", EVENT_CALL_STATE, 1_767_018_000_060, call_again);
    ws_tx
        .send(Message::Text(call_env.encode().unwrap().into()))
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(2), sub.changed())
        .await
        .unwrap()
        .unwrap();
    let _ = continuity.ring_phone(None, Some(20)).await;
    assert!(continuity.snapshot().status.paused_by_call);
    assert!(continuity.snapshot().status.is_phone_ringing);

    continuity.on_peer_revoked("phone-1");
    let after_revoke = continuity.snapshot();
    assert_eq!(after_revoke.status.active_call_state, PhoneCallState::Idle);
    assert!(!after_revoke.status.paused_by_call);
    assert!(!after_revoke.status.is_phone_ringing);

    cancel.cancel();
}
