use std::collections::HashMap;
use std::fmt;
use std::io::Cursor;
use std::sync::{Arc, Mutex};

use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use base64::Engine;
use sha2::{Digest, Sha256};
use tauri::AppHandle;
use tauri_plugin_opener::OpenerExt;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::Clock;
use crate::core::protocol::constants::MAX_CLIPBOARD_IMAGE_BYTES;
use crate::core::security::url_validator::parse_valid_http_url;

pub const DEFAULT_LOOP_SUPPRESSION_MS: i64 = 15_000;
const MAX_CLIPBOARD_IMAGE_DIMENSION: u32 = 8192;
const PNG_SIGNATURE: &[u8; 8] = b"\x89PNG\r\n\x1a\n";

/// Lossless PNG image read from or written to the OS clipboard.
/// Redacts raw image bytes from `Debug` logs.
#[derive(Clone, PartialEq, Eq)]
pub struct ClipboardImageData {
    pub png_bytes: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

impl fmt::Debug for ClipboardImageData {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ClipboardImageData")
            .field("width", &self.width)
            .field("height", &self.height)
            .field("bytes", &self.png_bytes.len())
            .finish()
    }
}

/// Validates PNG signature, size cap, and dimensions without buffering decoded pixels.
pub fn validate_and_inspect_png(bytes: &[u8]) -> AppResult<(u32, u32)> {
    if bytes.len() < PNG_SIGNATURE.len() || &bytes[..8] != PNG_SIGNATURE {
        return Err(AppError::Validation(
            "Clipboard image must be a valid PNG.".to_string(),
        ));
    }
    if bytes.len() > MAX_CLIPBOARD_IMAGE_BYTES {
        return Err(AppError::Validation(
            "Clipboard image exceeds 10 MB limit.".to_string(),
        ));
    }
    let decoder = png::Decoder::new(Cursor::new(bytes));
    let reader = decoder
        .read_info()
        .map_err(|e| AppError::Validation(format!("Invalid PNG image header: {e}")))?;
    let info = reader.info();
    if info.width == 0
        || info.height == 0
        || info.width > MAX_CLIPBOARD_IMAGE_DIMENSION
        || info.height > MAX_CLIPBOARD_IMAGE_DIMENSION
    {
        return Err(AppError::Validation(
            "Clipboard image dimensions are out of bounds.".to_string(),
        ));
    }
    Ok((info.width, info.height))
}

