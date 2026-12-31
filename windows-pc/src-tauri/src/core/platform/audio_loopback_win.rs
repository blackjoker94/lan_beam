use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use crate::core::error::AppResult;
use crate::core::protocol::constants::{AUDIO_LISTEN_CHANNELS, AUDIO_LISTEN_SAMPLE_RATE_HZ};

/// Target chunk size: 20 ms of 48 kHz stereo signed 16-bit LE PCM (`960 * 4 = 3840` bytes).
pub const LOOPBACK_CHUNK_FRAMES: usize = 960;
pub const LOOPBACK_CHUNK_BYTES: usize = LOOPBACK_CHUNK_FRAMES * 4;

/// A single captured stereo PCM16LE audio chunk from Windows WASAPI Loopback.
#[derive(Clone)]
pub struct LoopbackAudioChunk {
    pub sample_rate: u32,
    pub channels: u16,
    pub is_silent: bool,
    pub pcm_le: Vec<u8>,
}

/// Computes normalized `[0.0, 1.0]` RMS VU level from interleaved stereo PCM16LE bytes.
pub fn compute_stereo_pcm16_rms(pcm_le: &[u8]) -> f32 {
    if pcm_le.len() < 4 || pcm_le.len() % 4 != 0 {
        return 0.0;
    }
    let samples = pcm_le.len() / 2;
    let mut sum_sq: f64 = 0.0;
    for chunk in pcm_le.as_chunks::<2>().0 {
        let s = i16::from_le_bytes([chunk[0], chunk[1]]) as f64 / (i16::MAX as f64);
        sum_sq += s * s;
    }
    let rms = (sum_sq / samples as f64).sqrt();
    (rms as f32).clamp(0.0, 1.0)
}

/// Converts arbitrary WASAPI shared-mode mix audio into interleaved stereo 16-bit LE PCM,
/// with linear interpolation resampling when `src_rate != target_rate`.
pub fn convert_mix_to_stereo_pcm16(
    raw: &[u8],
    src_rate: u32,
    src_channels: u16,
    bits_per_sample: u16,
    is_float: bool,
    target_rate: u32,
) -> Vec<u8> {
    if raw.is_empty() || src_rate == 0 || target_rate == 0 || src_channels == 0 {
        return Vec::new();
    }
    let bytes_per_sample = (bits_per_sample / 8) as usize;
    if bytes_per_sample == 0 {
        return Vec::new();
    }
    let frame_stride = bytes_per_sample.saturating_mul(src_channels as usize);
    if frame_stride == 0 || raw.len() < frame_stride {
        return Vec::new();
    }
    let src_frames = raw.len() / frame_stride;

    let read_sample = |frame_idx: usize, ch_idx: usize| -> f32 {
        let offset = frame_idx * frame_stride + ch_idx * bytes_per_sample;
        let slice = &raw[offset..offset + bytes_per_sample];
        if is_float && bytes_per_sample == 4 {
            let v = f32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]);
            if v.is_finite() {
                v.clamp(-1.0, 1.0)
            } else {
                0.0
            }
        } else if !is_float && bytes_per_sample == 2 {
            i16::from_le_bytes([slice[0], slice[1]]) as f32 / 32768.0
        } else if !is_float && bytes_per_sample == 3 {
            let mut b = [slice[0], slice[1], slice[2], 0u8];
            if (b[2] & 0x80) != 0 {
                b[3] = 0xFF;
            }
            (i32::from_le_bytes(b) as f32 / 8_388_608.0).clamp(-1.0, 1.0)
        } else if !is_float && bytes_per_sample == 4 {
            (i32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]) as f32 / 2_147_483_648.0)
                .clamp(-1.0, 1.0)
        } else {
            0.0
        }
    };

    let ch_r = if src_channels >= 2 { 1 } else { 0 };
    let mut src_stereo: Vec<(f32, f32)> = Vec::with_capacity(src_frames);
    for i in 0..src_frames {
        src_stereo.push((read_sample(i, 0), read_sample(i, ch_r)));
    }

    let float_to_i16 = |s: f32| -> i16 {
        let clamped = s.clamp(-1.0, 1.0);
        (clamped * 32767.0).round() as i16
    };

    if src_rate == target_rate {
        let mut out = Vec::with_capacity(src_frames * 4);
        for (l, r) in src_stereo {
            out.extend_from_slice(&float_to_i16(l).to_le_bytes());
            out.extend_from_slice(&float_to_i16(r).to_le_bytes());
        }
        return out;
    }

    let dst_frames = ((src_frames as u64).saturating_mul(target_rate as u64) / (src_rate as u64))
        .max(1) as usize;
    let ratio = (src_rate as f64) / (target_rate as f64);
    let mut out = Vec::with_capacity(dst_frames * 4);
    for i in 0..dst_frames {
        let pos = (i as f64) * ratio;
        let idx0 = (pos.floor() as usize).min(src_stereo.len() - 1);
        let idx1 = (idx0 + 1).min(src_stereo.len() - 1);
        let frac = (pos - idx0 as f64) as f32;
        let (l0, r0) = src_stereo[idx0];
        let (l1, r1) = src_stereo[idx1];
        let l = l0 + (l1 - l0) * frac;
        let r = r0 + (r1 - r0) * frac;
        out.extend_from_slice(&float_to_i16(l).to_le_bytes());
        out.extend_from_slice(&float_to_i16(r).to_le_bytes());
    }
    out
}

