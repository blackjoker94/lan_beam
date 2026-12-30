use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};
use std::sync::Arc;

use crate::core::error::{AppError, AppResult};
use crate::core::network::nic_enumerator::NicEnumerator;
use crate::core::protocol::constants::{is_valid_ipv4, is_valid_port};

/// Pure-Rust Wake-on-LAN magic packet validator and builder.
/// Mirrors `lib/core/network/wol_service.dart`.
pub struct WolMagicPacket;

impl WolMagicPacket {
    /// Validates and normalizes `raw` to uppercase `AA:BB:CC:DD:EE:FF`,
    /// rejecting empty, malformed, all-zero, and broadcast MAC addresses.
    pub fn normalize_mac(raw: &str) -> Option<String> {
        let cleaned: String = raw.trim().replace([':', '-'], "");
        if cleaned.len() != 12 || !cleaned.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let upper = cleaned.to_ascii_uppercase();
        if upper == "000000000000" || upper == "FFFFFFFFFFFF" {
            return None;
        }
        let mut out = String::with_capacity(17);
        for (i, chunk) in upper.as_bytes().chunks(2).enumerate() {
            if i > 0 {
                out.push(':');
            }
            out.push(chunk[0] as char);
            out.push(chunk[1] as char);
        }
        Some(out)
    }

    /// Parses a MAC address into 6 raw bytes, or `None` if invalid.
    pub fn parse_mac_bytes(raw: &str) -> Option<[u8; 6]> {
        let normalized = Self::normalize_mac(raw)?;
        let hex = normalized.replace(':', "");
        let decoded = hex::decode(hex).ok()?;
        decoded.try_into().ok()
    }

    /// Builds a standard 102-byte WoL magic packet (`6 × 0xFF` + `16 × MAC`).
    pub fn build_magic_packet(raw: &str) -> Option<[u8; 102]> {
        let mac = Self::parse_mac_bytes(raw)?;
        let mut packet = [0xFFu8; 102];
        for rep in 0..16 {
            let start = 6 + rep * 6;
            packet[start..start + 6].copy_from_slice(&mac);
        }
        Some(packet)
    }
}

/// Network abstraction for broadcasting Wake-on-LAN magic packets.
pub trait WolService: Send + Sync {
    fn send_magic_packet(
        &self,
        mac_address: &str,
        last_known_host: Option<&str>,
        port: u16,
        target_overrides: Option<&[String]>,
    ) -> AppResult<usize>;
}

/// UDP Wake-on-LAN sender broadcasting across all active IPv4 subnets,
/// global broadcast, and the derived `/24` of `last_known_host`.
pub struct UdpWolService {
    nic_enumerator: Arc<dyn NicEnumerator>,
}

impl UdpWolService {
    pub fn new(nic_enumerator: Arc<dyn NicEnumerator>) -> Self {
        Self { nic_enumerator }
    }
}

impl WolService for UdpWolService {
    fn send_magic_packet(
        &self,
        mac_address: &str,
        last_known_host: Option<&str>,
        port: u16,
        target_overrides: Option<&[String]>,
    ) -> AppResult<usize> {
        let packet = WolMagicPacket::build_magic_packet(mac_address)
            .ok_or_else(|| AppError::Validation("Invalid MAC address.".into()))?;
        if !is_valid_port(port) {
            return Err(AppError::Validation("Invalid UDP port.".into()));
        }

        let mut targets: HashSet<Ipv4Addr> = HashSet::new();
        if let Some(overrides) = target_overrides {
            for raw in overrides {
                if let Ok(ip) = raw.trim().parse::<Ipv4Addr>() {
                    targets.insert(ip);
                }
            }
        } else {
            targets.insert(Ipv4Addr::BROADCAST);
            for ep in self.nic_enumerator.active_ipv4_endpoints() {
                if let Ok(ip) = ep.broadcast_address.parse::<Ipv4Addr>() {
                    targets.insert(ip);
                }
            }
            if let Some(host) = last_known_host {
                if is_valid_ipv4(host) {
                    if let Ok(ip) = host.trim().parse::<Ipv4Addr>() {
                        let octets = ip.octets();
                        targets.insert(Ipv4Addr::new(octets[0], octets[1], octets[2], 255));
                    }
                }
            }
        }

        let bind_loopback = !targets.is_empty() && targets.iter().all(|ip| ip.is_loopback());
        let bind_ip = if bind_loopback {
            IpAddr::V4(Ipv4Addr::LOCALHOST)
        } else {
            IpAddr::V4(Ipv4Addr::UNSPECIFIED)
        };

        let socket = UdpSocket::bind(SocketAddr::new(bind_ip, 0))
            .map_err(|e| AppError::Network(format!("Failed to bind WoL UDP socket: {e}")))?;
        let _ = socket.set_broadcast(true);

        let mut sent_count = 0usize;
        for ip in targets {
            let dest = SocketAddr::new(IpAddr::V4(ip), port);
            if socket
                .send_to(&packet, dest)
                .is_ok_and(|n| n == packet.len())
            {
                sent_count += 1;
            }
        }
        Ok(sent_count)
    }
}
