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
use lanbeam_hub_lib::core::network::wol::WolService;
use lanbeam_hub_lib::core::platform::audio_endpoints_win::{
    AudioEndpointCategory, AudioOutputService, InMemoryAudioOutputService, LocalAudioEndpoint,
};
use lanbeam_hub_lib::core::platform::telemetry_win::{
    InMemorySystemTelemetryService, LocalHostTelemetry, SystemTelemetryService,
};
use lanbeam_hub_lib::core::protocol::constants::{
    EVENT_AUDIO_ENDPOINTS, EVENT_AUDIO_SWITCH, EVENT_HUD_BATTERY, EVENT_HUD_TELEMETRY,
    EVENT_HUD_TELEMETRY_REQ, HEADER_AUTHORIZATION, HEADER_DEVICE_ID, PAIRING_MAX_ATTEMPTS,
    PAIRING_SESSION_TTL_SECS,
};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{
    fingerprint_from_der, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::hmac_verifier::constant_time_eq;
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use lanbeam_hub_lib::domain::hud_service::{HudPeerContext, HudService};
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

struct FakeWol;
impl WolService for FakeWol {
    fn send_magic_packet(
        &self,
        _mac_address: &str,
        _last_known_host: Option<&str>,
        _port: u16,
        _target_overrides: Option<&[String]>,
    ) -> AppResult<usize> {
        Ok(1)
    }
}

struct FakePeerCtx {
    online: Mutex<HashSet<String>>,
    names: Mutex<HashMap<String, String>>,
}
impl HudPeerContext for FakePeerCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        self.online.lock().unwrap().iter().cloned().collect()
    }
    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.names.lock().unwrap().get(device_id).cloned()
    }
}

