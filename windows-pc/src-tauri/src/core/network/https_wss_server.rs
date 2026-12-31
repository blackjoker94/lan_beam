use std::collections::{HashMap, HashSet};
use std::fmt;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use axum::body::{Body, Bytes};
use axum::extract::ws::{CloseFrame, Message, WebSocket, WebSocketUpgrade};
use axum::extract::{ConnectInfo, DefaultBodyLimit, Path as AxumPath, Query, Request, State};
use axum::http::{HeaderMap, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Extension, Json, Router};
use axum_server::tls_rustls::RustlsConfig;
use axum_server::Handle;
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::{json, Map, Value};
use tokio::sync::{mpsc, Mutex, RwLock};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::capture_routes::{
    CaptureBridge, MicChunkQuery, PeekQuery, ScreenshotQuery,
};
use crate::core::network::clipboard_routes::{ClipboardImageBridge, ClipboardImageQuery};
use crate::core::network::file_stream_routes::{FileTransferBridge, UploadQuery};
use crate::core::network::media_stream_routes::{BrowseQuery, MediaStreamBridge, StreamFileQuery};
use crate::core::protocol::constants::{
    is_valid_port, is_valid_sha256_hex, supported_capabilities_vec, BEARER_PREFIX,
    DEFAULT_HTTPS_PORT, EVENT_SESSION_ACK, EVENT_SESSION_HELLO, EVENT_SESSION_UNPAIR,
    EVENT_SYSTEM_PING, EVENT_SYSTEM_PONG, HEADER_AUTHORIZATION, HEADER_DEVICE_ID,
    MAX_CAM_FRAME_BYTES, MAX_CLIPBOARD_IMAGE_BYTES, MAX_MIC_HTTP_CHUNK_BYTES, MAX_PAIR_BODY_BYTES,
    MAX_WS_FRAME_BYTES, PAIRING_MAX_ATTEMPTS, PAIRING_SESSION_TTL_SECS, PROTOCOL_VERSION,
    ROUTE_AUDIO_LISTEN, ROUTE_CAPTURE_CAM_FRAME, ROUTE_CAPTURE_DISPLAYS, ROUTE_CAPTURE_MIC_CHUNK,
    ROUTE_CAPTURE_PEEK, ROUTE_CAPTURE_SCREENSHOT, ROUTE_CLIPBOARD_IMAGE,
    ROUTE_CLIPBOARD_IMAGE_CURRENT, ROUTE_CLIPBOARD_IMAGE_PATTERN, ROUTE_FILES_DOWNLOAD_PATTERN,
    ROUTE_FILES_UPLOAD, ROUTE_INFO, ROUTE_PAIR_COMPLETE, ROUTE_PING, ROUTE_STREAM_BROWSE,
    ROUTE_STREAM_FILE, ROUTE_STREAM_ROOTS, ROUTE_UNPAIR, ROUTE_WS,
};
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::cert_service::{build_tls13_server_config, DeviceIdentityMaterial};
use crate::core::security::hmac_verifier::{
    constant_time_eq, generate_auth_token, generate_nonce, generate_pin, verify_pairing_proof,
};
use crate::domain::entities::StoredTrustedDevice;

/// Clock abstraction enabling deterministic pairing TTL testing.
pub trait Clock: Send + Sync {
    fn now_ms(&self) -> i64;
}

#[derive(Debug, Default)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now_ms(&self) -> i64 {
        let dur = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        i64::try_from(dur.as_millis()).unwrap_or(0)
    }
}

/// Active ephemeral pairing session held strictly in memory.
#[derive(Clone)]
pub struct ServerPairingSessionState {
    pub pin: String,
    pub nonce: String,
    pub expires_at_ms: i64,
    pub failed_attempts: u32,
    pub max_attempts: u32,
    pub is_locked: bool,
    pub is_open: bool,
}

impl fmt::Debug for ServerPairingSessionState {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ServerPairingSessionState")
            .field("pin", &"[REDACTED]")
            .field("nonce", &"[REDACTED]")
            .field("expires_at_ms", &self.expires_at_ms)
            .field("failed_attempts", &self.failed_attempts)
            .field("max_attempts", &self.max_attempts)
            .field("is_locked", &self.is_locked)
            .field("is_open", &self.is_open)
            .finish()
    }
}

impl ServerPairingSessionState {
    pub fn is_valid(&self, now_ms: i64) -> bool {
        self.is_open && !self.is_locked && now_ms <= self.expires_at_ms
    }
}

