use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

#[cfg(not(windows))]
use crate::core::error::AppError;
use crate::core::error::AppResult;

pub const AUTOSTART_RUN_SUBKEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
pub const AUTOSTART_VALUE_NAME: &str = "LanBeam";
pub const AUTOSTART_MINIMIZED_ARG: &str = "--minimized";

/// Formats the quoted Windows Registry Run command with the `--minimized` flag.
pub fn format_autostart_command(exe_path: &Path) -> String {
    format!("\"{}\" {}", exe_path.display(), AUTOSTART_MINIMIZED_ARG)
}

/// Returns `true` when a Windows Registry `Run` string contains a non-empty command.
pub fn is_valid_autostart_value(raw: &str) -> bool {
    let trimmed = raw.trim_matches('\0').trim();
    !trimmed.is_empty()
}

/// Returns `true` when the process was launched with `--minimized` or `--autostart`.
pub fn is_minimized_launch_arg<I, S>(args: I) -> bool
where
    I: IntoIterator<Item = S>,
    S: AsRef<str>,
{
    args.into_iter().any(|arg| {
        let trimmed = arg.as_ref().trim();
        trimmed.eq_ignore_ascii_case("--minimized") || trimmed.eq_ignore_ascii_case("--autostart")
    })
}

/// Abstraction for managing Windows startup registration (enables deterministic tests).
pub trait AutostartService: Send + Sync {
    fn is_enabled(&self) -> bool;
    fn set_enabled(&self, enabled: bool) -> AppResult<bool>;
}

/// Deterministic in-memory mock for unit and hub integration tests.
#[derive(Clone, Default)]
pub struct InMemoryAutostartService {
    enabled: Arc<AtomicBool>,
}

impl InMemoryAutostartService {
    pub fn new(initial: bool) -> Self {
        Self {
            enabled: Arc::new(AtomicBool::new(initial)),
        }
    }
}

impl AutostartService for InMemoryAutostartService {
    fn is_enabled(&self) -> bool {
        self.enabled.load(Ordering::Relaxed)
    }

    fn set_enabled(&self, enabled: bool) -> AppResult<bool> {
        self.enabled.store(enabled, Ordering::Relaxed);
        Ok(enabled)
    }
}

/// Production Windows Registry Run-key implementation (`HKCU\...\Run\LanBeam`).
/// Launches LanBeam silently minimized to the system tray on Windows sign-in.
#[derive(Debug, Default)]
pub struct WindowsRegistryAutostartService;

impl WindowsRegistryAutostartService {
    pub fn new() -> Self {
        Self
    }
}

impl AutostartService for WindowsRegistryAutostartService {
    fn is_enabled(&self) -> bool {
        #[cfg(windows)]
        {
            win32_autostart::is_enabled()
        }
        #[cfg(not(windows))]
        {
            false
        }
    }

    fn set_enabled(&self, enabled: bool) -> AppResult<bool> {
        #[cfg(windows)]
        {
            win32_autostart::set_enabled(enabled)
        }
        #[cfg(not(windows))]
        {
            let _ = enabled;
            Err(AppError::Platform(
                "Windows auto-start is only supported on Windows.".to_string(),
            ))
        }
    }
}

#[cfg(windows)]
mod win32_autostart {
    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{ERROR_FILE_NOT_FOUND, ERROR_SUCCESS};
    use windows::Win32::System::Registry::{
        RegCloseKey, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW, HKEY,
        HKEY_CURRENT_USER, KEY_QUERY_VALUE, KEY_SET_VALUE, REG_EXPAND_SZ, REG_SZ, REG_VALUE_TYPE,
    };

    use super::{format_autostart_command, AUTOSTART_RUN_SUBKEY, AUTOSTART_VALUE_NAME};
    use crate::core::error::{AppError, AppResult};

    struct HkeyGuard(HKEY);

    impl Drop for HkeyGuard {
        fn drop(&mut self) {
            if !self.0.is_invalid() {
                unsafe {
                    let _ = RegCloseKey(self.0);
                }
            }
        }
    }

