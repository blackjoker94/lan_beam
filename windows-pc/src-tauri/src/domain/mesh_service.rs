use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex as StdMutex};
use std::time::{Duration, UNIX_EPOCH};

use serde_json::{json, Map, Value};
use tokio::sync::{watch, RwLock};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::network::mesh_client::{
    pair_with_host, pair_with_qr_uri, MeshClientCallbacks, MeshClientPool,
};
use crate::core::network::mesh_http_stream::compute_file_sha256_streaming;
use crate::core::network::udp_discovery::DiscoveredPeerRecord;
use crate::core::platform::file_transfer_win::FileTransferPlatform;
use crate::core::protocol::constants::{
    EVENT_BACKUP_MANIFEST_REQ, EVENT_BACKUP_MANIFEST_RES, EVENT_BACKUP_STATUS,
    MAX_BACKUP_MANIFEST_FILES, MAX_MESH_ACTIVITY_LOG, MAX_SYNCED_HASHES_PER_RULE, MAX_SYNC_RULES,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::cert_service::DeviceIdentityMaterial;
use crate::core::security::hmac_verifier::constant_time_eq;
use crate::domain::entities::{
    BeamTarget, MeshActivityItem, MeshActivityKind, MeshPeerLinkView, MeshSnapshot, MeshSyncRule,
    PeerConnectionStatus, StoredTrustedDevice, SyncRuleKind,
};
use crate::domain::transfer_service::{
    BackupTransferCompletionHook, OutboundTransferPeerLookup, TransferService,
};

pub const BEAM_FOLDER_SCAN_INTERVAL: Duration = Duration::from_secs(2);

/// Narrow peer-context boundary decoupling [`MeshService`] from `HubService`.
pub trait MeshPeerContext: Send + Sync {
    fn local_identity(&self) -> Option<DeviceIdentityMaterial>;
    fn local_device_name(&self) -> String;
    fn local_https_port(&self) -> u16;
    fn list_trusted_devices(&self) -> Vec<StoredTrustedDevice>;
    fn save_trusted_device(&self, device: StoredTrustedDevice) -> AppResult<()>;
    fn update_peer_endpoint_persisted(&self, device_id: &str, host: String, port: u16);
    fn online_peer_ids(&self) -> Vec<String>;
    fn resolve_peer_name(&self, device_id: &str) -> Option<String>;
    fn load_sync_rules(&self) -> Vec<MeshSyncRule>;
    fn save_sync_rules(&self, rules: Vec<MeshSyncRule>) -> AppResult<()>;
}

struct MeshInternalState {
    sync_rules: Vec<MeshSyncRule>,
    activity_log: Vec<MeshActivityItem>,
    /// Tracks `(size_bytes, mtime_ms)` per candidate file so we only beam after
    /// 2 consecutive identical observations (stability debounce).
    watcher_candidates: HashMap<PathBuf, (u64, i64)>,
}

/// Phase 8 domain service orchestrating direct PC↔PC pinned-TLS mesh links,
/// watched `"Beam Folder"` auto-sending, and Android → PC incremental
/// SHA-256 auto-backup rules.
pub struct MeshService {
    pool: Arc<MeshClientPool>,
    transfer: Arc<TransferService>,
    platform: Arc<dyn FileTransferPlatform>,
    clock: Arc<dyn Clock>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    peer_ctx: Arc<dyn MeshPeerContext>,
    client_callbacks: std::sync::RwLock<Option<Arc<dyn MeshClientCallbacks>>>,
    cancel_root: std::sync::RwLock<Option<CancellationToken>>,
    state: Arc<StdMutex<MeshInternalState>>,
    snapshot_tx: watch::Sender<MeshSnapshot>,
    snapshot_rx: watch::Receiver<MeshSnapshot>,
}

impl MeshService {
    pub fn new(
        pool: Arc<MeshClientPool>,
        transfer: Arc<TransferService>,
        platform: Arc<dyn FileTransferPlatform>,
        clock: Arc<dyn Clock>,
        server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
        peer_ctx: Arc<dyn MeshPeerContext>,
    ) -> Self {
        let initial_rules = peer_ctx.load_sync_rules();
        let initial_state = MeshInternalState {
            sync_rules: initial_rules,
            activity_log: Vec::new(),
            watcher_candidates: HashMap::new(),
        };
        let initial_snap = build_snapshot(&initial_state, peer_ctx.as_ref(), pool.as_ref());
        let (snapshot_tx, snapshot_rx) = watch::channel(initial_snap);
        Self {
            pool,
            transfer,
            platform,
            clock,
            server,
            peer_ctx,
            client_callbacks: std::sync::RwLock::new(None),
            cancel_root: std::sync::RwLock::new(None),
            state: Arc::new(StdMutex::new(initial_state)),
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn set_client_callbacks(&self, callbacks: Arc<dyn MeshClientCallbacks>) {
        if let Ok(mut guard) = self.client_callbacks.write() {
            *guard = Some(callbacks);
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<MeshSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> MeshSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    pub fn pool(&self) -> Arc<MeshClientPool> {
        Arc::clone(&self.pool)
    }

    /// Re-loads persisted sync rules & refreshes snapshot after vault load.
    pub fn sync_from_context(&self) {
        let rules = self.peer_ctx.load_sync_rules();
        for rule in &rules {
            if rule.enabled && rule.kind == SyncRuleKind::AutoBackupInbox {
                self.transfer.register_authorized_backup_dir(
                    rule.id.clone(),
                    rule.peer_device_id.clone(),
                    PathBuf::from(&rule.local_dir),
                );
            }
        }
        let snap = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            guard.sync_rules = rules;
            build_snapshot(&guard, self.peer_ctx.as_ref(), self.pool.as_ref())
        };
        let _ = self.snapshot_tx.send(snap);
    }

    /// Publishes an updated mesh snapshot (e.g., when Hub peer connectivity changes).
    pub fn refresh_snapshot(&self) {
        let snap = {
            let Ok(guard) = self.state.lock() else {
                return;
            };
            build_snapshot(&guard, self.peer_ctx.as_ref(), self.pool.as_ref())
        };
        let _ = self.snapshot_tx.send(snap);
    }

    /// Connects all persisted `outbound_mesh` PC peers and starts the 2s
    /// watched `"Beam Folder"` scanner.
    pub fn start_background_tasks(self: &Arc<Self>, cancel_token: CancellationToken) {
        if let Ok(mut guard) = self.cancel_root.write() {
            *guard = Some(cancel_token.clone());
        }

        // Connect persisted outbound PC peers asynchronously.
        let svc_conn = Arc::clone(self);
        tokio::spawn(async move {
            let Some(server) = svc_conn.server.read().await.clone() else {
                return;
            };
            let Some(local_id) = svc_conn.peer_ctx.local_identity() else {
                return;
            };
            let local_name = svc_conn.peer_ctx.local_device_name();
            let callbacks = svc_conn
                .client_callbacks
                .read()
                .ok()
                .and_then(|g| g.clone());
            if let Some(cb) = callbacks {
                for peer in svc_conn.peer_ctx.list_trusted_devices() {
                    if peer.outbound_mesh {
                        svc_conn.pool.connect_peer(
                            peer,
                            local_id.clone(),
                            local_name.clone(),
                            Arc::clone(&server),
                            Arc::clone(&svc_conn.clock),
                            Arc::clone(&cb),
                            cancel_token.clone(),
                        );
                    }
                }
            }
        });

        let svc_watch = Arc::clone(self);
        let watch_cancel = self
            .cancel_root
            .read()
            .ok()
            .and_then(|g| g.clone())
            .unwrap_or_default();
        tokio::spawn(async move {
            let mut ticker = tokio::time::interval(BEAM_FOLDER_SCAN_INTERVAL);
            loop {
                tokio::select! {
                    _ = watch_cancel.cancelled() => break,
                    _ = ticker.tick() => {
                        let _ = svc_watch.scan_beam_folders_once().await;
                    }
                }
            }
        });
    }

    /// Pairs directly with another LanBeam PC using IPv4 + Port + 6-digit PIN.
    pub async fn pair_pc_manual(
        &self,
        host: &str,
        port: u16,
        pin: &str,
    ) -> AppResult<MeshSnapshot> {
        let local_id = self
            .peer_ctx
            .local_identity()
            .ok_or_else(|| AppError::Platform("Local TLS identity is not ready.".to_string()))?;
        let local_name = self.peer_ctx.local_device_name();
        let local_port = self.peer_ctx.local_https_port();
        let peer =
            pair_with_host(host, port, pin, None, &local_id, &local_name, local_port).await?;
        self.finalize_paired_pc(peer, local_id, local_name).await
    }

    /// Pairs directly with another LanBeam PC using a pasted `lanbeam://pair?...` URI.
    pub async fn pair_pc_qr_uri(&self, uri: &str) -> AppResult<MeshSnapshot> {
        let local_id = self
            .peer_ctx
            .local_identity()
            .ok_or_else(|| AppError::Platform("Local TLS identity is not ready.".to_string()))?;
        let local_name = self.peer_ctx.local_device_name();
        let local_port = self.peer_ctx.local_https_port();
        let peer = pair_with_qr_uri(uri, &local_id, &local_name, local_port).await?;
        self.finalize_paired_pc(peer, local_id, local_name).await
    }

    async fn finalize_paired_pc(
        &self,
        peer: StoredTrustedDevice,
        local_id: DeviceIdentityMaterial,
        local_name: String,
    ) -> AppResult<MeshSnapshot> {
        self.peer_ctx.save_trusted_device(peer.clone())?;
        if let (Some(server), Some(cb), Some(cancel)) = (
            self.server.read().await.clone(),
            self.client_callbacks.read().ok().and_then(|g| g.clone()),
            self.cancel_root.read().ok().and_then(|g| g.clone()),
        ) {
            self.pool.connect_peer(
                peer.clone(),
                local_id,
                local_name,
                server,
                Arc::clone(&self.clock),
                cb,
                cancel,
            );
        }
        self.record_activity(
            MeshActivityKind::Paired,
            "PC mesh link paired".to_string(),
            format!("{}:{}", peer.last_known_host, peer.last_known_port),
            peer.device_name,
        );
        Ok(self.snapshot())
    }

    /// Opens a native Win32 folder picker to choose a Beam Folder or Auto-Backup destination.
    pub async fn pick_sync_rule_folder(&self) -> AppResult<Option<String>> {
        let platform = Arc::clone(&self.platform);
        let default_dir = platform.default_download_directory()?;
        let picked =
            tokio::task::spawn_blocking(move || platform.pick_download_directory(&default_dir))
                .await
                .map_err(|e| AppError::Platform(format!("Folder picker task failed: {e}")))??;
        Ok(picked.map(|p| p.to_string_lossy().to_string()))
    }

    /// Adds a new Beam Folder or Auto-Backup Inbox rule and persists it in the DPAPI vault.
    pub fn add_sync_rule(
        &self,
        kind: SyncRuleKind,
        local_dir: String,
        peer_device_id: String,
        source_label: Option<String>,
    ) -> AppResult<MeshSnapshot> {
        let dir_trimmed = local_dir.trim().to_string();
        let peer_trimmed = peer_device_id.trim().to_string();
        if dir_trimmed.is_empty() {
            return Err(AppError::Validation("Select a local folder.".to_string()));
        }
        if peer_trimmed.is_empty() {
            return Err(AppError::Validation("Select a paired device.".to_string()));
        }
        self.platform.ensure_directory(Path::new(&dir_trimmed))?;

        let peer_name = self
            .peer_ctx
            .resolve_peer_name(&peer_trimmed)
            .ok_or_else(|| AppError::NotFound("Selected peer is not paired.".to_string()))?;

        let label = source_label
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| match kind {
                SyncRuleKind::BeamFolder => "Outbox".to_string(),
                SyncRuleKind::AutoBackupInbox => "DCIM/Screenshots".to_string(),
            });

        let rule = MeshSyncRule {
            id: Uuid::new_v4().to_string(),
            kind,
            local_dir: dir_trimmed.clone(),
            peer_device_id: peer_trimmed.clone(),
            peer_device_name: peer_name,
            source_label: label,
            enabled: true,
            wifi_only: true,
            synced_file_count: 0,
            last_sync_at_ms: None,
            synced_hashes: Vec::new(),
        };

        let (rules_to_save, snap) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Mesh state lock poisoned.".to_string()))?;
            if guard.sync_rules.len() >= MAX_SYNC_RULES {
                return Err(AppError::Validation(
                    "Maximum number of sync rules reached.".to_string(),
                ));
            }
            guard.sync_rules.push(rule.clone());
            (
                guard.sync_rules.clone(),
                build_snapshot(&guard, self.peer_ctx.as_ref(), self.pool.as_ref()),
            )
        };
        self.peer_ctx.save_sync_rules(rules_to_save)?;
        if kind == SyncRuleKind::AutoBackupInbox {
            self.transfer.register_authorized_backup_dir(
                rule.id,
                peer_trimmed,
                PathBuf::from(dir_trimmed),
            );
        }
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    pub fn toggle_sync_rule(&self, rule_id: &str, enabled: bool) -> AppResult<MeshSnapshot> {
        let trimmed = rule_id.trim();
        let (rules_to_save, toggled_rule, snap) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Mesh state lock poisoned.".to_string()))?;
            let Some(rule) = guard.sync_rules.iter_mut().find(|r| r.id == trimmed) else {
                return Err(AppError::NotFound("Sync rule not found.".to_string()));
            };
            rule.enabled = enabled;
            let copy = rule.clone();
            (
                guard.sync_rules.clone(),
                copy,
                build_snapshot(&guard, self.peer_ctx.as_ref(), self.pool.as_ref()),
            )
        };
        self.peer_ctx.save_sync_rules(rules_to_save)?;
        if toggled_rule.kind == SyncRuleKind::AutoBackupInbox {
            if enabled {
                self.transfer.register_authorized_backup_dir(
                    toggled_rule.id,
                    toggled_rule.peer_device_id,
                    PathBuf::from(toggled_rule.local_dir),
                );
            } else {
                // Re-registering only enabled rules keeps revocation strict.
                self.transfer
                    .revoke_authorized_backup_dirs_for_peer(&toggled_rule.peer_device_id);
                if let Ok(guard) = self.state.lock() {
                    for r in &guard.sync_rules {
                        if r.enabled
                            && r.kind == SyncRuleKind::AutoBackupInbox
                            && r.peer_device_id == toggled_rule.peer_device_id
                        {
                            self.transfer.register_authorized_backup_dir(
                                r.id.clone(),
                                r.peer_device_id.clone(),
                                PathBuf::from(&r.local_dir),
                            );
                        }
                    }
                }
            }
        }
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    pub fn remove_sync_rule(&self, rule_id: &str) -> AppResult<MeshSnapshot> {
        let trimmed = rule_id.trim();
        let (removed_peer, rules_to_save, snap) = {
            let mut guard = self
                .state
                .lock()
                .map_err(|_| AppError::Internal("Mesh state lock poisoned.".to_string()))?;
            let Some(pos) = guard.sync_rules.iter().position(|r| r.id == trimmed) else {
                return Err(AppError::NotFound("Sync rule not found.".to_string()));
            };
            let removed = guard.sync_rules.remove(pos);
            (
                removed.peer_device_id,
                guard.sync_rules.clone(),
                build_snapshot(&guard, self.peer_ctx.as_ref(), self.pool.as_ref()),
            )
        };
        self.peer_ctx.save_sync_rules(rules_to_save.clone())?;
        self.transfer
            .revoke_authorized_backup_dirs_for_peer(&removed_peer);
        for r in &rules_to_save {
            if r.enabled
                && r.kind == SyncRuleKind::AutoBackupInbox
                && r.peer_device_id == removed_peer
            {
                self.transfer.register_authorized_backup_dir(
                    r.id.clone(),
                    r.peer_device_id.clone(),
                    PathBuf::from(&r.local_dir),
                );
            }
        }
        let _ = self.snapshot_tx.send(snap.clone());
        Ok(snap)
    }

    /// Scans all enabled `BeamFolder` rules once with 2-tick stability debounce
    /// and SHA-256 deduplication. Returns the number of newly beamed files.
    pub async fn scan_beam_folders_once(&self) -> AppResult<usize> {
        let online: Vec<String> = self.peer_ctx.online_peer_ids();
        let rules: Vec<MeshSyncRule> = {
            let Ok(guard) = self.state.lock() else {
                return Ok(0);
            };
            guard
                .sync_rules
                .iter()
                .filter(|r| {
                    r.enabled
                        && r.kind == SyncRuleKind::BeamFolder
                        && online.iter().any(|p| p == &r.peer_device_id)
                })
                .cloned()
                .collect()
        };

        let mut sent_total = 0usize;
        for rule in rules {
            let dir = Path::new(&rule.local_dir);
            let Ok(mut entries) = tokio::fs::read_dir(dir).await else {
                continue;
            };
            while let Ok(Some(entry)) = entries.next_entry().await {
                let path = entry.path();
                let Ok(meta) = tokio::fs::symlink_metadata(&path).await else {
                    continue;
                };
                if meta.file_type().is_symlink() || !meta.is_file() {
                    continue;
                }
                let Some(file_name) = path.file_name().and_then(|n| n.to_str()) else {
                    continue;
                };
                if is_ignored_watch_file(file_name) {
                    continue;
                }
                let mtime_ms = meta
                    .modified()
                    .ok()
                    .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                    .map(|d| i64::try_from(d.as_millis()).unwrap_or(0))
                    .unwrap_or(0);
                let signature = (meta.len(), mtime_ms);

                let is_stable = {
                    let Ok(mut guard) = self.state.lock() else {
                        continue;
                    };
                    match guard.watcher_candidates.get(&path).copied() {
                        Some(prev) if prev == signature => true,
                        _ => {
                            guard.watcher_candidates.insert(path.clone(), signature);
                            false
                        }
                    }
                };
                if !is_stable {
                    continue;
                }

                let Ok(sha) = compute_file_sha256_streaming(&path).await else {
                    continue;
                };
                let already_sent = self.state.lock().ok().is_some_and(|g| {
                    g.sync_rules
                        .iter()
                        .find(|r| r.id == rule.id)
                        .is_some_and(|r| r.synced_hashes.iter().any(|h| h == &sha))
                });
                if already_sent {
                    continue;
                }

                let target = BeamTarget::Active {
                    device_id: Some(rule.peer_device_id.clone()),
                };
                let sent_res = self
                    .transfer
                    .send_file_paths_with_rule(
                        vec![path.to_string_lossy().to_string()],
                        target,
                        None,
                    )
                    .await;
                if sent_res.is_ok() {
                    self.mark_rule_hash_synced(
                        &rule.id,
                        sha,
                        MeshActivityKind::BeamSent,
                        "Auto-beamed file".to_string(),
                        file_name.to_string(),
                    );
                    sent_total += 1;
                }
            }
        }
        Ok(sent_total)
    }

    /// Handles incoming `backup.*` envelopes from Android or peer PCs.
    pub async fn handle_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        match envelope.event_type.as_str() {
            EVENT_BACKUP_MANIFEST_REQ => {
                self.handle_backup_manifest_req(peer_device_id, &envelope.payload)
                    .await;
            }
            EVENT_BACKUP_STATUS => {
                let status = envelope
                    .payload
                    .get("status")
                    .and_then(Value::as_str)
                    .unwrap_or("updated");
                let msg = envelope
                    .payload
                    .get("message")
                    .and_then(Value::as_str)
                    .unwrap_or("")
                    .to_string();
                let peer_name = self
                    .peer_ctx
                    .resolve_peer_name(&peer_device_id)
                    .unwrap_or(peer_device_id);
                let kind = if status == "error" {
                    MeshActivityKind::Error
                } else {
                    MeshActivityKind::BackupSynced
                };
                self.record_activity(kind, format!("Backup {status}"), msg, peer_name);
            }
            _ => {}
        }
    }

    async fn handle_backup_manifest_req(
        &self,
        peer_device_id: String,
        payload: &Map<String, Value>,
    ) {
        let client_rule_id = payload
            .get("ruleId")
            .and_then(Value::as_str)
            .map(str::trim)
            .unwrap_or("")
            .to_string();
        let files = payload
            .get("files")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();

        let matched_rule = {
            let Ok(guard) = self.state.lock() else {
                return;
            };
            let peer_rules: Vec<&MeshSyncRule> = guard
                .sync_rules
                .iter()
                .filter(|r| {
                    r.enabled
                        && r.kind == SyncRuleKind::AutoBackupInbox
                        && r.peer_device_id == peer_device_id
                })
                .collect();
            peer_rules
                .iter()
                .copied()
                .find(|r| r.id == client_rule_id)
                .or_else(|| {
                    if peer_rules.len() == 1 {
                        Some(peer_rules[0])
                    } else {
                        None
                    }
                })
                .cloned()
        };

        let Some(server) = self.server.read().await.clone() else {
            return;
        };

        let Some(rule) = matched_rule else {
            let mut res = Map::new();
            res.insert("ruleId".into(), json!(client_rule_id));
            res.insert("accepted".into(), json!(false));
            res.insert("missingPaths".into(), json!(Vec::<String>::new()));
            res.insert("alreadyBackedUpCount".into(), json!(0));
            res.insert("destinationLabel".into(), json!(""));
            res.insert(
                "reason".into(),
                json!("No enabled Auto-Backup inbox rule for this device on PC."),
            );
            let env = WireEnvelope::new(
                Uuid::new_v4().to_string(),
                EVENT_BACKUP_MANIFEST_RES,
                self.clock.now_ms(),
                res,
            );
            let _ = server.send_to_client(&peer_device_id, &env).await;
            return;
        };

        if !client_rule_id.is_empty() && client_rule_id != rule.id {
            self.transfer.register_authorized_backup_dir(
                client_rule_id.clone(),
                peer_device_id.clone(),
                PathBuf::from(&rule.local_dir),
            );
        }
        self.transfer.register_authorized_backup_dir(
            rule.id.clone(),
            peer_device_id.clone(),
            PathBuf::from(&rule.local_dir),
        );

        let mut missing_paths = Vec::new();
        let mut skipped_count: u64 = 0;

        for entry in files.iter().take(MAX_BACKUP_MANIFEST_FILES) {
            let Some(obj) = entry.as_object() else {
                continue;
            };
            let rel_path = obj
                .get("relativePath")
                .and_then(Value::as_str)
                .map(str::trim)
                .unwrap_or("");
            let sha = obj
                .get("sha256")
                .and_then(Value::as_str)
                .map(|s| s.trim().to_ascii_lowercase())
                .unwrap_or_default();
            if rel_path.is_empty() {
                continue;
            }
            if !sha.is_empty() && rule.synced_hashes.iter().any(|h| h == &sha) {
                skipped_count += 1;
            } else {
                missing_paths.push(rel_path.to_string());
            }
        }

        if skipped_count > 0 && missing_paths.is_empty() {
            self.record_activity(
                MeshActivityKind::BackupSkipped,
                "Backup up to date".to_string(),
                format!("{skipped_count} files already backed up"),
                rule.peer_device_name.clone(),
            );
        }

        let mut res = Map::new();
        res.insert("ruleId".into(), json!(client_rule_id));
        res.insert("matchedRuleId".into(), json!(rule.id));
        res.insert("accepted".into(), json!(true));
        res.insert("missingPaths".into(), json!(missing_paths));
        res.insert("alreadyBackedUpCount".into(), json!(skipped_count));
        res.insert("destinationLabel".into(), json!(rule.local_dir));
        let env = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_BACKUP_MANIFEST_RES,
            self.clock.now_ms(),
            res,
        );
        let _ = server.send_to_client(&peer_device_id, &env).await;
    }

    /// DHCP IP-drift healing for persisted outbound PC peers matched by
    /// `device_id` + constant-time `cert_fp`.
    pub async fn on_discovered_peers_updated(&self, peers: &[DiscoveredPeerRecord]) {
        let trusted = self.peer_ctx.list_trusted_devices();
        for disc in peers {
            if let Some(saved) = trusted.iter().find(|t| {
                t.outbound_mesh
                    && t.device_id == disc.device_id
                    && constant_time_eq(
                        &t.cert_fingerprint.to_ascii_lowercase(),
                        &disc.cert_fp.to_ascii_lowercase(),
                    )
            }) {
                if saved.last_known_host != disc.host || saved.last_known_port != disc.https_port {
                    self.pool
                        .update_peer_endpoint(&saved.device_id, disc.host.clone(), disc.https_port)
                        .await;
                    self.peer_ctx.update_peer_endpoint_persisted(
                        &saved.device_id,
                        disc.host.clone(),
                        disc.https_port,
                    );
                }
            }
        }
    }

    /// Disconnects outbound client session and revokes authorized backup dirs for `device_id`.
    pub fn on_peer_revoked(&self, device_id: &str) {
        self.pool.disconnect_peer(device_id);
        self.transfer
            .revoke_authorized_backup_dirs_for_peer(device_id);
        self.refresh_snapshot();
    }

    fn mark_rule_hash_synced(
        &self,
        rule_id: &str,
        sha256: String,
        kind: MeshActivityKind,
        title: String,
        detail: String,
    ) {
        let now_ms = self.clock.now_ms();
        let (rules_opt, snap) = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            let mut peer_name = String::new();
            let mut changed = false;
            if let Some(rule) = guard.sync_rules.iter_mut().find(|r| r.id == rule_id) {
                if !rule.synced_hashes.iter().any(|h| h == &sha256) {
                    if rule.synced_hashes.len() >= MAX_SYNCED_HASHES_PER_RULE {
                        rule.synced_hashes.remove(0);
                    }
                    rule.synced_hashes.push(sha256);
                }
                rule.synced_file_count = rule.synced_file_count.saturating_add(1);
                rule.last_sync_at_ms = Some(now_ms);
                peer_name = rule.peer_device_name.clone();
                changed = true;
            }
            if changed {
                push_activity(
                    &mut guard.activity_log,
                    kind,
                    title,
                    detail,
                    peer_name,
                    now_ms,
                );
            }
            (
                changed.then(|| guard.sync_rules.clone()),
                build_snapshot(&guard, self.peer_ctx.as_ref(), self.pool.as_ref()),
            )
        };
        if let Some(rules) = rules_opt {
            let _ = self.peer_ctx.save_sync_rules(rules);
        }
        let _ = self.snapshot_tx.send(snap);
    }

    fn record_activity(
        &self,
        kind: MeshActivityKind,
        title: String,
        detail: String,
        peer_device_name: String,
    ) {
        let now_ms = self.clock.now_ms();
        let snap = {
            let Ok(mut guard) = self.state.lock() else {
                return;
            };
            push_activity(
                &mut guard.activity_log,
                kind,
                title,
                detail,
                peer_device_name,
                now_ms,
            );
            build_snapshot(&guard, self.peer_ctx.as_ref(), self.pool.as_ref())
        };
        let _ = self.snapshot_tx.send(snap);
    }
}