/// Server event callbacks bridged into `HubService`.
pub trait ServerCallbacks: Send + Sync {
    fn lookup_client_auth(&self, device_id: &str) -> Option<String>;
    fn on_client_paired(&self, credential: StoredTrustedDevice) -> AppResult<()>;
    fn on_client_revoked(&self, device_id: &str) -> AppResult<()>;
    fn on_pairing_session_changed(&self, session: Option<ServerPairingSessionState>);
    fn on_connected_clients_changed(&self, client_ids: HashSet<String>);
    fn on_incoming_envelope(&self, _peer_device_id: String, _envelope: WireEnvelope) {}
}

#[derive(Clone)]
struct ServerState {
    identity: DeviceIdentityMaterial,
    device_name: String,
    platform: String,
    capabilities: Vec<String>,
    mac_address: Option<String>,
    bound_port: Arc<RwLock<u16>>,
    pairing_session: Arc<RwLock<Option<ServerPairingSessionState>>>,
    pairing_ttl_ms: i64,
    max_pairing_attempts: u32,
    clock: Arc<dyn Clock>,
    callbacks: Arc<dyn ServerCallbacks>,
    sockets: Arc<Mutex<HashMap<String, mpsc::UnboundedSender<SocketControl>>>>,
    outbound_sockets: Arc<Mutex<HashMap<String, mpsc::UnboundedSender<String>>>>,
    file_transfer_bridge: Arc<RwLock<Option<Arc<FileTransferBridge>>>>,
    media_stream_bridge: Arc<RwLock<Option<Arc<MediaStreamBridge>>>>,
    capture_bridge: Arc<RwLock<Option<Arc<CaptureBridge>>>>,
    clipboard_image_bridge: Arc<RwLock<Option<Arc<ClipboardImageBridge>>>>,
}

enum SocketControl {
    Text(String),
    Close { code: u16, reason: String },
}

#[derive(Clone)]
struct AuthenticatedDeviceId(String);

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PairCompleteRequest {
    client_device_id: Option<String>,
    client_device_name: Option<String>,
    client_platform: Option<String>,
    client_cert_fp: Option<String>,
    client_https_port: Option<u16>,
    hmac_proof: Option<String>,
    capabilities: Option<Vec<String>>,
}

/// Embedded Axum + Rustls TLS 1.3 HTTPS/WSS server (`:45821` default, `:0` for tests).
pub struct HttpsWssServer {
    state: ServerState,
    handle: Handle,
}

