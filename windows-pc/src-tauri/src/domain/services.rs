use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::{Arc, Mutex as StdMutex};

use tokio::sync::{watch, RwLock};
use tokio_util::sync::CancellationToken;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::{
    HttpsWssServer, ServerCallbacks, ServerPairingSessionState, SystemClock,
};
use crate::core::network::mesh_client::{MeshClientCallbacks, MeshClientPool};
use crate::core::network::nic_enumerator::NicEnumerator;
use crate::core::network::udp_discovery::{
    DiscoveredPeerRecord, DiscoveryIdentity, UdpDiscoveryService,
};
use crate::core::network::udp_input_listener::UdpInputListener;
use crate::core::network::wol::UdpWolService;
use crate::core::platform::audio_endpoints_win::WindowsAudioOutputService;
use crate::core::platform::audio_loopback_win::WindowsWasapiLoopbackService;
use crate::core::platform::audio_render_win::WindowsWasapiMicSink;
use crate::core::platform::autostart_win::{AutostartService, WindowsRegistryAutostartService};
use crate::core::platform::clipboard_win::{ClipboardProvider, UrlLauncher};
use crate::core::platform::file_transfer_win::WindowsFileTransferPlatform;
use crate::core::platform::input_send_win::WindowsInputControlService;
use crate::core::platform::media_control_win::{MediaControlService, WindowsMediaControlService};
use crate::core::platform::power_control_win::{PowerTimerService, WindowsPowerActionExecutor};
use crate::core::platform::screen_capture_win::WindowsScreenCaptureService;
use crate::core::platform::telemetry_win::WindowsSystemTelemetryService;
use crate::core::protocol::constants::{
    supported_capabilities_vec, DEFAULT_HTTPS_PORT, INPUT_UDP_PORT, MEDIA_UDP_PORT,
    PAIRING_SESSION_TTL_SECS,
};
use crate::core::protocol::pairing_qr::{render_qr_svg, PairingQrPayload};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::cert_service::{generate_identity, DeviceIdentityMaterial};
use crate::core::security::credential_store::{CredentialStore, VaultData};
use crate::domain::capture_service::{CapturePeerContext, CaptureService};
use crate::domain::clipboard_service::{
    ClipboardPeerContext, ClipboardService, AUTO_SYNC_POLL_INTERVAL,
};
use crate::domain::continuity_service::{
    ContinuityPeerContext, ContinuityService, OtpClipboardWriter,
};
use crate::domain::entities::{
    CaptureSettings, ContinuitySettings, CustomMacro, DiscoveredPeer, HubSnapshot, LocalDeviceInfo,
    MeshSyncRule, PairingSessionView, PeerConnectionStatus, PeerSessionView, PinnedMediaRoot,
    StoredTrustedDevice,
};
use crate::domain::hud_service::{HudPeerContext, HudService};
use crate::domain::input_service::{InputPeerContext, InputService};
use crate::domain::mesh_service::{MeshPeerContext, MeshService};
use crate::domain::remote_service::{RemotePeerContext, RemoteService};
use crate::domain::stream_service::{StreamPeerContext, StreamService};
use crate::domain::transfer_service::{
    BackupTransferCompletionHook, OutboundTransferPeerLookup, TransferPeerContext, TransferService,
};

struct RuntimeState {
    vault: VaultData,
    local_info: Option<LocalDeviceInfo>,
    active_session: Option<ServerPairingSessionState>,
    connected_clients: HashSet<String>,
    discovered_peers: Vec<DiscoveredPeerRecord>,
    last_error: Option<String>,
    autostart_enabled: bool,
}

struct HubCallbacks {
    runtime: Arc<StdMutex<RuntimeState>>,
    store: Arc<dyn CredentialStore>,
    snapshot_tx: watch::Sender<HubSnapshot>,
    clipboard: Arc<ClipboardService>,
    transfer: Arc<TransferService>,
    remote: Arc<RemoteService>,
    input: Arc<InputService>,
    hud: Arc<HudService>,
    continuity: Arc<ContinuityService>,
    mesh: Arc<MeshService>,
    stream: Arc<StreamService>,
    capture: Arc<CaptureService>,
}

struct RuntimePeerContext {
    runtime: Arc<StdMutex<RuntimeState>>,
    store: Arc<dyn CredentialStore>,
    clipboard_ref: Arc<StdMutex<Option<Arc<ClipboardService>>>>,
}

