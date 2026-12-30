use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::https_wss_server::{
    Clock, HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::network::mesh_client::MeshClientPool;
use lanbeam_hub_lib::core::platform::file_transfer_win::InMemoryFileTransferPlatform;
use lanbeam_hub_lib::core::protocol::constants::{
    EVENT_BACKUP_MANIFEST_REQ, EVENT_BACKUP_MANIFEST_RES, HEADER_AUTHORIZATION, HEADER_DEVICE_ID,
    PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS,
};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{
    build_pinned_tls13_client_config, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::domain::entities::{MeshSyncRule, StoredTrustedDevice, SyncRuleKind};
use lanbeam_hub_lib::domain::mesh_service::{MeshPeerContext, MeshService};
use lanbeam_hub_lib::domain::transfer_service::{
    BackupTransferCompletionHook, TransferPeerContext, TransferService,
};
use rustls::pki_types::ServerName;
use serde_json::{json, Map};
use tokio::net::TcpStream;
use tokio::sync::RwLock;
use tokio_rustls::TlsConnector;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::HeaderValue;
use tokio_tungstenite::tungstenite::Message;
use tokio_util::sync::CancellationToken;

struct FixedClock(i64);
impl Clock for FixedClock {
    fn now_ms(&self) -> i64 {
        self.0
    }
}

struct FakeCtx {
    online: Mutex<Vec<String>>,
    rules: Mutex<Vec<MeshSyncRule>>,
    names: HashMap<String, String>,
}

impl TransferPeerContext for FakeCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        self.online.lock().unwrap().clone()
    }
    fn active_target_peer_id(&self) -> Option<String> {
        self.online.lock().unwrap().first().cloned()
    }
    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.names.get(device_id).cloned()
    }
    fn load_download_directory(&self) -> Option<String> {
        None
    }
    fn save_download_directory(&self, _dir: String) -> AppResult<()> {
        Ok(())
    }
}

impl MeshPeerContext for FakeCtx {
    fn local_identity(
        &self,
    ) -> Option<lanbeam_hub_lib::core::security::cert_service::DeviceIdentityMaterial> {
        None
    }
    fn local_device_name(&self) -> String {
        "Gaming-PC".into()
    }
    fn local_https_port(&self) -> u16 {
        45821
    }
    fn list_trusted_devices(&self) -> Vec<StoredTrustedDevice> {
        Vec::new()
    }
    fn save_trusted_device(&self, _device: StoredTrustedDevice) -> AppResult<()> {
        Ok(())
    }
    fn update_peer_endpoint_persisted(&self, _device_id: &str, _host: String, _port: u16) {}
    fn online_peer_ids(&self) -> Vec<String> {
        self.online.lock().unwrap().clone()
    }
    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.names.get(device_id).cloned()
    }
    fn load_sync_rules(&self) -> Vec<MeshSyncRule> {
        self.rules.lock().unwrap().clone()
    }
    fn save_sync_rules(&self, rules: Vec<MeshSyncRule>) -> AppResult<()> {
        *self.rules.lock().unwrap() = rules;
        Ok(())
    }
}

struct TestServerCallbacks {
    tokens: HashMap<String, String>,
    ctx: Arc<FakeCtx>,
    mesh: Arc<MeshService>,
}
impl ServerCallbacks for TestServerCallbacks {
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
        *self.ctx.online.lock().unwrap() = client_ids.into_iter().collect();
    }
    fn on_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        let mesh = Arc::clone(&self.mesh);
        tokio::spawn(async move {
            mesh.handle_incoming_envelope(peer_device_id, envelope)
                .await;
        });
    }
}

