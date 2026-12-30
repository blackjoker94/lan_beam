use std::collections::{HashMap, HashSet};
use std::fmt;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::extract::{Path as AxumPath, Query};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use futures_util::StreamExt;
use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncWriteExt, BufWriter};
use tokio::sync::{broadcast, Mutex};
use tokio_util::io::ReaderStream;
use tokio_util::sync::CancellationToken;

use crate::core::error::{AppError, AppResult};
use crate::core::platform::file_transfer_win::infer_mime_type_from_name;
use crate::core::protocol::constants::{TRANSFER_TICKET_TTL_SECS, TRANSFER_UPLOAD_SLOT_TTL_SECS};
use crate::core::security::path_sanitizer::resolve_safe_target_path;

const PROGRESS_THROTTLE: Duration = Duration::from_millis(120);
const DOWNLOAD_CHUNK_BYTES: usize = 64 * 1024;
const STREAM_IO_BUFFER_BYTES: usize = 64 * 1024;
const MAX_CONSUMED_TICKETS: usize = 2048;

/// Server-side progress / completion / failure notification emitted while
/// streaming an authorized upload or single-use download ticket.
#[derive(Debug, Clone)]
pub struct ServerTransferProgressEvent {
    pub transfer_id: String,
    pub peer_device_id: String,
    pub bytes_transferred: u64,
    pub total_bytes: u64,
    pub is_completed: bool,
    pub is_cancelled: bool,
    pub is_error: bool,
    pub error_message: Option<String>,
    pub saved_path: Option<PathBuf>,
    pub saved_file_name: Option<String>,
    pub sha256_hex: Option<String>,
}

#[derive(Debug, Clone)]
pub struct UploadSlot {
    pub transfer_id: String,
    pub expected_device_id: String,
    pub file_name: String,
    pub expected_size_bytes: u64,
    pub download_root: PathBuf,
    pub expires_at: Instant,
    pub cancel_token: CancellationToken,
}

#[derive(Clone)]
pub struct DownloadTicket {
    pub ticket: String,
    pub transfer_id: String,
    pub expected_device_id: String,
    pub source_path: PathBuf,
    pub file_name: String,
    pub size_bytes: u64,
    pub mime_type: String,
    pub expires_at: Instant,
    pub cancel_token: CancellationToken,
}

impl fmt::Debug for DownloadTicket {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DownloadTicket")
            .field("ticket", &"[REDACTED]")
            .field("transfer_id", &self.transfer_id)
            .field("expected_device_id", &self.expected_device_id)
            .field("file_name", &self.file_name)
            .field("size_bytes", &self.size_bytes)
            .field("mime_type", &self.mime_type)
            .finish()
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UploadQuery {
    #[serde(alias = "fileId")]
    pub transfer_id: String,
}

struct BridgeInner {
    upload_slots: HashMap<String, UploadSlot>,
    download_tickets: HashMap<String, DownloadTicket>,
    consumed_tickets: HashSet<String>,
    active_cancellations: HashMap<String, CancellationToken>,
}

/// Zero-RAM streaming file transfer bridge attached to `HttpsWssServer`.
///
/// - Enforces device-scoped upload authorization slots & single-use download tickets.
/// - Streams uploads directly to a `.lanbeam.part` file via `BufWriter<File>` while
///   computing incremental SHA-256 and atomically renaming only after `drop(writer)`.
/// - Streams downloads via `ReaderStream` in 64 KB chunks without buffering files in RAM.
pub struct FileTransferBridge {
    inner: Mutex<BridgeInner>,
    events_tx: broadcast::Sender<ServerTransferProgressEvent>,
}

impl Default for FileTransferBridge {
    fn default() -> Self {
        Self::new()
    }
}

impl FileTransferBridge {
    pub fn new() -> Self {
        let (events_tx, _) = broadcast::channel(256);
        Self {
            inner: Mutex::new(BridgeInner {
                upload_slots: HashMap::new(),
                download_tickets: HashMap::new(),
                consumed_tickets: HashSet::new(),
                active_cancellations: HashMap::new(),
            }),
            events_tx,
        }
    }

    pub fn subscribe(&self) -> broadcast::Receiver<ServerTransferProgressEvent> {
        self.events_tx.subscribe()
    }

