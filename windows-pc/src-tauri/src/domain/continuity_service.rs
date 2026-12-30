use std::sync::{Arc, Mutex as StdMutex};

use serde_json::{json, Map, Value};
use tokio::sync::{watch, RwLock};
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::platform::media_control_win::MediaControlService;
use crate::core::protocol::constants::{
    DEFAULT_LOCATOR_RING_DURATION_SEC, EVENT_CALL_STATE, EVENT_LOCATOR_RING, EVENT_LOCATOR_STATE,
    EVENT_NOTIFICATION_MIRROR, MAX_LOCATOR_RING_DURATION_SEC, MAX_MIRRORED_NOTIFICATION_LENGTH,
    MAX_MIRRORED_OTP_HISTORY,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::otp_extractor::{extract_otp, format_code, is_valid_raw_code};
use crate::domain::clipboard_service::ClipboardService;
use crate::domain::entities::{
    ContinuitySettings, ContinuitySnapshot, ContinuityStatus, MirroredNotification, PhoneCallState,
};

const MAX_APP_NAME_CHARS: usize = 128;
const MAX_TITLE_CHARS: usize = 256;

/// Narrow peer-context boundary decoupling [`ContinuityService`] from `HubService`.
pub trait ContinuityPeerContext: Send + Sync {
    fn online_peer_ids(&self) -> Vec<String>;
    fn active_target_peer_id(&self) -> Option<String>;
    fn resolve_peer_name(&self, device_id: &str) -> Option<String>;
    fn load_continuity_settings(&self) -> ContinuitySettings;
    fn save_continuity_settings(&self, settings: ContinuitySettings) -> AppResult<()>;
}

/// Narrow clipboard boundary so auto-copied OTPs pass through `ClipboardLoopGuard`
/// and never echo back to the phone when Clipboard Auto-Sync is enabled.
pub trait OtpClipboardWriter: Send + Sync {
    fn write_otp(&self, raw_code: &str) -> AppResult<()>;
}

impl OtpClipboardWriter for ClipboardService {
    fn write_otp(&self, raw_code: &str) -> AppResult<()> {
        self.write_local_clipboard(raw_code)
    }
}

#[derive(Default)]
struct ContinuityInternalState {
    settings: ContinuitySettings,
    status: ContinuityStatus,
    notifications: Vec<MirroredNotification>,
    active_call_peer_id: Option<String>,
    paused_by_call_peer_id: Option<String>,
}

/// Phase 7 domain service orchestrating call auto-pause/auto-resume,
/// memory-only notification & OTP mirroring, OTP auto-copy, and Find My Phone.
pub struct ContinuityService {
    media: Arc<dyn MediaControlService>,
    clipboard: Arc<dyn OtpClipboardWriter>,
    clock: Arc<dyn Clock>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn ContinuityPeerContext>,
    state: Arc<StdMutex<ContinuityInternalState>>,
    snapshot_tx: watch::Sender<ContinuitySnapshot>,
    snapshot_rx: watch::Receiver<ContinuitySnapshot>,
}

impl ContinuityService {
    pub fn new(
        media: Arc<dyn MediaControlService>,
        clipboard: Arc<dyn OtpClipboardWriter>,
        clock: Arc<dyn Clock>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn ContinuityPeerContext>,
    ) -> Self {
        let initial_settings = peer_ctx.load_continuity_settings();
        let initial_snapshot = ContinuitySnapshot {
            settings: initial_settings,
            status: ContinuityStatus::default(),
            notifications: Vec::new(),
        };
        let (snapshot_tx, snapshot_rx) = watch::channel(initial_snapshot);
        Self {
            media,
            clipboard,
            clock,
            server,
            peer_ctx,
            state: Arc::new(StdMutex::new(ContinuityInternalState {
                settings: initial_settings,
                ..ContinuityInternalState::default()
            })),
            snapshot_tx,
            snapshot_rx,
        }
    }

    /// Re-loads persisted continuity preferences from the DPAPI vault after startup.
    pub fn sync_settings_from_context(&self) {
        let loaded = self.peer_ctx.load_continuity_settings();
        let snap = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            guard.settings = loaded;
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snap);
    }

    pub fn subscribe(&self) -> watch::Receiver<ContinuitySnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> ContinuitySnapshot {
        self.snapshot_rx.borrow().clone()
    }

    /// Persists and broadcasts updated Smart Continuity preferences.
    pub fn update_settings(&self, settings: ContinuitySettings) -> AppResult<ContinuitySnapshot> {
        self.peer_ctx.save_continuity_settings(settings)?;
        let snap = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Continuity state lock poisoned.".to_string()))?;
            guard.settings = settings;
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    /// Rings the connected phone to locate it (`duration_sec` clamped to `1..=60`).
    pub async fn ring_phone(
        &self,
        peer_device_id: Option<&str>,
        duration_sec: Option<u32>,
    ) -> AppResult<ContinuitySnapshot> {
        let target_id = self
            .resolve_online_target(peer_device_id)
            .ok_or_else(|| AppError::Network("Connect your phone to ring it.".to_string()))?;

        let server = self
            .server
            .read()
            .await
            .clone()
            .ok_or_else(|| AppError::Network("LanBeam server is not running.".to_string()))?;

        let clamped = duration_sec
            .unwrap_or(DEFAULT_LOCATOR_RING_DURATION_SEC)
            .clamp(1, MAX_LOCATOR_RING_DURATION_SEC);

        let mut payload = Map::new();
        payload.insert("action".to_string(), json!("start"));
        payload.insert("durationSec".to_string(), json!(clamped));
        let envelope = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_LOCATOR_RING,
            self.clock.now_ms(),
            payload,
        );

        if !server.send_to_client(&target_id, &envelope).await {
            return Err(AppError::Network(
                "Selected phone is not currently connected.".to_string(),
            ));
        }

        let snap = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Continuity state lock poisoned.".to_string()))?;
            guard.status.is_phone_ringing = true;
            guard.status.ringing_peer_device_id = Some(target_id);
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    /// Stops an active Find My Phone ring on the target (or currently ringing) phone.
    pub async fn stop_phone_ring(
        &self,
        peer_device_id: Option<&str>,
    ) -> AppResult<ContinuitySnapshot> {
        let target_id = self.resolve_stop_target(peer_device_id);
        if let (Some(target), Some(server)) = (target_id, self.server.read().await.clone()) {
            let mut payload = Map::new();
            payload.insert("action".to_string(), json!("stop"));
            let envelope = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_LOCATOR_RING,
                self.clock.now_ms(),
                payload,
            );
            let _ = server.send_to_client(&target, &envelope).await;
        }

        let snap = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Continuity state lock poisoned.".to_string()))?;
            guard.status.is_phone_ringing = false;
            guard.status.ringing_peer_device_id = None;
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    /// Validates and copies a raw 4..=8 digit OTP code to the local clipboard.
    pub fn copy_otp_to_clipboard(&self, raw_code: &str) -> AppResult<()> {
        let trimmed = raw_code.trim();
        if !is_valid_raw_code(trimmed) {
            return Err(AppError::Validation(
                "OTP code must be 4 to 8 ASCII digits.".to_string(),
            ));
        }
        self.clipboard.write_otp(trimmed)
    }

    /// Clears memory-only mirrored notification history and latest OTP badge.
    pub fn clear_notifications(&self) -> AppResult<ContinuitySnapshot> {
        let snap = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Continuity state lock poisoned.".to_string()))?;
            guard.notifications.clear();
            guard.status.latest_otp = None;
            guard.status.latest_otp_formatted = None;
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    /// Clears call/locator state tied to a revoked or unpaired peer.
    pub fn on_peer_revoked(&self, device_id: &str) {
        let snap_opt = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            let mut changed = false;
            if guard.active_call_peer_id.as_deref() == Some(device_id) {
                guard.active_call_peer_id = None;
                guard.status.active_call_state = PhoneCallState::Idle;
                guard.status.active_call_peer_name = None;
                changed = true;
            }
            if guard.paused_by_call_peer_id.as_deref() == Some(device_id) {
                guard.paused_by_call_peer_id = None;
                guard.status.paused_by_call = false;
                changed = true;
            }
            if guard.status.ringing_peer_device_id.as_deref() == Some(device_id) {
                guard.status.ringing_peer_device_id = None;
                guard.status.is_phone_ringing = false;
                changed = true;
            }
            changed.then(|| build_snapshot(&guard))
        };
        if let Some(snap) = snap_opt {
            let _ = self.snapshot_tx.send(snap);
        }
    }

    /// Routes incoming `continuity.*` WSS envelopes from an authenticated peer.
    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        match envelope.event_type.as_str() {
            EVENT_CALL_STATE => {
                self.handle_call_state(peer_device_id, &envelope.payload)
                    .await;
            }
            EVENT_NOTIFICATION_MIRROR => {
                self.handle_notification_mirror(peer_device_id, &envelope);
            }
            EVENT_LOCATOR_STATE => {
                self.handle_locator_state(peer_device_id, &envelope.payload);
            }
            _ => {}
        }
    }

    async fn handle_call_state(&self, peer_device_id: String, payload: &Map<String, Value>) {
        let Some(raw_state) = payload.get("state").and_then(Value::as_str) else {
            return;
        };
        let Some(call_state) = PhoneCallState::try_parse(raw_state) else {
            return;
        };

        let peer_name = payload
            .get("deviceName")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| self.peer_ctx.resolve_peer_name(&peer_device_id))
            .unwrap_or_else(|| peer_device_id.clone());

        let (should_toggle_media, snap) = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            let mut toggle = false;
            match call_state {
                PhoneCallState::Ringing | PhoneCallState::Offhook => {
                    guard.active_call_peer_id = Some(peer_device_id.clone());
                    guard.status.active_call_state = call_state;
                    guard.status.active_call_peer_name = Some(peer_name);
                    if guard.settings.auto_pause_on_call && guard.paused_by_call_peer_id.is_none() {
                        guard.paused_by_call_peer_id = Some(peer_device_id);
                        guard.status.paused_by_call = true;
                        toggle = true;
                    }
                }
                PhoneCallState::Idle => {
                    let was_paused_by_peer =
                        guard.paused_by_call_peer_id.as_deref() == Some(peer_device_id.as_str());
                    if was_paused_by_peer {
                        guard.paused_by_call_peer_id = None;
                        toggle = guard.settings.auto_resume_after_call;
                    }
                    if guard.active_call_peer_id.as_deref() == Some(peer_device_id.as_str())
                        || was_paused_by_peer
                    {
                        guard.active_call_peer_id = None;
                        guard.status.active_call_state = PhoneCallState::Idle;
                        guard.status.active_call_peer_name = None;
                        guard.status.paused_by_call = false;
                    }
                }
            }
            (toggle, build_snapshot(&guard))
        };

        if should_toggle_media {
            let media = Arc::clone(&self.media);
            let _ = tokio::task::spawn_blocking(move || {
                let _ = media.execute_command("play_pause", None);
            })
            .await;
        }
        let _ = self.snapshot_tx.send(snap);
    }

    fn handle_notification_mirror(&self, peer_device_id: String, envelope: &WireEnvelope) {
        let payload = &envelope.payload;
        let app_name = payload
            .get("appName")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| truncate_chars(s, MAX_APP_NAME_CHARS))
            .unwrap_or_else(|| "Phone".to_string());
        let title = payload
            .get("title")
            .and_then(Value::as_str)
            .map(str::trim)
            .map(|s| truncate_chars(s, MAX_TITLE_CHARS))
            .unwrap_or_default();
        let body = payload
            .get("body")
            .and_then(Value::as_str)
            .map(str::trim)
            .map(|s| truncate_chars(s, MAX_MIRRORED_NOTIFICATION_LENGTH))
            .unwrap_or_default();

        if title.is_empty() && body.is_empty() {
            return;
        }

        let peer_name = payload
            .get("deviceName")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| self.peer_ctx.resolve_peer_name(&peer_device_id))
            .unwrap_or_else(|| peer_device_id.clone());

        let (otp_code, formatted_otp) = resolve_otp(payload, &title, &body);

        let id = if envelope.id.trim().is_empty() {
            Uuid::new_v4().to_string()
        } else {
            envelope.id.trim().to_string()
        };

        let notification = MirroredNotification {
            id,
            app_name,
            title,
            body,
            otp_code: otp_code.clone(),
            formatted_otp: formatted_otp.clone(),
            peer_device_id,
            peer_device_name: peer_name,
            received_at_ms: self.clock.now_ms(),
        };

        let (auto_copy_code, snap) = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            guard.notifications.insert(0, notification);
            guard.notifications.truncate(MAX_MIRRORED_OTP_HISTORY);
            if otp_code.is_some() {
                guard.status.latest_otp = otp_code.clone();
                guard.status.latest_otp_formatted = formatted_otp;
            }
            let copy = if guard.settings.auto_copy_otp {
                otp_code
            } else {
                None
            };
            (copy, build_snapshot(&guard))
        };

        let _ = self.snapshot_tx.send(snap);
        if let Some(raw) = auto_copy_code {
            let _ = self.clipboard.write_otp(&raw);
        }
    }

    fn handle_locator_state(&self, peer_device_id: String, payload: &Map<String, Value>) {
        let ringing = payload
            .get("ringing")
            .and_then(Value::as_bool)
            .unwrap_or(false);

        let snap = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            guard.status.is_phone_ringing = ringing;
            guard.status.ringing_peer_device_id = ringing.then_some(peer_device_id);
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snap);
    }

    fn resolve_online_target(&self, explicit_peer_id: Option<&str>) -> Option<String> {
        let online = self.peer_ctx.online_peer_ids();
        if let Some(id) = explicit_peer_id.map(str::trim).filter(|s| !s.is_empty()) {
            if online.iter().any(|p| p == id) {
                return Some(id.to_string());
            }
        }
        if let Some(active) = self.peer_ctx.active_target_peer_id() {
            if online.iter().any(|p| p == &active) {
                return Some(active);
            }
        }
        online.into_iter().next()
    }

    fn resolve_stop_target(&self, explicit_peer_id: Option<&str>) -> Option<String> {
        if let Some(id) = explicit_peer_id.map(str::trim).filter(|s| !s.is_empty()) {
            return Some(id.to_string());
        }
        if let Ok(guard) = self.state.lock() {
            if let Some(ringing_id) = guard.status.ringing_peer_device_id.clone() {
                return Some(ringing_id);
            }
        }
        self.resolve_online_target(None)
    }
}

fn resolve_otp(
    payload: &Map<String, Value>,
    title: &str,
    body: &str,
) -> (Option<String>, Option<String>) {
    if let Some(raw) = payload
        .get("otpCode")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| is_valid_raw_code(s))
    {
        let formatted = payload
            .get("formattedOtp")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .unwrap_or_else(|| format_code(raw));
        return (Some(raw.to_string()), Some(formatted));
    }

    if let Some(extracted) = extract_otp(&format!("{title} {body}")) {
        return (Some(extracted.raw_code), Some(extracted.formatted_code));
    }

    (None, None)
}

fn truncate_chars(value: &str, max_chars: usize) -> String {
    value.chars().take(max_chars).collect()
}

fn build_snapshot(state: &ContinuityInternalState) -> ContinuitySnapshot {
    ContinuitySnapshot {
        settings: state.settings,
        status: state.status.clone(),
        notifications: state.notifications.clone(),
    }
}
