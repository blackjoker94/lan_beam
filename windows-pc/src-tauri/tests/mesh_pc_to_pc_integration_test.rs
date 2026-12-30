use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::file_stream_routes::FileTransferBridge;
use lanbeam_hub_lib::core::network::https_wss_server::{
    HttpsWssServer, ServerCallbacks, ServerPairingSessionState, SystemClock,
};
use lanbeam_hub_lib::core::network::mesh_client::{
    pair_with_host, MeshClientCallbacks, MeshClientPool,
};
use lanbeam_hub_lib::core::network::mesh_http_stream::{
    compute_file_sha256_streaming, stream_download_file_from_peer, stream_upload_file_to_peer,
};
use lanbeam_hub_lib::core::protocol::wire_envelope::WireEnvelope;
use lanbeam_hub_lib::core::security::cert_service::{generate_identity, install_crypto_provider};
use lanbeam_hub_lib::domain::entities::{PeerConnectionStatus, StoredTrustedDevice};
use serde_json::{json, Map};
use tokio::sync::Notify;
use tokio_util::sync::CancellationToken;

struct MeshTestServerCallbacks {
    trusted: Mutex<HashMap<String, String>>,
    online: Mutex<HashSet<String>>,
    received: Mutex<Vec<WireEnvelope>>,
    rx_notify: Notify,
}

impl ServerCallbacks for MeshTestServerCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        self.trusted.lock().unwrap().get(device_id).cloned()
    }
    fn on_client_paired(&self, credential: StoredTrustedDevice) -> AppResult<()> {
        self.trusted
            .lock()
            .unwrap()
            .insert(credential.device_id, credential.auth_token);
        Ok(())
    }
    fn on_client_revoked(&self, device_id: &str) -> AppResult<()> {
        self.trusted.lock().unwrap().remove(device_id);
        Ok(())
    }
    fn on_pairing_session_changed(&self, _session: Option<ServerPairingSessionState>) {}
    fn on_connected_clients_changed(&self, client_ids: HashSet<String>) {
        *self.online.lock().unwrap() = client_ids;
    }
    fn on_incoming_envelope(&self, _peer_device_id: String, envelope: WireEnvelope) {
        self.received.lock().unwrap().push(envelope);
        self.rx_notify.notify_one();
    }
}

struct MeshTestClientCallbacks {
    statuses: Mutex<Vec<PeerConnectionStatus>>,
    connected_notify: Notify,
}

impl MeshClientCallbacks for MeshTestClientCallbacks {
    fn on_peer_status_changed(
        &self,
        _device_id: &str,
        status: PeerConnectionStatus,
        _latency_ms: Option<u64>,
    ) {
        self.statuses.lock().unwrap().push(status);
        if status == PeerConnectionStatus::Connected {
            self.connected_notify.notify_one();
        }
    }
    fn on_incoming_envelope(&self, _peer_device_id: String, _envelope: WireEnvelope) {}
    fn on_peer_revoked_remote(&self, _device_id: &str) {}
}

