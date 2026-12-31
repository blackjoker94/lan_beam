use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex as StdMutex};

use serde_json::{json, Map, Value};
use tokio::sync::{watch, RwLock};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::file_stream_routes::{FileTransferBridge, ServerTransferProgressEvent};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::network::mesh_http_stream::{
    stream_download_file_from_peer, stream_upload_file_to_peer,
};
use crate::core::platform::file_transfer_win::{
    infer_mime_type_from_name, FileTransferPlatform, PickedFileItem,
};
use crate::core::protocol::constants::{
    EVENT_TRANSFER_ACCEPT, EVENT_TRANSFER_CANCEL, EVENT_TRANSFER_OFFER, EVENT_TRANSFER_PROGRESS,
    EVENT_TRANSFER_RESUME_ACK, EVENT_TRANSFER_RESUME_REQ,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::hmac_verifier::generate_nonce;
use crate::core::security::path_sanitizer::{sanitize_file_name, sanitize_relative_path};
use crate::domain::entities::{
    BeamTarget, IncomingTransferOffer, OfferedFileMeta, StoredTrustedDevice, TransferDirection,
    TransferItem, TransferSnapshot, TransferStatus,
};

const MAX_HISTORY_ITEMS: usize = 100;
type PendingOutboundUpload = (String, String, PathBuf, u64);

/// Resolves an outbound PC↔PC peer record + local device ID when streaming files
/// directly as an HTTP/1.1 pinned-TLS client.
pub trait OutboundTransferPeerLookup: Send + Sync {
    fn lookup_outbound_peer(&self, device_id: &str) -> Option<(StoredTrustedDevice, String)>;
}

/// Callback fired when an incoming transfer scoped to an authorized `backupRuleId`
/// completes with a verified SHA-256 digest.
pub trait BackupTransferCompletionHook: Send + Sync {
    fn on_backup_file_completed(
        &self,
        rule_id: String,
        peer_device_id: String,
        file_name: String,
        sha256: String,
    );
}

/// Narrow context trait decoupling `TransferService` from `HubService`.
pub trait TransferPeerContext: Send + Sync {
    fn online_peer_ids(&self) -> Vec<String>;
    fn active_target_peer_id(&self) -> Option<String>;
    fn resolve_peer_name(&self, device_id: &str) -> Option<String>;
    fn load_download_directory(&self) -> Option<String>;
    fn save_download_directory(&self, dir: String) -> AppResult<()>;
}

struct TransferState {
    download_directory: PathBuf,
    pending_offers: Vec<IncomingTransferOffer>,
    items: Vec<TransferItem>,
    speed_samples: HashMap<String, (i64, u64, f64)>,
    authorized_backup_dirs: HashMap<(String, String), PathBuf>,
    transfer_backup_rules: HashMap<String, String>,
    outbound_tokens: HashMap<String, CancellationToken>,
    outbound_sources: HashMap<String, (PathBuf, String, Option<String>, u64, String)>,
}

/// Domain service orchestrating Phase 3 zero-RAM file/photo/APK transfers and
/// Phase 8 outbound PC↔PC streaming & authorized auto-backup ingestion.
pub struct TransferService {
    platform: Arc<dyn FileTransferPlatform>,
    clock: Arc<dyn Clock>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn TransferPeerContext>,
    bridge: Arc<FileTransferBridge>,
    state: Arc<StdMutex<TransferState>>,
    outbound_lookup: std::sync::RwLock<Option<Arc<dyn OutboundTransferPeerLookup>>>,
    backup_hook: std::sync::RwLock<Option<Arc<dyn BackupTransferCompletionHook>>>,
    snapshot_tx: watch::Sender<TransferSnapshot>,
    snapshot_rx: watch::Receiver<TransferSnapshot>,
}

impl TransferService {
    pub fn new(
        platform: Arc<dyn FileTransferPlatform>,
        clock: Arc<dyn Clock>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn TransferPeerContext>,
    ) -> Self {
        let initial_dir = platform
            .default_download_directory()
            .unwrap_or_else(|_| std::env::temp_dir().join("LanBeam"));
        let bridge = Arc::new(FileTransferBridge::new());
        let initial_snap = TransferSnapshot {
            download_directory: initial_dir.to_string_lossy().to_string(),
            pending_offers: Vec::new(),
            items: Vec::new(),
            active_count: 0,
            total_speed_bytes_per_sec: 0.0,
        };
        let (snapshot_tx, snapshot_rx) = watch::channel(initial_snap);

        Self {
            platform,
            clock,
            server,
            peer_ctx,
            bridge,
            state: Arc::new(StdMutex::new(TransferState {
                download_directory: initial_dir,
                pending_offers: Vec::new(),
                items: Vec::new(),
                speed_samples: HashMap::new(),
                authorized_backup_dirs: HashMap::new(),
                transfer_backup_rules: HashMap::new(),
                outbound_tokens: HashMap::new(),
                outbound_sources: HashMap::new(),
            })),
            outbound_lookup: std::sync::RwLock::new(None),
            backup_hook: std::sync::RwLock::new(None),
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn set_outbound_peer_lookup(&self, lookup: Arc<dyn OutboundTransferPeerLookup>) {
        if let Ok(mut guard) = self.outbound_lookup.write() {
            *guard = Some(lookup);
        }
    }

    pub fn set_backup_completion_hook(&self, hook: Arc<dyn BackupTransferCompletionHook>) {
        if let Ok(mut guard) = self.backup_hook.write() {
            *guard = Some(hook);
        }
    }

    pub fn register_authorized_backup_dir(
        &self,
        rule_id: String,
        peer_device_id: String,
        dest_dir: PathBuf,
    ) {
        if rule_id.trim().is_empty() {
            return;
        }
        if let Ok(mut guard) = self.state.lock() {
            guard
                .authorized_backup_dirs
                .insert((peer_device_id, rule_id), dest_dir);
        }
    }

    pub fn revoke_authorized_backup_dirs_for_peer(&self, peer_device_id: &str) {
        if let Ok(mut guard) = self.state.lock() {
            guard
                .authorized_backup_dirs
                .retain(|(pid, _), _| pid != peer_device_id);
        }
    }

    pub fn bridge(&self) -> Arc<FileTransferBridge> {
        Arc::clone(&self.bridge)
    }

    pub fn subscribe(&self) -> watch::Receiver<TransferSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> TransferSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    /// Loads persisted download directory from the vault (falling back to default).
    pub fn initialize(&self) -> AppResult<()> {
        let resolved = match self.peer_ctx.load_download_directory() {
            Some(saved) if !saved.trim().is_empty() => {
                let p = PathBuf::from(saved.trim());
                if self.platform.ensure_directory(&p).is_ok() {
                    p
                } else {
                    self.platform.default_download_directory()?
                }
            }
            _ => self.platform.default_download_directory()?,
        };

        let snapshot = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
            guard.download_directory = resolved;
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snapshot);
        Ok(())
    }

    /// Subscribes to `FileTransferBridge` streaming progress/completion events.
    pub fn start_bridge_listener(self: &Arc<Self>, cancel_token: CancellationToken) {
        let svc = Arc::clone(self);
        let mut rx = self.bridge.subscribe();
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    event = rx.recv() => {
                        match event {
                            Ok(ev) => svc.apply_bridge_event(ev).await,
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                        }
                    }
                }
            }
        });
    }

    /// Opens native Win32 multi-file picker off the async runtime thread and sends.
    pub async fn pick_and_send_files(&self, target: BeamTarget) -> AppResult<usize> {
        let platform = Arc::clone(&self.platform);
        let files = tokio::task::spawn_blocking(move || platform.pick_files())
            .await
            .map_err(|e| AppError::Platform(format!("File picker task failed: {e}")))??;
        if files.is_empty() {
            return Ok(0);
        }
        self.send_picked_files(files, target).await
    }

    /// Opens native Win32 folder picker off the async runtime thread and sends all files inside.
    pub async fn pick_and_send_folder(&self, target: BeamTarget) -> AppResult<usize> {
        let platform = Arc::clone(&self.platform);
        let files = tokio::task::spawn_blocking(move || platform.pick_folder_files())
            .await
            .map_err(|e| AppError::Platform(format!("Folder picker task failed: {e}")))??;
        if files.is_empty() {
            return Ok(0);
        }
        self.send_picked_files(files, target).await
    }

    /// Sends explicit drag-and-dropped file or directory paths.
    pub async fn send_file_paths(
        &self,
        paths: Vec<String>,
        target: BeamTarget,
    ) -> AppResult<usize> {
        self.send_file_paths_with_rule(paths, target, None).await
    }

    /// Sends explicit file or directory paths, optionally tagging the offer with
    /// an authorized `backupRuleId` for zero-touch incremental backups.
    pub async fn send_file_paths_with_rule(
        &self,
        paths: Vec<String>,
        target: BeamTarget,
        backup_rule_id: Option<String>,
    ) -> AppResult<usize> {
        if paths.is_empty() {
            return Err(AppError::Validation("No files selected.".into()));
        }
        let path_bufs: Vec<PathBuf> = paths
            .into_iter()
            .map(|p| p.trim().to_string())
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
            .collect();
        if path_bufs.is_empty() {
            return Err(AppError::Validation("No valid file paths provided.".into()));
        }
        let platform = Arc::clone(&self.platform);
        let files = tokio::task::spawn_blocking(move || platform.resolve_paths(&path_bufs))
            .await
            .map_err(|e| AppError::Storage(format!("Failed to inspect dropped files: {e}")))??;
        if files.is_empty() {
            return Err(AppError::Validation(
                "Dropped folder contains no regular files.".into(),
            ));
        }
        self.send_picked_files_with_rule(files, target, backup_rule_id)
            .await
    }

    async fn send_picked_files(
        &self,
        files: Vec<PickedFileItem>,
        target: BeamTarget,
    ) -> AppResult<usize> {
        self.send_picked_files_with_rule(files, target, None).await
    }

    async fn send_picked_files_with_rule(
        &self,
        files: Vec<PickedFileItem>,
        target: BeamTarget,
        backup_rule_id: Option<String>,
    ) -> AppResult<usize> {
        let recipients = self.resolve_recipients(&target)?;
        let server = self
            .server
            .read()
            .await
            .clone()
            .ok_or_else(|| AppError::Network("LanBeam server is not running.".into()))?;
        let now_ms = self.clock.now_ms();
        let mut total_sent_files = 0usize;
        let mut new_items = Vec::new();

        for peer_id in recipients {
            let batch_id = Uuid::new_v4().to_string();
            let peer_name = self
                .peer_ctx
                .resolve_peer_name(&peer_id)
                .unwrap_or_else(|| peer_id.clone());
            let mut offered_json = Vec::with_capacity(files.len());

            for file in &files {
                let transfer_id = Uuid::new_v4().to_string();
                let ticket = generate_nonce(24);
                let _ = self
                    .bridge
                    .register_download_ticket(
                        ticket.clone(),
                        transfer_id.clone(),
                        peer_id.clone(),
                        file.path.clone(),
                        file.file_name.clone(),
                        file.size_bytes,
                        Some(file.mime_type.clone()),
                    )
                    .await;

                let mut meta_json = json!({
                    "transferId": transfer_id,
                    "fileName": file.file_name,
                    "sizeBytes": file.size_bytes,
                    "mimeType": file.mime_type,
                    "downloadTicket": ticket,
                });
                if let Some(rel) = &file.relative_path {
                    if let Some(map) = meta_json.as_object_mut() {
                        map.insert("relativePath".into(), json!(rel));
                    }
                }
                offered_json.push(meta_json);

                new_items.push(TransferItem {
                    transfer_id,
                    batch_id: batch_id.clone(),
                    direction: TransferDirection::Outgoing,
                    status: TransferStatus::AwaitingAccept,
                    file_name: file.file_name.clone(),
                    relative_path: file.relative_path.clone(),
                    mime_type: file.mime_type.clone(),
                    peer_device_id: peer_id.clone(),
                    peer_device_name: peer_name.clone(),
                    bytes_transferred: 0,
                    total_bytes: file.size_bytes,
                    speed_bytes_per_sec: 0.0,
                    eta_seconds: None,
                    resumable: true,
                    saved_path: Some(file.path.to_string_lossy().to_string()),
                    sha256: None,
                    error_message: None,
                    created_at_ms: now_ms,
                    updated_at_ms: now_ms,
                });
                total_sent_files += 1;
            }

            let mut payload = Map::new();
            payload.insert("batchId".into(), json!(batch_id));
            payload.insert("direction".into(), json!("download"));
            payload.insert("files".into(), Value::Array(offered_json));
            if let Some(rule_id) = &backup_rule_id {
                payload.insert("backupRuleId".into(), json!(rule_id));
            }
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_TRANSFER_OFFER,
                now_ms,
                payload,
            );
            let _ = server.send_to_client(&peer_id, &env).await;
        }

        if !new_items.is_empty() {
            let snapshot = {
                let mut guard = self
                    .state
                    .lock()
                    .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
                for item in new_items.into_iter().rev() {
                    if let Some(src) = &item.saved_path {
                        guard.outbound_sources.insert(
                            item.transfer_id.clone(),
                            (
                                PathBuf::from(src),
                                item.file_name.clone(),
                                item.relative_path.clone(),
                                item.total_bytes,
                                item.mime_type.clone(),
                            ),
                        );
                    }
                    guard.items.insert(0, item);
                }
                trim_history(&mut guard.items);
                build_snapshot(&guard)
            };
            let _ = self.snapshot_tx.send(snapshot);
        }

        Ok(total_sent_files)
    }

    /// Accepts a pending incoming batch, authorizes upload slots, and sends `transfer.accept`.
    pub async fn accept_incoming_offer(&self, batch_id: &str) -> AppResult<()> {
        self.accept_incoming_offer_into_dir(batch_id, None, None)
            .await
    }

    async fn accept_incoming_offer_into_dir(
        &self,
        batch_id: &str,
        override_dir: Option<PathBuf>,
        backup_rule_id: Option<String>,
    ) -> AppResult<()> {
        let trimmed = batch_id.trim();
        let (offer, download_dir) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
            let idx = guard
                .pending_offers
                .iter()
                .position(|o| o.batch_id == trimmed)
                .ok_or_else(|| AppError::NotFound("Transfer offer not found.".into()))?;
            let offer = guard.pending_offers.remove(idx);
            let dir = override_dir.unwrap_or_else(|| guard.download_directory.clone());
            (offer, dir)
        };

        let _ = self.platform.ensure_directory(&download_dir);
        let now_ms = self.clock.now_ms();
        let mut accepted_ids = Vec::with_capacity(offer.files.len());
        let mut items_to_add = Vec::with_capacity(offer.files.len());
        let mut outbound_downloads: Vec<(OfferedFileMeta, String)> = Vec::new();

        for file in &offer.files {
            let safe_name =
                sanitize_file_name(&file.file_name).unwrap_or_else(|_| "received_file".to_string());
            let _ = self
                .bridge
                .authorize_upload_with_options(
                    file.transfer_id.clone(),
                    offer.peer_device_id.clone(),
                    safe_name.clone(),
                    file.relative_path.clone(),
                    file.size_bytes,
                    download_dir.clone(),
                    true,
                )
                .await;
            accepted_ids.push(file.transfer_id.clone());
            if let Some(ticket) = file.download_ticket.clone().filter(|t| !t.is_empty()) {
                outbound_downloads.push((file.clone(), ticket));
            }
            items_to_add.push(TransferItem {
                transfer_id: file.transfer_id.clone(),
                batch_id: offer.batch_id.clone(),
                direction: TransferDirection::Incoming,
                status: TransferStatus::Queued,
                file_name: safe_name,
                relative_path: file.relative_path.clone(),
                mime_type: if file.mime_type.is_empty() {
                    infer_mime_type_from_name(&file.file_name)
                } else {
                    file.mime_type.clone()
                },
                peer_device_id: offer.peer_device_id.clone(),
                peer_device_name: offer.peer_device_name.clone(),
                bytes_transferred: 0,
                total_bytes: file.size_bytes,
                speed_bytes_per_sec: 0.0,
                eta_seconds: None,
                resumable: true,
                saved_path: None,
                sha256: None,
                error_message: None,
                created_at_ms: now_ms,
                updated_at_ms: now_ms,
            });
        }

        let snapshot = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
            if let Some(rule_id) = &backup_rule_id {
                for id in &accepted_ids {
                    guard
                        .transfer_backup_rules
                        .insert(id.clone(), rule_id.clone());
                }
            }
            for item in items_to_add.into_iter().rev() {
                guard.items.insert(0, item);
            }
            trim_history(&mut guard.items);
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snapshot);

        if let Some(server) = self.server.read().await.clone() {
            let mut payload = Map::new();
            payload.insert("batchId".into(), json!(offer.batch_id));
            payload.insert("accepted".into(), json!(true));
            payload.insert("transferIds".into(), json!(accepted_ids));
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_TRANSFER_ACCEPT,
                now_ms,
                payload,
            );
            let _ = server.send_to_client(&offer.peer_device_id, &env).await;
        }

        // If peer is an outbound PC↔PC mesh node offering ticketed downloads, pull them directly.
        if !outbound_downloads.is_empty() {
            let lookup = self.outbound_lookup.read().ok().and_then(|g| g.clone());
            if let Some((peer, local_device_id)) =
                lookup.and_then(|l| l.lookup_outbound_peer(&offer.peer_device_id))
            {
                for (meta, ticket) in outbound_downloads {
                    self.spawn_outbound_download(
                        peer.clone(),
                        local_device_id.clone(),
                        meta,
                        ticket,
                        download_dir.clone(),
                    );
                }
            }
        }
        Ok(())
    }

    /// Declines a pending incoming batch and notifies the sender.
    pub async fn decline_incoming_offer(&self, batch_id: &str) -> AppResult<()> {
        let trimmed = batch_id.trim();
        let (offer, snapshot) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
            let idx = guard
                .pending_offers
                .iter()
                .position(|o| o.batch_id == trimmed)
                .ok_or_else(|| AppError::NotFound("Transfer offer not found.".into()))?;
            let offer = guard.pending_offers.remove(idx);
            let snap = build_snapshot(&guard);
            (offer, snap)
        };
        let _ = self.snapshot_tx.send(snapshot);

        if let Some(server) = self.server.read().await.clone() {
            let mut payload = Map::new();
            payload.insert("batchId".into(), json!(offer.batch_id));
            payload.insert("accepted".into(), json!(false));
            payload.insert("transferIds".into(), json!(Vec::<String>::new()));
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_TRANSFER_ACCEPT,
                self.clock.now_ms(),
                payload,
            );
            let _ = server.send_to_client(&offer.peer_device_id, &env).await;
        }
        Ok(())
    }

    /// Cancels an active or pending transfer item and notifies the peer.
    pub async fn cancel_transfer(&self, transfer_id: &str) -> AppResult<()> {
        let trimmed = transfer_id.trim();
        let _ = self.bridge.cancel_transfer(trimmed).await;
        let now_ms = self.clock.now_ms();

        let (peer_id, batch_id, snapshot) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
            if let Some(tok) = guard.outbound_tokens.remove(trimmed) {
                tok.cancel();
            }
            let mut peer = None;
            let mut batch = None;
            if let Some(item) = guard.items.iter_mut().find(|i| i.transfer_id == trimmed) {
                if !is_terminal(item.status) {
                    item.status = TransferStatus::Cancelled;
                    item.speed_bytes_per_sec = 0.0;
                    item.eta_seconds = None;
                    item.updated_at_ms = now_ms;
                    peer = Some(item.peer_device_id.clone());
                    batch = Some(item.batch_id.clone());
                }
            }
            guard.speed_samples.remove(trimmed);
            (peer, batch, build_snapshot(&guard))
        };
        let _ = self.snapshot_tx.send(snapshot);

        if let (Some(pid), Some(server)) = (peer_id, self.server.read().await.clone()) {
            let mut payload = Map::new();
            payload.insert("transferId".into(), json!(trimmed));
            payload.insert("fileId".into(), json!(trimmed));
            if let Some(bid) = batch_id {
                payload.insert("batchId".into(), json!(bid));
            }
            payload.insert("reason".into(), json!("Cancelled by user"));
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_TRANSFER_CANCEL,
                now_ms,
                payload,
            );
            let _ = server.send_to_client(&pid, &env).await;
        }
        Ok(())
    }

    /// Opens native Win32 folder picker to change the persistent download destination.
    pub async fn change_download_directory(&self) -> AppResult<String> {
        let current = self
            .state
            .lock()
            .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?
            .download_directory
            .clone();
        let platform = Arc::clone(&self.platform);
        let picked =
            tokio::task::spawn_blocking(move || platform.pick_download_directory(&current))
                .await
                .map_err(|e| AppError::Platform(format!("Folder picker task failed: {e}")))??;

        let Some(new_dir) = picked else {
            return Ok(self.snapshot().download_directory);
        };
        self.platform.ensure_directory(&new_dir)?;
        let dir_str = new_dir.to_string_lossy().to_string();
        self.peer_ctx.save_download_directory(dir_str.clone())?;

        let snapshot = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
            guard.download_directory = new_dir;
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snapshot);
        Ok(dir_str)
    }

    pub fn open_file(&self, transfer_id: &str) -> AppResult<()> {
        let path = self.resolve_saved_path(transfer_id)?;
        self.platform.open_file(&path)
    }

    pub fn show_in_folder(&self, transfer_id: &str) -> AppResult<()> {
        let path = self.resolve_saved_path(transfer_id)?;
        self.platform.show_in_folder(&path)
    }

    pub fn clear_completed(&self) {
        let snapshot = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            guard.items.retain(|item| !is_terminal(item.status));
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snapshot);
    }

    /// Requests resuming a paused transfer from the peer's verified byte offset.
    pub async fn resume_transfer(&self, transfer_id: &str) -> AppResult<()> {
        let trimmed = transfer_id.trim();
        let (peer_id, batch_id, direction, offset) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
            let item = guard
                .items
                .iter_mut()
                .find(|i| i.transfer_id == trimmed)
                .ok_or_else(|| AppError::NotFound("Transfer item not found.".into()))?;
            if item.status != TransferStatus::Paused && item.status != TransferStatus::Failed {
                return Err(AppError::Validation(
                    "Only paused or interrupted transfers can be resumed.".into(),
                ));
            }
            if !item.resumable {
                return Err(AppError::Validation(
                    "This transfer does not support resuming.".into(),
                ));
            }
            item.status = TransferStatus::Queued;
            item.error_message = None;
            item.updated_at_ms = self.clock.now_ms();
            (
                item.peer_device_id.clone(),
                item.batch_id.clone(),
                item.direction,
                item.bytes_transferred,
            )
        };

        if direction == TransferDirection::Incoming {
            if let Some((actual_offset, _)) =
                self.bridge.prepare_resume_upload(trimmed, &peer_id).await
            {
                let Some(server) = self.server.read().await.clone() else {
                    self.revert_resume_to_paused(trimmed);
                    return Err(AppError::Network("LanBeam server is not running.".into()));
                };
                let mut payload = Map::new();
                payload.insert("batchId".into(), json!(batch_id));
                payload.insert("transferId".into(), json!(trimmed));
                payload.insert("fileId".into(), json!(trimmed));
                payload.insert("accepted".into(), json!(true));
                payload.insert("offsetBytes".into(), json!(actual_offset));
                let env = WireEnvelope::new(
                    Uuid::new_v4().to_string(),
                    EVENT_TRANSFER_RESUME_ACK,
                    self.clock.now_ms(),
                    payload,
                );
                if !server.send_to_client(&peer_id, &env).await {
                    self.revert_resume_to_paused(trimmed);
                    return Err(AppError::Network("Peer is currently offline.".into()));
                }
                return Ok(());
            }
        }

        let Some(server) = self.server.read().await.clone() else {
            self.revert_resume_to_paused(trimmed);
            return Err(AppError::Network("LanBeam server is not running.".into()));
        };
        let mut payload = Map::new();
        payload.insert("batchId".into(), json!(batch_id));
        payload.insert("transferId".into(), json!(trimmed));
        payload.insert("fileId".into(), json!(trimmed));
        payload.insert("offsetBytes".into(), json!(offset));
        let env = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_TRANSFER_RESUME_REQ,
            self.clock.now_ms(),
            payload,
        );
        if !server.send_to_client(&peer_id, &env).await {
            self.revert_resume_to_paused(trimmed);
            return Err(AppError::Network("Peer is currently offline.".into()));
        }
        Ok(())
    }

    fn revert_resume_to_paused(&self, transfer_id: &str) {
        let now_ms = self.clock.now_ms();
        let snapshot = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            if let Some(item) = guard
                .items
                .iter_mut()
                .find(|i| i.transfer_id == transfer_id)
            {
                if item.status == TransferStatus::Queued && item.resumable {
                    item.status = TransferStatus::Paused;
                    item.updated_at_ms = now_ms;
                }
            }
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snapshot);
    }

    /// Processes incoming `transfer.*` WebSocket control envelopes.
    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        match envelope.event_type.as_str() {
            EVENT_TRANSFER_OFFER => self.handle_offer_envelope(peer_device_id, envelope).await,
            EVENT_TRANSFER_ACCEPT => self.handle_accept_envelope(envelope).await,
            EVENT_TRANSFER_CANCEL => self.handle_cancel_envelope(envelope).await,
            EVENT_TRANSFER_PROGRESS => self.handle_progress_envelope(envelope),
            EVENT_TRANSFER_RESUME_REQ => {
                self.handle_resume_req_envelope(peer_device_id, envelope)
                    .await;
            }
            EVENT_TRANSFER_RESUME_ACK => {
                self.handle_resume_ack_envelope(envelope).await;
            }
            _ => {}
        }
    }

    async fn handle_resume_req_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        let Some(transfer_id) = envelope
            .payload
            .get("transferId")
            .or_else(|| envelope.payload.get("fileId"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
        else {
            return;
        };
        let batch_id = envelope
            .payload
            .get("batchId")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let req_offset = envelope
            .payload
            .get("offsetBytes")
            .and_then(Value::as_u64)
            .unwrap_or(0);

        let Some(server) = self.server.read().await.clone() else {
            return;
        };

        // Case 1: Incoming upload with preserved `.lanbeam.part` on disk.
        if let Some((actual_offset, _)) = self
            .bridge
            .prepare_resume_upload(&transfer_id, &peer_device_id)
            .await
        {
            let mut payload = Map::new();
            payload.insert("batchId".into(), json!(batch_id));
            payload.insert("transferId".into(), json!(transfer_id));
            payload.insert("fileId".into(), json!(transfer_id));
            payload.insert("accepted".into(), json!(true));
            payload.insert("offsetBytes".into(), json!(actual_offset));
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_TRANSFER_RESUME_ACK,
                self.clock.now_ms(),
                payload,
            );
            let _ = server.send_to_client(&peer_device_id, &env).await;
            return;
        }

        // Case 2: Outgoing download where the phone wants a fresh single-use Range ticket.
        let source_opt = self
            .state
            .lock()
            .ok()
            .and_then(|g| g.outbound_sources.get(&transfer_id).cloned());
        if let Some((path, file_name, _rel, size_bytes, mime_type)) = source_opt {
            let meta_ok = tokio::fs::metadata(&path)
                .await
                .is_ok_and(|m| m.is_file() && m.len() == size_bytes);
            if meta_ok && req_offset < size_bytes {
                let ticket = generate_nonce(24);
                let _ = self
                    .bridge
                    .register_download_ticket(
                        ticket.clone(),
                        transfer_id.clone(),
                        peer_device_id.clone(),
                        path,
                        file_name,
                        size_bytes,
                        Some(mime_type),
                    )
                    .await;
                let mut payload = Map::new();
                payload.insert("batchId".into(), json!(batch_id));
                payload.insert("transferId".into(), json!(transfer_id));
                payload.insert("fileId".into(), json!(transfer_id));
                payload.insert("accepted".into(), json!(true));
                payload.insert("offsetBytes".into(), json!(req_offset));
                payload.insert("downloadTicket".into(), json!(ticket));
                let env = WireEnvelope::new(
                    Uuid::new_v4().to_string(),
                    EVENT_TRANSFER_RESUME_ACK,
                    self.clock.now_ms(),
                    payload,
                );
                let _ = server.send_to_client(&peer_device_id, &env).await;
                return;
            }
        }

        let mut payload = Map::new();
        payload.insert("batchId".into(), json!(batch_id));
        payload.insert("transferId".into(), json!(transfer_id));
        payload.insert("fileId".into(), json!(transfer_id));
        payload.insert("accepted".into(), json!(false));
        let env = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_TRANSFER_RESUME_ACK,
            self.clock.now_ms(),
            payload,
        );
        let _ = server.send_to_client(&peer_device_id, &env).await;
    }

    async fn handle_resume_ack_envelope(&self, envelope: WireEnvelope) {
        let Some(transfer_id) = envelope
            .payload
            .get("transferId")
            .or_else(|| envelope.payload.get("fileId"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
        else {
            return;
        };
        let accepted = envelope
            .payload
            .get("accepted")
            .and_then(Value::as_bool)
            .unwrap_or(false);
        let now_ms = self.clock.now_ms();
        let snapshot = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            if let Some(item) = guard
                .items
                .iter_mut()
                .find(|i| i.transfer_id == transfer_id)
            {
                if accepted {
                    item.status = TransferStatus::Transferring;
                    if let Some(off) = envelope.payload.get("offsetBytes").and_then(Value::as_u64) {
                        item.bytes_transferred = off.min(item.total_bytes);
                    }
                    item.error_message = None;
                } else {
                    item.status = TransferStatus::Failed;
                    item.resumable = false;
                    item.error_message = Some("Peer could not resume transfer.".into());
                }
                item.updated_at_ms = now_ms;
            }
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snapshot);
    }

    async fn handle_offer_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        let Some(batch_id) = envelope
            .payload
            .get("batchId")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
        else {
            return;
        };

        let Some(raw_files) = envelope.payload.get("files").and_then(Value::as_array) else {
            return;
        };

        let mut files = Vec::with_capacity(raw_files.len());
        let mut total_bytes: u64 = 0;

        for entry in raw_files {
            let Some(obj) = entry.as_object() else {
                continue;
            };
            let Some(transfer_id) = obj
                .get("transferId")
                .or_else(|| obj.get("fileId"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
            else {
                continue;
            };
            let Some(raw_name) = obj
                .get("fileName")
                .or_else(|| obj.get("name"))
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
            else {
                continue;
            };
            let safe_name = match sanitize_file_name(raw_name) {
                Ok(n) => n,
                Err(_) => continue,
            };
            let size_bytes = obj.get("sizeBytes").and_then(Value::as_u64).unwrap_or(0);
            let mime_type = obj
                .get("mimeType")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned)
                .unwrap_or_else(|| infer_mime_type_from_name(&safe_name));
            let download_ticket = obj
                .get("downloadTicket")
                .or_else(|| obj.get("ticket"))
                .and_then(Value::as_str)
                .map(ToOwned::to_owned);

            let relative_path = obj
                .get("relativePath")
                .and_then(Value::as_str)
                .and_then(|raw| sanitize_relative_path(raw).ok())
                .map(|segs| segs.join("/"));

            total_bytes = total_bytes.saturating_add(size_bytes);
            files.push(OfferedFileMeta {
                transfer_id,
                file_name: safe_name,
                relative_path,
                size_bytes,
                mime_type,
                download_ticket,
            });
        }

        if files.is_empty() {
            return;
        }

        let peer_name = self
            .peer_ctx
            .resolve_peer_name(&peer_device_id)
            .unwrap_or_else(|| peer_device_id.clone());
        let backup_rule_id = envelope
            .payload
            .get("backupRuleId")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);
        let offer = IncomingTransferOffer {
            batch_id: batch_id.clone(),
            peer_device_id: peer_device_id.clone(),
            peer_device_name: peer_name,
            files,
            total_bytes,
            timestamp_ms: envelope.ts,
        };

        let auto_backup_dest = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            if !guard.pending_offers.iter().any(|o| o.batch_id == batch_id) {
                guard.pending_offers.insert(0, offer);
            }
            let dest = backup_rule_id.as_ref().and_then(|rid| {
                guard
                    .authorized_backup_dirs
                    .get(&(peer_device_id.clone(), rid.clone()))
                    .map(|dir| (rid.clone(), dir.clone()))
            });
            let snap = build_snapshot(&guard);
            let _ = self.snapshot_tx.send(snap);
            dest
        };

        if let Some((rule_id, dest_dir)) = auto_backup_dest {
            let _ = self
                .accept_incoming_offer_into_dir(&batch_id, Some(dest_dir), Some(rule_id))
                .await;
        }
    }

    async fn handle_accept_envelope(&self, envelope: WireEnvelope) {
        let Some(batch_id) = envelope
            .payload
            .get("batchId")
            .and_then(Value::as_str)
            .map(str::trim)
        else {
            return;
        };
        let accepted = envelope
            .payload
            .get("accepted")
            .and_then(Value::as_bool)
            .unwrap_or(true);
        let now_ms = self.clock.now_ms();

        let (to_cancel, outbound_uploads): (Vec<String>, Vec<PendingOutboundUpload>) = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            let mut cancelled = Vec::new();
            let mut uploads = Vec::new();
            for item in &mut guard.items {
                if item.batch_id == batch_id && item.direction == TransferDirection::Outgoing {
                    if accepted {
                        if item.status == TransferStatus::AwaitingAccept {
                            item.status = TransferStatus::Queued;
                            item.updated_at_ms = now_ms;
                            if let Some(src) = &item.saved_path {
                                uploads.push((
                                    item.transfer_id.clone(),
                                    item.peer_device_id.clone(),
                                    PathBuf::from(src),
                                    item.total_bytes,
                                ));
                            }
                        }
                    } else if !is_terminal(item.status) {
                        item.status = TransferStatus::Cancelled;
                        item.error_message = Some("Declined by peer.".into());
                        item.updated_at_ms = now_ms;
                        cancelled.push(item.transfer_id.clone());
                    }
                }
            }
            let snap = build_snapshot(&guard);
            let _ = self.snapshot_tx.send(snap);
            (cancelled, uploads)
        };

        for id in to_cancel {
            let _ = self.bridge.cancel_transfer(&id).await;
        }

        // For outbound PC↔PC mesh peers, stream each accepted file directly over pinned TLS 1.3.
        if !outbound_uploads.is_empty() {
            let lookup = self.outbound_lookup.read().ok().and_then(|g| g.clone());
            if let Some(l) = lookup {
                for (transfer_id, peer_id, src_path, total_bytes) in outbound_uploads {
                    if let Some((peer, local_device_id)) = l.lookup_outbound_peer(&peer_id) {
                        self.spawn_outbound_upload(
                            peer,
                            local_device_id,
                            transfer_id,
                            src_path,
                            total_bytes,
                        );
                    }
                }
            }
        }
    }

    async fn handle_cancel_envelope(&self, envelope: WireEnvelope) {
        let transfer_id = envelope
            .payload
            .get("transferId")
            .or_else(|| envelope.payload.get("fileId"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);
        let batch_id = envelope
            .payload
            .get("batchId")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned);

        if transfer_id.is_none() && batch_id.is_none() {
            return;
        }
        let reason = envelope
            .payload
            .get("reason")
            .and_then(Value::as_str)
            .unwrap_or("Cancelled by peer.")
            .to_string();
        let now_ms = self.clock.now_ms();

        if let Some(tid) = transfer_id {
            let _ = self.bridge.cancel_transfer(&tid).await;
            let snapshot = {
                let Ok(mut guard) = self.state.lock() else {
                    return;
                };
                if let Some(tok) = guard.outbound_tokens.remove(&tid) {
                    tok.cancel();
                }
                if let Some(item) = guard.items.iter_mut().find(|i| i.transfer_id == tid) {
                    if !is_terminal(item.status) {
                        item.status = TransferStatus::Cancelled;
                        item.error_message = Some(reason);
                        item.speed_bytes_per_sec = 0.0;
                        item.eta_seconds = None;
                        item.updated_at_ms = now_ms;
                    }
                }
                guard.speed_samples.remove(&tid);
                build_snapshot(&guard)
            };
            let _ = self.snapshot_tx.send(snapshot);
            return;
        }

        let Some(bid) = batch_id else {
            return;
        };
        let (cancelled_ids, snapshot) = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            guard.pending_offers.retain(|o| o.batch_id != bid);
            let mut ids = Vec::new();
            for item in &mut guard.items {
                if item.batch_id == bid && !is_terminal(item.status) {
                    item.status = TransferStatus::Cancelled;
                    item.error_message = Some(reason.clone());
                    item.speed_bytes_per_sec = 0.0;
                    item.eta_seconds = None;
                    item.updated_at_ms = now_ms;
                    ids.push(item.transfer_id.clone());
                }
            }
            for id in &ids {
                if let Some(tok) = guard.outbound_tokens.remove(id) {
                    tok.cancel();
                }
                guard.speed_samples.remove(id);
            }
            (ids, build_snapshot(&guard))
        };
        for id in cancelled_ids {
            let _ = self.bridge.cancel_transfer(&id).await;
        }
        let _ = self.snapshot_tx.send(snapshot);
    }

    fn handle_progress_envelope(&self, envelope: WireEnvelope) {
        let Some(transfer_id) = envelope
            .payload
            .get("transferId")
            .or_else(|| envelope.payload.get("fileId"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
        else {
            return;
        };
        let bytes = envelope
            .payload
            .get("bytesTransferred")
            .or_else(|| envelope.payload.get("bytesSent"))
            .and_then(Value::as_u64)
            .unwrap_or(0);
        let status_str = envelope
            .payload
            .get("status")
            .and_then(Value::as_str)
            .unwrap_or("");
        let now_ms = self.clock.now_ms();

        let snapshot = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            let speed = compute_speed(&mut guard.speed_samples, transfer_id, now_ms, bytes);
            if let Some(item) = guard
                .items
                .iter_mut()
                .find(|i| i.transfer_id == transfer_id)
            {
                item.bytes_transferred = bytes.max(item.bytes_transferred).min(item.total_bytes);
                item.updated_at_ms = now_ms;
                match status_str {
                    "completed" => {
                        item.status = TransferStatus::Completed;
                        item.bytes_transferred = item.total_bytes;
                        item.speed_bytes_per_sec = 0.0;
                        item.eta_seconds = Some(0);
                    }
                    "cancelled" => {
                        item.status = TransferStatus::Cancelled;
                        item.speed_bytes_per_sec = 0.0;
                        item.eta_seconds = None;
                    }
                    "failed" => {
                        item.status = TransferStatus::Failed;
                        item.speed_bytes_per_sec = 0.0;
                        item.eta_seconds = None;
                    }
                    _ if !is_terminal(item.status) => {
                        item.status = TransferStatus::Transferring;
                        item.speed_bytes_per_sec = speed;
                        item.eta_seconds =
                            compute_eta(item.total_bytes, item.bytes_transferred, speed);
                    }
                    _ => {}
                }
            }
            build_snapshot(&guard)
        };
        let _ = self.snapshot_tx.send(snapshot);
    }

    async fn apply_bridge_event(&self, ev: ServerTransferProgressEvent) {
        let now_ms = self.clock.now_ms();
        let (peer_notify, backup_done, snapshot) = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            let speed = if ev.is_completed || ev.is_cancelled || ev.is_paused || ev.is_error {
                guard.speed_samples.remove(&ev.transfer_id);
                0.0
            } else {
                compute_speed(
                    &mut guard.speed_samples,
                    &ev.transfer_id,
                    now_ms,
                    ev.bytes_transferred,
                )
            };

            let mut notify = None;
            let mut done_meta = None;
            if let Some(item) = guard
                .items
                .iter_mut()
                .find(|i| i.transfer_id == ev.transfer_id)
            {
                item.bytes_transferred = ev.bytes_transferred.min(item.total_bytes);
                item.updated_at_ms = now_ms;
                if let Some(name) = &ev.saved_file_name {
                    item.file_name = name.clone();
                }
                if let Some(path) = &ev.saved_path {
                    item.saved_path = Some(path.to_string_lossy().to_string());
                }
                if let Some(sha) = &ev.sha256_hex {
                    item.sha256 = Some(sha.clone());
                }
                if ev.is_completed {
                    item.status = TransferStatus::Completed;
                    item.bytes_transferred = item.total_bytes;
                    item.speed_bytes_per_sec = 0.0;
                    item.eta_seconds = Some(0);
                    notify = Some((item.peer_device_id.clone(), item.total_bytes, "completed"));
                    if let Some(sha) = ev.sha256_hex.clone() {
                        done_meta =
                            Some((item.peer_device_id.clone(), item.file_name.clone(), sha));
                    }
                } else if ev.is_cancelled {
                    item.status = TransferStatus::Cancelled;
                    item.resumable = false;
                    item.speed_bytes_per_sec = 0.0;
                    item.eta_seconds = None;
                } else if ev.is_paused {
                    item.status = TransferStatus::Paused;
                    item.resumable = ev.resumable;
                    item.error_message = ev.error_message.clone();
                    item.speed_bytes_per_sec = 0.0;
                    item.eta_seconds = None;
                } else if ev.is_error {
                    item.status = TransferStatus::Failed;
                    item.error_message = ev.error_message.clone();
                    item.speed_bytes_per_sec = 0.0;
                    item.eta_seconds = None;
                    notify = Some((item.peer_device_id.clone(), ev.bytes_transferred, "failed"));
                } else {
                    item.status = TransferStatus::Transferring;
                    item.speed_bytes_per_sec = speed;
                    item.eta_seconds = compute_eta(item.total_bytes, item.bytes_transferred, speed);
                    notify = Some((
                        item.peer_device_id.clone(),
                        ev.bytes_transferred,
                        "transferring",
                    ));
                }
            }
            let backup_info = if ev.is_completed || ev.is_cancelled || ev.is_error {
                let rule_id = guard.transfer_backup_rules.remove(&ev.transfer_id);
                guard.outbound_tokens.remove(&ev.transfer_id);
                rule_id.zip(done_meta)
            } else {
                None
            };
            (notify, backup_info, build_snapshot(&guard))
        };
        let _ = self.snapshot_tx.send(snapshot);

        if let Some((rule_id, (peer_id, file_name, sha))) = backup_done {
            if let Ok(guard) = self.backup_hook.read() {
                if let Some(hook) = guard.as_ref() {
                    hook.on_backup_file_completed(rule_id, peer_id, file_name, sha);
                }
            }
        }

        if let (Some((peer_id, bytes, status)), Some(server)) =
            (peer_notify, self.server.read().await.clone())
        {
            let mut payload = Map::new();
            payload.insert("transferId".into(), json!(ev.transfer_id));
            payload.insert("bytesTransferred".into(), json!(bytes));
            payload.insert("totalBytes".into(), json!(ev.total_bytes));
            payload.insert("status".into(), json!(status));
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_TRANSFER_PROGRESS,
                now_ms,
                payload,
            );
            let _ = server.send_to_client(&peer_id, &env).await;
        }
    }

    fn resolve_recipients(&self, target: &BeamTarget) -> AppResult<Vec<String>> {
        let online = self.peer_ctx.online_peer_ids();
        if online.is_empty() {
            return Err(AppError::Network(
                "No paired devices are currently online.".into(),
            ));
        }
        match target {
            BeamTarget::AllOnline => Ok(online),
            BeamTarget::Active { device_id } => {
                let desired = device_id
                    .clone()
                    .or_else(|| self.peer_ctx.active_target_peer_id());
                match desired {
                    Some(id) if online.contains(&id) => Ok(vec![id]),
                    Some(_) => Err(AppError::Network("Selected device is offline.".into())),
                    None => Ok(vec![online[0].clone()]),
                }
            }
        }
    }

    fn resolve_saved_path(&self, transfer_id: &str) -> AppResult<PathBuf> {
        let trimmed = transfer_id.trim();
        let guard = self
            .state
            .lock()
            .map_err(|_| AppError::Internal("Transfer state lock poisoned.".into()))?;
        let item = guard
            .items
            .iter()
            .find(|i| i.transfer_id == trimmed)
            .ok_or_else(|| AppError::NotFound("Transfer item not found.".into()))?;
        let raw = item
            .saved_path
            .as_deref()
            .ok_or_else(|| AppError::NotFound("File path is not available yet.".into()))?;
        Ok(PathBuf::from(raw))
    }

    fn spawn_outbound_upload(
        &self,
        peer: StoredTrustedDevice,
        local_device_id: String,
        transfer_id: String,
        src_path: PathBuf,
        total_bytes: u64,
    ) {
        let cancel = CancellationToken::new();
        if let Ok(mut guard) = self.state.lock() {
            guard
                .outbound_tokens
                .insert(transfer_id.clone(), cancel.clone());
        }
        let state = Arc::clone(&self.state);
        let snapshot_tx = self.snapshot_tx.clone();
        let clock = Arc::clone(&self.clock);
        let server = Arc::clone(&self.server);
        let backup_hook = self.backup_hook.read().ok().and_then(|g| g.clone());

        tokio::spawn(async move {
            let tx_id = transfer_id.clone();
            let tx_id_cb = transfer_id.clone();
            let peer_id = peer.device_id.clone();
            let st_prog = Arc::clone(&state);
            let snap_prog = snapshot_tx.clone();
            let clk_prog = Arc::clone(&clock);
            let res = stream_upload_file_to_peer(
                &peer,
                &local_device_id,
                &tx_id,
                &src_path,
                cancel.clone(),
                move |sent, total| {
                    let now_ms = clk_prog.now_ms();
                    if let Ok(mut guard) = st_prog.lock() {
                        let speed =
                            compute_speed(&mut guard.speed_samples, &tx_id_cb, now_ms, sent);
                        if let Some(item) =
                            guard.items.iter_mut().find(|i| i.transfer_id == tx_id_cb)
                        {
                            item.status = TransferStatus::Transferring;
                            item.bytes_transferred = sent.min(total);
                            item.speed_bytes_per_sec = speed;
                            item.eta_seconds = compute_eta(total, sent, speed);
                            item.updated_at_ms = now_ms;
                        }
                        let _ = snap_prog.send(build_snapshot(&guard));
                    }
                },
            )
            .await;

            let now_ms = clock.now_ms();
            let (status_str, done_info, snap) = {
                let Ok(mut guard) = state.lock() else {
                    return;
                };
                guard.outbound_tokens.remove(&transfer_id);
                guard.speed_samples.remove(&transfer_id);
                let mut done = None;
                let status = match res {
                    Ok(sha) => {
                        if let Some(item) = guard
                            .items
                            .iter_mut()
                            .find(|i| i.transfer_id == transfer_id)
                        {
                            item.status = TransferStatus::Completed;
                            item.bytes_transferred = total_bytes;
                            item.speed_bytes_per_sec = 0.0;
                            item.eta_seconds = Some(0);
                            item.sha256 = Some(sha.clone());
                            item.updated_at_ms = now_ms;
                            done = Some((item.file_name.clone(), sha));
                        }
                        "completed"
                    }
                    Err(err) => {
                        let cancelled = cancel.is_cancelled();
                        if let Some(item) = guard
                            .items
                            .iter_mut()
                            .find(|i| i.transfer_id == transfer_id)
                        {
                            item.status = if cancelled {
                                TransferStatus::Cancelled
                            } else {
                                TransferStatus::Failed
                            };
                            item.error_message = Some(err.to_string());
                            item.speed_bytes_per_sec = 0.0;
                            item.eta_seconds = None;
                            item.updated_at_ms = now_ms;
                        }
                        if cancelled {
                            "cancelled"
                        } else {
                            "failed"
                        }
                    }
                };
                let rule_id = guard.transfer_backup_rules.remove(&transfer_id);
                (status, rule_id.zip(done), build_snapshot(&guard))
            };
            let _ = snapshot_tx.send(snap);
            if let (Some(hook), Some((rid, (name, sha)))) = (backup_hook, done_info) {
                hook.on_backup_file_completed(rid, peer_id.clone(), name, sha);
            }
            if let Some(srv) = server.read().await.clone() {
                let mut payload = Map::new();
                payload.insert("transferId".into(), json!(transfer_id));
                payload.insert(
                    "bytesTransferred".into(),
                    json!(if status_str == "completed" {
                        total_bytes
                    } else {
                        0
                    }),
                );
                payload.insert("totalBytes".into(), json!(total_bytes));
                payload.insert("status".into(), json!(status_str));
                let env = WireEnvelope::new(
                    Uuid::new_v4().to_string(),
                    EVENT_TRANSFER_PROGRESS,
                    now_ms,
                    payload,
                );
                let _ = srv.send_to_client(&peer_id, &env).await;
            }
        });
    }

    fn spawn_outbound_download(
        &self,
        peer: StoredTrustedDevice,
        local_device_id: String,
        meta: OfferedFileMeta,
        ticket: String,
        dest_dir: PathBuf,
    ) {
        let transfer_id = meta.transfer_id.clone();
        let cancel = CancellationToken::new();
        if let Ok(mut guard) = self.state.lock() {
            guard
                .outbound_tokens
                .insert(transfer_id.clone(), cancel.clone());
        }
        let state = Arc::clone(&self.state);
        let snapshot_tx = self.snapshot_tx.clone();
        let clock = Arc::clone(&self.clock);
        let backup_hook = self.backup_hook.read().ok().and_then(|g| g.clone());

        tokio::spawn(async move {
            let tx_id = transfer_id.clone();
            let peer_id = peer.device_id.clone();
            let st_prog = Arc::clone(&state);
            let snap_prog = snapshot_tx.clone();
            let clk_prog = Arc::clone(&clock);
            let res = stream_download_file_from_peer(
                &peer,
                &local_device_id,
                &ticket,
                &dest_dir,
                &meta.file_name,
                meta.size_bytes,
                cancel.clone(),
                move |got, total| {
                    let now_ms = clk_prog.now_ms();
                    if let Ok(mut guard) = st_prog.lock() {
                        let speed = compute_speed(&mut guard.speed_samples, &tx_id, now_ms, got);
                        if let Some(item) = guard.items.iter_mut().find(|i| i.transfer_id == tx_id)
                        {
                            item.status = TransferStatus::Transferring;
                            item.bytes_transferred = got.min(item.total_bytes);
                            item.speed_bytes_per_sec = speed;
                            item.eta_seconds = compute_eta(total, got, speed);
                            item.updated_at_ms = now_ms;
                        }
                        let _ = snap_prog.send(build_snapshot(&guard));
                    }
                },
            )
            .await;

            let now_ms = clock.now_ms();
            let (done_info, snap) = {
                let Ok(mut guard) = state.lock() else {
                    return;
                };
                guard.outbound_tokens.remove(&transfer_id);
                guard.speed_samples.remove(&transfer_id);
                let mut done = None;
                match res {
                    Ok((saved_path, sha)) => {
                        if let Some(item) = guard
                            .items
                            .iter_mut()
                            .find(|i| i.transfer_id == transfer_id)
                        {
                            item.status = TransferStatus::Completed;
                            item.bytes_transferred = item.total_bytes;
                            item.speed_bytes_per_sec = 0.0;
                            item.eta_seconds = Some(0);
                            item.saved_path = Some(saved_path.to_string_lossy().to_string());
                            item.sha256 = Some(sha.clone());
                            item.updated_at_ms = now_ms;
                            done = Some((item.file_name.clone(), sha));
                        }
                    }
                    Err(err) => {
                        let cancelled = cancel.is_cancelled();
                        if let Some(item) = guard
                            .items
                            .iter_mut()
                            .find(|i| i.transfer_id == transfer_id)
                        {
                            item.status = if cancelled {
                                TransferStatus::Cancelled
                            } else {
                                TransferStatus::Failed
                            };
                            item.error_message = Some(err.to_string());
                            item.speed_bytes_per_sec = 0.0;
                            item.eta_seconds = None;
                            item.updated_at_ms = now_ms;
                        }
                    }
                }
                let rule_id = guard.transfer_backup_rules.remove(&transfer_id);
                (rule_id.zip(done), build_snapshot(&guard))
            };
            let _ = snapshot_tx.send(snap);
            if let (Some(hook), Some((rid, (name, sha)))) = (backup_hook, done_info) {
                hook.on_backup_file_completed(rid, peer_id, name, sha);
            }
        });
    }
}

