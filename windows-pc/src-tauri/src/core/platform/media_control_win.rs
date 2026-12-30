use std::sync::{Arc, Mutex};

/// Supported media player families for LanBeam's 3-tier universal engine.
/// Mirrors `lib/core/platform/media_player_router.dart`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MediaPlayerKind {
    PotPlayer,
    Mpc,
    Vlc,
    Mpv,
    KmPlayer,
    GomPlayer,
    Wmp,
    Spotify,
    Browser,
    Unknown,
}

impl MediaPlayerKind {
    pub fn display_name(self) -> &'static str {
        match self {
            Self::PotPlayer => "PotPlayer",
            Self::Mpc => "MPC-HC/BE",
            Self::Vlc => "VLC",
            Self::Mpv => "MPV",
            Self::KmPlayer => "KMPlayer",
            Self::GomPlayer => "GOM Player",
            Self::Wmp => "Media Player",
            Self::Spotify => "Spotify",
            Self::Browser => "Browser",
            Self::Unknown => "System Audio",
        }
    }

    pub fn wire_name(self) -> &'static str {
        match self {
            Self::PotPlayer => "potPlayer",
            Self::Mpc => "mpc",
            Self::Vlc => "vlc",
            Self::Mpv => "mpv",
            Self::KmPlayer => "kmPlayer",
            Self::GomPlayer => "gomPlayer",
            Self::Wmp => "wmp",
            Self::Spotify => "spotify",
            Self::Browser => "browser",
            Self::Unknown => "unknown",
        }
    }
}

/// Snapshot of a visible top-level media or browser window discovered on Windows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DetectedPlayerWindow {
    pub hwnd: isize,
    pub process_name: String,
    pub window_class: String,
    pub title: String,
    pub kind: MediaPlayerKind,
    pub is_foreground: bool,
}

/// Pure-Rust dispatch instruction produced by `media_router::plan_command`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MediaDispatchPlan {
    /// Tier 1 global hardware media key (`VK_MEDIA_PLAY_PAUSE`, `NEXT`, `PREV`).
    GlobalMediaKey { virtual_key: u16 },
    /// Tier 2 direct background `WM_COMMAND` message (works unfocused).
    WindowCommand { hwnd: isize, command_id: usize },
    /// Tier 2 targeted key chord dispatched to a media player or browser window.
    WindowKeyChord {
        target_hwnd: Option<isize>,
        virtual_key: u16,
        modifier_keys: Vec<u16>,
    },
    /// Tier 3 Core Audio master volume adjustment (`0..=100`).
    VolumeSet { volume_percent: u8 },
    /// Tier 3 Core Audio mute toggle.
    MuteToggle,
}

/// Current local PC media & master audio telemetry snapshot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalMediaState {
    pub volume_percent: u8,
    pub is_muted: bool,
    pub active_player_name: String,
    pub active_player_title: String,
    pub player_kind: MediaPlayerKind,
}

impl Default for LocalMediaState {
    fn default() -> Self {
        Self {
            volume_percent: 50,
            is_muted: false,
            active_player_name: MediaPlayerKind::Unknown.display_name().to_string(),
            active_player_title: "Ready for playback".to_string(),
            player_kind: MediaPlayerKind::Unknown,
        }
    }
}

/// Pure-Rust 3-tier universal media player classifier and command router.
pub mod media_router {
    use super::{DetectedPlayerWindow, MediaDispatchPlan, MediaPlayerKind};

    // Tier 1 global virtual keys
    pub const VK_MEDIA_NEXT_TRACK: u16 = 0xB0;
    pub const VK_MEDIA_PREV_TRACK: u16 = 0xB1;
    pub const VK_MEDIA_PLAY_PAUSE: u16 = 0xB3;
    pub const VK_VOLUME_MUTE: u16 = 0xAD;