#[tokio::test]
async fn pc_to_pc_pairing_wss_and_streaming_upload_download_loopback() {
    install_crypto_provider();
    let id_a = generate_identity().expect("identity A");
    let id_b = generate_identity().expect("identity B");
    let cancel = CancellationToken::new();

    let cb_a = Arc::new(MeshTestServerCallbacks {
        trusted: Mutex::new(HashMap::new()),
        online: Mutex::new(HashSet::new()),
        received: Mutex::new(Vec::new()),
        rx_notify: Notify::new(),
    });
    let cb_b = Arc::new(MeshTestServerCallbacks {
        trusted: Mutex::new(HashMap::new()),
        online: Mutex::new(HashSet::new()),
        received: Mutex::new(Vec::new()),
        rx_notify: Notify::new(),
    });

    let server_a = Arc::new(HttpsWssServer::with_defaults(
        id_a.clone(),
        "PC-A".into(),
        None,
        Arc::clone(&cb_a) as Arc<dyn ServerCallbacks>,
    ));
    let server_b = Arc::new(HttpsWssServer::with_defaults(
        id_b.clone(),
        "PC-B".into(),
        None,
        Arc::clone(&cb_b) as Arc<dyn ServerCallbacks>,
    ));

    let bridge_b = Arc::new(FileTransferBridge::new());
    server_b
        .set_file_transfer_bridge(Arc::clone(&bridge_b))
        .await;

    let port_a = server_a
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start PC-A");
    let port_b = server_b
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start PC-B");

    let session_b = server_b.open_pairing_session().await;

    // Wrong PIN must fail.
    let bad_pin = if session_b.pin == "000000" {
        "999999"
    } else {
        "000000"
    };
    let wrong_res = pair_with_host("127.0.0.1", port_b, bad_pin, None, &id_a, "PC-A", port_a).await;
    assert!(wrong_res.is_err(), "wrong PIN must be rejected");

    // Self-pairing must fail.
    let session_a = server_a.open_pairing_session().await;
    let self_res = pair_with_host(
        "127.0.0.1",
        port_a,
        &session_a.pin,
        None,
        &id_a,
        "PC-A",
        port_a,
    )
    .await;
    assert!(self_res.is_err(), "self-pairing must be rejected");

    // Valid PC-A -> PC-B pairing succeeds over pinned TLS 1.3.
    let paired_b = pair_with_host(
        "127.0.0.1",
        port_b,
        &session_b.pin,
        Some(&id_b.cert_fingerprint),
        &id_a,
        "PC-A",
        port_a,
    )
    .await
    .expect("valid PC-A -> PC-B pairing");
    assert!(paired_b.outbound_mesh);
    assert_eq!(paired_b.device_id, id_b.device_id);
    assert_eq!(paired_b.cert_fingerprint, id_b.cert_fingerprint);

    // Connect outbound WSS session from PC-A -> PC-B.
    let pool = MeshClientPool::new();
    let client_cb = Arc::new(MeshTestClientCallbacks {
        statuses: Mutex::new(Vec::new()),
        connected_notify: Notify::new(),
    });
    pool.connect_peer(
        paired_b.clone(),
        id_a.clone(),
        "PC-A".into(),
        Arc::clone(&server_a),
        Arc::new(SystemClock),
        Arc::clone(&client_cb) as Arc<dyn MeshClientCallbacks>,
        cancel.clone(),
    );

    tokio::time::timeout(
        Duration::from_secs(3),
        client_cb.connected_notify.notified(),
    )
    .await
    .expect("PC-A outbound WSS connected");
    assert!(server_a
        .connected_client_ids()
        .await
        .contains(&id_b.device_id));

    // Send a control envelope from PC-A -> PC-B through the unified server handle.
    let mut payload = Map::new();
    payload.insert("text".into(), json!("Hello PC-B"));
    let env = WireEnvelope::new("mesh-msg-1", "clipboard.push", 1_767_019_000_000, payload);
    assert!(server_a.send_to_client(&id_b.device_id, &env).await);
    tokio::time::timeout(Duration::from_secs(3), cb_b.rx_notify.notified())
        .await
        .expect("PC-B received envelope");

    // Stream a 256 KB file upload PC-A -> PC-B and verify exact SHA-256.
    let tmp = tempfile::tempdir().expect("tempdir");
    let src_path = tmp.path().join("mesh_upload.bin");
    let dest_dir = tmp.path().join("dest_b");
    std::fs::create_dir_all(&dest_dir).unwrap();
    let data: Vec<u8> = (0..262_144u32).map(|i| (i % 251) as u8).collect();
    std::fs::write(&src_path, &data).unwrap();
    let expected_sha = compute_file_sha256_streaming(&src_path)
        .await
        .expect("expected sha");

    let _ = bridge_b
        .authorize_upload(
            "mesh-tx-1".into(),
            id_a.device_id.clone(),
            "mesh_upload.bin".into(),
            data.len() as u64,
            dest_dir.clone(),
        )
        .await;

    let uploaded_sha = stream_upload_file_to_peer(
        &paired_b,
        &id_a.device_id,
        "mesh-tx-1",
        &src_path,
        CancellationToken::new(),
        |_sent, _total| {},
    )
    .await
    .expect("stream upload PC-A -> PC-B");
    assert_eq!(uploaded_sha, expected_sha);
    assert!(dest_dir.join("mesh_upload.bin").exists());

    // Stream a ticketed download PC-B -> PC-A and verify exact SHA-256.
    let dl_dir = tmp.path().join("dest_a");
    std::fs::create_dir_all(&dl_dir).unwrap();
    let _ = bridge_b
        .register_download_ticket(
            "mesh-ticket-1".into(),
            "mesh-dl-1".into(),
            id_a.device_id.clone(),
            dest_dir.join("mesh_upload.bin"),
            "downloaded.bin".into(),
            data.len() as u64,
            None,
        )
        .await;

    let (saved_path, dl_sha) = stream_download_file_from_peer(
        &paired_b,
        &id_a.device_id,
        "mesh-ticket-1",
        &dl_dir,
        "downloaded.bin",
        data.len() as u64,
        CancellationToken::new(),
        |_got, _total| {},
    )
    .await
    .expect("stream download PC-B -> PC-A");
    assert_eq!(dl_sha, expected_sha);
    assert!(saved_path.exists());
    assert!(!dl_dir.join("downloaded.bin.lanbeam.part").exists());

    pool.disconnect_peer(&id_b.device_id);
    assert!(pool.status_for(&id_b.device_id).is_none());
    cancel.cancel();
}

