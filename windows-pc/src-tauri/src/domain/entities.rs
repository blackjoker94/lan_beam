use std::fmt;

use serde::{Deserialize, Serialize};

/// Public metadata for this Windows host hub (safe to send over IPC).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalDeviceInfo {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub cert_fingerprint: String,
    pub local_ipv4s: Vec<String>,
    pub https_port: u16,
    pub is_server_listening: bool,
    pub capabilities: Vec<String>,
    pub mac_address: Option<String>,
}

/// Active ephemeral pairing session projected to the UI.
/// Redacts `pin` and `qr_uri` in `Debug` logs.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PairingSessionView {
    pub qr_uri: String,
    pub qr_svg: String,
    pub pin: String,
    pub expires_at_ms: i64,
    pub ttl_seconds: u64,
    pub failed_attempts: u32,
    pub max_attempts: u32,
    pub is_locked: bool,
}

impl fmt::Debug for PairingSessionView {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PairingSessionView")
            .field("qr_uri", &"[REDACTED]")
            .field("pin", &"[REDACTED]")
            .field("expires_at_ms", &self.expires_at_ms)
            .field("failed_attempts", &self.failed_attempts)
            .field("max_attempts", &self.max_attempts)
            .field("is_locked", &self.is_locked)
            .finish()
    }
}

/// Internal persisted trusted peer record containing the bearer `auth_token`.
/// Never serialized directly to the UI.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoredTrustedDevice {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub cert_fingerprint: String,
    pub auth_token: String,
    pub last_known_host: String,
    pub last_known_port: u16,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(default)]
    pub mac_address: Option<String>,
    pub paired_at_ms: i64,
    pub last_seen_at_ms: i64,
    #[serde(default)]
    pub outbound_mesh: bool,
}

impl fmt::Debug for StoredTrustedDevice {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("StoredTrustedDevice")
            .field("device_id", &self.device_id)
            .field("device_name", &self.device_name)
            .field("platform", &self.platform)
            .field("last_known_host", &self.last_known_host)
            .field("auth_token", &"[REDACTED]")
            .finish()
    }
}

impl StoredTrustedDevice {
    pub fn to_public(&self) -> TrustedDevice {
        let short = self
            .cert_fingerprint
            .get(..8)
            .unwrap_or(&self.cert_fingerprint)
            .to_string();
        TrustedDevice {
            device_id: self.device_id.clone(),
            device_name: self.device_name.clone(),
            platform: self.platform.clone(),
            cert_fingerprint: self.cert_fingerprint.clone(),
            short_fingerprint: short,
            last_known_host: self.last_known_host.clone(),
            last_known_port: self.last_known_port,
            capabilities: self.capabilities.clone(),
            mac_address: self.mac_address.clone(),
            paired_at_ms: self.paired_at_ms,
            last_seen_at_ms: self.last_seen_at_ms,
            outbound_mesh: self.outbound_mesh,
        }
    }
}