    // Navigation / modifier virtual keys
    pub const VK_SHIFT: u16 = 0x10;
    pub const VK_CONTROL: u16 = 0x11;
    pub const VK_MENU: u16 = 0x12; // Alt
    pub const VK_LEFT: u16 = 0x25;
    pub const VK_UP: u16 = 0x26;
    pub const VK_RIGHT: u16 = 0x27;
    pub const VK_DOWN: u16 = 0x28;
    pub const VK_KEY_J: u16 = 0x4A;
    pub const VK_KEY_L: u16 = 0x4C;

    // PotPlayer WM_COMMAND IDs (background seek)
    pub const POT_SEEK_BACK_SHORT: usize = 10059;
    pub const POT_SEEK_FORWARD_SHORT: usize = 10060;
    pub const POT_SEEK_BACK_LONG: usize = 10061;
    pub const POT_SEEK_FORWARD_LONG: usize = 10062;

    // MPC-HC / MPC-BE WM_COMMAND IDs (background seek)
    pub const MPC_SEEK_BACK_MEDIUM: usize = 901;
    pub const MPC_SEEK_FORWARD_MEDIUM: usize = 902;
    pub const MPC_SEEK_BACK_LARGE: usize = 903;
    pub const MPC_SEEK_FORWARD_LARGE: usize = 904;

    const BROWSER_PROCESSES: &[&str] = &[
        "brave.exe",
        "chrome.exe",
        "msedge.exe",
        "firefox.exe",
        "opera.exe",
        "vivaldi.exe",
    ];

    const MEDIA_TITLE_HINTS: &[&str] = &[
        "youtube",
        "netflix",
        "twitch",
        "prime video",
        "disney+",
        "plex",
        "jellyfin",
        "vimeo",
        "spotify",
        "soundcloud",
    ];

    const WINDOW_TITLE_SUFFIXES: &[&str] = &[
        " - PotPlayer",
        " - VLC media player",
        " - Media Player Classic",
        " - MPC-HC",
        " - MPC-BE",
        " - mpv",
        " - KMPlayer",
        " - GOM Player",
        " - Brave",
        " - Google Chrome",
        " - Microsoft\u{200B} Edge",
        " - Microsoft Edge",
        " — Mozilla Firefox",
        " - Mozilla Firefox",
    ];

    /// Classifies a top-level window into its `MediaPlayerKind`.
    pub fn classify_player(process_name: &str, window_class: &str, title: &str) -> MediaPlayerKind {
        let proc_name = process_name.to_ascii_lowercase();
        let proc_name = proc_name.trim();
        let cls = window_class.to_ascii_lowercase();
        let cls = cls.trim();
        let ttl = title.to_ascii_lowercase();
        let ttl = ttl.trim();

        if proc_name.contains("potplayer") || cls.starts_with("potplayer") {
            return MediaPlayerKind::PotPlayer;
        }
        if proc_name.contains("mpc-hc")
            || proc_name.contains("mpc-be")
            || cls == "mediaplayerclassicw"
        {
            return MediaPlayerKind::Mpc;
        }
        if proc_name == "vlc.exe" || (cls.starts_with("qt") && ttl.ends_with("vlc media player")) {
            return MediaPlayerKind::Vlc;
        }
        if proc_name == "mpv.exe" || cls == "mpv" {
            return MediaPlayerKind::Mpv;
        }
        if proc_name.contains("kmplayer") {
            return MediaPlayerKind::KmPlayer;
        }
        if proc_name.contains("gom.exe") || proc_name.contains("gomplayer") {
            return MediaPlayerKind::GomPlayer;
        }
        if proc_name == "wmplayer.exe" || proc_name == "microsoft.media.player.exe" {
            return MediaPlayerKind::Wmp;
        }
        if proc_name == "spotify.exe" {
            return MediaPlayerKind::Spotify;
        }
        if BROWSER_PROCESSES.contains(&proc_name) {
            return MediaPlayerKind::Browser;
        }
        MediaPlayerKind::Unknown
    }