impl HttpsWssServer {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        identity: DeviceIdentityMaterial,
        device_name: String,
        platform: String,
        mac_address: Option<String>,
        pairing_ttl_secs: u64,
        max_pairing_attempts: u32,
        clock: Arc<dyn Clock>,
        callbacks: Arc<dyn ServerCallbacks>,
    ) -> Self {
        Self {
            state: ServerState {
                identity,
                device_name,
                platform,
                capabilities: supported_capabilities_vec(),
                mac_address,
                bound_port: Arc::new(RwLock::new(0)),
                pairing_session: Arc::new(RwLock::new(None)),
                pairing_ttl_ms: i64::try_from(pairing_ttl_secs.saturating_mul(1000))
                    .unwrap_or(120_000),
                max_pairing_attempts,
                clock,
                callbacks,
                sockets: Arc::new(Mutex::new(HashMap::new())),
                outbound_sockets: Arc::new(Mutex::new(HashMap::new())),
                file_transfer_bridge: Arc::new(RwLock::new(None)),
                media_stream_bridge: Arc::new(RwLock::new(None)),
                capture_bridge: Arc::new(RwLock::new(None)),
                clipboard_image_bridge: Arc::new(RwLock::new(None)),
            },
            handle: Handle::new(),
        }
    }

    pub async fn set_file_transfer_bridge(&self, bridge: Arc<FileTransferBridge>) {
        *self.state.file_transfer_bridge.write().await = Some(bridge);
    }

    pub async fn set_media_stream_bridge(&self, bridge: Arc<MediaStreamBridge>) {
        *self.state.media_stream_bridge.write().await = Some(bridge);
    }

    pub async fn set_capture_bridge(&self, bridge: Arc<CaptureBridge>) {
        *self.state.capture_bridge.write().await = Some(bridge);
    }

    pub async fn set_clipboard_image_bridge(&self, bridge: Arc<ClipboardImageBridge>) {
        *self.state.clipboard_image_bridge.write().await = Some(bridge);
    }

    pub fn with_defaults(
        identity: DeviceIdentityMaterial,
        device_name: String,
        mac_address: Option<String>,
        callbacks: Arc<dyn ServerCallbacks>,
    ) -> Self {
        Self::new(
            identity,
            device_name,
            "windows".to_string(),
            mac_address,
            PAIRING_SESSION_TTL_SECS,
            PAIRING_MAX_ATTEMPTS,
            Arc::new(SystemClock),
            callbacks,
        )
    }

    /// Starts the TLS 1.3 HTTPS/WSS server and returns the actual bound port
    /// (supports `port = 0` for deterministic loopback tests).
    pub async fn start(
        &self,
        bind_addr: SocketAddr,
        cancel_token: CancellationToken,
    ) -> AppResult<u16> {
        let server_config = build_tls13_server_config(&self.state.identity)?;
        let rustls_config = RustlsConfig::from_config(server_config);

        let protected_routes = Router::new()
            .route(ROUTE_PING, get(handle_ping))
            .route(ROUTE_UNPAIR, post(handle_unpair))
            .route(ROUTE_WS, get(handle_ws_upgrade))
            .route(
                ROUTE_FILES_UPLOAD,
                post(handle_file_upload).layer(DefaultBodyLimit::disable()),
            )
            .route(ROUTE_FILES_DOWNLOAD_PATTERN, get(handle_file_download))
            .route(ROUTE_STREAM_ROOTS, get(handle_stream_roots))
            .route(ROUTE_STREAM_BROWSE, get(handle_stream_browse))
            .route(ROUTE_STREAM_FILE, get(handle_stream_file))
            .route(ROUTE_CAPTURE_DISPLAYS, get(handle_capture_displays))
            .route(ROUTE_CAPTURE_SCREENSHOT, get(handle_capture_screenshot))
            .route(ROUTE_CAPTURE_PEEK, get(handle_capture_peek))
            .route(ROUTE_AUDIO_LISTEN, get(handle_audio_listen))
            .route(
                ROUTE_CLIPBOARD_IMAGE,
                post(handle_clipboard_image_upload)
                    .layer(DefaultBodyLimit::max(MAX_CLIPBOARD_IMAGE_BYTES)),
            )
            .route(
                ROUTE_CLIPBOARD_IMAGE_CURRENT,
                get(handle_clipboard_image_current),
            )
            .route(
                ROUTE_CLIPBOARD_IMAGE_PATTERN,
                get(handle_clipboard_image_cached),
            )
            .route(
                ROUTE_CAPTURE_CAM_FRAME,
                post(handle_capture_cam_frame).layer(DefaultBodyLimit::max(MAX_CAM_FRAME_BYTES)),
            )
            .route(
                ROUTE_CAPTURE_MIC_CHUNK,
                post(handle_capture_mic_chunk)
                    .layer(DefaultBodyLimit::max(MAX_MIC_HTTP_CHUNK_BYTES)),
            )
            .route_layer(middleware::from_fn_with_state(
                self.state.clone(),
                auth_middleware,
            ));

        let app = Router::new()
            .route(ROUTE_INFO, get(handle_info))
            .route(
                ROUTE_PAIR_COMPLETE,
                post(handle_pair_complete).layer(DefaultBodyLimit::max(MAX_PAIR_BODY_BYTES)),
            )
            .merge(protected_routes)
            .with_state(self.state.clone());

        let handle = self.handle.clone();
        let shutdown_handle = self.handle.clone();
        let shutdown_sockets = Arc::clone(&self.state.sockets);
        let shutdown_outbound = Arc::clone(&self.state.outbound_sockets);
        let shutdown_callbacks = Arc::clone(&self.state.callbacks);

        tokio::spawn(async move {
            cancel_token.cancelled().await;
            let mut guard = shutdown_sockets.lock().await;
            for (_, tx) in guard.drain() {
                let _ = tx.send(SocketControl::Close {
                    code: 1001,
                    reason: "Server shutting down".to_string(),
                });
            }
            drop(guard);
            shutdown_outbound.lock().await.clear();
            shutdown_callbacks.on_connected_clients_changed(HashSet::new());
            shutdown_handle.graceful_shutdown(Some(std::time::Duration::from_secs(2)));
        });

        let serve_handle = handle.clone();
        tokio::spawn(async move {
            let _ = axum_server::bind_rustls(bind_addr, rustls_config)
                .handle(serve_handle)
                .serve(app.into_make_service_with_connect_info::<SocketAddr>())
                .await;
        });

        let listening = handle
            .listening()
            .await
            .ok_or_else(|| AppError::Network("TLS server failed to bind port.".to_string()))?;
        let port = listening.port();
        *self.state.bound_port.write().await = port;
        Ok(port)
    }

    pub async fn bound_port(&self) -> u16 {
        *self.state.bound_port.read().await
    }

    pub async fn open_pairing_session(&self) -> ServerPairingSessionState {
        let now_ms = self.state.clock.now_ms();
        let session = ServerPairingSessionState {
            pin: generate_pin(),
            nonce: generate_nonce(24),
            expires_at_ms: now_ms.saturating_add(self.state.pairing_ttl_ms),
            failed_attempts: 0,
            max_attempts: self.state.max_pairing_attempts,
            is_locked: false,
            is_open: true,
        };
        *self.state.pairing_session.write().await = Some(session.clone());
        self.state
            .callbacks
            .on_pairing_session_changed(Some(session.clone()));
        session
    }

    pub async fn close_pairing_session(&self) {
        *self.state.pairing_session.write().await = None;
        self.state.callbacks.on_pairing_session_changed(None);
    }

    pub async fn current_pairing_session(&self) -> Option<ServerPairingSessionState> {
        self.state.pairing_session.read().await.clone()
    }

    pub async fn connected_client_ids(&self) -> HashSet<String> {
        union_connected_ids(&self.state).await
    }

    /// Registers an outbound PC↔PC WSS client channel so `send_to_client` and
    /// `broadcast_to_connected_clients` seamlessly address it alongside inbound peers.
    pub async fn attach_outbound_peer(&self, device_id: String, tx: mpsc::UnboundedSender<String>) {
        self.state
            .outbound_sockets
            .lock()
            .await
            .insert(device_id, tx);
        let union = self.connected_client_ids().await;
        self.state.callbacks.on_connected_clients_changed(union);
    }

    /// Removes an outbound PC↔PC WSS client channel when disconnected or revoked.
    pub async fn detach_outbound_peer(&self, device_id: &str) {
        let removed = self
            .state
            .outbound_sockets
            .lock()
            .await
            .remove(device_id)
            .is_some();
        if removed {
            let union = self.connected_client_ids().await;
            self.state.callbacks.on_connected_clients_changed(union);
        }
    }

    /// Sends a control envelope to a specific connected peer (inbound or outbound).
    pub async fn send_to_client(&self, device_id: &str, envelope: &WireEnvelope) -> bool {
        let Ok(encoded) = envelope.encode() else {
            return false;
        };
        if let Some(tx) = self.state.sockets.lock().await.get(device_id).cloned() {
            if tx.send(SocketControl::Text(encoded.clone())).is_ok() {
                return true;
            }
        }
        if let Some(tx) = self
            .state
            .outbound_sockets
            .lock()
            .await
            .get(device_id)
            .cloned()
        {
            return tx.send(encoded).is_ok();
        }
        false
    }

    /// Broadcasts a control envelope to every connected peer (deduplicated by `device_id`).
    pub async fn broadcast_to_connected_clients(&self, envelope: &WireEnvelope) -> usize {
        let Ok(encoded) = envelope.encode() else {
            return 0;
        };
        let inbound: Vec<(String, mpsc::UnboundedSender<SocketControl>)> = self
            .state
            .sockets
            .lock()
            .await
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        let mut sent_ids = HashSet::new();
        let mut sent = 0;
        for (id, tx) in inbound {
            if tx.send(SocketControl::Text(encoded.clone())).is_ok() {
                sent_ids.insert(id);
                sent += 1;
            }
        }
        let outbound: Vec<(String, mpsc::UnboundedSender<String>)> = self
            .state
            .outbound_sockets
            .lock()
            .await
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        for (id, tx) in outbound {
            if sent_ids.contains(&id) {
                continue;
            }
            if tx.send(encoded.clone()).is_ok() {
                sent_ids.insert(id);
                sent += 1;
            }
        }
        sent
    }

    pub async fn disconnect_and_revoke_client(&self, device_id: &str) {
        let unpair_env = WireEnvelope::new(
            Uuid::new_v4().to_string(),
            EVENT_SESSION_UNPAIR,
            self.state.clock.now_ms(),
            Map::new(),
        );
        let encoded_unpair = unpair_env.encode().ok();
        let mut changed = false;
        {
            let mut guard = self.state.sockets.lock().await;
            if let Some(tx) = guard.remove(device_id) {
                if let Some(encoded) = &encoded_unpair {
                    let _ = tx.send(SocketControl::Text(encoded.clone()));
                }
                let _ = tx.send(SocketControl::Close {
                    code: 4008,
                    reason: "Unpaired".to_string(),
                });
                changed = true;
            }
        }
        {
            let mut out_guard = self.state.outbound_sockets.lock().await;
            if let Some(out_tx) = out_guard.remove(device_id) {
                if let Some(encoded) = &encoded_unpair {
                    let _ = out_tx.send(encoded.clone());
                }
                changed = true;
            }
        }
        if changed {
            let remaining = union_connected_ids(&self.state).await;
            self.state.callbacks.on_connected_clients_changed(remaining);
        }
    }

    pub fn shutdown(&self) {
        self.handle
            .graceful_shutdown(Some(std::time::Duration::from_secs(2)));
    }
}