/// Public trusted peer metadata exposed to the WebView2 UI (zero tokens).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrustedDevice {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub cert_fingerprint: String,
    pub short_fingerprint: String,
    pub last_known_host: String,
    pub last_known_port: u16,
    pub capabilities: Vec<String>,
    pub mac_address: Option<String>,
    pub paired_at_ms: i64,
    pub last_seen_at_ms: i64,
    #[serde(default)]
    pub outbound_mesh: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PeerConnectionStatus {
    Connected,
    Connecting,
    Reconnecting,
    Unauthorized,
    Disconnected,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PeerSessionView {
    pub device: TrustedDevice,
    pub status: PeerConnectionStatus,
    pub latency_ms: Option<u64>,
    pub is_active_target: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveredPeer {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub host: String,
    pub https_port: u16,
    pub cert_fingerprint: String,
    pub capabilities: Vec<String>,
    pub mac_address: Option<String>,
    pub is_paired: bool,
    pub last_seen_at_ms: i64,
}

/// Full reactive snapshot pushed to the Tauri WebView via `hub://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HubSnapshot {
    pub local_info: Option<LocalDeviceInfo>,
    pub active_session: Option<PairingSessionView>,
    pub peer_sessions: Vec<PeerSessionView>,
    pub discovered_peers: Vec<DiscoveredPeer>,
    pub active_target_device_id: Option<String>,
    pub last_error: Option<String>,
    #[serde(default)]
    pub autostart_enabled: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BeamItemKind {
    Text,
    Url,
    Image,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BeamDirection {
    Incoming,
    Outgoing,
}

/// Target selection for outgoing clipboard or quick URL beams.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum BeamTarget {
    Active {
        #[serde(default, rename = "deviceId")]
        device_id: Option<String>,
    },
    AllOnline,
}

/// Memory-only clipboard or URL beam history entry.
/// Redacts `content` in `Debug` logs so sensitive clipboard values never leak.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardBeamItem {
    pub id: String,
    pub kind: BeamItemKind,
    pub direction: BeamDirection,
    pub content: String,
    pub sha256: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub timestamp_ms: i64,
    pub is_auto_sync: bool,
    pub is_broadcast: bool,
    pub recipient_count: usize,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_width: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_height: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_size_bytes: Option<usize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub thumbnail_base64: Option<String>,
}

impl fmt::Debug for ClipboardBeamItem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ClipboardBeamItem")
            .field("id", &self.id)
            .field("kind", &self.kind)
            .field("direction", &self.direction)
            .field("length", &self.content.len())
            .field("content", &"[REDACTED]")
            .field("image_id", &self.image_id)
            .field(
                "thumbnail_base64",
                &self.thumbnail_base64.as_ref().map(|_| "[REDACTED]"),
            )
            .field("peer_device_id", &self.peer_device_id)
            .field("is_auto_sync", &self.is_auto_sync)
            .finish()
    }
}

/// Reactive snapshot pushed to WebView2 via `clipboard://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardSnapshot {
    pub history: Vec<ClipboardBeamItem>,
    pub auto_sync_peer_ids: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TransferDirection {
    Incoming,
    Outgoing,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TransferStatus {
    Queued,
    AwaitingAccept,
    Transferring,
    Paused,
    Completed,
    Cancelled,
    Failed,
}

/// Metadata for a single file offered in a `transfer.offer` batch.
/// Redacts `download_ticket` in `Debug` logs.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfferedFileMeta {
    pub transfer_id: String,
    pub file_name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relative_path: Option<String>,
    pub size_bytes: u64,
    #[serde(default)]
    pub mime_type: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub download_ticket: Option<String>,
}

impl fmt::Debug for OfferedFileMeta {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OfferedFileMeta")
            .field("transfer_id", &self.transfer_id)
            .field("file_name", &self.file_name)
            .field("size_bytes", &self.size_bytes)
            .field("mime_type", &self.mime_type)
            .field(
                "download_ticket",
                &self.download_ticket.as_ref().map(|_| "[REDACTED]"),
            )
            .finish()
    }
}

/// Pending incoming file transfer batch awaiting user Accept / Decline.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IncomingTransferOffer {
    pub batch_id: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub files: Vec<OfferedFileMeta>,
    pub total_bytes: u64,
    pub timestamp_ms: i64,
}

/// Tracked incoming or outgoing file transfer item displayed in the Drop UI.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TransferItem {
    pub transfer_id: String,
    pub batch_id: String,
    pub direction: TransferDirection,
    pub status: TransferStatus,
    pub file_name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub relative_path: Option<String>,
    pub mime_type: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub bytes_transferred: u64,
    pub total_bytes: u64,
    pub speed_bytes_per_sec: f64,
    pub eta_seconds: Option<u64>,
    #[serde(default)]
    pub resumable: bool,
    pub saved_path: Option<String>,
    pub sha256: Option<String>,
    pub error_message: Option<String>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

