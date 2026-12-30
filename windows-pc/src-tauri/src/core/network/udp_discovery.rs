use std::collections::{HashMap, HashSet};
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use socket2::{Domain, Protocol, Socket, Type};
use tokio::net::UdpSocket;
use tokio::sync::{watch, Mutex, Notify};
use tokio_util::sync::CancellationToken;

use super::nic_enumerator::NicEnumerator;
use crate::core::error::{AppError, AppResult};
use crate::core::protocol::constants::{
    is_valid_sha256_hex, DISCOVERY_BROADCAST_INTERVAL_SECS, DISCOVERY_PORT,
    DISCOVERY_PRUNE_AFTER_SECS, MAX_DISCOVERY_PACKET_BYTES, MULTICAST_ADDRESS, PROTOCOL_VERSION,
};
use crate::core::protocol::discovery_packet::{DiscoveryPacket, DiscoveryPacketType};

/// Raw discovered peer record emitted by [`UdpDiscoveryService`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DiscoveredPeerRecord {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub host: String,
    pub https_port: u16,
    pub cert_fp: String,
    pub capabilities: Vec<String>,
    pub mac_address: Option<String>,
    pub last_seen_at_ms: i64,
}

#[derive(Clone)]
pub struct DiscoveryIdentity {
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub https_port: u16,
    pub cert_fp: String,
    pub capabilities: Vec<String>,
    pub mac_address: Option<String>,
}

/// Async UDP LAN & Mobile Hotspot discovery service (`:45820`).
/// Uses `SO_REUSEADDR` and `SO_BROADCAST` (never `SO_REUSEPORT`, unsupported on Windows).
pub struct UdpDiscoveryService {
    port: u16,
    nic_enumerator: Arc<dyn NicEnumerator>,
    peers_tx: watch::Sender<Vec<DiscoveredPeerRecord>>,
    peers_rx: watch::Receiver<Vec<DiscoveredPeerRecord>>,
    probe_notify: Arc<Notify>,
    peers_map: Arc<Mutex<HashMap<String, DiscoveredPeerRecord>>>,
}

impl UdpDiscoveryService {
    pub fn new(port: u16, nic_enumerator: Arc<dyn NicEnumerator>) -> Self {
        let (peers_tx, peers_rx) = watch::channel(Vec::new());
        Self {
            port,
            nic_enumerator,
            peers_tx,
            peers_rx,
            probe_notify: Arc::new(Notify::new()),
            peers_map: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn with_default_port(nic_enumerator: Arc<dyn NicEnumerator>) -> Self {
        Self::new(DISCOVERY_PORT, nic_enumerator)
    }

    pub fn subscribe(&self) -> watch::Receiver<Vec<DiscoveredPeerRecord>> {
        self.peers_rx.clone()
    }

    pub fn current_peers(&self) -> Vec<DiscoveredPeerRecord> {
        self.peers_rx.borrow().clone()
    }

    pub fn trigger_probe(&self) {
        self.probe_notify.notify_one();
    }

    /// Binds the UDP discovery socket and runs the receive/broadcast/prune loop
    /// until `cancel_token` is cancelled.
    pub fn start(
        &self,
        identity: DiscoveryIdentity,
        cancel_token: CancellationToken,
    ) -> AppResult<()> {
        let std_socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))
            .map_err(|e| AppError::Network(format!("Failed to create UDP socket: {e}")))?;
        std_socket
            .set_reuse_address(true)
            .map_err(|e| AppError::Network(format!("Failed to set SO_REUSEADDR: {e}")))?;
        std_socket
            .set_broadcast(true)
            .map_err(|e| AppError::Network(format!("Failed to set SO_BROADCAST: {e}")))?;
        std_socket
            .set_nonblocking(true)
            .map_err(|e| AppError::Network(format!("Failed to set UDP nonblocking: {e}")))?;

        let bind_addr = SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, self.port);
        std_socket
            .bind(&bind_addr.into())
            .map_err(|e| AppError::Network(format!("Failed to bind UDP :{}: {e}", self.port)))?;

        if let Ok(multicast_ip) = MULTICAST_ADDRESS.parse::<Ipv4Addr>() {
            let _ = std_socket.join_multicast_v4(&multicast_ip, &Ipv4Addr::UNSPECIFIED);
            for iface_ip in self.nic_enumerator.local_ipv4_addresses() {
                if let Ok(parsed_ip) = iface_ip.parse::<Ipv4Addr>() {
                    let _ = std_socket.join_multicast_v4(&multicast_ip, &parsed_ip);
                }
            }
        }

        let socket = Arc::new(
            UdpSocket::from_std(std_socket.into())
                .map_err(|e| AppError::Network(format!("Failed to register UDP socket: {e}")))?,
        );

        let port = self.port;
        let nic_enum = Arc::clone(&self.nic_enumerator);
        let peers_tx = self.peers_tx.clone();
        let peers_map = Arc::clone(&self.peers_map);
        let probe_notify = Arc::clone(&self.probe_notify);

