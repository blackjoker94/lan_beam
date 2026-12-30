use std::path::Path;
use std::sync::{Arc, Mutex as StdMutex};

use tokio::sync::watch;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::Clock;
use crate::core::network::media_stream_routes::MediaStreamBridge;
use crate::core::platform::file_transfer_win::FileTransferPlatform;
use crate::core::protocol::constants::MAX_PINNED_MEDIA_ROOTS;
use crate::domain::entities::{PinnedMediaRoot, StreamSnapshot};

/// Narrow context trait decoupling [`StreamService`] from `HubService`.
pub trait StreamPeerContext: Send + Sync {
    fn load_pinned_roots(&self) -> Vec<PinnedMediaRoot>;
    fn save_pinned_roots(&self, roots: Vec<PinnedMediaRoot>) -> AppResult<()>;
    fn resolve_peer_name(&self, device_id: &str) -> Option<String>;
}

/// Phase 9 domain service managing user-pinned local media roots and live
/// `HTTP 206 Partial Content` streaming sessions.
pub struct StreamService {
    bridge: Arc<MediaStreamBridge>,
    platform: Arc<dyn FileTransferPlatform>,
    clock: Arc<dyn Clock>,
    peer_ctx: Arc<dyn StreamPeerContext>,
    roots: Arc<StdMutex<Vec<PinnedMediaRoot>>>,
    snapshot_tx: watch::Sender<StreamSnapshot>,
    snapshot_rx: watch::Receiver<StreamSnapshot>,
}

impl StreamService {
    pub fn new(
        platform: Arc<dyn FileTransferPlatform>,
        clock: Arc<dyn Clock>,
        peer_ctx: Arc<dyn StreamPeerContext>,
    ) -> Self {
        let bridge = Arc::new(MediaStreamBridge::new());
        let resolver_ctx = Arc::clone(&peer_ctx);
        bridge.set_peer_name_resolver(Arc::new(move |id| resolver_ctx.resolve_peer_name(id)));

        let initial_roots = peer_ctx.load_pinned_roots();
        let initial_snap = StreamSnapshot {
            roots: initial_roots.clone(),
            active_sessions: Vec::new(),
        };
        let (snapshot_tx, snapshot_rx) = watch::channel(initial_snap);
        Self {
            bridge,
            platform,
            clock,
            peer_ctx,
            roots: Arc::new(StdMutex::new(initial_roots)),
            snapshot_tx,
            snapshot_rx,
        }
    }

    pub fn bridge(&self) -> Arc<MediaStreamBridge> {
        Arc::clone(&self.bridge)
    }

    pub fn subscribe(&self) -> watch::Receiver<StreamSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> StreamSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    /// Loads persisted pinned media roots from the DPAPI vault and syncs the bridge.
    pub async fn sync_from_context(&self) {
        let loaded = self.peer_ctx.load_pinned_roots();
        if let Ok(mut guard) = self.roots.lock() {
            *guard = loaded.clone();
        }
        self.bridge.set_roots(loaded).await;
        self.publish_snapshot();
    }