/// Reactive snapshot pushed to WebView2 via `transfer://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TransferSnapshot {
    pub download_directory: String,
    pub pending_offers: Vec<IncomingTransferOffer>,
    pub items: Vec<TransferItem>,
    pub active_count: usize,
    pub total_speed_bytes_per_sec: f64,
}

/// Wire actions for Phase 4 Universal PC Media Engine.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MediaAction {
    PlayPause,
    Next,
    Prev,
    SeekBack,
    SeekForward,
    SeekBackLong,
    SeekForwardLong,
    MuteToggle,
    VolumeSet,
}

impl MediaAction {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::PlayPause => "play_pause",
            Self::Next => "next",
            Self::Prev => "prev",
            Self::SeekBack => "seek_back",
            Self::SeekForward => "seek_forward",
            Self::SeekBackLong => "seek_back_long",
            Self::SeekForwardLong => "seek_forward_long",
            Self::MuteToggle => "mute_toggle",
            Self::VolumeSet => "volume_set",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim() {
            "play_pause" => Some(Self::PlayPause),
            "next" => Some(Self::Next),
            "prev" => Some(Self::Prev),
            "seek_back" => Some(Self::SeekBack),
            "seek_forward" => Some(Self::SeekForward),
            "seek_back_long" => Some(Self::SeekBackLong),
            "seek_forward_long" => Some(Self::SeekForwardLong),
            "mute_toggle" => Some(Self::MuteToggle),
            "volume_set" => Some(Self::VolumeSet),
            _ => None,
        }
    }
}

/// Reversible PC power countdown mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PowerMode {
    Sleep,
    Shutdown,
}

impl PowerMode {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Sleep => "sleep",
            Self::Shutdown => "shutdown",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim() {
            "sleep" => Some(Self::Sleep),
            "shutdown" => Some(Self::Shutdown),
            _ => None,
        }
    }
}

/// Snapshot of master volume & active media player state.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteMediaSnapshot {
    pub volume_percent: u8,
    pub is_muted: bool,
    pub active_player_name: String,
    pub active_player_title: String,
    pub player_kind: String,
}

impl Default for RemoteMediaSnapshot {
    fn default() -> Self {
        Self {
            volume_percent: 50,
            is_muted: false,
            active_player_name: "System Audio".to_string(),
            active_player_title: "Ready for playback".to_string(),
            player_kind: "unknown".to_string(),
        }
    }
}

/// Synced live countdown timer state for Sleep / Shutdown.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PowerTimerSnapshot {
    pub active: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<PowerMode>,
    pub remaining_sec: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ends_at_ms: Option<i64>,
}

/// Reactive snapshot pushed to WebView2 via `remote://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteSnapshot {
    pub media: RemoteMediaSnapshot,
    pub power: PowerTimerSnapshot,
}

/// Active transport mode for Phase 5 trackpad/scroll input.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum InputTransportMode {
    #[default]
    WssFallback,
    UdpFastPath,
}

/// Quick movie hotkey actions exposed over IPC.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum InputMovieHotkey {
    Fullscreen,
    Subtitles,
    AudioTrack,
    ScreenOff,
    ScreenWake,
}

impl InputMovieHotkey {
    pub fn label(self) -> &'static str {
        match self {
            Self::Fullscreen => "Fullscreen",
            Self::Subtitles => "Subtitles",
            Self::AudioTrack => "Audio",
            Self::ScreenOff => "Screen Off",
            Self::ScreenWake => "Wake Screen",
        }
    }

    pub fn to_core(self) -> crate::core::platform::input_send_win::MovieHotkey {
        use crate::core::platform::input_send_win::MovieHotkey;
        match self {
            Self::Fullscreen => MovieHotkey::Fullscreen,
            Self::Subtitles => MovieHotkey::Subtitles,
            Self::AudioTrack => MovieHotkey::AudioTrack,
            Self::ScreenOff => MovieHotkey::ScreenOff,
            Self::ScreenWake => MovieHotkey::ScreenWake,
        }
    }
}

