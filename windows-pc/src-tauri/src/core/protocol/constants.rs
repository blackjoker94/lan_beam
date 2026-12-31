/// Shared wire protocol constants for `lanbeam/1`.
/// Mirrors `lib/core/protocol/protocol_constants.dart` byte-for-byte.
pub const PROTOCOL_VERSION: &str = "lanbeam/1";
pub const QR_SCHEME: &str = "lanbeam";
pub const QR_HOST: &str = "pair";
pub const QR_VERSION: &str = "1";

pub const DISCOVERY_PORT: u16 = 45820;
pub const DEFAULT_HTTPS_PORT: u16 = 45821;
pub const INPUT_UDP_PORT: u16 = 45822;
pub const MULTICAST_ADDRESS: &str = "239.255.76.66";

pub const MAX_DISCOVERY_PACKET_BYTES: usize = 1024;
pub const MAX_UDP_INPUT_PACKET_BYTES: usize = 512;
pub const MAX_POINTER_DELTA: i32 = 500;
pub const MAX_QR_URI_LENGTH: usize = 2048;
pub const MAX_WS_FRAME_BYTES: usize = 65536;
pub const MAX_PAIR_BODY_BYTES: usize = 8192;
pub const MAX_URL_LENGTH: usize = 4096;

pub const DISCOVERY_PRUNE_AFTER_SECS: u64 = 15;
pub const DISCOVERY_BROADCAST_INTERVAL_SECS: u64 = 3;

pub const PAIRING_SESSION_TTL_SECS: u64 = 120;
pub const PAIRING_MAX_ATTEMPTS: u32 = 5;
pub const PIN_LENGTH: usize = 6;

pub const WS_PING_INTERVAL_SECS: u64 = 5;

pub const PHASE1_CAPABILITIES: &[&str] = &["pairing.v1"];

pub const SUPPORTED_CAPABILITIES: &[&str] = &[
    "pairing.v1",
    "clipboard.v1",
    "url.v1",
    "transfer.v1",
    "remote.media.v1",
    "remote.power.v1",
    "input.trackpad.v1",
    "input.keyboard.v1",
    "hud.telemetry.v1",
    "hud.audio.v1",
    "wol.v1",
    "continuity.call.v1",
    "continuity.otp.v1",
    "continuity.locator.v1",
    "mesh.pc.v1",
    "backup.auto.v1",
    "stream.http206.v1",
    "capture.screen.v1",
    "capture.mic.v1",
    "capture.cam.v1",
    "audio.listen.v1",
    "clipboard.image.v1",
    "transfer.resume.v1",
    "transfer.folder.v1",
    "input.macros.v1",
    "input.screen_wake.v1",
];

// HTTP Headers (lowercase)
pub const HEADER_DEVICE_ID: &str = "x-device-id";
pub const HEADER_AUTHORIZATION: &str = "authorization";
pub const BEARER_PREFIX: &str = "Bearer ";

// HTTP Routes
pub const ROUTE_INFO: &str = "/api/v1/info";
pub const ROUTE_PAIR_COMPLETE: &str = "/api/v1/pair/complete";
pub const ROUTE_PING: &str = "/api/v1/ping";
pub const ROUTE_UNPAIR: &str = "/api/v1/unpair";
pub const ROUTE_WS: &str = "/api/v1/ws";
pub const ROUTE_FILES_UPLOAD: &str = "/api/v1/files/upload";
pub const ROUTE_FILES_DOWNLOAD_PREFIX: &str = "/api/v1/files/download/";
pub const ROUTE_FILES_DOWNLOAD_PATTERN: &str = "/api/v1/files/download/{ticket}";
pub const ROUTE_STREAM_ROOTS: &str = "/api/v1/stream/roots";
pub const ROUTE_STREAM_BROWSE: &str = "/api/v1/stream/browse";
pub const ROUTE_STREAM_FILE: &str = "/api/v1/stream/file";
pub const ROUTE_CAPTURE_DISPLAYS: &str = "/api/v1/capture/displays";
pub const ROUTE_CAPTURE_SCREENSHOT: &str = "/api/v1/capture/screenshot";
pub const ROUTE_CAPTURE_PEEK: &str = "/api/v1/capture/peek";
pub const ROUTE_CAPTURE_CAM_FRAME: &str = "/api/v1/capture/cam/frame";
pub const ROUTE_CAPTURE_MIC_CHUNK: &str = "/api/v1/capture/mic/chunk";
pub const ROUTE_AUDIO_LISTEN: &str = "/api/v1/audio/listen";
pub const ROUTE_CLIPBOARD_IMAGE: &str = "/api/v1/clipboard/image";
pub const ROUTE_CLIPBOARD_IMAGE_CURRENT: &str = "/api/v1/clipboard/image/current";
pub const ROUTE_CLIPBOARD_IMAGE_PATTERN: &str = "/api/v1/clipboard/image/{image_id}";

// WebSocket Control Event Types
pub const EVENT_SESSION_HELLO: &str = "session.hello";
pub const EVENT_SESSION_ACK: &str = "session.ack";
pub const EVENT_SESSION_UNPAIR: &str = "session.unpair";
pub const EVENT_SYSTEM_PING: &str = "system.ping";
pub const EVENT_SYSTEM_PONG: &str = "system.pong";