impl ClipboardPeerContext for RuntimePeerContext {
    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }

    fn active_target_peer_id(&self) -> Option<String> {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.active_target_id.clone())
    }

    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.runtime.lock().ok().and_then(|g| {
            g.vault
                .trusted_devices
                .get(device_id)
                .map(|d| d.device_name.clone())
        })
    }

    fn load_auto_sync_peer_ids(&self) -> HashSet<String> {
        self.runtime
            .lock()
            .map(|g| g.vault.auto_sync_peer_ids.clone())
            .unwrap_or_default()
    }

    fn save_auto_sync_peer_ids(&self, peer_ids: HashSet<String>) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        guard.vault.auto_sync_peer_ids = peer_ids;
        self.store.save(&guard.vault)
    }
}

impl TransferPeerContext for RuntimePeerContext {
    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }

    fn active_target_peer_id(&self) -> Option<String> {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.active_target_id.clone())
    }

    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.runtime.lock().ok().and_then(|g| {
            g.vault
                .trusted_devices
                .get(device_id)
                .map(|d| d.device_name.clone())
        })
    }

    fn load_download_directory(&self) -> Option<String> {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.download_directory.clone())
    }

    fn save_download_directory(&self, dir: String) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        guard.vault.download_directory = Some(dir);
        self.store.save(&guard.vault)
    }
}

impl RemotePeerContext for RuntimePeerContext {
    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }
}

impl InputPeerContext for RuntimePeerContext {
    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }

    fn lookup_peer_auth_token(&self, device_id: &str) -> Option<String> {
        let guard = self.runtime.lock().ok()?;
        guard
            .vault
            .trusted_devices
            .get(device_id)
            .map(|d| d.auth_token.clone())
    }

    fn load_custom_macros(&self) -> Option<Vec<CustomMacro>> {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.custom_macros.clone())
    }

    fn save_custom_macros(&self, macros: Vec<CustomMacro>) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        guard.vault.custom_macros = Some(macros);
        self.store.save(&guard.vault)
    }

    fn open_macro_url(&self, url: &str) -> AppResult<()> {
        let cb = self
            .clipboard_ref
            .lock()
            .ok()
            .and_then(|g| g.clone())
            .ok_or_else(|| AppError::Platform("URL launcher not ready.".into()))?;
        cb.open_url_locally(url)
    }

    fn pick_macro_app_path(&self) -> AppResult<Option<String>> {
        let platform = WindowsFileTransferPlatform::new();
        let files =
            crate::core::platform::file_transfer_win::FileTransferPlatform::pick_files(&platform)?;
        Ok(files
            .into_iter()
            .next()
            .map(|f| f.path.to_string_lossy().to_string()))
    }
}

impl HudPeerContext for RuntimePeerContext {
    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }

    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.runtime.lock().ok().and_then(|g| {
            g.vault
                .trusted_devices
                .get(device_id)
                .map(|d| d.device_name.clone())
        })
    }
}

impl ContinuityPeerContext for RuntimePeerContext {
    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }

    fn active_target_peer_id(&self) -> Option<String> {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.active_target_id.clone())
    }

    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.runtime.lock().ok().and_then(|g| {
            g.vault
                .trusted_devices
                .get(device_id)
                .map(|d| d.device_name.clone())
        })
    }

    fn load_continuity_settings(&self) -> ContinuitySettings {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.continuity_settings)
            .unwrap_or_default()
    }

    fn save_continuity_settings(&self, settings: ContinuitySettings) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        guard.vault.continuity_settings = Some(settings);
        self.store.save(&guard.vault)
    }
}

impl MeshPeerContext for RuntimePeerContext {
    fn local_identity(&self) -> Option<DeviceIdentityMaterial> {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.identity.clone())
    }

    fn local_device_name(&self) -> String {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.local_info.as_ref().map(|i| i.device_name.clone()))
            .unwrap_or_else(resolve_device_name)
    }

    fn local_https_port(&self) -> u16 {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.local_info.as_ref().map(|i| i.https_port))
            .unwrap_or(DEFAULT_HTTPS_PORT)
    }

    fn list_trusted_devices(&self) -> Vec<StoredTrustedDevice> {
        self.runtime
            .lock()
            .map(|g| g.vault.trusted_devices.values().cloned().collect())
            .unwrap_or_default()
    }

    fn save_trusted_device(&self, device: StoredTrustedDevice) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        let id = device.device_id.clone();
        guard.vault.trusted_devices.insert(id.clone(), device);
        if guard.vault.active_target_id.is_none() {
            guard.vault.active_target_id = Some(id);
        }
        self.store.save(&guard.vault)
    }

    fn update_peer_endpoint_persisted(&self, device_id: &str, host: String, port: u16) {
        if let Ok(mut guard) = self.runtime.lock() {
            if let Some(dev) = guard.vault.trusted_devices.get_mut(device_id) {
                dev.last_known_host = host;
                dev.last_known_port = port;
                let _ = self.store.save(&guard.vault);
            }
        }
    }

    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }

    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.runtime.lock().ok().and_then(|g| {
            g.vault
                .trusted_devices
                .get(device_id)
                .map(|d| d.device_name.clone())
        })
    }

    fn load_sync_rules(&self) -> Vec<MeshSyncRule> {
        self.runtime
            .lock()
            .map(|g| g.vault.mesh_sync_rules.clone())
            .unwrap_or_default()
    }

    fn save_sync_rules(&self, rules: Vec<MeshSyncRule>) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        guard.vault.mesh_sync_rules = rules;
        self.store.save(&guard.vault)
    }
}

