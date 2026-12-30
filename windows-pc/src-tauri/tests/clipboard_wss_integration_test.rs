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
use lanbeam_hub_lib::core::platform::clipboard_win::{
    ClipboardLoopGuard, ClipboardProvider, InMemoryClipboardProvider, UrlLauncher,
};
use lanbeam_hub_lib::core::protocol::constants::{
    EVENT_CLIPBOARD_PULL_REQ, EVENT_CLIPBOARD_PULL_RES, EVENT_CLIPBOARD_PUSH, EVENT_URL_OPEN,
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS,
};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{
    fingerprint_from_der, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::hmac_verifier::constant_time_eq;
use lanbeam_hub_lib::domain::clipboard_service::{ClipboardPeerContext, ClipboardService};
use lanbeam_hub_lib::domain::entities::{
    BeamDirection, BeamItemKind, BeamTarget, StoredTrustedDevice,
};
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

struct MockUrlLauncher {
    opened: Mutex<Vec<String>>,
}
impl MockUrlLauncher {
    fn new() -> Self {
        Self {
            opened: Mutex::new(Vec::new()),
        }
    }
    fn opened_urls(&self) -> Vec<String> {
        self.opened.lock().unwrap().clone()
    }
}
impl UrlLauncher for MockUrlLauncher {
    fn open_external_url(&self, raw_url: &str) -> AppResult<()> {
        self.opened.lock().unwrap().push(raw_url.to_string());
        Ok(())
    }
}

struct FakePeerCtx {
    peers: Mutex<HashMap<String, String>>,
    online: Mutex<HashSet<String>>,
    auto_sync: Mutex<HashSet<String>>,
}
impl FakePeerCtx {
    fn new() -> Self {
        Self {
            peers: Mutex::new(HashMap::new()),
            online: Mutex::new(HashSet::new()),
            auto_sync: Mutex::new(HashSet::new()),
        }
    }
}
impl ClipboardPeerContext for FakePeerCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        self.online.lock().unwrap().iter().cloned().collect()
    }
    fn active_target_peer_id(&self) -> Option<String> {
        self.online.lock().unwrap().iter().next().cloned()
    }
    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.peers.lock().unwrap().get(device_id).cloned()
    }
    fn load_auto_sync_peer_ids(&self) -> HashSet<String> {
        self.auto_sync.lock().unwrap().clone()
    }
    fn save_auto_sync_peer_ids(&self, peer_ids: HashSet<String>) -> AppResult<()> {
        *self.auto_sync.lock().unwrap() = peer_ids;
        Ok(())
    }
}

struct TestCallbacks {
    tokens: HashMap<String, String>,
    peer_ctx: Arc<FakePeerCtx>,
    clipboard: Arc<ClipboardService>,
}
impl ServerCallbacks for TestCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        self.tokens.get(device_id).cloned()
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
        let clip = Arc::clone(&self.clipboard);
        tokio::spawn(async move {
            clip.handle_incoming_envelope(peer_device_id, envelope)
                .await;
        });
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
async fn connect_wss(
    port: u16,
    server_fp: &str,
    device_id: &str,
    token: &str,
) -> tokio_tungstenite::WebSocketStream<tokio_rustls::client::TlsStream<TcpStream>> {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let tls_cfg = Arc::new(
        ClientConfig::builder_with_provider(Arc::clone(&provider))
            .with_safe_default_protocol_versions()
            .unwrap()
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(PinnedCertVerifier {
                expected_fp: server_fp.to_string(),
                provider,
            }))
            .with_no_client_auth(),
    );
    let ws_url = format!("wss://127.0.0.1:{port}/api/v1/ws");
    let mut req = ws_url.into_client_request().unwrap();
    req.headers_mut()
        .insert(HEADER_DEVICE_ID, HeaderValue::from_str(device_id).unwrap());
    req.headers_mut().insert(
        HEADER_AUTHORIZATION,
        HeaderValue::from_str(&format!("Bearer {token}")).unwrap(),
    );
    let tcp = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    let tls = TlsConnector::from(tls_cfg)
        .connect(ServerName::try_from("localhost").unwrap(), tcp)
        .await
        .unwrap();
    let (ws, _) = tokio_tungstenite::client_async(req, tls).await.unwrap();
    ws
}

