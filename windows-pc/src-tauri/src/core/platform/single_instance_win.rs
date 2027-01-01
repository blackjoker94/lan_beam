/// Production Windows named mutex and focus-event names.
pub const SINGLE_INSTANCE_MUTEX_NAME: &str = r"Local\LanBeamHubSingleInstanceMutex";
pub const SINGLE_INSTANCE_EVENT_NAME: &str = r"Local\LanBeamHubShowWindowEvent";

/// Outcome of attempting to acquire the single-instance lock at startup.
#[derive(Debug)]
pub enum SingleInstanceOutcome {
    Primary(SingleInstanceGuard),
    SecondarySignaled,
}

/// Holds the Windows named mutex and focus-listener thread for the primary instance.
#[derive(Debug)]
pub struct SingleInstanceGuard {
    #[cfg(windows)]
    inner: win32_single_instance::GuardInner,
}

impl SingleInstanceGuard {
    /// Spawns a zero-polling background thread that invokes `on_focus` whenever
    /// a secondary launch signals the named event.
    pub fn spawn_focus_listener<F>(&mut self, on_focus: F)
    where
        F: Fn() + Send + 'static,
    {
        #[cfg(windows)]
        self.inner.spawn_focus_listener(on_focus);
        #[cfg(not(windows))]
        let _ = on_focus;
    }
}

/// Acquires the default LanBeam single-instance mutex.
/// When another instance is already running, optionally signals it to focus its window.
pub fn acquire_default_single_instance(signal_existing: bool) -> SingleInstanceOutcome {
    acquire_single_instance(
        SINGLE_INSTANCE_MUTEX_NAME,
        SINGLE_INSTANCE_EVENT_NAME,
        signal_existing,
    )
}

/// Acquires a named single-instance mutex/event pair.
pub fn acquire_single_instance(
    mutex_name: &str,
    event_name: &str,
    signal_existing: bool,
) -> SingleInstanceOutcome {
    #[cfg(windows)]
    {
        win32_single_instance::acquire(mutex_name, event_name, signal_existing)
    }
    #[cfg(not(windows))]
    {
        let _ = (mutex_name, event_name, signal_existing);
        SingleInstanceOutcome::Primary(SingleInstanceGuard {})
    }
}

#[cfg(windows)]
mod win32_single_instance {
    use std::thread::{self, JoinHandle};

    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{
        CloseHandle, GetLastError, ERROR_ALREADY_EXISTS, HANDLE, WAIT_OBJECT_0,
    };
    use windows::Win32::System::Threading::{
        CreateEventW, CreateMutexW, OpenEventW, SetEvent, WaitForMultipleObjects, INFINITE,
        SYNCHRONIZATION_ACCESS_RIGHTS,
    };

    use super::{SingleInstanceGuard, SingleInstanceOutcome};

    /// `EVENT_MODIFY_STATE` (0x0002) for signaling an existing instance's focus event.
    const EVENT_MODIFY_STATE_FLAG: SYNCHRONIZATION_ACCESS_RIGHTS =
        SYNCHRONIZATION_ACCESS_RIGHTS(0x0002);

    /// `Send`-safe wrapper around a raw Win32 kernel `HANDLE`.
    #[derive(Debug, Clone, Copy)]
    struct SendHandle(usize);

    impl SendHandle {
        fn from_handle(handle: HANDLE) -> Self {
            Self(handle.0 as usize)
        }

        fn as_handle(self) -> HANDLE {
            HANDLE(self.0 as *mut core::ffi::c_void)
        }
    }

    fn to_wide_null(value: &str) -> Vec<u16> {
        value.encode_utf16().chain(std::iter::once(0)).collect()
    }

    fn close_handle_safe(handle: HANDLE) {
        if !handle.is_invalid() {
            unsafe {
                let _ = CloseHandle(handle);
            }
        }
    }

    #[derive(Debug)]
    pub struct GuardInner {
        mutex: SendHandle,
        show_event: SendHandle,
        stop_event: SendHandle,
        listener: Option<JoinHandle<()>>,
    }

    impl GuardInner {
        pub fn spawn_focus_listener<F>(&mut self, on_focus: F)
        where
            F: Fn() + Send + 'static,
        {
            if self.listener.is_some() || self.show_event.0 == 0 || self.stop_event.0 == 0 {
                return;
            }
            let show_ev = self.show_event;
            let stop_ev = self.stop_event;
            let handle = thread::spawn(move || {
                let handles = [show_ev.as_handle(), stop_ev.as_handle()];
                loop {
                    let wait = unsafe { WaitForMultipleObjects(&handles, false, INFINITE) };
                    if wait == WAIT_OBJECT_0 {
                        on_focus();
                    } else {
                        // WAIT_OBJECT_0 + 1 is stop_event; WAIT_FAILED or unexpected exits cleanly.
                        break;
                    }
                }
            });
            self.listener = Some(handle);
        }
    }

    impl Drop for GuardInner {
        fn drop(&mut self) {
            if self.stop_event.0 != 0 {
                unsafe {
                    let _ = SetEvent(self.stop_event.as_handle());
                }
            }
            if let Some(join) = self.listener.take() {
                let _ = join.join();
            }
            close_handle_safe(self.stop_event.as_handle());
            close_handle_safe(self.show_event.as_handle());
            close_handle_safe(self.mutex.as_handle());
        }
    }

