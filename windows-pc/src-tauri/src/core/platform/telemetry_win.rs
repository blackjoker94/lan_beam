use std::sync::{Arc, Mutex};

/// Computes CPU usage percentage (`0..=100`) from `GetSystemTimes` counter deltas.
///
/// Note: Windows `kernel_delta` includes `idle_delta`.
pub fn compute_cpu_percent_from_deltas(idle_delta: i64, kernel_delta: i64, user_delta: i64) -> u8 {
    let total = kernel_delta.saturating_add(user_delta);
    if total <= 0 {
        return 0;
    }
    let busy = total.saturating_sub(idle_delta).max(0);
    let pct = ((busy as f64) * 100.0) / (total as f64);
    pct.round().clamp(0.0, 100.0) as u8
}

/// Snapshot of local PC system load, memory, disk free space, and uptime.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalHostTelemetry {
    pub cpu_percent: u8,
    pub ram_used_mb: u64,
    pub ram_total_mb: u64,
    pub disk_free_gb: u64,
    pub disk_total_gb: u64,
    pub uptime_sec: u64,
    pub host_label: String,
}

/// Snapshot of local device battery state.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LocalBatteryStatus {
    pub percent: u8,
    pub is_charging: bool,
}

/// Platform abstraction for host telemetry and battery status.
pub trait SystemTelemetryService: Send + Sync {
    fn read_host_telemetry(&self) -> Option<LocalHostTelemetry>;
    fn read_battery_status(&self) -> Option<LocalBatteryStatus>;
}

/// Production Windows telemetry adapter backed by `kernel32` Win32 APIs.
#[derive(Default)]
pub struct WindowsSystemTelemetryService {
    prev_cpu: Mutex<Option<(u64, u64, u64)>>,
}

impl WindowsSystemTelemetryService {
    pub fn new() -> Self {
        Self::default()
    }
}

impl SystemTelemetryService for WindowsSystemTelemetryService {
    fn read_host_telemetry(&self) -> Option<LocalHostTelemetry> {
        #[cfg(windows)]
        {
            let cpu_percent = {
                let mut prev = self.prev_cpu.lock().unwrap_or_else(|e| e.into_inner());
                win32_telemetry::read_cpu_percent(&mut prev)
            };
            let (ram_used_mb, ram_total_mb) = win32_telemetry::read_memory_mb();
            let (disk_free_gb, disk_total_gb) = win32_telemetry::read_system_disk_gb();
            let uptime_sec = win32_telemetry::read_uptime_seconds();
            let host_label = hostname::get()
                .ok()
                .and_then(|s| s.into_string().ok())
                .unwrap_or_else(|| "Windows-PC".to_string());

            Some(LocalHostTelemetry {
                cpu_percent,
                ram_used_mb,
                ram_total_mb,
                disk_free_gb,
                disk_total_gb,
                uptime_sec,
                host_label,
            })
        }
        #[cfg(not(windows))]
        {
            None
        }
    }

    fn read_battery_status(&self) -> Option<LocalBatteryStatus> {
        #[cfg(windows)]
        {
            win32_telemetry::read_battery_status()
        }
        #[cfg(not(windows))]
        {
            None
        }
    }
}

/// Deterministic in-memory mock for unit and WSS integration tests.
#[derive(Clone, Default)]
pub struct InMemorySystemTelemetryService {
    telemetry: Arc<Mutex<Option<LocalHostTelemetry>>>,
    battery: Arc<Mutex<Option<LocalBatteryStatus>>>,
}

impl InMemorySystemTelemetryService {
    pub fn new(telemetry: Option<LocalHostTelemetry>, battery: Option<LocalBatteryStatus>) -> Self {
        Self {
            telemetry: Arc::new(Mutex::new(telemetry)),
            battery: Arc::new(Mutex::new(battery)),
        }
    }
}

impl SystemTelemetryService for InMemorySystemTelemetryService {
    fn read_host_telemetry(&self) -> Option<LocalHostTelemetry> {
        self.telemetry
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    fn read_battery_status(&self) -> Option<LocalBatteryStatus> {
        *self.battery.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[cfg(windows)]
mod win32_telemetry {
    use windows::core::{HSTRING, PCWSTR};
    use windows::Win32::Foundation::FILETIME;
    use windows::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
    use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
    use windows::Win32::System::SystemInformation::{
        GetTickCount64, GlobalMemoryStatusEx, MEMORYSTATUSEX,
    };
    use windows::Win32::System::Threading::GetSystemTimes;

    use super::{compute_cpu_percent_from_deltas, LocalBatteryStatus};

    pub fn read_cpu_percent(prev: &mut Option<(u64, u64, u64)>) -> u8 {
        let mut idle = FILETIME::default();
        let mut kernel = FILETIME::default();
        let mut user = FILETIME::default();
        let ok = unsafe { GetSystemTimes(Some(&mut idle), Some(&mut kernel), Some(&mut user)) };
        if ok.is_err() {
            return 0;
        }
        let idle_val = filetime_to_u64(idle);
        let kernel_val = filetime_to_u64(kernel);
        let user_val = filetime_to_u64(user);

        let previous = *prev;
        *prev = Some((idle_val, kernel_val, user_val));

        let Some((p_idle, p_kernel, p_user)) = previous else {
            return 0;
        };
        compute_cpu_percent_from_deltas(
            idle_val.saturating_sub(p_idle) as i64,
            kernel_val.saturating_sub(p_kernel) as i64,
            user_val.saturating_sub(p_user) as i64,
        )
    }

    pub fn read_memory_mb() -> (u64, u64) {
        let mut mem = MEMORYSTATUSEX {
            dwLength: std::mem::size_of::<MEMORYSTATUSEX>() as u32,
            ..Default::default()
        };
        if unsafe { GlobalMemoryStatusEx(&mut mem) }.is_err() {
            return (0, 0);
        }
        let total = mem.ullTotalPhys;
        let used = total.saturating_sub(mem.ullAvailPhys);
        const MB: u64 = 1024 * 1024;
        (used / MB, total / MB)
    }

    pub fn read_system_disk_gb() -> (u64, u64) {
        let drive = std::env::var("SystemDrive").unwrap_or_else(|_| "C:".to_string());
        let path = HSTRING::from(format!("{drive}\\"));
        let mut free_caller = 0u64;
        let mut total_bytes = 0u64;
        let mut total_free = 0u64;
        let ok = unsafe {
            GetDiskFreeSpaceExW(
                PCWSTR(path.as_ptr()),
                Some(&mut free_caller),
                Some(&mut total_bytes),
                Some(&mut total_free),
            )
        };
        if ok.is_err() {
            return (0, 0);
        }
        const GB: u64 = 1024 * 1024 * 1024;
        (total_free / GB, total_bytes / GB)
    }

    pub fn read_uptime_seconds() -> u64 {
        unsafe { GetTickCount64() / 1000 }
    }

    pub fn read_battery_status() -> Option<LocalBatteryStatus> {
        let mut status = SYSTEM_POWER_STATUS::default();
        if unsafe { GetSystemPowerStatus(&mut status) }.is_err() {
            return None;
        }
        let pct = status.BatteryLifePercent;
        if pct == 255 || pct > 100 {
            return None;
        }
        let is_charging = status.ACLineStatus == 1 || (status.BatteryFlag & 8) != 0;
        Some(LocalBatteryStatus {
            percent: pct,
            is_charging,
        })
    }

    fn filetime_to_u64(ft: FILETIME) -> u64 {
        (u64::from(ft.dwHighDateTime) << 32) | u64::from(ft.dwLowDateTime)
    }
}
