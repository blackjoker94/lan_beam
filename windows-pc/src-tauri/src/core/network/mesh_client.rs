use std::collections::HashMap;
use std::sync::{Arc, Mutex as StdMutex};
use std::time::Duration;

use futures_util::{SinkExt, StreamExt};
use rustls::pki_types::ServerName;
use serde_json::{json, Map, Value};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, RwLock};
use tokio_rustls::TlsConnector;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::HeaderValue;
use tokio_tungstenite::tungstenite::Message;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::network::https_wss_server::{Clock, HttpsWssServer};
use crate::core::protocol::constants::{
    is_valid_ipv4, is_valid_pin, is_valid_port, supported_capabilities_vec, BEARER_PREFIX,
    EVENT_SESSION_HELLO, EVENT_SESSION_UNPAIR, EVENT_SYSTEM_PING, EVENT_SYSTEM_PONG,
    HEADER_AUTHORIZATION, HEADER_DEVICE_ID, ROUTE_INFO, ROUTE_PAIR_COMPLETE, ROUTE_WS,
    WS_PING_INTERVAL_SECS,
};
use crate::core::protocol::pairing_qr::PairingQrPayload;
use crate::core::protocol::wire_envelope::WireEnvelope;
use crate::core::security::cert_service::{
    build_pinned_tls13_client_config, build_tofu_capturing_tls13_client_config,
    DeviceIdentityMaterial,
};
use crate::core::security::hmac_verifier::{compute_pairing_proof, constant_time_eq};
use crate::domain::entities::{PeerConnectionStatus, StoredTrustedDevice};

const RECONNECT_BACKOFF_SECS: &[u64] = &[1, 2, 4, 8, 10];
const HTTP_TIMEOUT: Duration = Duration::from_secs(6);
const WS_PONG_TIMEOUT: Duration = Duration::from_secs(12);

/// Callback bridge notifying `MeshService` / `HubService` of outbound PC↔PC
/// connection state changes, incoming envelopes, and remote revocations.
pub trait MeshClientCallbacks: Send + Sync {
    fn on_peer_status_changed(
        &self,
        device_id: &str,
        status: PeerConnectionStatus,
        latency_ms: Option<u64>,
    );
    fn on_incoming_envelope(&self, peer_device_id: String, envelope: WireEnvelope);
    fn on_peer_revoked_remote(&self, device_id: &str);
}