    /// Selects the best active player window using deterministic priority rules.
    pub fn select_best_player(candidates: &[DetectedPlayerWindow]) -> Option<DetectedPlayerWindow> {
        let mut best: Option<(&DetectedPlayerWindow, i32)> = None;
        for w in candidates {
            if w.kind == MediaPlayerKind::Unknown || w.title.trim().is_empty() {
                continue;
            }
            let score = score_window(w);
            match best {
                None => best = Some((w, score)),
                Some((_, best_score)) if score > best_score => best = Some((w, score)),
                _ => {}
            }
        }
        best.map(|(w, _)| w.clone())
    }

    fn score_window(w: &DetectedPlayerWindow) -> i32 {
        let mut pts = kind_priority(w.kind);
        if w.is_foreground {
            pts += 1000;
        }
        if w.kind == MediaPlayerKind::Browser && looks_like_media_title(&w.title) {
            pts += 80;
        }
        pts
    }

    fn kind_priority(kind: MediaPlayerKind) -> i32 {
        match kind {
            MediaPlayerKind::PotPlayer => 300,
            MediaPlayerKind::Mpc => 290,
            MediaPlayerKind::Vlc => 280,
            MediaPlayerKind::Mpv => 270,
            MediaPlayerKind::KmPlayer => 250,
            MediaPlayerKind::GomPlayer => 240,
            MediaPlayerKind::Wmp => 220,
            MediaPlayerKind::Spotify => 210,
            MediaPlayerKind::Browser => 100,
            MediaPlayerKind::Unknown => 0,
        }
    }

    fn looks_like_media_title(title: &str) -> bool {
        let lower = title.to_ascii_lowercase();
        MEDIA_TITLE_HINTS.iter().any(|hint| lower.contains(hint))
    }

    /// Strips noisy trailing player/browser suffixes from a window title.
    pub fn clean_window_title(raw_title: &str) -> String {
        let trimmed = raw_title.trim();
        if trimmed.is_empty() {
            return String::new();
        }
        for suffix in WINDOW_TITLE_SUFFIXES {
            if let Some(stripped) = trimmed.strip_suffix(suffix) {
                return stripped.trim().to_string();
            }
        }
        trimmed.to_string()
    }

    /// Plans the exact Tier 1 / Tier 2 / Tier 3 dispatch instruction for `action`.
    pub fn plan_command(
        action: &str,
        value: Option<i32>,
        active_player: Option<&DetectedPlayerWindow>,
    ) -> Option<MediaDispatchPlan> {
        match action {
            "play_pause" => Some(MediaDispatchPlan::GlobalMediaKey {
                virtual_key: VK_MEDIA_PLAY_PAUSE,
            }),
            "next" => Some(MediaDispatchPlan::GlobalMediaKey {
                virtual_key: VK_MEDIA_NEXT_TRACK,
            }),
            "prev" => Some(MediaDispatchPlan::GlobalMediaKey {
                virtual_key: VK_MEDIA_PREV_TRACK,
            }),
            "mute_toggle" => Some(MediaDispatchPlan::MuteToggle),
            "volume_set" => {
                let clamped = value.unwrap_or(0).clamp(0, 100) as u8;
                Some(MediaDispatchPlan::VolumeSet {
                    volume_percent: clamped,
                })
            }
            "seek_back" | "seek_forward" | "seek_back_long" | "seek_forward_long" => {
                Some(plan_seek(action, active_player))
            }
            _ => None,
        }
    }

