use std::collections::HashMap;
use std::fmt;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex as StdMutex};

use tokio::net::UdpSocket;
use tokio::sync::broadcast;
use tokio_util::sync::CancellationToken;

use crate::core::error::{AppError, AppResult};
use crate::core::protocol::constants::MAX_UDP_INPUT_PACKET_BYTES;
use crate::core::protocol::udp_input::{UdpInputDatagram, UdpInputKind};
use crate::core::security::hmac_verifier::constant_time_eq;

/// Verified incoming UDP input event emitted by `UdpInputListener`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IncomingUdpInputEvent {
    pub peer_device_id: String,
    pub kind: UdpInputKind,
    pub dx: i32,
    pub dy: i32,
    pub seq: i64,
}

struct RegisteredUdpPeerSession {
    session_id: String,
    auth_token: String,
    last_seq: i64,
}

impl fmt::Debug for RegisteredUdpPeerSession {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RegisteredUdpPeerSession")
            .field("session_id", &"[REDACTED]")
            .field("auth_token", &"[REDACTED]")
            .field("last_seq", &self.last_seq)
            .finish()
    }
}

/// Low-latency authenticated UDP input listener (`:45822` default, `:0` for tests).
///
/// Enforces per-peer ephemeral `session_id`, online status check, strict
/// monotonic `seq` anti-replay protection, and constant-time HMAC-SHA256 verification.
pub struct UdpInputListener {
    bound_port: Arc<StdMutex<Option<u16>>>,
    sessions: Arc<StdMutex<HashMap<String, RegisteredUdpPeerSession>>>,
    events_tx: broadcast::Sender<IncomingUdpInputEvent>,
}

impl Default for UdpInputListener {
    fn default() -> Self {
        Self::new()
    }
}

impl UdpInputListener {
    pub fn new() -> Self {
        let (events_tx, _) = broadcast::channel(512);
        Self {
            bound_port: Arc::new(StdMutex::new(None)),
            sessions: Arc::new(StdMutex::new(HashMap::new())),
            events_tx,
        }
    }

    pub fn bound_port(&self) -> Option<u16> {
        *self.bound_port.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn subscribe(&self) -> broadcast::Receiver<IncomingUdpInputEvent> {
        self.events_tx.subscribe()
    }

    /// Registers or refreshes a peer's ephemeral UDP session credentials.
    pub fn register_peer_session(
        &self,
        peer_device_id: String,
        session_id: String,
        auth_token: String,
    ) {
        let peer_id = peer_device_id.trim();
        let sid = session_id.trim();
        if peer_id.is_empty() || sid.is_empty() || auth_token.is_empty() {
            return;
        }
        let mut guard = self.sessions.lock().unwrap_or_else(|e| e.into_inner());
        guard.insert(
            peer_id.to_string(),
            RegisteredUdpPeerSession {
                session_id: sid.to_string(),
                auth_token,
                last_seq: 0,
            },
        );
    }

    /// Revokes a peer's UDP session so subsequent datagrams are silently dropped.
    pub fn revoke_peer_session(&self, peer_device_id: &str) {
        let mut guard = self.sessions.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove(peer_device_id.trim());
    }

    /// Binds and listens for authenticated UDP input datagrams until `cancel_token` fires.
    pub async fn start(
        &self,
        bind_addr: SocketAddr,
        is_peer_online: Arc<dyn Fn(&str) -> bool + Send + Sync>,
        cancel_token: CancellationToken,
    ) -> AppResult<u16> {
        let socket = UdpSocket::bind(bind_addr)
            .await
            .map_err(|e| AppError::Network(format!("Failed to bind UDP input port: {e}")))?;
        let port = socket
            .local_addr()
            .map_err(|e| AppError::Network(format!("Failed to read UDP input port: {e}")))?
            .port();

        *self.bound_port.lock().unwrap_or_else(|e| e.into_inner()) = Some(port);

        let bound_port = Arc::clone(&self.bound_port);
        let sessions = Arc::clone(&self.sessions);
        let events_tx = self.events_tx.clone();

        tokio::spawn(async move {
            let mut buf = [0u8; MAX_UDP_INPUT_PACKET_BYTES + 1];
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    recv = socket.recv_from(&mut buf) => {
                        let Ok((len, _addr)) = recv else {
                            continue;
                        };
                        if len == 0 || len > MAX_UDP_INPUT_PACKET_BYTES {
                            continue;
                        }
                        let Some(packet) = UdpInputDatagram::try_parse_bytes(&buf[..len]) else {
                            continue;
                        };
                        if !is_peer_online(&packet.sender_device_id) {
                            continue;
                        }

                        let accepted = {
                            let mut guard = sessions.lock().unwrap_or_else(|e| e.into_inner());
                            let Some(session) = guard.get_mut(&packet.sender_device_id) else {
                                continue;
                            };
                            if !constant_time_eq(&packet.session_id, &session.session_id) {
                                continue;
                            }
                            if packet.seq <= session.last_seq {
                                continue;
                            }
                            if !packet.verify_mac(&session.auth_token) {
                                continue;
                            }
                            session.last_seq = packet.seq;
                            IncomingUdpInputEvent {
                                peer_device_id: packet.sender_device_id,
                                kind: packet.kind,
                                dx: packet.dx,
                                dy: packet.dy,
                                seq: packet.seq,
                            }
                        };

                        let _ = events_tx.send(accepted);
                    }
                }
            }
            *bound_port.lock().unwrap_or_else(|e| e.into_inner()) = None;
            sessions.lock().unwrap_or_else(|e| e.into_inner()).clear();
        });

        Ok(port)
    }
}