/// Pairs this Windows PC directly with another LanBeam PC over pinned TLS 1.3
/// using IP + Port + 6-digit PIN (or optional pre-known `expected_cert_fp`).
pub async fn pair_with_host(
    host: &str,
    port: u16,
    pin: &str,
    expected_cert_fp: Option<&str>,
    local_identity: &DeviceIdentityMaterial,
    local_device_name: &str,
    local_https_port: u16,
) -> AppResult<StoredTrustedDevice> {
    let trimmed_host = host.trim();
    let trimmed_pin = pin.trim();
    if !is_valid_ipv4(trimmed_host) {
        return Err(AppError::Validation(
            "Enter a valid IPv4 address.".to_string(),
        ));
    }
    if !is_valid_port(port) {
        return Err(AppError::Validation(
            "Enter a valid port number.".to_string(),
        ));
    }
    if !is_valid_pin(trimmed_pin) {
        return Err(AppError::Validation(
            "Enter the 6-digit pairing PIN.".to_string(),
        ));
    }

    let captured_fp = Arc::new(StdMutex::new(None::<String>));
    let info_tls = match expected_cert_fp {
        Some(fp) => build_pinned_tls13_client_config(fp)?,
        None => build_tofu_capturing_tls13_client_config(Arc::clone(&captured_fp))?,
    };
    let info_client = build_reqwest_client(info_tls)?;
    let info_url = format!("https://{trimmed_host}:{port}{ROUTE_INFO}");
    let info_res = info_client.get(&info_url).send().await.map_err(|e| {
        AppError::Network(format!(
            "Failed to reach peer at {trimmed_host}:{port}: {e}"
        ))
    })?;

    if !info_res.status().is_success() {
        return Err(AppError::Network(format!(
            "Peer returned HTTP {} from /api/v1/info.",
            info_res.status().as_u16()
        )));
    }
    let info_json: Value = info_res
        .json()
        .await
        .map_err(|e| AppError::Protocol(format!("Invalid /api/v1/info response: {e}")))?;

    let server_device_id = info_json
        .get("deviceId")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| AppError::Protocol("Peer info missing deviceId.".to_string()))?
        .to_string();

    if server_device_id == local_identity.device_id {
        return Err(AppError::Validation(
            "Cannot pair this PC with itself.".to_string(),
        ));
    }

    let server_cert_fp = info_json
        .get("certFp")
        .and_then(Value::as_str)
        .map(|s| s.trim().to_ascii_lowercase())
        .ok_or_else(|| AppError::Protocol("Peer info missing certFp.".to_string()))?;

    if let Some(expected) = expected_cert_fp {
        if !constant_time_eq(&server_cert_fp, &expected.trim().to_ascii_lowercase()) {
            return Err(AppError::Tls(
                "Peer certificate fingerprint mismatch.".to_string(),
            ));
        }
    } else {
        let observed = captured_fp
            .lock()
            .map_err(|_| AppError::Internal("TOFU lock poisoned.".to_string()))?
            .clone()
            .ok_or_else(|| AppError::Tls("Unable to observe peer certificate.".to_string()))?;
        if !constant_time_eq(&observed, &server_cert_fp) {
            return Err(AppError::Tls(
                "Peer certificate fingerprint did not match /api/v1/info.".to_string(),
            ));
        }
    }

    let pairing_open = info_json
        .get("pairingOpen")
        .and_then(Value::as_bool)
        .unwrap_or(false);
    if !pairing_open {
        return Err(AppError::Validation(
            "Pairing is closed on the target PC. Open + Pair Device there first.".to_string(),
        ));
    }

    let nonce = info_json
        .get("pairingNonce")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| AppError::Protocol("Peer info missing pairingNonce.".to_string()))?
        .to_string();

    let server_name = info_json
        .get("deviceName")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Remote-PC")
        .to_string();
    let server_platform = info_json
        .get("platform")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("windows")
        .to_string();
    let server_mac = info_json
        .get("macAddress")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    let server_caps: Vec<String> = info_json
        .get("capabilities")
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(Value::as_str)
                .map(ToOwned::to_owned)
                .collect()
        })
        .unwrap_or_default();

    let hmac_proof = compute_pairing_proof(
        trimmed_pin,
        &nonce,
        &local_identity.cert_fingerprint,
        &server_cert_fp,
        &local_identity.device_id,
    );

    // Always pin strictly to verified server_cert_fp for /api/v1/pair/complete.
    let pinned_tls = build_pinned_tls13_client_config(&server_cert_fp)?;
    let pinned_client = build_reqwest_client(pinned_tls)?;
    let pair_url = format!("https://{trimmed_host}:{port}{ROUTE_PAIR_COMPLETE}");
    let body = json!({
        "clientDeviceId": local_identity.device_id,
        "clientDeviceName": local_device_name,
        "clientPlatform": "windows",
        "clientCertFp": local_identity.cert_fingerprint,
        "clientHttpsPort": local_https_port,
        "hmacProof": hmac_proof,
        "capabilities": supported_capabilities_vec(),
    });

    let pair_res = pinned_client
        .post(&pair_url)
        .json(&body)
        .send()
        .await
        .map_err(|e| AppError::Network(format!("Pairing request failed: {e}")))?;

    let status = pair_res.status();
    let payload: Value = pair_res.json().await.unwrap_or_else(|_| json!({}));
    if !status.is_success() {
        let code = status.as_u16();
        let message = match code {
            403 => {
                let remaining = payload
                    .get("remainingAttempts")
                    .and_then(Value::as_u64)
                    .map(|n| format!(" ({n} attempts remaining)"))
                    .unwrap_or_default();
                format!("Invalid 6-digit PIN{remaining}.")
            }
            410 => {
                "Pairing session expired on target PC. Refresh QR/PIN and try again.".to_string()
            }
            423 => "Pairing locked after too many failed attempts. Re-open pairing on target PC."
                .to_string(),
            _ => payload
                .get("error")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned)
                .unwrap_or_else(|| format!("Pairing failed (HTTP {code}).")),
        };
        return Err(if code == 403 {
            AppError::Auth(message)
        } else if code == 423 {
            AppError::PairingLocked(message)
        } else {
            AppError::Validation(message)
        });
    }

    let auth_token = payload
        .get("authToken")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| AppError::Protocol("Pair response missing authToken.".to_string()))?
        .to_string();

    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis();
    let ts = i64::try_from(now_ms).unwrap_or(0);

    Ok(StoredTrustedDevice {
        device_id: server_device_id,
        device_name: server_name,
        platform: server_platform,
        cert_fingerprint: server_cert_fp,
        auth_token,
        last_known_host: trimmed_host.to_string(),
        last_known_port: port,
        capabilities: server_caps,
        mac_address: server_mac,
        paired_at_ms: ts,
        last_seen_at_ms: ts,
        outbound_mesh: true,
    })
}

