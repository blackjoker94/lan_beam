use std::net::SocketAddr;
use std::sync::{Arc, Mutex as StdMutex};

use serde_json::{json, Map, Value};
use tokio::sync::{watch, RwLock};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::network::udp_input_listener::{IncomingUdpInputEvent, UdpInputListener};
use crate::core::platform::input_send_win::{
    input_router, InputControlService, MovieHotkey, PointerButton, PointerClickAction, SpecialKey,
};
use crate::core::protocol::constants::{
    EVENT_INPUT_HOTKEY, EVENT_INPUT_KEY_SPECIAL, EVENT_INPUT_KEY_TEXT, EVENT_INPUT_POINTER_CLICK,
    EVENT_INPUT_POINTER_MOVE, EVENT_INPUT_SCROLL, EVENT_INPUT_UDP_READY, EVENT_INPUT_UDP_REQ,
    MAX_INPUT_TEXT_LENGTH,
};
use crate::core::protocol::udp_input::UdpInputKind;
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::hmac_verifier::generate_nonce;
use crate::domain::entities::{InputMovieHotkey, InputSnapshot, InputTransportMode};

/// Narrow context trait decoupling `InputService` from `HubService`.
pub trait InputPeerContext: Send + Sync {
    fn online_peer_ids(&self) -> Vec<String>;
    fn lookup_peer_auth_token(&self, device_id: &str) -> Option<String>;
}

/// Domain service orchestrating Phase 5 low-latency authenticated UDP trackpad
/// input (`:45822`), WSS fallback/clicks/typing, and player-aware movie hotkeys.
pub struct InputService {
    input: Arc<dyn InputControlService>,
    udp: Arc<UdpInputListener>,
    clock: Arc<dyn Clock>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn InputPeerContext>,
    state: Arc<StdMutex<InputSnapshot>>,
    snapshot_tx: watch::Sender<InputSnapshot>,
    snapshot_rx: watch::Receiver<InputSnapshot>,
}