struct TestCallbacks {
    tokens: Mutex<HashMap<String, String>>,
    peer_ctx: Arc<FakePeerCtx>,
    hud: Arc<HudService>,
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
        let hud = Arc::clone(&self.hud);
        tokio::spawn(async move {
            hud.handle_incoming_envelope(peer_device_id, envelope).await;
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
async fn phase6_hud_telemetry_audio_switch_and_battery_alert_loopback() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let server_fp = identity.cert_fingerprint.clone();
    let clock = Arc::new(ManualClock(AtomicI64::new(1_767_017_000_000)));
    let cancel = CancellationToken::new();

    let telemetry = Arc::new(InMemorySystemTelemetryService::new(
        Some(LocalHostTelemetry {
            cpu_percent: 32,
            ram_used_mb: 12288,
            ram_total_mb: 32768,
            disk_free_gb: 240,
            disk_total_gb: 930,
            uptime_sec: 3600,
            host_label: "Gaming-PC".into(),
        }),
        None,
    ));
    let audio = Arc::new(InMemoryAudioOutputService::new(vec![
        LocalAudioEndpoint {
            id: "ep-speakers".into(),
            name: "Speakers (Realtek)".into(),
            category: AudioEndpointCategory::Speakers,
            is_default: true,
        },
        LocalAudioEndpoint {
            id: "ep-headphones".into(),
            name: "Headphones (XM5)".into(),
            category: AudioEndpointCategory::Headphones,
            is_default: false,
        },
    ]));
    let mut names = HashMap::new();
    names.insert("phone-1".to_string(), "Pixel-8".to_string());
    let peer_ctx = Arc::new(FakePeerCtx {
        online: Mutex::new(HashSet::new()),
        names: Mutex::new(names),
    });
    let server_slot: Arc<RwLock<Option<Arc<HttpsWssServer>>>> = Arc::new(RwLock::new(None));
    let hud = Arc::new(HudService::new(
        Arc::clone(&telemetry) as Arc<dyn SystemTelemetryService>,
        Arc::clone(&audio) as Arc<dyn AudioOutputService>,
        Arc::new(FakeWol),
        Arc::clone(&clock) as Arc<dyn Clock>,
        Arc::clone(&server_slot),
        Arc::clone(&peer_ctx) as Arc<dyn HudPeerContext>,
    ));
    hud.initialize().await.expect("init hud");

    let mut tokens = HashMap::new();
    tokens.insert(
        "phone-1".to_string(),
        "tok_phase6_secret_123456".to_string(),
    );
    let callbacks = Arc::new(TestCallbacks {
        tokens: Mutex::new(tokens),
        peer_ctx,
        hud: Arc::clone(&hud),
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
    let port = server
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
    let tcp = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    let tls_stream = connector
        .connect(ServerName::try_from("localhost").unwrap(), tcp)
        .await
        .unwrap();

    let mut req = format!("wss://127.0.0.1:{port}/api/v1/ws")
        .into_client_request()
        .unwrap();
    req.headers_mut()
        .insert(HEADER_DEVICE_ID, HeaderValue::from_static("phone-1"));
    req.headers_mut().insert(
        HEADER_AUTHORIZATION,
        HeaderValue::from_static("Bearer tok_phase6_secret_123456"),
    );
    let (ws_stream, _) = tokio_tungstenite::client_async(req, tls_stream)
        .await
        .expect("ws connect");
    let (mut ws_tx, mut ws_rx) = ws_stream.split();

    // 1. Request telemetry -> receive hud.telemetry + audio.endpoints.
    ws_tx
        .send(Message::Text(
            WireEnvelope::new(
                "h-1",
                EVENT_HUD_TELEMETRY_REQ,
                1_767_017_000_001,
                Map::new(),
            )
            .encode()
            .unwrap()
            .into(),
        ))
        .await
        .unwrap();

    let mut got_tel = false;
    let mut got_audio = false;
    for _ in 0..2 {
        let env = recv_envelope(&mut ws_rx).await;
        if env.event_type == EVENT_HUD_TELEMETRY {
            assert_eq!(env.payload["cpuPercent"], json!(32));
            assert_eq!(env.payload["hostLabel"], json!("Gaming-PC"));
            got_tel = true;
        } else if env.event_type == EVENT_AUDIO_ENDPOINTS {
            assert_eq!(env.payload["endpoints"].as_array().unwrap().len(), 2);
            got_audio = true;
        }
    }
    assert!(got_tel && got_audio);

    // 2. Switch to valid endpoint -> default flips and updated audio.endpoints broadcasts.
    let mut sw = Map::new();
    sw.insert("endpointId".into(), json!("ep-headphones"));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("a-1", EVENT_AUDIO_SWITCH, 1_767_017_000_100, sw)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();

    let updated_audio = recv_envelope(&mut ws_rx).await;
    assert_eq!(updated_audio.event_type, EVENT_AUDIO_ENDPOINTS);
    let eps = updated_audio.payload["endpoints"].as_array().unwrap();
    assert!(eps
        .iter()
        .any(|e| e["id"] == "ep-headphones" && e["isDefault"] == true));

    // 3. Unknown endpoint ID is safely ignored.
    let mut bad_sw = Map::new();
    bad_sw.insert("endpointId".into(), json!("ep-nonexistent"));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("a-2", EVENT_AUDIO_SWITCH, 1_767_017_000_200, bad_sw)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();
    tokio::time::sleep(Duration::from_millis(50)).await;
    let current = hud.snapshot();
    assert!(current
        .audio_outputs
        .iter()
        .any(|e| e.id == "ep-headphones" && e.is_default));

    // 4. Low battery alert stored and cleared on revoke.
    let mut bat = Map::new();
    bat.insert("percent".into(), json!(15));
    bat.insert("isCharging".into(), json!(false));
    ws_tx
        .send(Message::Text(
            WireEnvelope::new("b-1", EVENT_HUD_BATTERY, 1_767_017_000_300, bat)
                .encode()
                .unwrap()
                .into(),
        ))
        .await
        .unwrap();

    for _ in 0..20 {
        if !hud.snapshot().peer_batteries.is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    let batteries = hud.snapshot().peer_batteries;
    assert_eq!(batteries.len(), 1);
    assert!(batteries[0].is_low_battery);
    assert_eq!(batteries[0].device_name, "Pixel-8");

    hud.on_peer_revoked("phone-1");
    assert!(hud.snapshot().peer_batteries.is_empty());

    cancel.cancel();
}