// Phase 2: Clipboard & Quick URL Beam Events
pub const EVENT_CLIPBOARD_PUSH: &str = "clipboard.push";
pub const EVENT_CLIPBOARD_PULL_REQ: &str = "clipboard.pull_req";
pub const EVENT_CLIPBOARD_PULL_RES: &str = "clipboard.pull_res";
pub const EVENT_URL_OPEN: &str = "url.open";

// Phase 3: High-Speed Streaming File / Photo / APK Drop
pub const EVENT_TRANSFER_OFFER: &str = "transfer.offer";
pub const EVENT_TRANSFER_ACCEPT: &str = "transfer.accept";
pub const EVENT_TRANSFER_CANCEL: &str = "transfer.cancel";
pub const EVENT_TRANSFER_PROGRESS: &str = "transfer.progress";

pub const TRANSFER_PART_SUFFIX: &str = ".lanbeam.part";
pub const TRANSFER_TICKET_TTL_SECS: u64 = 600;
pub const TRANSFER_UPLOAD_SLOT_TTL_SECS: u64 = 900;

// Phase 4: Universal PC Media & Sleep/Shutdown Remote
pub const EVENT_MEDIA_COMMAND: &str = "media.command";
pub const EVENT_MEDIA_STATE: &str = "media.state";
pub const EVENT_MEDIA_STATE_REQ: &str = "media.state_req";
pub const EVENT_POWER_SCHEDULE: &str = "power.schedule";
pub const EVENT_POWER_TICK: &str = "power.tick";
pub const EVENT_POWER_CANCEL: &str = "power.cancel";

pub const MAX_POWER_TIMER_SECONDS: u32 = 86_400;

// Phase 5: Couch Trackpad, Air-Scroll, Keyboard & Movie Hotkeys
pub const MAX_INPUT_TEXT_LENGTH: usize = 512;
pub const EVENT_INPUT_UDP_REQ: &str = "input.udp_req";
pub const EVENT_INPUT_UDP_READY: &str = "input.udp_ready";
pub const EVENT_INPUT_POINTER_MOVE: &str = "input.pointer_move";
pub const EVENT_INPUT_POINTER_CLICK: &str = "input.pointer_click";
pub const EVENT_INPUT_SCROLL: &str = "input.scroll";
pub const EVENT_INPUT_KEY_TEXT: &str = "input.key_text";
pub const EVENT_INPUT_KEY_SPECIAL: &str = "input.key_special";
pub const EVENT_INPUT_HOTKEY: &str = "input.hotkey";

// Phase 6: Wake-on-LAN, Audio Output Switcher & System HUD
pub const WOL_UDP_PORT: u16 = 9;
pub const LOW_BATTERY_ALERT_THRESHOLD: u8 = 20;
pub const MAX_AUDIO_ENDPOINTS: usize = 32;
pub const EVENT_HUD_TELEMETRY: &str = "hud.telemetry";
pub const EVENT_HUD_TELEMETRY_REQ: &str = "hud.telemetry_req";
pub const EVENT_HUD_BATTERY: &str = "hud.battery";
pub const EVENT_AUDIO_ENDPOINTS: &str = "audio.endpoints";
pub const EVENT_AUDIO_SWITCH: &str = "audio.switch";

// Phase 7: Call Auto-Pause, OTP Auto-Copy & Find My Phone (Smart Continuity)
pub const MAX_MIRRORED_NOTIFICATION_LENGTH: usize = 512;
pub const MAX_MIRRORED_OTP_HISTORY: usize = 10;
pub const MAX_LOCATOR_RING_DURATION_SEC: u32 = 60;
pub const DEFAULT_LOCATOR_RING_DURATION_SEC: u32 = 20;
pub const EVENT_CALL_STATE: &str = "continuity.call_state";
pub const EVENT_NOTIFICATION_MIRROR: &str = "continuity.notification";
pub const EVENT_LOCATOR_RING: &str = "continuity.locator_ring";
pub const EVENT_LOCATOR_STATE: &str = "continuity.locator_state";

// Phase 8: Direct PC <-> PC Mesh & Auto-Backup Rules
pub const MAX_BACKUP_MANIFEST_FILES: usize = 200;
pub const MAX_SYNC_RULES: usize = 24;
pub const MAX_SYNCED_HASHES_PER_RULE: usize = 5000;
pub const MAX_MESH_ACTIVITY_LOG: usize = 50;
pub const EVENT_BACKUP_MANIFEST_REQ: &str = "backup.manifest_req";
pub const EVENT_BACKUP_MANIFEST_RES: &str = "backup.manifest_res";
pub const EVENT_BACKUP_STATUS: &str = "backup.status";

// Phase 9: Zero-Copy File Browser & HTTP 206 Streaming
pub const MAX_PINNED_MEDIA_ROOTS: usize = 16;
pub const MAX_BROWSE_ENTRIES: usize = 500;
pub const MAX_BROWSE_REL_PATH_LEN: usize = 1024;
pub const EVENT_STREAM_SESSIONS: &str = "stream.sessions";

