use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use sha2::{Digest, Sha256};
use tauri::AppHandle;
use tauri_plugin_opener::OpenerExt;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::Clock;
use crate::core::security::url_validator::parse_valid_http_url;

pub const DEFAULT_LOOP_SUPPRESSION_MS: i64 = 15_000;

/// Abstraction over the OS text clipboard for deterministic unit/integration tests.
pub trait ClipboardProvider: Send + Sync {
    fn read_text(&self) -> AppResult<Option<String>>;
    fn write_text(&self, text: &str) -> AppResult<()>;
}

/// Thread-safe in-memory clipboard double for deterministic tests.
#[derive(Default)]
pub struct InMemoryClipboardProvider {
    value: Mutex<Option<String>>,
}

impl InMemoryClipboardProvider {
    pub fn new(initial: Option<String>) -> Self {
        Self {
            value: Mutex::new(initial),
        }
    }
}

impl ClipboardProvider for InMemoryClipboardProvider {
    fn read_text(&self) -> AppResult<Option<String>> {
        let guard = self
            .value
            .lock()
            .map_err(|_| AppError::Platform("In-memory clipboard lock poisoned.".to_string()))?;
        Ok(guard.clone())
    }

    fn write_text(&self, text: &str) -> AppResult<()> {
        let mut guard = self
            .value
            .lock()
            .map_err(|_| AppError::Platform("In-memory clipboard lock poisoned.".to_string()))?;
        *guard = Some(text.to_string());
        Ok(())
    }
}

/// Native Win32 UTF-16 text clipboard adapter (`CF_UNICODETEXT`).
#[derive(Default)]
pub struct WindowsClipboardProvider;

impl ClipboardProvider for WindowsClipboardProvider {
    fn read_text(&self) -> AppResult<Option<String>> {
        win_read_clipboard_text()
    }

    fn write_text(&self, text: &str) -> AppResult<()> {
        win_write_clipboard_text(text)
    }
}

#[cfg(windows)]
fn open_clipboard_with_retry() -> AppResult<()> {
    use windows::Win32::System::DataExchange::OpenClipboard;
    for attempt in 0..5 {
        if unsafe { OpenClipboard(None) }.is_ok() {
            return Ok(());
        }
        if attempt < 4 {
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
    }
    Err(AppError::Platform(
        "Unable to open Windows clipboard (busy).".to_string(),
    ))
}

#[cfg(windows)]
struct ClipboardGuard;

#[cfg(windows)]
impl Drop for ClipboardGuard {
    fn drop(&mut self) {
        unsafe {
            let _ = windows::Win32::System::DataExchange::CloseClipboard();
        }
    }
}

#[cfg(windows)]
fn win_read_clipboard_text() -> AppResult<Option<String>> {
    use windows::Win32::Foundation::HGLOBAL;
    use windows::Win32::System::DataExchange::{GetClipboardData, IsClipboardFormatAvailable};
    use windows::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};
    use windows::Win32::System::Ole::CF_UNICODETEXT;

    const CF_TEXT_FMT: u32 = CF_UNICODETEXT.0 as u32;
    if unsafe { IsClipboardFormatAvailable(CF_TEXT_FMT) }.is_err() {
        return Ok(None);
    }

    open_clipboard_with_retry()?;
    let _clip_guard = ClipboardGuard;

    let handle = unsafe { GetClipboardData(CF_TEXT_FMT) }
        .map_err(|e| AppError::Platform(format!("GetClipboardData failed: {e}")))?;
    let hglobal = HGLOBAL(handle.0);
    if hglobal.is_invalid() {
        return Ok(None);
    }

    let size_bytes = unsafe { GlobalSize(hglobal) };
    if size_bytes < 2 {
        return Ok(None);
    }

    let ptr = unsafe { GlobalLock(hglobal) } as *const u16;
    if ptr.is_null() {
        return Err(AppError::Platform("GlobalLock returned null.".to_string()));
    }

    let result = {
        let max_units = size_bytes / std::mem::size_of::<u16>();
        let slice = unsafe { std::slice::from_raw_parts(ptr, max_units) };
        let len = slice.iter().position(|&u| u == 0).unwrap_or(slice.len());
        String::from_utf16_lossy(&slice[..len])
    };

    unsafe {
        let _ = GlobalUnlock(hglobal);
    }
    Ok(Some(result))
}

#[cfg(windows)]
fn win_write_clipboard_text(text: &str) -> AppResult<()> {
    use windows::Win32::Foundation::{GlobalFree, HANDLE, HGLOBAL};
    use windows::Win32::System::DataExchange::{EmptyClipboard, SetClipboardData};
    use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};
    use windows::Win32::System::Ole::CF_UNICODETEXT;

    let utf16: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();
    let byte_len = utf16.len().saturating_mul(std::mem::size_of::<u16>());

    open_clipboard_with_retry()?;
    let _clip_guard = ClipboardGuard;

    unsafe { EmptyClipboard() }
        .map_err(|e| AppError::Platform(format!("EmptyClipboard failed: {e}")))?;

    let hglobal: HGLOBAL = unsafe { GlobalAlloc(GMEM_MOVEABLE, byte_len) }
        .map_err(|e| AppError::Platform(format!("GlobalAlloc failed: {e}")))?;

    let dst = unsafe { GlobalLock(hglobal) } as *mut u16;
    if dst.is_null() {
        unsafe {
            let _ = GlobalFree(Some(hglobal));
        }
        return Err(AppError::Platform("GlobalLock returned null.".to_string()));
    }

    unsafe {
        std::ptr::copy_nonoverlapping(utf16.as_ptr(), dst, utf16.len());
        let _ = GlobalUnlock(hglobal);
    }

    // Ownership of `hglobal` transfers to the OS strictly on success.
    if let Err(err) = unsafe { SetClipboardData(CF_UNICODETEXT.0 as u32, Some(HANDLE(hglobal.0))) }
    {
        unsafe {
            let _ = GlobalFree(Some(hglobal));
        }
        return Err(AppError::Platform(format!(
            "SetClipboardData failed: {err}"
        )));
    }

    Ok(())
}

