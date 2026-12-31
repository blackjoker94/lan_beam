use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use axum::body::Body;
use axum::extract::Query;
use axum::http::{header, HeaderMap, HeaderValue};
use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::file_stream_routes::{FileTransferBridge, UploadQuery};
use lanbeam_hub_lib::core::network::https_wss_server::{
    HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::protocol::constants::{
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, ROUTE_FILES_DOWNLOAD_PREFIX, ROUTE_FILES_UPLOAD,
};
use lanbeam_hub_lib::core::security::cert_service::{generate_identity, install_crypto_provider};
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use sha2::{Digest, Sha256};
use tokio_util::sync::CancellationToken;

struct TestCallbacks {
    device_id: String,
    token: String,
}
impl ServerCallbacks for TestCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        (device_id == self.device_id).then(|| self.token.clone())
    }
    fn on_client_paired(&self, _c: StoredTrustedDevice) -> AppResult<()> {
        Ok(())
    }
    fn on_client_revoked(&self, _d: &str) -> AppResult<()> {
        Ok(())
    }
    fn on_pairing_session_changed(&self, _s: Option<ServerPairingSessionState>) {}
    fn on_connected_clients_changed(&self, _ids: HashSet<String>) {}
}

fn build_pinned_client(cert_pem: &str) -> reqwest::Client {
    let cert = reqwest::Certificate::from_pem(cert_pem.as_bytes()).expect("valid cert");
    reqwest::Client::builder()
        .use_rustls_tls()
        .add_root_certificate(cert)
        .timeout(Duration::from_secs(10))
        .build()
        .expect("build client")
}