    fn to_wide_null(value: &str) -> Vec<u16> {
        value.encode_utf16().chain(std::iter::once(0)).collect()
    }

    pub fn is_enabled() -> bool {
        let subkey = to_wide_null(AUTOSTART_RUN_SUBKEY);
        let value_name = to_wide_null(AUTOSTART_VALUE_NAME);
        let mut hkey = HKEY::default();
        let open_res = unsafe {
            RegOpenKeyExW(
                HKEY_CURRENT_USER,
                PCWSTR(subkey.as_ptr()),
                Some(0),
                KEY_QUERY_VALUE,
                &mut hkey,
            )
        };
        if open_res != ERROR_SUCCESS {
            return false;
        }
        let _guard = HkeyGuard(hkey);

        let mut val_type = REG_VALUE_TYPE::default();
        let mut byte_len: u32 = 0;
        let query_res = unsafe {
            RegQueryValueExW(
                hkey,
                PCWSTR(value_name.as_ptr()),
                None,
                Some(&mut val_type),
                None,
                Some(&mut byte_len),
            )
        };
        if query_res != ERROR_SUCCESS
            || (val_type != REG_SZ && val_type != REG_EXPAND_SZ)
            || !(4..=32_768).contains(&byte_len)
        {
            return false;
        }

        let mut wide = vec![0u16; (byte_len as usize).div_ceil(2)];
        let mut read_len = (wide.len() * 2) as u32;
        let read_res = unsafe {
            RegQueryValueExW(
                hkey,
                PCWSTR(value_name.as_ptr()),
                None,
                None,
                Some(wide.as_mut_ptr().cast::<u8>()),
                Some(&mut read_len),
            )
        };
        if read_res != ERROR_SUCCESS {
            return false;
        }
        let code_units = (read_len as usize / 2).min(wide.len());
        let decoded = String::from_utf16_lossy(&wide[..code_units]);
        super::is_valid_autostart_value(&decoded)
    }

    pub fn set_enabled(enabled: bool) -> AppResult<bool> {
        let subkey = to_wide_null(AUTOSTART_RUN_SUBKEY);
        let value_name = to_wide_null(AUTOSTART_VALUE_NAME);
        let mut hkey = HKEY::default();
        let open_res = unsafe {
            RegOpenKeyExW(
                HKEY_CURRENT_USER,
                PCWSTR(subkey.as_ptr()),
                Some(0),
                KEY_SET_VALUE | KEY_QUERY_VALUE,
                &mut hkey,
            )
        };
        if open_res != ERROR_SUCCESS {
            return Err(AppError::Platform(format!(
                "Failed to open Windows Run registry key (code {}).",
                open_res.0
            )));
        }
        let _guard = HkeyGuard(hkey);

        if enabled {
            let exe_path = std::env::current_exe().map_err(|e| {
                AppError::Platform(format!("Failed to resolve executable path: {e}"))
            })?;
            let command = format_autostart_command(&exe_path);
            let wide = to_wide_null(&command);
            let bytes =
                unsafe { std::slice::from_raw_parts(wide.as_ptr().cast::<u8>(), wide.len() * 2) };
            let set_res = unsafe {
                RegSetValueExW(
                    hkey,
                    PCWSTR(value_name.as_ptr()),
                    Some(0),
                    REG_SZ,
                    Some(bytes),
                )
            };
            if set_res != ERROR_SUCCESS {
                return Err(AppError::Platform(format!(
                    "Failed to write Windows auto-start entry (code {}).",
                    set_res.0
                )));
            }
            Ok(true)
        } else {
            let del_res = unsafe { RegDeleteValueW(hkey, PCWSTR(value_name.as_ptr())) };
            if del_res != ERROR_SUCCESS && del_res != ERROR_FILE_NOT_FOUND {
                return Err(AppError::Platform(format!(
                    "Failed to remove Windows auto-start entry (code {}).",
                    del_res.0
                )));
            }
            Ok(false)
        }
    }
}
