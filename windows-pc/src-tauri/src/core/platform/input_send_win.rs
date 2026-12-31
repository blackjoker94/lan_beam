use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use crate::core::error::{AppError, AppResult};
use crate::core::platform::media_control_win::{DetectedPlayerWindow, MediaPlayerKind};

/// Validates a virtual key code against the safe Custom Macro Deck allowlist.
pub fn validate_macro_key_vk(vk: u16) -> bool {
    matches!(
        vk,
        0x41..=0x5A // A-Z
            | 0x30..=0x39 // 0-9
            | 0x70..=0x7B // F1-F12
            | 0x0D // VK_RETURN
            | 0x08 // VK_BACK
            | 0x09 // VK_TAB
            | 0x1B // VK_ESCAPE
            | 0x20 // VK_SPACE
            | 0x21 // VK_PRIOR (PageUp)
            | 0x22 // VK_NEXT (PageDown)
            | 0x23 // VK_END
            | 0x24 // VK_HOME
            | 0x25..=0x28 // Arrow keys
            | 0x2C // VK_SNAPSHOT (PrintScreen)
            | 0x2E // VK_DELETE
            | 0xAD // VK_VOLUME_MUTE
            | 0xB3 // VK_MEDIA_PLAY_PAUSE
    )
}

/// Validates a user-chosen local executable or shortcut path for Custom Macro app launch.
/// Rejects control chars, relative paths, missing files, and extensions other than `.exe`/`.lnk`.
pub fn validate_macro_exe_path(raw: &str) -> AppResult<PathBuf> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(AppError::Validation(
            "Application path cannot be empty.".into(),
        ));
    }
    if trimmed
        .chars()
        .any(|c| (c as u32) <= 0x1F || (c as u32) == 0x7F)
    {
        return Err(AppError::Validation(
            "Application path contains invalid control characters.".into(),
        ));
    }
    let path = PathBuf::from(trimmed);
    if !path.is_absolute() {
        return Err(AppError::Validation(
            "Application path must be an absolute path.".into(),
        ));
    }
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    if ext != "exe" && ext != "lnk" {
        return Err(AppError::Validation(
            "Only .exe or .lnk files are allowed for app launch macros.".into(),
        ));
    }
    if !path.is_file() {
        return Err(AppError::Validation(
            "Selected application file does not exist.".into(),
        ));
    }
    Ok(path)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PointerButton {
    Left,
    Right,
    Middle,
}