/// Pairs with another PC using a `lanbeam://pair?...` QR URI, trying each listed
/// IPv4 address until one succeeds with strict `certFp` pinning.
pub async fn pair_with_qr_uri(
    uri: &str,
    local_identity: &DeviceIdentityMaterial,
    local_device_name: &str,
    local_https_port: u16,
) -> AppResult<StoredTrustedDevice> {
    let payload = PairingQrPayload::parse(uri)?;
    let mut last_err = AppError::Network("No reachable IPv4 address in pairing URI.".to_string());
    for ip in &payload.ips {
        match pair_with_host(
            ip,
            payload.port,
            &payload.pin,
            Some(&payload.cert_fp),
            local_identity,
            local_device_name,
            local_https_port,
        )
        .await
        {
            Ok(device) => return Ok(device),
            Err(err) => {
                // Wrong PIN / self-pair / lockout should fail immediately instead of retrying.
                if matches!(
                    err,
                    AppError::Auth(_) | AppError::PairingLocked(_) | AppError::Validation(_)
                ) {
                    return Err(err);
                }
                last_err = err;
            }
        }
    }
    Err(last_err)
}

#[allow(deprecated)]
fn build_reqwest_client(tls_config: Arc<rustls::ClientConfig>) -> AppResult<reqwest::Client> {
    reqwest::Client::builder()
        .use_preconfigured_tls((*tls_config).clone())
        .timeout(HTTP_TIMEOUT)
        .build()
        .map_err(|e| AppError::Tls(format!("Failed building pinned HTTPS client: {e}")))
}

struct PeerHandle {
    cancel: CancellationToken,
    endpoint: Arc<RwLock<(String, u16)>>,
}

/// Supervises persistent outbound pinned-TLS 1.3 WSS connections to paired PCs
/// (`outbound_mesh == true`) with exponential backoff, heartbeat RTT tracking,
/// and DHCP IP-drift healing.
type PeerStatusMap = Arc<StdMutex<HashMap<String, (PeerConnectionStatus, Option<u64>)>>>;

pub struct MeshClientPool {
    handles: Arc<StdMutex<HashMap<String, PeerHandle>>>,
    statuses: PeerStatusMap,
}

impl Default for MeshClientPool {
    fn default() -> Self {
        Self::new()
    }
}

impl MeshClientPool {
    pub fn new() -> Self {
        Self {
            handles: Arc::new(StdMutex::new(HashMap::new())),
            statuses: Arc::new(StdMutex::new(HashMap::new())),
        }
    }

    pub fn status_for(&self, device_id: &str) -> Option<(PeerConnectionStatus, Option<u64>)> {
        self.statuses.lock().ok()?.get(device_id).copied()
    }

    /// Starts (or replaces) a supervised outbound WSS session to `peer`.
    #[allow(clippy::too_many_arguments)]
    pub fn connect_peer(
        &self,
        peer: StoredTrustedDevice,
        local_identity: DeviceIdentityMaterial,
        local_device_name: String,
        server: Arc<HttpsWssServer>,
        clock: Arc<dyn Clock>,
        callbacks: Arc<dyn MeshClientCallbacks>,
        parent_cancel: CancellationToken,
    ) {
        let device_id = peer.device_id.clone();
        let endpoint = Arc::new(RwLock::new((
            peer.last_known_host.clone(),
            peer.last_known_port,
        )));
        let peer_cancel = parent_cancel.child_token();

        {
            if let Ok(mut guard) = self.handles.lock() {
                if let Some(old) = guard.remove(&device_id) {
                    old.cancel.cancel();
                }
                guard.insert(
                    device_id.clone(),
                    PeerHandle {
                        cancel: peer_cancel.clone(),
                        endpoint: Arc::clone(&endpoint),
                    },
                );
            }
        }

        let statuses = Arc::clone(&self.statuses);
        let handles = Arc::clone(&self.handles);
        tokio::spawn(async move {
            let mut attempt = 0usize;
            loop {
                if peer_cancel.is_cancelled() {
                    break;
                }
                let next_status = if attempt == 0 {
                    PeerConnectionStatus::Connecting
                } else {
                    PeerConnectionStatus::Reconnecting
                };
                set_status(&statuses, &callbacks, &device_id, next_status, None);

                let (host, port) = endpoint.read().await.clone();
                let outcome = run_single_wss_session(
                    &peer,
                    &host,
                    port,
                    &local_identity,
                    &local_device_name,
                    &server,
                    &clock,
                    &callbacks,
                    &statuses,
                    &peer_cancel,
                )
                .await;

                server.detach_outbound_peer(&device_id).await;

                match outcome {
                    SessionEnd::Cancelled => break,
                    SessionEnd::Unauthorized => {
                        set_status(
                            &statuses,
                            &callbacks,
                            &device_id,
                            PeerConnectionStatus::Unauthorized,
                            None,
                        );
                        break;
                    }
                    SessionEnd::RevokedRemote => {
                        set_status(
                            &statuses,
                            &callbacks,
                            &device_id,
                            PeerConnectionStatus::Disconnected,
                            None,
                        );
                        callbacks.on_peer_revoked_remote(&device_id);
                        break;
                    }
                    SessionEnd::Disconnected => {
                        set_status(
                            &statuses,
                            &callbacks,
                            &device_id,
                            PeerConnectionStatus::Reconnecting,
                            None,
                        );
                    }
                }

                let delay_secs = RECONNECT_BACKOFF_SECS.get(attempt).copied().unwrap_or(10);
                attempt = attempt.saturating_add(1);
                tokio::select! {
                    _ = peer_cancel.cancelled() => break,
                    _ = tokio::time::sleep(Duration::from_secs(delay_secs)) => {}
                }
            }

            if let Ok(mut guard) = handles.lock() {
                if guard
                    .get(&device_id)
                    .is_some_and(|h| h.cancel.is_cancelled())
                {
                    guard.remove(&device_id);
                }
            }
        });
    }