    fn plan_seek(action: &str, player: Option<&DetectedPlayerWindow>) -> MediaDispatchPlan {
        let is_back = matches!(action, "seek_back" | "seek_back_long");
        let is_long = matches!(action, "seek_back_long" | "seek_forward_long");
        let kind = player.map_or(MediaPlayerKind::Unknown, |p| p.kind);
        let hwnd = player.map(|p| p.hwnd);

        if let Some(target_hwnd) = hwnd {
            if kind == MediaPlayerKind::PotPlayer {
                let command_id = if is_long {
                    if is_back {
                        POT_SEEK_BACK_LONG
                    } else {
                        POT_SEEK_FORWARD_LONG
                    }
                } else if is_back {
                    POT_SEEK_BACK_SHORT
                } else {
                    POT_SEEK_FORWARD_SHORT
                };
                return MediaDispatchPlan::WindowCommand {
                    hwnd: target_hwnd,
                    command_id,
                };
            }
            if kind == MediaPlayerKind::Mpc {
                let command_id = if is_long {
                    if is_back {
                        MPC_SEEK_BACK_LARGE
                    } else {
                        MPC_SEEK_FORWARD_LARGE
                    }
                } else if is_back {
                    MPC_SEEK_BACK_MEDIUM
                } else {
                    MPC_SEEK_FORWARD_MEDIUM
                };
                return MediaDispatchPlan::WindowCommand {
                    hwnd: target_hwnd,
                    command_id,
                };
            }
        }

        match kind {
            MediaPlayerKind::Vlc => MediaDispatchPlan::WindowKeyChord {
                target_hwnd: hwnd,
                virtual_key: if is_back { VK_LEFT } else { VK_RIGHT },
                modifier_keys: vec![if is_long { VK_MENU } else { VK_SHIFT }],
            },
            MediaPlayerKind::Mpv => MediaDispatchPlan::WindowKeyChord {
                target_hwnd: hwnd,
                virtual_key: if is_long {
                    if is_back {
                        VK_DOWN
                    } else {
                        VK_UP
                    }
                } else if is_back {
                    VK_LEFT
                } else {
                    VK_RIGHT
                },
                modifier_keys: Vec::new(),
            },
            MediaPlayerKind::Browser => MediaDispatchPlan::WindowKeyChord {
                target_hwnd: hwnd,
                virtual_key: if is_long {
                    if is_back {
                        VK_KEY_J
                    } else {
                        VK_KEY_L
                    }
                } else if is_back {
                    VK_LEFT
                } else {
                    VK_RIGHT
                },
                modifier_keys: Vec::new(),
            },
            _ => MediaDispatchPlan::WindowKeyChord {
                target_hwnd: hwnd,
                virtual_key: if is_back { VK_LEFT } else { VK_RIGHT },
                modifier_keys: if is_long {
                    vec![VK_CONTROL]
                } else {
                    Vec::new()
                },
            },
        }
    }
}

/// Platform abstraction for 3-tier universal media playback & Core Audio volume.
pub trait MediaControlService: Send + Sync {
    fn read_media_state(&self) -> LocalMediaState;
    fn execute_command(&self, action: &str, value: Option<i32>) -> LocalMediaState;
}

/// Production Windows implementation backed by `windows` crate Win32 APIs:
/// - Tier 1: Global `SendInput` media keys.
/// - Tier 2: `EnumWindows` active player detection + background `WM_COMMAND` / key chords.
/// - Tier 3: Core Audio `IAudioEndpointVolume` master volume & mute.
pub struct WindowsMediaControlService {
    cached_audio: Mutex<(u8, bool)>,
}

impl Default for WindowsMediaControlService {
    fn default() -> Self {
        Self::new()
    }
}

impl WindowsMediaControlService {
    pub fn new() -> Self {
        Self {
            cached_audio: Mutex::new((50, false)),
        }
    }

    fn read_cached(&self) -> (u8, bool) {
        *self.cached_audio.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn write_cached(&self, volume: u8, muted: bool) {
        let mut guard = self.cached_audio.lock().unwrap_or_else(|e| e.into_inner());
        *guard = (volume, muted);
    }
}

impl MediaControlService for WindowsMediaControlService {
    fn read_media_state(&self) -> LocalMediaState {
        #[cfg(windows)]
        {
            let active_player = win32_impl::detect_best_player_window();
            let (mut vol, mut muted) = self.read_cached();
            if let Some((v, m)) = win32_impl::read_core_audio_volume() {
                vol = v;
                muted = m;
                self.write_cached(vol, muted);
            }
            let (active_player_name, active_player_title, player_kind) = match active_player {
                Some(p) => (
                    p.kind.display_name().to_string(),
                    media_router::clean_window_title(&p.title),
                    p.kind,
                ),
                None => (
                    MediaPlayerKind::Unknown.display_name().to_string(),
                    "Ready for playback".to_string(),
                    MediaPlayerKind::Unknown,
                ),
            };
            LocalMediaState {
                volume_percent: vol,
                is_muted: muted,
                active_player_name,
                active_player_title,
                player_kind,
            }
        }
        #[cfg(not(windows))]
        {
            let (volume_percent, is_muted) = self.read_cached();
            LocalMediaState {
                volume_percent,
                is_muted,
                ..LocalMediaState::default()
            }
        }
    }

