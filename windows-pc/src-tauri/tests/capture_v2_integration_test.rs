use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::capture_routes::CaptureBridge;
use lanbeam_hub_lib::core::network::https_wss_server::{
    HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::network::udp_mic_listener::{IncomingUdpMicChunk, UdpMicListener};
use lanbeam_hub_lib::core::platform::audio_render_win::{
    compute_pcm16_rms_level, LanMicAudioSink, NoopLanMicAudioSink,
};
use lanbeam_hub_lib::core::platform::screen_capture_win::{
    downscale_bgra_to_rgb, encode_rgb_png, SyntheticScreenCaptureService,
};
use lanbeam_hub_lib::core::protocol::constants::{
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, ROUTE_CAPTURE_CAM_FRAME, ROUTE_CAPTURE_DISPLAYS,
    ROUTE_CAPTURE_MIC_CHUNK, ROUTE_CAPTURE_PEEK, ROUTE_CAPTURE_SCREENSHOT,
};
use lanbeam_hub_lib::core::protocol::udp_mic::UdpMicPacket;
use lanbeam_hub_lib::core::security::cert_service::{
    build_pinned_tls13_client_config, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::domain::entities::{CaptureSettings, StoredTrustedDevice};
use tokio::net::UdpSocket;
use tokio_util::sync::CancellationToken;

struct TestCallbacks {
    device_id: String,
    token: String,
}

impl ServerCallbacks for TestCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        if device_id == self.device_id {
            Some(self.token.clone())
        } else {
            None
        }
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

#[test]
fn screen_helpers_and_pcm_rms_work_deterministically() {
    let w = 640u32;
    let h = 360u32;
    let mut bgra = vec![0u8; (w * h * 4) as usize];
    for px in bgra.as_chunks_mut::<4>().0 {
        px[0] = 40; // B
        px[1] = 180; // G
        px[2] = 220; // R
        px[3] = 255;
    }
    let (out_w, out_h, rgb) = downscale_bgra_to_rgb(&bgra, w, h, 320);
    assert_eq!(out_w, 320);
    assert_eq!(out_h, 180);
    let png = encode_rgb_png(&rgb, out_w, out_h).expect("encode png");
    assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");

    let silent = [0u8; 8];
    assert_eq!(compute_pcm16_rms_level(&silent), 0.0);
    let half_scale = 16_384i16.to_le_bytes().repeat(16);
    let rms = compute_pcm16_rms_level(&half_scale);
    assert!(rms > 0.49 && rms < 0.51, "unexpected rms={rms}");
    assert_eq!(compute_pcm16_rms_level(&[1, 2, 3]), 0.0);
}

#[tokio::test]
async fn capture_routes_enforce_auth_privacy_png_peek_cam_mjpeg_and_mic() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let token = "tok_capture_test_secret_123456";
    let device_id = "phone-capture-1";

    let server = HttpsWssServer::with_defaults(
        identity.clone(),
        "Test-PC".to_string(),
        None,
        Arc::new(TestCallbacks {
            device_id: device_id.to_string(),
            token: token.to_string(),
        }),
    );

    let mic_sink = Arc::new(NoopLanMicAudioSink::new());
    let bridge = Arc::new(CaptureBridge::new(
        Arc::new(SyntheticScreenCaptureService::new()),
        Arc::clone(&mic_sink) as _,
    ));
    assert!(
        !mic_sink.is_monitor_enabled(),
        "monitor_mic_locally must default to false"
    );
    server.set_capture_bridge(Arc::clone(&bridge)).await;

    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");
    let mjpeg_port = bridge
        .start_local_mjpeg_server(cancel.clone())
        .await
        .expect("start mjpeg server");
    assert!(mjpeg_port > 0);

    let tls_cfg =
        build_pinned_tls13_client_config(&identity.cert_fingerprint).expect("pinned config");
    #[allow(deprecated)]
    let client = reqwest::Client::builder()
        .use_preconfigured_tls((*tls_cfg).clone())
        .timeout(Duration::from_secs(5))
        .build()
        .expect("reqwest client");
    let base = format!("https://127.0.0.1:{port}");
    let auth_hdr = format!("Bearer {token}");

    // 1. Unauthenticated requests must be rejected with 401.
    for path in [
        ROUTE_CAPTURE_DISPLAYS,
        ROUTE_CAPTURE_SCREENSHOT,
        ROUTE_CAPTURE_PEEK,
    ] {
        let res = client.get(format!("{base}{path}")).send().await.unwrap();
        assert_eq!(res.status().as_u16(), 401, "expected 401 on {path}");
    }
    for path in [ROUTE_CAPTURE_CAM_FRAME, ROUTE_CAPTURE_MIC_CHUNK] {
        let res = client
            .post(format!("{base}{path}"))
            .body(vec![0u8; 4])
            .send()
            .await
            .unwrap();
        assert_eq!(res.status().as_u16(), 401, "expected 401 on {path}");
    }

    // 2. Displays list.
    let res = client
        .get(format!("{base}{ROUTE_CAPTURE_DISPLAYS}"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, &auth_hdr)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status().as_u16(), 200);
    let body: serde_json::Value = res.json().await.unwrap();
    assert_eq!(body["displays"].as_array().unwrap().len(), 2);

    // 3. Screenshot PNG grab.
    let res = client
        .get(format!("{base}{ROUTE_CAPTURE_SCREENSHOT}?maxWidth=640"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, &auth_hdr)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status().as_u16(), 200);
    assert_eq!(
        res.headers().get("content-type").unwrap().to_str().unwrap(),
        "image/png"
    );
    let png_bytes = res.bytes().await.unwrap();
    assert_eq!(&png_bytes[..8], b"\x89PNG\r\n\x1a\n");

    // 4. Live Screen Peek multipart stream + privacy toggle cancellation.
    let mut peek_res = client
        .get(format!("{base}{ROUTE_CAPTURE_PEEK}?fps=5&maxWidth=320"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, &auth_hdr)
        .send()
        .await
        .unwrap();
    assert_eq!(peek_res.status().as_u16(), 200);
    let first_chunk = peek_res.chunk().await.unwrap().expect("first peek chunk");
    let first_str = String::from_utf8_lossy(&first_chunk);
    assert!(first_str.contains("--lanbeamframe"));
    assert!(first_str.contains("Content-Type: image/png"));
    assert!(!bridge.active_peeks_snapshot().is_empty());

    bridge.apply_settings(CaptureSettings {
        allow_screen_peek: false,
        allow_lan_mic: true,
        allow_lan_cam: true,
        monitor_mic_locally: false,
        allow_pc_audio_listen: true,
    });
    assert!(bridge.active_peeks_snapshot().is_empty());

    let denied = client
        .get(format!("{base}{ROUTE_CAPTURE_SCREENSHOT}"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, &auth_hdr)
        .send()
        .await
        .unwrap();
    assert_eq!(denied.status().as_u16(), 403);

    // 5. LAN Cam JPEG validation + localhost MJPEG output + token check.
    let bad_cam = client
        .post(format!("{base}{ROUTE_CAPTURE_CAM_FRAME}"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, &auth_hdr)
        .body(vec![0x00, 0x01, 0x02, 0x03])
        .send()
        .await
        .unwrap();
    assert_eq!(bad_cam.status().as_u16(), 400);

    let fake_jpeg = vec![0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9];
    let ok_cam = client
        .post(format!("{base}{ROUTE_CAPTURE_CAM_FRAME}"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, &auth_hdr)
        .header("x-lanbeam-width", "640")
        .header("x-lanbeam-height", "480")
        .body(fake_jpeg.clone())
        .send()
        .await
        .unwrap();
    assert_eq!(ok_cam.status().as_u16(), 200);

    let frame_view = bridge
        .get_latest_cam_frame_base64()
        .expect("latest cam frame");
    assert_eq!(frame_view.mime_type, "image/jpeg");
    assert_eq!(frame_view.width, 640);
    assert!(!format!("{frame_view:?}").contains(&frame_view.base64_data));

    let mjpeg_url = bridge.current_mjpeg_url().expect("mjpeg url");
    let plain_client = reqwest::Client::builder()
        .timeout(Duration::from_secs(3))
        .build()
        .unwrap();
    let bad_mjpeg = plain_client
        .get(format!(
            "http://127.0.0.1:{mjpeg_port}/cam/wrong_token.mjpeg"
        ))
        .send()
        .await
        .unwrap();
    assert_eq!(bad_mjpeg.status().as_u16(), 404);

    let mut mjpeg_res = plain_client.get(&mjpeg_url).send().await.unwrap();
    assert_eq!(mjpeg_res.status().as_u16(), 200);
    let mjpeg_chunk = mjpeg_res.chunk().await.unwrap().expect("mjpeg chunk");
    assert!(String::from_utf8_lossy(&mjpeg_chunk).contains("--lanbeamcam"));

    // 6. HTTPS LAN Mic chunk fallback.
    let pcm = 8000i16.to_le_bytes().repeat(160);
    let mic_res = client
        .post(format!("{base}{ROUTE_CAPTURE_MIC_CHUNK}?sampleRate=16000"))
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, &auth_hdr)
        .body(pcm.clone())
        .send()
        .await
        .unwrap();
    assert_eq!(mic_res.status().as_u16(), 200);
    assert_eq!(mic_sink.total_bytes(), pcm.len() as u64);
    assert!(bridge.mic_status_snapshot(None).vu_level > 0.2);

    // 7. Peer revocation clears cam, mic, and peeks cleanly.
    bridge.stop_all_for_peer(device_id);
    assert!(!bridge.cam_status_snapshot().active);
    assert!(!bridge.mic_status_snapshot(None).active);

    cancel.cancel();
}

#[tokio::test]
async fn udp_mic_listener_enforces_hmac_replay_and_revocation() {
    let listener = UdpMicListener::new();
    let online = Arc::new(Mutex::new(true));
    let online_check = Arc::clone(&online);
    let received: Arc<Mutex<Vec<u32>>> = Arc::new(Mutex::new(Vec::new()));
    let received_sink = Arc::clone(&received);

    let cancel = CancellationToken::new();
    let port = listener
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            Arc::new(move |id| id == "phone-1" && *online_check.lock().unwrap()),
            Arc::new(move |chunk: IncomingUdpMicChunk| {
                received_sink.lock().unwrap().push(chunk.seq);
            }),
            cancel.clone(),
        )
        .await
        .expect("bind udp mic");

    let token = "tok_udp_mic_secret_xyz";
    listener.register_peer_session(
        "phone-1".to_string(),
        "sess-abc".to_string(),
        token.to_string(),
    );

    let sender = UdpSocket::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
        .await
        .unwrap();
    let target = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port);
    let pcm = vec![0x10, 0x00, 0xF0, 0xFF];

    // Valid seq=1
    let p1 = UdpMicPacket::sign(token, "phone-1", "sess-abc", 1, 16_000, pcm.clone())
        .unwrap()
        .encode()
        .unwrap();
    sender.send_to(&p1, target).await.unwrap();

    // Replay seq=1 (must drop)
    sender.send_to(&p1, target).await.unwrap();

    // Wrong session (must drop)
    let bad_sess = UdpMicPacket::sign(token, "phone-1", "wrong-sess", 2, 16_000, pcm.clone())
        .unwrap()
        .encode()
        .unwrap();
    sender.send_to(&bad_sess, target).await.unwrap();

    // Wrong HMAC (must drop)
    let bad_mac = UdpMicPacket::sign("bad_token", "phone-1", "sess-abc", 3, 16_000, pcm.clone())
        .unwrap()
        .encode()
        .unwrap();
    sender.send_to(&bad_mac, target).await.unwrap();

    // Valid seq=4
    let p4 = UdpMicPacket::sign(token, "phone-1", "sess-abc", 4, 16_000, pcm.clone())
        .unwrap()
        .encode()
        .unwrap();
    sender.send_to(&p4, target).await.unwrap();

    // Wait deterministically for p1 and p4 before revoking the peer session.
    for _ in 0..50 {
        if received.lock().unwrap().len() >= 2 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    // Revoke and send seq=5 (must drop)
    listener.revoke_peer_session("phone-1");
    let p5 = UdpMicPacket::sign(token, "phone-1", "sess-abc", 5, 16_000, pcm)
        .unwrap()
        .encode()
        .unwrap();
    sender.send_to(&p5, target).await.unwrap();

    tokio::time::sleep(Duration::from_millis(50)).await;
    let seqs = received.lock().unwrap().clone();
    assert_eq!(seqs, vec![1, 4]);

    cancel.cancel();
}
