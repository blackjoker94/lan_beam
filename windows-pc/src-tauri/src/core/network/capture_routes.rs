use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex as StdMutex, RwLock as StdRwLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::body::{Body, Bytes};
use axum::extract::{Path as AxumPath, Query, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use serde::Deserialize;
use serde_json::json;
use tokio::sync::broadcast;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::udp_mic_listener::IncomingUdpMicChunk;
use crate::core::platform::audio_loopback_win::{
    compute_stereo_pcm16_rms, LoopbackAudioChunk, PcAudioLoopbackService,
    SyntheticAudioLoopbackService,
};
use crate::core::platform::audio_render_win::LanMicAudioSink;
use crate::core::platform::screen_capture_win::ScreenCaptureService;
use crate::core::protocol::audio_frame::{encode_audio_frame, AUDIO_FRAME_FLAG_SILENT};
use crate::core::protocol::constants::{
    AUDIO_LISTEN_BITS_PER_SAMPLE, AUDIO_LISTEN_CHANNELS, AUDIO_LISTEN_SAMPLE_RATE_HZ,
    DEFAULT_PEEK_MAX_WIDTH, DEFAULT_SCREENSHOT_MAX_WIDTH, DEFAULT_SCREEN_PEEK_FPS,
    MAX_CAM_FRAME_BYTES, MAX_CAPTURE_MAX_WIDTH, MAX_MIC_HTTP_CHUNK_BYTES, MAX_SCREEN_PEEK_FPS,
    MIN_CAPTURE_MAX_WIDTH,
};
use crate::core::protocol::udp_mic::UdpMicPacket;
use crate::core::security::hmac_verifier::{constant_time_eq, generate_nonce};
use crate::domain::entities::{
    ActiveAudioListenSession, ActivePeekSession, CaptureSettings, LanCamStatus, LanMicStatus,
    LatestCamFrameView, PcAudioListenStatus,
};

const PEEK_BOUNDARY: &str = "lanbeamframe";
const MJPEG_BOUNDARY: &str = "lanbeamcam";
const MIC_NOTIFY_THROTTLE: Duration = Duration::from_millis(150);
const CAM_NOTIFY_THROTTLE: Duration = Duration::from_millis(300);
const STREAM_IDLE_TIMEOUT: Duration = Duration::from_secs(4);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScreenshotQuery {
    #[serde(default)]
    pub display_id: Option<String>,
    #[serde(default)]
    pub max_width: Option<u32>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PeekQuery {
    #[serde(default)]
    pub display_id: Option<String>,
    #[serde(default)]
    pub max_width: Option<u32>,
    #[serde(default)]
    pub fps: Option<u32>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MicChunkQuery {
    #[serde(default)]
    pub sample_rate: Option<u32>,
}

struct ActivePeekEntry {
    session: ActivePeekSession,
    cancel: CancellationToken,
}

struct ActiveAudioListenEntry {
    session: ActiveAudioListenSession,
    cancel: CancellationToken,
}

struct AudioListenState {
    sessions: HashMap<String, ActiveAudioListenEntry>,
    stop_flag: Option<Arc<AtomicBool>>,
    frame_tx: broadcast::Sender<Arc<Vec<u8>>>,
    seq: Arc<AtomicU32>,
    vu_level: f32,
    last_notify_at: Instant,
}

impl Default for AudioListenState {
    fn default() -> Self {
        let (frame_tx, _) = broadcast::channel(12);
        Self {
            sessions: HashMap::new(),
            stop_flag: None,
            frame_tx,
            seq: Arc::new(AtomicU32::new(0)),
            vu_level: 0.0,
            last_notify_at: Instant::now() - MIC_NOTIFY_THROTTLE,
        }
    }
}

struct ActiveMicState {
    active: bool,
    peer_device_id: Option<String>,
    peer_device_name: Option<String>,
    transport: String,
    sample_rate: u32,
    vu_level: f32,
    packets_received: u64,
    last_chunk_at: Option<Instant>,
    last_notify_at: Instant,
}

impl Default for ActiveMicState {
    fn default() -> Self {
        Self {
            active: false,
            peer_device_id: None,
            peer_device_name: None,
            transport: "idle".to_string(),
            sample_rate: 16_000,
            vu_level: 0.0,
            packets_received: 0,
            last_chunk_at: None,
            last_notify_at: Instant::now() - MIC_NOTIFY_THROTTLE,
        }
    }
}

struct LatestCamFrameState {
    active: bool,
    peer_device_id: Option<String>,
    peer_device_name: Option<String>,
    jpeg_bytes: Option<Arc<Vec<u8>>>,
    width: u32,
    height: u32,
    fps: f32,
    frame_seq: u64,
    window_frames: u32,
    window_start: Instant,
    last_frame_at: Option<Instant>,
    last_notify_at: Instant,
    frame_tx: broadcast::Sender<Arc<Vec<u8>>>,
    mjpeg_cancel: CancellationToken,
}

impl Default for LatestCamFrameState {
    fn default() -> Self {
        let (frame_tx, _) = broadcast::channel(8);
        Self {
            active: false,
            peer_device_id: None,
            peer_device_name: None,
            jpeg_bytes: None,
            width: 0,
            height: 0,
            fps: 0.0,
            frame_seq: 0,
            window_frames: 0,
            window_start: Instant::now(),
            last_frame_at: None,
            last_notify_at: Instant::now() - CAM_NOTIFY_THROTTLE,
            frame_tx,
            mjpeg_cancel: CancellationToken::new(),
        }
    }
}

struct LocalMjpegHandle {
    port: u16,
    token: String,
}

#[derive(Clone)]
struct LocalMjpegState {
    mjpeg_handle: Arc<StdMutex<Option<LocalMjpegHandle>>>,
    cam_state: Arc<StdMutex<LatestCamFrameState>>,
}

type PeerNameResolver = Arc<dyn Fn(&str) -> Option<String> + Send + Sync>;

/// Authenticated HTTPS bridge for Phase 10 (`v2.0`) Screen Peek, Screenshot Grab,
/// LAN Mic HTTP fallback, and LAN Cam JPEG ingest + localhost-only MJPEG output.
pub struct CaptureBridge {
    screen_capture: Arc<dyn ScreenCaptureService>,
    mic_sink: Arc<dyn LanMicAudioSink>,
    audio_loopback: Arc<dyn PcAudioLoopbackService>,
    settings: Arc<StdRwLock<CaptureSettings>>,
    active_peeks: Arc<StdMutex<HashMap<String, ActivePeekEntry>>>,
    audio_listen: Arc<StdMutex<AudioListenState>>,
    mic_state: Arc<StdMutex<ActiveMicState>>,
    cam_state: Arc<StdMutex<LatestCamFrameState>>,
    mjpeg_handle: Arc<StdMutex<Option<LocalMjpegHandle>>>,
    events_tx: broadcast::Sender<()>,
    peer_name_resolver: StdRwLock<Option<PeerNameResolver>>,
}

impl CaptureBridge {
    pub fn new(
        screen_capture: Arc<dyn ScreenCaptureService>,
        mic_sink: Arc<dyn LanMicAudioSink>,
    ) -> Self {
        Self::with_audio_loopback(
            screen_capture,
            mic_sink,
            Arc::new(SyntheticAudioLoopbackService::new()),
        )
    }

    pub fn with_audio_loopback(
        screen_capture: Arc<dyn ScreenCaptureService>,
        mic_sink: Arc<dyn LanMicAudioSink>,
        audio_loopback: Arc<dyn PcAudioLoopbackService>,
    ) -> Self {
        let (events_tx, _) = broadcast::channel(64);
        Self {
            screen_capture,
            mic_sink,
            audio_loopback,
            settings: Arc::new(StdRwLock::new(CaptureSettings::default())),
            active_peeks: Arc::new(StdMutex::new(HashMap::new())),
            audio_listen: Arc::new(StdMutex::new(AudioListenState::default())),
            mic_state: Arc::new(StdMutex::new(ActiveMicState::default())),
            cam_state: Arc::new(StdMutex::new(LatestCamFrameState::default())),
            mjpeg_handle: Arc::new(StdMutex::new(None)),
            events_tx,
            peer_name_resolver: StdRwLock::new(None),
        }
    }

    pub fn screen_capture(&self) -> Arc<dyn ScreenCaptureService> {
        Arc::clone(&self.screen_capture)
    }

    pub fn mic_sink(&self) -> Arc<dyn LanMicAudioSink> {
        Arc::clone(&self.mic_sink)
    }

    pub fn set_peer_name_resolver(&self, resolver: PeerNameResolver) {
        if let Ok(mut guard) = self.peer_name_resolver.write() {
            *guard = Some(resolver);
        }
    }

    pub fn subscribe_changes(&self) -> broadcast::Receiver<()> {
        self.events_tx.subscribe()
    }

    pub fn settings(&self) -> CaptureSettings {
        self.settings.read().map(|g| *g).unwrap_or_default()
    }

    pub fn apply_settings(&self, settings: CaptureSettings) {
        if let Ok(mut guard) = self.settings.write() {
            *guard = settings;
        }
        self.mic_sink
            .set_monitor_enabled(settings.monitor_mic_locally);
        if !settings.allow_screen_peek {
            self.stop_all_peeks();
        }
        if !settings.allow_lan_mic {
            self.stop_mic_for_peer(None);
        }
        if !settings.allow_lan_cam {
            self.stop_cam_for_peer(None);
        }
        if !settings.allow_pc_audio_listen {
            let _ = self.stop_audio_listen_sessions(None, None);
        }
        let _ = self.events_tx.send(());
    }

    pub fn audio_listen_status_snapshot(&self) -> PcAudioListenStatus {
        let Ok(guard) = self.audio_listen.lock() else {
            return PcAudioListenStatus::default();
        };
        let mut sessions: Vec<ActiveAudioListenSession> =
            guard.sessions.values().map(|e| e.session.clone()).collect();
        sessions.sort_by_key(|s| std::cmp::Reverse(s.started_at_ms));
        PcAudioListenStatus {
            active: !sessions.is_empty(),
            listener_count: sessions.len(),
            sample_rate: AUDIO_LISTEN_SAMPLE_RATE_HZ,
            channels: AUDIO_LISTEN_CHANNELS,
            vu_level: if sessions.is_empty() {
                0.0
            } else {
                guard.vu_level
            },
            sessions,
        }
    }

    /// Cancels matching Private Listening sessions and returns affected `(session_id, peer_id)` pairs.
    pub fn stop_audio_listen_sessions(
        &self,
        session_id: Option<&str>,
        peer_device_id: Option<&str>,
    ) -> Vec<(String, String)> {
        let mut stopped = Vec::new();
        let mut tokens = Vec::new();
        let mut should_stop_loopback = false;
        let mut stop_flag_to_set: Option<Arc<AtomicBool>> = None;

        if let Ok(mut guard) = self.audio_listen.lock() {
            let ids: Vec<String> = guard
                .sessions
                .iter()
                .filter(|(id, entry)| {
                    let match_sess = session_id.is_none_or(|s| s == id.as_str());
                    let match_peer =
                        peer_device_id.is_none_or(|p| p == entry.session.peer_device_id.as_str());
                    match_sess && match_peer
                })
                .map(|(k, _)| k.clone())
                .collect();
            for id in ids {
                if let Some(entry) = guard.sessions.remove(&id) {
                    stopped.push((entry.session.session_id, entry.session.peer_device_id));
                    tokens.push(entry.cancel);
                }
            }
            if guard.sessions.is_empty() {
                guard.vu_level = 0.0;
                stop_flag_to_set = guard.stop_flag.take();
                should_stop_loopback = stop_flag_to_set.is_some();
            }
        }

        for tok in tokens {
            tok.cancel();
        }
        if should_stop_loopback {
            if let Some(flag) = stop_flag_to_set {
                flag.store(true, Ordering::Relaxed);
            }
        }
        if !stopped.is_empty() {
            let _ = self.events_tx.send(());
        }
        stopped
    }

    pub fn active_peeks_snapshot(&self) -> Vec<ActivePeekSession> {
        let Ok(guard) = self.active_peeks.lock() else {
            return Vec::new();
        };
        let mut list: Vec<ActivePeekSession> = guard.values().map(|e| e.session.clone()).collect();
        list.sort_by_key(|s| std::cmp::Reverse(s.started_at_ms));
        list
    }

    pub fn mic_status_snapshot(&self, udp_port: Option<u16>) -> LanMicStatus {
        let Ok(guard) = self.mic_state.lock() else {
            return LanMicStatus::default();
        };
        LanMicStatus {
            active: guard.active,
            peer_device_id: guard.peer_device_id.clone(),
            peer_device_name: guard.peer_device_name.clone(),
            transport: guard.transport.clone(),
            udp_port,
            sample_rate: guard.sample_rate,
            vu_level: if guard.active { guard.vu_level } else { 0.0 },
            packets_received: guard.packets_received,
        }
    }

    pub fn cam_status_snapshot(&self) -> LanCamStatus {
        let mjpeg_url = self.current_mjpeg_url();
        let Ok(guard) = self.cam_state.lock() else {
            return LanCamStatus::default();
        };
        LanCamStatus {
            active: guard.active,
            peer_device_id: guard.peer_device_id.clone(),
            peer_device_name: guard.peer_device_name.clone(),
            width: guard.width,
            height: guard.height,
            fps: if guard.active { guard.fps } else { 0.0 },
            frame_seq: guard.frame_seq,
            mjpeg_url: if guard.active { mjpeg_url } else { None },
        }
    }

    pub fn current_mjpeg_url(&self) -> Option<String> {
        let guard = self.mjpeg_handle.lock().ok()?;
        let handle = guard.as_ref()?;
        Some(format!(
            "http://127.0.0.1:{}/cam/{}.mjpeg",
            handle.port, handle.token
        ))
    }

    pub fn get_latest_cam_frame_base64(&self) -> Option<LatestCamFrameView> {
        let guard = self.cam_state.lock().ok()?;
        if !guard.active {
            return None;
        }
        let bytes = guard.jpeg_bytes.as_ref()?;
        Some(LatestCamFrameView {
            mime_type: "image/jpeg".to_string(),
            base64_data: BASE64_STANDARD.encode(bytes.as_slice()),
            width: guard.width,
            height: guard.height,
            seq: guard.frame_seq,
        })
    }

    pub fn active_mic_peer_id(&self) -> Option<String> {
        self.mic_state
            .lock()
            .ok()
            .filter(|g| g.active)
            .and_then(|g| g.peer_device_id.clone())
    }

    pub fn active_cam_peer_id(&self) -> Option<String> {
        self.cam_state
            .lock()
            .ok()
            .filter(|g| g.active)
            .and_then(|g| g.peer_device_id.clone())
    }

    /// Starts a localhost-only (`127.0.0.1:0`) MJPEG server protected by a
    /// rotating CSPRNG path token verified in constant time (for OBS / VLC).
    pub async fn start_local_mjpeg_server(
        &self,
        cancel_token: CancellationToken,
    ) -> AppResult<u16> {
        let listener =
            tokio::net::TcpListener::bind(SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0))
                .await
                .map_err(|e| {
                    AppError::Network(format!("Failed to bind local MJPEG server: {e}"))
                })?;
        let port = listener
            .local_addr()
            .map_err(|e| AppError::Network(format!("Failed to read local MJPEG port: {e}")))?
            .port();

        let token = generate_nonce(24);
        if let Ok(mut guard) = self.mjpeg_handle.lock() {
            *guard = Some(LocalMjpegHandle { port, token });
        }

        let state = LocalMjpegState {
            mjpeg_handle: Arc::clone(&self.mjpeg_handle),
            cam_state: Arc::clone(&self.cam_state),
        };
        let app = Router::new()
            .route("/cam/{token_file}", get(handle_local_mjpeg))
            .with_state(state);

        let handle_ref = Arc::clone(&self.mjpeg_handle);
        tokio::spawn(async move {
            let _ = axum::serve(listener, app)
                .with_graceful_shutdown(async move {
                    cancel_token.cancelled().await;
                })
                .await;
            if let Ok(mut guard) = handle_ref.lock() {
                guard.take();
            }
        });

        Ok(port)
    }

    /// Marks inactive LAN Mic / Cam sessions idle after `STREAM_IDLE_TIMEOUT`.
    pub fn expire_idle_streams(&self) -> bool {
        let mut changed = false;
        if let Ok(mut mic) = self.mic_state.lock() {
            if mic.active
                && mic
                    .last_chunk_at
                    .is_some_and(|t| t.elapsed() >= STREAM_IDLE_TIMEOUT)
            {
                mic.active = false;
                mic.vu_level = 0.0;
                mic.transport = "idle".to_string();
                mic.last_chunk_at = None;
                self.mic_sink.stop();
                changed = true;
            }
        }
        if let Ok(mut cam) = self.cam_state.lock() {
            if cam.active
                && cam
                    .last_frame_at
                    .is_some_and(|t| t.elapsed() >= STREAM_IDLE_TIMEOUT)
            {
                cam.active = false;
                cam.fps = 0.0;
                cam.jpeg_bytes = None;
                cam.last_frame_at = None;
                cam.mjpeg_cancel.cancel();
                cam.mjpeg_cancel = CancellationToken::new();
                changed = true;
            }
        }
        if changed {
            self.rotate_mjpeg_token();
            let _ = self.events_tx.send(());
        }
        changed
    }

    pub fn ingest_udp_mic_chunk(&self, chunk: IncomingUdpMicChunk) {
        if !self.settings().allow_lan_mic {
            return;
        }
        self.ingest_mic_pcm(
            &chunk.peer_device_id,
            chunk.sample_rate,
            &chunk.pcm_le,
            "udp",
        );
    }

    fn ingest_mic_pcm(
        &self,
        peer_device_id: &str,
        sample_rate: u32,
        pcm_le: &[u8],
        transport: &str,
    ) {
        let level = self.mic_sink.push_pcm16_mono(sample_rate, pcm_le);
        let peer_name = self.resolve_peer_name(peer_device_id);
        let should_notify = if let Ok(mut guard) = self.mic_state.lock() {
            let was_active = guard.active;
            guard.active = true;
            guard.peer_device_id = Some(peer_device_id.to_string());
            guard.peer_device_name = Some(peer_name);
            guard.transport = transport.to_string();
            guard.sample_rate = sample_rate;
            guard.vu_level = level;
            guard.packets_received = guard.packets_received.saturating_add(1);
            guard.last_chunk_at = Some(Instant::now());
            if !was_active || guard.last_notify_at.elapsed() >= MIC_NOTIFY_THROTTLE {
                guard.last_notify_at = Instant::now();
                true
            } else {
                false
            }
        } else {
            false
        };
        if should_notify {
            let _ = self.events_tx.send(());
        }
    }

    pub fn stop_peek_session(&self, session_id: &str) -> bool {
        let removed = self
            .active_peeks
            .lock()
            .ok()
            .and_then(|mut g| g.remove(session_id));
        if let Some(entry) = removed {
            entry.cancel.cancel();
            let _ = self.events_tx.send(());
            return true;
        }
        false
    }

    pub fn stop_all_peeks(&self) {
        let tokens: Vec<CancellationToken> = self
            .active_peeks
            .lock()
            .map(|mut g| g.drain().map(|(_, e)| e.cancel).collect())
            .unwrap_or_default();
        if !tokens.is_empty() {
            for tok in tokens {
                tok.cancel();
            }
            let _ = self.events_tx.send(());
        }
    }

    pub fn stop_mic_for_peer(&self, peer_device_id: Option<&str>) -> bool {
        let changed = if let Ok(mut guard) = self.mic_state.lock() {
            let matches = match peer_device_id {
                Some(id) => guard.peer_device_id.as_deref() == Some(id),
                None => true,
            };
            if matches && (guard.active || guard.peer_device_id.is_some()) {
                guard.active = false;
                guard.peer_device_id = None;
                guard.peer_device_name = None;
                guard.transport = "idle".to_string();
                guard.vu_level = 0.0;
                guard.last_chunk_at = None;
                true
            } else {
                false
            }
        } else {
            false
        };
        if changed {
            self.mic_sink.stop();
            let _ = self.events_tx.send(());
        }
        changed
    }

    pub fn stop_cam_for_peer(&self, peer_device_id: Option<&str>) -> bool {
        let changed = if let Ok(mut guard) = self.cam_state.lock() {
            let matches = match peer_device_id {
                Some(id) => guard.peer_device_id.as_deref() == Some(id),
                None => true,
            };
            if matches && (guard.active || guard.jpeg_bytes.is_some()) {
                guard.active = false;
                guard.peer_device_id = None;
                guard.peer_device_name = None;
                guard.jpeg_bytes = None;
                guard.fps = 0.0;
                guard.last_frame_at = None;
                guard.mjpeg_cancel.cancel();
                guard.mjpeg_cancel = CancellationToken::new();
                true
            } else {
                false
            }
        } else {
            false
        };
        if changed {
            self.rotate_mjpeg_token();
            let _ = self.events_tx.send(());
        }
        changed
    }

    pub fn stop_all_for_peer(&self, peer_device_id: &str) {
        let peek_tokens: Vec<CancellationToken> = self
            .active_peeks
            .lock()
            .map(|mut g| {
                let ids: Vec<String> = g
                    .iter()
                    .filter(|(_, e)| e.session.peer_device_id == peer_device_id)
                    .map(|(k, _)| k.clone())
                    .collect();
                ids.into_iter()
                    .filter_map(|id| g.remove(&id).map(|e| e.cancel))
                    .collect()
            })
            .unwrap_or_default();
        for tok in &peek_tokens {
            tok.cancel();
        }
        let mic_changed = self.stop_mic_for_peer(Some(peer_device_id));
        let cam_changed = self.stop_cam_for_peer(Some(peer_device_id));
        let audio_stopped = self.stop_audio_listen_sessions(None, Some(peer_device_id));
        if !peek_tokens.is_empty() && !mic_changed && !cam_changed && audio_stopped.is_empty() {
            let _ = self.events_tx.send(());
        }
    }

    fn rotate_mjpeg_token(&self) {
        if let Ok(mut guard) = self.mjpeg_handle.lock() {
            if let Some(handle) = guard.as_mut() {
                handle.token = generate_nonce(24);
            }
        }
    }

    fn resolve_peer_name(&self, peer_device_id: &str) -> String {
        self.peer_name_resolver
            .read()
            .ok()
            .and_then(|g| g.as_ref().and_then(|f| f(peer_device_id)))
            .unwrap_or_else(|| peer_device_id.to_string())
    }

    /// `GET /api/v1/capture/displays`
    pub async fn handle_list_displays(&self) -> Response {
        let allow_screen_peek = self.settings().allow_screen_peek;
        let cap = Arc::clone(&self.screen_capture);
        let displays = tokio::task::spawn_blocking(move || cap.list_displays())
            .await
            .unwrap_or_default();
        (
            StatusCode::OK,
            Json(json!({
                "allowScreenPeek": allow_screen_peek,
                "displays": displays,
            })),
        )
            .into_response()
    }

    /// `GET /api/v1/capture/screenshot?displayId=...&maxWidth=...`
    pub async fn handle_screenshot(&self, Query(query): Query<ScreenshotQuery>) -> Response {
        if !self.settings().allow_screen_peek {
            return json_error(StatusCode::FORBIDDEN, "Screen Peek is disabled on this PC.");
        }
        let display_id = query.display_id;
        let max_width = query
            .max_width
            .unwrap_or(DEFAULT_SCREENSHOT_MAX_WIDTH)
            .clamp(MIN_CAPTURE_MAX_WIDTH, MAX_CAPTURE_MAX_WIDTH);
        let cap = Arc::clone(&self.screen_capture);
        let result =
            tokio::task::spawn_blocking(move || cap.capture_png(display_id.as_deref(), max_width))
                .await;

        let frame = match result {
            Ok(Ok(f)) => f,
            Ok(Err(err)) => return json_error(StatusCode::INTERNAL_SERVER_ERROR, &err.to_string()),
            Err(err) => {
                return json_error(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    &format!("Capture task failed: {err}"),
                )
            }
        };

        Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, frame.mime_type)
            .header(header::CACHE_CONTROL, "no-store")
            .header(header::CONTENT_LENGTH, frame.bytes.len().to_string())
            .header("x-lanbeam-width", frame.width.to_string())
            .header("x-lanbeam-height", frame.height.to_string())
            .body(Body::from(frame.bytes))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
    }

    /// `GET /api/v1/capture/peek?displayId=...&maxWidth=...&fps=...`
    pub async fn handle_screen_peek(
        &self,
        peer_device_id: &str,
        Query(query): Query<PeekQuery>,
    ) -> Response {
        if !self.settings().allow_screen_peek {
            return json_error(StatusCode::FORBIDDEN, "Screen Peek is disabled on this PC.");
        }
        let fps = query
            .fps
            .unwrap_or(DEFAULT_SCREEN_PEEK_FPS)
            .clamp(1, MAX_SCREEN_PEEK_FPS);
        let max_width = query
            .max_width
            .unwrap_or(DEFAULT_PEEK_MAX_WIDTH)
            .clamp(MIN_CAPTURE_MAX_WIDTH, 1280);
        let display_id = query.display_id.unwrap_or_else(|| "primary".to_string());
        let session_id = Uuid::new_v4().to_string();
        let cancel_token = CancellationToken::new();
        let peer_name = self.resolve_peer_name(peer_device_id);
        let now_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()
            .map(|d| i64::try_from(d.as_millis()).unwrap_or(0))
            .unwrap_or(0);

        if let Ok(mut guard) = self.active_peeks.lock() {
            guard.insert(
                session_id.clone(),
                ActivePeekEntry {
                    session: ActivePeekSession {
                        session_id: session_id.clone(),
                        peer_device_id: peer_device_id.to_string(),
                        peer_device_name: peer_name,
                        display_id: display_id.clone(),
                        fps,
                        max_width,
                        started_at_ms: now_ms,
                    },
                    cancel: cancel_token.clone(),
                },
            );
        }
        let _ = self.events_tx.send(());

        let cleanup = Arc::new(PeekCleanupGuard {
            session_id,
            active_peeks: Arc::clone(&self.active_peeks),
            events_tx: self.events_tx.clone(),
        });
        let cap = Arc::clone(&self.screen_capture);
        let interval_dur = Duration::from_millis(1000 / u64::from(fps.max(1)));
        let interval = tokio::time::interval(interval_dur);

        let stream = futures_util::stream::unfold(
            (
                cap,
                display_id,
                max_width,
                interval,
                cancel_token,
                cleanup,
                false,
            ),
            |(cap, display_id, max_width, mut interval, cancel_token, cleanup, stopped)| async move {
                if stopped || cancel_token.is_cancelled() {
                    return None;
                }
                tokio::select! {
                    _ = cancel_token.cancelled() => None,
                    _ = interval.tick() => {
                        let cap_clone = Arc::clone(&cap);
                        let disp_clone = display_id.clone();
                        let res = tokio::task::spawn_blocking(move || {
                            cap_clone.capture_png(Some(disp_clone.as_str()), max_width)
                        }).await;
                        match res {
                            Ok(Ok(frame)) => {
                                let header_str = format!(
                                    "--{PEEK_BOUNDARY}\r\nContent-Type: image/png\r\nContent-Length: {}\r\n\r\n",
                                    frame.bytes.len()
                                );
                                let mut chunk = Vec::with_capacity(header_str.len() + frame.bytes.len() + 2);
                                chunk.extend_from_slice(header_str.as_bytes());
                                chunk.extend_from_slice(&frame.bytes);
                                chunk.extend_from_slice(b"\r\n");
                                Some((
                                    Ok::<Bytes, AppError>(Bytes::from(chunk)),
                                    (cap, display_id, max_width, interval, cancel_token, cleanup, false),
                                ))
                            }
                            _ => None,
                        }
                    }
                }
            },
        );

        Response::builder()
            .status(StatusCode::OK)
            .header(
                header::CONTENT_TYPE,
                format!("multipart/x-mixed-replace; boundary={PEEK_BOUNDARY}"),
            )
            .header(header::CACHE_CONTROL, "no-store")
            .body(Body::from_stream(stream))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
    }

    /// `POST /api/v1/capture/cam/frame`
    pub async fn handle_cam_frame(
        &self,
        peer_device_id: &str,
        headers: HeaderMap,
        body: Bytes,
    ) -> Response {
        if !self.settings().allow_lan_cam {
            return json_error(StatusCode::FORBIDDEN, "LAN Cam is disabled on this PC.");
        }
        if body.len() < 2 || body.len() > MAX_CAM_FRAME_BYTES {
            return json_error(StatusCode::BAD_REQUEST, "Invalid camera frame size.");
        }
        // Validate JPEG SOI magic bytes (0xFF 0xD8).
        if body[0] != 0xFF || body[1] != 0xD8 {
            return json_error(StatusCode::BAD_REQUEST, "Camera frame must be valid JPEG.");
        }

        let width = headers
            .get("x-lanbeam-width")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.parse::<u32>().ok())
            .unwrap_or(640)
            .min(3840);
        let height = headers
            .get("x-lanbeam-height")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.parse::<u32>().ok())
            .unwrap_or(480)
            .min(2160);
        let peer_name = self.resolve_peer_name(peer_device_id);
        let frame_arc = Arc::new(body.to_vec());

        let (seq, should_notify) = if let Ok(mut guard) = self.cam_state.lock() {
            let was_active = guard.active;
            guard.active = true;
            guard.peer_device_id = Some(peer_device_id.to_string());
            guard.peer_device_name = Some(peer_name);
            guard.width = width;
            guard.height = height;
            guard.frame_seq = guard.frame_seq.saturating_add(1);
            guard.jpeg_bytes = Some(Arc::clone(&frame_arc));
            guard.last_frame_at = Some(Instant::now());
            guard.window_frames = guard.window_frames.saturating_add(1);
            let elapsed = guard.window_start.elapsed().as_secs_f32();
            if elapsed >= 1.0 {
                guard.fps = (guard.window_frames as f32) / elapsed;
                guard.window_frames = 0;
                guard.window_start = Instant::now();
            }
            let _ = guard.frame_tx.send(frame_arc);
            let notify = !was_active || guard.last_notify_at.elapsed() >= CAM_NOTIFY_THROTTLE;
            if notify {
                guard.last_notify_at = Instant::now();
            }
            (guard.frame_seq, notify)
        } else {
            return json_error(
                StatusCode::INTERNAL_SERVER_ERROR,
                "Camera state lock poisoned.",
            );
        };

        if should_notify {
            let _ = self.events_tx.send(());
        }
        (StatusCode::OK, Json(json!({ "ok": true, "seq": seq }))).into_response()
    }

    /// `POST /api/v1/capture/mic/chunk?sampleRate=16000`
    pub async fn handle_mic_chunk(
        &self,
        peer_device_id: &str,
        Query(query): Query<MicChunkQuery>,
        body: Bytes,
    ) -> Response {
        if !self.settings().allow_lan_mic {
            return json_error(StatusCode::FORBIDDEN, "LAN Mic is disabled on this PC.");
        }
        let sample_rate = query.sample_rate.unwrap_or(16_000);
        if !UdpMicPacket::is_valid_sample_rate(sample_rate) {
            return json_error(StatusCode::BAD_REQUEST, "Unsupported mic sample rate.");
        }
        if body.len() < 2 || body.len() > MAX_MIC_HTTP_CHUNK_BYTES || body.len() % 2 != 0 {
            return json_error(StatusCode::BAD_REQUEST, "Invalid PCM16 chunk size.");
        }
        self.ingest_mic_pcm(peer_device_id, sample_rate, &body, "https");
        (StatusCode::OK, Json(json!({ "ok": true }))).into_response()
    }

    /// `GET /api/v1/audio/listen` — streams framed `LBA1` 48 kHz stereo PCM16LE
    /// captured from Windows WASAPI Loopback over pinned TLS 1.3.
    pub async fn handle_audio_listen(&self, peer_device_id: &str) -> Response {
        if !self.settings().allow_pc_audio_listen {
            return json_error(
                StatusCode::FORBIDDEN,
                "Private Listening is disabled on this PC.",
            );
        }

        let session_id = Uuid::new_v4().to_string();
        let cancel_token = CancellationToken::new();
        let peer_name = self.resolve_peer_name(peer_device_id);
        let now_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()
            .map(|d| i64::try_from(d.as_millis()).unwrap_or(0))
            .unwrap_or(0);

        let (rx, need_start_flag) = {
            let Ok(mut guard) = self.audio_listen.lock() else {
                return json_error(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    "Audio listen state lock poisoned.",
                );
            };
            guard.sessions.insert(
                session_id.clone(),
                ActiveAudioListenEntry {
                    session: ActiveAudioListenSession {
                        session_id: session_id.clone(),
                        peer_device_id: peer_device_id.to_string(),
                        peer_device_name: peer_name,
                        sample_rate: AUDIO_LISTEN_SAMPLE_RATE_HZ,
                        channels: AUDIO_LISTEN_CHANNELS,
                        started_at_ms: now_ms,
                    },
                    cancel: cancel_token.clone(),
                },
            );
            let rx = guard.frame_tx.subscribe();
            let flag = if guard.stop_flag.is_none() {
                let stop_flag = Arc::new(AtomicBool::new(false));
                guard.stop_flag = Some(Arc::clone(&stop_flag));
                Some((stop_flag, guard.frame_tx.clone(), Arc::clone(&guard.seq)))
            } else {
                None
            };
            (rx, flag)
        };

        if let Some((stop_flag, frame_tx, seq_counter)) = need_start_flag {
            let audio_listen_ref = Arc::clone(&self.audio_listen);
            let events_tx = self.events_tx.clone();
            let exit_guard = LoopbackThreadExitGuard {
                stop_flag: Arc::clone(&stop_flag),
                audio_listen: Arc::clone(&self.audio_listen),
                events_tx: self.events_tx.clone(),
            };
            let on_chunk: Arc<dyn Fn(LoopbackAudioChunk) + Send + Sync> = Arc::new(move |chunk| {
                let _keep_exit_guard = &exit_guard;
                let seq = seq_counter.fetch_add(1, Ordering::Relaxed).wrapping_add(1);
                let seq = if seq == 0 {
                    seq_counter.fetch_add(1, Ordering::Relaxed).wrapping_add(1)
                } else {
                    seq
                };
                let flags = if chunk.is_silent {
                    AUDIO_FRAME_FLAG_SILENT
                } else {
                    0
                };
                let level = if chunk.is_silent {
                    0.0
                } else {
                    compute_stereo_pcm16_rms(&chunk.pcm_le)
                };
                let Some(encoded) = encode_audio_frame(seq, flags, &chunk.pcm_le) else {
                    return;
                };
                let _ = frame_tx.send(Arc::new(encoded));
                let should_notify = if let Ok(mut g) = audio_listen_ref.lock() {
                    g.vu_level = level;
                    if g.last_notify_at.elapsed() >= MIC_NOTIFY_THROTTLE {
                        g.last_notify_at = Instant::now();
                        true
                    } else {
                        false
                    }
                } else {
                    false
                };
                if should_notify {
                    let _ = events_tx.send(());
                }
            });

            if let Err(err) = self
                .audio_loopback
                .start_stream(on_chunk, Arc::clone(&stop_flag))
            {
                let _ = self.stop_audio_listen_sessions(Some(&session_id), None);
                return json_error(StatusCode::INTERNAL_SERVER_ERROR, &err.to_string());
            }
        }

        let _ = self.events_tx.send(());

        let cleanup = Arc::new(AudioListenCleanupGuard {
            session_id: session_id.clone(),
            audio_listen: Arc::clone(&self.audio_listen),
            events_tx: self.events_tx.clone(),
        });

        let stream = futures_util::stream::unfold(
            (rx, cancel_token, cleanup),
            |(mut rx, cancel_token, cleanup)| async move {
                loop {
                    tokio::select! {
                        _ = cancel_token.cancelled() => return None,
                        msg = rx.recv() => {
                            match msg {
                                Ok(frame) => {
                                    return Some((
                                        Ok::<Bytes, AppError>(Bytes::from(frame.as_slice().to_vec())),
                                        (rx, cancel_token, cleanup),
                                    ));
                                }
                                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                                Err(broadcast::error::RecvError::Closed) => return None,
                            }
                        }
                    }
                }
            },
        );

        Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, "application/octet-stream")
            .header(header::CACHE_CONTROL, "no-store")
            .header(
                "x-lanbeam-sample-rate",
                AUDIO_LISTEN_SAMPLE_RATE_HZ.to_string(),
            )
            .header("x-lanbeam-channels", AUDIO_LISTEN_CHANNELS.to_string())
            .header("x-lanbeam-bits", AUDIO_LISTEN_BITS_PER_SAMPLE.to_string())
            .header("x-lanbeam-session-id", session_id)
            .body(Body::from_stream(stream))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
    }
}