async fn auth_middleware(
    State(state): State<ServerState>,
    mut request: Request,
    next: Next,
) -> Response {
    match authenticate_headers(&state, request.headers()) {
        Some(device_id) => {
            request
                .extensions_mut()
                .insert(AuthenticatedDeviceId(device_id));
            next.run(request).await
        }
        None => json_response(StatusCode::UNAUTHORIZED, json!({ "error": "Unauthorized" })),
    }
}

fn authenticate_headers(state: &ServerState, headers: &HeaderMap) -> Option<String> {
    let device_id = headers.get(HEADER_DEVICE_ID)?.to_str().ok()?.trim();
    if device_id.is_empty() {
        return None;
    }

    let auth_header = headers.get(HEADER_AUTHORIZATION)?.to_str().ok()?.trim();
    let token = auth_header.strip_prefix(BEARER_PREFIX)?;
    if token.is_empty() {
        return None;
    }

    let stored_token = state.callbacks.lookup_client_auth(device_id)?;
    if !constant_time_eq(token, &stored_token) {
        return None;
    }
    Some(device_id.to_string())
}

async fn handle_info(State(state): State<ServerState>) -> Response {
    let now_ms = state.clock.now_ms();
    let session = state.pairing_session.read().await.clone();
    let open = session.as_ref().is_some_and(|s| s.is_valid(now_ms));
    let port = *state.bound_port.read().await;

    let mut body = Map::new();
    body.insert("proto".to_string(), json!(PROTOCOL_VERSION));
    body.insert("deviceId".to_string(), json!(state.identity.device_id));
    body.insert("deviceName".to_string(), json!(state.device_name));
    body.insert("platform".to_string(), json!(state.platform));
    body.insert("httpsPort".to_string(), json!(port));
    body.insert("certFp".to_string(), json!(state.identity.cert_fingerprint));
    body.insert("capabilities".to_string(), json!(state.capabilities));
    if let Some(mac) = &state.mac_address {
        body.insert("macAddress".to_string(), json!(mac));
    }
    body.insert("pairingOpen".to_string(), json!(open));
    if open {
        if let Some(sess) = session {
            body.insert("pairingNonce".to_string(), json!(sess.nonce));
            body.insert("expiresAtMs".to_string(), json!(sess.expires_at_ms));
        }
    }
    json_response(StatusCode::OK, Value::Object(body))
}