    fn execute_command(&self, action: &str, value: Option<i32>) -> LocalMediaState {
        #[cfg(windows)]
        {
            let active_player = win32_impl::detect_best_player_window();
            if let Some(plan) = media_router::plan_command(action, value, active_player.as_ref()) {
                match plan {
                    MediaDispatchPlan::GlobalMediaKey { virtual_key } => {
                        win32_impl::send_windows_key_chord(virtual_key, &[]);
                    }
                    MediaDispatchPlan::WindowCommand { hwnd, command_id } => {
                        win32_impl::post_wm_command(hwnd, command_id);
                    }
                    MediaDispatchPlan::WindowKeyChord {
                        target_hwnd,
                        virtual_key,
                        modifier_keys,
                    } => {
                        if let Some(hwnd) = target_hwnd {
                            win32_impl::focus_window(hwnd);
                        }
                        win32_impl::send_windows_key_chord(virtual_key, &modifier_keys);
                    }
                    MediaDispatchPlan::VolumeSet { volume_percent } => {
                        if win32_impl::write_core_audio_volume(volume_percent) {
                            let (_, prev_muted) = self.read_cached();
                            let next_muted = if volume_percent > 0 {
                                false
                            } else {
                                prev_muted
                            };
                            self.write_cached(volume_percent, next_muted);
                        }
                    }
                    MediaDispatchPlan::MuteToggle => {
                        let (vol, prev_muted) = win32_impl::read_core_audio_volume()
                            .unwrap_or_else(|| self.read_cached());
                        let next_muted = !prev_muted;
                        if !win32_impl::write_core_audio_mute(next_muted) {
                            win32_impl::send_windows_key_chord(media_router::VK_VOLUME_MUTE, &[]);
                        }
                        self.write_cached(vol, next_muted);
                    }
                }
            }
            self.read_media_state()
        }
        #[cfg(not(windows))]
        {
            if let Some(plan) = media_router::plan_command(action, value, None) {
                let (mut vol, mut muted) = self.read_cached();
                match plan {
                    MediaDispatchPlan::VolumeSet { volume_percent } => {
                        vol = volume_percent;
                        if vol > 0 {
                            muted = false;
                        }
                    }
                    MediaDispatchPlan::MuteToggle => {
                        muted = !muted;
                    }
                    _ => {}
                }
                self.write_cached(vol, muted);
            }
            self.read_media_state()
        }
    }
}

type RecordedCommands = Vec<(String, Option<i32>)>;

/// Deterministic in-memory mock for unit and WSS loopback integration tests.
#[derive(Clone)]
pub struct InMemoryMediaControlService {
    state: Arc<Mutex<LocalMediaState>>,
    commands: Arc<Mutex<RecordedCommands>>,
}

impl Default for InMemoryMediaControlService {
    fn default() -> Self {
        Self::new(LocalMediaState::default())
    }
}

impl InMemoryMediaControlService {
    pub fn new(initial: LocalMediaState) -> Self {
        Self {
            state: Arc::new(Mutex::new(initial)),
            commands: Arc::new(Mutex::new(Vec::new())),
        }
    }

