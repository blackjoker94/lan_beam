use std::collections::{HashMap, HashSet};
use std::fmt;
use std::io::SeekFrom;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::Arc;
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
use tokio::io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt, BufWriter};
use tokio::sync::{broadcast, Mutex};
use tokio_util::io::ReaderStream;
use tokio_util::sync::CancellationToken;

use crate::core::error::{AppError, AppResult};
use crate::core::platform::file_transfer_win::infer_mime_type_from_name;
use crate::core::protocol::constants::{TRANSFER_TICKET_TTL_SECS, TRANSFER_UPLOAD_SLOT_TTL_SECS};
use crate::core::security::path_sanitizer::resolve_safe_relative_target_path;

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
    pub is_paused: bool,
    pub resumable: bool,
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
    pub relative_path: Option<String>,
    pub expected_size_bytes: u64,
    pub download_root: PathBuf,
    pub resumable: bool,
    pub resume_offset: u64,
    pub existing_part_path: Option<PathBuf>,
    pub existing_target_path: Option<PathBuf>,
    pub expires_at: Instant,
    pub cancel_token: CancellationToken,
}

#[derive(Debug, Clone)]
struct ResumablePartRecord {
    transfer_id: String,
    peer_device_id: String,
    file_name: String,
    relative_path: Option<String>,
    expected_size_bytes: u64,
    download_root: PathBuf,
    part_path: PathBuf,
    target_path: PathBuf,
    expires_at: Instant,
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
    #[serde(default)]
    pub offset: Option<u64>,
}