#[tokio::test]
async fn beam_folder_debounce_dedupe_and_backup_manifest_negotiation() {
    install_crypto_provider();
    let tmp = tempfile::tempdir().expect("tempdir");
    let outbox = tmp.path().join("outbox");
    let backup_inbox = tmp.path().join("backup_inbox");
    std::fs::create_dir_all(&outbox).unwrap();
    std::fs::create_dir_all(&backup_inbox).unwrap();

    let ctx = Arc::new(FakeCtx {
        online: Mutex::new(Vec::new()),
        rules: Mutex::new(Vec::new()),
        names: HashMap::from([("phone-1".into(), "Pixel-8".into())]),
    });
    let server_slot: Arc<RwLock<Option<Arc<HttpsWssServer>>>> = Arc::new(RwLock::new(None));
    let platform = Arc::new(InMemoryFileTransferPlatform::new(PathBuf::from(tmp.path())));
    let clock = Arc::new(FixedClock(1_767_019_000_000));
    let transfer = Arc::new(TransferService::new(
        platform.clone(),
        clock.clone(),
        Arc::clone(&server_slot),
        Arc::clone(&ctx) as Arc<dyn TransferPeerContext>,
    ));
    let mesh = Arc::new(MeshService::new(
        Arc::new(MeshClientPool::new()),
        Arc::clone(&transfer),
        platform,
        clock.clone(),
        Arc::clone(&server_slot),
        Arc::clone(&ctx) as Arc<dyn MeshPeerContext>,
    ));
    transfer.set_backup_completion_hook(Arc::clone(&mesh) as Arc<dyn BackupTransferCompletionHook>);

    let identity = generate_identity().expect("identity");
    let server_fp = identity.cert_fingerprint.clone();
    let callbacks = Arc::new(TestServerCallbacks {
        tokens: HashMap::from([("phone-1".into(), "tok_backup_test".into())]),
        ctx: Arc::clone(&ctx),
        mesh: Arc::clone(&mesh),
    });
    let server = Arc::new(HttpsWssServer::new(
        identity,
        "Gaming-PC".into(),
        "windows".into(),
        None,
        PAIRING_SESSION_TTL_SECS,
        PAIRING_MAX_ATTEMPTS,
        clock,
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
    *server_slot.write().await = Some(server);

    // Connect phone-1 WSS client
    let tls_cfg = build_pinned_tls13_client_config(&server_fp).expect("pinned client");
    let tcp = TcpStream::connect(format!("127.0.0.1:{port}"))
        .await
        .expect("connect");
    let tls = TlsConnector::from(tls_cfg)
        .connect(ServerName::try_from("127.0.0.1").unwrap(), tcp)
        .await
        .expect("tls");
    let mut req = format!("wss://127.0.0.1:{port}/api/v1/ws")
        .into_client_request()
        .unwrap();
    req.headers_mut()
        .insert(HEADER_DEVICE_ID, HeaderValue::from_static("phone-1"));
    req.headers_mut().insert(
        HEADER_AUTHORIZATION,
        HeaderValue::from_static("Bearer tok_backup_test"),
    );
    let (ws, _) = tokio_tungstenite::client_async(req, tls).await.unwrap();
    let (mut ws_tx, mut ws_rx) = ws.split();

    // Wait briefly for server online state update
    for _ in 0..20 {
        if !ctx.online.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    // 1. Manifest request MUST be rejected when no rule exists
    let mut req_payload = Map::new();
    req_payload.insert("ruleId".into(), json!("rule-phone"));
    req_payload.insert(
        "files".into(),
        json!([
            { "relativePath": "a.jpg", "fileName": "a.jpg", "sizeBytes": 100, "sha256": "aaa", "modifiedAtMs": 1 },
            { "relativePath": "b.jpg", "fileName": "b.jpg", "sizeBytes": 200, "sha256": "bbb", "modifiedAtMs": 2 }
        ]),
    );
    let manifest_req = WireEnvelope::new(
        "m-1",
        EVENT_BACKUP_MANIFEST_REQ,
        1_767_019_000_000,
        req_payload.clone(),
    );
    ws_tx
        .send(Message::Text(manifest_req.encode().unwrap().into()))
        .await
        .unwrap();
    let msg = tokio::time::timeout(Duration::from_secs(2), ws_rx.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let Message::Text(raw) = msg else {
        panic!("expected text");
    };
    let res_env = WireEnvelope::decode(raw.as_str()).unwrap();
    assert_eq!(res_env.event_type, EVENT_BACKUP_MANIFEST_RES);
    assert_eq!(res_env.payload["accepted"], false);

    // 2. Add AutoBackupInbox rule + record "aaa" as already synced -> only "b.jpg" missing
    let snap = mesh
        .add_sync_rule(
            SyncRuleKind::AutoBackupInbox,
            backup_inbox.to_string_lossy().to_string(),
            "phone-1".into(),
            Some("DCIM/Screenshots".into()),
        )
        .expect("add backup rule");
    let rule_id = snap.sync_rules[0].id.clone();
    mesh.on_backup_file_completed(
        rule_id.clone(),
        "phone-1".into(),
        "a.jpg".into(),
        "aaa".into(),
    );

    ws_tx
        .send(Message::Text(manifest_req.encode().unwrap().into()))
        .await
        .unwrap();
    let msg2 = tokio::time::timeout(Duration::from_secs(2), ws_rx.next())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let Message::Text(raw2) = msg2 else {
        panic!("expected text");
    };
    let res_env2 = WireEnvelope::decode(raw2.as_str()).unwrap();
    assert_eq!(res_env2.payload["accepted"], true);
    assert_eq!(res_env2.payload["missingPaths"], json!(["b.jpg"]));
    assert_eq!(res_env2.payload["alreadyBackedUpCount"], 1);

    // 3. BeamFolder watcher: ignores .tmp/.lanbeam.part, debounces 2 ticks, dedupes by SHA-256
    mesh.add_sync_rule(
        SyncRuleKind::BeamFolder,
        outbox.to_string_lossy().to_string(),
        "phone-1".into(),
        Some("Outbox".into()),
    )
    .expect("add beam folder rule");

    std::fs::write(outbox.join("ignore.tmp"), b"temp").unwrap();
    std::fs::write(outbox.join("partial.lanbeam.part"), b"part").unwrap();
    std::fs::write(outbox.join("hello.txt"), b"beam me once").unwrap();

    // Tick 1: records stability candidate, sends 0
    assert_eq!(mesh.scan_beam_folders_once().await.unwrap(), 0);
    // Tick 2: stable -> sends 1
    assert_eq!(mesh.scan_beam_folders_once().await.unwrap(), 1);
    // Tick 3: already in synced_hashes -> sends 0, file still present (never deleted)
    assert_eq!(mesh.scan_beam_folders_once().await.unwrap(), 0);
    assert!(outbox.join("hello.txt").exists());

    cancel.cancel();
}