async fn handle_pair_complete(
    State(state): State<ServerState>,
    ConnectInfo(remote_addr): ConnectInfo<SocketAddr>,
    body_bytes: Bytes,
) -> Response {
    let now_ms = state.clock.now_ms();
    if body_bytes.len() > MAX_PAIR_BODY_BYTES {
        return json_response(
            StatusCode::BAD_REQUEST,
            json!({ "error": "Request body too large." }),
        );
    }

    let Ok(payload) = serde_json::from_slice::<PairCompleteRequest>(&body_bytes) else {
        return json_response(
            StatusCode::BAD_REQUEST,
            json!({ "error": "Malformed JSON body." }),
        );
    };

    let client_id = payload
        .client_device_id
        .unwrap_or_default()
        .trim()
        .to_string();
    let client_name = payload
        .client_device_name
        .unwrap_or_default()
        .trim()
        .to_string();
    let client_platform = payload
        .client_platform
        .unwrap_or_default()
        .trim()
        .to_string();
    let client_cert_fp = payload
        .client_cert_fp
        .unwrap_or_default()
        .trim()
        .to_ascii_lowercase();
    let hmac_proof = payload.hmac_proof.unwrap_or_default().trim().to_string();

    if client_id.is_empty()
        || client_name.is_empty()
        || client_platform.is_empty()
        || !is_valid_sha256_hex(&client_cert_fp)
        || hmac_proof.is_empty()
    {
        return json_response(
            StatusCode::BAD_REQUEST,
            json!({ "error": "Missing required pairing fields." }),
        );
    }

    // Hold write lock across TTL check, HMAC verification, attempt lockout, and
    // single-use session consumption to prevent concurrent TOCTOU races.
    let (auth_token, credential, changed_session) = {
        let mut guard = state.pairing_session.write().await;
        let Some(sess) = guard.as_mut() else {
            return json_response(
                StatusCode::FORBIDDEN,
                json!({ "error": "No active pairing session." }),
            );
        };
        if !sess.is_open && !sess.is_locked {
            return json_response(
                StatusCode::FORBIDDEN,
                json!({ "error": "No active pairing session." }),
            );
        }
        if sess.is_locked {
            return json_response(
                StatusCode::LOCKED,
                json!({ "error": "Pairing session locked after too many failed attempts." }),
            );
        }
        if now_ms > sess.expires_at_ms {
            sess.is_locked = true;
            sess.is_open = false;
            let expired_snapshot = sess.clone();
            drop(guard);
            state
                .callbacks
                .on_pairing_session_changed(Some(expired_snapshot));
            return json_response(
                StatusCode::LOCKED,
                json!({ "error": "Pairing session has expired." }),
            );
        }

        let proof_valid = verify_pairing_proof(
            &hmac_proof,
            &sess.pin,
            &sess.nonce,
            &client_cert_fp,
            &state.identity.cert_fingerprint,
            &client_id,
        );

        if !proof_valid {
            let next_attempts = sess.failed_attempts.saturating_add(1);
            let locked = next_attempts >= sess.max_attempts;
            sess.failed_attempts = next_attempts;
            sess.is_locked = locked;
            sess.is_open = !locked;
            let remaining = sess.max_attempts.saturating_sub(next_attempts);
            let updated_snapshot = sess.clone();
            drop(guard);
            state
                .callbacks
                .on_pairing_session_changed(Some(updated_snapshot));

            let status = if locked {
                StatusCode::LOCKED
            } else {
                StatusCode::FORBIDDEN
            };
            let msg = if locked {
                format!("Pairing locked after {next_attempts} failed attempts.")
            } else {
                "Invalid pairing PIN.".to_string()
            };
            return json_response(
                status,
                json!({
                    "error": msg,
                    "remainingAttempts": remaining
                }),
            );
        }

        let auth_token = generate_auth_token();
        let client_port = payload
            .client_https_port
            .filter(|p| is_valid_port(*p))
            .unwrap_or(DEFAULT_HTTPS_PORT);
        let client_caps = payload
            .capabilities
            .unwrap_or_else(supported_capabilities_vec);

        let credential = StoredTrustedDevice {
            device_id: client_id,
            device_name: client_name,
            platform: client_platform,
            cert_fingerprint: client_cert_fp,
            auth_token: auth_token.clone(),
            last_known_host: remote_addr.ip().to_string(),
            last_known_port: client_port,
            capabilities: client_caps,
            mac_address: None,
            paired_at_ms: now_ms,
            last_seen_at_ms: now_ms,
            outbound_mesh: false,
        };

        // Consume the session immediately while still holding the write lock.
        let previous = guard.take();
        (auth_token, credential, previous)
    };

    if let Err(err) = state.callbacks.on_client_paired(credential) {
        // Restore session only if no newer session was opened while persisting.
        if let Some(prev) = changed_session {
            let mut guard = state.pairing_session.write().await;
            if guard.is_none() {
                *guard = Some(prev);
            }
        }
        return json_response(
            StatusCode::INTERNAL_SERVER_ERROR,
            json!({ "error": format!("Failed to persist pairing: {err}") }),
        );
    }

    state.callbacks.on_pairing_session_changed(None);

    let mut response = Map::new();
    response.insert(
        "serverDeviceId".to_string(),
        json!(state.identity.device_id),
    );
    response.insert("serverDeviceName".to_string(), json!(state.device_name));
    response.insert("serverPlatform".to_string(), json!(state.platform));
    response.insert(
        "serverCertFp".to_string(),
        json!(state.identity.cert_fingerprint),
    );
    response.insert("serverCapabilities".to_string(), json!(state.capabilities));
    if let Some(mac) = &state.mac_address {
        response.insert("serverMacAddress".to_string(), json!(mac));
    }
    response.insert("authToken".to_string(), json!(auth_token));
    json_response(StatusCode::OK, Value::Object(response))
}

