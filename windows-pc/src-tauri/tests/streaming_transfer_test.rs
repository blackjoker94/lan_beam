use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::body::Body;
use axum::extract::{Path as AxumPath, Query};
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::file_stream_routes::{FileTransferBridge, UploadQuery};
use lanbeam_hub_lib::core::network::https_wss_server::{
    Clock, HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::protocol::constants::{
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS,
    ROUTE_FILES_DOWNLOAD_PREFIX, ROUTE_FILES_UPLOAD,
};
use lanbeam_hub_lib::core::security::cert_service::{generate_identity, install_crypto_provider};
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use sha2::{Digest, Sha256};
use tokio::sync::Notify;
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

struct TestCallbacks {
    tokens: Mutex<HashMap<String, String>>,
}
impl TestCallbacks {
    fn new(pairs: &[(&str, &str)]) -> Self {
        let mut map = HashMap::new();
        for (id, tok) in pairs {
            map.insert((*id).to_string(), (*tok).to_string());
        }
        Self {
            tokens: Mutex::new(map),
        }
    }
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
    fn on_connected_clients_changed(&self, _client_ids: HashSet<String>) {}
}

fn build_pinned_client(cert_pem: &str) -> reqwest::Client {
    let cert = reqwest::Certificate::from_pem(cert_pem.as_bytes()).expect("valid server cert pem");
    reqwest::Client::builder()
        .use_rustls_tls()
        .add_root_certificate(cert)
        .timeout(Duration::from_secs(10))
        .build()
        .expect("build reqwest client")
}

async fn start_test_server() -> (u16, String, Arc<FileTransferBridge>, CancellationToken) {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let cert_pem = identity.certificate_pem.clone();
    let callbacks = Arc::new(TestCallbacks::new(&[
        ("phone-a", "tok_phone_a_secret_123456"),
        ("phone-b", "tok_phone_b_secret_654321"),
    ]));
    let server = HttpsWssServer::new(
        identity,
        "Test-PC".to_string(),
        "windows".to_string(),
        None,
        PAIRING_SESSION_TTL_SECS,
        PAIRING_MAX_ATTEMPTS,
        Arc::new(ManualClock::new(1_767_014_000_000)),
        callbacks,
    );
    let bridge = Arc::new(FileTransferBridge::new());
    server.set_file_transfer_bridge(Arc::clone(&bridge)).await;
    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start TLS server");
    (port, cert_pem, bridge, cancel)
}

#[tokio::test]
async fn upload_and_download_reject_unauthenticated_requests() {
    let (port, cert_pem, _bridge, cancel) = start_test_server().await;
    let client = build_pinned_client(&cert_pem);

    let upload_res = client
        .post(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_UPLOAD}?transferId=t1"
        ))
        .body(vec![1u8; 8])
        .send()
        .await
        .expect("upload request");
    assert_eq!(upload_res.status(), reqwest::StatusCode::UNAUTHORIZED);

    let dl_res = client
        .get(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_DOWNLOAD_PREFIX}ticket-1"
        ))
        .send()
        .await
        .expect("download request");
    assert_eq!(dl_res.status(), reqwest::StatusCode::UNAUTHORIZED);

    cancel.cancel();
}