impl OutboundTransferPeerLookup for MeshService {
    fn lookup_outbound_peer(&self, device_id: &str) -> Option<(StoredTrustedDevice, String)> {
        let local_id = self.peer_ctx.local_identity()?.device_id;
        let peer = self
            .peer_ctx
            .list_trusted_devices()
            .into_iter()
            .find(|d| d.device_id == device_id && d.outbound_mesh)?;
        Some((peer, local_id))
    }
}

impl BackupTransferCompletionHook for MeshService {
    fn on_backup_file_completed(
        &self,
        rule_id: String,
        peer_device_id: String,
        file_name: String,
        sha256: String,
    ) {
        let matched_id = self
            .state
            .lock()
            .ok()
            .and_then(|g| {
                let peer_rules: Vec<&MeshSyncRule> = g
                    .sync_rules
                    .iter()
                    .filter(|r| {
                        r.enabled
                            && r.kind == SyncRuleKind::AutoBackupInbox
                            && r.peer_device_id == peer_device_id
                    })
                    .collect();
                peer_rules
                    .iter()
                    .copied()
                    .find(|r| r.id == rule_id)
                    .or_else(|| {
                        if peer_rules.len() == 1 {
                            Some(peer_rules[0])
                        } else {
                            None
                        }
                    })
                    .map(|r| r.id.clone())
            })
            .unwrap_or(rule_id);
        self.mark_rule_hash_synced(
            &matched_id,
            sha256,
            MeshActivityKind::BackupSynced,
            "Auto-backup saved".to_string(),
            file_name,
        );
    }
}

