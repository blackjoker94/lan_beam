use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::time::Duration;

use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::https_wss_server::{
    Clock, HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::platform::clipboard_win::{
    validate_and_inspect_png, ClipboardImageData, ClipboardProvider,
};
use lanbeam_hub_lib::core::platform::screen_capture_win::encode_rgb_png;
use lanbeam_hub_lib::core::protocol::constants::{
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, MAX_CLIPBOARD_IMAGE_BYTES, ROUTE_CLIPBOARD_IMAGE,
    ROUTE_CLIPBOARD_IMAGE_CURRENT,
};
use lanbeam_hub_lib::core::security::cert_service::{generate_identity, install_crypto_provider};
use lanbeam_hub_lib::domain::clipboard_service::{ClipboardPeerContext, ClipboardService};
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use sha2::{Digest, Sha256};
use tokio::sync::RwLock;
use tokio_util::sync::CancellationToken;

struct FixedClock;
impl Clock for FixedClock {
    fn now_ms(&self) -> i64 {
        1_767_014_500_000
    }
}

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

struct FakeClipboard {
    image: std::sync::Mutex<Option<ClipboardImageData>>,
}
impl FakeClipboard {
    fn new() -> Self {
        Self {
            image: std::sync::Mutex::new(None),
        }
    }
}
impl ClipboardProvider for FakeClipboard {
    fn read_text(&self) -> AppResult<Option<String>> {
        Ok(None)
    }
    fn write_text(&self, _text: &str) -> AppResult<()> {
        Ok(())
    }
    fn read_image_png(&self) -> AppResult<Option<ClipboardImageData>> {
        Ok(self.image.lock().unwrap().clone())
    }
    fn write_image_png(&self, data: &[u8]) -> AppResult<()> {
        let (width, height) = validate_and_inspect_png(data)?;
        *self.image.lock().unwrap() = Some(ClipboardImageData {
            png_bytes: data.to_vec(),
            width,
            height,
        });
        Ok(())
    }
}

struct FakePeerCtx;
impl ClipboardPeerContext for FakePeerCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        vec!["phone-img-1".to_string()]
    }
    fn active_target_peer_id(&self) -> Option<String> {
        Some("phone-img-1".to_string())
    }
    fn resolve_peer_name(&self, _device_id: &str) -> Option<String> {
        Some("Pixel-Img".to_string())
    }
    fn load_auto_sync_peer_ids(&self) -> HashSet<String> {
        HashSet::new()
    }
    fn save_auto_sync_peer_ids(&self, _peer_ids: HashSet<String>) -> AppResult<()> {
        Ok(())
    }
}

fn build_pinned_client(cert_pem: &str) -> reqwest::Client {
    let cert = reqwest::Certificate::from_pem(cert_pem.as_bytes()).expect("valid cert");
    reqwest::Client::builder()
        .use_rustls_tls()
        .add_root_certificate(cert)
        .timeout(Duration::from_secs(5))
        .build()
        .expect("build client")
}

