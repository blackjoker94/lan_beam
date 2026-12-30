use std::collections::HashMap;
use std::fmt;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex as StdMutex};

use tokio::net::UdpSocket;
use tokio_util::sync::CancellationToken;

use crate::core::error::{AppError, AppResult};
use crate::core::protocol::constants::MAX_MIC_UDP_PACKET_BYTES;
use crate::core::protocol::udp_mic::UdpMicPacket;
use crate::core::security::hmac_verifier::constant_time_eq;

/// Verified incoming UDP LAN Mic PCM audio chunk.
pub struct IncomingUdpMicChunk {
    pub peer_device_id: String,
    pub sample_rate: u32,
    pub seq: u32,
    pub pcm_le: Vec<u8>,
}

impl fmt::Debug for IncomingUdpMicChunk {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("IncomingUdpMicChunk")
            .field("peer_device_id", &self.peer_device_id)
            .field("sample_rate", &self.sample_rate)
            .field("seq", &self.seq)
            .field("pcm_bytes", &self.pcm_le.len())
            .finish()
    }
}

struct RegisteredUdpMicSession {
    session_id: String,
    auth_token: String,
    last_seq: u32,
}

impl fmt::Debug for RegisteredUdpMicSession {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RegisteredUdpMicSession")
            .field("session_id", &"[REDACTED]")
            .field("auth_token", &"[REDACTED]")
            .field("last_seq", &self.last_seq)
            .finish()
    }
}

/// Low-latency authenticated UDP LAN Mic listener (`:45823` default, `:0` for tests).
///
/// Mirrors `UdpInputListener`: requires peer online status, ephemeral `session_id`
/// constant-time match, strict monotonic `seq` anti-replay, and HMAC-SHA256 verification.
pub struct UdpMicListener {
    bound_port: Arc<StdMutex<Option<u16>>>,
    sessions: Arc<StdMutex<HashMap<String, RegisteredUdpMicSession>>>,
}

impl Default for UdpMicListener {
    fn default() -> Self {
        Self::new()
    }
}

impl UdpMicListener {
    pub fn new() -> Self {
        Self {
            bound_port: Arc::new(StdMutex::new(None)),
            sessions: Arc::new(StdMutex::new(HashMap::new())),
        }
    }

    pub fn bound_port(&self) -> Option<u16> {
        *self.bound_port.lock().unwrap_or_else(|e| e.into_inner())
    }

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
            RegisteredUdpMicSession {
                session_id: sid.to_string(),
                auth_token,
                last_seq: 0,
            },
        );
    }

    pub fn revoke_peer_session(&self, peer_device_id: &str) {
        let mut guard = self.sessions.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove(peer_device_id.trim());
    }

    pub async fn start(
        &self,
        bind_addr: SocketAddr,
        is_peer_online: Arc<dyn Fn(&str) -> bool + Send + Sync>,
        on_chunk: Arc<dyn Fn(IncomingUdpMicChunk) + Send + Sync>,
        cancel_token: CancellationToken,
    ) -> AppResult<u16> {
        let socket = UdpSocket::bind(bind_addr)
            .await
            .map_err(|e| AppError::Network(format!("Failed to bind UDP mic port: {e}")))?;
        let port = socket
            .local_addr()
            .map_err(|e| AppError::Network(format!("Failed to read UDP mic port: {e}")))?
            .port();

        *self.bound_port.lock().unwrap_or_else(|e| e.into_inner()) = Some(port);

        let bound_port = Arc::clone(&self.bound_port);
        let sessions = Arc::clone(&self.sessions);

        tokio::spawn(async move {
            let mut buf = [0u8; MAX_MIC_UDP_PACKET_BYTES + 1];
            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => break,
                    recv = socket.recv_from(&mut buf) => {
                        let Ok((len, _addr)) = recv else {
                            continue;
                        };
                        if len == 0 || len > MAX_MIC_UDP_PACKET_BYTES {
                            continue;
                        }
                        let Some(packet) = UdpMicPacket::decode(&buf[..len]) else {
                            continue;
                        };
                        if !is_peer_online(&packet.device_id) {
                            continue;
                        }

                        let accepted = {
                            let mut guard = sessions.lock().unwrap_or_else(|e| e.into_inner());
                            let Some(session) = guard.get_mut(&packet.device_id) else {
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
                            IncomingUdpMicChunk {
                                peer_device_id: packet.device_id,
                                sample_rate: packet.sample_rate,
                                seq: packet.seq,
                                pcm_le: packet.pcm_le,
                            }
                        };

                        on_chunk(accepted);
                    }
                }
            }
            *bound_port.lock().unwrap_or_else(|e| e.into_inner()) = None;
            sessions.lock().unwrap_or_else(|e| e.into_inner()).clear();
        });

        Ok(port)
    }
}