#[tokio::test]
async fn phase2_clipboard_push_pull_url_and_autosync_loopback() {
    install_crypto_provider();
    let identity = generate_identity().unwrap();
    let clock = Arc::new(ManualClock::new(1_767_013_000_000));
    let os_clipboard = Arc::new(InMemoryClipboardProvider::new(Some("pre-existing".into())));
    let url_launcher = Arc::new(MockUrlLauncher::new());
    let peer_ctx = Arc::new(FakePeerCtx::new());
    peer_ctx
        .peers
        .lock()
        .unwrap()
        .insert("phone-1".into(), "Pixel-8".into());
    peer_ctx
        .peers
        .lock()
        .unwrap()
        .insert("phone-2".into(), "Tab-S9".into());

    let server_slot: Arc<RwLock<Option<Arc<HttpsWssServer>>>> = Arc::new(RwLock::new(None));
    let clip_service = Arc::new(ClipboardService::new(
        os_clipboard.clone(),
        clock.clone(),
        Arc::clone(&server_slot),
        peer_ctx.clone(),
    ));
    clip_service.set_url_launcher(url_launcher.clone());

    let mut tokens = HashMap::new();
    tokens.insert("phone-1".into(), "tok-phone-1".into());
    tokens.insert("phone-2".into(), "tok-phone-2".into());

    let callbacks = Arc::new(TestCallbacks {
        tokens,
        peer_ctx: peer_ctx.clone(),
        clipboard: Arc::clone(&clip_service),
    });

    let server = Arc::new(HttpsWssServer::new(
        identity.clone(),
        "Gaming-PC".into(),
        "windows".into(),
        None,
        PAIRING_SESSION_TTL_SECS,
        PAIRING_MAX_ATTEMPTS,
        clock.clone(),
        callbacks,
    ));
    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .unwrap();
    *server_slot.write().await = Some(Arc::clone(&server));

    let mut ws1 = connect_wss(port, &identity.cert_fingerprint, "phone-1", "tok-phone-1").await;
    let mut ws2 = connect_wss(port, &identity.cert_fingerprint, "phone-2", "tok-phone-2").await;

    // Wait briefly until both clients register online.
    for _ in 0..40 {
        if peer_ctx.online.lock().unwrap().len() == 2 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert_eq!(peer_ctx.online.lock().unwrap().len(), 2);

    // 1. Incoming clipboard.push with mismatched SHA-256 MUST be dropped.
    let mut bad_payload = Map::new();
    bad_payload.insert("text".into(), json!("tampered"));
    bad_payload.insert("sha256".into(), json!("0".repeat(64)));
    let bad_env = WireEnvelope::new("bad-1", EVENT_CLIPBOARD_PUSH, clock.now_ms(), bad_payload);
    ws1.send(Message::Text(bad_env.encode().unwrap().into()))
        .await
        .unwrap();
    tokio::time::sleep(Duration::from_millis(40)).await;
    assert_eq!(
        os_clipboard.read_text().unwrap().as_deref(),
        Some("pre-existing")
    );

    // 2. Enabling Auto-Sync on phone-1 primes existing clipboard hash (no blast).
    clip_service
        .set_auto_sync_for_peer("phone-1", true)
        .unwrap();
    clip_service.poll_clipboard_for_auto_sync().await;
    assert!(tokio::time::timeout(Duration::from_millis(60), ws1.next())
        .await
        .is_err());

    // 3. Valid incoming clipboard.push updates local clipboard & suppresses echo.
    let remote_text = "hello from pixel";
    let remote_hash = ClipboardLoopGuard::compute_sha256(remote_text);
    let mut push_payload = Map::new();
    push_payload.insert("text".into(), json!(remote_text));
    push_payload.insert("sha256".into(), json!(remote_hash));
    push_payload.insert("autoSync".into(), json!(false));
    let push_env = WireEnvelope::new("push-1", EVENT_CLIPBOARD_PUSH, clock.now_ms(), push_payload);
    ws1.send(Message::Text(push_env.encode().unwrap().into()))
        .await
        .unwrap();
    tokio::time::sleep(Duration::from_millis(50)).await;
    assert_eq!(
        os_clipboard.read_text().unwrap().as_deref(),
        Some(remote_text)
    );
    // Echo suppression: polling must NOT echo back to phone-1.
    clip_service.poll_clipboard_for_auto_sync().await;
    assert!(tokio::time::timeout(Duration::from_millis(60), ws1.next())
        .await
        .is_err());

    // 4. Genuine new local copy auto-syncs ONLY to phone-1 (not phone-2).
    os_clipboard.write_text("fresh pc copy").unwrap();
    clip_service.poll_clipboard_for_auto_sync().await;
    let synced_msg = tokio::time::timeout(Duration::from_secs(2), ws1.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let synced_env = WireEnvelope::decode(synced_msg.to_text().unwrap()).unwrap();
    assert_eq!(synced_env.event_type, EVENT_CLIPBOARD_PUSH);
    assert_eq!(synced_env.payload["text"], "fresh pc copy");
    assert_eq!(synced_env.payload["autoSync"], true);
    assert!(tokio::time::timeout(Duration::from_millis(60), ws2.next())
        .await
        .is_err());

    // 5. Outgoing broadcast reaches BOTH peers.
    clip_service
        .push_clipboard("broadcast msg", BeamTarget::AllOnline)
        .await
        .unwrap();
    let b1 = tokio::time::timeout(Duration::from_secs(2), ws1.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let b2 = tokio::time::timeout(Duration::from_secs(2), ws2.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(
        WireEnvelope::decode(b1.to_text().unwrap()).unwrap().payload["text"],
        "broadcast msg"
    );
    assert_eq!(
        WireEnvelope::decode(b2.to_text().unwrap()).unwrap().payload["text"],
        "broadcast msg"
    );

    // 6. Phone pulls PC clipboard (clipboard.pull_req -> clipboard.pull_res).
    let mut req_payload = Map::new();
    req_payload.insert("requestId".into(), json!("pull-99"));
    let pull_req = WireEnvelope::new(
        "pr-1",
        EVENT_CLIPBOARD_PULL_REQ,
        clock.now_ms(),
        req_payload,
    );
    ws1.send(Message::Text(pull_req.encode().unwrap().into()))
        .await
        .unwrap();
    let pull_res_msg = tokio::time::timeout(Duration::from_secs(2), ws1.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let pull_res = WireEnvelope::decode(pull_res_msg.to_text().unwrap()).unwrap();
    assert_eq!(pull_res.event_type, EVENT_CLIPBOARD_PULL_RES);
    assert_eq!(pull_res.payload["requestId"], "pull-99");
    assert_eq!(pull_res.payload["text"], "fresh pc copy");

    // 7. PC pulls phone clipboard (spawns mock phone responder).
    let clip_for_pull = Arc::clone(&clip_service);
    let pull_task =
        tokio::spawn(async move { clip_for_pull.pull_clipboard(Some("phone-1")).await });
    let outbound_req_msg = tokio::time::timeout(Duration::from_secs(2), ws1.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let outbound_req = WireEnvelope::decode(outbound_req_msg.to_text().unwrap()).unwrap();
    assert_eq!(outbound_req.event_type, EVENT_CLIPBOARD_PULL_REQ);
    let req_id = outbound_req.payload["requestId"]
        .as_str()
        .unwrap()
        .to_string();
    let mut phone_res_payload = Map::new();
    phone_res_payload.insert("requestId".into(), json!(req_id));
    phone_res_payload.insert("text".into(), json!("from phone pull"));
    phone_res_payload.insert(
        "sha256".into(),
        json!(ClipboardLoopGuard::compute_sha256("from phone pull")),
    );
    phone_res_payload.insert("empty".into(), json!(false));
    let phone_res = WireEnvelope::new(
        "res-1",
        EVENT_CLIPBOARD_PULL_RES,
        clock.now_ms(),
        phone_res_payload,
    );
    ws1.send(Message::Text(phone_res.encode().unwrap().into()))
        .await
        .unwrap();
    let pulled_item = pull_task.await.unwrap().unwrap();
    assert_eq!(pulled_item.content, "from phone pull");
    assert_eq!(pulled_item.direction, BeamDirection::Incoming);
    assert_eq!(
        os_clipboard.read_text().unwrap().as_deref(),
        Some("from phone pull")
    );

    // 8. Incoming url.open allows https:// and blocks javascript: / file://.
    let mut bad_url = Map::new();
    bad_url.insert("url".into(), json!("javascript:alert(1)"));
    ws1.send(Message::Text(
        WireEnvelope::new("u-bad", EVENT_URL_OPEN, clock.now_ms(), bad_url)
            .encode()
            .unwrap()
            .into(),
    ))
    .await
    .unwrap();
    let mut good_url = Map::new();
    good_url.insert("url".into(), json!("https://example.com/movie"));
    ws1.send(Message::Text(
        WireEnvelope::new("u-good", EVENT_URL_OPEN, clock.now_ms(), good_url)
            .encode()
            .unwrap()
            .into(),
    ))
    .await
    .unwrap();
    tokio::time::sleep(Duration::from_millis(60)).await;
    assert_eq!(
        url_launcher.opened_urls(),
        vec!["https://example.com/movie".to_string()]
    );

    // 9. History contains URL + text entries in memory only, and redacted Debug hides content.
    let snap = clip_service.snapshot();
    assert!(snap.history.iter().any(|i| i.kind == BeamItemKind::Url));
    let dbg_str = format!("{:?}", snap.history[0]);
    assert!(dbg_str.contains("[REDACTED]"));
    clip_service.clear_history();
    assert!(clip_service.snapshot().history.is_empty());

    cancel.cancel();
}
