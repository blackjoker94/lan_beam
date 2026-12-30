use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use rustls::pki_types::ServerName;
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt, BufWriter};
use tokio::net::TcpStream;
use tokio_rustls::TlsConnector;
use tokio_util::sync::CancellationToken;

use crate::core::error::{AppError, AppResult};
use crate::core::protocol::constants::{
    BEARER_PREFIX, HEADER_AUTHORIZATION, HEADER_DEVICE_ID, ROUTE_FILES_DOWNLOAD_PREFIX,
    ROUTE_FILES_UPLOAD,
};
use crate::core::security::cert_service::build_pinned_tls13_client_config;
use crate::core::security::path_sanitizer::resolve_safe_target_path;
use crate::domain::entities::StoredTrustedDevice;

const STREAM_CHUNK_BYTES: usize = 64 * 1024;
const PROGRESS_THROTTLE: Duration = Duration::from_millis(120);
const MAX_HTTP_HEADERS_BYTES: usize = 32 * 1024;
const MAX_JSON_RESPONSE_BYTES: usize = 64 * 1024;

/// Computes the lowercase hex SHA-256 digest of a file using constant 64 KB
/// streaming reads (zero full-file RAM buffering).
pub async fn compute_file_sha256_streaming(path: &Path) -> AppResult<String> {
    let mut file = tokio::fs::File::open(path)
        .await
        .map_err(|e| AppError::Storage(format!("Failed to open file for hashing: {e}")))?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; STREAM_CHUNK_BYTES];
    loop {
        let n = file
            .read(&mut buf)
            .await
            .map_err(|e| AppError::Storage(format!("Failed reading file for hashing: {e}")))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

/// Streams a local file to a paired peer PC over pinned TLS 1.3 HTTP/1.1
/// (`POST /api/v1/files/upload?transferId=...`) without buffering the file in RAM.
pub async fn stream_upload_file_to_peer<F>(
    peer: &StoredTrustedDevice,
    local_device_id: &str,
    transfer_id: &str,
    file_path: &Path,
    cancel: CancellationToken,
    on_progress: F,
) -> AppResult<String>
where
    F: Fn(u64, u64) + Send + Sync,
{
    let meta = tokio::fs::metadata(file_path)
        .await
        .map_err(|e| AppError::Storage(format!("Cannot inspect upload file: {e}")))?;
    if !meta.is_file() {
        return Err(AppError::Validation(
            "Upload path must be a regular file.".to_string(),
        ));
    }
    let total_bytes = meta.len();
    let mut file = tokio::fs::File::open(file_path)
        .await
        .map_err(|e| AppError::Storage(format!("Cannot open upload file: {e}")))?;

    let tls_config = build_pinned_tls13_client_config(&peer.cert_fingerprint)?;
    let connector = TlsConnector::from(tls_config);
    let addr = format!("{}:{}", peer.last_known_host, peer.last_known_port);
    let tcp = TcpStream::connect(&addr)
        .await
        .map_err(|e| AppError::Network(format!("Failed connecting to peer {addr}: {e}")))?;
    let server_name = ServerName::try_from(peer.last_known_host.clone())
        .map_err(|_| AppError::Validation("Invalid peer host for TLS handshake.".to_string()))?;
    let mut tls = connector
        .connect(server_name, tcp)
        .await
        .map_err(|e| AppError::Tls(format!("Pinned TLS 1.3 upload handshake failed: {e}")))?;

    let encoded_id = urlencoding_component(transfer_id);
    let header_block = format!(
        "POST {ROUTE_FILES_UPLOAD}?transferId={encoded_id} HTTP/1.1\r\n\
         Host: {addr}\r\n\
         {HEADER_DEVICE_ID}: {local_device_id}\r\n\
         {HEADER_AUTHORIZATION}: {BEARER_PREFIX}{}\r\n\
         Content-Type: application/octet-stream\r\n\
         Content-Length: {total_bytes}\r\n\
         Connection: close\r\n\r\n",
        peer.auth_token
    );
    tls.write_all(header_block.as_bytes())
        .await
        .map_err(|e| AppError::Network(format!("Failed sending upload headers: {e}")))?;

    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; STREAM_CHUNK_BYTES];
    let mut bytes_sent: u64 = 0;
    let mut last_emit = Instant::now();

    loop {
        tokio::select! {
            _ = cancel.cancelled() => {
                return Err(AppError::Network("Upload cancelled.".to_string()));
            }
            read_res = file.read(&mut buf) => {
                let n = read_res.map_err(|e| AppError::Storage(format!("Upload read failed: {e}")))?;
                if n == 0 {
                    break;
                }
                tls.write_all(&buf[..n])
                    .await
                    .map_err(|e| AppError::Network(format!("Upload stream write failed: {e}")))?;
                hasher.update(&buf[..n]);
                bytes_sent = bytes_sent.saturating_add(u64::try_from(n).unwrap_or(0));
                if last_emit.elapsed() >= PROGRESS_THROTTLE || bytes_sent == total_bytes {
                    last_emit = Instant::now();
                    on_progress(bytes_sent, total_bytes);
                }
            }
        }
    }

    tls.flush()
        .await
        .map_err(|e| AppError::Network(format!("Upload stream flush failed: {e}")))?;

    let (status_code, _content_len, initial_body) = read_http_response_head(&mut tls).await?;
    let mut body = initial_body;
    let mut tail = [0u8; 4096];
    while body.len() < MAX_JSON_RESPONSE_BYTES {
        match tls.read(&mut tail).await {
            Ok(0) => break,
            Ok(n) => {
                let take = n.min(MAX_JSON_RESPONSE_BYTES - body.len());
                body.extend_from_slice(&tail[..take]);
            }
            Err(_) => break,
        }
    }

    if status_code != 200 {
        let msg = String::from_utf8_lossy(&body);
        return Err(AppError::Network(format!(
            "Peer rejected upload (HTTP {status_code}): {msg}"
        )));
    }

    let local_sha = hex::encode(hasher.finalize());
    if let Ok(json) = serde_json::from_slice::<serde_json::Value>(&body) {
        if let Some(remote_sha) = json.get("sha256").and_then(|v| v.as_str()) {
            return Ok(remote_sha.to_string());
        }
    }
    Ok(local_sha)
}