fn is_terminal(status: TransferStatus) -> bool {
    matches!(
        status,
        TransferStatus::Completed | TransferStatus::Cancelled | TransferStatus::Failed
    )
}

fn trim_history(items: &mut Vec<TransferItem>) {
    if items.len() <= MAX_HISTORY_ITEMS {
        return;
    }
    let mut kept = Vec::with_capacity(MAX_HISTORY_ITEMS);
    for item in items.drain(..) {
        if !is_terminal(item.status) || kept.len() < MAX_HISTORY_ITEMS {
            kept.push(item);
        }
    }
    *items = kept;
}

fn compute_speed(
    samples: &mut HashMap<String, (i64, u64, f64)>,
    transfer_id: &str,
    now_ms: i64,
    bytes: u64,
) -> f64 {
    match samples.get_mut(transfer_id) {
        Some((prev_ms, prev_bytes, ema)) => {
            let dt_ms = now_ms.saturating_sub(*prev_ms);
            if dt_ms >= 100 && bytes >= *prev_bytes {
                let instant_bps = ((bytes - *prev_bytes) as f64) / (dt_ms as f64 / 1000.0);
                *ema = if *ema <= 0.0 {
                    instant_bps
                } else {
                    0.35 * instant_bps + 0.65 * *ema
                };
                *prev_ms = now_ms;
                *prev_bytes = bytes;
            }
            *ema
        }
        None => {
            samples.insert(transfer_id.to_string(), (now_ms, bytes, 0.0));
            0.0
        }
    }
}

