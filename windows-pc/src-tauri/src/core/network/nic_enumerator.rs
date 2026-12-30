use std::net::Ipv4Addr;

use network_interface::{Addr, NetworkInterface, NetworkInterfaceConfig};

const VIRTUAL_KEYWORDS: &[&str] = &[
    "vethernet",
    "wsl",
    "docker",
    "vmware",
    "virtualbox",
    "vbox",
    "tailscale",
    "zerotier",
    "hyper-v",
    "loopback",
    "tun",
    "tap",
];

/// Enumerated active IPv4 adapter metadata matching Dart `NetworkInterfaceEndpoint`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NetworkInterfaceEndpoint {
    pub interface_name: String,
    pub ip_address: String,
    pub broadcast_address: String,
    pub gateway_candidate: String,
    pub mac_address: Option<String>,
    pub is_virtual: bool,
}

pub trait NicEnumerator: Send + Sync {
    fn active_ipv4_endpoints(&self) -> Vec<NetworkInterfaceEndpoint>;

    fn local_ipv4_addresses(&self) -> Vec<String> {
        let mut unique = Vec::new();
        for ep in self.active_ipv4_endpoints() {
            if !unique.contains(&ep.ip_address) {
                unique.push(ep.ip_address);
            }
        }
        if unique.is_empty() {
            vec!["127.0.0.1".to_string()]
        } else {
            unique
        }
    }

    fn primary_mac_address(&self) -> Option<String> {
        self.active_ipv4_endpoints()
            .into_iter()
            .find_map(|ep| ep.mac_address)
    }
}

#[derive(Debug, Default)]
pub struct SystemNicEnumerator;

impl NicEnumerator for SystemNicEnumerator {
    fn active_ipv4_endpoints(&self) -> Vec<NetworkInterfaceEndpoint> {
        let Ok(interfaces) = NetworkInterface::show() else {
            return Vec::new();
        };

        let mut endpoints = Vec::new();
        for iface in interfaces {
            let lower_name = iface.name.to_ascii_lowercase();
            let is_virtual = VIRTUAL_KEYWORDS.iter().any(|kw| lower_name.contains(kw));
            let normalized_mac = iface.mac_addr.as_deref().and_then(normalize_mac);

            for addr in iface.addr {
                let Addr::V4(v4) = addr else {
                    continue;
                };
                let ip: Ipv4Addr = v4.ip;
                if ip.is_loopback() || ip.is_link_local() {
                    continue;
                }
                let octets = ip.octets();
                let prefix = format!("{}.{}.{}", octets[0], octets[1], octets[2]);
                let broadcast = v4
                    .broadcast
                    .map(|b| b.to_string())
                    .unwrap_or_else(|| format!("{prefix}.255"));

                endpoints.push(NetworkInterfaceEndpoint {
                    interface_name: iface.name.clone(),
                    ip_address: ip.to_string(),
                    broadcast_address: broadcast,
                    gateway_candidate: format!("{prefix}.1"),
                    mac_address: normalized_mac.clone(),
                    is_virtual,
                });
            }
        }

        endpoints.sort_by(|a, b| {
            a.is_virtual
                .cmp(&b.is_virtual)
                .then_with(|| a.ip_address.cmp(&b.ip_address))
        });

        endpoints
    }
}

fn normalize_mac(raw: &str) -> Option<String> {
    let cleaned: String = raw
        .trim()
        .chars()
        .filter(|c| c.is_ascii_hexdigit())
        .collect();
    if cleaned.len() != 12 {
        return None;
    }
    let upper = cleaned.to_ascii_uppercase();
    if upper == "000000000000" || upper == "FFFFFFFFFFFF" {
        return None;
    }
    let mut formatted = String::with_capacity(17);
    for (idx, chunk) in upper.as_bytes().chunks(2).enumerate() {
        if idx > 0 {
            formatted.push(':');
        }
        if let Ok(part) = std::str::from_utf8(chunk) {
            formatted.push_str(part);
        }
    }
    Some(formatted)
}