    /// Updates an outbound peer's host/port on DHCP IP drift.
    pub async fn update_peer_endpoint(&self, device_id: &str, new_host: String, new_port: u16) {
        let endpoint = self
            .handles
            .lock()
            .ok()
            .and_then(|g| g.get(device_id).map(|h| Arc::clone(&h.endpoint)));
        if let Some(ep) = endpoint {
            *ep.write().await = (new_host, new_port);
        }
    }

    /// Cancels and removes a peer session.
    pub fn disconnect_peer(&self, device_id: &str) {
        if let Ok(mut guard) = self.handles.lock() {
            if let Some(handle) = guard.remove(device_id) {
                handle.cancel.cancel();
            }
        }
        if let Ok(mut st) = self.statuses.lock() {
            st.remove(device_id);
        }
    }
}

enum SessionEnd {
    Cancelled,
    Unauthorized,
    RevokedRemote,
    Disconnected,
}

fn set_status(
    statuses: &PeerStatusMap,
    callbacks: &Arc<dyn MeshClientCallbacks>,
    device_id: &str,
    status: PeerConnectionStatus,
    latency_ms: Option<u64>,
) {
    if let Ok(mut guard) = statuses.lock() {
        guard.insert(device_id.to_string(), (status, latency_ms));
    }
    callbacks.on_peer_status_changed(device_id, status, latency_ms);
}

