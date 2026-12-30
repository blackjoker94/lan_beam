use std::fmt;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};

use crate::core::error::{AppError, AppResult};
use crate::core::protocol::constants::{MAX_CAPTURE_MAX_WIDTH, MIN_CAPTURE_MAX_WIDTH};

/// Metadata describing a local display available for Screen Peek / Screenshot Grab.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DisplayInfo {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub is_primary: bool,
}

/// Captured PNG frame returned from `ScreenCaptureService`.
/// Custom `Debug` omits raw image bytes.
#[derive(Clone, PartialEq, Eq)]
pub struct CapturedFrame {
    pub width: u32,
    pub height: u32,
    pub mime_type: String,
    pub bytes: Vec<u8>,
    pub captured_at_ms: i64,
}

impl fmt::Debug for CapturedFrame {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CapturedFrame")
            .field("width", &self.width)
            .field("height", &self.height)
            .field("mime_type", &self.mime_type)
            .field("byte_len", &self.bytes.len())
            .field("captured_at_ms", &self.captured_at_ms)
            .finish()
    }
}

/// Downscales a top-down 32-bit BGRA buffer to RGB24 while preserving aspect ratio.
/// Never upscales; clamps `max_width` to protocol bounds (`320..=3840`).
pub fn downscale_bgra_to_rgb(
    bgra: &[u8],
    src_w: u32,
    src_h: u32,
    max_width: u32,
) -> (u32, u32, Vec<u8>) {
    if src_w == 0 || src_h == 0 || bgra.len() < (src_w as usize).saturating_mul(src_h as usize) * 4
    {
        return (0, 0, Vec::new());
    }
    let clamped_max = max_width.clamp(MIN_CAPTURE_MAX_WIDTH, MAX_CAPTURE_MAX_WIDTH);
    let (dst_w, dst_h) = if src_w <= clamped_max {
        (src_w, src_h)
    } else {
        let ratio = (clamped_max as f64) / (src_w as f64);
        let h = ((src_h as f64) * ratio).round().max(1.0) as u32;
        (clamped_max, h)
    };

    let mut rgb = Vec::with_capacity((dst_w as usize) * (dst_h as usize) * 3);
    for dy in 0..dst_h {
        let sy = ((dy as u64) * (src_h as u64) / (dst_h as u64)) as usize;
        let row_offset = sy * (src_w as usize) * 4;
        for dx in 0..dst_w {
            let sx = ((dx as u64) * (src_w as u64) / (dst_w as u64)) as usize;
            let idx = row_offset + sx * 4;
            let b = bgra[idx];
            let g = bgra[idx + 1];
            let r = bgra[idx + 2];
            rgb.push(r);
            rgb.push(g);
            rgb.push(b);
        }
    }
    (dst_w, dst_h, rgb)
}

/// Encodes an RGB24 buffer into a fast PNG byte vector.
pub fn encode_rgb_png(rgb: &[u8], width: u32, height: u32) -> AppResult<Vec<u8>> {
    if width == 0 || height == 0 {
        return Err(AppError::Validation(
            "Image dimensions must be non-zero.".into(),
        ));
    }
    let expected = (width as usize)
        .checked_mul(height as usize)
        .and_then(|px| px.checked_mul(3))
        .ok_or_else(|| AppError::Validation("Image buffer size overflow.".into()))?;
    if rgb.len() != expected {
        return Err(AppError::Validation(format!(
            "RGB buffer size mismatch: got {}, expected {expected}.",
            rgb.len()
        )));
    }

    let mut out = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut out, width, height);
        encoder.set_color(png::ColorType::Rgb);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        encoder.set_filter(png::Filter::Sub);
        let mut writer = encoder
            .write_header()
            .map_err(|e| AppError::Platform(format!("PNG header encode failed: {e}")))?;
        writer
            .write_image_data(rgb)
            .map_err(|e| AppError::Platform(format!("PNG data encode failed: {e}")))?;
    }
    Ok(out)
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .ok()
        .map(|d| i64::try_from(d.as_millis()).unwrap_or(0))
        .unwrap_or(0)
}

/// Platform abstraction for multi-monitor enumeration & PNG frame capture.
pub trait ScreenCaptureService: Send + Sync {
    fn list_displays(&self) -> Vec<DisplayInfo>;
    fn capture_png(&self, display_id: Option<&str>, max_width: u32) -> AppResult<CapturedFrame>;
}

/// Production Windows GDI screen capture service (`EnumDisplayMonitors` + `BitBlt`).
#[derive(Debug, Default)]
pub struct WindowsScreenCaptureService;

impl WindowsScreenCaptureService {
    pub fn new() -> Self {
        Self
    }
}

impl ScreenCaptureService for WindowsScreenCaptureService {
    fn list_displays(&self) -> Vec<DisplayInfo> {
        #[cfg(windows)]
        {
            win32_capture::list_displays()
        }
        #[cfg(not(windows))]
        {
            Vec::new()
        }
    }