async fn handle_ping(State(state): State<ServerState>) -> Response {
    json_response(
        StatusCode::OK,
        json!({
            "ok": true,
            "deviceId": state.identity.device_id,
            "ts": state.clock.now_ms(),
        }),
    )
}

async fn union_connected_ids(state: &ServerState) -> HashSet<String> {
    let mut ids: HashSet<String> = state.sockets.lock().await.keys().cloned().collect();
    ids.extend(state.outbound_sockets.lock().await.keys().cloned());
    ids
}

async fn handle_unpair(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
) -> Response {
    let device_id = auth.0;
    let _ = state.callbacks.on_client_revoked(&device_id);

    {
        let mut guard = state.sockets.lock().await;
        if let Some(tx) = guard.remove(&device_id) {
            let _ = tx.send(SocketControl::Close {
                code: 4008,
                reason: "Unpaired".to_string(),
            });
        }
    }
    state.outbound_sockets.lock().await.remove(&device_id);
    let remaining = union_connected_ids(&state).await;
    state.callbacks.on_connected_clients_changed(remaining);

    json_response(StatusCode::OK, json!({ "ok": true }))
}

async fn handle_ws_upgrade(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    ws: WebSocketUpgrade,
) -> Response {
    let device_id = auth.0;
    ws.max_frame_size(MAX_WS_FRAME_BYTES)
        .max_message_size(MAX_WS_FRAME_BYTES)
        .on_upgrade(move |socket| handle_ws_connection(state, device_id, socket))
}