    pub fn recorded_commands(&self) -> Vec<(String, Option<i32>)> {
        self.commands
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

impl MediaControlService for InMemoryMediaControlService {
    fn read_media_state(&self) -> LocalMediaState {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    fn execute_command(&self, action: &str, value: Option<i32>) -> LocalMediaState {
        self.commands
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push((action.to_string(), value));

        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(plan) = media_router::plan_command(action, value, None) {
            match plan {
                MediaDispatchPlan::VolumeSet { volume_percent } => {
                    guard.volume_percent = volume_percent;
                    if volume_percent > 0 {
                        guard.is_muted = false;
                    }
                }
                MediaDispatchPlan::MuteToggle => {
                    guard.is_muted = !guard.is_muted;
                }
                _ => {}
            }
        }
        guard.clone()
    }
}

#[cfg(windows)]
pub(crate) mod win32_impl {
    use std::ffi::c_void;
    use std::path::Path;

    use windows::core::{BOOL, PWSTR};
    use windows::Win32::Foundation::{CloseHandle, HANDLE, HWND, LPARAM, S_FALSE, S_OK, WPARAM};
    use windows::Win32::Media::Audio::Endpoints::IAudioEndpointVolume;
    use windows::Win32::Media::Audio::{
        eMultimedia, eRender, IMMDeviceEnumerator, MMDeviceEnumerator,
    };
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_APARTMENTTHREADED,
    };
    use windows::Win32::System::Threading::{
        OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32,
        PROCESS_QUERY_LIMITED_INFORMATION,
    };
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, KEYBDINPUT, KEYEVENTF_KEYUP, VIRTUAL_KEY,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        EnumWindows, GetClassNameW, GetForegroundWindow, GetWindowTextLengthW, GetWindowTextW,
        GetWindowThreadProcessId, IsWindowVisible, PostMessageW, SetForegroundWindow, WM_COMMAND,
    };

    use super::{media_router, DetectedPlayerWindow, MediaPlayerKind};

    struct ComGuard {
        should_uninit: bool,
    }

    impl Drop for ComGuard {
        fn drop(&mut self) {
            if self.should_uninit {
                unsafe { CoUninitialize() };
            }
        }
    }

    struct HandleGuard(HANDLE);

    impl Drop for HandleGuard {
        fn drop(&mut self) {
            if !self.0.is_invalid() {
                unsafe {
                    let _ = CloseHandle(self.0);
                }
            }
        }
    }

    pub fn send_windows_key_chord(primary_vk: u16, modifiers: &[u16]) {
        let mut inputs: Vec<INPUT> = Vec::with_capacity((modifiers.len() + 1) * 2);
        for &vk in modifiers {
            inputs.push(key_input(vk, false));
        }
        inputs.push(key_input(primary_vk, false));
        inputs.push(key_input(primary_vk, true));
        for &vk in modifiers.iter().rev() {
            inputs.push(key_input(vk, true));
        }
        unsafe {
            let _ = SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
        }
    }

    fn key_input(vk: u16, key_up: bool) -> INPUT {
        INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: VIRTUAL_KEY(vk),
                    wScan: 0,
                    dwFlags: if key_up {
                        KEYEVENTF_KEYUP
                    } else {
                        Default::default()
                    },
                    time: 0,
                    dwExtraInfo: 0,
                },
            },
        }
    }

    pub fn post_wm_command(hwnd: isize, command_id: usize) {
        let target = HWND(hwnd as *mut c_void);
        unsafe {
            let _ = PostMessageW(Some(target), WM_COMMAND, WPARAM(command_id), LPARAM(0));
        }
    }

    pub fn focus_window(hwnd: isize) {
        let target = HWND(hwnd as *mut c_void);
        unsafe {
            let _ = SetForegroundWindow(target);
        }
    }

    struct EnumContext {
        fg_hwnd: isize,
        candidates: Vec<DetectedPlayerWindow>,
    }

    pub fn detect_best_player_window() -> Option<DetectedPlayerWindow> {
        let fg_hwnd = unsafe { GetForegroundWindow().0 as isize };
        let mut ctx = EnumContext {
            fg_hwnd,
            candidates: Vec::new(),
        };
        let lparam = LPARAM((&mut ctx as *mut EnumContext) as isize);
        unsafe {
            let _ = EnumWindows(Some(enum_window_proc), lparam);
        }
        media_router::select_best_player(&ctx.candidates)
    }

    unsafe extern "system" fn enum_window_proc(hwnd: HWND, lparam: LPARAM) -> BOOL {
        if lparam.0 == 0 || !IsWindowVisible(hwnd).as_bool() {
            return BOOL(1);
        }
        let title_len = GetWindowTextLengthW(hwnd);
        if title_len <= 0 {
            return BOOL(1);
        }

        let mut title_buf = vec![0u16; (title_len as usize).saturating_add(1)];
        let copied = GetWindowTextW(hwnd, &mut title_buf);
        if copied <= 0 {
            return BOOL(1);
        }
        let title = String::from_utf16_lossy(&title_buf[..copied as usize]);

        let mut class_buf = [0u16; 128];
        let cls_len = GetClassNameW(hwnd, &mut class_buf);
        let window_class = if cls_len > 0 {
            String::from_utf16_lossy(&class_buf[..cls_len as usize])
        } else {
            String::new()
        };

        let mut pid: u32 = 0;
        let _ = GetWindowThreadProcessId(hwnd, Some(&mut pid));
        let process_name = get_process_name(pid);

        let kind = media_router::classify_player(&process_name, &window_class, &title);
        if kind != MediaPlayerKind::Unknown {
            let ctx = &mut *(lparam.0 as *mut EnumContext);
            let raw_hwnd = hwnd.0 as isize;
            ctx.candidates.push(DetectedPlayerWindow {
                hwnd: raw_hwnd,
                process_name,
                window_class,
                title,
                kind,
                is_foreground: raw_hwnd == ctx.fg_hwnd,
            });
        }

        BOOL(1)
    }

    fn get_process_name(pid: u32) -> String {
        if pid == 0 {
            return String::new();
        }
        let Ok(handle) = (unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) })
        else {
            return String::new();
        };
        let _guard = HandleGuard(handle);
        let mut buf = [0u16; 512];
        let mut size = buf.len() as u32;
        let ok = unsafe {
            QueryFullProcessImageNameW(
                handle,
                PROCESS_NAME_WIN32,
                PWSTR(buf.as_mut_ptr()),
                &mut size,
            )
        };
        if ok.is_err() || size == 0 {
            return String::new();
        }
        let full = String::from_utf16_lossy(&buf[..size as usize]);
        Path::new(&full)
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or_default()
            .to_string()
    }

    pub fn read_core_audio_volume() -> Option<(u8, bool)> {
        with_audio_endpoint_volume(|endpoint| unsafe {
            let level = endpoint.GetMasterVolumeLevelScalar().ok()?;
            let muted = endpoint.GetMute().ok()?.as_bool();
            let pct = (level * 100.0).round().clamp(0.0, 100.0) as u8;
            Some((pct, muted))
        })
    }

    pub fn write_core_audio_volume(volume_percent: u8) -> bool {
        with_audio_endpoint_volume(|endpoint| unsafe {
            let level = (f32::from(volume_percent.min(100))) / 100.0;
            if endpoint
                .SetMasterVolumeLevelScalar(level, std::ptr::null())
                .is_err()
            {
                return None;
            }
            if volume_percent > 0 {
                let _ = endpoint.SetMute(false, std::ptr::null());
            }
            Some(())
        })
        .is_some()
    }

    pub fn write_core_audio_mute(muted: bool) -> bool {
        with_audio_endpoint_volume(|endpoint| unsafe {
            endpoint.SetMute(muted, std::ptr::null()).ok()
        })
        .is_some()
    }

    fn with_audio_endpoint_volume<T, F>(action: F) -> Option<T>
    where
        F: FnOnce(&IAudioEndpointVolume) -> Option<T>,
    {
        unsafe {
            let hr = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
            let should_uninit = hr == S_OK || hr == S_FALSE;
            let _guard = ComGuard { should_uninit };
            if !should_uninit && hr.0 != 0x8001_0106u32 as i32 {
                return None;
            }

            let enumerator: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()?;
            let device = enumerator
                .GetDefaultAudioEndpoint(eRender, eMultimedia)
                .ok()?;
            let endpoint: IAudioEndpointVolume = device.Activate(CLSCTX_ALL, None).ok()?;
            action(&endpoint)
        }
    }
}