impl PointerButton {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Left => "left",
            Self::Right => "right",
            Self::Middle => "middle",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim() {
            "left" => Some(Self::Left),
            "right" => Some(Self::Right),
            "middle" => Some(Self::Middle),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PointerClickAction {
    Click,
    DoubleClick,
    Down,
    Up,
}

impl PointerClickAction {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Click => "click",
            Self::DoubleClick => "double_click",
            Self::Down => "down",
            Self::Up => "up",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim() {
            "click" => Some(Self::Click),
            "double_click" => Some(Self::DoubleClick),
            "down" => Some(Self::Down),
            "up" => Some(Self::Up),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SpecialKey {
    Enter,
    Backspace,
    Tab,
    Escape,
    Space,
    Up,
    Down,
    Left,
    Right,
    Delete,
    Home,
    End,
}

impl SpecialKey {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Enter => "enter",
            Self::Backspace => "backspace",
            Self::Tab => "tab",
            Self::Escape => "escape",
            Self::Space => "space",
            Self::Up => "up",
            Self::Down => "down",
            Self::Left => "left",
            Self::Right => "right",
            Self::Delete => "delete",
            Self::Home => "home",
            Self::End => "end",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim() {
            "enter" => Some(Self::Enter),
            "backspace" => Some(Self::Backspace),
            "tab" => Some(Self::Tab),
            "escape" => Some(Self::Escape),
            "space" => Some(Self::Space),
            "up" => Some(Self::Up),
            "down" => Some(Self::Down),
            "left" => Some(Self::Left),
            "right" => Some(Self::Right),
            "delete" => Some(Self::Delete),
            "home" => Some(Self::Home),
            "end" => Some(Self::End),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MovieHotkey {
    Fullscreen,
    Subtitles,
    AudioTrack,
    ScreenOff,
    ScreenWake,
}

impl MovieHotkey {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Fullscreen => "fullscreen",
            Self::Subtitles => "subtitles",
            Self::AudioTrack => "audio_track",
            Self::ScreenOff => "screen_off",
            Self::ScreenWake => "screen_wake",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim() {
            "fullscreen" => Some(Self::Fullscreen),
            "subtitles" => Some(Self::Subtitles),
            "audio_track" => Some(Self::AudioTrack),
            "screen_off" => Some(Self::ScreenOff),
            "screen_wake" => Some(Self::ScreenWake),
            _ => None,
        }
    }
}

/// Pure-Rust dispatch plan for Phase 5 movie hotkeys and monitor power control.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HotkeyDispatchPlan {
    KeyChord {
        target_hwnd: Option<isize>,
        virtual_key: u16,
        modifier_keys: Vec<u16>,
    },
    MonitorPowerOff,
    MonitorWake,
}

/// Pure-Rust router for pointer scaling, special keys, and player-aware movie hotkeys.
/// Mirrors `lib/core/platform/input_hotkey_router.dart`.
pub mod input_router {
    use super::{
        DetectedPlayerWindow, HotkeyDispatchPlan, MediaPlayerKind, MovieHotkey, SpecialKey,
    };
    use crate::core::protocol::constants::MAX_POINTER_DELTA;

    pub const VK_RETURN: u16 = 0x0D;
    pub const VK_BACK: u16 = 0x08;
    pub const VK_TAB: u16 = 0x09;
    pub const VK_ESCAPE: u16 = 0x1B;
    pub const VK_SPACE: u16 = 0x20;
    pub const VK_LEFT: u16 = 0x25;
    pub const VK_UP: u16 = 0x26;
    pub const VK_RIGHT: u16 = 0x27;
    pub const VK_DOWN: u16 = 0x28;
    pub const VK_DELETE: u16 = 0x2E;
    pub const VK_HOME: u16 = 0x24;
    pub const VK_END: u16 = 0x23;
    pub const VK_SHIFT: u16 = 0x10;
    pub const VK_MENU: u16 = 0x12; // Alt

    pub const VK_KEY_A: u16 = 0x41;
    pub const VK_KEY_B: u16 = 0x42;
    pub const VK_KEY_C: u16 = 0x43;
    pub const VK_KEY_F: u16 = 0x46;
    pub const VK_KEY_J: u16 = 0x4A;
    pub const VK_KEY_L: u16 = 0x4C;
    pub const VK_KEY_S: u16 = 0x53;
    pub const VK_KEY_V: u16 = 0x56;
    pub const VK_KEY_3: u16 = 0x33;

    pub fn clamp_delta(value: i32) -> i32 {
        value.clamp(-MAX_POINTER_DELTA, MAX_POINTER_DELTA)
    }

    pub fn clamp_delta_f64(value: f64) -> i32 {
        if !value.is_finite() {
            return 0;
        }
        (value.round() as i32).clamp(-MAX_POINTER_DELTA, MAX_POINTER_DELTA)
    }

    /// Applies subtle velocity-based pointer acceleration scaled by `sensitivity`.
    pub fn scale_pointer_delta(dx: f64, dy: f64, sensitivity: f64) -> (i32, i32) {
        let safe_sens = sensitivity.clamp(0.5, 3.5);
        let speed = (dx * dx + dy * dy).sqrt();
        let accel = 1.0 + (speed / 28.0).clamp(0.0, 0.85);
        let factor = safe_sens * accel;
        (clamp_delta_f64(dx * factor), clamp_delta_f64(dy * factor))
    }

    pub fn map_special_key_to_vk(key: SpecialKey) -> u16 {
        match key {
            SpecialKey::Enter => VK_RETURN,
            SpecialKey::Backspace => VK_BACK,
            SpecialKey::Tab => VK_TAB,
            SpecialKey::Escape => VK_ESCAPE,
            SpecialKey::Space => VK_SPACE,
            SpecialKey::Up => VK_UP,
            SpecialKey::Down => VK_DOWN,
            SpecialKey::Left => VK_LEFT,
            SpecialKey::Right => VK_RIGHT,
            SpecialKey::Delete => VK_DELETE,
            SpecialKey::Home => VK_HOME,
            SpecialKey::End => VK_END,
        }
    }

    pub fn plan_movie_hotkey(
        hotkey: MovieHotkey,
        active_player: Option<&DetectedPlayerWindow>,
    ) -> HotkeyDispatchPlan {
        if hotkey == MovieHotkey::ScreenOff {
            return HotkeyDispatchPlan::MonitorPowerOff;
        }
        if hotkey == MovieHotkey::ScreenWake {
            return HotkeyDispatchPlan::MonitorWake;
        }
        let kind = active_player.map_or(MediaPlayerKind::Unknown, |p| p.kind);
        let hwnd = active_player.map(|p| p.hwnd);

        match hotkey {
            MovieHotkey::Fullscreen => match kind {
                MediaPlayerKind::PotPlayer => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_RETURN,
                    modifier_keys: Vec::new(),
                },
                MediaPlayerKind::Mpc => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_RETURN,
                    modifier_keys: vec![VK_MENU],
                },
                _ => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_KEY_F,
                    modifier_keys: Vec::new(),
                },
            },
            MovieHotkey::Subtitles => {
                let vk = match kind {
                    MediaPlayerKind::PotPlayer => VK_KEY_L,
                    MediaPlayerKind::Mpc => VK_KEY_S,
                    MediaPlayerKind::Vlc => VK_KEY_V,
                    MediaPlayerKind::Mpv => VK_KEY_J,
                    MediaPlayerKind::Browser => VK_KEY_C,
                    _ => VK_KEY_V,
                };
                HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: vk,
                    modifier_keys: Vec::new(),
                }
            }
            MovieHotkey::AudioTrack => match kind {
                MediaPlayerKind::PotPlayer => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_KEY_A,
                    modifier_keys: vec![VK_MENU],
                },
                MediaPlayerKind::Mpc => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_KEY_A,
                    modifier_keys: Vec::new(),
                },
                MediaPlayerKind::Vlc => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_KEY_B,
                    modifier_keys: Vec::new(),
                },
                MediaPlayerKind::Mpv => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_KEY_3,
                    modifier_keys: vec![VK_SHIFT],
                },
                _ => HotkeyDispatchPlan::KeyChord {
                    target_hwnd: hwnd,
                    virtual_key: VK_KEY_A,
                    modifier_keys: Vec::new(),
                },
            },
            MovieHotkey::ScreenOff => HotkeyDispatchPlan::MonitorPowerOff,
            MovieHotkey::ScreenWake => HotkeyDispatchPlan::MonitorWake,
        }
    }
}