impl StreamPeerContext for RuntimePeerContext {
    fn load_pinned_roots(&self) -> Vec<PinnedMediaRoot> {
        self.runtime
            .lock()
            .map(|g| g.vault.pinned_media_roots.clone())
            .unwrap_or_default()
    }

    fn save_pinned_roots(&self, roots: Vec<PinnedMediaRoot>) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        guard.vault.pinned_media_roots = roots;
        self.store.save(&guard.vault)
    }

    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.runtime.lock().ok().and_then(|g| {
            g.vault
                .trusted_devices
                .get(device_id)
                .map(|d| d.device_name.clone())
        })
    }
}

impl CapturePeerContext for RuntimePeerContext {
    fn online_peer_ids(&self) -> Vec<String> {
        self.runtime
            .lock()
            .map(|g| g.connected_clients.iter().cloned().collect())
            .unwrap_or_default()
    }

    fn lookup_peer_auth_token(&self, device_id: &str) -> Option<String> {
        let guard = self.runtime.lock().ok()?;
        guard
            .vault
            .trusted_devices
            .get(device_id)
            .map(|d| d.auth_token.clone())
    }

    fn resolve_peer_name(&self, device_id: &str) -> Option<String> {
        self.runtime.lock().ok().and_then(|g| {
            g.vault
                .trusted_devices
                .get(device_id)
                .map(|d| d.device_name.clone())
        })
    }

    fn load_capture_settings(&self) -> CaptureSettings {
        self.runtime
            .lock()
            .ok()
            .and_then(|g| g.vault.capture_settings)
            .unwrap_or_default()
    }

    fn save_capture_settings(&self, settings: CaptureSettings) -> AppResult<()> {
        let mut guard = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
        guard.vault.capture_settings = Some(settings);
        self.store.save(&guard.vault)
    }
}

impl MeshClientCallbacks for HubCallbacks {
    fn on_peer_status_changed(
        &self,
        _device_id: &str,
        _status: PeerConnectionStatus,
        _latency_ms: Option<u64>,
    ) {
        let snapshot = {
            let Ok(guard) = self.runtime.lock() else {
                return;
            };
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
        self.mesh.refresh_snapshot();
    }

    fn on_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        ServerCallbacks::on_incoming_envelope(self, peer_device_id, envelope);
    }

    fn on_peer_revoked_remote(&self, device_id: &str) {
        let _ = self.on_client_revoked(device_id);
    }
}

impl ServerCallbacks for HubCallbacks {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String> {
        let guard = self.runtime.lock().ok()?;
        guard
            .vault
            .trusted_devices
            .get(device_id)
            .map(|d| d.auth_token.clone())
    }