fn is_ignored_watch_file(file_name: &str) -> bool {
    let lower = file_name.to_ascii_lowercase();
    lower.starts_with('.')
        || lower.starts_with("~$")
        || lower.ends_with(".lanbeam.part")
        || lower.ends_with(".tmp")
        || lower.ends_with(".crdownload")
        || lower.ends_with(".part")
}

fn push_activity(
    log: &mut Vec<MeshActivityItem>,
    kind: MeshActivityKind,
    title: String,
    detail: String,
    peer_device_name: String,
    timestamp_ms: i64,
) {
    log.insert(
        0,
        MeshActivityItem {
            id: Uuid::new_v4().to_string(),
            kind,
            title,
            detail,
            peer_device_name,
            timestamp_ms,
        },
    );
    log.truncate(MAX_MESH_ACTIVITY_LOG);
}

fn build_snapshot(
    state: &MeshInternalState,
    peer_ctx: &dyn MeshPeerContext,
    pool: &MeshClientPool,
) -> MeshSnapshot {
    let online = peer_ctx.online_peer_ids();
    let trusted = peer_ctx.list_trusted_devices();
    let mut peers: Vec<MeshPeerLinkView> = trusted
        .into_iter()
        .map(|d| {
            let is_online = online.iter().any(|id| id == &d.device_id);
            let (status, latency_ms) = if let Some((st, lat)) = pool.status_for(&d.device_id) {
                if is_online {
                    (PeerConnectionStatus::Connected, lat.or(Some(1)))
                } else {
                    (st, lat)
                }
            } else if is_online {
                (PeerConnectionStatus::Connected, Some(1))
            } else {
                (PeerConnectionStatus::Disconnected, None)
            };
            let active_rules_count = state
                .sync_rules
                .iter()
                .filter(|r| r.enabled && r.peer_device_id == d.device_id)
                .count();
            MeshPeerLinkView {
                device_id: d.device_id,
                device_name: d.device_name,
                platform: d.platform,
                outbound_mesh: d.outbound_mesh,
                status,
                latency_ms,
                mac_address: d.mac_address,
                last_known_host: d.last_known_host,
                active_rules_count,
            }
        })
        .collect();
    peers.sort_by(|a, b| a.device_name.cmp(&b.device_name));

    let sync_rules = state.sync_rules.iter().map(MeshSyncRule::to_view).collect();
    let active_rule_count = state.sync_rules.iter().filter(|r| r.enabled).count();

    MeshSnapshot {
        local_device_name: peer_ctx.local_device_name(),
        peers,
        sync_rules,
        active_rule_count,
        activity_log: state.activity_log.clone(),
    }
}