impl InputService {
    pub fn new(
        input: Arc<dyn InputControlService>,
        udp: Arc<UdpInputListener>,
        clock: Arc<dyn Clock>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn InputPeerContext>,
    ) -> Self {
        let initial = InputSnapshot::default();
        let (snapshot_tx, snapshot_rx) = watch::channel(initial.clone());
        Self {
            input,
            udp,
            clock,
            server,
            peer_ctx,
            state: Arc::new(StdMutex::new(initial)),
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<InputSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> InputSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    pub fn udp_listener(&self) -> Arc<UdpInputListener> {
        Arc::clone(&self.udp)
    }

    /// Starts the authenticated UDP input listener (non-fatal fallback to WSS).
    pub async fn start(
        self: &Arc<Self>,
        bind_addr: SocketAddr,
        cancel_token: CancellationToken,
    ) -> InputSnapshot {
        let peer_ctx = Arc::clone(&self.peer_ctx);
        let online_check = Arc::new(move |peer_id: &str| {
            peer_ctx.online_peer_ids().iter().any(|id| id == peer_id)
        });

        let snap = match self
            .udp
            .start(bind_addr, online_check, cancel_token.clone())
            .await
        {
            Ok(port) => {
                let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                guard.transport_mode = InputTransportMode::UdpFastPath;
                guard.udp_port = Some(port);
                guard.last_event_summary = format!("Listening on UDP :{port}");
                let s = guard.clone();
                let _ = self.snapshot_tx.send(s.clone());
                s
            }
            Err(_) => {
                let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                guard.transport_mode = InputTransportMode::WssFallback;
                guard.udp_port = None;
                guard.last_event_summary = "Using TLS WSS fallback".to_string();
                let s = guard.clone();
                let _ = self.snapshot_tx.send(s.clone());
                s
            }
        };

        let svc = Arc::clone(self);
        let mut rx = self.udp.subscribe();
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    event = rx.recv() => {
                        match event {
                            Ok(ev) => svc.handle_udp_event(ev).await,
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                        }
                    }
                }
            }
        });

        snap
    }

    /// Revokes a peer's UDP session immediately upon unpair/revocation.
    pub fn on_peer_revoked(&self, device_id: &str) {
        self.udp.revoke_peer_session(device_id);
    }

    /// Executes a player-aware movie hotkey locally from the Windows Hub UI.
    pub async fn trigger_movie_hotkey(&self, hotkey: InputMovieHotkey) -> AppResult<InputSnapshot> {
        let core_hotkey = hotkey.to_core();
        let input = Arc::clone(&self.input);
        tokio::task::spawn_blocking(move || input.trigger_movie_hotkey(core_hotkey))
            .await
            .map_err(|e| AppError::Platform(format!("Movie hotkey failed: {e}")))?;
        Ok(self.record_event(format!("Hotkey: {}", hotkey.label())))
    }

    /// Handles incoming `input.*` WebSocket control envelopes.
    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        let payload = envelope.payload;
        match envelope.event_type.as_str() {
            EVENT_INPUT_UDP_REQ => self.handle_udp_req(peer_device_id).await,
            EVENT_INPUT_POINTER_MOVE => {
                let (Some(dx), Some(dy)) =
                    (parse_delta(&payload, "dx"), parse_delta(&payload, "dy"))
                else {
                    return;
                };
                let cx = input_router::clamp_delta(dx);
                let cy = input_router::clamp_delta(dy);
                let input = Arc::clone(&self.input);
                let _ =
                    tokio::task::spawn_blocking(move || input.move_pointer_relative(cx, cy)).await;
                let _ = self.record_event(format!("WSS move ({cx}, {cy})"));
            }
            EVENT_INPUT_POINTER_CLICK => {
                let Some(btn_raw) = payload.get("button").and_then(Value::as_str) else {
                    return;
                };
                let Some(act_raw) = payload.get("action").and_then(Value::as_str) else {
                    return;
                };
                let (Some(button), Some(action)) = (
                    PointerButton::try_parse(btn_raw),
                    PointerClickAction::try_parse(act_raw),
                ) else {
                    return;
                };
                let input = Arc::clone(&self.input);
                let _ =
                    tokio::task::spawn_blocking(move || input.pointer_click(button, action)).await;
                let _ = self.record_event(format!(
                    "Click {} ({})",
                    button.wire_value(),
                    action.wire_value()
                ));
            }
            EVENT_INPUT_SCROLL => {
                let (Some(dx), Some(dy)) =
                    (parse_delta(&payload, "dx"), parse_delta(&payload, "dy"))
                else {
                    return;
                };
                let cx = input_router::clamp_delta(dx);
                let cy = input_router::clamp_delta(dy);
                let input = Arc::clone(&self.input);
                let _ = tokio::task::spawn_blocking(move || input.scroll(cx, cy)).await;
                let _ = self.record_event(format!("WSS scroll ({cx}, {cy})"));
            }
            EVENT_INPUT_KEY_TEXT => {
                let Some(text) = payload.get("text").and_then(Value::as_str) else {
                    return;
                };
                let char_len = text.chars().count();
                if char_len == 0 || char_len > MAX_INPUT_TEXT_LENGTH {
                    return;
                }
                let owned = text.to_string();
                let input = Arc::clone(&self.input);
                let _ = tokio::task::spawn_blocking(move || input.type_text(&owned)).await;
                // Privacy: never log or surface typed text content.
                let _ = self.record_event(format!("Typed {char_len} chars"));
            }
            EVENT_INPUT_KEY_SPECIAL => {
                let Some(key_raw) = payload.get("key").and_then(Value::as_str) else {
                    return;
                };
                let Some(key) = SpecialKey::try_parse(key_raw) else {
                    return;
                };
                let input = Arc::clone(&self.input);
                let _ = tokio::task::spawn_blocking(move || input.press_special_key(key)).await;
                let _ = self.record_event(format!("Key {}", key.wire_value()));
            }
            EVENT_INPUT_HOTKEY => {
                let Some(hotkey_raw) = payload.get("hotkey").and_then(Value::as_str) else {
                    return;
                };
                let Some(hotkey) = MovieHotkey::try_parse(hotkey_raw) else {
                    return;
                };
                let input = Arc::clone(&self.input);
                let _ =
                    tokio::task::spawn_blocking(move || input.trigger_movie_hotkey(hotkey)).await;
                let _ = self.record_event(format!("Hotkey: {}", hotkey.wire_value()));
            }
            _ => {}
        }
    }

    async fn handle_udp_req(&self, peer_device_id: String) {
        let Some(server) = self.server.read().await.clone() else {
            return;
        };
        let port = self.udp.bound_port();
        let auth_token = self.peer_ctx.lookup_peer_auth_token(&peer_device_id);

        let mut payload = Map::new();
        match (port, auth_token) {
            (Some(udp_port), Some(token)) if !token.is_empty() => {
                let session_id = generate_nonce(16);
                self.udp
                    .register_peer_session(peer_device_id.clone(), session_id.clone(), token);
                payload.insert("enabled".to_string(), json!(true));
                payload.insert("udpPort".to_string(), json!(udp_port));
                payload.insert("sessionId".to_string(), json!(session_id));
            }
            _ => {
                payload.insert("enabled".to_string(), json!(false));
            }
        }

        let env = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_INPUT_UDP_READY,
            self.clock.now_ms(),
            payload,
        );
        let _ = server.send_to_client(&peer_device_id, &env).await;
    }

    async fn handle_udp_event(&self, ev: IncomingUdpInputEvent) {
        let input = Arc::clone(&self.input);
        let summary = match ev.kind {
            UdpInputKind::Move => {
                let (dx, dy) = (ev.dx, ev.dy);
                let _ =
                    tokio::task::spawn_blocking(move || input.move_pointer_relative(dx, dy)).await;
                format!("UDP move ({dx}, {dy})")
            }
            UdpInputKind::Scroll => {
                let (dx, dy) = (ev.dx, ev.dy);
                let _ = tokio::task::spawn_blocking(move || input.scroll(dx, dy)).await;
                format!("UDP scroll ({dx}, {dy})")
            }
        };
        let _ = self.record_event(summary);
    }

    fn record_event(&self, summary: String) -> InputSnapshot {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.events_handled_count = guard.events_handled_count.saturating_add(1);
        guard.last_event_summary = summary;
        let snap = guard.clone();
        let _ = self.snapshot_tx.send(snap.clone());
        snap
    }
}

fn parse_delta(payload: &Map<String, Value>, key: &str) -> Option<i32> {
    payload
        .get(key)
        .and_then(Value::as_i64)
        .and_then(|v| i32::try_from(v).ok())
}