/// Converts a Win32 `CF_DIB` (`BITMAPINFOHEADER` + pixels) buffer into lossless PNG bytes.
pub fn dib_to_png(dib_bytes: &[u8]) -> AppResult<ClipboardImageData> {
    if dib_bytes.len() < 40 {
        return Err(AppError::Validation("Malformed CF_DIB header.".to_string()));
    }
    let header_size =
        u32::from_le_bytes([dib_bytes[0], dib_bytes[1], dib_bytes[2], dib_bytes[3]]) as usize;
    if header_size < 40 || header_size > dib_bytes.len() {
        return Err(AppError::Validation(
            "Invalid CF_DIB header size.".to_string(),
        ));
    }
    let width_i = i32::from_le_bytes([dib_bytes[4], dib_bytes[5], dib_bytes[6], dib_bytes[7]]);
    let height_i = i32::from_le_bytes([dib_bytes[8], dib_bytes[9], dib_bytes[10], dib_bytes[11]]);
    let bit_count = u16::from_le_bytes([dib_bytes[14], dib_bytes[15]]);
    let compression =
        u32::from_le_bytes([dib_bytes[16], dib_bytes[17], dib_bytes[18], dib_bytes[19]]);

    if width_i <= 0 || height_i == 0 {
        return Err(AppError::Validation(
            "Invalid CF_DIB dimensions.".to_string(),
        ));
    }
    let width = width_i as u32;
    let height = height_i.unsigned_abs();
    let top_down = height_i < 0;
    if width > MAX_CLIPBOARD_IMAGE_DIMENSION || height > MAX_CLIPBOARD_IMAGE_DIMENSION {
        return Err(AppError::Validation(
            "CF_DIB image exceeds maximum allowed dimensions.".to_string(),
        ));
    }
    if bit_count != 24 && bit_count != 32 {
        return Err(AppError::Validation(format!(
            "Unsupported CF_DIB bit depth: {bit_count}"
        )));
    }
    if compression != 0 && compression != 3 {
        return Err(AppError::Validation(format!(
            "Unsupported CF_DIB compression: {compression}"
        )));
    }

    let extra_masks = if header_size == 40 && compression == 3 {
        12usize
    } else {
        0usize
    };
    let pixel_offset = header_size.saturating_add(extra_masks);
    if pixel_offset > dib_bytes.len() {
        return Err(AppError::Validation(
            "CF_DIB buffer shorter than header and masks.".to_string(),
        ));
    }
    let pixels = &dib_bytes[pixel_offset..];
    let bytes_per_pixel = (bit_count / 8) as usize;
    let row_bytes = (width as usize).saturating_mul(bytes_per_pixel);
    let stride = (row_bytes + 3) & !3;
    let needed = stride.saturating_mul(height as usize);
    if pixels.len() < needed {
        return Err(AppError::Validation(
            "Truncated CF_DIB pixel data.".to_string(),
        ));
    }

    let all_alpha_zero = bytes_per_pixel == 4
        && (0..(height as usize)).all(|y| {
            let row = &pixels[y * stride..y * stride + row_bytes];
            (0..(width as usize)).all(|x| row[x * 4 + 3] == 0)
        });

    let mut rgba = Vec::with_capacity((width as usize).saturating_mul(height as usize) * 4);
    for dst_y in 0..(height as usize) {
        let src_y = if top_down {
            dst_y
        } else {
            (height as usize - 1) - dst_y
        };
        let row = &pixels[src_y * stride..src_y * stride + row_bytes];
        for x in 0..(width as usize) {
            let idx = x * bytes_per_pixel;
            let b = row[idx];
            let g = row[idx + 1];
            let r = row[idx + 2];
            let a = if bytes_per_pixel == 4 {
                if all_alpha_zero {
                    255
                } else {
                    row[idx + 3]
                }
            } else {
                255
            };
            rgba.extend_from_slice(&[r, g, b, a]);
        }
    }

    let mut out = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut out, width, height);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        let mut writer = encoder
            .write_header()
            .map_err(|e| AppError::Platform(format!("PNG encode header failed: {e}")))?;
        writer
            .write_image_data(&rgba)
            .map_err(|e| AppError::Platform(format!("PNG encode failed: {e}")))?;
    }
    Ok(ClipboardImageData {
        png_bytes: out,
        width,
        height,
    })
}

/// Converts lossless PNG bytes into a bottom-up 32-bit BGRA Win32 `CF_DIB` buffer.
pub fn png_to_dib(png_bytes: &[u8]) -> AppResult<Vec<u8>> {
    let (width, height) = validate_and_inspect_png(png_bytes)?;
    let mut decoder = png::Decoder::new(Cursor::new(png_bytes));
    decoder.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
    let mut reader = decoder
        .read_info()
        .map_err(|e| AppError::Validation(format!("PNG decode failed: {e}")))?;
    let mut buf =
        vec![
            0u8;
            reader
                .output_buffer_size()
                .ok_or_else(|| AppError::Validation("PNG output buffer overflow.".to_string()))?
        ];
    let info = reader
        .next_frame(&mut buf)
        .map_err(|e| AppError::Validation(format!("PNG frame decode failed: {e}")))?;
    let pixels = &buf[..info.buffer_size()];
    let w = width as usize;
    let h = height as usize;
    let pixel_bytes = w.saturating_mul(h).saturating_mul(4);
    let mut dib = Vec::with_capacity(40 + pixel_bytes);

    dib.extend_from_slice(&40u32.to_le_bytes()); // biSize
    dib.extend_from_slice(&(width as i32).to_le_bytes()); // biWidth
    dib.extend_from_slice(&(height as i32).to_le_bytes()); // biHeight (positive = bottom-up)
    dib.extend_from_slice(&1u16.to_le_bytes()); // biPlanes
    dib.extend_from_slice(&32u16.to_le_bytes()); // biBitCount
    dib.extend_from_slice(&0u32.to_le_bytes()); // biCompression = BI_RGB
    dib.extend_from_slice(&(pixel_bytes as u32).to_le_bytes()); // biSizeImage
    dib.extend_from_slice(&0i32.to_le_bytes()); // biXPelsPerMeter
    dib.extend_from_slice(&0i32.to_le_bytes()); // biYPelsPerMeter
    dib.extend_from_slice(&0u32.to_le_bytes()); // biClrUsed
    dib.extend_from_slice(&0u32.to_le_bytes()); // biClrImportant

    let channels = match info.color_type {
        png::ColorType::Rgba => 4usize,
        png::ColorType::Rgb => 3usize,
        png::ColorType::GrayscaleAlpha => 2usize,
        png::ColorType::Grayscale => 1usize,
        png::ColorType::Indexed => {
            return Err(AppError::Validation(
                "Unsupported indexed PNG after expansion.".to_string(),
            ))
        }
    };

    for dst_y in 0..h {
        let src_y = (h - 1) - dst_y;
        let row_start = src_y * w * channels;
        for x in 0..w {
            let i = row_start + x * channels;
            let (r, g, b, a) = match channels {
                4 => (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]),
                3 => (pixels[i], pixels[i + 1], pixels[i + 2], 255),
                2 => (pixels[i], pixels[i], pixels[i], pixels[i + 1]),
                _ => (pixels[i], pixels[i], pixels[i], 255),
            };
            dib.extend_from_slice(&[b, g, r, a]);
        }
    }
    Ok(dib)
}