    /// Registers an authorized upload slot for an incoming file transfer.
    pub async fn authorize_upload(
        &self,
        transfer_id: String,
        expected_device_id: String,
        file_name: String,
        expected_size_bytes: u64,
        download_root: PathBuf,
    ) -> CancellationToken {
        let token = CancellationToken::new();
        let slot = UploadSlot {
            transfer_id: transfer_id.clone(),
            expected_device_id,
            file_name,
            expected_size_bytes,
            download_root,
            expires_at: Instant::now() + Duration::from_secs(TRANSFER_UPLOAD_SLOT_TTL_SECS),
            cancel_token: token.clone(),
        };
        let mut guard = self.inner.lock().await;
        purge_expired_locked(&mut guard);
        guard.upload_slots.insert(transfer_id.clone(), slot);
        guard
            .active_cancellations
            .insert(transfer_id, token.clone());
        token
    }

    /// Registers a single-use, device-scoped download ticket for an outbound file.
    #[allow(clippy::too_many_arguments)]
    pub async fn register_download_ticket(
        &self,
        ticket: String,
        transfer_id: String,
        expected_device_id: String,
        source_path: PathBuf,
        file_name: String,
        size_bytes: u64,
        mime_type: Option<String>,
    ) -> CancellationToken {
        let token = CancellationToken::new();
        let entry = DownloadTicket {
            ticket: ticket.clone(),
            transfer_id: transfer_id.clone(),
            expected_device_id,
            source_path,
            mime_type: mime_type.unwrap_or_else(|| infer_mime_type_from_name(&file_name)),
            file_name,
            size_bytes,
            expires_at: Instant::now() + Duration::from_secs(TRANSFER_TICKET_TTL_SECS),
            cancel_token: token.clone(),
        };
        let mut guard = self.inner.lock().await;
        purge_expired_locked(&mut guard);
        guard.download_tickets.insert(ticket, entry);
        guard
            .active_cancellations
            .insert(transfer_id, token.clone());
        token
    }

    /// Cancels an active or queued upload/download slot by `transfer_id`.
    pub async fn cancel_transfer(&self, transfer_id: &str) -> bool {
        let mut guard = self.inner.lock().await;
        let mut found = false;
        if let Some(tok) = guard.active_cancellations.remove(transfer_id) {
            tok.cancel();
            found = true;
        }
        if let Some(slot) = guard.upload_slots.remove(transfer_id) {
            slot.cancel_token.cancel();
            found = true;
        }
        let matching_tickets: Vec<String> = guard
            .download_tickets
            .iter()
            .filter(|(_, entry)| entry.transfer_id == transfer_id)
            .map(|(ticket, _)| ticket.clone())
            .collect();
        for t in matching_tickets {
            if let Some(entry) = guard.download_tickets.remove(&t) {
                entry.cancel_token.cancel();
                found = true;
            }
        }
        found
    }

    /// Handles `POST /api/v1/files/upload?transferId=...` with zero-RAM streaming.
    pub async fn handle_upload(
        &self,
        peer_device_id: &str,
        query: Query<UploadQuery>,
        headers: HeaderMap,
        body: Body,
    ) -> Response {
        let transfer_id = query.transfer_id.trim().to_string();
        if transfer_id.is_empty() {
            return json_error(StatusCode::BAD_REQUEST, "Missing transferId query param.");
        }

        // Claim upload slot atomically under lock before opening disk files.
        let slot = {
            let mut guard = self.inner.lock().await;
            purge_expired_locked(&mut guard);
            let Some(existing) = guard.upload_slots.get(&transfer_id) else {
                return json_error(StatusCode::NOT_FOUND, "Upload slot not found or expired.");
            };
            if existing.expected_device_id != peer_device_id {
                return json_error(
                    StatusCode::FORBIDDEN,
                    "Upload slot belongs to another device.",
                );
            }
            match guard.upload_slots.remove(&transfer_id) {
                Some(s) => s,
                None => {
                    return json_error(StatusCode::NOT_FOUND, "Upload slot not found.");
                }
            }
        };

        // Require exact Content-Length matching the authorized offer size.
        let content_length = headers
            .get(header::CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.trim().parse::<u64>().ok());
        match content_length {
            Some(len) if len == slot.expected_size_bytes => {}
            Some(_) => {
                self.finish_cancellation_slot(&transfer_id).await;
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    0,
                    slot.expected_size_bytes,
                    "Content-Length does not match authorized file size.",
                );
                return json_error(
                    StatusCode::BAD_REQUEST,
                    "Content-Length does not match authorized file size.",
                );
            }
            None => {
                self.finish_cancellation_slot(&transfer_id).await;
                return json_error(StatusCode::BAD_REQUEST, "Missing valid Content-Length.");
            }
        }

