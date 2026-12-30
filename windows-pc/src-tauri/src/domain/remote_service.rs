use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;

use serde_json::{json, Map, Value};
use tokio::sync::{watch, RwLock};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::platform::media_control_win::{LocalMediaState, MediaControlService};
use crate::core::platform::power_control_win::{
    PowerTimerService, PowerTimerTick, SystemPowerMode,
};
use crate::core::protocol::constants::{
    EVENT_MEDIA_COMMAND, EVENT_MEDIA_STATE, EVENT_MEDIA_STATE_REQ, EVENT_POWER_CANCEL,
    EVENT_POWER_SCHEDULE, EVENT_POWER_TICK, MAX_POWER_TIMER_SECONDS,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::domain::entities::{
    MediaAction, PowerMode, PowerTimerSnapshot, RemoteMediaSnapshot, RemoteSnapshot,
};

pub const MEDIA_STATE_POLL_INTERVAL: Duration = Duration::from_secs(2);

/// Narrow context trait decoupling `RemoteService` from `HubService`.
pub trait RemotePeerContext: Send + Sync {
    fn online_peer_ids(&self) -> Vec<String>;
}

/// Domain service orchestrating Phase 4 universal media controls and reversible
/// Sleep/Shutdown countdown timers synchronized with all connected peers.
pub struct RemoteService {
    media: Arc<dyn MediaControlService>,
    power: Arc<PowerTimerService>,
    clock: Arc<dyn Clock>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn RemotePeerContext>,
    state: Arc<StdMutex<RemoteSnapshot>>,
    snapshot_tx: watch::Sender<RemoteSnapshot>,
    snapshot_rx: watch::Receiver<RemoteSnapshot>,
}

impl RemoteService {
    pub fn new(
        media: Arc<dyn MediaControlService>,
        power: Arc<PowerTimerService>,
        clock: Arc<dyn Clock>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn RemotePeerContext>,
    ) -> Self {
        let initial = RemoteSnapshot::default();
        let (snapshot_tx, snapshot_rx) = watch::channel(initial.clone());
        Self {
            media,
            power,
            clock,
            server,
            peer_ctx,
            state: Arc::new(StdMutex::new(initial)),
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<RemoteSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> RemoteSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    /// Reads initial OS media state and current power timer snapshot.
    pub async fn initialize(&self) -> AppResult<RemoteSnapshot> {
        self.refresh_state().await
    }

    /// Starts power-tick broadcasting and periodic OS media-state polling.
    pub fn start_background_tasks(self: &Arc<Self>, cancel_token: CancellationToken) {
        let svc_power = Arc::clone(self);
        let cancel_power = cancel_token.clone();
        let mut tick_rx = self.power.subscribe();
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = cancel_power.cancelled() => break,
                    res = tick_rx.recv() => {
                        match res {
                            Ok(tick) => {
                                let power_snap = map_power_tick(tick);
                                svc_power.update_power_snapshot(power_snap);
                                svc_power.broadcast_power_tick(power_snap).await;
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                        }
                    }
                }
            }
        });

        let svc_poll = Arc::clone(self);
        tokio::spawn(async move {
            let mut ticker = tokio::time::interval(MEDIA_STATE_POLL_INTERVAL);
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    _ = ticker.tick() => {
                        svc_poll.poll_local_media_if_observed().await;
                    }
                }
            }
        });
    }

    /// Refreshes local media player & Core Audio volume state from the OS.
    pub async fn refresh_state(&self) -> AppResult<RemoteSnapshot> {
        let media = Arc::clone(&self.media);
        let local_media = tokio::task::spawn_blocking(move || media.read_media_state())
            .await
            .map_err(|e| AppError::Platform(format!("Media state read failed: {e}")))?;
        let media_snap = map_media_state(local_media);
        let power_snap = map_power_tick(self.power.current_tick());
        Ok(self.update_full_snapshot(media_snap, power_snap))
    }

    /// Executes a Tier 1/2/3 media command locally and broadcasts updated state.
    pub async fn execute_media_command(
        &self,
        action: MediaAction,
        volume_percent: Option<i32>,
    ) -> AppResult<RemoteSnapshot> {
        let clamped_value = if action == MediaAction::VolumeSet {
            Some(volume_percent.unwrap_or(0).clamp(0, 100))
        } else {
            None
        };
        let media = Arc::clone(&self.media);
        let action_wire = action.wire_value();
        let updated =
            tokio::task::spawn_blocking(move || media.execute_command(action_wire, clamped_value))
                .await
                .map_err(|e| AppError::Platform(format!("Media command failed: {e}")))?;

        let media_snap = map_media_state(updated);
        let snap = self.update_media_snapshot(media_snap.clone());
        self.broadcast_media_state(&media_snap).await;
        Ok(snap)
    }

    /// Schedules a reversible Sleep or Shutdown countdown timer (`1..=86400s`).
    pub fn schedule_power_timer(
        &self,
        mode: PowerMode,
        duration_sec: u32,
    ) -> AppResult<RemoteSnapshot> {
        let sys_mode = match mode {
            PowerMode::Sleep => SystemPowerMode::Sleep,
            PowerMode::Shutdown => SystemPowerMode::Shutdown,
        };
        let tick = self.power.schedule(sys_mode, duration_sec)?;
        let power_snap = map_power_tick(tick);
        Ok(self.update_power_snapshot(power_snap))
    }

    /// Cancels any active Sleep/Shutdown countdown timer immediately.
    pub fn cancel_power_timer(&self) -> RemoteSnapshot {
        let tick = self.power.cancel();
        let power_snap = map_power_tick(tick);
        self.update_power_snapshot(power_snap)
    }

    /// Handles incoming `media.*` and `power.*` WebSocket control envelopes.
    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        match envelope.event_type.as_str() {
            EVENT_MEDIA_COMMAND => {
                let Some(action_raw) = envelope.payload.get("action").and_then(Value::as_str)
                else {
                    return;
                };
                let Some(action) = MediaAction::try_parse(action_raw) else {
                    return;
                };
                let value = envelope.payload.get("value").and_then(|v| {
                    v.as_i64()
                        .map(|n| n.clamp(0, 100) as i32)
                        .or_else(|| v.as_f64().map(|f| (f.round() as i32).clamp(0, 100)))
                });
                let _ = self.execute_media_command(action, value).await;
            }
            EVENT_MEDIA_STATE_REQ => {
                let Ok(snap) = self.refresh_state().await else {
                    return;
                };
                if let Some(server) = self.server.read().await.clone() {
                    let media_env = self.build_media_state_envelope(&snap.media);
                    let power_env = self.build_power_tick_envelope(snap.power);
                    let _ = server.send_to_client(&peer_device_id, &media_env).await;
                    let _ = server.send_to_client(&peer_device_id, &power_env).await;
                }
            }
            EVENT_POWER_SCHEDULE => {
                let Some(mode_raw) = envelope.payload.get("mode").and_then(Value::as_str) else {
                    return;
                };
                let Some(mode) = PowerMode::try_parse(mode_raw) else {
                    return;
                };
                let Some(duration) = envelope
                    .payload
                    .get("durationSec")
                    .and_then(Value::as_u64)
                    .and_then(|d| u32::try_from(d).ok())
                else {
                    return;
                };
                if !(1..=MAX_POWER_TIMER_SECONDS).contains(&duration) {
                    return;
                }
                let _ = self.schedule_power_timer(mode, duration);
            }
            EVENT_POWER_CANCEL => {
                let _ = self.cancel_power_timer();
            }
            _ => {}
        }
    }

    async fn poll_local_media_if_observed(&self) {
        if self.peer_ctx.online_peer_ids().is_empty() {
            return;
        }
        let media = Arc::clone(&self.media);
        let Ok(local_media) = tokio::task::spawn_blocking(move || media.read_media_state()).await
        else {
            return;
        };
        let next_media = map_media_state(local_media);
        let changed = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            if guard.media == next_media {
                false
            } else {
                guard.media = next_media.clone();
                let _ = self.snapshot_tx.send(guard.clone());
                true
            }
        };
        if changed {
            self.broadcast_media_state(&next_media).await;
        }
    }

    fn update_full_snapshot(
        &self,
        media: RemoteMediaSnapshot,
        power: PowerTimerSnapshot,
    ) -> RemoteSnapshot {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.media = media;
        guard.power = power;
        let snap = guard.clone();
        let _ = self.snapshot_tx.send(snap.clone());
        snap
    }

    fn update_media_snapshot(&self, media: RemoteMediaSnapshot) -> RemoteSnapshot {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.media = media;
        let snap = guard.clone();
        let _ = self.snapshot_tx.send(snap.clone());
        snap
    }

    fn update_power_snapshot(&self, power: PowerTimerSnapshot) -> RemoteSnapshot {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.power = power;
        let snap = guard.clone();
        let _ = self.snapshot_tx.send(snap.clone());
        snap
    }

    fn build_media_state_envelope(&self, media: &RemoteMediaSnapshot) -> WireEnvelope {
        let mut payload = Map::new();
        payload.insert("volumePercent".to_string(), json!(media.volume_percent));
        payload.insert("isMuted".to_string(), json!(media.is_muted));
        payload.insert(
            "activePlayerName".to_string(),
            json!(media.active_player_name),
        );
        payload.insert(
            "activePlayerTitle".to_string(),
            json!(media.active_player_title),
        );
        payload.insert("playerKind".to_string(), json!(media.player_kind));
        WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_MEDIA_STATE,
            self.clock.now_ms(),
            payload,
        )
    }

    fn build_power_tick_envelope(&self, power: PowerTimerSnapshot) -> WireEnvelope {
        let mut payload = Map::new();
        payload.insert("active".to_string(), json!(power.active));
        if let Some(mode) = power.mode {
            payload.insert("mode".to_string(), json!(mode.wire_value()));
        }
        payload.insert("remainingSec".to_string(), json!(power.remaining_sec));
        if let Some(ends_at) = power.ends_at_ms {
            payload.insert("endsAtMs".to_string(), json!(ends_at));
        }
        WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_POWER_TICK,
            self.clock.now_ms(),
            payload,
        )
    }

    async fn broadcast_media_state(&self, media: &RemoteMediaSnapshot) {
        if self.peer_ctx.online_peer_ids().is_empty() {
            return;
        }
        if let Some(server) = self.server.read().await.clone() {
            let env = self.build_media_state_envelope(media);
            let _ = server.broadcast_to_connected_clients(&env).await;
        }
    }

    async fn broadcast_power_tick(&self, power: PowerTimerSnapshot) {
        if self.peer_ctx.online_peer_ids().is_empty() {
            return;
        }
        if let Some(server) = self.server.read().await.clone() {
            let env = self.build_power_tick_envelope(power);
            let _ = server.broadcast_to_connected_clients(&env).await;
        }
    }
}

fn map_media_state(local: LocalMediaState) -> RemoteMediaSnapshot {
    RemoteMediaSnapshot {
        volume_percent: local.volume_percent.min(100),
        is_muted: local.is_muted,
        active_player_name: local.active_player_name,
        active_player_title: local.active_player_title,
        player_kind: local.player_kind.wire_name().to_string(),
    }
}

fn map_power_tick(tick: PowerTimerTick) -> PowerTimerSnapshot {
    let mode = tick.mode.map(|m| match m {
        SystemPowerMode::Sleep => PowerMode::Sleep,
        SystemPowerMode::Shutdown => PowerMode::Shutdown,
    });
    PowerTimerSnapshot {
        active: tick.active && mode.is_some(),
        mode: if tick.active { mode } else { None },
        remaining_sec: tick.remaining_sec,
        ends_at_ms: if tick.active { tick.ends_at_ms } else { None },
    }
}