/// Encodes a compact base64 PNG thumbnail fitting within `max_dim` so
/// WebView2 IPC snapshots never carry multi-MB inline payloads.
pub fn encode_png_thumbnail_base64(png_bytes: &[u8], max_dim: u32) -> Option<String> {
    let (width, height) = validate_and_inspect_png(png_bytes).ok()?;
    if max_dim == 0 {
        return None;
    }
    if width <= max_dim && height <= max_dim && png_bytes.len() <= 64 * 1024 {
        return Some(BASE64_STANDARD.encode(png_bytes));
    }

    let mut decoder = png::Decoder::new(Cursor::new(png_bytes));
    decoder.set_transformations(png::Transformations::EXPAND | png::Transformations::STRIP_16);
    let mut reader = decoder.read_info().ok()?;
    let buf_size = reader.output_buffer_size()?;
    let mut buf = vec![0u8; buf_size];
    let info = reader.next_frame(&mut buf).ok()?;
    let pixels = &buf[..info.buffer_size()];
    let channels = match info.color_type {
        png::ColorType::Rgba => 4usize,
        png::ColorType::Rgb => 3usize,
        png::ColorType::GrayscaleAlpha => 2usize,
        png::ColorType::Grayscale => 1usize,
        png::ColorType::Indexed => return None,
    };

    let scale = (max_dim as f64 / width.max(height) as f64).min(1.0);
    let dst_w = ((width as f64 * scale).round() as u32).max(1);
    let dst_h = ((height as f64 * scale).round() as u32).max(1);
    let src_w = width as usize;
    let src_h = height as usize;
    let mut rgba = Vec::with_capacity((dst_w as usize) * (dst_h as usize) * 4);

    for dy in 0..(dst_h as usize) {
        let sy = (dy * src_h / dst_h as usize).min(src_h - 1);
        for dx in 0..(dst_w as usize) {
            let sx = (dx * src_w / dst_w as usize).min(src_w - 1);
            let i = (sy * src_w + sx) * channels;
            let (r, g, b, a) = match channels {
                4 => (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]),
                3 => (pixels[i], pixels[i + 1], pixels[i + 2], 255),
                2 => (pixels[i], pixels[i], pixels[i], pixels[i + 1]),
                _ => (pixels[i], pixels[i], pixels[i], 255),
            };
            rgba.extend_from_slice(&[r, g, b, a]);
        }
    }

    let mut thumb_png = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut thumb_png, dst_w, dst_h);
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        encoder.set_compression(png::Compression::Fast);
        let mut writer = encoder.write_header().ok()?;
        writer.write_image_data(&rgba).ok()?;
    }
    Some(BASE64_STANDARD.encode(&thumb_png))
}