/// Platform abstraction for capturing PC system playback audio (`WASAPI Loopback`).
pub trait PcAudioLoopbackService: Send + Sync {
    fn start_stream(
        &self,
        on_chunk: Arc<dyn Fn(LoopbackAudioChunk) + Send + Sync>,
        stop_flag: Arc<AtomicBool>,
    ) -> AppResult<()>;
}

/// Deterministic synthetic loopback service emitting a gentle stereo 440 Hz tone
/// every 20 ms for automated tests without requiring live Windows audio hardware.
#[derive(Debug, Default)]
pub struct SyntheticAudioLoopbackService;

impl SyntheticAudioLoopbackService {
    pub fn new() -> Self {
        Self
    }
}

impl PcAudioLoopbackService for SyntheticAudioLoopbackService {
    fn start_stream(
        &self,
        on_chunk: Arc<dyn Fn(LoopbackAudioChunk) + Send + Sync>,
        stop_flag: Arc<AtomicBool>,
    ) -> AppResult<()> {
        let spawned = std::thread::Builder::new()
            .name("lanbeam-synth-loopback".to_string())
            .spawn(move || {
                let mut phase: f64 = 0.0;
                let step =
                    2.0 * std::f64::consts::PI * 440.0 / (AUDIO_LISTEN_SAMPLE_RATE_HZ as f64);
                while !stop_flag.load(Ordering::Relaxed) {
                    let mut pcm = Vec::with_capacity(LOOPBACK_CHUNK_BYTES);
                    for _ in 0..LOOPBACK_CHUNK_FRAMES {
                        let sample = (phase.sin() * 0.25 * 32767.0).round() as i16;
                        let bytes = sample.to_le_bytes();
                        pcm.extend_from_slice(&bytes); // L
                        pcm.extend_from_slice(&bytes); // R
                        phase += step;
                        if phase > 2.0 * std::f64::consts::PI {
                            phase -= 2.0 * std::f64::consts::PI;
                        }
                    }
                    on_chunk(LoopbackAudioChunk {
                        sample_rate: AUDIO_LISTEN_SAMPLE_RATE_HZ,
                        channels: AUDIO_LISTEN_CHANNELS,
                        is_silent: false,
                        pcm_le: pcm,
                    });
                    std::thread::sleep(Duration::from_millis(20));
                }
            });
        spawned.map_err(|e| {
            crate::core::error::AppError::Platform(format!(
                "Failed to spawn synthetic audio loopback thread: {e}"
            ))
        })?;
        Ok(())
    }
}

/// Production Windows WASAPI shared-mode Loopback capture service.
///
/// NOTE: Never passes `AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM` alongside
/// `AUDCLNT_STREAMFLAGS_LOOPBACK` because many drivers reject the combination.
/// Instead captures the device's native mix format and converts to 48 kHz stereo
/// PCM16LE via `convert_mix_to_stereo_pcm16`.
#[derive(Debug, Default)]
pub struct WindowsWasapiLoopbackService;

impl WindowsWasapiLoopbackService {
    pub fn new() -> Self {
        Self
    }
}