/// Streams a single-use ticketed file download from a paired peer PC over pinned
/// TLS 1.3 (`GET /api/v1/files/download/<ticket>`) into an atomic `.lanbeam.part`
/// file, verifying exact byte count and computing incremental SHA-256.
#[allow(clippy::too_many_arguments)]
pub async fn stream_download_file_from_peer<F>(
    peer: &StoredTrustedDevice,
    local_device_id: &str,
    ticket: &str,
    dest_dir: &Path,
    file_name: &str,
    expected_size: u64,
    cancel: CancellationToken,
    on_progress: F,
) -> AppResult<(PathBuf, String)>
where
    F: Fn(u64, u64) + Send + Sync,
{
    let safe_target = resolve_safe_target_path(dest_dir, file_name)?;
    let tls_config = build_pinned_tls13_client_config(&peer.cert_fingerprint)?;
    let connector = TlsConnector::from(tls_config);
    let addr = format!("{}:{}", peer.last_known_host, peer.last_known_port);
    let tcp = TcpStream::connect(&addr)
        .await
        .map_err(|e| AppError::Network(format!("Failed connecting to peer {addr}: {e}")))?;
    let server_name = ServerName::try_from(peer.last_known_host.clone())
        .map_err(|_| AppError::Validation("Invalid peer host for TLS handshake.".to_string()))?;
    let mut tls = connector
        .connect(server_name, tcp)
        .await
        .map_err(|e| AppError::Tls(format!("Pinned TLS 1.3 download handshake failed: {e}")))?;

    let encoded_ticket = urlencoding_component(ticket);
    let header_block = format!(
        "GET {ROUTE_FILES_DOWNLOAD_PREFIX}{encoded_ticket} HTTP/1.1\r\n\
         Host: {addr}\r\n\
         {HEADER_DEVICE_ID}: {local_device_id}\r\n\
         {HEADER_AUTHORIZATION}: {BEARER_PREFIX}{}\r\n\
         Connection: close\r\n\r\n",
        peer.auth_token
    );
    tls.write_all(header_block.as_bytes())
        .await
        .map_err(|e| AppError::Network(format!("Failed sending download request: {e}")))?;
    tls.flush()
        .await
        .map_err(|e| AppError::Network(format!("Failed flushing download request: {e}")))?;

    let (status_code, content_len, initial_body) = read_http_response_head(&mut tls).await?;
    if status_code != 200 {
        return Err(AppError::Network(format!(
            "Peer rejected download (HTTP {status_code})."
        )));
    }

    let total_bytes = content_len.unwrap_or(expected_size);
    if expected_size > 0 && content_len.is_some_and(|cl| cl != expected_size) {
        return Err(AppError::Validation(
            "Download Content-Length does not match offered file size.".to_string(),
        ));
    }

    let part_file = tokio::fs::File::create(&safe_target.part_path)
        .await
        .map_err(|e| AppError::Storage(format!("Failed creating .lanbeam.part file: {e}")))?;
    let mut writer = BufWriter::with_capacity(STREAM_CHUNK_BYTES, part_file);
    let mut hasher = Sha256::new();
    let mut bytes_written: u64 = 0;
    let mut last_emit = Instant::now();

    if !initial_body.is_empty() {
        let init_len = u64::try_from(initial_body.len()).unwrap_or(0);
        if total_bytes > 0 && init_len > total_bytes {
            drop(writer);
            let _ = tokio::fs::remove_file(&safe_target.part_path).await;
            return Err(AppError::Validation(
                "Download exceeded expected file size.".to_string(),
            ));
        }
        if let Err(err) = writer.write_all(&initial_body).await {
            drop(writer);
            let _ = tokio::fs::remove_file(&safe_target.part_path).await;
            return Err(AppError::Storage(format!("Download write failed: {err}")));
        }
        hasher.update(&initial_body);
        bytes_written = init_len;
        on_progress(bytes_written, total_bytes);
    }

    let mut buf = vec![0u8; STREAM_CHUNK_BYTES];
    loop {
        if total_bytes > 0 && bytes_written == total_bytes {
            break;
        }
        tokio::select! {
            _ = cancel.cancelled() => {
                drop(writer);
                let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                return Err(AppError::Network("Download cancelled.".to_string()));
            }
            read_res = tls.read(&mut buf) => {
                let n = match read_res {
                    Ok(v) => v,
                    Err(err) => {
                        drop(writer);
                        let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                        return Err(AppError::Network(format!("Download stream error: {err}")));
                    }
                };
                if n == 0 {
                    break;
                }
                let next_total = bytes_written.saturating_add(u64::try_from(n).unwrap_or(0));
                if total_bytes > 0 && next_total > total_bytes {
                    drop(writer);
                    let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                    return Err(AppError::Validation(
                        "Download exceeded Content-Length.".to_string(),
                    ));
                }
                if let Err(err) = writer.write_all(&buf[..n]).await {
                    drop(writer);
                    let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                    return Err(AppError::Storage(format!("Download write failed: {err}")));
                }
                hasher.update(&buf[..n]);
                bytes_written = next_total;
                if last_emit.elapsed() >= PROGRESS_THROTTLE || (total_bytes > 0 && bytes_written == total_bytes) {
                    last_emit = Instant::now();
                    on_progress(bytes_written, total_bytes);
                }
            }
        }
    }

    if total_bytes > 0 && bytes_written != total_bytes {
        drop(writer);
        let _ = tokio::fs::remove_file(&safe_target.part_path).await;
        return Err(AppError::Network(
            "Download ended before all bytes were received.".to_string(),
        ));
    }

    if let Err(err) = writer.flush().await {
        drop(writer);
        let _ = tokio::fs::remove_file(&safe_target.part_path).await;
        return Err(AppError::Storage(format!("Download flush failed: {err}")));
    }
    if let Err(err) = writer.shutdown().await {
        drop(writer);
        let _ = tokio::fs::remove_file(&safe_target.part_path).await;
        return Err(AppError::Storage(format!(
            "Download finalize failed: {err}"
        )));
    }
    drop(writer);

    if let Err(err) = tokio::fs::rename(&safe_target.part_path, &safe_target.target_path).await {
        let _ = tokio::fs::remove_file(&safe_target.part_path).await;
        return Err(AppError::Storage(format!(
            "Failed moving completed download: {err}"
        )));
    }

    let sha256_hex = hex::encode(hasher.finalize());
    Ok((safe_target.target_path, sha256_hex))
}