/// Abstraction over the OS text/image clipboard for deterministic unit/integration tests.
pub trait ClipboardProvider: Send + Sync {
    fn read_text(&self) -> AppResult<Option<String>>;
    fn write_text(&self, text: &str) -> AppResult<()>;
    fn read_image_png(&self) -> AppResult<Option<ClipboardImageData>> {
        Ok(None)
    }
    fn write_image_png(&self, _png_bytes: &[u8]) -> AppResult<()> {
        Ok(())
    }
    fn clipboard_sequence_number(&self) -> Option<u32> {
        None
    }
}

/// Thread-safe in-memory clipboard double for deterministic tests.
#[derive(Default)]
pub struct InMemoryClipboardProvider {
    value: Mutex<Option<String>>,
    image: Mutex<Option<ClipboardImageData>>,
    seq: std::sync::atomic::AtomicU32,
}

impl InMemoryClipboardProvider {
    pub fn new(initial: Option<String>) -> Self {
        Self {
            value: Mutex::new(initial),
            image: Mutex::new(None),
            seq: std::sync::atomic::AtomicU32::new(1),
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
        self.seq.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        Ok(())
    }

    fn read_image_png(&self) -> AppResult<Option<ClipboardImageData>> {
        let guard = self
            .image
            .lock()
            .map_err(|_| AppError::Platform("In-memory clipboard lock poisoned.".to_string()))?;
        Ok(guard.clone())
    }

    fn write_image_png(&self, png_bytes: &[u8]) -> AppResult<()> {
        let (width, height) = validate_and_inspect_png(png_bytes)?;
        let mut guard = self
            .image
            .lock()
            .map_err(|_| AppError::Platform("In-memory clipboard lock poisoned.".to_string()))?;
        *guard = Some(ClipboardImageData {
            png_bytes: png_bytes.to_vec(),
            width,
            height,
        });
        self.seq.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        Ok(())
    }

    fn clipboard_sequence_number(&self) -> Option<u32> {
        Some(self.seq.load(std::sync::atomic::Ordering::Relaxed))
    }
}

/// Native Win32 UTF-16 text (`CF_UNICODETEXT`) & PNG/`CF_DIB` image clipboard adapter.
#[derive(Default)]
pub struct WindowsClipboardProvider;

impl ClipboardProvider for WindowsClipboardProvider {
    fn read_text(&self) -> AppResult<Option<String>> {
        win_read_clipboard_text()
    }

    fn write_text(&self, text: &str) -> AppResult<()> {
        win_write_clipboard_text(text)
    }

    fn read_image_png(&self) -> AppResult<Option<ClipboardImageData>> {
        win_read_clipboard_image_png()
    }

    fn write_image_png(&self, png_bytes: &[u8]) -> AppResult<()> {
        win_write_clipboard_image_png(png_bytes)
    }

