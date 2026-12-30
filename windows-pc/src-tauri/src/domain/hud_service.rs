use std::collections::HashMap;
use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;

use serde_json::{json, Map, Value};
use tokio::sync::{watch, RwLock};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::network::wol::{WolMagicPacket, WolService};
use crate::core::platform::audio_endpoints_win::{AudioOutputService, LocalAudioEndpoint};
use crate::core::platform::telemetry_win::{LocalHostTelemetry, SystemTelemetryService};
use crate::core::protocol::constants::{
    EVENT_AUDIO_ENDPOINTS, EVENT_AUDIO_SWITCH, EVENT_HUD_BATTERY, EVENT_HUD_TELEMETRY,
    EVENT_HUD_TELEMETRY_REQ, LOW_BATTERY_ALERT_THRESHOLD, MAX_AUDIO_ENDPOINTS, WOL_UDP_PORT,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::domain::entities::{
    AudioOutputDevice, HostTelemetrySnapshot, HudSnapshot, PeerBatterySnapshot,
};

pub const HUD_TELEMETRY_POLL_INTERVAL: Duration = Duration::from_secs(4);

/// Narrow context trait decoupling `HudService` from `HubService`.
pub trait HudPeerContext: Send + Sync {
    fn online_peer_ids(&self) -> Vec<String>;
    fn resolve_peer_name(&self, device_id: &str) -> Option<String>;
}

#[derive(Default)]
struct HudInternalState {
    telemetry: HostTelemetrySnapshot,
    audio_outputs: Vec<AudioOutputDevice>,
    batteries: HashMap<String, PeerBatterySnapshot>,
}

/// Domain service orchestrating Phase 6 System HUD telemetry, WASAPI audio
/// output switching, linked phone battery alerts, and Wake-on-LAN broadcasts.
pub struct HudService {
    telemetry: Arc<dyn SystemTelemetryService>,
    audio: Arc<dyn AudioOutputService>,
    wol: Arc<dyn WolService>,
    clock: Arc<dyn Clock>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn HudPeerContext>,
    state: Arc<StdMutex<HudInternalState>>,
    snapshot_tx: watch::Sender<HudSnapshot>,
    snapshot_rx: watch::Receiver<HudSnapshot>,
}

impl HudService {
    pub fn new(
        telemetry: Arc<dyn SystemTelemetryService>,
        audio: Arc<dyn AudioOutputService>,
        wol: Arc<dyn WolService>,
        clock: Arc<dyn Clock>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn HudPeerContext>,
    ) -> Self {
        let initial = HudSnapshot::default();
        let (snapshot_tx, snapshot_rx) = watch::channel(initial);
        Self {
            telemetry,
            audio,
            wol,
            clock,
            server,
            peer_ctx,
            state: Arc::new(StdMutex::new(HudInternalState::default())),
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<HudSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> HudSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    /// Reads initial local host telemetry and audio output list.
    pub async fn initialize(&self) -> AppResult<HudSnapshot> {
        self.read_local_host_state().await
    }

    /// Starts periodic host telemetry & audio endpoint polling (every 4s).
    pub fn start_background_tasks(self: &Arc<Self>, cancel_token: CancellationToken) {
        let svc = Arc::clone(self);
        tokio::spawn(async move {
            let mut ticker = tokio::time::interval(HUD_TELEMETRY_POLL_INTERVAL);
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    _ = ticker.tick() => {
                        if let Ok(snap) = svc.read_local_host_state().await {
                            if !svc.peer_ctx.online_peer_ids().is_empty() {
                                svc.broadcast_telemetry(&snap.telemetry).await;
                                svc.broadcast_audio_endpoints(&snap.audio_outputs).await;
                            }
                        }
                    }
                }
            }
        });
    }

    /// Refreshes local host telemetry & audio outputs and broadcasts to online peers.
    pub async fn refresh_local_host(&self) -> AppResult<HudSnapshot> {
        let snap = self.read_local_host_state().await?;
        if !self.peer_ctx.online_peer_ids().is_empty() {
            self.broadcast_telemetry(&snap.telemetry).await;
            self.broadcast_audio_endpoints(&snap.audio_outputs).await;
        }
        Ok(snap)
    }

    /// Switches the Windows default audio output to `endpoint_id`.
    pub async fn switch_audio_output(&self, endpoint_id: &str) -> AppResult<HudSnapshot> {
        let trimmed = endpoint_id.trim();
        if trimmed.is_empty() {
            return Err(AppError::Validation("Invalid audio output ID.".into()));
        }

        let mut known = self
            .state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .audio_outputs
            .clone();
        if known.is_empty() {
            known = self.refresh_audio_outputs_only().await?;
        }
        if !known.iter().any(|d| d.id == trimmed) {
            return Err(AppError::Validation(
                "Selected audio output is not available.".into(),
            ));
        }

        let audio = Arc::clone(&self.audio);
        let id_owned = trimmed.to_string();
        let ok = tokio::task::spawn_blocking(move || audio.set_default_output(&id_owned))
            .await
            .map_err(|e| AppError::Platform(format!("Audio switch task failed: {e}")))?;
        if !ok {
            return Err(AppError::Platform(
                "Windows could not switch the default audio output.".into(),
            ));
        }

        let refreshed = self.refresh_audio_outputs_only().await?;
        if !self.peer_ctx.online_peer_ids().is_empty() {
            self.broadcast_audio_endpoints(&refreshed).await;
        }
        Ok(self.snapshot())
    }

    /// Broadcasts a Wake-on-LAN UDP magic packet to wake an offline PC.
    pub async fn wake_device(
        &self,
        mac_address: &str,
        last_known_host: Option<String>,
    ) -> AppResult<usize> {
        let normalized = WolMagicPacket::normalize_mac(mac_address).ok_or_else(|| {
            AppError::Validation("Invalid MAC address. Use format AA:BB:CC:DD:EE:FF.".into())
        })?;
        let wol = Arc::clone(&self.wol);
        let sent = tokio::task::spawn_blocking(move || {
            wol.send_magic_packet(&normalized, last_known_host.as_deref(), WOL_UDP_PORT, None)
        })
        .await
        .map_err(|e| AppError::Network(format!("Wake-on-LAN task failed: {e}")))??;

        if sent == 0 {
            return Err(AppError::Network(
                "Could not broadcast Wake-on-LAN packet on the LAN.".into(),
            ));
        }
        Ok(sent)
    }

    /// Removes battery telemetry for a revoked/unpaired peer.
    pub fn on_peer_revoked(&self, device_id: &str) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if guard.batteries.remove(device_id.trim()).is_some() {
            let snap = build_snapshot(&guard);
            let _ = self.snapshot_tx.send(snap);
        }
    }

    /// Handles incoming `hud.*` and `audio.*` WebSocket control envelopes.
    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        match envelope.event_type.as_str() {
            EVENT_HUD_TELEMETRY_REQ => {
                let Ok(snap) = self.read_local_host_state().await else {
                    return;
                };
                if let Some(server) = self.server.read().await.clone() {
                    let tel_env = self.build_telemetry_envelope(&snap.telemetry);
                    let audio_env = self.build_audio_envelope(&snap.audio_outputs);
                    let _ = server.send_to_client(&peer_device_id, &tel_env).await;
                    let _ = server.send_to_client(&peer_device_id, &audio_env).await;
                }
            }
            EVENT_AUDIO_SWITCH => {
                let Some(endpoint_id) = envelope
                    .payload
                    .get("endpointId")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                else {
                    return;
                };
                let _ = self.switch_audio_output(endpoint_id).await;
            }
            EVENT_HUD_BATTERY => {
                let Some(pct) = envelope
                    .payload
                    .get("percent")
                    .and_then(Value::as_f64)
                    .map(|f| f.round().clamp(0.0, 100.0) as u8)
                else {
                    return;
                };
                let is_charging = envelope
                    .payload
                    .get("isCharging")
                    .and_then(Value::as_bool)
                    .unwrap_or(false);
                let device_name = envelope
                    .payload
                    .get("deviceName")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToOwned::to_owned)
                    .or_else(|| self.peer_ctx.resolve_peer_name(&peer_device_id))
                    .unwrap_or_else(|| "Phone".to_string());

                let entry = PeerBatterySnapshot {
                    device_id: peer_device_id.clone(),
                    device_name,
                    percent: pct,
                    is_charging,
                    is_low_battery: !is_charging && pct <= LOW_BATTERY_ALERT_THRESHOLD,
                };
                let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                guard.batteries.insert(peer_device_id, entry);
                let snap = build_snapshot(&guard);
                let _ = self.snapshot_tx.send(snap);
            }
            _ => {}
        }
    }

    async fn read_local_host_state(&self) -> AppResult<HudSnapshot> {
        let telemetry = Arc::clone(&self.telemetry);
        let audio = Arc::clone(&self.audio);
        let (tel_opt, outputs) = tokio::task::spawn_blocking(move || {
            (telemetry.read_host_telemetry(), audio.list_outputs())
        })
        .await
        .map_err(|e| AppError::Platform(format!("HUD telemetry read failed: {e}")))?;

        let mapped_audio = map_audio_outputs(outputs);
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(tel) = tel_opt {
            guard.telemetry = map_host_telemetry(tel);
        }
        guard.audio_outputs = mapped_audio;
        let snap = build_snapshot(&guard);
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    async fn refresh_audio_outputs_only(&self) -> AppResult<Vec<AudioOutputDevice>> {
        let audio = Arc::clone(&self.audio);
        let outputs = tokio::task::spawn_blocking(move || audio.list_outputs())
            .await
            .map_err(|e| AppError::Platform(format!("Audio enumeration failed: {e}")))?;
        let mapped = map_audio_outputs(outputs);
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.audio_outputs = mapped.clone();
        let snap = build_snapshot(&guard);
        let _ = self.snapshot_tx.send(snap);
        Ok(mapped)
    }

    fn build_telemetry_envelope(&self, tel: &HostTelemetrySnapshot) -> WireEnvelope {
        let mut payload = Map::new();
        payload.insert("cpuPercent".into(), json!(tel.cpu_percent));
        payload.insert("ramUsedMb".into(), json!(tel.ram_used_mb));
        payload.insert("ramTotalMb".into(), json!(tel.ram_total_mb));
        payload.insert("diskFreeGb".into(), json!(tel.disk_free_gb));
        payload.insert("diskTotalGb".into(), json!(tel.disk_total_gb));
        payload.insert("uptimeSec".into(), json!(tel.uptime_sec));
        payload.insert("hostLabel".into(), json!(tel.host_label));
        WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_HUD_TELEMETRY,
            self.clock.now_ms(),
            payload,
        )
    }

    fn build_audio_envelope(&self, devices: &[AudioOutputDevice]) -> WireEnvelope {
        let endpoints: Vec<Value> = devices
            .iter()
            .map(|d| {
                json!({
                    "id": d.id,
                    "name": d.name,
                    "category": d.category.wire_value(),
                    "isDefault": d.is_default,
                })
            })
            .collect();
        let mut payload = Map::new();
        payload.insert("endpoints".into(), Value::Array(endpoints));
        WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_AUDIO_ENDPOINTS,
            self.clock.now_ms(),
            payload,
        )
    }

    async fn broadcast_telemetry(&self, tel: &HostTelemetrySnapshot) {
        if let Some(server) = self.server.read().await.clone() {
            let env = self.build_telemetry_envelope(tel);
            let _ = server.broadcast_to_connected_clients(&env).await;
        }
    }

    async fn broadcast_audio_endpoints(&self, devices: &[AudioOutputDevice]) {
        if let Some(server) = self.server.read().await.clone() {
            let env = self.build_audio_envelope(devices);
            let _ = server.broadcast_to_connected_clients(&env).await;
        }
    }
}