        tokio::spawn(async move {
            let mut recv_buf = vec![0u8; MAX_DISCOVERY_PACKET_BYTES + 128];
            let mut broadcast_interval =
                tokio::time::interval(Duration::from_secs(DISCOVERY_BROADCAST_INTERVAL_SECS));
            let mut prune_interval = tokio::time::interval(Duration::from_secs(3));

            // Fire an immediate probe on startup.
            send_probe(&socket, &identity, &nic_enum, port).await;

            loop {
                tokio::select! {
                    _ = cancel_token.cancelled() => {
                        break;
                    }
                    _ = probe_notify.notified() => {
                        send_probe(&socket, &identity, &nic_enum, port).await;
                    }
                    _ = broadcast_interval.tick() => {
                        send_probe(&socket, &identity, &nic_enum, port).await;
                    }
                    _ = prune_interval.tick() => {
                        let cutoff = now_ms() - i64::try_from(DISCOVERY_PRUNE_AFTER_SECS * 1000).unwrap_or(15_000);
                        let mut guard = peers_map.lock().await;
                        let before = guard.len();
                        guard.retain(|_, peer| peer.last_seen_at_ms >= cutoff);
                        if guard.len() != before {
                            emit_sorted(&guard, &peers_tx);
                        }
                    }
                    recv_res = socket.recv_from(&mut recv_buf) => {
                        let Ok((len, sender_addr)) = recv_res else {
                            continue;
                        };
                        let Some(raw) = recv_buf.get(..len) else {
                            continue;
                        };
                        let Ok(packet) = DiscoveryPacket::decode(raw) else {
                            continue;
                        };
                        if packet.device_id == identity.device_id {
                            continue;
                        }

                        if packet.packet_type == DiscoveryPacketType::Request {
                            send_response(&socket, &identity, sender_addr).await;
                            if is_valid_sha256_hex(&packet.cert_fp) {
                                upsert_peer(&peers_map, &peers_tx, packet, sender_addr).await;
                            }
                        } else {
                            upsert_peer(&peers_map, &peers_tx, packet, sender_addr).await;
                        }
                    }
                }
            }
        });

        Ok(())
    }
}

async fn send_probe(
    socket: &UdpSocket,
    identity: &DiscoveryIdentity,
    nic_enum: &Arc<dyn NicEnumerator>,
    port: u16,
) {
    let packet = DiscoveryPacket {
        proto: PROTOCOL_VERSION.to_string(),
        packet_type: DiscoveryPacketType::Request,
        device_id: identity.device_id.clone(),
        device_name: identity.device_name.clone(),
        platform: identity.platform.clone(),
        https_port: identity.https_port,
        cert_fp: identity.cert_fp.clone(),
        capabilities: identity.capabilities.clone(),
        mac_address: identity.mac_address.clone(),
        ts: now_ms(),
    };

    let Ok(bytes) = packet.encode() else {
        return;
    };

    let mut targets: HashSet<String> = HashSet::new();
    targets.insert("255.255.255.255".to_string());
    targets.insert(MULTICAST_ADDRESS.to_string());

    for ep in nic_enum.active_ipv4_endpoints() {
        targets.insert(ep.broadcast_address);
        targets.insert(ep.gateway_candidate);
    }

    for target in targets {
        if let Ok(ip) = target.parse::<Ipv4Addr>() {
            let addr = SocketAddr::V4(SocketAddrV4::new(ip, port));
            let _ = socket.send_to(&bytes, addr).await;
        }
    }
}

async fn send_response(socket: &UdpSocket, identity: &DiscoveryIdentity, target: SocketAddr) {
    let response = DiscoveryPacket {
        proto: PROTOCOL_VERSION.to_string(),
        packet_type: DiscoveryPacketType::Response,
        device_id: identity.device_id.clone(),
        device_name: identity.device_name.clone(),
        platform: identity.platform.clone(),
        https_port: identity.https_port,
        cert_fp: identity.cert_fp.clone(),
        capabilities: identity.capabilities.clone(),
        mac_address: identity.mac_address.clone(),
        ts: now_ms(),
    };

    if let Ok(bytes) = response.encode() {
        let _ = socket.send_to(&bytes, target).await;
    }
}

async fn upsert_peer(
    peers_map: &Arc<Mutex<HashMap<String, DiscoveredPeerRecord>>>,
    peers_tx: &watch::Sender<Vec<DiscoveredPeerRecord>>,
    packet: DiscoveryPacket,
    sender_addr: SocketAddr,
) {
    let record = DiscoveredPeerRecord {
        device_id: packet.device_id.clone(),
        device_name: packet.device_name,
        platform: packet.platform,
        host: sender_addr.ip().to_string(),
        https_port: packet.https_port,
        cert_fp: packet.cert_fp,
        capabilities: packet.capabilities,
        mac_address: packet.mac_address,
        last_seen_at_ms: now_ms(),
    };
    let mut guard = peers_map.lock().await;
    guard.insert(packet.device_id, record);
    emit_sorted(&guard, peers_tx);
}

fn emit_sorted(
    map: &HashMap<String, DiscoveredPeerRecord>,
    peers_tx: &watch::Sender<Vec<DiscoveredPeerRecord>>,
) {
    let mut list: Vec<DiscoveredPeerRecord> = map.values().cloned().collect();
    list.sort_by(|a, b| a.device_name.cmp(&b.device_name));
    let _ = peers_tx.send(list);
}

fn now_ms() -> i64 {
    let dur = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    i64::try_from(dur.as_millis()).unwrap_or(0)
}