struct LoopbackThreadExitGuard {
    stop_flag: Arc<AtomicBool>,
    audio_listen: Arc<StdMutex<AudioListenState>>,
    events_tx: broadcast::Sender<()>,
}

impl Drop for LoopbackThreadExitGuard {
    fn drop(&mut self) {
        if self.stop_flag.load(Ordering::Relaxed) {
            return;
        }
        let mut tokens = Vec::new();
        let had_sessions = if let Ok(mut guard) = self.audio_listen.lock() {
            let had = !guard.sessions.is_empty();
            for (_, entry) in guard.sessions.drain() {
                tokens.push(entry.cancel);
            }
            guard.vu_level = 0.0;
            guard.stop_flag = None;
            had
        } else {
            false
        };
        for tok in tokens {
            tok.cancel();
        }
        if had_sessions {
            let _ = self.events_tx.send(());
        }
    }
}

struct AudioListenCleanupGuard {
    session_id: String,
    audio_listen: Arc<StdMutex<AudioListenState>>,
    events_tx: broadcast::Sender<()>,
}

impl Drop for AudioListenCleanupGuard {
    fn drop(&mut self) {
        let mut stop_flag_to_set: Option<Arc<AtomicBool>> = None;
        let removed = if let Ok(mut guard) = self.audio_listen.lock() {
            let had = guard.sessions.remove(&self.session_id).is_some();
            if guard.sessions.is_empty() {
                guard.vu_level = 0.0;
                stop_flag_to_set = guard.stop_flag.take();
            }
            had
        } else {
            false
        };
        if let Some(flag) = stop_flag_to_set {
            flag.store(true, Ordering::Relaxed);
        }
        if removed {
            let _ = self.events_tx.send(());
        }
    }
}