#[tokio::test]
async fn clipboard_image_routes_roundtrip_validate_png_and_redact_debug() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let cert_pem = identity.certificate_pem.clone();
    let device_id = "phone-img-1";
    let token = "tok_clip_img_secret_123456";

    let server = Arc::new(HttpsWssServer::with_defaults(
        identity,
        "Img-PC".to_string(),
        None,
        Arc::new(TestCallbacks {
            device_id: device_id.to_string(),
            token: token.to_string(),
        }),
    ));
    let clipboard = Arc::new(FakeClipboard::new());
    let service = Arc::new(ClipboardService::new(
        clipboard.clone(),
        Arc::new(FixedClock),
        Arc::new(RwLock::new(Some(Arc::clone(&server)))),
        Arc::new(FakePeerCtx),
    ));
    server
        .set_clipboard_image_bridge(service.image_bridge())
        .await;

    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");
    let client = build_pinned_client(&cert_pem);

    let png = encode_rgb_png(&[255, 0, 128, 0, 255, 64, 12, 34, 56, 200, 200, 200], 2, 2)
        .expect("encode png");
    let sha = hex::encode(Sha256::digest(&png));

    // 1. Unauthenticated upload rejected.
    let unauth = client
        .post(format!("https://127.0.0.1:{port}{ROUTE_CLIPBOARD_IMAGE}"))
        .body(png.clone())
        .send()
        .await
        .expect("unauth");
    assert_eq!(unauth.status(), reqwest::StatusCode::UNAUTHORIZED);

    // 2. Non-PNG rejected with 400.
    let bad = client
        .post(format!("https://127.0.0.1:{port}{ROUTE_CLIPBOARD_IMAGE}"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .body(b"not a png".to_vec())
        .send()
        .await
        .expect("bad png");
    assert_eq!(bad.status(), reqwest::StatusCode::BAD_REQUEST);

    // 3. Oversize rejected with 413 Payload Too Large by Axum DefaultBodyLimit.
    let oversize = client
        .post(format!("https://127.0.0.1:{port}{ROUTE_CLIPBOARD_IMAGE}"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .body(vec![0u8; MAX_CLIPBOARD_IMAGE_BYTES + 1])
        .send()
        .await
        .expect("oversize");
    assert_eq!(oversize.status(), reqwest::StatusCode::PAYLOAD_TOO_LARGE);

    // 4. Valid PNG upload succeeds, caches in memory, updates clipboard, and redacts Debug.
    let ok_res = client
        .post(format!("https://127.0.0.1:{port}{ROUTE_CLIPBOARD_IMAGE}"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .header("x-lanbeam-sha256", &sha)
        .body(png.clone())
        .send()
        .await
        .expect("upload png");
    assert_eq!(ok_res.status(), reqwest::StatusCode::OK);
    let body: serde_json::Value = ok_res.json().await.expect("json");
    let image_id = body["imageId"].as_str().expect("imageId").to_string();
    assert_eq!(body["width"].as_u64(), Some(2));
    assert_eq!(body["height"].as_u64(), Some(2));

    let snap = service.snapshot();
    assert_eq!(snap.history.len(), 1);
    let dbg = format!("{:?}", snap.history[0]);
    assert!(dbg.contains("[REDACTED]"));

    // 5. Fetch by imageId returns exact PNG bytes.
    let by_id = client
        .get(format!(
            "https://127.0.0.1:{port}{ROUTE_CLIPBOARD_IMAGE}/{image_id}"
        ))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .expect("get by id");
    assert_eq!(by_id.status(), reqwest::StatusCode::OK);
    assert_eq!(by_id.bytes().await.expect("bytes").as_ref(), png.as_slice());

    // 6. GET current returns exact PNG bytes from fake OS clipboard.
    let current = client
        .get(format!(
            "https://127.0.0.1:{port}{ROUTE_CLIPBOARD_IMAGE_CURRENT}"
        ))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .expect("get current");
    assert_eq!(current.status(), reqwest::StatusCode::OK);
    assert_eq!(
        current.bytes().await.expect("bytes").as_ref(),
        png.as_slice()
    );

    cancel.cancel();
}

#[test]
fn dib_to_png_preserves_mixed_alpha_and_fixes_all_zero_gdi_alpha() {
    use lanbeam_hub_lib::core::platform::clipboard_win::{dib_to_png, encode_png_thumbnail_base64};
    use std::io::Cursor;

    let make_dib32 = |pixels_bgra: &[[u8; 4]]| -> Vec<u8> {
        let mut dib = Vec::new();
        dib.extend_from_slice(&40u32.to_le_bytes()); // biSize
        dib.extend_from_slice(&2i32.to_le_bytes()); // width
        dib.extend_from_slice(&(-1i32).to_le_bytes()); // top-down height = 1
        dib.extend_from_slice(&1u16.to_le_bytes()); // planes
        dib.extend_from_slice(&32u16.to_le_bytes()); // bpp
        dib.extend_from_slice(&0u32.to_le_bytes()); // BI_RGB
        dib.extend_from_slice(&((pixels_bgra.len() * 4) as u32).to_le_bytes());
        dib.extend_from_slice(&[0u8; 16]);
        for p in pixels_bgra {
            dib.extend_from_slice(p);
        }
        dib
    };

    // Case 1: All alpha == 0 (legacy GDI screenshot) -> forced opaque (255).
    let gdi_dib = make_dib32(&[[10, 20, 30, 0], [40, 50, 60, 0]]);
    let gdi_png = dib_to_png(&gdi_dib).expect("gdi dib_to_png");
    let dec1 = png::Decoder::new(Cursor::new(&gdi_png.png_bytes));
    let mut r1 = dec1.read_info().expect("read info");
    let mut buf1 = vec![0u8; r1.output_buffer_size().expect("buf size")];
    r1.next_frame(&mut buf1).expect("frame");
    assert_eq!(buf1[3], 255);
    assert_eq!(buf1[7], 255);

    // Case 2: Mixed alpha (transparent + opaque) -> preserves alpha == 0.
    let rgba_dib = make_dib32(&[[10, 20, 30, 0], [40, 50, 60, 255]]);
    let rgba_png = dib_to_png(&rgba_dib).expect("rgba dib_to_png");
    let dec2 = png::Decoder::new(Cursor::new(&rgba_png.png_bytes));
    let mut r2 = dec2.read_info().expect("read info");
    let mut buf2 = vec![0u8; r2.output_buffer_size().expect("buf size")];
    r2.next_frame(&mut buf2).expect("frame");
    assert_eq!(buf2[3], 0);
    assert_eq!(buf2[7], 255);

    // Case 3: Thumbnail encoder downscales large PNGs cleanly.
    let large_w = 800u32;
    let large_h = 400u32;
    let large_rgb = vec![120u8; (large_w * large_h * 3) as usize];
    let large_png = encode_rgb_png(&large_rgb, large_w, large_h).expect("large png");
    let thumb_b64 = encode_png_thumbnail_base64(&large_png, 200).expect("thumb");
    use base64::Engine;
    let thumb_bytes = base64::engine::general_purpose::STANDARD
        .decode(thumb_b64)
        .expect("decode thumb");
    let (tw, th) =
        lanbeam_hub_lib::core::platform::clipboard_win::validate_and_inspect_png(&thumb_bytes)
            .expect("valid thumb png");
    assert_eq!(tw, 200);
    assert_eq!(th, 100);
}

#[tokio::test]
async fn enabling_auto_sync_primes_preexisting_clipboard_image() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let device_id = "phone-prime-1";
    let token = "tok_prime_secret_123456";
    let server = Arc::new(HttpsWssServer::with_defaults(
        identity,
        "Prime-PC".to_string(),
        None,
        Arc::new(TestCallbacks {
            device_id: device_id.to_string(),
            token: token.to_string(),
        }),
    ));
    let clipboard = Arc::new(FakeClipboard::new());
    let png = encode_rgb_png(&[255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0], 2, 2).expect("png");
    clipboard.write_image_png(&png).expect("seed image");

    let service = Arc::new(ClipboardService::new(
        clipboard,
        Arc::new(FixedClock),
        Arc::new(RwLock::new(Some(Arc::clone(&server)))),
        Arc::new(FakePeerCtx),
    ));

    service
        .set_auto_sync_for_peer("phone-img-1", true)
        .expect("enable auto sync");
    service.poll_clipboard_for_auto_sync().await;
    assert!(
        service.snapshot().history.is_empty(),
        "pre-existing clipboard image must be suppressed when enabling auto-sync"
    );
}