    /// Subscribes to `MediaStreamBridge` live session updates until cancelled.
    pub fn start_bridge_listener(self: &Arc<Self>, cancel_token: CancellationToken) {
        let svc = Arc::clone(self);
        let mut rx = self.bridge.subscribe_changes();
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    ev = rx.recv() => {
                        match ev {
                            Ok(()) => svc.publish_snapshot(),
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                                svc.publish_snapshot();
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
                        }
                    }
                }
            }
        });
    }

    /// Opens a native Win32 folder picker to choose a folder to pin for streaming.
    pub async fn pick_media_root_folder(&self) -> AppResult<Option<String>> {
        let platform = Arc::clone(&self.platform);
        let default_dir = platform.default_download_directory()?;
        let picked =
            tokio::task::spawn_blocking(move || platform.pick_download_directory(&default_dir))
                .await
                .map_err(|e| AppError::Platform(format!("Folder picker task failed: {e}")))??;
        Ok(picked.map(|p| p.to_string_lossy().to_string()))
    }

    /// Pins a new local folder for authenticated zero-copy `HTTP 206` browsing.
    pub async fn add_pinned_root(
        &self,
        path: &str,
        label: Option<&str>,
    ) -> AppResult<StreamSnapshot> {
        let trimmed_path = path.trim();
        if trimmed_path.is_empty() {
            return Err(AppError::Validation("Select a folder to pin.".to_string()));
        }
        let dir = Path::new(trimmed_path).to_path_buf();
        let canonical = tokio::task::spawn_blocking(move || std::fs::canonicalize(&dir))
            .await
            .map_err(|e| AppError::Storage(format!("Failed inspecting folder: {e}")))?
            .map_err(|e| AppError::NotFound(format!("Folder does not exist: {e}")))?;

        let meta = tokio::fs::metadata(&canonical)
            .await
            .map_err(|e| AppError::Storage(format!("Cannot inspect folder: {e}")))?;
        if !meta.is_dir() {
            return Err(AppError::Validation(
                "Pinned path must be a directory.".to_string(),
            ));
        }

        let raw_canonical = canonical.to_string_lossy();
        let canonical_str = if let Some(rest) = raw_canonical.strip_prefix(r"\\?\") {
            if rest.starts_with(r"UNC\") {
                raw_canonical.into_owned()
            } else {
                rest.to_string()
            }
        } else {
            raw_canonical.into_owned()
        };
        let derived_label = label
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .or_else(|| {
                canonical
                    .file_name()
                    .and_then(|n| n.to_str())
                    .filter(|s| !s.is_empty())
                    .map(ToOwned::to_owned)
            })
            .unwrap_or_else(|| "Shared Folder".to_string());

        let new_roots = {
            let mut guard = self
                .roots
                .lock()
                .map_err(|_| AppError::Internal("Stream state lock poisoned.".to_string()))?;
            if guard.len() >= MAX_PINNED_MEDIA_ROOTS {
                return Err(AppError::Validation(
                    "Maximum number of pinned folders reached.".to_string(),
                ));
            }
            if guard
                .iter()
                .any(|r| r.path.eq_ignore_ascii_case(&canonical_str))
            {
                return Err(AppError::Validation(
                    "That folder is already pinned.".to_string(),
                ));
            }
            guard.push(PinnedMediaRoot {
                id: Uuid::new_v4().to_string(),
                label: derived_label,
                path: canonical_str,
                enabled: true,
                created_at_ms: self.clock.now_ms(),
            });
            guard.clone()
        };

        self.peer_ctx.save_pinned_roots(new_roots.clone())?;
        self.bridge.set_roots(new_roots).await;
        Ok(self.publish_and_return())
    }

    pub async fn toggle_pinned_root(
        &self,
        root_id: &str,
        enabled: bool,
    ) -> AppResult<StreamSnapshot> {
        let trimmed = root_id.trim();
        let new_roots = {
            let mut guard = self
                .roots
                .lock()
                .map_err(|_| AppError::Internal("Stream state lock poisoned.".to_string()))?;
            let Some(root) = guard.iter_mut().find(|r| r.id == trimmed) else {
                return Err(AppError::NotFound("Pinned folder not found.".to_string()));
            };
            root.enabled = enabled;
            guard.clone()
        };
        self.peer_ctx.save_pinned_roots(new_roots.clone())?;
        self.bridge.set_roots(new_roots).await;
        Ok(self.publish_and_return())
    }

    pub async fn remove_pinned_root(&self, root_id: &str) -> AppResult<StreamSnapshot> {
        let trimmed = root_id.trim();
        let new_roots = {
            let mut guard = self
                .roots
                .lock()
                .map_err(|_| AppError::Internal("Stream state lock poisoned.".to_string()))?;
            let before = guard.len();
            guard.retain(|r| r.id != trimmed);
            if guard.len() == before {
                return Err(AppError::NotFound("Pinned folder not found.".to_string()));
            }
            guard.clone()
        };
        self.peer_ctx.save_pinned_roots(new_roots.clone())?;
        self.bridge.set_roots(new_roots).await;
        Ok(self.publish_and_return())
    }

    pub fn stop_stream_session(&self, session_id: &str) -> StreamSnapshot {
        let _ = self.bridge.stop_session(session_id.trim());
        self.publish_and_return()
    }

    pub fn on_peer_revoked(&self, peer_device_id: &str) {
        self.bridge.stop_sessions_for_peer(peer_device_id);
        self.publish_snapshot();
    }

    fn publish_snapshot(&self) {
        let _ = self.publish_and_return();
    }

    fn publish_and_return(&self) -> StreamSnapshot {
        let roots = self.roots.lock().map(|g| g.clone()).unwrap_or_default();
        let active_sessions = self.bridge.active_sessions_snapshot();
        let snap = StreamSnapshot {
            roots,
            active_sessions,
        };
        let _ = self.snapshot_tx.send(snap.clone());
        snap
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::network::https_wss_server::SystemClock;
    use crate::core::platform::file_transfer_win::PickedFileItem;
    use std::path::PathBuf;

    struct NoopPlatform;
    impl FileTransferPlatform for NoopPlatform {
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
            Ok(std::env::temp_dir().join("LanBeamStreamTest"))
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

    struct StubStreamCtx;
    impl StreamPeerContext for StubStreamCtx {
        fn load_pinned_roots(&self) -> Vec<PinnedMediaRoot> {
            Vec::new()
        }
        fn save_pinned_roots(&self, _roots: Vec<PinnedMediaRoot>) -> AppResult<()> {
            Ok(())
        }
        fn resolve_peer_name(&self, _device_id: &str) -> Option<String> {
            None
        }
    }

    #[tokio::test]
    async fn add_pinned_root_strips_windows_verbatim_prefix() {
        let dir = tempfile::tempdir().expect("tempdir");
        let svc = StreamService::new(
            Arc::new(NoopPlatform),
            Arc::new(SystemClock),
            Arc::new(StubStreamCtx),
        );
        let snap = svc
            .add_pinned_root(&dir.path().to_string_lossy(), Some("Movies"))
            .await
            .expect("add_pinned_root");
        assert_eq!(snap.roots.len(), 1);
        assert!(!snap.roots[0].path.starts_with(r"\\?\"));
    }
}