struct BridgeInner {
    upload_slots: HashMap<String, UploadSlot>,
    resumable_parts: HashMap<String, ResumablePartRecord>,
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
                resumable_parts: HashMap::new(),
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
        self.authorize_upload_with_options(
            transfer_id,
            expected_device_id,
            file_name,
            None,
            expected_size_bytes,
            download_root,
            false,
        )
        .await
    }

    /// Registers an authorized upload slot with optional relative folder tree and
    /// resumable `.lanbeam.part` retention on stream drop.
    #[allow(clippy::too_many_arguments)]
    pub async fn authorize_upload_with_options(
        &self,
        transfer_id: String,
        expected_device_id: String,
        file_name: String,
        relative_path: Option<String>,
        expected_size_bytes: u64,
        download_root: PathBuf,
        resumable: bool,
    ) -> CancellationToken {
        let token = CancellationToken::new();
        let slot = UploadSlot {
            transfer_id: transfer_id.clone(),
            expected_device_id,
            file_name,
            relative_path,
            expected_size_bytes,
            download_root,
            resumable,
            resume_offset: 0,
            existing_part_path: None,
            existing_target_path: None,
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

    /// Re-authorizes a paused resumable upload slot from its verified on-disk `.lanbeam.part` size.
    /// Idempotent: if called again before the client connects, refreshes the existing slot.
    pub async fn prepare_resume_upload(
        &self,
        transfer_id: &str,
        peer_device_id: &str,
    ) -> Option<(u64, CancellationToken)> {
        let rec = {
            let mut guard = self.inner.lock().await;
            purge_expired_locked(&mut guard);
            if let Some(existing) = guard.resumable_parts.get(transfer_id) {
                if existing.peer_device_id != peer_device_id {
                    return None;
                }
                guard.resumable_parts.remove(transfer_id)?
            } else {
                let slot = guard.upload_slots.get(transfer_id)?;
                if !slot.resumable
                    || slot.expected_device_id != peer_device_id
                    || slot.existing_part_path.is_none()
                    || slot.existing_target_path.is_none()
                {
                    return None;
                }
                let removed = guard.upload_slots.remove(transfer_id)?;
                ResumablePartRecord {
                    transfer_id: removed.transfer_id,
                    peer_device_id: removed.expected_device_id,
                    file_name: removed.file_name,
                    relative_path: removed.relative_path,
                    expected_size_bytes: removed.expected_size_bytes,
                    download_root: removed.download_root,
                    part_path: removed.existing_part_path?,
                    target_path: removed.existing_target_path?,
                    expires_at: Instant::now() + Duration::from_secs(TRANSFER_UPLOAD_SLOT_TTL_SECS),
                }
            }
        };
        let meta = tokio::fs::metadata(&rec.part_path).await.ok()?;
        let actual_len = meta.len();
        if actual_len > rec.expected_size_bytes {
            let _ = tokio::fs::remove_file(&rec.part_path).await;
            return None;
        }
        let token = CancellationToken::new();
        let slot = UploadSlot {
            transfer_id: rec.transfer_id.clone(),
            expected_device_id: rec.peer_device_id,
            file_name: rec.file_name,
            relative_path: rec.relative_path,
            expected_size_bytes: rec.expected_size_bytes,
            download_root: rec.download_root,
            resumable: true,
            resume_offset: actual_len,
            existing_part_path: Some(rec.part_path),
            existing_target_path: Some(rec.target_path),
            expires_at: Instant::now() + Duration::from_secs(TRANSFER_UPLOAD_SLOT_TTL_SECS),
            cancel_token: token.clone(),
        };
        let mut guard = self.inner.lock().await;
        guard.upload_slots.insert(rec.transfer_id.clone(), slot);
        guard
            .active_cancellations
            .insert(rec.transfer_id, token.clone());
        Some((actual_len, token))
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

    /// Cancels an active, queued, or paused resumable transfer slot by `transfer_id`.
    /// Always deletes any retained `.lanbeam.part` file on explicit cancel.
    pub async fn cancel_transfer(&self, transfer_id: &str) -> bool {
        let (found, part_to_delete) = {
            let mut guard = self.inner.lock().await;
            let mut found = false;
            if let Some(tok) = guard.active_cancellations.remove(transfer_id) {
                tok.cancel();
                found = true;
            }
            let mut part = guard
                .resumable_parts
                .remove(transfer_id)
                .map(|r| r.part_path);
            if let Some(slot) = guard.upload_slots.remove(transfer_id) {
                slot.cancel_token.cancel();
                if part.is_none() {
                    part = slot.existing_part_path;
                }
                found = true;
            }
            if part.is_some() {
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
            (found, part)
        };
        if let Some(path) = part_to_delete {
            let _ = tokio::fs::remove_file(path).await;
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

        // Validate resume offset (defaults to 0).
        let requested_offset = query
            .offset
            .or_else(|| {
                headers
                    .get("x-lanbeam-offset")
                    .and_then(|v| v.to_str().ok())
                    .and_then(|s| s.trim().parse::<u64>().ok())
            })
            .unwrap_or(0);
        if requested_offset != slot.resume_offset {
            self.finish_cancellation_slot(&transfer_id).await;
            return json_error(
                StatusCode::CONFLICT,
                "Upload offset does not match authorized resume offset.",
            );
        }

        let expected_remaining = slot.expected_size_bytes.saturating_sub(requested_offset);
        // Require exact Content-Length matching the remaining authorized bytes.
        let content_length = headers
            .get(header::CONTENT_LENGTH)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.trim().parse::<u64>().ok());
        match content_length {
            Some(len) if len == expected_remaining => {}
            Some(_) => {
                self.finish_cancellation_slot(&transfer_id).await;
                self.emit_error(
                    &transfer_id,
                    peer_device_id,
                    requested_offset,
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

        let (resolved_file_name, part_path, target_path, file) = if requested_offset > 0 {
            let (Some(existing_part), Some(existing_target)) = (
                slot.existing_part_path.clone(),
                slot.existing_target_path.clone(),
            ) else {
                self.finish_cancellation_slot(&transfer_id).await;
                return json_error(
                    StatusCode::CONFLICT,
                    "Missing resumable partial file metadata.",
                );
            };
            let mut f = match tokio::fs::OpenOptions::new()
                .write(true)
                .open(&existing_part)
                .await
            {
                Ok(f) => f,
                Err(err) => {
                    self.finish_cancellation_slot(&transfer_id).await;
                    return json_error(
                        StatusCode::CONFLICT,
                        &format!("Failed to reopen partial file: {err}"),
                    );
                }
            };
            let meta_len = f.metadata().await.map(|m| m.len()).unwrap_or(0);
            if meta_len != requested_offset {
                self.finish_cancellation_slot(&transfer_id).await;
                return json_error(
                    StatusCode::CONFLICT,
                    "Partial file size changed before resume.",
                );
            }
            if let Err(err) = f.seek(SeekFrom::Start(requested_offset)).await {
                self.finish_cancellation_slot(&transfer_id).await;
                return json_error(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    &format!("Failed to seek partial file: {err}"),
                );
            }
            (slot.file_name.clone(), existing_part, existing_target, f)
        } else {
            let safe_target = match resolve_safe_relative_target_path(
                &slot.download_root,
                slot.relative_path.as_deref(),
                &slot.file_name,
            ) {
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
            if let Some(parent) = safe_target.part_path.parent() {
                if let Err(err) = tokio::fs::create_dir_all(parent).await {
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
            }
            let f = match tokio::fs::OpenOptions::new()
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
            (
                safe_target.file_name,
                safe_target.part_path,
                safe_target.target_path,
                f,
            )
        };

        let mut writer = BufWriter::with_capacity(STREAM_IO_BUFFER_BYTES, file);
        let mut hasher = if requested_offset == 0 {
            Some(Sha256::new())
        } else {
            None
        };
        let mut stream = body.into_data_stream();
        let mut bytes_written: u64 = requested_offset;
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
                            if let Some(h) = hasher.as_mut() {
                                h.update(&chunk);
                            }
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
                                    is_paused: false,
                                    resumable: slot.resumable,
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
                    let _ = tokio::fs::remove_file(&part_path).await;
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
                    let _ = tokio::fs::remove_file(&part_path).await;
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

                let sha256_hex = match hasher {
                    Some(h) => hex::encode(h.finalize()),
                    None => match compute_file_sha256(&part_path).await {
                        Ok(d) => d,
                        Err(err) => {
                            let _ = tokio::fs::remove_file(&part_path).await;
                            self.finish_cancellation_slot(&transfer_id).await;
                            let msg = format!("Failed to verify resumed file hash: {err}");
                            self.emit_error(
                                &transfer_id,
                                peer_device_id,
                                bytes_written,
                                slot.expected_size_bytes,
                                &msg,
                            );
                            return json_error(StatusCode::INTERNAL_SERVER_ERROR, &msg);
                        }
                    },
                };

                if let Err(err) = tokio::fs::rename(&part_path, &target_path).await {
                    let _ = tokio::fs::remove_file(&part_path).await;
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

                self.finish_cancellation_slot(&transfer_id).await;
                let _ = self.events_tx.send(ServerTransferProgressEvent {
                    transfer_id: transfer_id.clone(),
                    peer_device_id: peer_device_id.to_string(),
                    bytes_transferred: bytes_written,
                    total_bytes: slot.expected_size_bytes,
                    is_completed: true,
                    is_cancelled: false,
                    is_paused: false,
                    resumable: false,
                    is_error: false,
                    error_message: None,
                    saved_path: Some(target_path),
                    saved_file_name: Some(resolved_file_name.clone()),
                    sha256_hex: Some(sha256_hex.clone()),
                });

                json_ok(json!({
                    "ok": true,
                    "transferId": transfer_id,
                    "fileName": resolved_file_name,
                    "sizeBytes": bytes_written,
                    "sha256": sha256_hex,
                }))
            }
            StreamOutcome::Ok => {
                if slot.resumable && bytes_written > 0 && bytes_written < slot.expected_size_bytes {
                    let _ = writer.flush().await;
                    drop(writer);
                    self.save_resumable_part(ResumablePartRecord {
                        transfer_id: transfer_id.clone(),
                        peer_device_id: peer_device_id.to_string(),
                        file_name: resolved_file_name,
                        relative_path: slot.relative_path,
                        expected_size_bytes: slot.expected_size_bytes,
                        download_root: slot.download_root,
                        part_path,
                        target_path,
                        expires_at: Instant::now()
                            + Duration::from_secs(TRANSFER_UPLOAD_SLOT_TTL_SECS),
                    })
                    .await;
                    self.finish_cancellation_slot(&transfer_id).await;
                    let _ = self.events_tx.send(ServerTransferProgressEvent {
                        transfer_id,
                        peer_device_id: peer_device_id.to_string(),
                        bytes_transferred: bytes_written,
                        total_bytes: slot.expected_size_bytes,
                        is_completed: false,
                        is_cancelled: false,
                        is_paused: true,
                        resumable: true,
                        is_error: false,
                        error_message: Some("Interrupted — ready to resume".into()),
                        saved_path: None,
                        saved_file_name: None,
                        sha256_hex: None,
                    });
                    return (
                        StatusCode::CONFLICT,
                        Json(json!({
                            "resumable": true,
                            "bytesReceived": bytes_written,
                            "error": "Upload stream interrupted; partial file preserved for resume."
                        })),
                    )
                        .into_response();
                }
                drop(writer);
                let _ = tokio::fs::remove_file(&part_path).await;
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
                let _ = tokio::fs::remove_file(&part_path).await;
                self.finish_cancellation_slot(&transfer_id).await;
                let _ = self.events_tx.send(ServerTransferProgressEvent {
                    transfer_id,
                    peer_device_id: peer_device_id.to_string(),
                    bytes_transferred: bytes_written,
                    total_bytes: slot.expected_size_bytes,
                    is_completed: false,
                    is_cancelled: true,
                    is_paused: false,
                    resumable: false,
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
                let _ = tokio::fs::remove_file(&part_path).await;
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
                if slot.resumable && bytes_written > 0 && bytes_written < slot.expected_size_bytes {
                    let _ = writer.flush().await;
                    drop(writer);
                    self.save_resumable_part(ResumablePartRecord {
                        transfer_id: transfer_id.clone(),
                        peer_device_id: peer_device_id.to_string(),
                        file_name: resolved_file_name,
                        relative_path: slot.relative_path,
                        expected_size_bytes: slot.expected_size_bytes,
                        download_root: slot.download_root,
                        part_path,
                        target_path,
                        expires_at: Instant::now()
                            + Duration::from_secs(TRANSFER_UPLOAD_SLOT_TTL_SECS),
                    })
                    .await;
                    self.finish_cancellation_slot(&transfer_id).await;
                    let msg = format!("Interrupted — ready to resume ({err})");
                    let _ = self.events_tx.send(ServerTransferProgressEvent {
                        transfer_id,
                        peer_device_id: peer_device_id.to_string(),
                        bytes_transferred: bytes_written,
                        total_bytes: slot.expected_size_bytes,
                        is_completed: false,
                        is_cancelled: false,
                        is_paused: true,
                        resumable: true,
                        is_error: false,
                        error_message: Some(msg.clone()),
                        saved_path: None,
                        saved_file_name: None,
                        sha256_hex: None,
                    });
                    return (
                        StatusCode::CONFLICT,
                        Json(json!({
                            "resumable": true,
                            "bytesReceived": bytes_written,
                            "error": msg,
                        })),
                    )
                        .into_response();
                }
                drop(writer);
                let _ = tokio::fs::remove_file(&part_path).await;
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
                let _ = tokio::fs::remove_file(&part_path).await;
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
        ticket: AxumPath<String>,
    ) -> Response {
        self.handle_download_with_headers(peer_device_id, ticket, HeaderMap::new())
            .await
    }

    /// Extended download handler supporting RFC 9110 `Range: bytes=<start>-` for
    /// resumable downloads (`206 Partial Content`).
    pub async fn handle_download_with_headers(
        &self,
        peer_device_id: &str,
        AxumPath(ticket): AxumPath<String>,
        headers: HeaderMap,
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

        let mut file = match tokio::fs::File::open(&entry.source_path).await {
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
        let range_start = headers
            .get(header::RANGE)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| parse_simple_start_range(s, total_bytes));
        let (status, start_offset) = match range_start {
            Some(Ok(offset)) => {
                if let Err(err) = file.seek(SeekFrom::Start(offset)).await {
                    self.finish_cancellation_slot(&entry.transfer_id).await;
                    return json_error(
                        StatusCode::INTERNAL_SERVER_ERROR,
                        &format!("Failed to seek source file: {err}"),
                    );
                }
                (StatusCode::PARTIAL_CONTENT, offset)
            }
            Some(Err(())) => {
                self.finish_cancellation_slot(&entry.transfer_id).await;
                return Response::builder()
                    .status(StatusCode::RANGE_NOT_SATISFIABLE)
                    .header(header::CONTENT_RANGE, format!("bytes */{total_bytes}"))
                    .body(Body::empty())
                    .unwrap_or_else(|_| StatusCode::RANGE_NOT_SATISFIABLE.into_response());
            }
            None => (StatusCode::OK, 0),
        };

        let remaining_bytes = total_bytes.saturating_sub(start_offset);
        let transfer_id = entry.transfer_id.clone();
        let peer_id = peer_device_id.to_string();
        let cancel_token = entry.cancel_token.clone();
        let events_tx = self.events_tx.clone();
        let reader_stream = ReaderStream::with_capacity(file, DOWNLOAD_CHUNK_BYTES);

        let tracked_stream = async_stream_body(
            reader_stream,
            transfer_id,
            peer_id,
            start_offset,
            total_bytes,
            cancel_token,
            events_tx,
        );

        let safe_header_name = entry.file_name.replace(['"', '\r', '\n', '\\'], "_");
        let disposition = format!("attachment; filename=\"{safe_header_name}\"");

        let mut builder = Response::builder()
            .status(status)
            .header(header::CONTENT_TYPE, entry.mime_type)
            .header(header::CONTENT_LENGTH, remaining_bytes.to_string())
            .header(header::ACCEPT_RANGES, "bytes")
            .header(header::CONTENT_DISPOSITION, disposition)
            .header(header::CACHE_CONTROL, "no-store");
        if status == StatusCode::PARTIAL_CONTENT {
            let end = total_bytes.saturating_sub(1);
            builder = builder.header(
                header::CONTENT_RANGE,
                format!("bytes {start_offset}-{end}/{total_bytes}"),
            );
        }

        match builder.body(Body::from_stream(tracked_stream)) {
            Ok(res) => res,
            Err(err) => json_error(
                StatusCode::INTERNAL_SERVER_ERROR,
                &format!("Failed to build download response: {err}"),
            ),
        }
    }

    async fn save_resumable_part(&self, rec: ResumablePartRecord) {
        let mut guard = self.inner.lock().await;
        purge_expired_locked(&mut guard);
        guard.resumable_parts.insert(rec.transfer_id.clone(), rec);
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
            is_paused: false,
            resumable: false,
            is_error: true,
            error_message: Some(message.to_string()),
            saved_path: None,
            saved_file_name: None,
            sha256_hex: None,
        });
    }
}

struct DownloadStreamDropGuard {
    transfer_id: String,
    peer_device_id: String,
    total_bytes: u64,
    bytes_sent: Arc<AtomicU64>,
    finished_cleanly: Arc<AtomicBool>,
    events_tx: broadcast::Sender<ServerTransferProgressEvent>,
}

impl Drop for DownloadStreamDropGuard {
    fn drop(&mut self) {
        if self.finished_cleanly.load(Ordering::Relaxed) {
            return;
        }
        let sent = self.bytes_sent.load(Ordering::Relaxed);
        if sent > 0 && sent < self.total_bytes {
            let _ = self.events_tx.send(ServerTransferProgressEvent {
                transfer_id: self.transfer_id.clone(),
                peer_device_id: self.peer_device_id.clone(),
                bytes_transferred: sent,
                total_bytes: self.total_bytes,
                is_completed: false,
                is_cancelled: false,
                is_paused: true,
                resumable: true,
                is_error: false,
                error_message: Some("Interrupted — ready to resume".into()),
                saved_path: None,
                saved_file_name: None,
                sha256_hex: None,
            });
        }
    }
}

fn async_stream_body(
    reader_stream: ReaderStream<tokio::fs::File>,
    transfer_id: String,
    peer_device_id: String,
    initial_offset: u64,
    total_bytes: u64,
    cancel_token: CancellationToken,
    events_tx: broadcast::Sender<ServerTransferProgressEvent>,
) -> impl futures_util::Stream<Item = AppResult<axum::body::Bytes>> + Send + 'static {
    let shared_bytes = Arc::new(AtomicU64::new(initial_offset));
    let finished_cleanly = Arc::new(AtomicBool::new(false));
    let drop_guard = Arc::new(DownloadStreamDropGuard {
        transfer_id: transfer_id.clone(),
        peer_device_id: peer_device_id.clone(),
        total_bytes,
        bytes_sent: Arc::clone(&shared_bytes),
        finished_cleanly: Arc::clone(&finished_cleanly),
        events_tx: events_tx.clone(),
    });

    futures_util::stream::unfold(
        (
            Some(reader_stream),
            initial_offset,
            Instant::now() - PROGRESS_THROTTLE,
            false,
            shared_bytes,
            finished_cleanly,
            drop_guard,
        ),
        move |(
            maybe_stream,
            mut bytes_sent,
            mut last_emit,
            finished,
            shared_bytes,
            finished_cleanly,
            drop_guard,
        )| {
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
                        finished_cleanly.store(true, Ordering::Relaxed);
                        let _ = events_tx.send(ServerTransferProgressEvent {
                            transfer_id,
                            peer_device_id,
                            bytes_transferred: bytes_sent,
                            total_bytes,
                            is_completed: false,
                            is_cancelled: true,
                            is_paused: false,
                            resumable: false,
                            is_error: false,
                            error_message: Some("Cancelled".into()),
                            saved_path: None,
                            saved_file_name: None,
                            sha256_hex: None,
                        });
                        Some((
                            Err(AppError::Network("Transfer cancelled.".into())),
                            (
                                None,
                                bytes_sent,
                                last_emit,
                                true,
                                shared_bytes,
                                finished_cleanly,
                                drop_guard,
                            ),
                        ))
                    }
                    next_item = stream.next() => {
                        match next_item {
                            Some(Ok(chunk)) => {
                                bytes_sent = bytes_sent.saturating_add(
                                    u64::try_from(chunk.len()).unwrap_or(0),
                                );
                                shared_bytes.store(bytes_sent, Ordering::Relaxed);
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
                                        is_paused: false,
                                        resumable: false,
                                        is_error: false,
                                        error_message: None,
                                        saved_path: None,
                                        saved_file_name: None,
                                        sha256_hex: None,
                                    });
                                }
                                Some((
                                    Ok(chunk),
                                    (
                                        Some(stream),
                                        bytes_sent,
                                        last_emit,
                                        false,
                                        shared_bytes,
                                        finished_cleanly,
                                        drop_guard,
                                    ),
                                ))
                            }
                            Some(Err(err)) => {
                                finished_cleanly.store(true, Ordering::Relaxed);
                                let msg = format!("Read error: {err}");
                                let _ = events_tx.send(ServerTransferProgressEvent {
                                    transfer_id,
                                    peer_device_id,
                                    bytes_transferred: bytes_sent,
                                    total_bytes,
                                    is_completed: false,
                                    is_cancelled: false,
                                    is_paused: false,
                                    resumable: false,
                                    is_error: true,
                                    error_message: Some(msg.clone()),
                                    saved_path: None,
                                    saved_file_name: None,
                                    sha256_hex: None,
                                });
                                Some((
                                    Err(AppError::Storage(msg)),
                                    (
                                        None,
                                        bytes_sent,
                                        last_emit,
                                        true,
                                        shared_bytes,
                                        finished_cleanly,
                                        drop_guard,
                                    ),
                                ))
                            }
                            None => {
                                finished_cleanly.store(true, Ordering::Relaxed);
                                let _ = events_tx.send(ServerTransferProgressEvent {
                                    transfer_id,
                                    peer_device_id,
                                    bytes_transferred: bytes_sent,
                                    total_bytes,
                                    is_completed: true,
                                    is_cancelled: false,
                                    is_paused: false,
                                    resumable: false,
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

fn parse_simple_start_range(raw: &str, total_bytes: u64) -> Option<Result<u64, ()>> {
    let rest = raw.trim().strip_prefix("bytes=")?;
    let (start_str, end_str) = rest.split_once('-')?;
    if !end_str.trim().is_empty() {
        return None;
    }
    let start = start_str.trim().parse::<u64>().ok()?;
    if start >= total_bytes {
        return Some(Err(()));
    }
    Some(Ok(start))
}

async fn compute_file_sha256(path: &PathBuf) -> std::io::Result<String> {
    let mut file = tokio::fs::File::open(path).await?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; STREAM_IO_BUFFER_BYTES];
    loop {
        let n = file.read(&mut buf).await?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex::encode(hasher.finalize()))
}

fn purge_expired_locked(inner: &mut BridgeInner) {
    let now = Instant::now();
    inner.upload_slots.retain(|_, slot| slot.expires_at > now);
    inner.resumable_parts.retain(|_, rec| rec.expires_at > now);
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