fn map_host_telemetry(local: LocalHostTelemetry) -> HostTelemetrySnapshot {
    HostTelemetrySnapshot {
        cpu_percent: local.cpu_percent.min(100),
        ram_used_mb: local.ram_used_mb,
        ram_total_mb: local.ram_total_mb,
        disk_free_gb: local.disk_free_gb,
        disk_total_gb: local.disk_total_gb,
        uptime_sec: local.uptime_sec,
        host_label: local.host_label,
    }
}

fn map_audio_outputs(outputs: Vec<LocalAudioEndpoint>) -> Vec<AudioOutputDevice> {
    outputs
        .into_iter()
        .take(MAX_AUDIO_ENDPOINTS)
        .map(|ep| AudioOutputDevice {
            id: ep.id,
            name: ep.name,
            category: ep.category,
            is_default: ep.is_default,
        })
        .collect()
}

fn build_snapshot(state: &HudInternalState) -> HudSnapshot {
    let mut peer_batteries: Vec<PeerBatterySnapshot> = state.batteries.values().cloned().collect();
    peer_batteries.sort_by(|a, b| a.device_name.cmp(&b.device_name));
    HudSnapshot {
        telemetry: state.telemetry.clone(),
        audio_outputs: state.audio_outputs.clone(),
        peer_batteries,
    }
}