/// Platform abstraction for low-latency PC mouse, scroll, keyboard, movie hotkeys,
/// and Custom Macro Deck execution.
pub trait InputControlService: Send + Sync {
    fn move_pointer_relative(&self, dx: i32, dy: i32);
    fn pointer_click(&self, button: PointerButton, action: PointerClickAction);
    fn scroll(&self, dx: i32, dy: i32);
    fn type_text(&self, text: &str);
    fn press_special_key(&self, key: SpecialKey);
    fn trigger_movie_hotkey(&self, hotkey: MovieHotkey);
    fn send_key_chord(&self, virtual_key: u16, modifier_vks: &[u16]) {
        let _ = (virtual_key, modifier_vks);
    }
    fn lock_workstation(&self) {}
    fn launch_whitelisted_app(&self, exe_path: &Path, args: &[String]) -> AppResult<()> {
        let _ = (exe_path, args);
        Ok(())
    }
}

/// Production Windows adapter using `SendInput` and `PostMessageW`.
#[derive(Debug, Default)]
pub struct WindowsInputControlService;

impl WindowsInputControlService {
    pub fn new() -> Self {
        Self
    }
}

impl InputControlService for WindowsInputControlService {
    fn move_pointer_relative(&self, dx: i32, dy: i32) {
        #[cfg(windows)]
        win32_input::move_pointer_relative(dx, dy);
        #[cfg(not(windows))]
        let _ = (dx, dy);
    }

