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
use lanbeam_hub_lib::core::platform::media_control_win::{
    InMemoryMediaControlService, LocalMediaState, MediaPlayerKind,
};
use lanbeam_hub_lib::core::platform::power_control_win::{
    NoopPowerActionExecutor, PowerTimerService,
};
use lanbeam_hub_lib::core::protocol::constants::{
    EVENT_MEDIA_COMMAND, EVENT_MEDIA_STATE, EVENT_MEDIA_STATE_REQ, EVENT_POWER_CANCEL,
    EVENT_POWER_SCHEDULE, EVENT_POWER_TICK, HEADER_AUTHORIZATION, HEADER_DEVICE_ID,
    PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS,
};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{
    fingerprint_from_der, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::hmac_verifier::constant_time_eq;
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use lanbeam_hub_lib::domain::remote_service::{RemotePeerContext, RemoteService};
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
impl ManualClock {
    fn new(start_ms: i64) -> Self {
        Self(AtomicI64::new(start_ms))
    }
}
impl Clock for ManualClock {
    fn now_ms(&self) -> i64 {
        self.0.load(Ordering::SeqCst)
    }
}

struct FakePeerCtx(Mutex<HashSet<String>>);
impl RemotePeerContext for FakePeerCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        self.0.lock().unwrap().iter().cloned().collect()
    }
}

struct TestCallbacks {
    tokens: Mutex<HashMap<String, String>>,
    peer_ctx: Arc<FakePeerCtx>,
    remote: Arc<RemoteService>,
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
        *self.peer_ctx.0.lock().unwrap() = client_ids;
    }
    fn on_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        let remote = Arc::clone(&self.remote);
        tokio::spawn(async move {
            remote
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
async fn phase4_remote_media_and_power_timer_wss_loopback() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let server_fp = identity.cert_fingerprint.clone();
    let clock = Arc::new(ManualClock::new(1_767_015_000_000));
    let cancel = CancellationToken::new();

    let media_mock = Arc::new(InMemoryMediaControlService::new(LocalMediaState {
        volume_percent: 45,
        is_muted: false,
        active_player_name: "PotPlayer".into(),
        active_player_title: "Blade Runner 2049".into(),
        player_kind: MediaPlayerKind::PotPlayer,
    }));
    let power_timer = Arc::new(PowerTimerService::new(
        Arc::new(NoopPowerActionExecutor),
        Arc::clone(&clock) as Arc<dyn Clock>,
        cancel.clone(),
    ));
    let server_slot: Arc<RwLock<Option<Arc<HttpsWssServer>>>> = Arc::new(RwLock::new(None));
    let peer_ctx = Arc::new(FakePeerCtx(Mutex::new(HashSet::new())));
    let remote = Arc::new(RemoteService::new(
        Arc::clone(&media_mock)
            as Arc<dyn lanbeam_hub_lib::core::platform::media_control_win::MediaControlService>,
        power_timer,
        Arc::clone(&clock) as Arc<dyn Clock>,
        Arc::clone(&server_slot),
        Arc::clone(&peer_ctx) as Arc<dyn RemotePeerContext>,
    ));
    remote.initialize().await.expect("init remote");
    remote.start_background_tasks(cancel.clone());

    let mut tokens = HashMap::new();
    tokens.insert(
        "phone-1".to_string(),
        "tok_phase4_secret_123456".to_string(),
    );
    let callbacks = Arc::new(TestCallbacks {
        tokens: Mutex::new(tokens),
        peer_ctx,
        remote: Arc::clone(&remote),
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
        HeaderValue::from_static("Bearer tok_phase4_secret_123456"),
    );

    let (ws_stream, _) = tokio_tungstenite::client_async(req, tls_stream)
        .await
        .expect("ws connect");
    let (mut ws_tx, mut ws_rx) = ws_stream.split();

    // 1. Request remote state -> receive media.state + power.tick.
    let req_env = WireEnvelope::new(
        "req-1",
        EVENT_MEDIA_STATE_REQ,
        1_767_015_000_001,
        Map::new(),
    );
    ws_tx
        .send(Message::Text(req_env.encode().unwrap().into()))
        .await
        .unwrap();

    let mut got_media = false;
    let mut got_power = false;
    for _ in 0..2 {
        let env = recv_envelope(&mut ws_rx).await;
        if env.event_type == EVENT_MEDIA_STATE {
            assert_eq!(env.payload["volumePercent"], json!(45));
            assert_eq!(env.payload["activePlayerName"], json!("PotPlayer"));
            got_media = true;
        } else if env.event_type == EVENT_POWER_TICK {
            assert_eq!(env.payload["active"], json!(false));
            got_power = true;
        }
    }
    assert!(got_media && got_power);

    // 2. Send media commands -> verify mock recorded them & updated media.state arrives.
    for (id, action, value) in [
        ("cmd-1", "play_pause", None),
        ("cmd-2", "seek_back", None),
        ("cmd-3", "volume_set", Some(80)),
    ] {
        let mut p = Map::new();
        p.insert("action".into(), json!(action));
        if let Some(v) = value {
            p.insert("value".into(), json!(v));
        }
        let env = WireEnvelope::new(id, EVENT_MEDIA_COMMAND, 1_767_015_000_100, p);
        ws_tx
            .send(Message::Text(env.encode().unwrap().into()))
            .await
            .unwrap();
    }

    let mut saw_vol_80 = false;
    for _ in 0..5 {
        let env = recv_envelope(&mut ws_rx).await;
        if env.event_type == EVENT_MEDIA_STATE && env.payload["volumePercent"] == json!(80) {
            saw_vol_80 = true;
            break;
        }
    }
    assert!(saw_vol_80);
    let recorded = media_mock.recorded_commands();
    assert!(recorded.contains(&("play_pause".into(), None)));
    assert!(recorded.contains(&("seek_back".into(), None)));
    assert!(recorded.contains(&("volume_set".into(), Some(80))));

    // 3. Schedule sleep timer -> receive active power.tick.
    let mut sched = Map::new();
    sched.insert("mode".into(), json!("sleep"));
    sched.insert("durationSec".into(), json!(120));
    let sched_env = WireEnvelope::new("pwr-1", EVENT_POWER_SCHEDULE, 1_767_015_000_200, sched);
    ws_tx
        .send(Message::Text(sched_env.encode().unwrap().into()))
        .await
        .unwrap();

    let mut saw_active_sleep = false;
    for _ in 0..4 {
        let env = recv_envelope(&mut ws_rx).await;
        if env.event_type == EVENT_POWER_TICK && env.payload["active"] == json!(true) {
            assert_eq!(env.payload["mode"], json!("sleep"));
            assert_eq!(env.payload["remainingSec"], json!(120));
            saw_active_sleep = true;
            break;
        }
    }
    assert!(saw_active_sleep);

    // 4. Cancel power timer -> receive inactive power.tick.
    let cancel_env = WireEnvelope::new("pwr-2", EVENT_POWER_CANCEL, 1_767_015_000_300, Map::new());
    ws_tx
        .send(Message::Text(cancel_env.encode().unwrap().into()))
        .await
        .unwrap();

    let mut saw_cancelled = false;
    for _ in 0..4 {
        let env = recv_envelope(&mut ws_rx).await;
        if env.event_type == EVENT_POWER_TICK && env.payload["active"] == json!(false) {
            assert_eq!(env.payload["remainingSec"], json!(0));
            saw_cancelled = true;
            break;
        }
    }
    assert!(saw_cancelled);

    cancel.cancel();
}
