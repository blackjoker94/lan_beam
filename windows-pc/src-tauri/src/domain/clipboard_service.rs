use std::collections::{HashMap, HashSet, VecDeque};
use std::sync::{Arc, Mutex as StdMutex, RwLock as StdRwLock};
use std::time::Duration;

use serde_json::{json, Map};
use tokio::sync::{oneshot, watch, RwLock};
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::clipboard_routes::{ClipboardImageBridge, ClipboardImageHandler};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::platform::clipboard_win::{
    encode_png_thumbnail_base64, validate_and_inspect_png, ClipboardImageData, ClipboardLoopGuard,
    ClipboardProvider, NoopUrlLauncher, UrlLauncher,
};
use crate::core::protocol::constants::{
    is_valid_sha256_hex, EVENT_CLIPBOARD_IMAGE_PULL_REQ, EVENT_CLIPBOARD_IMAGE_PULL_RES,
    EVENT_CLIPBOARD_IMAGE_READY, EVENT_CLIPBOARD_PULL_REQ, EVENT_CLIPBOARD_PULL_RES,
    EVENT_CLIPBOARD_PUSH, EVENT_URL_OPEN, MAX_CLIPBOARD_IMAGE_CACHE,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::hmac_verifier::constant_time_eq;
use crate::core::security::url_validator::parse_valid_http_url;
use crate::domain::entities::{
    BeamDirection, BeamItemKind, BeamTarget, ClipboardBeamItem, ClipboardSnapshot,
};

pub const MAX_CLIPBOARD_HISTORY_ITEMS: usize = 50;
pub const DEFAULT_PULL_TIMEOUT: Duration = Duration::from_secs(5);
pub const AUTO_SYNC_POLL_INTERVAL: Duration = Duration::from_millis(1200);

/// Narrow peer-context boundary consumed by [`ClipboardService`] so it remains
/// cleanly testable without coupling to Tauri or full `HubService` internals.
pub trait ClipboardPeerContext: Send + Sync {
    fn online_peer_ids(&self) -> Vec<String>;
    fn active_target_peer_id(&self) -> Option<String>;
    fn resolve_peer_name(&self, device_id: &str) -> Option<String>;
    fn load_auto_sync_peer_ids(&self) -> HashSet<String>;
    fn save_auto_sync_peer_ids(&self, peer_ids: HashSet<String>) -> AppResult<()>;
}

/// Phase 2 bidirectional clipboard & quick URL beam service.
/// History is strictly memory-only (zero bytes written to disk).
pub struct ClipboardService {
    clipboard: Arc<dyn ClipboardProvider>,
    url_launcher: StdRwLock<Arc<dyn UrlLauncher>>,
    clock: Arc<dyn Clock>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn ClipboardPeerContext>,
    loop_guard: StdMutex<ClipboardLoopGuard>,
    history: StdMutex<Vec<ClipboardBeamItem>>,
    image_cache: StdMutex<VecDeque<(String, String, ClipboardImageData)>>,
    last_clipboard_seq: StdMutex<Option<u32>>,
    image_bridge: Arc<ClipboardImageBridge>,
    auto_sync_peer_ids: StdMutex<HashSet<String>>,
    pending_pulls: StdMutex<HashMap<String, oneshot::Sender<AppResult<ClipboardBeamItem>>>>,
    pull_timeout: Duration,
    snapshot_tx: watch::Sender<ClipboardSnapshot>,
    snapshot_rx: watch::Receiver<ClipboardSnapshot>,
}

impl ClipboardService {
    pub fn new(
        clipboard: Arc<dyn ClipboardProvider>,
        clock: Arc<dyn Clock>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn ClipboardPeerContext>,
    ) -> Self {
        let initial_auto_sync = peer_ctx.load_auto_sync_peer_ids();
        let mut initial_vec: Vec<String> = initial_auto_sync.iter().cloned().collect();
        initial_vec.sort();
        let (snapshot_tx, snapshot_rx) = watch::channel(ClipboardSnapshot {
            history: Vec::new(),
            auto_sync_peer_ids: initial_vec,
        });

        Self {
            clipboard,
            url_launcher: StdRwLock::new(Arc::new(NoopUrlLauncher)),
            loop_guard: StdMutex::new(ClipboardLoopGuard::with_default_window(Arc::clone(&clock))),
            clock,
            server,
            peer_ctx,
            history: StdMutex::new(Vec::new()),
            image_cache: StdMutex::new(VecDeque::new()),
            last_clipboard_seq: StdMutex::new(None),
            image_bridge: Arc::new(ClipboardImageBridge::new()),
            auto_sync_peer_ids: StdMutex::new(initial_auto_sync),
            pending_pulls: StdMutex::new(HashMap::new()),
            pull_timeout: DEFAULT_PULL_TIMEOUT,
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn image_bridge(self: &Arc<Self>) -> Arc<ClipboardImageBridge> {
        self.image_bridge
            .set_handler(Arc::clone(self) as Arc<dyn ClipboardImageHandler>);
        Arc::clone(&self.image_bridge)
    }

    pub fn has_local_clipboard_image(&self) -> bool {
        matches!(self.clipboard.read_image_png(), Ok(Some(_)))
    }

    pub fn copy_cached_image_locally(&self, image_id: &str) -> AppResult<()> {
        let Some(data) = self.lookup_cached_image(image_id.trim()) else {
            return Err(AppError::NotFound(
                "Image is no longer in memory cache.".to_string(),
            ));
        };
        let hash = ClipboardLoopGuard::compute_sha256_bytes(&data.png_bytes);
        if let Ok(mut guard) = self.loop_guard.lock() {
            guard.mark_local_observed(&hash);
        }
        self.clipboard.write_image_png(&data.png_bytes)?;
        if let Some(seq) = self.clipboard.clipboard_sequence_number() {
            if let Ok(mut g) = self.last_clipboard_seq.lock() {
                *g = Some(seq);
            }
        }
        Ok(())
    }

    pub async fn push_clipboard_image(&self, target: BeamTarget) -> AppResult<ClipboardBeamItem> {
        let img = self
            .clipboard
            .read_image_png()?
            .ok_or_else(|| AppError::Validation("No image found in Windows clipboard.".into()))?;
        let sha256 = ClipboardLoopGuard::compute_sha256_bytes(&img.png_bytes);
        let image_id = Uuid::new_v4().to_string();
        self.store_cached_image(image_id.clone(), sha256.clone(), img.clone());

        let mut payload = Map::new();
        payload.insert("imageId".to_string(), json!(image_id));
        payload.insert("sha256".to_string(), json!(sha256));
        payload.insert("width".to_string(), json!(img.width));
        payload.insert("height".to_string(), json!(img.height));
        payload.insert("sizeBytes".to_string(), json!(img.png_bytes.len()));
        payload.insert("autoSync".to_string(), json!(false));

        let envelope = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_CLIPBOARD_IMAGE_READY,
            self.clock.now_ms(),
            payload,
        );
        let mut item = self
            .send_beam_envelope(
                envelope,
                target,
                BeamItemKind::Image,
                format!("PNG {}x{}", img.width, img.height),
                sha256,
                false,
            )
            .await?;
        item.image_id = Some(image_id);
        item.image_width = Some(img.width);
        item.image_height = Some(img.height);
        item.image_size_bytes = Some(img.png_bytes.len());
        item.thumbnail_base64 = encode_png_thumbnail_base64(&img.png_bytes, 360);
        self.replace_history_item(&item);
        Ok(item)
    }

    pub async fn pull_clipboard_image(
        &self,
        peer_device_id: Option<&str>,
    ) -> AppResult<ClipboardBeamItem> {
        let target_id = self
            .resolve_single_target_id(peer_device_id)
            .ok_or_else(|| AppError::Network("No online paired device selected.".to_string()))?;

        let server = self
            .server
            .read()
            .await
            .clone()
            .ok_or_else(|| AppError::Network("LanBeam server is not running.".to_string()))?;

        let request_id = Uuid::new_v4().to_string();
        let (tx, rx) = oneshot::channel();
        {
            let mut pending = self
                .pending_pulls
                .lock()
                .map_err(|_| AppError::Internal("Pending pull lock poisoned.".to_string()))?;
            pending.insert(request_id.clone(), tx);
        }

        let mut payload = Map::new();
        payload.insert("requestId".to_string(), json!(request_id));
        let envelope = WireEnvelope::new(
            request_id.clone(),
            EVENT_CLIPBOARD_IMAGE_PULL_REQ,
            self.clock.now_ms(),
            payload,
        );

        if !server.send_to_client(&target_id, &envelope).await {
            if let Ok(mut pending) = self.pending_pulls.lock() {
                pending.remove(&request_id);
            }
            return Err(AppError::Network(
                "Selected device is not currently connected.".to_string(),
            ));
        }

        match tokio::time::timeout(self.pull_timeout, rx).await {
            Ok(Ok(result)) => result,
            Ok(Err(_)) => Err(AppError::Network(
                "Clipboard image pull was interrupted.".to_string(),
            )),
            Err(_) => {
                if let Ok(mut pending) = self.pending_pulls.lock() {
                    pending.remove(&request_id);
                }
                Err(AppError::Network(
                    "Timed out waiting for peer clipboard image.".to_string(),
                ))
            }
        }
    }

    fn store_cached_image(&self, image_id: String, sha256: String, data: ClipboardImageData) {
        if let Ok(mut cache) = self.image_cache.lock() {
            cache.retain(|(id, _, _)| id != &image_id);
            cache.push_front((image_id, sha256, data));
            while cache.len() > MAX_CLIPBOARD_IMAGE_CACHE {
                cache.pop_back();
            }
        }
    }

    fn replace_history_item(&self, updated: &ClipboardBeamItem) {
        if let Ok(mut guard) = self.history.lock() {
            if let Some(existing) = guard.iter_mut().find(|i| i.id == updated.id) {
                *existing = updated.clone();
            }
        }
        self.emit_snapshot();
    }

    pub fn set_url_launcher(&self, launcher: Arc<dyn UrlLauncher>) {
        if let Ok(mut guard) = self.url_launcher.write() {
            *guard = launcher;
        }
    }

    pub fn sync_auto_sync_from_context(&self) {
        let loaded = self.peer_ctx.load_auto_sync_peer_ids();
        if let Ok(mut guard) = self.auto_sync_peer_ids.lock() {
            *guard = loaded;
        }
        self.emit_snapshot();
    }

    pub fn subscribe(&self) -> watch::Receiver<ClipboardSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> ClipboardSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    pub fn read_local_clipboard(&self) -> AppResult<Option<String>> {
        self.clipboard.read_text()
    }

    pub fn write_local_clipboard(&self, text: &str) -> AppResult<()> {
        let hash = ClipboardLoopGuard::compute_sha256(text);
        if let Ok(mut guard) = self.loop_guard.lock() {
            guard.mark_local_observed(&hash);
        }
        self.clipboard.write_text(text)?;
        if let Some(seq) = self.clipboard.clipboard_sequence_number() {
            if let Ok(mut g) = self.last_clipboard_seq.lock() {
                *g = Some(seq);
            }
        }
        Ok(())
    }

    pub async fn push_clipboard(
        &self,
        text: &str,
        target: BeamTarget,
    ) -> AppResult<ClipboardBeamItem> {
        if text.trim().is_empty() {
            return Err(AppError::Validation(
                "Clipboard text cannot be empty.".to_string(),
            ));
        }

        let hash = ClipboardLoopGuard::compute_sha256(text);
        let mut payload = Map::new();
        payload.insert("text".to_string(), json!(text));
        payload.insert("sha256".to_string(), json!(hash));
        payload.insert("autoSync".to_string(), json!(false));

        let envelope = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_CLIPBOARD_PUSH,
            self.clock.now_ms(),
            payload,
        );
        // Validate UTF-8 encoded size <= 64 KB before transmission.
        let _ = envelope.encode()?;

        self.send_beam_envelope(
            envelope,
            target,
            BeamItemKind::Text,
            text.to_string(),
            hash,
            false,
        )
        .await
    }

    pub async fn pull_clipboard(
        &self,
        peer_device_id: Option<&str>,
    ) -> AppResult<ClipboardBeamItem> {
        let target_id = self
            .resolve_single_target_id(peer_device_id)
            .ok_or_else(|| AppError::Network("No online paired device selected.".to_string()))?;

        let server = self
            .server
            .read()
            .await
            .clone()
            .ok_or_else(|| AppError::Network("LanBeam server is not running.".to_string()))?;

        let request_id = Uuid::new_v4().to_string();
        let (tx, rx) = oneshot::channel();
        {
            let mut pending = self
                .pending_pulls
                .lock()
                .map_err(|_| AppError::Internal("Pending pull lock poisoned.".to_string()))?;
            pending.insert(request_id.clone(), tx);
        }

        let mut payload = Map::new();
        payload.insert("requestId".to_string(), json!(request_id));
        let envelope = WireEnvelope::new(
            request_id.clone(),
            EVENT_CLIPBOARD_PULL_REQ,
            self.clock.now_ms(),
            payload,
        );

        if !server.send_to_client(&target_id, &envelope).await {
            if let Ok(mut pending) = self.pending_pulls.lock() {
                pending.remove(&request_id);
            }
            return Err(AppError::Network(
                "Selected device is not currently connected.".to_string(),
            ));
        }

        match tokio::time::timeout(self.pull_timeout, rx).await {
            Ok(Ok(result)) => result,
            Ok(Err(_)) => Err(AppError::Network(
                "Clipboard pull was interrupted.".to_string(),
            )),
            Err(_) => {
                if let Ok(mut pending) = self.pending_pulls.lock() {
                    pending.remove(&request_id);
                }
                Err(AppError::Network(
                    "Timed out waiting for peer clipboard.".to_string(),
                ))
            }
        }
    }

    pub async fn send_url(&self, url: &str, target: BeamTarget) -> AppResult<ClipboardBeamItem> {
        let normalized = parse_valid_http_url(url).ok_or_else(|| {
            AppError::Validation("Enter a valid http:// or https:// URL.".to_string())
        })?;
        let hash = ClipboardLoopGuard::compute_sha256(&normalized);

        let mut payload = Map::new();
        payload.insert("url".to_string(), json!(normalized));
        let envelope = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_URL_OPEN,
            self.clock.now_ms(),
            payload,
        );
        let _ = envelope.encode()?;

        self.send_beam_envelope(envelope, target, BeamItemKind::Url, normalized, hash, false)
            .await
    }

    pub fn open_url_locally(&self, raw_url: &str) -> AppResult<()> {
        let valid_url = parse_valid_http_url(raw_url).ok_or_else(|| {
            AppError::Validation("Blocked unsafe or invalid URL scheme.".to_string())
        })?;
        let launcher = self
            .url_launcher
            .read()
            .map_err(|_| AppError::Platform("URL launcher lock poisoned.".to_string()))?
            .clone();
        launcher.open_external_url(&valid_url)
    }

    pub fn set_auto_sync_for_peer(&self, peer_device_id: &str, enabled: bool) -> AppResult<()> {
        let trimmed = peer_device_id.trim();
        if trimmed.is_empty() {
            return Err(AppError::Validation(
                "Invalid device identifier.".to_string(),
            ));
        }

        let mut next_ids = self
            .auto_sync_peer_ids
            .lock()
            .map_err(|_| AppError::Internal("Auto-sync state lock poisoned.".to_string()))?
            .clone();

        if enabled {
            // Prime current local clipboard hash BEFORE enabling Auto-Sync so
            // pre-existing text is never blasted immediately.
            self.prime_local_clipboard_hash();
            next_ids.insert(trimmed.to_string());
        } else {
            next_ids.remove(trimmed);
        }

        self.peer_ctx.save_auto_sync_peer_ids(next_ids.clone())?;
        if let Ok(mut guard) = self.auto_sync_peer_ids.lock() {
            *guard = next_ids;
        }
        self.emit_snapshot();
        Ok(())
    }

    pub fn clear_history(&self) {
        if let Ok(mut guard) = self.history.lock() {
            guard.clear();
        }
        self.emit_snapshot();
    }

    /// Dispatches incoming Phase 2 WSS control envelopes from connected peers.
    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        match envelope.event_type.as_str() {
            EVENT_CLIPBOARD_PUSH => self.handle_incoming_push(peer_device_id, envelope),
            EVENT_CLIPBOARD_PULL_REQ => {
                self.handle_incoming_pull_req(peer_device_id, envelope)
                    .await;
            }
            EVENT_CLIPBOARD_PULL_RES => self.handle_incoming_pull_res(peer_device_id, envelope),
            EVENT_CLIPBOARD_IMAGE_PULL_RES => self.handle_incoming_image_pull_res(envelope),
            EVENT_URL_OPEN => self.handle_incoming_url_open(peer_device_id, envelope),
            _ => {}
        }
    }

    fn handle_incoming_image_pull_res(&self, envelope: WireEnvelope) {
        let Some(request_id) = envelope
            .payload
            .get("requestId")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
        else {
            return;
        };
        let sender = self
            .pending_pulls
            .lock()
            .ok()
            .and_then(|mut map| map.remove(request_id));
        let Some(tx) = sender else {
            return;
        };
        let err_msg = envelope
            .payload
            .get("error")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or("Peer clipboard has no image.");
        let _ = tx.send(Err(AppError::Validation(err_msg.to_string())));
    }

    /// Polls the local OS clipboard once and pushes changes strictly to online
    /// peers with Auto-Sync enabled. Uses Win32 `GetClipboardSequenceNumber()` as a fast path.
    pub async fn poll_clipboard_for_auto_sync(&self) {
        let targets = self.enabled_online_targets();
        if targets.is_empty() {
            return;
        }

        if let Some(seq) = self.clipboard.clipboard_sequence_number() {
            let unchanged = self.last_clipboard_seq.lock().ok().is_some_and(|mut g| {
                if *g == Some(seq) {
                    true
                } else {
                    *g = Some(seq);
                    false
                }
            });
            if unchanged {
                return;
            }
        }

        let mut sent_text = false;
        if let Ok(Some(raw_text)) = self.clipboard.read_text() {
            if !raw_text.trim().is_empty() {
                let hash = ClipboardLoopGuard::compute_sha256(&raw_text);
                let should_suppress = self
                    .loop_guard
                    .lock()
                    .map(|mut g| g.should_suppress_auto_sync(&hash))
                    .unwrap_or(true);
                if !should_suppress {
                    if let Some(server) = self.server.read().await.clone() {
                        let mut payload = Map::new();
                        payload.insert("text".to_string(), json!(raw_text));
                        payload.insert("sha256".to_string(), json!(hash));
                        payload.insert("autoSync".to_string(), json!(true));
                        let envelope = WireEnvelope::new(
                            Uuid::new_v4().to_string(),
                            EVENT_CLIPBOARD_PUSH,
                            self.clock.now_ms(),
                            payload,
                        );
                        if envelope.encode().is_ok() {
                            let mut sent_count = 0usize;
                            let mut last_peer_id = String::new();
                            for peer_id in &targets {
                                if server.send_to_client(peer_id, &envelope).await {
                                    sent_count += 1;
                                    last_peer_id = peer_id.clone();
                                }
                            }
                            if sent_count > 0 {
                                sent_text = true;
                                if let Ok(mut guard) = self.loop_guard.lock() {
                                    guard.record_outbound_sent(&hash);
                                }
                                let is_broadcast = sent_count > 1;
                                let peer_name = if is_broadcast {
                                    format!("{sent_count} Auto-Sync Devices")
                                } else {
                                    self.peer_ctx
                                        .resolve_peer_name(&last_peer_id)
                                        .unwrap_or_else(|| last_peer_id.clone())
                                };
                                self.prepend_history(ClipboardBeamItem {
                                    id: envelope.id,
                                    kind: BeamItemKind::Text,
                                    direction: BeamDirection::Outgoing,
                                    content: raw_text,
                                    sha256: hash,
                                    peer_device_id: if is_broadcast {
                                        "broadcast".to_string()
                                    } else {
                                        last_peer_id
                                    },
                                    peer_device_name: peer_name,
                                    timestamp_ms: self.clock.now_ms(),
                                    is_auto_sync: true,
                                    is_broadcast,
                                    recipient_count: sent_count,
                                    image_id: None,
                                    image_width: None,
                                    image_height: None,
                                    image_size_bytes: None,
                                    thumbnail_base64: None,
                                });
                            }
                        }
                    }
                }
            }
        }

        if sent_text {
            return;
        }

        if let Ok(Some(img)) = self.clipboard.read_image_png() {
            let hash = ClipboardLoopGuard::compute_sha256_bytes(&img.png_bytes);
            let should_suppress = self
                .loop_guard
                .lock()
                .map(|mut g| g.should_suppress_auto_sync(&hash))
                .unwrap_or(true);
            if should_suppress {
                return;
            }
            let Some(server) = self.server.read().await.clone() else {
                return;
            };
            let image_id = Uuid::new_v4().to_string();
            self.store_cached_image(image_id.clone(), hash.clone(), img.clone());
            let mut payload = Map::new();
            payload.insert("imageId".to_string(), json!(image_id));
            payload.insert("sha256".to_string(), json!(hash));
            payload.insert("width".to_string(), json!(img.width));
            payload.insert("height".to_string(), json!(img.height));
            payload.insert("sizeBytes".to_string(), json!(img.png_bytes.len()));
            payload.insert("autoSync".to_string(), json!(true));
            let envelope = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_CLIPBOARD_IMAGE_READY,
                self.clock.now_ms(),
                payload,
            );
            let mut sent_count = 0usize;
            let mut last_peer_id = String::new();
            for peer_id in &targets {
                if server.send_to_client(peer_id, &envelope).await {
                    sent_count += 1;
                    last_peer_id = peer_id.clone();
                }
            }
            if sent_count > 0 {
                if let Ok(mut guard) = self.loop_guard.lock() {
                    guard.record_outbound_sent(&hash);
                }
                let is_broadcast = sent_count > 1;
                let peer_name = if is_broadcast {
                    format!("{sent_count} Auto-Sync Devices")
                } else {
                    self.peer_ctx
                        .resolve_peer_name(&last_peer_id)
                        .unwrap_or_else(|| last_peer_id.clone())
                };
                self.prepend_history(ClipboardBeamItem {
                    id: envelope.id,
                    kind: BeamItemKind::Image,
                    direction: BeamDirection::Outgoing,
                    content: format!("PNG {}x{}", img.width, img.height),
                    sha256: hash,
                    peer_device_id: if is_broadcast {
                        "broadcast".to_string()
                    } else {
                        last_peer_id
                    },
                    peer_device_name: peer_name,
                    timestamp_ms: self.clock.now_ms(),
                    is_auto_sync: true,
                    is_broadcast,
                    recipient_count: sent_count,
                    image_id: Some(image_id),
                    image_width: Some(img.width),
                    image_height: Some(img.height),
                    image_size_bytes: Some(img.png_bytes.len()),
                    thumbnail_base64: encode_png_thumbnail_base64(&img.png_bytes, 360),
                });
            }
        }
    }

    async fn send_beam_envelope(
        &self,
        envelope: WireEnvelope,
        target: BeamTarget,
        kind: BeamItemKind,
        content: String,
        sha256: String,
        is_auto_sync: bool,
    ) -> AppResult<ClipboardBeamItem> {
        let server = self
            .server
            .read()
            .await
            .clone()
            .ok_or_else(|| AppError::Network("LanBeam server is not running.".to_string()))?;

        match target {
            BeamTarget::AllOnline => {
                let sent_count = server.broadcast_to_connected_clients(&envelope).await;
                if sent_count == 0 {
                    return Err(AppError::Network(
                        "No online paired devices available.".to_string(),
                    ));
                }
                if kind == BeamItemKind::Text || kind == BeamItemKind::Image {
                    if let Ok(mut guard) = self.loop_guard.lock() {
                        guard.record_outbound_sent(&sha256);
                    }
                }
                let item = ClipboardBeamItem {
                    id: envelope.id,
                    kind,
                    direction: BeamDirection::Outgoing,
                    content,
                    sha256,
                    peer_device_id: "broadcast".to_string(),
                    peer_device_name: format!("All Online ({sent_count})"),
                    timestamp_ms: self.clock.now_ms(),
                    is_auto_sync,
                    is_broadcast: true,
                    recipient_count: sent_count,
                    image_id: None,
                    image_width: None,
                    image_height: None,
                    image_size_bytes: None,
                    thumbnail_base64: None,
                };
                self.prepend_history(item.clone());
                Ok(item)
            }
            BeamTarget::Active { device_id } => {
                let target_id = self
                    .resolve_single_target_id(device_id.as_deref())
                    .ok_or_else(|| {
                        AppError::Network("No online paired device selected.".to_string())
                    })?;
                if !server.send_to_client(&target_id, &envelope).await {
                    return Err(AppError::Network(
                        "Selected device is not currently connected.".to_string(),
                    ));
                }
                if kind == BeamItemKind::Text || kind == BeamItemKind::Image {
                    if let Ok(mut guard) = self.loop_guard.lock() {
                        guard.record_outbound_sent(&sha256);
                    }
                }
                let peer_name = self
                    .peer_ctx
                    .resolve_peer_name(&target_id)
                    .unwrap_or_else(|| target_id.clone());
                let item = ClipboardBeamItem {
                    id: envelope.id,
                    kind,
                    direction: BeamDirection::Outgoing,
                    content,
                    sha256,
                    peer_device_id: target_id,
                    peer_device_name: peer_name,
                    timestamp_ms: self.clock.now_ms(),
                    is_auto_sync,
                    is_broadcast: false,
                    recipient_count: 1,
                    image_id: None,
                    image_width: None,
                    image_height: None,
                    image_size_bytes: None,
                    thumbnail_base64: None,
                };
                self.prepend_history(item.clone());
                Ok(item)
            }
        }
    }

    fn handle_incoming_push(&self, peer_device_id: String, envelope: WireEnvelope) {
        let Some(raw_text) = envelope.payload.get("text").and_then(|v| v.as_str()) else {
            return;
        };
        if raw_text.trim().is_empty() {
            return;
        }
        let computed = ClipboardLoopGuard::compute_sha256(raw_text);
        let claimed = envelope.payload.get("sha256").and_then(|v| v.as_str());
        if !has_valid_sha256(claimed, &computed) {
            return;
        }

        let is_auto_sync = envelope
            .payload
            .get("autoSync")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);

        // Record hash BEFORE writing OS clipboard to suppress echo loops.
        if let Ok(mut guard) = self.loop_guard.lock() {
            guard.record_remote_received(&computed);
        }
        let _ = self.clipboard.write_text(raw_text);
        if let Some(seq) = self.clipboard.clipboard_sequence_number() {
            if let Ok(mut g) = self.last_clipboard_seq.lock() {
                *g = Some(seq);
            }
        }

        let peer_name = self
            .peer_ctx
            .resolve_peer_name(&peer_device_id)
            .unwrap_or_else(|| peer_device_id.clone());

        self.prepend_history(ClipboardBeamItem {
            id: envelope.id,
            kind: BeamItemKind::Text,
            direction: BeamDirection::Incoming,
            content: raw_text.to_string(),
            sha256: computed,
            peer_device_id,
            peer_device_name: peer_name,
            timestamp_ms: self.clock.now_ms(),
            is_auto_sync,
            is_broadcast: false,
            recipient_count: 1,
            image_id: None,
            image_width: None,
            image_height: None,
            image_size_bytes: None,
            thumbnail_base64: None,
        });
    }

    async fn handle_incoming_pull_req(&self, peer_device_id: String, envelope: WireEnvelope) {
        let Some(server) = self.server.read().await.clone() else {
            return;
        };
        let request_id = envelope
            .payload
            .get("requestId")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
            .unwrap_or(&envelope.id)
            .to_string();

        let text_opt = match self.clipboard.read_text() {
            Ok(opt) => opt,
            Err(_) => {
                let mut payload = Map::new();
                payload.insert("requestId".to_string(), json!(request_id));
                payload.insert(
                    "error".to_string(),
                    json!("Unable to read clipboard on peer."),
                );
                let res = WireEnvelope::new(
                    Uuid::new_v4().to_string(),
                    EVENT_CLIPBOARD_PULL_RES,
                    self.clock.now_ms(),
                    payload,
                );
                let _ = server.send_to_client(&peer_device_id, &res).await;
                return;
            }
        };

        let Some(text) = text_opt.filter(|t| !t.trim().is_empty()) else {
            let mut payload = Map::new();
            payload.insert("requestId".to_string(), json!(request_id));
            payload.insert("empty".to_string(), json!(true));
            let res = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_CLIPBOARD_PULL_RES,
                self.clock.now_ms(),
                payload,
            );
            let _ = server.send_to_client(&peer_device_id, &res).await;
            return;
        };

        let hash = ClipboardLoopGuard::compute_sha256(&text);
        let mut payload = Map::new();
        payload.insert("requestId".to_string(), json!(request_id));
        payload.insert("text".to_string(), json!(text));
        payload.insert("sha256".to_string(), json!(hash));
        payload.insert("empty".to_string(), json!(false));

        let res = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_CLIPBOARD_PULL_RES,
            self.clock.now_ms(),
            payload,
        );
        if res.encode().is_err() {
            let mut err_payload = Map::new();
            err_payload.insert("requestId".to_string(), json!(request_id));
            err_payload.insert(
                "error".to_string(),
                json!("Peer clipboard exceeds maximum 64 KB frame limit."),
            );
            let err_res = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_CLIPBOARD_PULL_RES,
                self.clock.now_ms(),
                err_payload,
            );
            let _ = server.send_to_client(&peer_device_id, &err_res).await;
            return;
        }

        let _ = server.send_to_client(&peer_device_id, &res).await;
    }

    fn handle_incoming_pull_res(&self, peer_device_id: String, envelope: WireEnvelope) {
        let Some(request_id) = envelope
            .payload
            .get("requestId")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
        else {
            return;
        };

        let sender = self
            .pending_pulls
            .lock()
            .ok()
            .and_then(|mut map| map.remove(request_id));
        let Some(tx) = sender else {
            return;
        };

        if let Some(err_msg) = envelope
            .payload
            .get("error")
            .and_then(|v| v.as_str())
            .filter(|s| !s.is_empty())
        {
            let _ = tx.send(Err(AppError::Validation(err_msg.to_string())));
            return;
        }

        if envelope
            .payload
            .get("empty")
            .and_then(|v| v.as_bool())
            .unwrap_or(false)
        {
            let _ = tx.send(Err(AppError::Validation(
                "Peer clipboard is empty.".to_string(),
            )));
            return;
        }

        let Some(text) = envelope
            .payload
            .get("text")
            .and_then(|v| v.as_str())
            .filter(|t| !t.trim().is_empty())
        else {
            let _ = tx.send(Err(AppError::Validation(
                "Peer clipboard is empty.".to_string(),
            )));
            return;
        };

        let computed = ClipboardLoopGuard::compute_sha256(text);
        let claimed = envelope.payload.get("sha256").and_then(|v| v.as_str());
        if !has_valid_sha256(claimed, &computed) {
            let _ = tx.send(Err(AppError::Validation(
                "Clipboard integrity check failed.".to_string(),
            )));
            return;
        }

        if let Ok(mut guard) = self.loop_guard.lock() {
            guard.record_remote_received(&computed);
        }
        let _ = self.clipboard.write_text(text);
        if let Some(seq) = self.clipboard.clipboard_sequence_number() {
            if let Ok(mut g) = self.last_clipboard_seq.lock() {
                *g = Some(seq);
            }
        }

        let peer_name = self
            .peer_ctx
            .resolve_peer_name(&peer_device_id)
            .unwrap_or_else(|| peer_device_id.clone());

        let item = ClipboardBeamItem {
            id: envelope.id,
            kind: BeamItemKind::Text,
            direction: BeamDirection::Incoming,
            content: text.to_string(),
            sha256: computed,
            peer_device_id,
            peer_device_name: peer_name,
            timestamp_ms: self.clock.now_ms(),
            is_auto_sync: false,
            is_broadcast: false,
            recipient_count: 1,
            image_id: None,
            image_width: None,
            image_height: None,
            image_size_bytes: None,
            thumbnail_base64: None,
        };
        self.prepend_history(item.clone());
        let _ = tx.send(Ok(item));
    }

    fn handle_incoming_url_open(&self, peer_device_id: String, envelope: WireEnvelope) {
        let Some(raw_url) = envelope.payload.get("url").and_then(|v| v.as_str()) else {
            return;
        };
        let Some(valid_url) = parse_valid_http_url(raw_url) else {
            return;
        };

        let hash = ClipboardLoopGuard::compute_sha256(&valid_url);
        let peer_name = self
            .peer_ctx
            .resolve_peer_name(&peer_device_id)
            .unwrap_or_else(|| peer_device_id.clone());

        self.prepend_history(ClipboardBeamItem {
            id: envelope.id,
            kind: BeamItemKind::Url,
            direction: BeamDirection::Incoming,
            content: valid_url.clone(),
            sha256: hash,
            peer_device_id,
            peer_device_name: peer_name,
            timestamp_ms: self.clock.now_ms(),
            is_auto_sync: false,
            is_broadcast: false,
            recipient_count: 1,
            image_id: None,
            image_width: None,
            image_height: None,
            image_size_bytes: None,
            thumbnail_base64: None,
        });

        let _ = self.open_url_locally(&valid_url);
    }

    fn prime_local_clipboard_hash(&self) {
        if let Some(seq) = self.clipboard.clipboard_sequence_number() {
            if let Ok(mut g) = self.last_clipboard_seq.lock() {
                *g = Some(seq);
            }
        }
        if let Ok(Some(text)) = self.clipboard.read_text() {
            if !text.trim().is_empty() {
                let hash = ClipboardLoopGuard::compute_sha256(&text);
                if let Ok(mut guard) = self.loop_guard.lock() {
                    guard.mark_local_observed(&hash);
                }
            }
        }
        if let Ok(Some(img)) = self.clipboard.read_image_png() {
            let hash = ClipboardLoopGuard::compute_sha256_bytes(&img.png_bytes);
            if let Ok(mut guard) = self.loop_guard.lock() {
                guard.mark_local_observed(&hash);
            }
        }
    }

    fn enabled_online_targets(&self) -> Vec<String> {
        let enabled = match self.auto_sync_peer_ids.lock() {
            Ok(g) => g.clone(),
            Err(_) => return Vec::new(),
        };
        if enabled.is_empty() {
            return Vec::new();
        }
        self.peer_ctx
            .online_peer_ids()
            .into_iter()
            .filter(|id| enabled.contains(id))
            .collect()
    }

    fn resolve_single_target_id(&self, override_id: Option<&str>) -> Option<String> {
        let online = self.peer_ctx.online_peer_ids();
        if let Some(id) = override_id.map(str::trim).filter(|s| !s.is_empty()) {
            return online.iter().any(|p| p == id).then(|| id.to_string());
        }
        if let Some(active) = self.peer_ctx.active_target_peer_id() {
            if online.iter().any(|p| p == &active) {
                return Some(active);
            }
        }
        online.into_iter().next()
    }

    fn prepend_history(&self, item: ClipboardBeamItem) {
        if let Ok(mut guard) = self.history.lock() {
            guard.insert(0, item);
            if guard.len() > MAX_CLIPBOARD_HISTORY_ITEMS {
                guard.truncate(MAX_CLIPBOARD_HISTORY_ITEMS);
            }
        }
        self.emit_snapshot();
    }

    fn emit_snapshot(&self) {
        let history = self.history.lock().map(|g| g.clone()).unwrap_or_default();
        let mut auto_sync_peer_ids: Vec<String> = self
            .auto_sync_peer_ids
            .lock()
            .map(|g| g.iter().cloned().collect())
            .unwrap_or_default();
        auto_sync_peer_ids.sort();
        let _ = self.snapshot_tx.send(ClipboardSnapshot {
            history,
            auto_sync_peer_ids,
        });
    }
}