/// Modifier key allowed in Custom Macro key chords.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MacroModifier {
    Ctrl,
    Shift,
    Alt,
    Win,
}

impl MacroModifier {
    pub fn virtual_key(self) -> u16 {
        match self {
            Self::Ctrl => 0x11,  // VK_CONTROL
            Self::Shift => 0x10, // VK_SHIFT
            Self::Alt => 0x12,   // VK_MENU
            Self::Win => 0x5B,   // VK_LWIN
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::Ctrl => "Ctrl",
            Self::Shift => "Shift",
            Self::Alt => "Alt",
            Self::Win => "Win",
        }
    }
}

/// Safe whitelisted Windows system action triggered by a Custom Macro.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SystemMacroKind {
    LockPc,
    ScreenOff,
    WakeScreen,
    ToggleMute,
    SnippingTool,
    DisplaySwitch,
    TaskManager,
}

impl SystemMacroKind {
    pub fn summary(self) -> &'static str {
        match self {
            Self::LockPc => "System · Lock",
            Self::ScreenOff => "Monitor Off",
            Self::WakeScreen => "Monitor On",
            Self::ToggleMute => "System · Mute",
            Self::SnippingTool => "Win+Shift+S",
            Self::DisplaySwitch => "Win+P",
            Self::TaskManager => "Ctrl+Shift+Esc",
        }
    }
}

/// Typed action backing a PC-owned Custom Macro Deck tile.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum MacroAction {
    #[serde(rename_all = "camelCase")]
    KeyChord {
        virtual_key: u16,
        #[serde(default)]
        modifiers: Vec<MacroModifier>,
        key_label: String,
    },
    #[serde(rename_all = "camelCase")]
    LaunchApp {
        exe_path: String,
        #[serde(default)]
        args: Vec<String>,
    },
    #[serde(rename_all = "camelCase")]
    OpenUrl { url: String },
    #[serde(rename_all = "camelCase")]
    SystemAction { action: SystemMacroKind },
}

impl fmt::Debug for MacroAction {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::KeyChord {
                virtual_key,
                modifiers,
                key_label,
            } => f
                .debug_struct("KeyChord")
                .field("virtual_key", virtual_key)
                .field("modifiers", modifiers)
                .field("key_label", key_label)
                .finish(),
            Self::LaunchApp { .. } => f
                .debug_struct("LaunchApp")
                .field("exe_path", &"[REDACTED]")
                .finish(),
            Self::OpenUrl { .. } => f
                .debug_struct("OpenUrl")
                .field("url", &"[REDACTED]")
                .finish(),
            Self::SystemAction { action } => f
                .debug_struct("SystemAction")
                .field("action", action)
                .finish(),
        }
    }
}

impl MacroAction {
    /// Human-readable shortcut badge safe to share with Android (never leaks local paths).
    pub fn remote_summary(&self) -> String {
        match self {
            Self::KeyChord {
                modifiers,
                key_label,
                ..
            } => {
                let mut parts: Vec<String> =
                    modifiers.iter().map(|m| m.label().to_string()).collect();
                parts.push(key_label.clone());
                parts.join("+")
            }
            Self::LaunchApp { exe_path, .. } => {
                let name = std::path::Path::new(exe_path)
                    .file_stem()
                    .and_then(|s| s.to_str())
                    .filter(|s| !s.is_empty())
                    .unwrap_or("App");
                format!("Launch · {name}")
            }
            Self::OpenUrl { .. } => "Open Link".to_string(),
            Self::SystemAction { action } => action.summary().to_string(),
        }
    }
}

/// PC-owned, DPAPI-persisted Custom Macro Deck tile definition.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CustomMacro {
    pub id: String,
    pub label: String,
    pub icon: String,
    pub accent: String,
    pub action: MacroAction,
}

impl CustomMacro {
    pub fn to_remote_view(&self) -> RemoteMacroView {
        RemoteMacroView {
            id: self.id.clone(),
            label: self.label.clone(),
            icon: self.icon.clone(),
            accent: self.accent.clone(),
            action_summary: self.action.remote_summary(),
        }
    }
}