impl PcAudioLoopbackService for WindowsWasapiLoopbackService {
    fn start_stream(
        &self,
        on_chunk: Arc<dyn Fn(LoopbackAudioChunk) + Send + Sync>,
        stop_flag: Arc<AtomicBool>,
    ) -> AppResult<()> {
        let spawned = std::thread::Builder::new()
            .name("lanbeam-wasapi-loopback".to_string())
            .spawn(move || {
                #[cfg(windows)]
                win32_loopback::run_loopback_capture(on_chunk, stop_flag);
                #[cfg(not(windows))]
                {
                    let _ = (on_chunk, stop_flag);
                }
            });
        spawned.map_err(|e| {
            crate::core::error::AppError::Platform(format!(
                "Failed to spawn WASAPI loopback thread: {e}"
            ))
        })?;
        Ok(())
    }
}

#[cfg(windows)]
mod win32_loopback {
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use std::time::Duration;

    use windows::core::GUID;
    use windows::Win32::Foundation::{S_FALSE, S_OK};
    use windows::Win32::Media::Audio::{
        eMultimedia, eRender, IAudioCaptureClient, IAudioClient, IMMDeviceEnumerator,
        MMDeviceEnumerator, AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED,
        AUDCLNT_STREAMFLAGS_LOOPBACK, WAVEFORMATEX, WAVEFORMATEXTENSIBLE, WAVE_FORMAT_PCM,
    };
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_ALL,
        COINIT_MULTITHREADED,
    };

    use super::{convert_mix_to_stereo_pcm16, LoopbackAudioChunk, LOOPBACK_CHUNK_BYTES};
    use crate::core::protocol::constants::{AUDIO_LISTEN_CHANNELS, AUDIO_LISTEN_SAMPLE_RATE_HZ};

    const WAVE_FORMAT_IEEE_FLOAT_TAG: u16 = 3;
    const WAVE_FORMAT_EXTENSIBLE_TAG: u16 = 0xFFFE;
    const KSDATAFORMAT_SUBTYPE_IEEE_FLOAT: GUID =
        GUID::from_u128(0x00000003_0000_0010_8000_00aa00389b71);
    const KSDATAFORMAT_SUBTYPE_PCM: GUID = GUID::from_u128(0x00000001_0000_0010_8000_00aa00389b71);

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

    struct MixFormatGuard(*mut WAVEFORMATEX);
    impl Drop for MixFormatGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CoTaskMemFree(Some(self.0.cast())) };
            }
        }
    }

    struct ActiveCapture {
        client: IAudioClient,
    }
    impl Drop for ActiveCapture {
        fn drop(&mut self) {
            unsafe {
                let _ = self.client.Stop();
            }
        }
    }

    unsafe fn inspect_format(fmt: *const WAVEFORMATEX) -> Option<(u32, u16, u16, bool)> {
        let base = fmt.as_ref()?;
        let rate = base.nSamplesPerSec;
        let channels = base.nChannels;
        let bits = base.wBitsPerSample;
        let tag = base.wFormatTag;

        let is_float = if tag == WAVE_FORMAT_IEEE_FLOAT_TAG {
            true
        } else if tag == WAVE_FORMAT_PCM as u16 {
            false
        } else if tag == WAVE_FORMAT_EXTENSIBLE_TAG && base.cbSize >= 22 {
            let ext = fmt.cast::<WAVEFORMATEXTENSIBLE>().read_unaligned();
            let sub = ext.SubFormat;
            if sub == KSDATAFORMAT_SUBTYPE_IEEE_FLOAT {
                true
            } else if sub == KSDATAFORMAT_SUBTYPE_PCM {
                false
            } else {
                return None;
            }
        } else {
            return None;
        };

        Some((rate, channels, bits, is_float))
    }

    pub fn run_loopback_capture(
        on_chunk: Arc<dyn Fn(LoopbackAudioChunk) + Send + Sync>,
        stop_flag: Arc<AtomicBool>,
    ) {
        unsafe {
            let hr = CoInitializeEx(None, COINIT_MULTITHREADED);
            let should_uninit = hr == S_OK || hr == S_FALSE;
            let _com = ComGuard { should_uninit };
            if !should_uninit && hr.0 != 0x8001_0106u32 as i32 {
                return;
            }

            let Ok(enumerator): Result<IMMDeviceEnumerator, _> =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
            else {
                return;
            };

            let mut consecutive_failures: u32 = 0;
            while !stop_flag.load(Ordering::Relaxed) {
                let Ok(device) = enumerator.GetDefaultAudioEndpoint(eRender, eMultimedia) else {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                };
                let Ok(client): Result<IAudioClient, _> = device.Activate(CLSCTX_ALL, None) else {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                };
                let Ok(raw_fmt) = client.GetMixFormat() else {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                };
                let _fmt_guard = MixFormatGuard(raw_fmt);
                let Some((src_rate, src_channels, bits_per_sample, is_float)) =
                    inspect_format(raw_fmt)
                else {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                };
                let frame_bytes = (src_channels as usize) * (bits_per_sample as usize / 8);
                if frame_bytes == 0 {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                }

                if client
                    .Initialize(
                        AUDCLNT_SHAREMODE_SHARED,
                        AUDCLNT_STREAMFLAGS_LOOPBACK,
                        400_000,
                        0,
                        raw_fmt,
                        None,
                    )
                    .is_err()
                {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                }
                let Ok(capture): Result<IAudioCaptureClient, _> = client.GetService() else {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                };
                if client.Start().is_err() {
                    consecutive_failures += 1;
                    if consecutive_failures >= 5 {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(150));
                    continue;
                }
                consecutive_failures = 0;
                let _active = ActiveCapture { client };

                let mut pending: Vec<u8> = Vec::with_capacity(LOOPBACK_CHUNK_BYTES * 2);
                let mut device_invalidated = false;
                while !stop_flag.load(Ordering::Relaxed) && !device_invalidated {
                    let Ok(mut packet_len) = capture.GetNextPacketSize() else {
                        device_invalidated = true;
                        break;
                    };
                    if packet_len == 0 {
                        std::thread::sleep(Duration::from_millis(10));
                        continue;
                    }
                    while packet_len > 0 && !stop_flag.load(Ordering::Relaxed) {
                        let mut data_ptr: *mut u8 = std::ptr::null_mut();
                        let mut num_frames: u32 = 0;
                        let mut flags: u32 = 0;
                        if capture
                            .GetBuffer(&mut data_ptr, &mut num_frames, &mut flags, None, None)
                            .is_err()
                        {
                            device_invalidated = true;
                            break;
                        }
                        let byte_len = (num_frames as usize).saturating_mul(frame_bytes);
                        let is_silent = (flags & AUDCLNT_BUFFERFLAGS_SILENT.0 as u32) != 0;
                        if num_frames > 0 {
                            if is_silent || data_ptr.is_null() {
                                let target_frames = ((num_frames as u64)
                                    .saturating_mul(AUDIO_LISTEN_SAMPLE_RATE_HZ as u64)
                                    / (src_rate.max(1) as u64))
                                    .max(1)
                                    as usize;
                                pending.resize(pending.len() + target_frames * 4, 0);
                            } else {
                                let slice = std::slice::from_raw_parts(data_ptr, byte_len);
                                let converted = convert_mix_to_stereo_pcm16(
                                    slice,
                                    src_rate,
                                    src_channels,
                                    bits_per_sample,
                                    is_float,
                                    AUDIO_LISTEN_SAMPLE_RATE_HZ,
                                );
                                pending.extend_from_slice(&converted);
                            }
                        }
                        let _ = capture.ReleaseBuffer(num_frames);

                        while pending.len() >= LOOPBACK_CHUNK_BYTES {
                            let chunk: Vec<u8> = pending.drain(..LOOPBACK_CHUNK_BYTES).collect();
                            let silent_chunk = chunk.iter().all(|&b| b == 0);
                            on_chunk(LoopbackAudioChunk {
                                sample_rate: AUDIO_LISTEN_SAMPLE_RATE_HZ,
                                channels: AUDIO_LISTEN_CHANNELS,
                                is_silent: silent_chunk,
                                pcm_le: chunk,
                            });
                        }

                        let Ok(next) = capture.GetNextPacketSize() else {
                            device_invalidated = true;
                            break;
                        };
                        packet_len = next;
                    }
                }
                if device_invalidated && !stop_flag.load(Ordering::Relaxed) {
                    std::thread::sleep(Duration::from_millis(150));
                }
            }
        }
    }
}
