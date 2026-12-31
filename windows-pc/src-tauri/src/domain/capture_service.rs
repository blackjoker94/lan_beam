use std::net::SocketAddr;
use std::sync::{Arc, RwLock as StdRwLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{json, Map};
use tokio::sync::{watch, RwLock};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::AppResult;
use crate::core::network::capture_routes::CaptureBridge;
use crate::core::network::https_wss_server::HttpsWssServer;
use crate::core::network::udp_mic_listener::{IncomingUdpMicChunk, UdpMicListener};
use crate::core::platform::audio_loopback_win::{
    PcAudioLoopbackService, SyntheticAudioLoopbackService,
};
use crate::core::platform::audio_render_win::LanMicAudioSink;
use crate::core::platform::screen_capture_win::{DisplayInfo, ScreenCaptureService};
use crate::core::protocol::constants::{
    EVENT_CAPTURE_AUDIO_STOP, EVENT_CAPTURE_CAM_STOP, EVENT_CAPTURE_MIC_READY,
    EVENT_CAPTURE_MIC_REQ, EVENT_CAPTURE_MIC_STOP, EVENT_CAPTURE_STATE, MIC_CHANNELS,
    MIC_SAMPLE_RATE_HZ,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::hmac_verifier::generate_nonce;
use crate::domain::entities::{CaptureSettings, CaptureSnapshot, LatestCamFrameView};

const IDLE_SWEEP_INTERVAL: Duration = Duration::from_secs(2);

/// Narrow hub context required by `CaptureService`.
pub trait CapturePeerContext: Send + Sync {
    fn online_peer_ids(&self) -> Vec<String>;
    fn lookup_peer_auth_token(&self, device_id: &str) -> Option<String>;
    fn resolve_peer_name(&self, device_id: &str) -> Option<String>;
    fn load_capture_settings(&self) -> CaptureSettings;
    fn save_capture_settings(&self, settings: CaptureSettings) -> AppResult<()>;
}

/// Domain service orchestrating Phase 10 (`v2.0`) Screen Peek, Screenshot Grab,
/// authenticated UDP/HTTPS LAN Mic, and LAN Cam ingest + localhost MJPEG output.
pub struct CaptureService {
    bridge: Arc<CaptureBridge>,
    udp_mic: Arc<UdpMicListener>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn CapturePeerContext>,
    displays: StdRwLock<Vec<DisplayInfo>>,
    snapshot_tx: watch::Sender<CaptureSnapshot>,
    snapshot_rx: watch::Receiver<CaptureSnapshot>,
}

impl CaptureService {
    pub fn new(
        screen_capture: Arc<dyn ScreenCaptureService>,
        mic_sink: Arc<dyn LanMicAudioSink>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn CapturePeerContext>,
    ) -> Self {
        Self::with_audio_loopback(
            screen_capture,
            mic_sink,
            Arc::new(SyntheticAudioLoopbackService::new()),
            server,
            peer_ctx,
        )
    }

    pub fn with_audio_loopback(
        screen_capture: Arc<dyn ScreenCaptureService>,
        mic_sink: Arc<dyn LanMicAudioSink>,
        audio_loopback: Arc<dyn PcAudioLoopbackService>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn CapturePeerContext>,
    ) -> Self {
        let bridge = Arc::new(CaptureBridge::with_audio_loopback(
            screen_capture,
            mic_sink,
            audio_loopback,
        ));
        let resolver_ctx = Arc::clone(&peer_ctx);
        bridge.set_peer_name_resolver(Arc::new(move |id| resolver_ctx.resolve_peer_name(id)));

        let initial_settings = peer_ctx.load_capture_settings();
        bridge.apply_settings(initial_settings);

        let initial = CaptureSnapshot {
            settings: initial_settings,
            ..CaptureSnapshot::default()
        };
        let (snapshot_tx, snapshot_rx) = watch::channel(initial);

        Self {
            bridge,
            udp_mic: Arc::new(UdpMicListener::new()),
            server,
            peer_ctx,
            displays: StdRwLock::new(Vec::new()),
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn bridge(&self) -> Arc<CaptureBridge> {
        Arc::clone(&self.bridge)
    }

    pub fn subscribe(&self) -> watch::Receiver<CaptureSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> CaptureSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    pub async fn start(&self, udp_bind: SocketAddr, cancel_token: CancellationToken) {
        let settings = self.peer_ctx.load_capture_settings();
        self.bridge.apply_settings(settings);

        let online_ctx = Arc::clone(&self.peer_ctx);
        let is_online: Arc<dyn Fn(&str) -> bool + Send + Sync> = Arc::new(move |peer_id: &str| {
            online_ctx.online_peer_ids().iter().any(|p| p == peer_id)
        });
        let bridge_for_udp = Arc::clone(&self.bridge);
        let on_chunk: Arc<dyn Fn(IncomingUdpMicChunk) + Send + Sync> =
            Arc::new(move |chunk| bridge_for_udp.ingest_udp_mic_chunk(chunk));
        let _ = self
            .udp_mic
            .start(udp_bind, is_online, on_chunk, cancel_token.clone())
            .await;

        let _ = self
            .bridge
            .start_local_mjpeg_server(cancel_token.clone())
            .await;

        let _ = self.refresh_displays().await;

        let mut bridge_rx = self.bridge.subscribe_changes();
        let bridge = Arc::clone(&self.bridge);
        let udp_mic = Arc::clone(&self.udp_mic);
        let displays = self.displays.read().map(|g| g.clone()).unwrap_or_default();
        let tx = self.snapshot_tx.clone();
        let cancel_ev = cancel_token.clone();

        tokio::spawn(async move {
            let _ = tx.send(CaptureSnapshot {
                settings: bridge.settings(),
                displays,
                active_peeks: bridge.active_peeks_snapshot(),
                mic: bridge.mic_status_snapshot(udp_mic.bound_port()),
                cam: bridge.cam_status_snapshot(),
                audio_listen: bridge.audio_listen_status_snapshot(),
            });
            loop {
                tokio::select! {
                    _ = cancel_ev.cancelled() => break,
                    res = bridge_rx.recv() => {
                        if matches!(res, Err(tokio::sync::broadcast::error::RecvError::Closed)) {
                            break;
                        }
                        let cur_displays = tx.borrow().displays.clone();
                        let _ = tx.send(CaptureSnapshot {
                            settings: bridge.settings(),
                            displays: cur_displays,
                            active_peeks: bridge.active_peeks_snapshot(),
                            mic: bridge.mic_status_snapshot(udp_mic.bound_port()),
                            cam: bridge.cam_status_snapshot(),
                            audio_listen: bridge.audio_listen_status_snapshot(),
                        });
                    }
                }
            }
        });

        let bridge_sweep = Arc::clone(&self.bridge);
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(IDLE_SWEEP_INTERVAL);
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    _ = interval.tick() => {
                        let _ = bridge_sweep.expire_idle_streams();
                    }
                }
            }
        });
    }

    pub async fn refresh_displays(&self) -> AppResult<CaptureSnapshot> {
        let cap = self.bridge.screen_capture();
        let list = tokio::task::spawn_blocking(move || cap.list_displays())
            .await
            .unwrap_or_default();
        if let Ok(mut guard) = self.displays.write() {
            *guard = list;
        }
        Ok(self.publish_snapshot())
    }

    pub async fn update_settings(&self, settings: CaptureSettings) -> AppResult<CaptureSnapshot> {
        self.peer_ctx.save_capture_settings(settings)?;
        let prev_mic_peer = self.bridge.active_mic_peer_id();
        let prev_cam_peer = self.bridge.active_cam_peer_id();
        let stopped_audio = if !settings.allow_pc_audio_listen {
            self.bridge.stop_audio_listen_sessions(None, None)
        } else {
            Vec::new()
        };
        self.bridge.apply_settings(settings);

        if !settings.allow_lan_mic {
            if let Some(peer_id) = prev_mic_peer {
                self.udp_mic.revoke_peer_session(&peer_id);
                self.send_simple_event(&peer_id, EVENT_CAPTURE_MIC_STOP)
                    .await;
            }
        }
        if !settings.allow_lan_cam {
            if let Some(peer_id) = prev_cam_peer {
                self.send_simple_event(&peer_id, EVENT_CAPTURE_CAM_STOP)
                    .await;
            }
        }
        for (sess_id, peer_id) in stopped_audio {
            self.send_audio_stop_event(&peer_id, &sess_id).await;
        }

        self.broadcast_capture_state(settings).await;
        Ok(self.publish_snapshot())
    }

    pub async fn stop_pc_audio_listen(&self, session_id: Option<&str>) -> CaptureSnapshot {
        let stopped = self.bridge.stop_audio_listen_sessions(session_id, None);
        for (sess_id, peer_id) in stopped {
            self.send_audio_stop_event(&peer_id, &sess_id).await;
        }
        self.publish_snapshot()
    }

    pub fn stop_peek_session(&self, session_id: &str) -> CaptureSnapshot {
        self.bridge.stop_peek_session(session_id);
        self.publish_snapshot()
    }

    pub async fn stop_lan_mic(&self) -> CaptureSnapshot {
        if let Some(peer_id) = self.bridge.active_mic_peer_id() {
            self.udp_mic.revoke_peer_session(&peer_id);
            self.send_simple_event(&peer_id, EVENT_CAPTURE_MIC_STOP)
                .await;
        }
        self.bridge.stop_mic_for_peer(None);
        self.publish_snapshot()
    }

    pub async fn stop_lan_cam(&self) -> CaptureSnapshot {
        if let Some(peer_id) = self.bridge.active_cam_peer_id() {
            self.send_simple_event(&peer_id, EVENT_CAPTURE_CAM_STOP)
                .await;
        }
        self.bridge.stop_cam_for_peer(None);
        self.publish_snapshot()
    }

    pub fn get_latest_cam_frame(&self) -> Option<LatestCamFrameView> {
        self.bridge.get_latest_cam_frame_base64()
    }

    pub fn on_peer_revoked(&self, peer_device_id: &str) {
        self.udp_mic.revoke_peer_session(peer_device_id);
        self.bridge.stop_all_for_peer(peer_device_id);
        self.publish_snapshot();
    }

    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        match envelope.event_type.as_str() {
            EVENT_CAPTURE_MIC_REQ => {
                let settings = self.bridge.settings();
                let auth_token = self.peer_ctx.lookup_peer_auth_token(&peer_device_id);
                let udp_port = self.udp_mic.bound_port();
                let mut payload = Map::new();
                if settings.allow_lan_mic {
                    if let (Some(token), Some(port)) = (auth_token, udp_port) {
                        let session_id = generate_nonce(16);
                        self.udp_mic.register_peer_session(
                            peer_device_id.clone(),
                            session_id.clone(),
                            token,
                        );
                        payload.insert("enabled".to_string(), json!(true));
                        payload.insert("udpPort".to_string(), json!(port));
                        payload.insert("sessionId".to_string(), json!(session_id));
                        payload.insert("sampleRate".to_string(), json!(MIC_SAMPLE_RATE_HZ));
                        payload.insert("channels".to_string(), json!(MIC_CHANNELS));
                    } else {
                        payload.insert("enabled".to_string(), json!(false));
                    }
                } else {
                    payload.insert("enabled".to_string(), json!(false));
                }
                if let Some(server) = self.server.read().await.clone() {
                    let reply = WireEnvelope::new(
                        Uuid::new_v4().to_string(),
                        EVENT_CAPTURE_MIC_READY,
                        now_ms(),
                        payload,
                    );
                    let _ = server.send_to_client(&peer_device_id, &reply).await;
                }
            }
            EVENT_CAPTURE_MIC_STOP => {
                self.udp_mic.revoke_peer_session(&peer_device_id);
                self.bridge.stop_mic_for_peer(Some(&peer_device_id));
                self.publish_snapshot();
            }
            EVENT_CAPTURE_CAM_STOP => {
                self.bridge.stop_cam_for_peer(Some(&peer_device_id));
                self.publish_snapshot();
            }
            _ => {}
        }
    }

    async fn send_simple_event(&self, peer_device_id: &str, event_type: &str) {
        if let Some(server) = self.server.read().await.clone() {
            let env =
                WireEnvelope::new(Uuid::new_v4().to_string(), event_type, now_ms(), Map::new());
            let _ = server.send_to_client(peer_device_id, &env).await;
        }
    }

    async fn send_audio_stop_event(&self, peer_device_id: &str, session_id: &str) {
        if let Some(server) = self.server.read().await.clone() {
            let mut payload = Map::new();
            payload.insert("sessionId".to_string(), json!(session_id));
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_CAPTURE_AUDIO_STOP,
                now_ms(),
                payload,
            );
            let _ = server.send_to_client(peer_device_id, &env).await;
        }
    }

    async fn broadcast_capture_state(&self, settings: CaptureSettings) {
        if let Some(server) = self.server.read().await.clone() {
            let mut payload = Map::new();
            payload.insert(
                "allowScreenPeek".to_string(),
                json!(settings.allow_screen_peek),
            );
            payload.insert("allowLanMic".to_string(), json!(settings.allow_lan_mic));
            payload.insert("allowLanCam".to_string(), json!(settings.allow_lan_cam));
            payload.insert(
                "allowPcAudioListen".to_string(),
                json!(settings.allow_pc_audio_listen),
            );
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_CAPTURE_STATE,
                now_ms(),
                payload,
            );
            let _ = server.broadcast_to_connected_clients(&env).await;
        }
    }

    fn publish_snapshot(&self) -> CaptureSnapshot {
        let displays = self.displays.read().map(|g| g.clone()).unwrap_or_default();
        let snap = CaptureSnapshot {
            settings: self.bridge.settings(),
            displays,
            active_peeks: self.bridge.active_peeks_snapshot(),
            mic: self.bridge.mic_status_snapshot(self.udp_mic.bound_port()),
            cam: self.bridge.cam_status_snapshot(),
            audio_listen: self.bridge.audio_listen_status_snapshot(),
        };
        let _ = self.snapshot_tx.send(snap.clone());
        snap
    }
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .ok()
        .map(|d| i64::try_from(d.as_millis()).unwrap_or(0))
        .unwrap_or(0)
}