#[tokio::test]
async fn streams_1500kb_upload_atomically_with_sha256_collision_and_sanitization() {
    let temp = tempfile::tempdir().expect("tempdir");
    let (port, cert_pem, bridge, cancel) = start_test_server().await;
    let client = build_pinned_client(&cert_pem);

    // Pre-create a colliding file so second upload of the sanitized name gets (1).
    let payload: Vec<u8> = (0..(1536 * 1024)).map(|i| (i % 251) as u8).collect();
    let expected_sha = hex::encode(Sha256::digest(&payload));

    // First upload with traversal + reserved Windows name.
    bridge
        .authorize_upload(
            "tx-1".into(),
            "phone-a".into(),
            "../../CON.txt".into(),
            payload.len() as u64,
            temp.path().to_path_buf(),
        )
        .await;

    let res = client
        .post(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_UPLOAD}?transferId=tx-1"
        ))
        .header(HEADER_DEVICE_ID, "phone-a")
        .header(HEADER_AUTHORIZATION, "Bearer tok_phone_a_secret_123456")
        .header("content-length", payload.len().to_string())
        .body(payload.clone())
        .send()
        .await
        .expect("upload tx-1");
    assert_eq!(res.status(), reqwest::StatusCode::OK);
    let body: serde_json::Value = res.json().await.expect("json response");
    assert_eq!(body["fileName"], "_CON.txt");
    assert_eq!(body["sha256"], expected_sha);
    assert!(temp.path().join("_CON.txt").exists());
    assert!(!temp.path().join("_CON.txt.lanbeam.part").exists());

    // Second upload of same name should collide safely to `_CON (1).txt`.
    bridge
        .authorize_upload(
            "tx-2".into(),
            "phone-a".into(),
            "CON.txt".into(),
            payload.len() as u64,
            temp.path().to_path_buf(),
        )
        .await;

    let res2 = client
        .post(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_UPLOAD}?transferId=tx-2"
        ))
        .header(HEADER_DEVICE_ID, "phone-a")
        .header(HEADER_AUTHORIZATION, "Bearer tok_phone_a_secret_123456")
        .header("content-length", payload.len().to_string())
        .body(payload.clone())
        .send()
        .await
        .expect("upload tx-2");
    assert_eq!(res2.status(), reqwest::StatusCode::OK);
    let body2: serde_json::Value = res2.json().await.expect("json response 2");
    assert_eq!(body2["fileName"], "_CON (1).txt");
    assert_eq!(
        std::fs::read(temp.path().join("_CON (1).txt")).unwrap(),
        payload
    );

    cancel.cancel();
}

#[tokio::test]
async fn upload_enforces_device_scope_and_exact_content_length() {
    let temp = tempfile::tempdir().expect("tempdir");
    let (port, cert_pem, bridge, cancel) = start_test_server().await;
    let client = build_pinned_client(&cert_pem);

    bridge
        .authorize_upload(
            "tx-scope".into(),
            "phone-a".into(),
            "video.mp4".into(),
            100,
            temp.path().to_path_buf(),
        )
        .await;

    // Wrong device must be rejected with 403 Forbidden.
    let wrong_dev = client
        .post(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_UPLOAD}?transferId=tx-scope"
        ))
        .header(HEADER_DEVICE_ID, "phone-b")
        .header(HEADER_AUTHORIZATION, "Bearer tok_phone_b_secret_654321")
        .header("content-length", "100")
        .body(vec![0u8; 100])
        .send()
        .await
        .expect("wrong device request");
    assert_eq!(wrong_dev.status(), reqwest::StatusCode::FORBIDDEN);

    // Wrong Content-Length from authorized device must fail with 400.
    let bad_len = client
        .post(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_UPLOAD}?transferId=tx-scope"
        ))
        .header(HEADER_DEVICE_ID, "phone-a")
        .header(HEADER_AUTHORIZATION, "Bearer tok_phone_a_secret_123456")
        .header("content-length", "50")
        .body(vec![0u8; 50])
        .send()
        .await
        .expect("bad length request");
    assert_eq!(bad_len.status(), reqwest::StatusCode::BAD_REQUEST);
    assert!(!temp.path().join("video.mp4").exists());
    assert!(!temp.path().join("video.mp4.lanbeam.part").exists());

    cancel.cancel();
}