    fn on_client_paired(&self, credential: StoredTrustedDevice) -> AppResult<()> {
        let snapshot = {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            let id = credential.device_id.clone();
            guard.vault.trusted_devices.insert(id.clone(), credential);
            if guard.vault.active_target_id.is_none() {
                guard.vault.active_target_id = Some(id);
            }
            self.store.save(&guard.vault)?;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
        self.mesh.refresh_snapshot();
        Ok(())
    }

    fn on_client_revoked(&self, device_id: &str) -> AppResult<()> {
        let snapshot = {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            guard.vault.trusted_devices.remove(device_id);
            guard.vault.auto_sync_peer_ids.remove(device_id);
            if guard.vault.active_target_id.as_deref() == Some(device_id) {
                guard.vault.active_target_id = guard.vault.trusted_devices.keys().next().cloned();
            }
            self.store.save(&guard.vault)?;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
        self.clipboard.sync_auto_sync_from_context();
        self.input.on_peer_revoked(device_id);
        self.hud.on_peer_revoked(device_id);
        self.continuity.on_peer_revoked(device_id);
        self.mesh.on_peer_revoked(device_id);
        self.stream.on_peer_revoked(device_id);
        self.capture.on_peer_revoked(device_id);
        Ok(())
    }

    fn on_pairing_session_changed(&self, session: Option<ServerPairingSessionState>) {
        let snapshot = {
            let Ok(mut guard) = self.runtime.lock() else {
                return;
            };
            guard.active_session = session;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
    }

    fn on_connected_clients_changed(&self, client_ids: HashSet<String>) {
        let snapshot = {
            let Ok(mut guard) = self.runtime.lock() else {
                return;
            };
            guard.connected_clients = client_ids;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
        self.mesh.refresh_snapshot();
    }

    fn on_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope) {
        if envelope.event_type.starts_with("transfer.") {
            let transfer = Arc::clone(&self.transfer);
            tokio::spawn(async move {
                transfer
                    .handle_incoming_envelope(peer_device_id, envelope)
                    .await;
            });
            return;
        }
        if envelope.event_type.starts_with("media.") || envelope.event_type.starts_with("power.") {
            let remote = Arc::clone(&self.remote);
            tokio::spawn(async move {
                remote
                    .handle_incoming_envelope(peer_device_id, envelope)
                    .await;
            });
            return;
        }
        if envelope.event_type.starts_with("input.") {
            let input = Arc::clone(&self.input);
            tokio::spawn(async move {
                input
                    .handle_incoming_envelope(peer_device_id, envelope)
                    .await;
            });
            return;
        }
        if envelope.event_type.starts_with("hud.") || envelope.event_type.starts_with("audio.") {
            let hud = Arc::clone(&self.hud);
            tokio::spawn(async move {
                hud.handle_incoming_envelope(peer_device_id, envelope).await;
            });
            return;
        }
        if envelope.event_type.starts_with("continuity.") {
            let continuity = Arc::clone(&self.continuity);
            tokio::spawn(async move {
                continuity
                    .handle_incoming_envelope(peer_device_id, envelope)
                    .await;
            });
            return;
        }
        if envelope.event_type.starts_with("backup.") {
            let mesh = Arc::clone(&self.mesh);
            tokio::spawn(async move {
                mesh.handle_incoming_envelope(peer_device_id, envelope)
                    .await;
            });
            return;
        }
        if envelope.event_type.starts_with("capture.") {
            let capture = Arc::clone(&self.capture);
            tokio::spawn(async move {
                capture
                    .handle_incoming_envelope(peer_device_id, envelope)
                    .await;
            });
            return;
        }
        let clipboard = Arc::clone(&self.clipboard);
        tokio::spawn(async move {
            clipboard
                .handle_incoming_envelope(peer_device_id, envelope)
                .await;
        });
    }
}

/// Core domain service orchestrating identity, encrypted DPAPI vault, TLS 1.3
/// HTTPS/WSS server, UDP LAN discovery, clipboard beams, file drops, remote control,
/// and reactive updates.
pub struct HubService {
    store: Arc<dyn CredentialStore>,
    nic_enumerator: Arc<dyn NicEnumerator>,
    autostart: Arc<dyn AutostartService>,
    discovery: Arc<UdpDiscoveryService>,
    clipboard: Arc<ClipboardService>,
    transfer: Arc<TransferService>,
    remote: Arc<RemoteService>,
    input: Arc<InputService>,
    hud: Arc<HudService>,
    continuity: Arc<ContinuityService>,
    mesh: Arc<MeshService>,
    stream: Arc<StreamService>,
    capture: Arc<CaptureService>,
    runtime: Arc<StdMutex<RuntimeState>>,
    snapshot_tx: watch::Sender<HubSnapshot>,
    snapshot_rx: watch::Receiver<HubSnapshot>,
    server: Arc<RwLock<Option<Arc<HttpsWssServer>>>>,
    cancel_token: CancellationToken,
}

impl HubService {
    pub fn new(
        store: Arc<dyn CredentialStore>,
        nic_enumerator: Arc<dyn NicEnumerator>,
        clipboard_provider: Arc<dyn ClipboardProvider>,
        cancel_token: CancellationToken,
    ) -> Self {
        Self::with_autostart(
            store,
            nic_enumerator,
            clipboard_provider,
            Arc::new(WindowsRegistryAutostartService::new()),
            cancel_token,
        )
    }

    pub fn with_autostart(
        store: Arc<dyn CredentialStore>,
        nic_enumerator: Arc<dyn NicEnumerator>,
        clipboard_provider: Arc<dyn ClipboardProvider>,
        autostart: Arc<dyn AutostartService>,
        cancel_token: CancellationToken,
    ) -> Self {
        let autostart_enabled = autostart.is_enabled();
        let (snapshot_tx, snapshot_rx) = watch::channel(HubSnapshot {
            autostart_enabled,
            ..HubSnapshot::default()
        });
        let discovery = Arc::new(UdpDiscoveryService::with_default_port(Arc::clone(
            &nic_enumerator,
        )));
        let runtime = Arc::new(StdMutex::new(RuntimeState {
            vault: VaultData::default(),
            local_info: None,
            active_session: None,
            connected_clients: HashSet::new(),
            discovered_peers: Vec::new(),
            last_error: None,
            autostart_enabled,
        }));
        let server = Arc::new(RwLock::new(None));
        let clipboard_ref = Arc::new(StdMutex::new(None));
        let peer_ctx = Arc::new(RuntimePeerContext {
            runtime: Arc::clone(&runtime),
            store: Arc::clone(&store),
            clipboard_ref: Arc::clone(&clipboard_ref),
        });
        let clipboard = Arc::new(ClipboardService::new(
            clipboard_provider,
            Arc::new(SystemClock),
            Arc::clone(&server),
            Arc::clone(&peer_ctx) as Arc<dyn ClipboardPeerContext>,
        ));
        if let Ok(mut g) = clipboard_ref.lock() {
            *g = Some(Arc::clone(&clipboard));
        }
        let transfer_platform: Arc<
            dyn crate::core::platform::file_transfer_win::FileTransferPlatform,
        > = Arc::new(WindowsFileTransferPlatform::new());
        let transfer = Arc::new(TransferService::new(
            Arc::clone(&transfer_platform),
            Arc::new(SystemClock),
            Arc::clone(&server),
            Arc::clone(&peer_ctx) as Arc<dyn TransferPeerContext>,
        ));
        let power_timer = Arc::new(PowerTimerService::new(
            Arc::new(WindowsPowerActionExecutor),
            Arc::new(SystemClock),
            cancel_token.clone(),
        ));
        let media_service: Arc<dyn MediaControlService> =
            Arc::new(WindowsMediaControlService::new());
        let remote = Arc::new(RemoteService::new(
            Arc::clone(&media_service),
            power_timer,
            Arc::new(SystemClock),
            Arc::clone(&server),
            Arc::clone(&peer_ctx) as Arc<dyn RemotePeerContext>,
        ));
        let input = Arc::new(InputService::new(
            Arc::new(WindowsInputControlService::new()),
            Arc::new(UdpInputListener::new()),
            Arc::new(SystemClock),
            Arc::clone(&server),
            Arc::clone(&peer_ctx) as Arc<dyn InputPeerContext>,
        ));
        let hud = Arc::new(HudService::new(
            Arc::new(WindowsSystemTelemetryService::new()),
            Arc::new(WindowsAudioOutputService::new()),
            Arc::new(UdpWolService::new(Arc::clone(&nic_enumerator))),
            Arc::new(SystemClock),
            Arc::clone(&server),
            Arc::clone(&peer_ctx) as Arc<dyn HudPeerContext>,
        ));
        let continuity = Arc::new(ContinuityService::new(
            media_service,
            Arc::clone(&clipboard) as Arc<dyn OtpClipboardWriter>,
            Arc::new(SystemClock),
            Arc::clone(&server),
            Arc::clone(&peer_ctx) as Arc<dyn ContinuityPeerContext>,
        ));
        let mesh = Arc::new(MeshService::new(
            Arc::new(MeshClientPool::new()),
            Arc::clone(&transfer),
            Arc::clone(&transfer_platform),
            Arc::new(SystemClock),
            Arc::clone(&server),
            Arc::clone(&peer_ctx) as Arc<dyn MeshPeerContext>,
        ));
        let stream = Arc::new(StreamService::new(
            transfer_platform,
            Arc::new(SystemClock),
            Arc::clone(&peer_ctx) as Arc<dyn StreamPeerContext>,
        ));
        let capture = Arc::new(CaptureService::with_audio_loopback(
            Arc::new(WindowsScreenCaptureService::new()),
            Arc::new(WindowsWasapiMicSink::new()),
            Arc::new(WindowsWasapiLoopbackService::new()),
            Arc::clone(&server),
            peer_ctx as Arc<dyn CapturePeerContext>,
        ));
        transfer.set_outbound_peer_lookup(Arc::clone(&mesh) as Arc<dyn OutboundTransferPeerLookup>);
        transfer
            .set_backup_completion_hook(Arc::clone(&mesh) as Arc<dyn BackupTransferCompletionHook>);

        Self {
            store,
            nic_enumerator,
            autostart,
            discovery,
            clipboard,
            transfer,
            remote,
            input,
            hud,
            continuity,
            mesh,
            stream,
            capture,
            runtime,
            snapshot_tx,
            snapshot_rx,
            server,
            cancel_token,
        }
    }

    pub fn clipboard(&self) -> Arc<ClipboardService> {
        Arc::clone(&self.clipboard)
    }

    pub fn transfer(&self) -> Arc<TransferService> {
        Arc::clone(&self.transfer)
    }

    pub fn remote(&self) -> Arc<RemoteService> {
        Arc::clone(&self.remote)
    }

    pub fn input(&self) -> Arc<InputService> {
        Arc::clone(&self.input)
    }

    pub fn hud(&self) -> Arc<HudService> {
        Arc::clone(&self.hud)
    }

    pub fn continuity(&self) -> Arc<ContinuityService> {
        Arc::clone(&self.continuity)
    }

    pub fn mesh(&self) -> Arc<MeshService> {
        Arc::clone(&self.mesh)
    }

    pub fn stream(&self) -> Arc<StreamService> {
        Arc::clone(&self.stream)
    }

    pub fn capture(&self) -> Arc<CaptureService> {
        Arc::clone(&self.capture)
    }

    pub fn set_url_launcher(&self, launcher: Arc<dyn UrlLauncher>) {
        self.clipboard.set_url_launcher(launcher);
    }

    pub fn subscribe(&self) -> watch::Receiver<HubSnapshot> {
        self.snapshot_rx.clone()
    }

    pub fn snapshot(&self) -> HubSnapshot {
        self.snapshot_rx.borrow().clone()
    }

    pub fn is_autostart_enabled(&self) -> bool {
        self.runtime
            .lock()
            .map(|g| g.autostart_enabled)
            .unwrap_or_else(|_| self.autostart.is_enabled())
    }

    pub fn set_autostart_enabled(&self, enabled: bool) -> AppResult<bool> {
        let actual = self.autostart.set_enabled(enabled)?;
        let snapshot = {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            guard.autostart_enabled = actual;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
        Ok(actual)
    }

    pub async fn start(&self) -> AppResult<HubSnapshot> {
        let mut vault = self.store.load()?;
        let identity: DeviceIdentityMaterial = match vault.identity.clone() {
            Some(existing) => existing,
            None => {
                let generated = generate_identity()?;
                vault.identity = Some(generated.clone());
                self.store.save(&vault)?;
                generated
            }
        };

        let device_name = resolve_device_name();
        let local_ips = self.nic_enumerator.local_ipv4_addresses();
        let mac_address = self.nic_enumerator.primary_mac_address();

        {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            guard.vault = vault;
        }
        self.clipboard.sync_auto_sync_from_context();
        self.continuity.sync_settings_from_context();
        self.input.sync_macros_from_context();
        self.mesh.sync_from_context();
        self.stream.sync_from_context().await;
        let _ = self.transfer.initialize();

        let callbacks = Arc::new(HubCallbacks {
            runtime: Arc::clone(&self.runtime),
            store: Arc::clone(&self.store),
            snapshot_tx: self.snapshot_tx.clone(),
            clipboard: Arc::clone(&self.clipboard),
            transfer: Arc::clone(&self.transfer),
            remote: Arc::clone(&self.remote),
            input: Arc::clone(&self.input),
            hud: Arc::clone(&self.hud),
            continuity: Arc::clone(&self.continuity),
            mesh: Arc::clone(&self.mesh),
            stream: Arc::clone(&self.stream),
            capture: Arc::clone(&self.capture),
        });
        self.mesh
            .set_client_callbacks(Arc::clone(&callbacks) as Arc<dyn MeshClientCallbacks>);

        let server = Arc::new(HttpsWssServer::with_defaults(
            identity.clone(),
            device_name.clone(),
            mac_address.clone(),
            callbacks,
        ));
        server
            .set_file_transfer_bridge(self.transfer.bridge())
            .await;
        server.set_media_stream_bridge(self.stream.bridge()).await;
        server.set_capture_bridge(self.capture.bridge()).await;
        server
            .set_clipboard_image_bridge(self.clipboard.image_bridge())
            .await;
        self.transfer
            .start_bridge_listener(self.cancel_token.clone());
        self.stream.start_bridge_listener(self.cancel_token.clone());
        let _ = self.remote.initialize().await;
        self.remote
            .start_background_tasks(self.cancel_token.clone());
        let udp_bind = SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), INPUT_UDP_PORT);
        let _ = self.input.start(udp_bind, self.cancel_token.clone()).await;
        let udp_mic_bind = SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), MEDIA_UDP_PORT);
        self.capture
            .start(udp_mic_bind, self.cancel_token.clone())
            .await;
        let _ = self.hud.initialize().await;
        self.hud.start_background_tasks(self.cancel_token.clone());

        let bind_addr = SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), DEFAULT_HTTPS_PORT);
        let bound_port = server.start(bind_addr, self.cancel_token.clone()).await?;
        *self.server.write().await = Some(Arc::clone(&server));
        self.mesh.start_background_tasks(self.cancel_token.clone());

        let info = LocalDeviceInfo {
            device_id: identity.device_id.clone(),
            device_name: device_name.clone(),
            platform: "windows".to_string(),
            cert_fingerprint: identity.cert_fingerprint.clone(),
            local_ipv4s: local_ips,
            https_port: bound_port,
            is_server_listening: true,
            capabilities: supported_capabilities_vec(),
            mac_address: mac_address.clone(),
        };

        {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            guard.local_info = Some(info);
            guard.last_error = None;
        }

        // Start UDP LAN discovery (non-fatal if port is already bound by another instance).
        let discovery_identity = DiscoveryIdentity {
            device_id: identity.device_id,
            device_name,
            platform: "windows".to_string(),
            https_port: bound_port,
            cert_fp: identity.cert_fingerprint,
            capabilities: supported_capabilities_vec(),
            mac_address,
        };
        if self
            .discovery
            .start(discovery_identity, self.cancel_token.clone())
            .is_ok()
        {
            let mut peers_rx = self.discovery.subscribe();
            let runtime = Arc::clone(&self.runtime);
            let snapshot_tx = self.snapshot_tx.clone();
            let mesh_for_disc = Arc::clone(&self.mesh);
            let cancel = self.cancel_token.clone();
            tokio::spawn(async move {
                loop {
                    tokio::select! {
                        _ = cancel.cancelled() => break,
                        changed = peers_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let peers = peers_rx.borrow().clone();
                            mesh_for_disc.on_discovered_peers_updated(&peers).await;
                            let snapshot = {
                                let Ok(mut guard) = runtime.lock() else {
                                    continue;
                                };
                                guard.discovered_peers = peers;
                                build_snapshot(&guard, Some(mesh_for_disc.pool().as_ref()))
                            };
                            let _ = snapshot_tx.send(snapshot);
                        }
                    }
                }
            });
        }

        // Spawn Phase 2 Auto-Sync clipboard poller scoped to cancellation token.
        let clipboard_for_poll = Arc::clone(&self.clipboard);
        let cancel_for_poll = self.cancel_token.clone();
        tokio::spawn(async move {
            let mut interval = tokio::time::interval(AUTO_SYNC_POLL_INTERVAL);
            loop {
                tokio::select! {
                    _ = cancel_for_poll.cancelled() => break,
                    _ = interval.tick() => {
                        clipboard_for_poll.poll_clipboard_for_auto_sync().await;
                    }
                }
            }
        });

        // Open an initial ephemeral pairing session so the Hub Orb QR is ready immediately.
        let _ = server.open_pairing_session().await;
        self.publish_snapshot()
    }

    pub async fn open_pairing_session(&self) -> AppResult<PairingSessionView> {
        let server = self
            .server
            .read()
            .await
            .clone()
            .ok_or_else(|| AppError::Platform("LanBeam server is not running.".to_string()))?;

        let refreshed_ips = self.nic_enumerator.local_ipv4_addresses();
        {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            if let Some(info) = guard.local_info.as_mut() {
                info.local_ipv4s = refreshed_ips;
            }
        }

        let session = server.open_pairing_session().await;
        let info = self
            .runtime
            .lock()
            .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?
            .local_info
            .clone()
            .ok_or_else(|| AppError::Platform("Local device info unavailable.".to_string()))?;

        build_pairing_session_view(&info, &session)
    }

    pub async fn close_pairing_session(&self) -> AppResult<()> {
        if let Some(server) = self.server.read().await.clone() {
            server.close_pairing_session().await;
        }
        Ok(())
    }

    pub fn refresh_discovery(&self) {
        self.discovery.trigger_probe();
    }

    pub async fn unpair_device(&self, device_id: &str) -> AppResult<()> {
        let trimmed = device_id.trim();
        if trimmed.is_empty() {
            return Err(AppError::Validation("Device ID is required.".to_string()));
        }

        if let Some(server) = self.server.read().await.clone() {
            server.disconnect_and_revoke_client(trimmed).await;
        }

        let snapshot = {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            guard.vault.trusted_devices.remove(trimmed);
            guard.vault.auto_sync_peer_ids.remove(trimmed);
            if guard.vault.active_target_id.as_deref() == Some(trimmed) {
                guard.vault.active_target_id = guard.vault.trusted_devices.keys().next().cloned();
            }
            self.store.save(&guard.vault)?;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
        self.clipboard.sync_auto_sync_from_context();
        self.input.on_peer_revoked(trimmed);
        self.hud.on_peer_revoked(trimmed);
        self.continuity.on_peer_revoked(trimmed);
        self.mesh.on_peer_revoked(trimmed);
        self.stream.on_peer_revoked(trimmed);
        self.capture.on_peer_revoked(trimmed);
        Ok(())
    }

    pub fn select_active_target(&self, device_id: &str) -> AppResult<()> {
        let trimmed = device_id.trim();
        let snapshot = {
            let mut guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            if !guard.vault.trusted_devices.contains_key(trimmed) {
                return Err(AppError::NotFound(
                    "Selected device is not paired.".to_string(),
                ));
            }
            guard.vault.active_target_id = Some(trimmed.to_string());
            self.store.save(&guard.vault)?;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot);
        Ok(())
    }

    pub fn set_startup_error(&self, message: String) {
        if let Ok(mut guard) = self.runtime.lock() {
            guard.last_error = Some(message);
            let snapshot = build_snapshot(&guard, Some(self.mesh.pool().as_ref()));
            let _ = self.snapshot_tx.send(snapshot);
        }
    }

    pub async fn shutdown(&self) {
        self.cancel_token.cancel();
        if let Some(server) = self.server.read().await.clone() {
            server.shutdown();
        }
    }

    fn publish_snapshot(&self) -> AppResult<HubSnapshot> {
        let snapshot = {
            let guard = self
                .runtime
                .lock()
                .map_err(|_| AppError::Internal("Hub state lock poisoned.".to_string()))?;
            build_snapshot(&guard, Some(self.mesh.pool().as_ref()))
        };
        let _ = self.snapshot_tx.send(snapshot.clone());
        Ok(snapshot)
    }
}