/// Safe LAN projection of a `CustomMacro` sent to Android (no raw local paths or URLs).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteMacroView {
    pub id: String,
    pub label: String,
    pub icon: String,
    pub accent: String,
    pub action_summary: String,
}

/// Built-in starter macros loaded when the DPAPI vault has `custom_macros: None`.
pub fn default_starter_macros() -> Vec<CustomMacro> {
    vec![
        CustomMacro {
            id: "macro-lock-pc".to_string(),
            label: "Lock PC".to_string(),
            icon: "lock".to_string(),
            accent: "neutral".to_string(),
            action: MacroAction::SystemAction {
                action: SystemMacroKind::LockPc,
            },
        },
        CustomMacro {
            id: "macro-snip-tool".to_string(),
            label: "Snipping Tool".to_string(),
            icon: "crop".to_string(),
            accent: "cyan".to_string(),
            action: MacroAction::SystemAction {
                action: SystemMacroKind::SnippingTool,
            },
        },
        CustomMacro {
            id: "macro-display-switch".to_string(),
            label: "Switch Display".to_string(),
            icon: "monitor".to_string(),
            accent: "neutral".to_string(),
            action: MacroAction::SystemAction {
                action: SystemMacroKind::DisplaySwitch,
            },
        },
        CustomMacro {
            id: "macro-discord-mute".to_string(),
            label: "Discord Mute".to_string(),
            icon: "mic_off".to_string(),
            accent: "emerald".to_string(),
            action: MacroAction::KeyChord {
                virtual_key: 0x4D, // M
                modifiers: vec![MacroModifier::Ctrl, MacroModifier::Shift],
                key_label: "M".to_string(),
            },
        },
        CustomMacro {
            id: "macro-show-desktop".to_string(),
            label: "Show Desktop".to_string(),
            icon: "desktop".to_string(),
            accent: "neutral".to_string(),
            action: MacroAction::KeyChord {
                virtual_key: 0x44, // D
                modifiers: vec![MacroModifier::Win],
                key_label: "D".to_string(),
            },
        },
        CustomMacro {
            id: "macro-screen-off".to_string(),
            label: "Screen Off".to_string(),
            icon: "power".to_string(),
            accent: "danger".to_string(),
            action: MacroAction::SystemAction {
                action: SystemMacroKind::ScreenOff,
            },
        },
    ]
}

/// Reactive snapshot pushed to WebView2 via `input://state-changed`.
/// Never contains typed text content — `last_event_summary` reports char counts only.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InputSnapshot {
    pub transport_mode: InputTransportMode,
    pub udp_port: Option<u16>,
    pub events_handled_count: u64,
    pub last_event_summary: String,
    #[serde(default)]
    pub macros: Vec<CustomMacro>,
}

impl Default for InputSnapshot {
    fn default() -> Self {
        Self {
            transport_mode: InputTransportMode::WssFallback,
            udp_port: None,
            events_handled_count: 0,
            last_event_summary: "Ready".to_string(),
            macros: Vec::new(),
        }
    }
}

/// PC system telemetry snapshot (CPU, RAM, disk free, uptime).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HostTelemetrySnapshot {
    pub cpu_percent: u8,
    pub ram_used_mb: u64,
    pub ram_total_mb: u64,
    pub disk_free_gb: u64,
    pub disk_total_gb: u64,
    pub uptime_sec: u64,
    pub host_label: String,
}

/// Linked peer battery telemetry snapshot.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PeerBatterySnapshot {
    pub device_id: String,
    pub device_name: String,
    pub percent: u8,
    pub is_charging: bool,
    pub is_low_battery: bool,
}

/// Audio output endpoint exposed to WebView2.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AudioOutputDevice {
    pub id: String,
    pub name: String,
    pub category: crate::core::platform::audio_endpoints_win::AudioEndpointCategory,
    pub is_default: bool,
}

