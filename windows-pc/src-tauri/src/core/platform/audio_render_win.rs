use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex as StdMutex};

/// Computes a normalized `[0.0, 1.0]` RMS VU meter level from signed 16-bit
/// little-endian mono PCM bytes. Returns `0.0` for empty or malformed input.
pub fn compute_pcm16_rms_level(pcm_le: &[u8]) -> f32 {
    if pcm_le.len() < 2 || pcm_le.len() % 2 != 0 {
        return 0.0;
    }
    let sample_count = pcm_le.len() / 2;
    let mut sum_sq: f64 = 0.0;
    for chunk in pcm_le.as_chunks::<2>().0 {
        let sample = i16::from_le_bytes([chunk[0], chunk[1]]) as f64;
        let norm = sample / (i16::MAX as f64);
        sum_sq += norm * norm;
    }
    let rms = (sum_sq / (sample_count as f64)).sqrt();
    (rms as f32).clamp(0.0, 1.0)
}

/// Platform abstraction for rendering incoming LAN Mic mono 16-bit PCM audio.
pub trait LanMicAudioSink: Send + Sync {
    /// Accepts a PCM16LE mono chunk and returns its normalized RMS level `[0.0, 1.0]`.
    fn push_pcm16_mono(&self, sample_rate: u32, pcm_le: &[u8]) -> f32;
    /// Controls whether incoming audio is played through the default Windows output device.
    fn set_monitor_enabled(&self, enabled: bool);
    fn is_monitor_enabled(&self) -> bool;
    /// Stops any active audio output thread and releases audio hardware handles.
    fn stop(&self);
}

/// Deterministic no-op sink for unit and integration tests (still computes real RMS).
#[derive(Debug, Default)]
pub struct NoopLanMicAudioSink {
    monitor_enabled: AtomicBool,
    total_bytes: AtomicU64,
    last_sample_rate: AtomicU32,
}

impl NoopLanMicAudioSink {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn total_bytes(&self) -> u64 {
        self.total_bytes.load(Ordering::Relaxed)
    }

    pub fn last_sample_rate(&self) -> u32 {
        self.last_sample_rate.load(Ordering::Relaxed)
    }
}

impl LanMicAudioSink for NoopLanMicAudioSink {
    fn push_pcm16_mono(&self, sample_rate: u32, pcm_le: &[u8]) -> f32 {
        self.total_bytes
            .fetch_add(pcm_le.len() as u64, Ordering::Relaxed);
        self.last_sample_rate.store(sample_rate, Ordering::Relaxed);
        compute_pcm16_rms_level(pcm_le)
    }

    fn set_monitor_enabled(&self, enabled: bool) {
        self.monitor_enabled.store(enabled, Ordering::Relaxed);
    }

    fn is_monitor_enabled(&self) -> bool {
        self.monitor_enabled.load(Ordering::Relaxed)
    }

    fn stop(&self) {
        // Nothing to tear down for the test sink.
    }
}

type MicChunkSender = std::sync::mpsc::SyncSender<(u32, Vec<u8>)>;

/// Production Windows WASAPI shared-mode PCM render sink.
///
/// Defaults `monitor_enabled` to `false` to prevent acoustic speaker feedback
/// howl when testing a phone microphone next to laptop speakers.
pub struct WindowsWasapiMicSink {
    monitor_enabled: Arc<AtomicBool>,
    worker_tx: StdMutex<Option<MicChunkSender>>,
}

impl Default for WindowsWasapiMicSink {
    fn default() -> Self {
        Self::new()
    }
}

impl WindowsWasapiMicSink {
    pub fn new() -> Self {
        Self {
            monitor_enabled: Arc::new(AtomicBool::new(false)),
            worker_tx: StdMutex::new(None),
        }
    }

    fn ensure_worker(&self) -> Option<std::sync::mpsc::SyncSender<(u32, Vec<u8>)>> {
        let mut guard = self.worker_tx.lock().ok()?;
        if let Some(tx) = guard.as_ref() {
            return Some(tx.clone());
        }
        let (tx, rx) = std::sync::mpsc::sync_channel::<(u32, Vec<u8>)>(16);
        let enabled = Arc::clone(&self.monitor_enabled);
        let spawned = std::thread::Builder::new()
            .name("lanbeam-wasapi-mic".to_string())
            .spawn(move || {
                #[cfg(windows)]
                win32_wasapi::run_render_loop(rx, enabled);
                #[cfg(not(windows))]
                {
                    let _ = (rx, enabled);
                }
            });
        if spawned.is_ok() {
            *guard = Some(tx.clone());
            Some(tx)
        } else {
            None
        }
    }
}

