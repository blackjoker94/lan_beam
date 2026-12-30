use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::broadcast;
use tokio::time::{interval_at, Instant};
use tokio_util::sync::CancellationToken;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::Clock;
use crate::core::protocol::constants::MAX_POWER_TIMER_SECONDS;

/// Target system power action for the reversible countdown timer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SystemPowerMode {
    Sleep,
    Shutdown,
}

impl SystemPowerMode {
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

/// Synced countdown state emitted every second while a power timer is active.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PowerTimerTick {
    pub active: bool,
    pub mode: Option<SystemPowerMode>,
    pub remaining_sec: u32,
    pub ends_at_ms: Option<i64>,
}

impl PowerTimerTick {
    pub const fn inactive() -> Self {
        Self {
            active: false,
            mode: None,
            remaining_sec: 0,
            ends_at_ms: None,
        }
    }
}

/// Low-level OS power action seam for deterministic testing.
pub trait PowerActionExecutor: Send + Sync {
    fn sleep_now(&self) -> bool;
    fn shutdown_now(&self) -> bool;
}

/// No-op executor used in non-Windows builds and tests.
#[derive(Debug, Default)]
pub struct NoopPowerActionExecutor;

impl PowerActionExecutor for NoopPowerActionExecutor {
    fn sleep_now(&self) -> bool {
        false
    }

    fn shutdown_now(&self) -> bool {
        false
    }
}

/// Production Windows executor invoking `powrprof.dll!SetSuspendState` for Sleep
/// and `shutdown.exe /s /t 0` for Shutdown without flashing a console window.
#[derive(Debug, Default)]
pub struct WindowsPowerActionExecutor;

impl PowerActionExecutor for WindowsPowerActionExecutor {
    fn sleep_now(&self) -> bool {
        #[cfg(windows)]
        {
            unsafe { windows::Win32::System::Power::SetSuspendState(false, false, false) }
        }
        #[cfg(not(windows))]
        {
            false
        }
    }

    fn shutdown_now(&self) -> bool {
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            std::process::Command::new("shutdown.exe")
                .args(["/s", "/t", "0"])
                .creation_flags(CREATE_NO_WINDOW)
                .status()
                .is_ok_and(|s| s.success())
        }
        #[cfg(not(windows))]
        {
            false
        }
    }
}

struct PowerTimerInner {
    current_tick: PowerTimerTick,
    active_cancel: Option<CancellationToken>,
}

/// Reversible Sleep/Shutdown countdown scheduler backed by Tokio timers.
///
/// Rescheduling cleanly cancels any previously active task, and `cancel()`
/// guarantees zero stray executions after cancellation.
pub struct PowerTimerService {
    executor: Arc<dyn PowerActionExecutor>,
    clock: Arc<dyn Clock>,
    app_cancel: CancellationToken,
    inner: Arc<Mutex<PowerTimerInner>>,
    tick_tx: broadcast::Sender<PowerTimerTick>,
}

impl PowerTimerService {
    pub fn new(
        executor: Arc<dyn PowerActionExecutor>,
        clock: Arc<dyn Clock>,
        app_cancel: CancellationToken,
    ) -> Self {
        let (tick_tx, _) = broadcast::channel(64);
        Self {
            executor,
            clock,
            app_cancel,
            inner: Arc::new(Mutex::new(PowerTimerInner {
                current_tick: PowerTimerTick::inactive(),
                active_cancel: None,
            })),
            tick_tx,
        }
    }

    pub fn subscribe(&self) -> broadcast::Receiver<PowerTimerTick> {
        self.tick_tx.subscribe()
    }

    pub fn current_tick(&self) -> PowerTimerTick {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .current_tick
    }

    /// Schedules a reversible Sleep or Shutdown countdown timer (`1..=86400s`).
    pub fn schedule(&self, mode: SystemPowerMode, duration_sec: u32) -> AppResult<PowerTimerTick> {
        if !(1..=MAX_POWER_TIMER_SECONDS).contains(&duration_sec) {
            return Err(AppError::Validation(format!(
                "Timer duration must be between 1 and {MAX_POWER_TIMER_SECONDS} seconds."
            )));
        }

        let ends_at_ms = self
            .clock
            .now_ms()
            .saturating_add(i64::from(duration_sec).saturating_mul(1000));
        let initial_tick = PowerTimerTick {
            active: true,
            mode: Some(mode),
            remaining_sec: duration_sec,
            ends_at_ms: Some(ends_at_ms),
        };

        let timer_cancel = self.app_cancel.child_token();
        {
            let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(prev) = guard.active_cancel.take() {
                prev.cancel();
            }
            guard.active_cancel = Some(timer_cancel.clone());
            guard.current_tick = initial_tick;
        }
        let _ = self.tick_tx.send(initial_tick);

        let inner = Arc::clone(&self.inner);
        let tick_tx = self.tick_tx.clone();
        let executor = Arc::clone(&self.executor);

        tokio::spawn(async move {
            let mut ticker = interval_at(
                Instant::now() + Duration::from_secs(1),
                Duration::from_secs(1),
            );
            loop {
                tokio::select! {
                    biased;
                    _ = timer_cancel.cancelled() => break,
                    _ = ticker.tick() => {
                        let (should_fire, next_tick) = {
                            let mut guard = inner.lock().unwrap_or_else(|e| e.into_inner());
                            if timer_cancel.is_cancelled() || !guard.current_tick.active {
                                break;
                            }
                            let next_remaining = guard.current_tick.remaining_sec.saturating_sub(1);
                            if next_remaining == 0 {
                                guard.active_cancel = None;
                                guard.current_tick = PowerTimerTick::inactive();
                                (true, PowerTimerTick::inactive())
                            } else {
                                let updated = PowerTimerTick {
                                    active: true,
                                    mode: Some(mode),
                                    remaining_sec: next_remaining,
                                    ends_at_ms: Some(ends_at_ms),
                                };
                                guard.current_tick = updated;
                                (false, updated)
                            }
                        };
                        let _ = tick_tx.send(next_tick);
                        if should_fire {
                            let _ = tokio::task::spawn_blocking(move || match mode {
                                SystemPowerMode::Sleep => executor.sleep_now(),
                                SystemPowerMode::Shutdown => executor.shutdown_now(),
                            })
                            .await;
                            break;
                        }
                    }
                }
            }
        });

        Ok(initial_tick)
    }

    /// Cancels any active countdown immediately and emits an inactive tick.
    pub fn cancel(&self) -> PowerTimerTick {
        let should_emit = {
            let mut guard = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            if let Some(prev) = guard.active_cancel.take() {
                prev.cancel();
            }
            if guard.current_tick.active {
                guard.current_tick = PowerTimerTick::inactive();
                true
            } else {
                false
            }
        };
        let inactive = PowerTimerTick::inactive();
        if should_emit {
            let _ = self.tick_tx.send(inactive);
        }
        inactive
    }
}