/// Reactive snapshot pushed to WebView2 via `hud://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HudSnapshot {
    pub telemetry: HostTelemetrySnapshot,
    pub audio_outputs: Vec<AudioOutputDevice>,
    pub peer_batteries: Vec<PeerBatterySnapshot>,
}

/// Incoming or active phone call state mirrored from the Android companion.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PhoneCallState {
    #[default]
    Idle,
    Ringing,
    Offhook,
}

impl PhoneCallState {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Idle => "idle",
            Self::Ringing => "ringing",
            Self::Offhook => "offhook",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "idle" => Some(Self::Idle),
            "ringing" => Some(Self::Ringing),
            "offhook" => Some(Self::Offhook),
            _ => None,
        }
    }
}

/// Memory-only mirrored phone notification (with optional extracted OTP).
/// Redacts `title`, `body`, `otp_code`, and `formatted_otp` in `Debug` logs.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MirroredNotification {
    pub id: String,
    pub app_name: String,
    pub title: String,
    pub body: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub otp_code: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub formatted_otp: Option<String>,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub received_at_ms: i64,
}

impl fmt::Debug for MirroredNotification {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("MirroredNotification")
            .field("id", &self.id)
            .field("app_name", &self.app_name)
            .field("title", &"[REDACTED]")
            .field("body", &"[REDACTED]")
            .field("body_len", &self.body.len())
            .field("has_otp", &self.otp_code.is_some())
            .field("otp_code", &self.otp_code.as_ref().map(|_| "[REDACTED]"))
            .field(
                "formatted_otp",
                &self.formatted_otp.as_ref().map(|_| "[REDACTED]"),
            )
            .field("peer_device_id", &self.peer_device_id)
            .field("peer_device_name", &self.peer_device_name)
            .field("received_at_ms", &self.received_at_ms)
            .finish()
    }
}

/// User-persisted Smart Continuity preferences stored inside the DPAPI vault.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContinuitySettings {
    pub auto_pause_on_call: bool,
    pub auto_resume_after_call: bool,
    pub auto_copy_otp: bool,
}

impl Default for ContinuitySettings {
    fn default() -> Self {
        Self {
            auto_pause_on_call: true,
            auto_resume_after_call: false,
            auto_copy_otp: false,
        }
    }
}

/// Live Smart Continuity status projected to the WebView2 UI.
/// Redacts `latest_otp` and `latest_otp_formatted` in `Debug` logs.
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContinuityStatus {
    pub active_call_state: PhoneCallState,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub active_call_peer_name: Option<String>,
    pub paused_by_call: bool,
    pub is_phone_ringing: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ringing_peer_device_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latest_otp: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latest_otp_formatted: Option<String>,
}

impl fmt::Debug for ContinuityStatus {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ContinuityStatus")
            .field("active_call_state", &self.active_call_state)
            .field("active_call_peer_name", &self.active_call_peer_name)
            .field("paused_by_call", &self.paused_by_call)
            .field("is_phone_ringing", &self.is_phone_ringing)
            .field("ringing_peer_device_id", &self.ringing_peer_device_id)
            .field(
                "latest_otp",
                &self.latest_otp.as_ref().map(|_| "[REDACTED]"),
            )
            .field(
                "latest_otp_formatted",
                &self.latest_otp_formatted.as_ref().map(|_| "[REDACTED]"),
            )
            .finish()
    }
}

/// Reactive snapshot pushed to WebView2 via `continuity://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContinuitySnapshot {
    pub settings: ContinuitySettings,
    pub status: ContinuityStatus,
    pub notifications: Vec<MirroredNotification>,
}

/// Direction/kind of a Phase 8 sync rule.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SyncRuleKind {
    BeamFolder,
    AutoBackupInbox,
}