    fn capture_png(&self, display_id: Option<&str>, max_width: u32) -> AppResult<CapturedFrame> {
        #[cfg(windows)]
        {
            win32_capture::capture_png(display_id, max_width)
        }
        #[cfg(not(windows))]
        {
            let _ = (display_id, max_width);
            Err(AppError::Platform(
                "Screen capture is only supported on Windows.".to_string(),
            ))
        }
    }
}

/// Deterministic synthetic screen capture service for tests (no real monitor needed).
#[derive(Debug, Default)]
pub struct SyntheticScreenCaptureService;

impl SyntheticScreenCaptureService {
    pub fn new() -> Self {
        Self
    }
}

impl ScreenCaptureService for SyntheticScreenCaptureService {
    fn list_displays(&self) -> Vec<DisplayInfo> {
        vec![
            DisplayInfo {
                id: "display-0".to_string(),
                name: "Primary Display".to_string(),
                width: 1920,
                height: 1080,
                is_primary: true,
            },
            DisplayInfo {
                id: "display-1".to_string(),
                name: "Secondary Display".to_string(),
                width: 1280,
                height: 720,
                is_primary: false,
            },
        ]
    }

    fn capture_png(&self, display_id: Option<&str>, max_width: u32) -> AppResult<CapturedFrame> {
        let displays = self.list_displays();
        let selected = display_id
            .filter(|id| !id.trim().is_empty() && !id.eq_ignore_ascii_case("primary"))
            .and_then(|id| displays.iter().find(|d| d.id == id))
            .unwrap_or(&displays[0]);

        let clamped_max = max_width.clamp(MIN_CAPTURE_MAX_WIDTH, MAX_CAPTURE_MAX_WIDTH);
        let src_w = 320u32;
        let src_h = 180u32;
        let mut bgra = Vec::with_capacity((src_w * src_h * 4) as usize);
        let tint: u8 = if selected.is_primary { 0x99 } else { 0xD4 };
        for y in 0..src_h {
            for x in 0..src_w {
                bgra.push(((x * 255) / src_w) as u8); // B
                bgra.push(tint); // G
                bgra.push(((y * 255) / src_h) as u8); // R
                bgra.push(255); // A
            }
        }
        let (w, h, rgb) = downscale_bgra_to_rgb(&bgra, src_w, src_h, clamped_max);
        let bytes = encode_rgb_png(&rgb, w, h)?;
        Ok(CapturedFrame {
            width: w,
            height: h,
            mime_type: "image/png".to_string(),
            bytes,
            captured_at_ms: now_ms(),
        })
    }
}

#[cfg(windows)]
mod win32_capture {
    use std::ffi::c_void;
    use std::mem::size_of;

    use windows::core::BOOL;
    use windows::Win32::Foundation::{LPARAM, RECT};
    use windows::Win32::Graphics::Gdi::{
        BitBlt, CreateCompatibleBitmap, CreateCompatibleDC, DeleteDC, DeleteObject,
        EnumDisplayMonitors, GetDC, GetDIBits, GetMonitorInfoW, ReleaseDC, SelectObject,
        BITMAPINFO, BITMAPINFOHEADER, BI_RGB, CAPTUREBLT, DIB_RGB_COLORS, HBITMAP, HDC, HGDIOBJ,
        HMONITOR, MONITORINFO, MONITORINFOEXW, SRCCOPY,
    };

    use super::{downscale_bgra_to_rgb, encode_rgb_png, now_ms, CapturedFrame, DisplayInfo};
    use crate::core::error::{AppError, AppResult};

    const MONITORINFOF_PRIMARY: u32 = 1;

    struct MonitorEntry {
        info: DisplayInfo,
        rect: RECT,
    }

    struct ScreenDcGuard(HDC);
    impl Drop for ScreenDcGuard {
        fn drop(&mut self) {
            if !self.0.is_invalid() {
                unsafe {
                    let _ = ReleaseDC(None, self.0);
                }
            }
        }
    }

    struct MemDcGuard(HDC);
    impl Drop for MemDcGuard {
        fn drop(&mut self) {
            if !self.0.is_invalid() {
                unsafe {
                    let _ = DeleteDC(self.0);
                }
            }
        }
    }

    struct BitmapGuard(HBITMAP);
    impl Drop for BitmapGuard {
        fn drop(&mut self) {
            if !self.0.is_invalid() {
                unsafe {
                    let _ = DeleteObject(HGDIOBJ(self.0 .0));
                }
            }
        }
    }