#[cfg(not(windows))]
fn win_read_clipboard_text() -> AppResult<Option<String>> {
    Err(AppError::Platform(
        "Windows clipboard is only supported on Windows.".to_string(),
    ))
}

#[cfg(not(windows))]
fn win_write_clipboard_text(_text: &str) -> AppResult<()> {
    Err(AppError::Platform(
        "Windows clipboard is only supported on Windows.".to_string(),
    ))
}

/// External browser launcher abstraction (strictly validated `http`/`https` only).
pub trait UrlLauncher: Send + Sync {
    fn open_external_url(&self, raw_url: &str) -> AppResult<()>;
}

/// No-op launcher used before Tauri setup completes or in pure unit tests.
#[derive(Default)]
pub struct NoopUrlLauncher;

impl UrlLauncher for NoopUrlLauncher {
    fn open_external_url(&self, raw_url: &str) -> AppResult<()> {
        if parse_valid_http_url(raw_url).is_none() {
            return Err(AppError::Validation(
                "Blocked unsafe or invalid URL scheme.".to_string(),
            ));
        }
        Ok(())
    }
}

/// Launches validated `http`/`https` URLs via `tauri-plugin-opener`.
pub struct TauriUrlLauncher {
    app: AppHandle,
}

impl TauriUrlLauncher {
    pub fn new(app: AppHandle) -> Self {
        Self { app }
    }
}

impl UrlLauncher for TauriUrlLauncher {
    fn open_external_url(&self, raw_url: &str) -> AppResult<()> {
        let valid_url = parse_valid_http_url(raw_url).ok_or_else(|| {
            AppError::Validation("Blocked unsafe or invalid URL scheme.".to_string())
        })?;
        self.app
            .opener()
            .open_url(valid_url, None::<&str>)
            .map_err(|e| AppError::Platform(format!("Failed to open URL in browser: {e}")))
    }
}

/// SHA-256 echo-loop suppression cache for bidirectional clipboard auto-sync.
/// Mirrors `lib/features/clipboard/data/datasource/clipboard_loop_guard.dart`.
pub struct ClipboardLoopGuard {
    suppression_window_ms: i64,
    clock: Arc<dyn Clock>,
    recent_remote_hashes: HashMap<String, i64>,
    recent_outbound_hashes: HashMap<String, i64>,
    last_observed_local_hash: Option<String>,
}

impl ClipboardLoopGuard {
    pub fn new(clock: Arc<dyn Clock>, suppression_window_ms: i64) -> Self {
        Self {
            suppression_window_ms,
            clock,
            recent_remote_hashes: HashMap::new(),
            recent_outbound_hashes: HashMap::new(),
            last_observed_local_hash: None,
        }
    }

    pub fn with_default_window(clock: Arc<dyn Clock>) -> Self {
        Self::new(clock, DEFAULT_LOOP_SUPPRESSION_MS)
    }

    /// Computes lowercase 64-character hex SHA-256 digest for UTF-8 `text`.
    pub fn compute_sha256(text: &str) -> String {
        let mut hasher = Sha256::new();
        hasher.update(text.as_bytes());
        hex::encode(hasher.finalize())
    }

    /// Records a hash received from a remote peer right before writing locally.
    pub fn record_remote_received(&mut self, hash: &str) {
        let normalized = hash.to_ascii_lowercase();
        let expires_at = self
            .clock
            .now_ms()
            .saturating_add(self.suppression_window_ms);
        self.recent_remote_hashes
            .insert(normalized.clone(), expires_at);
        self.last_observed_local_hash = Some(normalized);
    }

    /// Records a hash just beamed outbound to avoid re-sending on the next tick.
    pub fn record_outbound_sent(&mut self, hash: &str) {
        let normalized = hash.to_ascii_lowercase();
        let expires_at = self
            .clock
            .now_ms()
            .saturating_add(self.suppression_window_ms);
        self.recent_outbound_hashes
            .insert(normalized.clone(), expires_at);
        self.last_observed_local_hash = Some(normalized);
    }

    /// Records the hash currently sitting in the local OS clipboard (e.g., when
    /// enabling Auto-Sync so pre-existing text is not blasted immediately).
    pub fn mark_local_observed(&mut self, hash: &str) {
        self.last_observed_local_hash = Some(hash.to_ascii_lowercase());
    }

    /// Returns `true` when `hash` should be suppressed from Auto-Sync broadcast.
    pub fn should_suppress_auto_sync(&mut self, hash: &str) -> bool {
        let normalized = hash.to_ascii_lowercase();
        self.prune_expired();

        if self.last_observed_local_hash.as_deref() == Some(normalized.as_str()) {
            return true;
        }
        if self.recent_remote_hashes.contains_key(&normalized) {
            return true;
        }
        if self.recent_outbound_hashes.contains_key(&normalized) {
            return true;
        }
        false
    }

    fn prune_expired(&mut self) {
        let now = self.clock.now_ms();
        self.recent_remote_hashes
            .retain(|_, &mut expires_at| now < expires_at);
        self.recent_outbound_hashes
            .retain(|_, &mut expires_at| now < expires_at);
    }
}
