use std::collections::HashMap;
use std::io::SeekFrom;
use std::path::Path;
use std::sync::{Arc, Mutex as StdMutex, RwLock as StdRwLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::body::{Body, Bytes};
use axum::extract::Query;
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::io::{AsyncReadExt, AsyncSeekExt};
use tokio::sync::{broadcast, RwLock};
use tokio_util::io::ReaderStream;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::platform::file_transfer_win::infer_mime_type_from_name;
use crate::core::protocol::constants::MAX_BROWSE_ENTRIES;
use crate::core::security::path_sanitizer::resolve_pinned_relative_path;
use crate::domain::entities::{ActiveStreamSession, PinnedMediaRoot};

const STREAM_CHUNK_BYTES: usize = 64 * 1024;
const SESSION_NOTIFY_THROTTLE: Duration = Duration::from_millis(400);

/// Parsed single byte range per RFC 9110 (`Range: bytes=start-end`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ByteRangeParse {
    Full,
    Partial { start: u64, end: u64 },
    Unsatisfiable,
}

/// Parses an HTTP `Range` header value against `total_size`.
///
/// - Single byte ranges (`bytes=start-end`, `bytes=start-`, `bytes=-suffix`)
///   return `Partial` (clamped at EOF) or `Unsatisfiable`.
/// - Missing, non-`bytes=`, malformed, or multi-range headers fall back safely
///   to `Full`.
pub fn parse_byte_range(header_val: &str, total_size: u64) -> ByteRangeParse {
    let trimmed = header_val.trim();
    let Some(spec) = trimmed
        .strip_prefix("bytes=")
        .or_else(|| trimmed.strip_prefix("BYTES="))
    else {
        return ByteRangeParse::Full;
    };
    let spec = spec.trim();
    if spec.is_empty() || spec.contains(',') {
        return ByteRangeParse::Full;
    }
    let Some((start_str, end_str)) = spec.split_once('-') else {
        return ByteRangeParse::Full;
    };
    let start_str = start_str.trim();
    let end_str = end_str.trim();

    if total_size == 0 {
        return ByteRangeParse::Unsatisfiable;
    }

    if start_str.is_empty() {
        // Suffix range: bytes=-N
        let Ok(suffix_len) = end_str.parse::<u64>() else {
            return ByteRangeParse::Full;
        };
        if suffix_len == 0 {
            return ByteRangeParse::Unsatisfiable;
        }
        let start = total_size.saturating_sub(suffix_len);
        return ByteRangeParse::Partial {
            start,
            end: total_size - 1,
        };
    }

    let Ok(start) = start_str.parse::<u64>() else {
        return ByteRangeParse::Full;
    };
    if start >= total_size {
        return ByteRangeParse::Unsatisfiable;
    }

    if end_str.is_empty() {
        return ByteRangeParse::Partial {
            start,
            end: total_size - 1,
        };
    }

    let Ok(raw_end) = end_str.parse::<u64>() else {
        return ByteRangeParse::Full;
    };
    if raw_end < start {
        return ByteRangeParse::Unsatisfiable;
    }
    let end = raw_end.min(total_size - 1);
    ByteRangeParse::Partial { start, end }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BrowseQuery {
    pub root_id: String,
    #[serde(default)]
    pub path: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamFileQuery {
    pub root_id: String,
    pub path: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct BrowseEntryDto {
    name: String,
    relative_path: String,
    is_dir: bool,
    size_bytes: u64,
    mime_type: String,
    is_streamable_media: bool,
    modified_at_ms: i64,
}

struct ActiveStreamEntry {
    session: ActiveStreamSession,
    cancel: CancellationToken,
}

type PeerNameResolver = Arc<dyn Fn(&str) -> Option<String> + Send + Sync>;

/// Zero-copy authenticated `HTTP 206 Partial Content` media stream & file
/// browser bridge mounted behind `auth_middleware` on `HttpsWssServer`.
pub struct MediaStreamBridge {
    roots: RwLock<Vec<PinnedMediaRoot>>,
    active_sessions: Arc<StdMutex<HashMap<String, ActiveStreamEntry>>>,
    events_tx: broadcast::Sender<()>,
    peer_name_resolver: StdRwLock<Option<PeerNameResolver>>,
}

impl Default for MediaStreamBridge {
    fn default() -> Self {
        Self::new()
    }
}

impl MediaStreamBridge {
    pub fn new() -> Self {
        let (events_tx, _) = broadcast::channel(64);
        Self {
            roots: RwLock::new(Vec::new()),
            active_sessions: Arc::new(StdMutex::new(HashMap::new())),
            events_tx,
            peer_name_resolver: StdRwLock::new(None),
        }
    }

    pub fn set_peer_name_resolver(&self, resolver: PeerNameResolver) {
        if let Ok(mut guard) = self.peer_name_resolver.write() {
            *guard = Some(resolver);
        }
    }

    pub async fn set_roots(&self, roots: Vec<PinnedMediaRoot>) {
        *self.roots.write().await = roots;
        let _ = self.events_tx.send(());
    }

    pub fn subscribe_changes(&self) -> broadcast::Receiver<()> {
        self.events_tx.subscribe()
    }

    pub fn active_sessions_snapshot(&self) -> Vec<ActiveStreamSession> {
        let Ok(guard) = self.active_sessions.lock() else {
            return Vec::new();
        };
        let mut list: Vec<ActiveStreamSession> =
            guard.values().map(|e| e.session.clone()).collect();
        list.sort_by_key(|a| std::cmp::Reverse(a.started_at_ms));
        list
    }

    pub fn stop_session(&self, session_id: &str) -> bool {
        let removed = {
            let Ok(mut guard) = self.active_sessions.lock() else {
                return false;
            };
            guard.remove(session_id)
        };
        if let Some(entry) = removed {
            entry.cancel.cancel();
            let _ = self.events_tx.send(());
            return true;
        }
        false
    }

    pub fn stop_sessions_for_peer(&self, peer_device_id: &str) {
        let to_cancel: Vec<CancellationToken> = {
            let Ok(mut guard) = self.active_sessions.lock() else {
                return;
            };
            let ids: Vec<String> = guard
                .iter()
                .filter(|(_, e)| e.session.peer_device_id == peer_device_id)
                .map(|(k, _)| k.clone())
                .collect();
            ids.into_iter()
                .filter_map(|id| guard.remove(&id).map(|e| e.cancel))
                .collect()
        };
        if !to_cancel.is_empty() {
            for tok in to_cancel {
                tok.cancel();
            }
            let _ = self.events_tx.send(());
        }
    }

    /// `GET /api/v1/stream/roots` — exposes enabled root IDs & labels only
    /// (never leaks raw Windows filesystem paths).
    pub async fn handle_list_roots(&self) -> Response {
        let roots: Vec<Value> = self
            .roots
            .read()
            .await
            .iter()
            .filter(|r| r.enabled)
            .map(|r| {
                json!({
                    "id": r.id,
                    "label": r.label,
                    "enabled": r.enabled,
                })
            })
            .collect();
        (StatusCode::OK, Json(json!({ "roots": roots }))).into_response()
    }

    /// `GET /api/v1/stream/browse?rootId=...&path=...` — lists files/subfolders
    /// strictly inside a pinned root directory.
    pub async fn handle_browse(&self, Query(query): Query<BrowseQuery>) -> Response {
        let root_opt = self
            .roots
            .read()
            .await
            .iter()
            .find(|r| r.id == query.root_id && r.enabled)
            .cloned();
        let Some(root) = root_opt else {
            return json_error(StatusCode::NOT_FOUND, "Pinned media root not found.");
        };

        let rel_path = query.path.trim().to_string();
        let root_path_buf = Path::new(&root.path).to_path_buf();
        let rel_clone = rel_path.clone();
        let resolved = tokio::task::spawn_blocking(move || {
            resolve_pinned_relative_path(&root_path_buf, &rel_clone)
        })
        .await;

        let target_dir = match resolved {
            Ok(Ok(p)) => p,
            Ok(Err(err)) => return map_app_error(err),
            Err(e) => {
                return json_error(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    &format!("Path resolver failed: {e}"),
                )
            }
        };

        let Ok(mut entries_rd) = tokio::fs::read_dir(&target_dir).await else {
            return json_error(StatusCode::NOT_FOUND, "Directory cannot be opened.");
        };

        let prefix = normalize_rel_prefix(&rel_path);
        let mut entries = Vec::new();
        while let Ok(Some(entry)) = entries_rd.next_entry().await {
            if entries.len() >= MAX_BROWSE_ENTRIES {
                break;
            }
            let entry_path = entry.path();
            let Ok(meta) = tokio::fs::symlink_metadata(&entry_path).await else {
                continue;
            };
            if meta.file_type().is_symlink() {
                continue;
            }
            let Some(name) = entry_path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if is_hidden_or_temp(name) {
                continue;
            }
            let is_dir = meta.is_dir();
            if !is_dir && !meta.is_file() {
                continue;
            }
            let child_rel = if prefix.is_empty() {
                name.to_string()
            } else {
                format!("{prefix}/{name}")
            };
            let mime_type = if is_dir {
                "inode/directory".to_string()
            } else {
                infer_mime_type_from_name(name)
            };
            let is_streamable_media = !is_dir && is_streamable_extension(name);
            let modified_at_ms = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| i64::try_from(d.as_millis()).unwrap_or(0))
                .unwrap_or(0);

            entries.push(BrowseEntryDto {
                name: name.to_string(),
                relative_path: child_rel,
                is_dir,
                size_bytes: if is_dir { 0 } else { meta.len() },
                mime_type,
                is_streamable_media,
                modified_at_ms,
            });
        }

        entries.sort_by(|a, b| {
            b.is_dir.cmp(&a.is_dir).then_with(|| {
                a.name
                    .to_ascii_lowercase()
                    .cmp(&b.name.to_ascii_lowercase())
            })
        });

        (
            StatusCode::OK,
            Json(json!({
                "rootId": root.id,
                "rootLabel": root.label,
                "relativePath": prefix,
                "entries": entries,
            })),
        )
            .into_response()
    }

    /// `GET /api/v1/stream/file?rootId=...&path=...` — streams a pinned file with
    /// full RFC 9110 `HTTP 206 Partial Content` Range support and zero RAM buffering.
    pub async fn handle_stream_file(
        &self,
        peer_device_id: &str,
        Query(query): Query<StreamFileQuery>,
        headers: HeaderMap,
    ) -> Response {
        let root_opt = self
            .roots
            .read()
            .await
            .iter()
            .find(|r| r.id == query.root_id && r.enabled)
            .cloned();
        let Some(root) = root_opt else {
            return json_error(StatusCode::NOT_FOUND, "Pinned media root not found.");
        };

        let root_path_buf = Path::new(&root.path).to_path_buf();
        let rel_clone = query.path.trim().to_string();
        if rel_clone.is_empty() {
            return json_error(StatusCode::BAD_REQUEST, "File path is required.");
        }
        let resolved = tokio::task::spawn_blocking(move || {
            resolve_pinned_relative_path(&root_path_buf, &rel_clone)
        })
        .await;

        let target_file = match resolved {
            Ok(Ok(p)) => p,
            Ok(Err(err)) => return map_app_error(err),
            Err(e) => {
                return json_error(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    &format!("Path resolver failed: {e}"),
                )
            }
        };

        let Ok(meta) = tokio::fs::metadata(&target_file).await else {
            return json_error(StatusCode::NOT_FOUND, "File not found.");
        };
        if !meta.is_file() {
            return json_error(StatusCode::BAD_REQUEST, "Requested path is not a file.");
        }

        let total_size = meta.len();
        let file_name = target_file
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("stream.bin")
            .to_string();
        let mime_type = infer_mime_type_from_name(&file_name);

        let range_decision = headers
            .get(header::RANGE)
            .and_then(|v| v.to_str().ok())
            .map(|s| parse_byte_range(s, total_size))
            .unwrap_or(ByteRangeParse::Full);

        if range_decision == ByteRangeParse::Unsatisfiable {
            return Response::builder()
                .status(StatusCode::RANGE_NOT_SATISFIABLE)
                .header(header::ACCEPT_RANGES, "bytes")
                .header(header::CONTENT_RANGE, format!("bytes */{total_size}"))
                .body(Body::empty())
                .unwrap_or_else(|_| StatusCode::RANGE_NOT_SATISFIABLE.into_response());
        }

        let mut file = match tokio::fs::File::open(&target_file).await {
            Ok(f) => f,
            Err(e) => {
                return json_error(
                    StatusCode::NOT_FOUND,
                    &format!("Failed to open media file: {e}"),
                )
            }
        };

        let (status, start, end) = match range_decision {
            ByteRangeParse::Partial { start, end } => (StatusCode::PARTIAL_CONTENT, start, end),
            ByteRangeParse::Full => {
                let last = total_size.saturating_sub(1);
                (StatusCode::OK, 0, last)
            }
            ByteRangeParse::Unsatisfiable => unreachable!(),
        };
        let content_len = if total_size == 0 { 0 } else { end - start + 1 };

        if start > 0 {
            if let Err(e) = file.seek(SeekFrom::Start(start)).await {
                return json_error(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    &format!("Failed seeking media file: {e}"),
                );
            }
        }

        let session_id = Uuid::new_v4().to_string();
        let cancel_token = CancellationToken::new();
        let peer_name = self
            .peer_name_resolver
            .read()
            .ok()
            .and_then(|g| g.as_ref().and_then(|f| f(peer_device_id)))
            .unwrap_or_else(|| peer_device_id.to_string());
        let now_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()
            .map(|d| i64::try_from(d.as_millis()).unwrap_or(0))
            .unwrap_or(0);

        if let Ok(mut guard) = self.active_sessions.lock() {
            guard.insert(
                session_id.clone(),
                ActiveStreamEntry {
                    session: ActiveStreamSession {
                        session_id: session_id.clone(),
                        peer_device_id: peer_device_id.to_string(),
                        peer_device_name: peer_name,
                        file_name,
                        root_label: root.label,
                        byte_offset: start,
                        total_bytes: total_size,
                        speed_bytes_per_sec: 0.0,
                        started_at_ms: now_ms,
                    },
                    cancel: cancel_token.clone(),
                },
            );
        }
        let _ = self.events_tx.send(());

        let reader_stream = ReaderStream::with_capacity(file.take(content_len), STREAM_CHUNK_BYTES);
        let body_stream = tracked_range_stream(
            reader_stream,
            session_id,
            start,
            cancel_token,
            Arc::clone(&self.active_sessions),
            self.events_tx.clone(),
        );

        let mut builder = Response::builder()
            .status(status)
            .header(header::ACCEPT_RANGES, "bytes")
            .header(header::CONTENT_TYPE, mime_type)
            .header(header::CONTENT_LENGTH, content_len.to_string())
            .header(header::CACHE_CONTROL, "no-store");
        if status == StatusCode::PARTIAL_CONTENT {
            builder = builder.header(
                header::CONTENT_RANGE,
                format!("bytes {start}-{end}/{total_size}"),
            );
        }

        builder
            .body(Body::from_stream(body_stream))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
    }
}

struct SessionCleanupGuard {
    session_id: String,
    active_sessions: Arc<StdMutex<HashMap<String, ActiveStreamEntry>>>,
    events_tx: broadcast::Sender<()>,
}

impl Drop for SessionCleanupGuard {
    fn drop(&mut self) {
        let removed = self
            .active_sessions
            .lock()
            .ok()
            .and_then(|mut g| g.remove(&self.session_id))
            .is_some();
        if removed {
            let _ = self.events_tx.send(());
        }
    }
}

fn tracked_range_stream(
    reader_stream: ReaderStream<tokio::io::Take<tokio::fs::File>>,
    session_id: String,
    initial_offset: u64,
    cancel_token: CancellationToken,
    active_sessions: Arc<StdMutex<HashMap<String, ActiveStreamEntry>>>,
    events_tx: broadcast::Sender<()>,
) -> impl futures_util::Stream<Item = AppResult<Bytes>> + Send + 'static {
    let cleanup = Arc::new(SessionCleanupGuard {
        session_id: session_id.clone(),
        active_sessions: Arc::clone(&active_sessions),
        events_tx: events_tx.clone(),
    });
    let state = (
        Some(reader_stream),
        initial_offset,
        0u64,
        Instant::now(),
        Instant::now(),
        cleanup,
    );
    futures_util::stream::unfold(
        state,
        move |(maybe_stream, mut offset, mut window_bytes, mut last_emit, start_at, guard)| {
            let session_id = session_id.clone();
            let cancel_token = cancel_token.clone();
            let active_sessions = Arc::clone(&active_sessions);
            let events_tx = events_tx.clone();
            async move {
                let mut stream = maybe_stream?;
                tokio::select! {
                    _ = cancel_token.cancelled() => {
                        Some((
                            Err(AppError::Network("Stream stopped by host.".into())),
                            (None, offset, window_bytes, last_emit, start_at, guard),
                        ))
                    }
                    item = stream.next() => {
                        match item {
                            Some(Ok(chunk)) => {
                                let len = u64::try_from(chunk.len()).unwrap_or(0);
                                offset = offset.saturating_add(len);
                                window_bytes = window_bytes.saturating_add(len);
                                if last_emit.elapsed() >= SESSION_NOTIFY_THROTTLE {
                                    let elapsed_s = start_at.elapsed().as_secs_f64().max(0.001);
                                    let speed = (window_bytes as f64) / elapsed_s;
                                    last_emit = Instant::now();
                                    if let Ok(mut map) = active_sessions.lock() {
                                        if let Some(entry) = map.get_mut(&session_id) {
                                            entry.session.byte_offset = offset;
                                            entry.session.speed_bytes_per_sec = speed;
                                        }
                                    }
                                    let _ = events_tx.send(());
                                }
                                Some((Ok(chunk), (Some(stream), offset, window_bytes, last_emit, start_at, guard)))
                            }
                            Some(Err(err)) => Some((
                                Err(AppError::Storage(format!("Stream read error: {err}"))),
                                (None, offset, window_bytes, last_emit, start_at, guard),
                            )),
                            None => None,
                        }
                    }
                }
            }
        },
    )
}

fn normalize_rel_prefix(raw: &str) -> String {
    raw.split(['/', '\\'])
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("/")
}

fn is_hidden_or_temp(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    lower.starts_with('.')
        || lower.starts_with("~$")
        || lower.ends_with(".lanbeam.part")
        || lower.ends_with(".tmp")
        || lower.ends_with(".part")
        || lower.ends_with(".crdownload")
}

fn is_streamable_extension(name: &str) -> bool {
    let ext = Path::new(name)
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    matches!(
        ext.as_str(),
        "mp4"
            | "m4v"
            | "mkv"
            | "webm"
            | "mov"
            | "avi"
            | "mp3"
            | "flac"
            | "wav"
            | "m4a"
            | "aac"
            | "ogg"
    )
}

fn map_app_error(err: AppError) -> Response {
    let status = match &err {
        AppError::Validation(_) => StatusCode::BAD_REQUEST,
        AppError::Auth(_) => StatusCode::FORBIDDEN,
        AppError::NotFound(_) => StatusCode::NOT_FOUND,
        _ => StatusCode::INTERNAL_SERVER_ERROR,
    };
    json_error(status, &err.to_string())
}

fn json_error(status: StatusCode, message: &str) -> Response {
    (status, Json(json!({ "error": message }))).into_response()
}