        if let Err(err) = tokio::fs::create_dir_all(&slot.download_root).await {
            self.finish_cancellation_slot(&transfer_id).await;
            let msg = format!("Failed to prepare download folder: {err}");
            self.emit_error(
                &transfer_id,
                peer_device_id,
                0,
                slot.expected_size_bytes,
                &msg,
            );
            return json_error(StatusCode::INTERNAL_SERVER_ERROR, &msg);
        }

        let safe_target = match resolve_safe_target_path(&slot.download_root, &slot.file_name) {
            Ok(t) => t,
            Err(err) => {
                self.finish_cancellation_slot(&transfer_id).await;
                let msg = err.to_string();
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    0,
                    slot.expected_size_bytes,
                    &msg,
                );
                return json_error(StatusCode::BAD_REQUEST, &msg);
            }
        };

        let file = match tokio::fs::OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(&safe_target.part_path)
            .await
        {
            Ok(f) => f,
            Err(err) => {
                self.finish_cancellation_slot(&transfer_id).await;
                let msg = format!("Failed to create temporary transfer file: {err}");
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    0,
                    slot.expected_size_bytes,
                    &msg,
                );
                return json_error(StatusCode::INTERNAL_SERVER_ERROR, &msg);
            }
        };

        let mut writer = BufWriter::with_capacity(STREAM_IO_BUFFER_BYTES, file);
        let mut hasher = Sha256::new();
        let mut stream = body.into_data_stream();
        let mut bytes_written: u64 = 0;
        let mut last_emit = Instant::now() - PROGRESS_THROTTLE;

        enum StreamOutcome {
            Ok,
            Cancelled,
            Overflow,
            StreamErr(String),
            WriteErr(String),
        }

        let outcome = loop {
            tokio::select! {
                _ = slot.cancel_token.cancelled() => {
                    break StreamOutcome::Cancelled;
                }
                next_chunk = stream.next() => {
                    match next_chunk {
                        None => break StreamOutcome::Ok,
                        Some(Err(err)) => break StreamOutcome::StreamErr(err.to_string()),
                        Some(Ok(chunk)) => {
                            let chunk_len = u64::try_from(chunk.len()).unwrap_or(u64::MAX);
                            let next_total = bytes_written.saturating_add(chunk_len);
                            if next_total > slot.expected_size_bytes {
                                break StreamOutcome::Overflow;
                            }
                            if let Err(err) = writer.write_all(&chunk).await {
                                break StreamOutcome::WriteErr(err.to_string());
                            }
                            hasher.update(&chunk);
                            bytes_written = next_total;

                            if last_emit.elapsed() >= PROGRESS_THROTTLE
                                || bytes_written == slot.expected_size_bytes
                            {
                                last_emit = Instant::now();
                                let _ = self.events_tx.send(ServerTransferProgressEvent {
                                    transfer_id: transfer_id.clone(),
                                    peer_device_id: peer_device_id.to_string(),
                                    bytes_transferred: bytes_written,
                                    total_bytes: slot.expected_size_bytes,
                                    is_completed: false,
                                    is_cancelled: false,
                                    is_error: false,
                                    error_message: None,
                                    saved_path: None,
                                    saved_file_name: None,
                                    sha256_hex: None,
                                });
                            }
                        }
                    }
                }
            }
        };

        // Always flush/shutdown/drop writer BEFORE rename or remove on Windows
        // to avoid ERROR_SHARING_VIOLATION.
        match outcome {
            StreamOutcome::Ok if bytes_written == slot.expected_size_bytes => {
                if let Err(err) = writer.flush().await {
                    drop(writer);
                    let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                    self.finish_cancellation_slot(&transfer_id).await;
                    let msg = format!("Failed to flush file: {err}");
                    self.emit_error(
                        &transfer_id,
                        peer_device_id,
                        bytes_written,
                        slot.expected_size_bytes,
                        &msg,
                    );
                    return json_error(StatusCode::INTERNAL_SERVER_ERROR, &msg);
                }
                if let Err(err) = writer.shutdown().await {
                    drop(writer);
                    let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                    self.finish_cancellation_slot(&transfer_id).await;
                    let msg = format!("Failed to finalize file handle: {err}");
                    self.emit_error(
                        &transfer_id,
                        peer_device_id,
                        bytes_written,
                        slot.expected_size_bytes,
                        &msg,
                    );
                    return json_error(StatusCode::INTERNAL_SERVER_ERROR, &msg);
                }
                drop(writer);

                if let Err(err) =
                    tokio::fs::rename(&safe_target.part_path, &safe_target.target_path).await
                {
                    let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                    self.finish_cancellation_slot(&transfer_id).await;
                    let msg = format!("Failed to move completed file into destination: {err}");
                    self.emit_error(
                        &transfer_id,
                        peer_device_id,
                        bytes_written,
                        slot.expected_size_bytes,
                        &msg,
                    );
                    return json_error(StatusCode::INTERNAL_SERVER_ERROR, &msg);
                }

                let sha256_hex = hex::encode(hasher.finalize());
                self.finish_cancellation_slot(&transfer_id).await;
                let _ = self.events_tx.send(ServerTransferProgressEvent {
                    transfer_id: transfer_id.clone(),
                    peer_device_id: peer_device_id.to_string(),
                    bytes_transferred: bytes_written,
                    total_bytes: slot.expected_size_bytes,
                    is_completed: true,
                    is_cancelled: false,
                    is_error: false,
                    error_message: None,
                    saved_path: Some(safe_target.target_path.clone()),
                    saved_file_name: Some(safe_target.file_name.clone()),
                    sha256_hex: Some(sha256_hex.clone()),
                });

                json_ok(json!({
                    "ok": true,
                    "transferId": transfer_id,
                    "fileName": safe_target.file_name,
                    "sizeBytes": bytes_written,
                    "sha256": sha256_hex,
                }))
            }
            StreamOutcome::Ok => {
                drop(writer);
                let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                self.finish_cancellation_slot(&transfer_id).await;
                let msg = "Upload stream ended before Content-Length bytes were received.";
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    bytes_written,
                    slot.expected_size_bytes,
                    msg,
                );
                json_error(StatusCode::BAD_REQUEST, msg)
            }
            StreamOutcome::Cancelled => {
                drop(writer);
                let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                self.finish_cancellation_slot(&transfer_id).await;
                let _ = self.events_tx.send(ServerTransferProgressEvent {
                    transfer_id,
                    peer_device_id: peer_device_id.to_string(),
                    bytes_transferred: bytes_written,
                    total_bytes: slot.expected_size_bytes,
                    is_completed: false,
                    is_cancelled: true,
                    is_error: false,
                    error_message: Some("Cancelled".into()),
                    saved_path: None,
                    saved_file_name: None,
                    sha256_hex: None,
                });
                json_error(
                    StatusCode::from_u16(499).unwrap_or(StatusCode::CONFLICT),
                    "Transfer cancelled.",
                )
            }
            StreamOutcome::Overflow => {
                drop(writer);
                let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                self.finish_cancellation_slot(&transfer_id).await;
                let msg = "Upload exceeded authorized file size.";
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    bytes_written,
                    slot.expected_size_bytes,
                    msg,
                );
                json_error(StatusCode::PAYLOAD_TOO_LARGE, msg)
            }
            StreamOutcome::StreamErr(err) => {
                drop(writer);
                let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                self.finish_cancellation_slot(&transfer_id).await;
                let msg = format!("Upload stream error: {err}");
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    bytes_written,
                    slot.expected_size_bytes,
                    &msg,
                );
                json_error(StatusCode::BAD_REQUEST, &msg)
            }
            StreamOutcome::WriteErr(err) => {
                drop(writer);
                let _ = tokio::fs::remove_file(&safe_target.part_path).await;
                self.finish_cancellation_slot(&transfer_id).await;
                let msg = format!("Disk write error: {err}");
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    bytes_written,
                    slot.expected_size_bytes,
                    &msg,
                );
                json_error(StatusCode::INTERNAL_SERVER_ERROR, &msg)
            }
        }
    }

    /// Handles `GET /api/v1/files/download/{ticket}` with single-use consumption
    /// and zero-RAM 64 KB chunked streaming.
    pub async fn handle_download(
        &self,
        peer_device_id: &str,
        AxumPath(ticket): AxumPath<String>,
    ) -> Response {
        let ticket = ticket.trim().to_string();
        if ticket.is_empty() {
            return json_error(StatusCode::BAD_REQUEST, "Missing download ticket.");
        }

        // Consume single-use ticket atomically BEFORE opening the source file.
        let entry = {
            let mut guard = self.inner.lock().await;
            purge_expired_locked(&mut guard);
            if guard.consumed_tickets.contains(&ticket) {
                return json_error(StatusCode::GONE, "Download ticket has already been used.");
            }
            let Some(existing) = guard.download_tickets.get(&ticket) else {
                return json_error(
                    StatusCode::NOT_FOUND,
                    "Download ticket not found or expired.",
                );
            };
            if existing.expected_device_id != peer_device_id {
                return json_error(
                    StatusCode::FORBIDDEN,
                    "Download ticket belongs to another device.",
                );
            }
            let Some(removed) = guard.download_tickets.remove(&ticket) else {
                return json_error(StatusCode::GONE, "Download ticket unavailable.");
            };
            if guard.consumed_tickets.len() >= MAX_CONSUMED_TICKETS {
                guard.consumed_tickets.clear();
            }
            guard.consumed_tickets.insert(ticket);
            removed
        };

        let file = match tokio::fs::File::open(&entry.source_path).await {
            Ok(f) => f,
            Err(err) => {
                self.finish_cancellation_slot(&entry.transfer_id).await;
                let msg = format!("Failed to open source file: {err}");
                self.emit_error(
                    &entry.transfer_id,
                    peer_device_id,
                    0,
                    entry.size_bytes,
                    &msg,
                );
                return json_error(StatusCode::NOT_FOUND, &msg);
            }
        };

        let total_bytes = entry.size_bytes;
        let transfer_id = entry.transfer_id.clone();
        let peer_id = peer_device_id.to_string();
        let cancel_token = entry.cancel_token.clone();
        let events_tx = self.events_tx.clone();
        let reader_stream = ReaderStream::with_capacity(file, DOWNLOAD_CHUNK_BYTES);

        let tracked_stream = async_stream_body(
            reader_stream,
            transfer_id,
            peer_id,
            total_bytes,
            cancel_token,
            events_tx,
        );

        let safe_header_name = entry.file_name.replace(['"', '\r', '\n', '\\'], "_");
        let disposition = format!("attachment; filename=\"{safe_header_name}\"");

        let response = Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, entry.mime_type)
            .header(header::CONTENT_LENGTH, total_bytes.to_string())
            .header(header::CONTENT_DISPOSITION, disposition)
            .header(header::CACHE_CONTROL, "no-store")
            .body(Body::from_stream(tracked_stream));

        match response {
            Ok(res) => res,
            Err(err) => json_error(
                StatusCode::INTERNAL_SERVER_ERROR,
                &format!("Failed to build download response: {err}"),
            ),
        }
    }

    async fn finish_cancellation_slot(&self, transfer_id: &str) {
        let mut guard = self.inner.lock().await;
        guard.active_cancellations.remove(transfer_id);
    }

    fn emit_error(
        &self,
        transfer_id: &str,
        peer_device_id: &str,
        bytes_transferred: u64,
        total_bytes: u64,
        message: &str,
    ) {
        let _ = self.events_tx.send(ServerTransferProgressEvent {
            transfer_id: transfer_id.to_string(),
            peer_device_id: peer_device_id.to_string(),
            bytes_transferred,
            total_bytes,
            is_completed: false,
            is_cancelled: false,
            is_error: true,
            error_message: Some(message.to_string()),
            saved_path: None,
            saved_file_name: None,
            sha256_hex: None,
        });
    }
}