fn compute_eta(total: u64, done: u64, speed_bps: f64) -> Option<u64> {
    if speed_bps <= 1.0 || done >= total {
        return None;
    }
    let remaining = (total - done) as f64;
    Some((remaining / speed_bps).ceil() as u64)
}

fn build_snapshot(state: &TransferState) -> TransferSnapshot {
    let mut active_count = 0usize;
    let mut total_speed = 0.0f64;
    for item in &state.items {
        if matches!(
            item.status,
            TransferStatus::Queued | TransferStatus::Transferring
        ) {
            active_count += 1;
            total_speed += item.speed_bytes_per_sec;
        }
    }
    TransferSnapshot {
        download_directory: state.download_directory.to_string_lossy().to_string(),
        pending_offers: state.pending_offers.clone(),
        items: state.items.clone(),
        active_count,
        total_speed_bytes_per_sec: total_speed,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::network::https_wss_server::SystemClock;
    use std::path::Path;

    struct NoopTransferPlatform;
    impl FileTransferPlatform for NoopTransferPlatform {
        fn pick_files(&self) -> AppResult<Vec<PickedFileItem>> {
            Ok(Vec::new())
        }
        fn pick_folder_files(&self) -> AppResult<Vec<PickedFileItem>> {
            Ok(Vec::new())
        }
        fn pick_download_directory(&self, _initial: &Path) -> AppResult<Option<PathBuf>> {
            Ok(None)
        }
        fn default_download_directory(&self) -> AppResult<PathBuf> {
            Ok(std::env::temp_dir().join("LanBeamTest"))
        }
        fn ensure_directory(&self, _dir: &Path) -> AppResult<()> {
            Ok(())
        }
        fn resolve_paths(&self, _paths: &[PathBuf]) -> AppResult<Vec<PickedFileItem>> {
            Ok(Vec::new())
        }
        fn open_file(&self, _path: &Path) -> AppResult<()> {
            Ok(())
        }
        fn show_in_folder(&self, _path: &Path) -> AppResult<()> {
            Ok(())
        }
    }

    struct StubPeerContext;
    impl TransferPeerContext for StubPeerContext {
        fn online_peer_ids(&self) -> Vec<String> {
            Vec::new()
        }
        fn active_target_peer_id(&self) -> Option<String> {
            None
        }
        fn resolve_peer_name(&self, _device_id: &str) -> Option<String> {
            Some("Phone".to_string())
        }
        fn load_download_directory(&self) -> Option<String> {
            None
        }
        fn save_download_directory(&self, _dir: String) -> AppResult<()> {
            Ok(())
        }
    }

    fn make_service() -> TransferService {
        TransferService::new(
            Arc::new(NoopTransferPlatform),
            Arc::new(SystemClock),
            Arc::new(RwLock::new(None)),
            Arc::new(StubPeerContext),
        )
    }

    #[tokio::test]
    async fn handle_cancel_envelope_with_batch_id_removes_offer_and_cancels_items() {
        let svc = make_service();
        {
            let mut guard = svc.state.lock().unwrap();
            guard.pending_offers.push(IncomingTransferOffer {
                batch_id: "batch-42".into(),
                peer_device_id: "phone-1".into(),
                peer_device_name: "Phone".into(),
                files: vec![OfferedFileMeta {
                    transfer_id: "tx-1".into(),
                    file_name: "photo.jpg".into(),
                    relative_path: None,
                    size_bytes: 2048,
                    mime_type: "image/jpeg".into(),
                    download_ticket: None,
                }],
                total_bytes: 2048,
                timestamp_ms: 1000,
            });
            guard.items.push(TransferItem {
                transfer_id: "tx-2".into(),
                batch_id: "batch-42".into(),
                direction: TransferDirection::Outgoing,
                status: TransferStatus::AwaitingAccept,
                file_name: "doc.pdf".into(),
                relative_path: None,
                mime_type: "application/pdf".into(),
                peer_device_id: "phone-1".into(),
                peer_device_name: "Phone".into(),
                bytes_transferred: 0,
                total_bytes: 4096,
                speed_bytes_per_sec: 0.0,
                eta_seconds: None,
                resumable: false,
                saved_path: None,
                sha256: None,
                error_message: None,
                created_at_ms: 1000,
                updated_at_ms: 1000,
            });
        }

        let mut payload = Map::new();
        payload.insert("batchId".into(), json!("batch-42"));
        let env = WireEnvelope::new("c-1", EVENT_TRANSFER_CANCEL, 2000, payload);
        svc.handle_incoming_envelope("phone-1".into(), env).await;

        let snap = svc.snapshot();
        assert!(snap.pending_offers.is_empty());
        assert_eq!(snap.items[0].status, TransferStatus::Cancelled);
    }

    #[test]
    fn handle_progress_envelope_accepts_legacy_dart_and_canonical_keys() {
        let svc = make_service();
        {
            let mut guard = svc.state.lock().unwrap();
            guard.items.push(TransferItem {
                transfer_id: "tx-prog".into(),
                batch_id: "b-1".into(),
                direction: TransferDirection::Incoming,
                status: TransferStatus::Queued,
                file_name: "video.mp4".into(),
                relative_path: None,
                mime_type: "video/mp4".into(),
                peer_device_id: "phone-1".into(),
                peer_device_name: "Phone".into(),
                bytes_transferred: 0,
                total_bytes: 4096,
                speed_bytes_per_sec: 0.0,
                eta_seconds: None,
                resumable: false,
                saved_path: None,
                sha256: None,
                error_message: None,
                created_at_ms: 1000,
                updated_at_ms: 1000,
            });
        }

        let mut dart_payload = Map::new();
        dart_payload.insert("fileId".into(), json!("tx-prog"));
        dart_payload.insert("bytesSent".into(), json!(1024));
        svc.handle_progress_envelope(WireEnvelope::new(
            "p-1",
            EVENT_TRANSFER_PROGRESS,
            1500,
            dart_payload,
        ));
        assert_eq!(svc.snapshot().items[0].bytes_transferred, 1024);

        let mut canon_payload = Map::new();
        canon_payload.insert("transferId".into(), json!("tx-prog"));
        canon_payload.insert("bytesTransferred".into(), json!(2048));
        svc.handle_progress_envelope(WireEnvelope::new(
            "p-2",
            EVENT_TRANSFER_PROGRESS,
            2000,
            canon_payload,
        ));
        assert_eq!(svc.snapshot().items[0].bytes_transferred, 2048);
    }
}