    fn pointer_click(&self, button: PointerButton, action: PointerClickAction) {
        #[cfg(windows)]
        win32_input::pointer_click(button, action);
        #[cfg(not(windows))]
        let _ = (button, action);
    }

    fn scroll(&self, dx: i32, dy: i32) {
        #[cfg(windows)]
        win32_input::scroll(dx, dy);
        #[cfg(not(windows))]
        let _ = (dx, dy);
    }

    fn type_text(&self, text: &str) {
        #[cfg(windows)]
        win32_input::type_text(text);
        #[cfg(not(windows))]
        let _ = text;
    }

    fn press_special_key(&self, key: SpecialKey) {
        #[cfg(windows)]
        {
            let vk = input_router::map_special_key_to_vk(key);
            crate::core::platform::media_control_win::win32_impl::send_windows_key_chord(vk, &[]);
        }
        #[cfg(not(windows))]
        let _ = key;
    }

    fn trigger_movie_hotkey(&self, hotkey: MovieHotkey) {
        #[cfg(windows)]
        win32_input::trigger_movie_hotkey(hotkey);
        #[cfg(not(windows))]
        let _ = hotkey;
    }

    fn send_key_chord(&self, virtual_key: u16, modifier_vks: &[u16]) {
        #[cfg(windows)]
        crate::core::platform::media_control_win::win32_impl::send_windows_key_chord(
            virtual_key,
            modifier_vks,
        );
        #[cfg(not(windows))]
        let _ = (virtual_key, modifier_vks);
    }

    fn lock_workstation(&self) {
        #[cfg(windows)]
        win32_input::lock_workstation();
    }

    fn launch_whitelisted_app(&self, exe_path: &Path, args: &[String]) -> AppResult<()> {
        let ext = exe_path
            .extension()
            .and_then(|e| e.to_str())
            .map(|s| s.to_ascii_lowercase())
            .unwrap_or_default();
        if ext == "lnk" {
            tauri_plugin_opener::open_path(exe_path.to_string_lossy().to_string(), None::<&str>)
                .map_err(|e| AppError::Platform(format!("Failed to launch shortcut: {e}")))
        } else if ext == "exe" {
            // Spawn directly without a shell to prevent command injection.
            std::process::Command::new(exe_path)
                .args(args)
                .spawn()
                .map(|_| ())
                .map_err(|e| AppError::Platform(format!("Failed to launch app: {e}")))
        } else {
            Err(AppError::Validation(
                "Only .exe and .lnk files are allowed.".into(),
            ))
        }
    }
}

/// Recorded actions for deterministic tests.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecordedInputAction {
    Move {
        dx: i32,
        dy: i32,
    },
    Click {
        button: PointerButton,
        action: PointerClickAction,
    },
    Scroll {
        dx: i32,
        dy: i32,
    },
    TypeText(String),
    SpecialKey(SpecialKey),
    MovieHotkey(MovieHotkey),
    KeyChord {
        virtual_key: u16,
        modifiers: Vec<u16>,
    },
    LockWorkstation,
    LaunchApp(PathBuf),
}

#[derive(Clone, Default)]
pub struct InMemoryInputControlService {
    actions: Arc<Mutex<Vec<RecordedInputAction>>>,
}

impl InMemoryInputControlService {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn recorded_actions(&self) -> Vec<RecordedInputAction> {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

impl InputControlService for InMemoryInputControlService {
    fn move_pointer_relative(&self, dx: i32, dy: i32) {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::Move { dx, dy });
    }

    fn pointer_click(&self, button: PointerButton, action: PointerClickAction) {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::Click { button, action });
    }