async fn read_http_response_head<S>(stream: &mut S) -> AppResult<(u16, Option<u64>, Vec<u8>)>
where
    S: tokio::io::AsyncRead + Unpin,
{
    let mut header_buf = Vec::with_capacity(1024);
    let mut tmp = [0u8; 2048];
    let split_idx = loop {
        if let Some(pos) = find_header_end(&header_buf) {
            break pos;
        }
        if header_buf.len() >= MAX_HTTP_HEADERS_BYTES {
            return Err(AppError::Network(
                "HTTP response headers exceeded size limit.".to_string(),
            ));
        }
        let n = stream
            .read(&mut tmp)
            .await
            .map_err(|e| AppError::Network(format!("Failed reading HTTP response: {e}")))?;
        if n == 0 {
            return Err(AppError::Network(
                "Peer closed connection before sending HTTP headers.".to_string(),
            ));
        }
        header_buf.extend_from_slice(&tmp[..n]);
    };

    let head = String::from_utf8_lossy(&header_buf[..split_idx]);
    let mut lines = head.split("\r\n");
    let status_line = lines.next().unwrap_or("");
    let status_code = status_line
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| AppError::Network("Malformed HTTP status line.".to_string()))?;

    let mut content_length = None;
    for line in lines {
        if let Some((name, val)) = line.split_once(':') {
            if name.trim().eq_ignore_ascii_case("content-length") {
                content_length = val.trim().parse::<u64>().ok();
            }
        }
    }

    let body_start = split_idx + 4;
    let initial_body = header_buf.get(body_start..).unwrap_or(&[]).to_vec();
    Ok((status_code, content_length, initial_body))
}

fn find_header_end(buf: &[u8]) -> Option<usize> {
    buf.windows(4).position(|w| w == b"\r\n\r\n")
}

fn urlencoding_component(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for b in raw.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push('%');
            out.push_str(&format!("{b:02X}"));
        }
    }
    out
}