impl LanMicAudioSink for WindowsWasapiMicSink {
    fn push_pcm16_mono(&self, sample_rate: u32, pcm_le: &[u8]) -> f32 {
        let level = compute_pcm16_rms_level(pcm_le);
        if !self.monitor_enabled.load(Ordering::Relaxed) || pcm_le.len() < 2 {
            return level;
        }
        if let Some(tx) = self.ensure_worker() {
            let _ = tx.try_send((sample_rate, pcm_le.to_vec()));
        }
        level
    }

    fn set_monitor_enabled(&self, enabled: bool) {
        self.monitor_enabled.store(enabled, Ordering::Relaxed);
        if !enabled {
            self.stop();
        }
    }

    fn is_monitor_enabled(&self) -> bool {
        self.monitor_enabled.load(Ordering::Relaxed)
    }

    fn stop(&self) {
        if let Ok(mut guard) = self.worker_tx.lock() {
            guard.take();
        }
    }
}

#[cfg(windows)]
mod win32_wasapi {
    use std::mem::size_of;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::mpsc::Receiver;
    use std::sync::Arc;
    use std::time::Duration;

    use windows::Win32::Foundation::{S_FALSE, S_OK};
    use windows::Win32::Media::Audio::{
        eMultimedia, eRender, IAudioClient, IAudioRenderClient, IMMDeviceEnumerator,
        MMDeviceEnumerator, AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM,
        AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY, WAVEFORMATEX, WAVE_FORMAT_PCM,
    };
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_MULTITHREADED,
    };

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

    struct ActiveClient {
        client: IAudioClient,
        render: IAudioRenderClient,
        buffer_frames: u32,
        sample_rate: u32,
    }

    impl Drop for ActiveClient {
        fn drop(&mut self) {
            unsafe {
                let _ = self.client.Stop();
            }
        }
    }

    fn open_client(sample_rate: u32) -> Option<ActiveClient> {
        unsafe {
            let enumerator: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()?;
            let device = enumerator
                .GetDefaultAudioEndpoint(eRender, eMultimedia)
                .ok()?;
            let client: IAudioClient = device.Activate(CLSCTX_ALL, None).ok()?;
            let fmt = WAVEFORMATEX {
                wFormatTag: WAVE_FORMAT_PCM as u16,
                nChannels: 1,
                nSamplesPerSec: sample_rate,
                nAvgBytesPerSec: sample_rate.saturating_mul(2),
                nBlockAlign: 2,
                wBitsPerSample: 16,
                cbSize: 0,
            };
            let flags =
                AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
            client
                .Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 1_000_000, 0, &fmt, None)
                .ok()?;
            let buffer_frames = client.GetBufferSize().ok()?;
            let render: IAudioRenderClient = client.GetService().ok()?;
            client.Start().ok()?;
            let _ = size_of::<WAVEFORMATEX>();
            Some(ActiveClient {
                client,
                render,
                buffer_frames,
                sample_rate,
            })
        }
    }

    pub fn run_render_loop(rx: Receiver<(u32, Vec<u8>)>, enabled: Arc<AtomicBool>) {
        unsafe {
            let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
            let should_uninit = hr == S_OK || hr == S_FALSE;
            let _com = ComGuard { should_uninit };
            if !should_uninit && hr.0 != 0x8001_0106u32 as i32 {
                return;
            }

            let mut active: Option<ActiveClient> = None;
            while let Ok((sample_rate, pcm_le)) = rx.recv() {
                if !enabled.load(Ordering::Relaxed) {
                    active = None;
                    continue;
                }
                if active.as_ref().is_none_or(|a| a.sample_rate != sample_rate) {
                    active = open_client(sample_rate);
                }
                let Some(ref ac) = active else {
                    std::thread::sleep(Duration::from_millis(50));
                    continue;
                };
                let frames_in = (pcm_le.len() / 2) as u32;
                if frames_in == 0 {
                    continue;
                }
                let Ok(padding) = ac.client.GetCurrentPadding() else {
                    active = None;
                    continue;
                };
                let available = ac.buffer_frames.saturating_sub(padding);
                let to_write = frames_in.min(available);
                if to_write == 0 {
                    continue;
                }
                let Ok(dst) = ac.render.GetBuffer(to_write) else {
                    active = None;
                    continue;
                };
                let bytes_to_copy = (to_write as usize) * 2;
                std::ptr::copy_nonoverlapping(pcm_le.as_ptr(), dst, bytes_to_copy);
                let _ = ac.render.ReleaseBuffer(to_write, 0);
            }
        }
    }
}