// Phase 10: Screen Peek, Screenshot Grab & LAN Mic/Cam (v2.0)
pub const MEDIA_UDP_PORT: u16 = 45823;
pub const MAX_SCREEN_PEEK_FPS: u32 = 5;
pub const DEFAULT_SCREEN_PEEK_FPS: u32 = 2;
pub const MIN_CAPTURE_MAX_WIDTH: u32 = 320;
pub const MAX_CAPTURE_MAX_WIDTH: u32 = 3840;
pub const DEFAULT_PEEK_MAX_WIDTH: u32 = 720;
pub const DEFAULT_SCREENSHOT_MAX_WIDTH: u32 = 1920;
pub const MAX_CAM_FRAME_BYTES: usize = 1_048_576;
pub const MAX_MIC_UDP_PACKET_BYTES: usize = 1400;
pub const MAX_MIC_HTTP_CHUNK_BYTES: usize = 32_768;
pub const MIC_SAMPLE_RATE_HZ: u32 = 16_000;
pub const MIC_CHANNELS: u16 = 1;
pub const MIC_BITS_PER_SAMPLE: u16 = 16;
pub const EVENT_CAPTURE_MIC_REQ: &str = "capture.mic_req";
pub const EVENT_CAPTURE_MIC_READY: &str = "capture.mic_ready";
pub const EVENT_CAPTURE_MIC_STOP: &str = "capture.mic_stop";
pub const EVENT_CAPTURE_CAM_STOP: &str = "capture.cam_stop";
pub const EVENT_CAPTURE_STATE: &str = "capture.state";

// v2.1: Private Listening, Image Clipboard, Resumable/Folder Transfer & Macro Deck
pub const AUDIO_LISTEN_SAMPLE_RATE_HZ: u32 = 48_000;
pub const AUDIO_LISTEN_CHANNELS: u16 = 2;
pub const AUDIO_LISTEN_BITS_PER_SAMPLE: u16 = 16;
pub const MAX_AUDIO_FRAME_PCM_BYTES: usize = 15_360;
pub const MAX_CLIPBOARD_IMAGE_BYTES: usize = 10 * 1024 * 1024;
pub const MAX_CLIPBOARD_IMAGE_CACHE: usize = 10;
pub const MAX_TRANSFER_REL_PATH_LEN: usize = 512;
pub const MAX_TRANSFER_REL_PATH_DEPTH: usize = 16;
pub const MAX_CUSTOM_MACROS: usize = 24;
pub const MAX_MACRO_LABEL_LEN: usize = 32;

pub const EVENT_CAPTURE_AUDIO_STOP: &str = "capture.audio_stop";
pub const EVENT_CLIPBOARD_IMAGE_READY: &str = "clipboard.image_ready";
pub const EVENT_CLIPBOARD_IMAGE_PULL_REQ: &str = "clipboard.image_pull_req";
pub const EVENT_CLIPBOARD_IMAGE_PULL_RES: &str = "clipboard.image_pull_res";
pub const EVENT_TRANSFER_RESUME_REQ: &str = "transfer.resume_req";
pub const EVENT_TRANSFER_RESUME_ACK: &str = "transfer.resume_ack";
pub const EVENT_INPUT_MACROS_REQ: &str = "input.macros_req";
pub const EVENT_INPUT_MACROS: &str = "input.macros";
pub const EVENT_INPUT_MACRO_TRIGGER: &str = "input.macro_trigger";
pub const EVENT_INPUT_MACRO_ACK: &str = "input.macro_ack";

/// Strict 64-character lowercase hexadecimal SHA-256 fingerprint validation.
pub fn is_valid_sha256_hex(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Strict 6-digit ASCII PIN validation.
pub fn is_valid_pin(value: &str) -> bool {
    value.len() == PIN_LENGTH && value.bytes().all(|b| b.is_ascii_digit())
}

/// Strict IPv4 validation matching Dart `ProtocolConstants.isValidIpv4`
/// (rejects leading zeroes such as `01.2.3.4` and out-of-range octets).
pub fn is_valid_ipv4(value: &str) -> bool {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return false;
    }
    let mut parts = trimmed.split('.');
    let mut count = 0;
    for part in &mut parts {
        count += 1;
        if count > 4 || part.is_empty() || part.len() > 3 {
            return false;
        }
        if !part.bytes().all(|b| b.is_ascii_digit()) {
            return false;
        }
        if part.len() > 1 && part.starts_with('0') {
            return false;
        }
        let Ok(n) = part.parse::<u16>() else {
            return false;
        };
        if n > 255 {
            return false;
        }
    }
    count == 4
}

/// Validates TCP/UDP port range (`1..=65535`).
pub fn is_valid_port(port: u16) -> bool {
    port >= 1
}

/// Returns `SUPPORTED_CAPABILITIES` as owned `Vec<String>`.
pub fn supported_capabilities_vec() -> Vec<String> {
    SUPPORTED_CAPABILITIES
        .iter()
        .map(|s| (*s).to_string())
        .collect()
}