    pub fn acquire(
        mutex_name: &str,
        event_name: &str,
        signal_existing: bool,
    ) -> SingleInstanceOutcome {
        let mutex_wide = to_wide_null(mutex_name);
        let event_wide = to_wide_null(event_name);

        let mutex = match unsafe { CreateMutexW(None, false, PCWSTR(mutex_wide.as_ptr())) } {
            Ok(h) => h,
            Err(_) => {
                // Fail open if OS denies named object creation so app remains usable.
                return SingleInstanceOutcome::Primary(SingleInstanceGuard {
                    inner: GuardInner {
                        mutex: SendHandle(0),
                        show_event: SendHandle(0),
                        stop_event: SendHandle(0),
                        listener: None,
                    },
                });
            }
        };

        let last_error = unsafe { GetLastError() };
        if last_error == ERROR_ALREADY_EXISTS {
            close_handle_safe(mutex);
            if signal_existing {
                if let Ok(ev) = unsafe {
                    OpenEventW(EVENT_MODIFY_STATE_FLAG, false, PCWSTR(event_wide.as_ptr()))
                } {
                    unsafe {
                        let _ = SetEvent(ev);
                    }
                    close_handle_safe(ev);
                }
            }
            return SingleInstanceOutcome::SecondarySignaled;
        }

        let show_event =
            match unsafe { CreateEventW(None, false, false, PCWSTR(event_wide.as_ptr())) } {
                Ok(h) => SendHandle::from_handle(h),
                Err(_) => SendHandle(0),
            };
        let stop_event = match unsafe { CreateEventW(None, true, false, PCWSTR::null()) } {
            Ok(h) => SendHandle::from_handle(h),
            Err(_) => SendHandle(0),
        };

        SingleInstanceOutcome::Primary(SingleInstanceGuard {
            inner: GuardInner {
                mutex: SendHandle::from_handle(mutex),
                show_event,
                stop_event,
                listener: None,
            },
        })
    }
}

#[cfg(all(test, windows))]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, Condvar, Mutex};
    use std::time::Duration;

    use uuid::Uuid;

    use super::{acquire_single_instance, SingleInstanceOutcome};

    fn unique_names() -> (String, String) {
        let id = Uuid::new_v4().simple().to_string();
        (
            format!(r"Local\LanBeamTestMutex_{id}"),
            format!(r"Local\LanBeamTestEvent_{id}"),
        )
    }

    #[test]
    fn first_acquire_is_primary_and_second_signals_focus() {
        let (mutex_name, event_name) = unique_names();
        let mut guard = match acquire_single_instance(&mutex_name, &event_name, true) {
            SingleInstanceOutcome::Primary(g) => g,
            SingleInstanceOutcome::SecondarySignaled => panic!("expected primary"),
        };

        let signaled = Arc::new((Mutex::new(0usize), Condvar::new()));
        let signaled_clone = Arc::clone(&signaled);
        guard.spawn_focus_listener(move || {
            let (lock, cv) = &*signaled_clone;
            if let Ok(mut count) = lock.lock() {
                *count += 1;
                cv.notify_all();
            }
        });

        let second = acquire_single_instance(&mutex_name, &event_name, true);
        assert!(matches!(second, SingleInstanceOutcome::SecondarySignaled));

        let (lock, cv) = &*signaled;
        let result = cv
            .wait_timeout_while(
                lock.lock().expect("lock"),
                Duration::from_secs(2),
                |count| *count == 0,
            )
            .expect("wait");
        assert_eq!(*result.0, 1);

        drop(guard);
    }

    #[test]
    fn second_acquire_without_signal_does_not_invoke_callback() {
        let (mutex_name, event_name) = unique_names();
        let mut guard = match acquire_single_instance(&mutex_name, &event_name, false) {
            SingleInstanceOutcome::Primary(g) => g,
            SingleInstanceOutcome::SecondarySignaled => panic!("expected primary"),
        };

        let hits = Arc::new(AtomicUsize::new(0));
        let hits_clone = Arc::clone(&hits);
        guard.spawn_focus_listener(move || {
            hits_clone.fetch_add(1, Ordering::SeqCst);
        });

        let second = acquire_single_instance(&mutex_name, &event_name, false);
        assert!(matches!(second, SingleInstanceOutcome::SecondarySignaled));
        std::thread::sleep(Duration::from_millis(120));
        assert_eq!(hits.load(Ordering::SeqCst), 0);

        drop(guard);
    }

    #[test]
    fn dropping_primary_releases_mutex_for_next_instance() {
        let (mutex_name, event_name) = unique_names();
        let guard = match acquire_single_instance(&mutex_name, &event_name, true) {
            SingleInstanceOutcome::Primary(g) => g,
            SingleInstanceOutcome::SecondarySignaled => panic!("expected primary"),
        };
        drop(guard);

        let next = acquire_single_instance(&mutex_name, &event_name, true);
        assert!(matches!(next, SingleInstanceOutcome::Primary(_)));
    }
}