fn async_stream_body(
    reader_stream: ReaderStream<tokio::fs::File>,
    transfer_id: String,
    peer_device_id: String,
    total_bytes: u64,
    cancel_token: CancellationToken,
    events_tx: broadcast::Sender<ServerTransferProgressEvent>,
) -> impl futures_util::Stream<Item = AppResult<axum::body::Bytes>> + Send + 'static {
    futures_util::stream::unfold(
        (
            Some(reader_stream),
            0u64,
            Instant::now() - PROGRESS_THROTTLE,
            false,
        ),
        move |(maybe_stream, mut bytes_sent, mut last_emit, finished)| {
            let transfer_id = transfer_id.clone();
            let peer_device_id = peer_device_id.clone();
            let cancel_token = cancel_token.clone();
            let events_tx = events_tx.clone();
            async move {
                if finished {
                    return None;
                }
                let mut stream = maybe_stream?;
                tokio::select! {
                    _ = cancel_token.cancelled() => {
                        let _ = events_tx.send(ServerTransferProgressEvent {
                            transfer_id,
                            peer_device_id,
                            bytes_transferred: bytes_sent,
                            total_bytes,
                            is_completed: false,
                            is_cancelled: true,
                            is_error: false,
                            error_message: Some("Cancelled".into()),
                            saved_path: None,
                            saved_file_name: None,
                            sha256_hex: None,
                        });
                        Some((
                            Err(AppError::Network("Transfer cancelled.".into())),
                            (None, bytes_sent, last_emit, true),
                        ))
                    }
                    next_item = stream.next() => {
                        match next_item {
                            Some(Ok(chunk)) => {
                                bytes_sent = bytes_sent.saturating_add(
                                    u64::try_from(chunk.len()).unwrap_or(0),
                                );
                                if last_emit.elapsed() >= PROGRESS_THROTTLE
                                    || bytes_sent >= total_bytes
                                {
                                    last_emit = Instant::now();
                                    let _ = events_tx.send(ServerTransferProgressEvent {
                                        transfer_id,
                                        peer_device_id,
                                        bytes_transferred: bytes_sent,
                                        total_bytes,
                                        is_completed: false,
                                        is_cancelled: false,
                                        is_error: false,
                                        error_message: None,
                                        saved_path: None,
                                        saved_file_name: None,
                                        sha256_hex: None,
                                    });
                                }
                                Some((Ok(chunk), (Some(stream), bytes_sent, last_emit, false)))
                            }
                            Some(Err(err)) => {
                                let msg = format!("Read error: {err}");
                                let _ = events_tx.send(ServerTransferProgressEvent {
                                    transfer_id,
                                    peer_device_id,
                                    bytes_transferred: bytes_sent,
                                    total_bytes,
                                    is_completed: false,
                                    is_cancelled: false,
                                    is_error: true,
                                    error_message: Some(msg.clone()),
                                    saved_path: None,
                                    saved_file_name: None,
                                    sha256_hex: None,
                                });
                                Some((
                                    Err(AppError::Storage(msg)),
                                    (None, bytes_sent, last_emit, true),
                                ))
                            }
                            None => {
                                let _ = events_tx.send(ServerTransferProgressEvent {
                                    transfer_id,
                                    peer_device_id,
                                    bytes_transferred: bytes_sent,
                                    total_bytes,
                                    is_completed: true,
                                    is_cancelled: false,
                                    is_error: false,
                                    error_message: None,
                                    saved_path: None,
                                    saved_file_name: None,
                                    sha256_hex: None,
                                });
                                None
                            }
                        }
                    }
                }
            }
        },
    )
}

fn purge_expired_locked(inner: &mut BridgeInner) {
    let now = Instant::now();
    inner.upload_slots.retain(|_, slot| slot.expires_at > now);
    inner
        .download_tickets
        .retain(|_, ticket| ticket.expires_at > now);
}

fn json_ok(body: Value) -> Response {
    (StatusCode::OK, Json(body)).into_response()
}

fn json_error(status: StatusCode, message: &str) -> Response {
    (status, Json(json!({ "error": message }))).into_response()
}
