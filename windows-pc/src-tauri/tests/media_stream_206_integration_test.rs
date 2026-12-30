use std::collections::{HashMap, HashSet};
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::Arc;

use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::https_wss_server::{
    HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::network::media_stream_routes::MediaStreamBridge;
use lanbeam_hub_lib::core::protocol::constants::{
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, ROUTE_STREAM_BROWSE, ROUTE_STREAM_FILE,
    ROUTE_STREAM_ROOTS,
};
use lanbeam_hub_lib::core::security::cert_service::{
    build_pinned_tls13_client_config, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::path_sanitizer::resolve_pinned_relative_path;
use lanbeam_hub_lib::domain::entities::{PinnedMediaRoot, StoredTrustedDevice};
use tokio_util::sync::CancellationToken;

struct TestCallbacks {
    tokens: HashMap<String, String>,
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
    fn on_connected_clients_changed(&self, _client_ids: HashSet<String>) {}
}

#[test]
fn pinned_path_resolver_blocks_traversal_drive_prefix_and_control_chars() {
    let tmp = tempfile::tempdir().expect("tempdir");
    let nested = tmp.path().join("movies").join("sci-fi");
    std::fs::create_dir_all(&nested).unwrap();
    let movie = nested.join("dune.mkv");
    std::fs::write(&movie, b"0123456789").unwrap();

    let ok_path = resolve_pinned_relative_path(tmp.path(), "movies/sci-fi/dune.mkv")
        .expect("valid nested path");
    assert_eq!(ok_path, std::fs::canonicalize(&movie).unwrap());

    assert!(resolve_pinned_relative_path(tmp.path(), "../secret.txt").is_err());
    assert!(resolve_pinned_relative_path(tmp.path(), "movies\\..\\..\\secret.txt").is_err());
    assert!(resolve_pinned_relative_path(tmp.path(), "C:\\Windows\\System32").is_err());
    assert!(resolve_pinned_relative_path(tmp.path(), "/etc/passwd").is_err());
    assert!(resolve_pinned_relative_path(tmp.path(), "movies/bad\0name.mkv").is_err());
}

#[tokio::test]
async fn stream_routes_enforce_auth_containment_and_http_206_ranges() {
    install_crypto_provider();
    let tmp = tempfile::tempdir().expect("tempdir");
    let movies_dir = tmp.path().join("Movies");
    let sub_dir = movies_dir.join("Action");
    std::fs::create_dir_all(&sub_dir).unwrap();
    std::fs::write(movies_dir.join("partial.lanbeam.part"), b"temp").unwrap();

    let payload: Vec<u8> = (0..10_000u32).map(|i| (i % 251) as u8).collect();
    std::fs::write(movies_dir.join("sample.mkv"), &payload).unwrap();

    let bridge = Arc::new(MediaStreamBridge::new());
    bridge
        .set_roots(vec![
            PinnedMediaRoot {
                id: "root-movies".into(),
                label: "Movies".into(),
                path: movies_dir.to_string_lossy().to_string(),
                enabled: true,
                created_at_ms: 1,
            },
            PinnedMediaRoot {
                id: "root-hidden".into(),
                label: "Disabled".into(),
                path: tmp.path().to_string_lossy().to_string(),
                enabled: false,
                created_at_ms: 2,
            },
        ])
        .await;

    let identity = generate_identity().expect("identity");
    let server_fp = identity.cert_fingerprint.clone();
    let callbacks = Arc::new(TestCallbacks {
        tokens: HashMap::from([("phone-1".into(), "tok_stream_206".into())]),
    });
    let server = Arc::new(HttpsWssServer::with_defaults(
        identity,
        "Gaming-PC".into(),
        None,
        callbacks,
    ));
    server.set_media_stream_bridge(Arc::clone(&bridge)).await;

    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");

    let tls = build_pinned_tls13_client_config(&server_fp).expect("tls");
    #[allow(deprecated)]
    let client = reqwest::Client::builder()
        .use_preconfigured_tls((*tls).clone())
        .build()
        .expect("client");

    let base = format!("https://127.0.0.1:{port}");

    // 1. Unauthenticated requests MUST return 401.
    assert_eq!(
        client
            .get(format!("{base}{ROUTE_STREAM_ROOTS}"))
            .send()
            .await
            .unwrap()
            .status(),
        reqwest::StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        client
            .get(format!("{base}{ROUTE_STREAM_BROWSE}?rootId=root-movies"))
            .send()
            .await
            .unwrap()
            .status(),
        reqwest::StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        client
            .get(format!(
                "{base}{ROUTE_STREAM_FILE}?rootId=root-movies&path=sample.mkv"
            ))
            .send()
            .await
            .unwrap()
            .status(),
        reqwest::StatusCode::UNAUTHORIZED
    );

    // 2. /roots returns only enabled roots and NEVER leaks raw host filesystem paths.
    let roots_res = client
        .get(format!("{base}{ROUTE_STREAM_ROOTS}"))
        .header(HEADER_DEVICE_ID, "phone-1")
        .header(HEADER_AUTHORIZATION, "Bearer tok_stream_206")
        .send()
        .await
        .unwrap();
    assert_eq!(roots_res.status(), reqwest::StatusCode::OK);
    let roots_text = roots_res.text().await.unwrap();
    assert!(roots_text.contains("root-movies"));
    assert!(!roots_text.contains("root-hidden"));
    assert!(
        !roots_text.contains(&movies_dir.to_string_lossy().to_string()),
        "raw host path must not leak"
    );

    // 3. /browse lists folders first, hides .lanbeam.part, and rejects traversal.
    let browse_res = client
        .get(format!("{base}{ROUTE_STREAM_BROWSE}?rootId=root-movies"))
        .header(HEADER_DEVICE_ID, "phone-1")
        .header(HEADER_AUTHORIZATION, "Bearer tok_stream_206")
        .send()
        .await
        .unwrap();
    assert_eq!(browse_res.status(), reqwest::StatusCode::OK);
    let browse_json: serde_json::Value = browse_res.json().await.unwrap();
    let entries = browse_json["entries"].as_array().unwrap();
    assert_eq!(entries.len(), 2);
    assert_eq!(entries[0]["name"], "Action");
    assert_eq!(entries[0]["isDir"], true);
    assert_eq!(entries[1]["name"], "sample.mkv");
    assert_eq!(entries[1]["isStreamableMedia"], true);

    let traversal_res = client
        .get(format!(
            "{base}{ROUTE_STREAM_BROWSE}?rootId=root-movies&path=../../"
        ))
        .header(HEADER_DEVICE_ID, "phone-1")
        .header(HEADER_AUTHORIZATION, "Bearer tok_stream_206")
        .send()
        .await
        .unwrap();
    assert_eq!(traversal_res.status(), reqwest::StatusCode::BAD_REQUEST);

    // 4. Full 200 OK download includes Accept-Ranges: bytes and exact payload.
    let full_res = client
        .get(format!(
            "{base}{ROUTE_STREAM_FILE}?rootId=root-movies&path=sample.mkv"
        ))
        .header(HEADER_DEVICE_ID, "phone-1")
        .header(HEADER_AUTHORIZATION, "Bearer tok_stream_206")
        .send()
        .await
        .unwrap();
    assert_eq!(full_res.status(), reqwest::StatusCode::OK);
    assert_eq!(full_res.headers()["accept-ranges"], "bytes");
    let full_bytes = full_res.bytes().await.unwrap();
    assert_eq!(full_bytes.as_ref(), payload.as_slice());

    // 5. Partial 206 range bytes=1024-4095 returns exact slice + Content-Range.
    let part_res = client
        .get(format!(
            "{base}{ROUTE_STREAM_FILE}?rootId=root-movies&path=sample.mkv"
        ))
        .header(HEADER_DEVICE_ID, "phone-1")
        .header(HEADER_AUTHORIZATION, "Bearer tok_stream_206")
        .header("range", "bytes=1024-4095")
        .send()
        .await
        .unwrap();
    assert_eq!(part_res.status(), reqwest::StatusCode::PARTIAL_CONTENT);
    assert_eq!(part_res.headers()["content-range"], "bytes 1024-4095/10000");
    assert_eq!(part_res.headers()["content-length"], "3072");
    let part_bytes = part_res.bytes().await.unwrap();
    assert_eq!(part_bytes.as_ref(), &payload[1024..=4095]);

    // 6. Suffix range bytes=-512 returns last 512 bytes.
    let suffix_res = client
        .get(format!(
            "{base}{ROUTE_STREAM_FILE}?rootId=root-movies&path=sample.mkv"
        ))
        .header(HEADER_DEVICE_ID, "phone-1")
        .header(HEADER_AUTHORIZATION, "Bearer tok_stream_206")
        .header("range", "bytes=-512")
        .send()
        .await
        .unwrap();
    assert_eq!(suffix_res.status(), reqwest::StatusCode::PARTIAL_CONTENT);
    assert_eq!(
        suffix_res.headers()["content-range"],
        "bytes 9488-9999/10000"
    );
    let suffix_bytes = suffix_res.bytes().await.unwrap();
    assert_eq!(suffix_bytes.as_ref(), &payload[9488..]);

    // 7. Out-of-bounds range returns 416 Range Not Satisfiable.
    let oob_res = client
        .get(format!(
            "{base}{ROUTE_STREAM_FILE}?rootId=root-movies&path=sample.mkv"
        ))
        .header(HEADER_DEVICE_ID, "phone-1")
        .header(HEADER_AUTHORIZATION, "Bearer tok_stream_206")
        .header("range", "bytes=9999999-")
        .send()
        .await
        .unwrap();
    assert_eq!(oob_res.status(), reqwest::StatusCode::RANGE_NOT_SATISFIABLE);
    assert_eq!(oob_res.headers()["content-range"], "bytes */10000");

    cancel.cancel();
}