fn has_valid_sha256(claimed: Option<&str>, computed: &str) -> bool {
    let Some(raw) = claimed else {
        return false;
    };
    let normalized = raw.to_ascii_lowercase();
    is_valid_sha256_hex(&normalized) && constant_time_eq(computed, &normalized)
}

impl ClipboardImageHandler for ClipboardService {
    fn ingest_incoming_image(
        &self,
        peer_device_id: &str,
        png_bytes: Vec<u8>,
        claimed_sha256: Option<&str>,
        request_id: Option<&str>,
        auto_sync: bool,
    ) -> AppResult<ClipboardBeamItem> {
        let (width, height) = validate_and_inspect_png(&png_bytes)?;
        let computed = ClipboardLoopGuard::compute_sha256_bytes(&png_bytes);
        if let Some(claimed) = claimed_sha256.filter(|s| !s.is_empty()) {
            let normalized = claimed.to_ascii_lowercase();
            if !is_valid_sha256_hex(&normalized) || !constant_time_eq(&computed, &normalized) {
                return Err(AppError::Validation(
                    "Clipboard image SHA-256 mismatch.".to_string(),
                ));
            }
        }

        // Record hash BEFORE writing OS clipboard to suppress echo loops.
        if let Ok(mut guard) = self.loop_guard.lock() {
            guard.record_remote_received(&computed);
        }
        self.clipboard.write_image_png(&png_bytes)?;
        if let Some(seq) = self.clipboard.clipboard_sequence_number() {
            if let Ok(mut g) = self.last_clipboard_seq.lock() {
                *g = Some(seq);
            }
        }

        let image_id = Uuid::new_v4().to_string();
        let size_bytes = png_bytes.len();
        let thumb_b64 = encode_png_thumbnail_base64(&png_bytes, 360);
        self.store_cached_image(
            image_id.clone(),
            computed.clone(),
            ClipboardImageData {
                png_bytes,
                width,
                height,
            },
        );

        let peer_name = self
            .peer_ctx
            .resolve_peer_name(peer_device_id)
            .unwrap_or_else(|| peer_device_id.to_string());

        let item = ClipboardBeamItem {
            id: Uuid::new_v4().to_string(),
            kind: BeamItemKind::Image,
            direction: BeamDirection::Incoming,
            content: format!("PNG {width}x{height}"),
            sha256: computed,
            peer_device_id: peer_device_id.to_string(),
            peer_device_name: peer_name,
            timestamp_ms: self.clock.now_ms(),
            is_auto_sync: auto_sync,
            is_broadcast: false,
            recipient_count: 1,
            image_id: Some(image_id),
            image_width: Some(width),
            image_height: Some(height),
            image_size_bytes: Some(size_bytes),
            thumbnail_base64: thumb_b64,
        };
        self.prepend_history(item.clone());

        if let Some(req_id) = request_id.map(str::trim).filter(|s| !s.is_empty()) {
            if let Ok(mut pending) = self.pending_pulls.lock() {
                if let Some(tx) = pending.remove(req_id) {
                    let _ = tx.send(Ok(item.clone()));
                }
            }
        }
        Ok(item)
    }

    fn capture_current_image(&self) -> AppResult<Option<(String, String, ClipboardImageData)>> {
        let Some(img) = self.clipboard.read_image_png()? else {
            return Ok(None);
        };
        let sha = ClipboardLoopGuard::compute_sha256_bytes(&img.png_bytes);
        let id = Uuid::new_v4().to_string();
        self.store_cached_image(id.clone(), sha.clone(), img.clone());
        Ok(Some((id, sha, img)))
    }

    fn lookup_cached_image(&self, image_id: &str) -> Option<ClipboardImageData> {
        self.image_cache.lock().ok().and_then(|c| {
            c.iter()
                .find(|(id, _, _)| id == image_id)
                .map(|(_, _, d)| d.clone())
        })
    }
}