#[allow(clippy::too_many_arguments)]
async fn run_single_wss_session(
    peer: &StoredTrustedDevice,
    host: &str,
    port: u16,
    local_identity: &DeviceIdentityMaterial,
    local_device_name: &str,
    server: &Arc<HttpsWssServer>,
    clock: &Arc<dyn Clock>,
    callbacks: &Arc<dyn MeshClientCallbacks>,
    statuses: &PeerStatusMap,
    cancel: &CancellationToken,
) -> SessionEnd {
    let Ok(tls_cfg) = build_pinned_tls13_client_config(&peer.cert_fingerprint) else {
        return SessionEnd::Disconnected;
    };
    let connector = TlsConnector::from(tls_cfg);
    let addr = format!("{host}:{port}");
    let tcp = tokio::select! {
        _ = cancel.cancelled() => return SessionEnd::Cancelled,
        res = TcpStream::connect(&addr) => match res {
            Ok(s) => s,
            Err(_) => return SessionEnd::Disconnected,
        }
    };

    let Ok(server_name) = ServerName::try_from(host.to_string()) else {
        return SessionEnd::Disconnected;
    };
    let tls = tokio::select! {
        _ = cancel.cancelled() => return SessionEnd::Cancelled,
        res = connector.connect(server_name, tcp) => match res {
            Ok(s) => s,
            Err(_) => return SessionEnd::Disconnected,
        }
    };

    let Ok(mut req) = format!("wss://{addr}{ROUTE_WS}").into_client_request() else {
        return SessionEnd::Disconnected;
    };
    if let Ok(val) = HeaderValue::from_str(&local_identity.device_id) {
        req.headers_mut().insert(HEADER_DEVICE_ID, val);
    }
    if let Ok(val) = HeaderValue::from_str(&format!("{BEARER_PREFIX}{}", peer.auth_token)) {
        req.headers_mut().insert(HEADER_AUTHORIZATION, val);
    }

    let ws_stream = match tokio_tungstenite::client_async(req, tls).await {
        Ok((ws, _)) => ws,
        Err(tokio_tungstenite::tungstenite::Error::Http(resp)) if resp.status().as_u16() == 401 => {
            return SessionEnd::Unauthorized;
        }
        Err(_) => return SessionEnd::Disconnected,
    };

    let (mut ws_tx, mut ws_rx) = ws_stream.split();
    let (out_tx, mut out_rx) = mpsc::unbounded_channel::<String>();

    // Send session.hello
    let mut hello_payload = Map::new();
    hello_payload.insert("deviceId".into(), json!(local_identity.device_id));
    hello_payload.insert("deviceName".into(), json!(local_device_name));
    hello_payload.insert("platform".into(), json!("windows"));
    hello_payload.insert("capabilities".into(), json!(supported_capabilities_vec()));
    let hello = WireEnvelope::new(
        Uuid::new_v4().to_string(),
        EVENT_SESSION_HELLO,
        clock.now_ms(),
        hello_payload,
    );
    if let Ok(encoded) = hello.encode() {
        let _ = out_tx.send(encoded);
    }

    server
        .attach_outbound_peer(peer.device_id.clone(), out_tx.clone())
        .await;
    set_status(
        statuses,
        callbacks,
        &peer.device_id,
        PeerConnectionStatus::Connected,
        Some(1),
    );

    let send_task = tokio::spawn(async move {
        while let Some(text) = out_rx.recv().await {
            if ws_tx.send(Message::Text(text.into())).await.is_err() {
                break;
            }
        }
    });

    let mut ping_interval = tokio::time::interval(Duration::from_secs(WS_PING_INTERVAL_SECS));
    let mut last_pong_at = tokio::time::Instant::now();
    let mut end = SessionEnd::Disconnected;

    loop {
        tokio::select! {
            _ = cancel.cancelled() => {
                end = SessionEnd::Cancelled;
                break;
            }
            _ = ping_interval.tick() => {
                if last_pong_at.elapsed() > WS_PONG_TIMEOUT {
                    end = SessionEnd::Disconnected;
                    break;
                }
                let ping = WireEnvelope::new(
                    Uuid::new_v4().to_string(),
                    EVENT_SYSTEM_PING,
                    clock.now_ms(),
                    Map::new(),
                );
                if let Ok(encoded) = ping.encode() {
                    if out_tx.send(encoded).is_err() {
                        break;
                    }
                }
            }
            incoming = ws_rx.next() => {
                match incoming {
                    Some(Ok(Message::Text(raw))) => {
                        let Ok(env) = WireEnvelope::decode(raw.as_str()) else {
                            continue;
                        };
                        match env.event_type.as_str() {
                            EVENT_SYSTEM_PING => {
                                let mut payload = Map::new();
                                payload.insert("echoTs".into(), json!(env.ts));
                                let pong = WireEnvelope::new(
                                    env.id,
                                    EVENT_SYSTEM_PONG,
                                    clock.now_ms(),
                                    payload,
                                );
                                if let Ok(encoded) = pong.encode() {
                                    let _ = out_tx.send(encoded);
                                }
                            }
                            EVENT_SYSTEM_PONG => {
                                last_pong_at = tokio::time::Instant::now();
                                let echo_ts = env
                                    .payload
                                    .get("echoTs")
                                    .and_then(Value::as_i64)
                                    .unwrap_or(env.ts);
                                let rtt = clock.now_ms().saturating_sub(echo_ts).max(1) as u64;
                                set_status(
                                    statuses,
                                    callbacks,
                                    &peer.device_id,
                                    PeerConnectionStatus::Connected,
                                    Some(rtt),
                                );
                            }
                            EVENT_SESSION_UNPAIR => {
                                end = SessionEnd::RevokedRemote;
                                break;
                            }
                            _ => {
                                callbacks.on_incoming_envelope(peer.device_id.clone(), env);
                            }
                        }
                    }
                    Some(Ok(Message::Ping(_))) | Some(Ok(Message::Pong(_))) => {
                        last_pong_at = tokio::time::Instant::now();
                    }
                    Some(Ok(Message::Close(_))) | Some(Err(_)) | None => {
                        end = SessionEnd::Disconnected;
                        break;
                    }
                    Some(Ok(Message::Binary(_))) | Some(Ok(Message::Frame(_))) => {}
                }
            }
        }
    }

    send_task.abort();
    end
}