    unsafe extern "system" fn enum_monitor_cb(
        hmonitor: HMONITOR,
        _hdc: HDC,
        _rect: *mut RECT,
        data: LPARAM,
    ) -> BOOL {
        let entries = &mut *(data.0 as *mut Vec<MonitorEntry>);
        let mut mi = MONITORINFOEXW::default();
        mi.monitorInfo.cbSize = size_of::<MONITORINFOEXW>() as u32;
        if GetMonitorInfoW(hmonitor, (&mut mi.monitorInfo) as *mut MONITORINFO).as_bool() {
            let r = mi.monitorInfo.rcMonitor;
            let width = r.right.saturating_sub(r.left).max(0) as u32;
            let height = r.bottom.saturating_sub(r.top).max(0) as u32;
            if width > 0 && height > 0 {
                let idx = entries.len();
                let is_primary = (mi.monitorInfo.dwFlags & MONITORINFOF_PRIMARY) != 0;
                let dev_name_end = mi
                    .szDevice
                    .iter()
                    .position(|&c| c == 0)
                    .unwrap_or(mi.szDevice.len());
                let raw_name = String::from_utf16_lossy(&mi.szDevice[..dev_name_end]);
                let friendly = if is_primary {
                    format!("Display {} (Primary)", idx + 1)
                } else if raw_name.trim().is_empty() {
                    format!("Display {}", idx + 1)
                } else {
                    format!("Display {} ({})", idx + 1, raw_name.trim())
                };
                entries.push(MonitorEntry {
                    info: DisplayInfo {
                        id: format!("display-{idx}"),
                        name: friendly,
                        width,
                        height,
                        is_primary,
                    },
                    rect: r,
                });
            }
        }
        BOOL(1)
    }

    fn enum_monitors() -> Vec<MonitorEntry> {
        let mut entries: Vec<MonitorEntry> = Vec::new();
        unsafe {
            let _ = EnumDisplayMonitors(
                None,
                None,
                Some(enum_monitor_cb),
                LPARAM(&mut entries as *mut Vec<MonitorEntry> as isize),
            );
        }
        entries
    }

    pub fn list_displays() -> Vec<DisplayInfo> {
        enum_monitors().into_iter().map(|e| e.info).collect()
    }

    pub fn capture_png(display_id: Option<&str>, max_width: u32) -> AppResult<CapturedFrame> {
        let monitors = enum_monitors();
        if monitors.is_empty() {
            return Err(AppError::Platform(
                "No active display monitors found.".into(),
            ));
        }

        let target = display_id
            .map(str::trim)
            .filter(|id| !id.is_empty() && !id.eq_ignore_ascii_case("primary"))
            .and_then(|id| monitors.iter().find(|m| m.info.id == id))
            .or_else(|| monitors.iter().find(|m| m.info.is_primary))
            .unwrap_or(&monitors[0]);

        let src_w = target.info.width;
        let src_h = target.info.height;
        let left = target.rect.left;
        let top = target.rect.top;

        unsafe {
            let screen_dc = ScreenDcGuard(GetDC(None));
            if screen_dc.0.is_invalid() {
                return Err(AppError::Platform("GetDC(NULL) failed.".into()));
            }
            let mem_dc = MemDcGuard(CreateCompatibleDC(Some(screen_dc.0)));
            if mem_dc.0.is_invalid() {
                return Err(AppError::Platform("CreateCompatibleDC failed.".into()));
            }
            let bitmap = BitmapGuard(CreateCompatibleBitmap(
                screen_dc.0,
                src_w as i32,
                src_h as i32,
            ));
            if bitmap.0.is_invalid() {
                return Err(AppError::Platform("CreateCompatibleBitmap failed.".into()));
            }

            let old_obj = SelectObject(mem_dc.0, HGDIOBJ(bitmap.0 .0));
            let blt_res = BitBlt(
                mem_dc.0,
                0,
                0,
                src_w as i32,
                src_h as i32,
                Some(screen_dc.0),
                left,
                top,
                SRCCOPY | CAPTUREBLT,
            );
            if let Err(err) = blt_res {
                let _ = SelectObject(mem_dc.0, old_obj);
                return Err(AppError::Platform(format!("BitBlt capture failed: {err}")));
            }

            let mut bmi = BITMAPINFO {
                bmiHeader: BITMAPINFOHEADER {
                    biSize: size_of::<BITMAPINFOHEADER>() as u32,
                    biWidth: src_w as i32,
                    biHeight: -(src_h as i32), // top-down DIB
                    biPlanes: 1,
                    biBitCount: 32,
                    biCompression: BI_RGB.0,
                    ..Default::default()
                },
                ..Default::default()
            };

            let byte_count = (src_w as usize)
                .checked_mul(src_h as usize)
                .and_then(|px| px.checked_mul(4))
                .ok_or_else(|| AppError::Platform("Capture buffer overflow.".into()))?;
            let mut bgra = vec![0u8; byte_count];

            let lines = GetDIBits(
                mem_dc.0,
                bitmap.0,
                0,
                src_h,
                Some(bgra.as_mut_ptr() as *mut c_void),
                &mut bmi,
                DIB_RGB_COLORS,
            );
            let _ = SelectObject(mem_dc.0, old_obj);
            if lines == 0 {
                return Err(AppError::Platform("GetDIBits failed.".into()));
            }

            let (out_w, out_h, rgb) = downscale_bgra_to_rgb(&bgra, src_w, src_h, max_width);
            let bytes = encode_rgb_png(&rgb, out_w, out_h)?;
            Ok(CapturedFrame {
                width: out_w,
                height: out_h,
                mime_type: "image/png".to_string(),
                bytes,
                captured_at_ms: now_ms(),
            })
        }
    }
}