    fn clipboard_sequence_number(&self) -> Option<u32> {
        win_clipboard_sequence_number()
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

#[cfg(windows)]
fn win_clipboard_sequence_number() -> Option<u32> {
    Some(unsafe { windows::Win32::System::DataExchange::GetClipboardSequenceNumber() })
}

#[cfg(not(windows))]
fn win_clipboard_sequence_number() -> Option<u32> {
    None
}

#[cfg(windows)]
fn win_read_clipboard_image_png() -> AppResult<Option<ClipboardImageData>> {
    use windows::core::w;
    use windows::Win32::Foundation::HGLOBAL;
    use windows::Win32::System::DataExchange::{
        GetClipboardData, IsClipboardFormatAvailable, RegisterClipboardFormatW,
    };
    use windows::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};
    use windows::Win32::System::Ole::CF_DIB;

    let png_fmt = unsafe { RegisterClipboardFormatW(w!("PNG")) };
    let has_png = png_fmt != 0 && unsafe { IsClipboardFormatAvailable(png_fmt) }.is_ok();
    let has_dib = unsafe { IsClipboardFormatAvailable(CF_DIB.0 as u32) }.is_ok();
    if !has_png && !has_dib {
        return Ok(None);
    }

    open_clipboard_with_retry()?;
    let _clip_guard = ClipboardGuard;

    if has_png {
        if let Ok(handle) = unsafe { GetClipboardData(png_fmt) } {
            let hglobal = HGLOBAL(handle.0);
            if !hglobal.is_invalid() {
                let size = unsafe { GlobalSize(hglobal) };
                if (8..=MAX_CLIPBOARD_IMAGE_BYTES).contains(&size) {
                    let ptr = unsafe { GlobalLock(hglobal) } as *const u8;
                    if !ptr.is_null() {
                        let bytes = unsafe { std::slice::from_raw_parts(ptr, size) }.to_vec();
                        unsafe {
                            let _ = GlobalUnlock(hglobal);
                        }
                        if let Ok((width, height)) = validate_and_inspect_png(&bytes) {
                            return Ok(Some(ClipboardImageData {
                                png_bytes: bytes,
                                width,
                                height,
                            }));
                        }
                    }
                }
            }
        }
    }

    if has_dib {
        if let Ok(handle) = unsafe { GetClipboardData(CF_DIB.0 as u32) } {
            let hglobal = HGLOBAL(handle.0);
            if !hglobal.is_invalid() {
                let size = unsafe { GlobalSize(hglobal) };
                if (40..=(MAX_CLIPBOARD_IMAGE_BYTES * 4)).contains(&size) {
                    let ptr = unsafe { GlobalLock(hglobal) } as *const u8;
                    if !ptr.is_null() {
                        let bytes = unsafe { std::slice::from_raw_parts(ptr, size) }.to_vec();
                        unsafe {
                            let _ = GlobalUnlock(hglobal);
                        }
                        return dib_to_png(&bytes).map(Some);
                    }
                }
            }
        }
    }

    Ok(None)
}

#[cfg(windows)]
fn win_set_global_bytes(format_id: u32, data: &[u8]) -> AppResult<()> {
    use windows::Win32::Foundation::{GlobalFree, HANDLE, HGLOBAL};
    use windows::Win32::System::DataExchange::SetClipboardData;
    use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};

    let hglobal: HGLOBAL = unsafe { GlobalAlloc(GMEM_MOVEABLE, data.len()) }
        .map_err(|e| AppError::Platform(format!("GlobalAlloc failed: {e}")))?;
    let dst = unsafe { GlobalLock(hglobal) } as *mut u8;
    if dst.is_null() {
        unsafe {
            let _ = GlobalFree(Some(hglobal));
        }
        return Err(AppError::Platform("GlobalLock returned null.".to_string()));
    }
    unsafe {
        std::ptr::copy_nonoverlapping(data.as_ptr(), dst, data.len());
        let _ = GlobalUnlock(hglobal);
    }
    if let Err(err) = unsafe { SetClipboardData(format_id, Some(HANDLE(hglobal.0))) } {
        unsafe {
            let _ = GlobalFree(Some(hglobal));
        }
        return Err(AppError::Platform(format!(
            "SetClipboardData failed: {err}"
        )));
    }
    Ok(())
}

#[cfg(windows)]
fn win_write_clipboard_image_png(png_bytes: &[u8]) -> AppResult<()> {
    use windows::core::w;
    use windows::Win32::System::DataExchange::{EmptyClipboard, RegisterClipboardFormatW};
    use windows::Win32::System::Ole::CF_DIB;

    let dib = png_to_dib(png_bytes)?;
    let png_fmt = unsafe { RegisterClipboardFormatW(w!("PNG")) };

    open_clipboard_with_retry()?;
    let _clip_guard = ClipboardGuard;
    unsafe { EmptyClipboard() }
        .map_err(|e| AppError::Platform(format!("EmptyClipboard failed: {e}")))?;

    win_set_global_bytes(CF_DIB.0 as u32, &dib)?;
    if png_fmt != 0 {
        let _ = win_set_global_bytes(png_fmt, png_bytes);
    }
    Ok(())
}

#[cfg(not(windows))]
fn win_read_clipboard_image_png() -> AppResult<Option<ClipboardImageData>> {
    Ok(None)
}

#[cfg(not(windows))]
fn win_write_clipboard_image_png(_png_bytes: &[u8]) -> AppResult<()> {
    Err(AppError::Platform(
        "Windows image clipboard is only supported on Windows.".to_string(),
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
        Self::compute_sha256_bytes(text.as_bytes())
    }

    /// Computes lowercase 64-character hex SHA-256 digest for arbitrary bytes.
    pub fn compute_sha256_bytes(bytes: &[u8]) -> String {
        let mut hasher = Sha256::new();
        hasher.update(bytes);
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
