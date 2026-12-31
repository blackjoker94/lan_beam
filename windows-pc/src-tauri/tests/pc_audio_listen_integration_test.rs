use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::capture_routes::CaptureBridge;
use lanbeam_hub_lib::core::network::https_wss_server::{
    HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::platform::audio_loopback_win::{
    LoopbackAudioChunk, PcAudioLoopbackService,
};
use lanbeam_hub_lib::core::platform::audio_render_win::NoopLanMicAudioSink;
use lanbeam_hub_lib::core::platform::screen_capture_win::SyntheticScreenCaptureService;
use lanbeam_hub_lib::core::protocol::audio_frame::{decode_audio_frame, AUDIO_FRAME_HEADER_LEN};
use lanbeam_hub_lib::core::protocol::constants::{
    AUDIO_LISTEN_CHANNELS, AUDIO_LISTEN_SAMPLE_RATE_HZ, HEADER_AUTHORIZATION, HEADER_DEVICE_ID,
    ROUTE_AUDIO_LISTEN,
};
use lanbeam_hub_lib::core::security::cert_service::{generate_identity, install_crypto_provider};
use lanbeam_hub_lib::domain::entities::{CaptureSettings, StoredTrustedDevice};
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

struct CountingLoopbackService {
    starts: Arc<AtomicUsize>,
    stops: Arc<AtomicUsize>,
}

impl CountingLoopbackService {
    fn new() -> Self {
        Self {
            starts: Arc::new(AtomicUsize::new(0)),
            stops: Arc::new(AtomicUsize::new(0)),
        }
    }
}

impl PcAudioLoopbackService for CountingLoopbackService {
    fn start_stream(
        &self,
        on_chunk: Arc<dyn Fn(LoopbackAudioChunk) + Send + Sync>,
        stop_flag: Arc<AtomicBool>,
    ) -> AppResult<()> {
        let starts = Arc::clone(&self.starts);
        let stops = Arc::clone(&self.stops);
        starts.fetch_add(1, Ordering::SeqCst);
        std::thread::spawn(move || {
            let pcm: Vec<u8> = (0..1920)
                .flat_map(|i| ((i as i16).wrapping_mul(17)).to_le_bytes())
                .collect();
            while !stop_flag.load(Ordering::SeqCst) {
                on_chunk(LoopbackAudioChunk {
                    sample_rate: AUDIO_LISTEN_SAMPLE_RATE_HZ,
                    channels: AUDIO_LISTEN_CHANNELS,
                    is_silent: false,
                    pcm_le: pcm.clone(),
                });
                std::thread::sleep(Duration::from_millis(10));
            }
            stops.fetch_add(1, Ordering::SeqCst);
        });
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
async fn pc_audio_listen_enforces_auth_privacy_and_streams_lba1_frames() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let cert_pem = identity.certificate_pem.clone();
    let device_id = "phone-audio-1";
    let token = "tok_audio_listen_secret_123456";

    let server = HttpsWssServer::with_defaults(
        identity,
        "Audio-PC".to_string(),
        None,
        Arc::new(TestCallbacks {
            device_id: device_id.to_string(),
            token: token.to_string(),
        }),
    );

    let loopback = Arc::new(CountingLoopbackService::new());
    let capture = Arc::new(CaptureBridge::with_audio_loopback(
        Arc::new(SyntheticScreenCaptureService::new()),
        Arc::new(NoopLanMicAudioSink::new()),
        loopback.clone(),
    ));
    server.set_capture_bridge(Arc::clone(&capture)).await;

    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");
    let client = build_pinned_client(&cert_pem);
    let url = format!("https://127.0.0.1:{port}{ROUTE_AUDIO_LISTEN}");

    // 1. Unauthenticated request must be 401.
    let unauth = client.get(&url).send().await.expect("unauth request");
    assert_eq!(unauth.status(), reqwest::StatusCode::UNAUTHORIZED);

    // 2. Disabled privacy toggle must be 403.
    capture.apply_settings(CaptureSettings {
        allow_pc_audio_listen: false,
        ..CaptureSettings::default()
    });
    let forbidden = client
        .get(&url)
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .expect("forbidden request");
    assert_eq!(forbidden.status(), reqwest::StatusCode::FORBIDDEN);

    // 3. Enabled privacy toggle streams valid LBA1 frames and stops loopback when dropped.
    capture.apply_settings(CaptureSettings::default());
    let mut resp = client
        .get(&url)
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .expect("stream request");
    assert_eq!(resp.status(), reqwest::StatusCode::OK);

    let mut buf = Vec::new();
    let frame = loop {
        let chunk = resp
            .chunk()
            .await
            .expect("chunk")
            .expect("non-empty audio stream");
        buf.extend_from_slice(&chunk);
        if buf.len() >= AUDIO_FRAME_HEADER_LEN {
            let pcm_len = u16::from_be_bytes([buf[8], buf[9]]) as usize;
            if buf.len() >= AUDIO_FRAME_HEADER_LEN + pcm_len {
                break decode_audio_frame(&buf[..AUDIO_FRAME_HEADER_LEN + pcm_len])
                    .expect("decode LBA1 frame");
            }
        }
    };
    assert!(frame.seq >= 1);
    assert!(!frame.pcm_le.is_empty());
    assert!(capture.audio_listen_status_snapshot().active);
    assert_eq!(capture.audio_listen_status_snapshot().listener_count, 1);

    // Dropping the response closes the stream and decrements refcount to stop loopback.
    drop(resp);
    tokio::time::sleep(Duration::from_millis(80)).await;
    assert_eq!(capture.audio_listen_status_snapshot().listener_count, 0);
    assert!(!capture.audio_listen_status_snapshot().active);
    assert!(loopback.starts.load(Ordering::SeqCst) >= 1);
    assert!(loopback.stops.load(Ordering::SeqCst) >= 1);

    cancel.cancel();
}

struct ExitingLoopbackService;

impl PcAudioLoopbackService for ExitingLoopbackService {
    fn start_stream(
        &self,
        on_chunk: Arc<dyn Fn(LoopbackAudioChunk) + Send + Sync>,
        _stop_flag: Arc<AtomicBool>,
    ) -> AppResult<()> {
        std::thread::spawn(move || {
            let pcm = vec![0u8; 3840];
            on_chunk(LoopbackAudioChunk {
                sample_rate: AUDIO_LISTEN_SAMPLE_RATE_HZ,
                channels: AUDIO_LISTEN_CHANNELS,
                is_silent: true,
                pcm_le: pcm,
            });
            // Exit immediately without stop_flag being set to simulate hardware error.
        });
        Ok(())
    }
}

#[tokio::test]
async fn unexpected_loopback_thread_exit_cleans_up_active_listen_sessions() {
    install_crypto_provider();
    let identity = generate_identity().expect("generate identity");
    let cert_pem = identity.certificate_pem.clone();
    let device_id = "phone-audio-exit";
    let token = "tok_audio_exit_secret_123456";

    let server = HttpsWssServer::with_defaults(
        identity,
        "Audio-PC-Exit".to_string(),
        None,
        Arc::new(TestCallbacks {
            device_id: device_id.to_string(),
            token: token.to_string(),
        }),
    );
    let capture = Arc::new(CaptureBridge::with_audio_loopback(
        Arc::new(SyntheticScreenCaptureService::new()),
        Arc::new(NoopLanMicAudioSink::new()),
        Arc::new(ExitingLoopbackService),
    ));
    server.set_capture_bridge(Arc::clone(&capture)).await;

    let cancel = CancellationToken::new();
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");
    let client = build_pinned_client(&cert_pem);
    let url = format!("https://127.0.0.1:{port}{ROUTE_AUDIO_LISTEN}");

    let _resp = client
        .get(&url)
        .header(HEADER_DEVICE_ID, device_id)
        .header(HEADER_AUTHORIZATION, format!("Bearer {token}"))
        .send()
        .await
        .expect("stream request");

    tokio::time::sleep(Duration::from_millis(80)).await;
    let status = capture.audio_listen_status_snapshot();
    assert!(!status.active);
    assert_eq!(status.listener_count, 0);

    cancel.cancel();
}