async fn handle_ws_connection(state: ServerState, device_id: String, socket: WebSocket) {
    let (mut ws_sender, mut ws_receiver) = socket.split();
    let (tx, mut rx) = mpsc::unbounded_channel::<SocketControl>();

    {
        let mut guard = state.sockets.lock().await;
        if let Some(prev) = guard.insert(device_id.clone(), tx.clone()) {
            let _ = prev.send(SocketControl::Close {
                code: 1000,
                reason: "Replaced by newer connection".to_string(),
            });
        }
        drop(guard);
        let ids = union_connected_ids(&state).await;
        state.callbacks.on_connected_clients_changed(ids);
    }

    let send_task = tokio::spawn(async move {
        while let Some(cmd) = rx.recv().await {
            match cmd {
                SocketControl::Text(text) => {
                    if ws_sender.send(Message::Text(text.into())).await.is_err() {
                        break;
                    }
                }
                SocketControl::Close { code, reason } => {
                    let _ = ws_sender
                        .send(Message::Close(Some(CloseFrame {
                            code,
                            reason: reason.into(),
                        })))
                        .await;
                    break;
                }
            }
        }
    });

    while let Some(msg_result) = ws_receiver.next().await {
        let Ok(msg) = msg_result else {
            break;
        };
        match msg {
            Message::Text(raw) => {
                let Ok(envelope) = WireEnvelope::decode(raw.as_str()) else {
                    let _ = tx.send(SocketControl::Close {
                        code: 4009,
                        reason: "Invalid frame".to_string(),
                    });
                    break;
                };
                match envelope.event_type.as_str() {
                    EVENT_SESSION_HELLO => {
                        let mut payload = Map::new();
                        payload.insert("deviceId".to_string(), json!(state.identity.device_id));
                        payload.insert("deviceName".to_string(), json!(state.device_name));
                        payload.insert("platform".to_string(), json!(state.platform));
                        payload.insert("capabilities".to_string(), json!(state.capabilities));
                        if let Some(mac) = &state.mac_address {
                            payload.insert("macAddress".to_string(), json!(mac));
                        }
                        let ack = WireEnvelope::new(
                            Uuid::new_v4().to_string(),
                            EVENT_SESSION_ACK,
                            state.clock.now_ms(),
                            payload,
                        );
                        if let Ok(encoded) = ack.encode() {
                            let _ = tx.send(SocketControl::Text(encoded));
                        }
                    }
                    EVENT_SYSTEM_PING => {
                        let mut payload = Map::new();
                        payload.insert("echoTs".to_string(), json!(envelope.ts));
                        let pong = WireEnvelope::new(
                            envelope.id,
                            EVENT_SYSTEM_PONG,
                            state.clock.now_ms(),
                            payload,
                        );
                        if let Ok(encoded) = pong.encode() {
                            let _ = tx.send(SocketControl::Text(encoded));
                        }
                    }
                    EVENT_SESSION_UNPAIR => {
                        let _ = state.callbacks.on_client_revoked(&device_id);
                        state.outbound_sockets.lock().await.remove(&device_id);
                        let _ = tx.send(SocketControl::Close {
                            code: 4008,
                            reason: "Unpaired".to_string(),
                        });
                        break;
                    }
                    _ => {
                        state
                            .callbacks
                            .on_incoming_envelope(device_id.clone(), envelope);
                    }
                }
            }
            Message::Ping(_) | Message::Pong(_) => {}
            Message::Close(_) => break,
            Message::Binary(_) => {}
        }
    }

    send_task.abort();

    let removed = {
        let mut guard = state.sockets.lock().await;
        if guard
            .get(&device_id)
            .is_some_and(|existing| existing.same_channel(&tx))
        {
            guard.remove(&device_id);
            true
        } else {
            false
        }
    };
    if removed {
        let remaining = union_connected_ids(&state).await;
        state.callbacks.on_connected_clients_changed(remaining);
    }
}