#[tokio::test]
async fn outbound_mesh_peer_persists_across_inbound_ws_connect_and_disconnect() {
    use rustls::pki_types::ServerName;
    use tokio::net::TcpStream;
    use tokio_rustls::TlsConnector;
    use tokio_tungstenite::tungstenite::client::IntoClientRequest;
    use tokio_tungstenite::tungstenite::http::HeaderValue;

    install_crypto_provider();
    let id_a = generate_identity().expect("identity A");
    let id_b = generate_identity().expect("identity B");
    let id_phone = generate_identity().expect("identity phone");
    let cancel = CancellationToken::new();

    let cb_a = Arc::new(MeshTestServerCallbacks {
        trusted: Mutex::new(HashMap::new()),
        online: Mutex::new(HashSet::new()),
        received: Mutex::new(Vec::new()),
        rx_notify: Notify::new(),
    });
    let cb_b = Arc::new(MeshTestServerCallbacks {
        trusted: Mutex::new(HashMap::new()),
        online: Mutex::new(HashSet::new()),
        received: Mutex::new(Vec::new()),
        rx_notify: Notify::new(),
    });

    let server_a = Arc::new(HttpsWssServer::with_defaults(
        id_a.clone(),
        "PC-A".into(),
        None,
        Arc::clone(&cb_a) as Arc<dyn ServerCallbacks>,
    ));
    let server_b = Arc::new(HttpsWssServer::with_defaults(
        id_b.clone(),
        "PC-B".into(),
        None,
        Arc::clone(&cb_b) as Arc<dyn ServerCallbacks>,
    ));

    let port_a = server_a
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start PC-A");
    let port_b = server_b
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start PC-B");

    // Attach outbound PC-A -> PC-B mesh session.
    let session_b = server_b.open_pairing_session().await;
    let paired_b = pair_with_host(
        "127.0.0.1",
        port_b,
        &session_b.pin,
        Some(&id_b.cert_fingerprint),
        &id_a,
        "PC-A",
        port_a,
    )
    .await
    .expect("pair PC-A -> PC-B");
    let pool = MeshClientPool::new();
    let client_cb = Arc::new(MeshTestClientCallbacks {
        statuses: Mutex::new(Vec::new()),
        connected_notify: Notify::new(),
    });
    pool.connect_peer(
        paired_b,
        id_a.clone(),
        "PC-A".into(),
        Arc::clone(&server_a),
        Arc::new(SystemClock),
        Arc::clone(&client_cb) as Arc<dyn MeshClientCallbacks>,
        cancel.clone(),
    );
    tokio::time::timeout(
        Duration::from_secs(3),
        client_cb.connected_notify.notified(),
    )
    .await
    .expect("PC-A outbound WSS connected");
    assert!(cb_a.online.lock().unwrap().contains(&id_b.device_id));

    // Register an inbound phone credential on PC-A and open an inbound WS connection.
    let phone_token = "phone-test-token-0123456789abcdef";
    cb_a.trusted
        .lock()
        .unwrap()
        .insert(id_phone.device_id.clone(), phone_token.to_string());

    let tls_cfg = lanbeam_hub_lib::core::security::cert_service::build_pinned_tls13_client_config(
        &id_a.cert_fingerprint,
    )
    .expect("pinned tls cfg");
    let tcp = TcpStream::connect(format!("127.0.0.1:{port_a}"))
        .await
        .expect("tcp connect");
    let server_name = ServerName::try_from("127.0.0.1".to_string()).expect("server name");
    let tls = TlsConnector::from(tls_cfg)
        .connect(server_name, tcp)
        .await
        .expect("tls connect");
    let mut req = format!("wss://127.0.0.1:{port_a}/api/v1/ws")
        .into_client_request()
        .expect("ws request");
    req.headers_mut().insert(
        "x-device-id",
        HeaderValue::from_str(&id_phone.device_id).unwrap(),
    );
    req.headers_mut().insert(
        "authorization",
        HeaderValue::from_str(&format!("Bearer {phone_token}")).unwrap(),
    );
    let (mut phone_ws, _) = tokio_tungstenite::client_async(req, tls)
        .await
        .expect("phone ws connect");

    // Wait for callback to reflect both phone and PC-B.
    for _ in 0..50 {
        let snap = cb_a.online.lock().unwrap().clone();
        if snap.contains(&id_phone.device_id) {
            assert!(
                snap.contains(&id_b.device_id),
                "outbound mesh peer PC-B was wiped on inbound WS connect"
            );
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    // Disconnect phone and verify PC-B remains in online callback set.
    let _ = phone_ws.close(None).await;
    for _ in 0..50 {
        let snap = cb_a.online.lock().unwrap().clone();
        if !snap.contains(&id_phone.device_id) {
            assert!(
                snap.contains(&id_b.device_id),
                "outbound mesh peer PC-B was wiped on inbound WS disconnect"
            );
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    pool.disconnect_peer(&id_b.device_id);
    cancel.cancel();
}