/// Persisted Phase 8 Beam Folder / Auto-Backup rule stored inside the DPAPI vault.
/// Custom `Debug` hides individual SHA-256 hashes from logs.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeshSyncRule {
    pub id: String,
    pub kind: SyncRuleKind,
    pub local_dir: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    #[serde(default)]
    pub source_label: String,
    pub enabled: bool,
    pub wifi_only: bool,
    #[serde(default)]
    pub synced_file_count: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_sync_at_ms: Option<i64>,
    #[serde(default)]
    pub synced_hashes: Vec<String>,
}

impl fmt::Debug for MeshSyncRule {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("MeshSyncRule")
            .field("id", &self.id)
            .field("kind", &self.kind)
            .field("local_dir", &self.local_dir)
            .field("peer_device_id", &self.peer_device_id)
            .field("peer_device_name", &self.peer_device_name)
            .field("source_label", &self.source_label)
            .field("enabled", &self.enabled)
            .field("synced_file_count", &self.synced_file_count)
            .field("synced_hashes_count", &self.synced_hashes.len())
            .finish()
    }
}

impl MeshSyncRule {
    pub fn to_view(&self) -> MeshSyncRuleView {
        MeshSyncRuleView {
            id: self.id.clone(),
            kind: self.kind,
            local_dir: self.local_dir.clone(),
            peer_device_id: self.peer_device_id.clone(),
            peer_device_name: self.peer_device_name.clone(),
            source_label: self.source_label.clone(),
            enabled: self.enabled,
            wifi_only: self.wifi_only,
            synced_file_count: self.synced_file_count,
            last_sync_at_ms: self.last_sync_at_ms,
        }
    }
}

/// Safe UI projection of [`MeshSyncRule`] (omits raw `synced_hashes`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeshSyncRuleView {
    pub id: String,
    pub kind: SyncRuleKind,
    pub local_dir: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub source_label: String,
    pub enabled: bool,
    pub wifi_only: bool,
    pub synced_file_count: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_sync_at_ms: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MeshActivityKind {
    Paired,
    BeamSent,
    BackupSynced,
    BackupSkipped,
    Error,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeshActivityItem {
    pub id: String,
    pub kind: MeshActivityKind,
    pub title: String,
    pub detail: String,
    pub peer_device_name: String,
    pub timestamp_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeshPeerLinkView {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub outbound_mesh: bool,
    pub status: PeerConnectionStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latency_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mac_address: Option<String>,
    pub last_known_host: String,
    pub active_rules_count: usize,
}

/// Reactive snapshot pushed to WebView2 via `mesh://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MeshSnapshot {
    pub local_device_name: String,
    pub peers: Vec<MeshPeerLinkView>,
    pub sync_rules: Vec<MeshSyncRuleView>,
    pub active_rule_count: usize,
    pub activity_log: Vec<MeshActivityItem>,
}

/// User-pinned local folder exposed for zero-copy authenticated `HTTP 206` browsing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PinnedMediaRoot {
    pub id: String,
    pub label: String,
    pub path: String,
    pub enabled: bool,
    pub created_at_ms: i64,
}

/// Live `HTTP 206` streaming session shown in the Windows Mesh console.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveStreamSession {
    pub session_id: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub file_name: String,
    pub root_label: String,
    pub byte_offset: u64,
    pub total_bytes: u64,
    pub speed_bytes_per_sec: f64,
    pub started_at_ms: i64,
}

/// Reactive snapshot pushed to WebView2 via `stream://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamSnapshot {
    pub roots: Vec<PinnedMediaRoot>,
    pub active_sessions: Vec<ActiveStreamSession>,
}

fn default_true() -> bool {
    true
}

/// User-controlled privacy & routing settings for Phase 10 (`v2.0`) Capture & LAN Mic/Cam
/// plus v2.1 Private Listening (`PC Audio -> Phone`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptureSettings {
    pub allow_screen_peek: bool,
    pub allow_lan_mic: bool,
    pub allow_lan_cam: bool,
    /// Defaults to `false` to prevent acoustic speaker feedback howl.
    pub monitor_mic_locally: bool,
    #[serde(default = "default_true")]
    pub allow_pc_audio_listen: bool,
}