#[tokio::test]
async fn folder_relative_path_resumable_upload_range_download_and_cancel_cleanup() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let cert_pem = identity.certificate_pem.clone();
    let device_id = "phone-xfer-1";
    let token = "tok_xfer_resume_secret_123456";

    let server = HttpsWssServer::with_defaults(
        identity,
        "Xfer-PC".to_string(),
        None,
        Arc::new(TestCallbacks {
            device_id: device_id.to_string(),
            token: token.to_string(),
        }),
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
        .expect("start server");
    let client = build_pinned_client(&cert_pem);

    let temp_dir = tempfile::tempdir().expect("temp dir");
    let download_root = temp_dir.path().join("downloads");
    std::fs::create_dir_all(&download_root).expect("create download root");

    // 1. Folder drop with preserved relativePath + resume from partial .lanbeam.part.
    let full_payload: Vec<u8> = (0..4096).map(|i| (i % 251) as u8).collect();
    let expected_sha = hex::encode(Sha256::digest(&full_payload));
    let split = 1500usize;

    let mut progress_rx = bridge.subscribe();
    let _tok = bridge
        .authorize_upload_with_options(
            "xfer-resume-1".to_string(),
            device_id.to_string(),
            "notes.bin".to_string(),
            Some("album/sub/notes.bin".to_string()),
            full_payload.len() as u64,
            download_root.clone(),
            true,
        )
        .await;

    // Simulate mid-stream disconnect after writing the first `split` bytes (exact Content-Length header).
    let mut partial_headers = HeaderMap::new();
    partial_headers.insert(
        header::CONTENT_LENGTH,
        HeaderValue::from_str(&full_payload.len().to_string()).expect("content-length header"),
    );
    let first_chunk = full_payload[..split].to_vec();
    let broken_stream = futures_util::stream::iter(vec![
        Ok::<_, std::io::Error>(axum::body::Bytes::from(first_chunk)),
        Err(std::io::Error::new(
            std::io::ErrorKind::BrokenPipe,
            "simulated disconnect",
        )),
    ]);
    let first = bridge
        .handle_upload(
            device_id,
            Query(UploadQuery {
                transfer_id: "xfer-resume-1".to_string(),
                offset: None,
            }),
            partial_headers,
            Body::from_stream(broken_stream),
        )
        .await;
    assert!(!first.status().is_success());

    // Confirm paused event was emitted and resume offset matches partial bytes.
    let (resume_offset, _resume_tok) = bridge
        .prepare_resume_upload("xfer-resume-1", device_id)
        .await
        .expect("prepare resume upload");
    assert_eq!(resume_offset, split as u64);

    // Upload remaining tail with ?offset=<split>
    let second = client
        .post(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_UPLOAD}?transferId=xfer-resume-1&offset={split}"
        ))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .body(full_payload[split..].to_vec())
        .send()
        .await
        .expect("resumed upload");
    assert_eq!(second.status(), reqwest::StatusCode::OK);
    let saved = download_root.join("album").join("sub").join("notes.bin");
    assert!(saved.is_file(), "expected nested file at {saved:?}");
    let saved_bytes = std::fs::read(&saved).expect("read saved file");
    assert_eq!(hex::encode(Sha256::digest(&saved_bytes)), expected_sha);

    // Drain at least one progress event to confirm completion carried sha256.
    let mut saw_completed = false;
    while let Ok(ev) = progress_rx.try_recv() {
        if ev.transfer_id == "xfer-resume-1" && ev.is_completed {
            saw_completed = ev.sha256_hex.as_deref() == Some(expected_sha.as_str());
        }
    }
    assert!(
        saw_completed,
        "expected completed event with matching SHA-256"
    );

    // 2. Download supports RFC 9110 Range: bytes=1500- returning 206 Partial Content.
    let ticket = "ticket-range-dl-1".to_string();
    let _dl_tok = bridge
        .register_download_ticket(
            ticket.clone(),
            "xfer-dl-1".to_string(),
            device_id.to_string(),
            saved.clone(),
            "notes.bin".to_string(),
            full_payload.len() as u64,
            Some("application/octet-stream".to_string()),
        )
        .await;
    let range_res = client
        .get(format!(
            "https://127.0.0.1:{port}{ROUTE_FILES_DOWNLOAD_PREFIX}{ticket}"
        ))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .header("Range", format!("bytes={split}-"))
        .send()
        .await
        .expect("range download");
    assert_eq!(range_res.status(), reqwest::StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        range_res.bytes().await.expect("tail bytes").as_ref(),
        &full_payload[split..]
    );

    // 3. prepare_resume_upload is idempotent and cancel_transfer after prepare deletes .lanbeam.part.
    bridge
        .authorize_upload_with_options(
            "xfer-cancel-1".to_string(),
            device_id.to_string(),
            "temp.bin".to_string(),
            None,
            4096,
            download_root.clone(),
            true,
        )
        .await;
    let mut partial_headers2 = HeaderMap::new();
    partial_headers2.insert(header::CONTENT_LENGTH, HeaderValue::from_static("4096"));
    let broken_stream2 = futures_util::stream::iter(vec![
        Ok::<_, std::io::Error>(axum::body::Bytes::from(vec![7u8; 512])),
        Err(std::io::Error::new(
            std::io::ErrorKind::BrokenPipe,
            "simulated disconnect",
        )),
    ]);
    let _ = bridge
        .handle_upload(
            device_id,
            Query(UploadQuery {
                transfer_id: "xfer-cancel-1".to_string(),
                offset: None,
            }),
            partial_headers2,
            Body::from_stream(broken_stream2),
        )
        .await;
    let (off1, _) = bridge
        .prepare_resume_upload("xfer-cancel-1", device_id)
        .await
        .expect("first prepare");
    let (off2, _) = bridge
        .prepare_resume_upload("xfer-cancel-1", device_id)
        .await
        .expect("second idempotent prepare");
    assert_eq!(off1, 512);
    assert_eq!(off2, 512);

    bridge.cancel_transfer("xfer-cancel-1").await;
    let part_exists = std::fs::read_dir(&download_root)
        .expect("read dir")
        .filter_map(|e| e.ok())
        .any(|e| e.file_name().to_string_lossy().contains("temp.bin"));
    assert!(!part_exists, "explicit cancel must delete .lanbeam.part");

    cancel.cancel();
}