struct PeekCleanupGuard {
    session_id: String,
    active_peeks: Arc<StdMutex<HashMap<String, ActivePeekEntry>>>,
    events_tx: broadcast::Sender<()>,
}

impl Drop for PeekCleanupGuard {
    fn drop(&mut self) {
        let removed = self
            .active_peeks
            .lock()
            .ok()
            .and_then(|mut g| g.remove(&self.session_id))
            .is_some();
        if removed {
            let _ = self.events_tx.send(());
        }
    }
}

async fn handle_local_mjpeg(
    State(state): State<LocalMjpegState>,
    AxumPath(token_file): AxumPath<String>,
) -> Response {
    let Some(token) = token_file.strip_suffix(".mjpeg") else {
        return StatusCode::NOT_FOUND.into_response();
    };
    let valid_token = state
        .mjpeg_handle
        .lock()
        .ok()
        .and_then(|g| g.as_ref().map(|h| constant_time_eq(token, &h.token)))
        .unwrap_or(false);
    if !valid_token {
        return StatusCode::NOT_FOUND.into_response();
    }

    let (active, initial_frame, rx, cancel) = {
        let Ok(guard) = state.cam_state.lock() else {
            return StatusCode::INTERNAL_SERVER_ERROR.into_response();
        };
        (
            guard.active,
            guard.jpeg_bytes.clone(),
            guard.frame_tx.subscribe(),
            guard.mjpeg_cancel.clone(),
        )
    };
    if !active {
        return StatusCode::NOT_FOUND.into_response();
    }

    let stream = futures_util::stream::unfold(
        (initial_frame, rx, cancel),
        |(mut pending, mut rx, cancel)| async move {
            if cancel.is_cancelled() {
                return None;
            }
            let frame = if let Some(first) = pending.take() {
                first
            } else {
                loop {
                    tokio::select! {
                        _ = cancel.cancelled() => return None,
                        msg = rx.recv() => {
                            match msg {
                                Ok(f) => break f,
                                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                                Err(broadcast::error::RecvError::Closed) => return None,
                            }
                        }
                    }
                }
            };
            let header_str = format!(
                "--{MJPEG_BOUNDARY}\r\nContent-Type: image/jpeg\r\nContent-Length: {}\r\n\r\n",
                frame.len()
            );
            let mut chunk = Vec::with_capacity(header_str.len() + frame.len() + 2);
            chunk.extend_from_slice(header_str.as_bytes());
            chunk.extend_from_slice(&frame);
            chunk.extend_from_slice(b"\r\n");
            Some((
                Ok::<Bytes, AppError>(Bytes::from(chunk)),
                (None, rx, cancel),
            ))
        },
    );

    Response::builder()
        .status(StatusCode::OK)
        .header(
            header::CONTENT_TYPE,
            format!("multipart/x-mixed-replace; boundary={MJPEG_BOUNDARY}"),
        )
        .header(header::CACHE_CONTROL, "no-store")
        .body(Body::from_stream(stream))
        .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
}

fn json_error(status: StatusCode, message: &str) -> Response {
    (status, Json(json!({ "error": message }))).into_response()
}