#[tokio::test]
async fn cancelled_streaming_upload_deletes_part_file() {
    let temp = tempfile::tempdir().expect("tempdir");
    let bridge = Arc::new(FileTransferBridge::new());
    bridge
        .authorize_upload(
            "tx-cancel".into(),
            "phone-a".into(),
            "big.bin".into(),
            2048,
            temp.path().to_path_buf(),
        )
        .await;

    let first_chunk_written = Arc::new(Notify::new());
    let signal_clone = Arc::clone(&first_chunk_written);
    let stream = futures_util::stream::unfold(0u8, move |step| {
        let signal = Arc::clone(&signal_clone);
        async move {
            match step {
                0 => {
                    let chunk = axum::body::Bytes::from(vec![7u8; 512]);
                    Some((Ok::<_, std::io::Error>(chunk), 1))
                }
                1 => {
                    signal.notify_one();
                    futures_util::future::pending::<()>().await;
                    None
                }
                _ => None,
            }
        }
    });

    let mut headers = HeaderMap::new();
    headers.insert(header::CONTENT_LENGTH, HeaderValue::from_static("2048"));
    let bridge_for_upload = Arc::clone(&bridge);
    let upload_task = tokio::spawn(async move {
        bridge_for_upload
            .handle_upload(
                "phone-a",
                Query(UploadQuery {
                    transfer_id: "tx-cancel".into(),
                    offset: None,
                }),
                headers,
                Body::from_stream(stream),
            )
            .await
    });

    first_chunk_written.notified().await;
    // Cancel after first chunk arrives.
    assert!(bridge.cancel_transfer("tx-cancel").await);
    let res = upload_task.await.expect("upload task join");
    assert_eq!(res.status().as_u16(), 499);
    assert!(!temp.path().join("big.bin").exists());
    assert!(!temp.path().join("big.bin.lanbeam.part").exists());
}

#[tokio::test]
async fn single_use_download_ticket_enforces_device_scope_and_gone_on_reuse() {
    let temp = tempfile::tempdir().expect("tempdir");
    let source = temp.path().join("photo.jpg");
    let data: Vec<u8> = (0..(512 * 1024)).map(|i| (i % 199) as u8).collect();
    std::fs::write(&source, &data).expect("write source file");

    let (port, cert_pem, bridge, cancel) = start_test_server().await;
    let client = build_pinned_client(&cert_pem);

    bridge
        .register_download_ticket(
            "ticket-once".into(),
            "tx-dl".into(),
            "phone-a".into(),
            source,
            "photo.jpg".into(),
            data.len() as u64,
            Some("image/jpeg".into()),
        )
        .await;

    // Wrong device gets 403 and does NOT consume the ticket.
    let wrong = client
        .get(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_DOWNLOAD_PREFIX}ticket-once"
        ))
        .header(HEADER_DEVICE_ID, "phone-b")
        .header(HEADER_AUTHORIZATION, "Bearer tok_phone_b_secret_654321")
        .send()
        .await
        .expect("wrong device download");
    assert_eq!(wrong.status(), reqwest::StatusCode::FORBIDDEN);

    // Authorized device downloads cleanly with 200 OK.
    let ok = client
        .get(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_DOWNLOAD_PREFIX}ticket-once"
        ))
        .header(HEADER_DEVICE_ID, "phone-a")
        .header(HEADER_AUTHORIZATION, "Bearer tok_phone_a_secret_123456")
        .send()
        .await
        .expect("authorized download");
    assert_eq!(ok.status(), StatusCode::OK);
    assert_eq!(
        ok.headers()
            .get(header::CACHE_CONTROL)
            .and_then(|v| v.to_str().ok()),
        Some("no-store")
    );
    let received = ok.bytes().await.expect("download bytes");
    assert_eq!(received.as_ref(), data.as_slice());

    // Reusing the ticket returns 410 Gone.
    let reuse = client
        .get(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_DOWNLOAD_PREFIX}ticket-once"
        ))
        .header(HEADER_DEVICE_ID, "phone-a")
        .header(HEADER_AUTHORIZATION, "Bearer tok_phone_a_secret_123456")
        .send()
        .await
        .expect("reused ticket download");
    assert_eq!(reuse.status(), reqwest::StatusCode::GONE);

    cancel.cancel();
}

#[tokio::test]
async fn direct_download_handler_returns_gone_when_reused() {
    let temp = tempfile::tempdir().expect("tempdir");
    let source = temp.path().join("doc.txt");
    std::fs::write(&source, b"hello lanbeam").expect("write source");

    let bridge = FileTransferBridge::new();
    bridge
        .register_download_ticket(
            "t-direct".into(),
            "tx-direct".into(),
            "phone-a".into(),
            source,
            "doc.txt".into(),
            13,
            None,
        )
        .await;

    let first = bridge
        .handle_download("phone-a", AxumPath("t-direct".into()))
        .await;
    assert_eq!(first.status(), StatusCode::OK);
    let second = bridge
        .handle_download("phone-a", AxumPath("t-direct".into()))
        .await;
    assert_eq!(second.status(), StatusCode::GONE);
}