fn build_snapshot(state: &RuntimeState, mesh_pool: Option<&MeshClientPool>) -> HubSnapshot {
    let active_target = state.vault.active_target_id.clone();
    let active_session = match (&state.local_info, &state.active_session) {
        (Some(info), Some(sess)) => build_pairing_session_view(info, sess).ok(),
        _ => None,
    };

    let mut peer_sessions: Vec<PeerSessionView> = state
        .vault
        .trusted_devices
        .values()
        .map(|stored| {
            let online = state.connected_clients.contains(&stored.device_id);
            let (status, latency_ms) =
                if let Some((st, lat)) = mesh_pool.and_then(|p| p.status_for(&stored.device_id)) {
                    if online {
                        (PeerConnectionStatus::Connected, lat.or(Some(1)))
                    } else {
                        (st, lat)
                    }
                } else if online {
                    (PeerConnectionStatus::Connected, Some(1))
                } else {
                    (PeerConnectionStatus::Disconnected, None)
                };
            PeerSessionView {
                device: stored.to_public(),
                status,
                latency_ms,
                is_active_target: active_target.as_deref() == Some(stored.device_id.as_str()),
            }
        })
        .collect();
    peer_sessions.sort_by(|a, b| a.device.device_name.cmp(&b.device.device_name));

    let discovered_peers: Vec<DiscoveredPeer> = state
        .discovered_peers
        .iter()
        .map(|r| DiscoveredPeer {
            device_id: r.device_id.clone(),
            device_name: r.device_name.clone(),
            platform: r.platform.clone(),
            host: r.host.clone(),
            https_port: r.https_port,
            cert_fingerprint: r.cert_fp.clone(),
            capabilities: r.capabilities.clone(),
            mac_address: r.mac_address.clone(),
            is_paired: state.vault.trusted_devices.contains_key(&r.device_id),
            last_seen_at_ms: r.last_seen_at_ms,
        })
        .collect();

    HubSnapshot {
        local_info: state.local_info.clone(),
        active_session,
        peer_sessions,
        discovered_peers,
        active_target_device_id: active_target,
        last_error: state.last_error.clone(),
        autostart_enabled: state.autostart_enabled,
    }
}

fn build_pairing_session_view(
    info: &LocalDeviceInfo,
    session: &ServerPairingSessionState,
) -> AppResult<PairingSessionView> {
    let payload = PairingQrPayload {
        version: "1".to_string(),
        device_id: info.device_id.clone(),
        device_name: info.device_name.clone(),
        ips: info.local_ipv4s.clone(),
        port: info.https_port,
        cert_fp: info.cert_fingerprint.clone(),
        nonce: session.nonce.clone(),
        pin: session.pin.clone(),
    };
    let qr_uri = payload.to_uri()?;
    let qr_svg = render_qr_svg(&qr_uri)?;

    Ok(PairingSessionView {
        qr_uri,
        qr_svg,
        pin: session.pin.clone(),
        expires_at_ms: session.expires_at_ms,
        ttl_seconds: PAIRING_SESSION_TTL_SECS,
        failed_attempts: session.failed_attempts,
        max_attempts: session.max_attempts,
        is_locked: session.is_locked,
    })
}

fn resolve_device_name() -> String {
    hostname::get()
        .ok()
        .and_then(|s| s.into_string().ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Windows-PC".to_string())
}