    fn scroll(&self, dx: i32, dy: i32) {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::Scroll { dx, dy });
    }

    fn type_text(&self, text: &str) {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::TypeText(text.to_string()));
    }

    fn press_special_key(&self, key: SpecialKey) {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::SpecialKey(key));
    }

    fn trigger_movie_hotkey(&self, hotkey: MovieHotkey) {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::MovieHotkey(hotkey));
    }

    fn send_key_chord(&self, virtual_key: u16, modifier_vks: &[u16]) {
        self.actions.lock().unwrap_or_else(|e| e.into_inner()).push(
            RecordedInputAction::KeyChord {
                virtual_key,
                modifiers: modifier_vks.to_vec(),
            },
        );
    }

    fn lock_workstation(&self) {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::LockWorkstation);
    }

    fn launch_whitelisted_app(&self, exe_path: &Path, _args: &[String]) -> AppResult<()> {
        self.actions
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(RecordedInputAction::LaunchApp(exe_path.to_path_buf()));
        Ok(())
    }
}

#[cfg(windows)]
mod win32_input {
    use windows::Win32::Foundation::{LPARAM, WPARAM};
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, INPUT_MOUSE, KEYBDINPUT, KEYEVENTF_KEYUP,
        KEYEVENTF_UNICODE, MOUSEEVENTF_HWHEEL, MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP,
        MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, MOUSEEVENTF_MOVE, MOUSEEVENTF_RIGHTDOWN,
        MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_WHEEL, MOUSEINPUT, MOUSE_EVENT_FLAGS, VIRTUAL_KEY,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        PostMessageW, HWND_BROADCAST, SC_MONITORPOWER, WM_SYSCOMMAND,
    };

    use super::{input_router, HotkeyDispatchPlan, MovieHotkey, PointerButton, PointerClickAction};
    use crate::core::platform::media_control_win::win32_impl;
    use crate::core::protocol::constants::MAX_INPUT_TEXT_LENGTH;

    const WHEEL_DELTA: i32 = 120;

    #[link(name = "user32")]
    extern "system" {
        fn LockWorkStation() -> i32;
    }

    pub fn lock_workstation() {
        unsafe {
            let _ = LockWorkStation();
        }
    }

    pub fn move_pointer_relative(dx: i32, dy: i32) {
        let cx = input_router::clamp_delta(dx);
        let cy = input_router::clamp_delta(dy);
        if cx == 0 && cy == 0 {
            return;
        }
        let inputs = [mouse_input(cx, cy, 0, MOUSEEVENTF_MOVE)];
        unsafe {
            let _ = SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
        }
    }

    pub fn pointer_click(button: PointerButton, action: PointerClickAction) {
        let (down_flag, up_flag) = match button {
            PointerButton::Left => (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
            PointerButton::Right => (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
            PointerButton::Middle => (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
        };
        let inputs: Vec<INPUT> = match action {
            PointerClickAction::Down => vec![mouse_input(0, 0, 0, down_flag)],
            PointerClickAction::Up => vec![mouse_input(0, 0, 0, up_flag)],
            PointerClickAction::Click => vec![
                mouse_input(0, 0, 0, down_flag),
                mouse_input(0, 0, 0, up_flag),
            ],
            PointerClickAction::DoubleClick => vec![
                mouse_input(0, 0, 0, down_flag),
                mouse_input(0, 0, 0, up_flag),
                mouse_input(0, 0, 0, down_flag),
                mouse_input(0, 0, 0, up_flag),
            ],
        };
        unsafe {
            let _ = SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
        }
    }

    pub fn scroll(dx: i32, dy: i32) {
        let cx = input_router::clamp_delta(dx);
        let cy = input_router::clamp_delta(dy);
        if cx == 0 && cy == 0 {
            return;
        }
        let mut inputs = Vec::with_capacity(2);
        if cy != 0 {
            let data = cy.saturating_mul(WHEEL_DELTA) as u32;
            inputs.push(mouse_input(0, 0, data, MOUSEEVENTF_WHEEL));
        }
        if cx != 0 {
            let data = cx.saturating_mul(WHEEL_DELTA) as u32;
            inputs.push(mouse_input(0, 0, data, MOUSEEVENTF_HWHEEL));
        }
        unsafe {
            let _ = SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
        }
    }

    pub fn type_text(text: &str) {
        if text.is_empty() {
            return;
        }
        let normalized = text.replace("\r\n", "\n");
        let bounded: String = normalized.chars().take(MAX_INPUT_TEXT_LENGTH).collect();
        let units: Vec<u16> = bounded.encode_utf16().collect();
        if units.is_empty() {
            return;
        }

        let mut inputs = Vec::with_capacity(units.len() * 2);
        for unit in units {
            if unit == 0x000A {
                inputs.push(vk_input(input_router::VK_RETURN, false));
                inputs.push(vk_input(input_router::VK_RETURN, true));
            } else {
                inputs.push(unicode_input(unit, false));
                inputs.push(unicode_input(unit, true));
            }
        }
        unsafe {
            let _ = SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
        }
    }

    pub fn trigger_movie_hotkey(hotkey: MovieHotkey) {
        let active_player = win32_impl::detect_best_player_window();
        match input_router::plan_movie_hotkey(hotkey, active_player.as_ref()) {
            HotkeyDispatchPlan::MonitorPowerOff => unsafe {
                let _ = PostMessageW(
                    Some(HWND_BROADCAST),
                    WM_SYSCOMMAND,
                    WPARAM(SC_MONITORPOWER as usize),
                    LPARAM(2),
                );
            },
            HotkeyDispatchPlan::MonitorWake => unsafe {
                use windows::Win32::System::Power::{
                    SetThreadExecutionState, ES_DISPLAY_REQUIRED, ES_SYSTEM_REQUIRED,
                };
                let _ = SetThreadExecutionState(ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED);
                let _ = PostMessageW(
                    Some(HWND_BROADCAST),
                    WM_SYSCOMMAND,
                    WPARAM(SC_MONITORPOWER as usize),
                    LPARAM(-1),
                );
                // Submit +1 and -1 as separate SendInput calls so Windows never coalesces them.
                let step_out = [mouse_input(1, 0, 0, MOUSEEVENTF_MOVE)];
                let step_back = [mouse_input(-1, 0, 0, MOUSEEVENTF_MOVE)];
                let input_size = std::mem::size_of::<INPUT>() as i32;
                let _ = SendInput(&step_out, input_size);
                let _ = SendInput(&step_back, input_size);
            },
            HotkeyDispatchPlan::KeyChord {
                target_hwnd,
                virtual_key,
                modifier_keys,
            } => {
                if let Some(hwnd) = target_hwnd {
                    win32_impl::focus_window(hwnd);
                }
                win32_impl::send_windows_key_chord(virtual_key, &modifier_keys);
            }
        }
    }

    fn mouse_input(dx: i32, dy: i32, mouse_data: u32, flags: MOUSE_EVENT_FLAGS) -> INPUT {
        INPUT {
            r#type: INPUT_MOUSE,
            Anonymous: INPUT_0 {
                mi: MOUSEINPUT {
                    dx,
                    dy,
                    mouseData: mouse_data,
                    dwFlags: flags,
                    time: 0,
                    dwExtraInfo: 0,
                },
            },
        }
    }

    fn vk_input(vk: u16, key_up: bool) -> INPUT {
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

    fn unicode_input(code_unit: u16, key_up: bool) -> INPUT {
        INPUT {
            r#type: INPUT_KEYBOARD,
            Anonymous: INPUT_0 {
                ki: KEYBDINPUT {
                    wVk: VIRTUAL_KEY(0),
                    wScan: code_unit,
                    dwFlags: if key_up {
                        KEYEVENTF_UNICODE | KEYEVENTF_KEYUP
                    } else {
                        KEYEVENTF_UNICODE
                    },
                    time: 0,
                    dwExtraInfo: 0,
                },
            },
        }
    }
}