async fn handle_file_upload(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    query: Query<UploadQuery>,
    headers: HeaderMap,
    body: Body,
) -> Response {
    let bridge = state.file_transfer_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_upload(&auth.0, query, headers, body).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "File transfer service unavailable." }),
        ),
    }
}

async fn handle_file_download(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    ticket: AxumPath<String>,
    headers: HeaderMap,
) -> Response {
    let bridge = state.file_transfer_bridge.read().await.clone();
    match bridge {
        Some(b) => {
            b.handle_download_with_headers(&auth.0, ticket, headers)
                .await
        }
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "File transfer service unavailable." }),
        ),
    }
}

async fn handle_stream_roots(State(state): State<ServerState>) -> Response {
    let bridge = state.media_stream_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_list_roots().await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Media stream service unavailable." }),
        ),
    }
}

async fn handle_stream_browse(
    State(state): State<ServerState>,
    query: Query<BrowseQuery>,
) -> Response {
    let bridge = state.media_stream_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_browse(query).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Media stream service unavailable." }),
        ),
    }
}

async fn handle_stream_file(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    query: Query<StreamFileQuery>,
    headers: HeaderMap,
) -> Response {
    let bridge = state.media_stream_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_stream_file(&auth.0, query, headers).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Media stream service unavailable." }),
        ),
    }
}

async fn handle_capture_displays(State(state): State<ServerState>) -> Response {
    let bridge = state.capture_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_list_displays().await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Capture service unavailable." }),
        ),
    }
}

async fn handle_capture_screenshot(
    State(state): State<ServerState>,
    query: Query<ScreenshotQuery>,
) -> Response {
    let bridge = state.capture_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_screenshot(query).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Capture service unavailable." }),
        ),
    }
}

async fn handle_capture_peek(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    query: Query<PeekQuery>,
) -> Response {
    let bridge = state.capture_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_screen_peek(&auth.0, query).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Capture service unavailable." }),
        ),
    }
}

async fn handle_capture_cam_frame(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let bridge = state.capture_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_cam_frame(&auth.0, headers, body).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Capture service unavailable." }),
        ),
    }
}

async fn handle_capture_mic_chunk(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    query: Query<MicChunkQuery>,
    body: Bytes,
) -> Response {
    let bridge = state.capture_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_mic_chunk(&auth.0, query, body).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Capture service unavailable." }),
        ),
    }
}

async fn handle_audio_listen(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
) -> Response {
    let bridge = state.capture_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_audio_listen(&auth.0).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Capture service unavailable." }),
        ),
    }
}

async fn handle_clipboard_image_upload(
    State(state): State<ServerState>,
    Extension(auth): Extension<AuthenticatedDeviceId>,
    query: Query<ClipboardImageQuery>,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let bridge = state.clipboard_image_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_upload_image(&auth.0, query, headers, body).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Clipboard image service unavailable." }),
        ),
    }
}

async fn handle_clipboard_image_current(State(state): State<ServerState>) -> Response {
    let bridge = state.clipboard_image_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_get_current_image().await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Clipboard image service unavailable." }),
        ),
    }
}

async fn handle_clipboard_image_cached(
    State(state): State<ServerState>,
    image_id: AxumPath<String>,
) -> Response {
    let bridge = state.clipboard_image_bridge.read().await.clone();
    match bridge {
        Some(b) => b.handle_get_cached_image(image_id).await,
        None => json_response(
            StatusCode::SERVICE_UNAVAILABLE,
            json!({ "error": "Clipboard image service unavailable." }),
        ),
    }
}

fn json_response(status: StatusCode, body: Value) -> Response {
    (status, Json(body)).into_response()
}