impl Default for CaptureSettings {
    fn default() -> Self {
        Self {
            allow_screen_peek: true,
            allow_lan_mic: true,
            allow_lan_cam: true,
            monitor_mic_locally: false,
            allow_pc_audio_listen: true,
        }
    }
}

/// Active Private Listening (`PC Audio -> Phone`) stream session.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveAudioListenSession {
    pub session_id: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub sample_rate: u32,
    pub channels: u16,
    pub started_at_ms: i64,
}

/// Live Private Listening status shown on the Windows PC Hub.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PcAudioListenStatus {
    pub active: bool,
    pub listener_count: usize,
    pub sample_rate: u32,
    pub channels: u16,
    pub vu_level: f32,
    #[serde(default)]
    pub sessions: Vec<ActiveAudioListenSession>,
}

impl Default for PcAudioListenStatus {
    fn default() -> Self {
        Self {
            active: false,
            listener_count: 0,
            sample_rate: 48_000,
            channels: 2,
            vu_level: 0.0,
            sessions: Vec::new(),
        }
    }
}

/// Active Screen Peek multipart stream session shown on the Windows PC Hub.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivePeekSession {
    pub session_id: String,
    pub peer_device_id: String,
    pub peer_device_name: String,
    pub display_id: String,
    pub fps: u32,
    pub max_width: u32,
    pub started_at_ms: i64,
}

/// Live LAN Mic receiver state shown in the Windows Hub UI.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LanMicStatus {
    pub active: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peer_device_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peer_device_name: Option<String>,
    pub transport: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub udp_port: Option<u16>,
    pub sample_rate: u32,
    pub vu_level: f32,
    pub packets_received: u64,
}

impl Default for LanMicStatus {
    fn default() -> Self {
        Self {
            active: false,
            peer_device_id: None,
            peer_device_name: None,
            transport: "idle".to_string(),
            udp_port: None,
            sample_rate: 16_000,
            vu_level: 0.0,
            packets_received: 0,
        }
    }
}

/// Live LAN Cam receiver state shown in the Windows Hub UI.
/// Redacts `mjpeg_url` in `Debug` because it contains the local path token.
#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LanCamStatus {
    pub active: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peer_device_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub peer_device_name: Option<String>,
    pub width: u32,
    pub height: u32,
    pub fps: f32,
    pub frame_seq: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mjpeg_url: Option<String>,
}

impl fmt::Debug for LanCamStatus {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LanCamStatus")
            .field("active", &self.active)
            .field("peer_device_id", &self.peer_device_id)
            .field("width", &self.width)
            .field("height", &self.height)
            .field("fps", &self.fps)
            .field("frame_seq", &self.frame_seq)
            .field("mjpeg_url", &self.mjpeg_url.as_ref().map(|_| "[REDACTED]"))
            .finish()
    }
}

/// Latest JPEG frame returned to WebView2 for live LAN Cam preview.
/// Custom `Debug` redacts `base64_data`.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LatestCamFrameView {
    pub mime_type: String,
    pub base64_data: String,
    pub width: u32,
    pub height: u32,
    pub seq: u64,
}

impl fmt::Debug for LatestCamFrameView {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("LatestCamFrameView")
            .field("mime_type", &self.mime_type)
            .field("base64_len", &self.base64_data.len())
            .field("width", &self.width)
            .field("height", &self.height)
            .field("seq", &self.seq)
            .finish()
    }
}

/// Reactive snapshot pushed to WebView2 via `capture://state-changed`.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CaptureSnapshot {
    pub settings: CaptureSettings,
    pub displays: Vec<crate::core::platform::screen_capture_win::DisplayInfo>,
    pub active_peeks: Vec<ActivePeekSession>,
    pub mic: LanMicStatus,
    pub cam: LanCamStatus,
    #[serde(default)]
    pub audio_listen: PcAudioListenStatus,
}
