use serde::{Deserialize, Serialize};

use super::constants::{
    is_valid_port, is_valid_sha256_hex, MAX_DISCOVERY_PACKET_BYTES, PROTOCOL_VERSION,
};
use crate::core::error::{AppError, AppResult};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DiscoveryPacketType {
    #[serde(rename = "DISCOVER_REQ")]
    Request,
    #[serde(rename = "DISCOVER_RES")]
    Response,
}

/// Compact UDP discovery beacon / probe packet (`<= 1024 bytes`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveryPacket {
    pub proto: String,
    #[serde(rename = "type")]
    pub packet_type: DiscoveryPacketType,
    pub device_id: String,
    pub device_name: String,
    pub platform: String,
    pub https_port: u16,
    pub cert_fp: String,
    #[serde(default)]
    pub capabilities: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub mac_address: Option<String>,
    pub ts: i64,
}

impl DiscoveryPacket {
    pub fn encode(&self) -> AppResult<Vec<u8>> {
        if self.proto != PROTOCOL_VERSION {
            return Err(AppError::Protocol(
                "Unsupported discovery protocol version.".to_string(),
            ));
        }
        if self.device_id.trim().is_empty() || self.device_name.trim().is_empty() {
            return Err(AppError::Protocol(
                "Discovery deviceId/deviceName required.".to_string(),
            ));
        }
        if self.platform.trim().is_empty() {
            return Err(AppError::Protocol(
                "Discovery platform required.".to_string(),
            ));
        }
        if !is_valid_port(self.https_port) {
            return Err(AppError::Protocol(
                "Discovery httpsPort is out of range.".to_string(),
            ));
        }

        let mut normalized = self.clone();
        normalized.cert_fp = normalized.cert_fp.to_ascii_lowercase();
        if let Some(mac) = normalized.mac_address.as_ref() {
            let trimmed = mac.trim();
            normalized.mac_address = if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            };
        }

        if normalized.packet_type == DiscoveryPacketType::Response
            && !is_valid_sha256_hex(&normalized.cert_fp)
        {
            return Err(AppError::Protocol(
                "DISCOVER_RES requires a 64-char lowercase hex SHA-256 certFp.".to_string(),
            ));
        }

        let bytes = serde_json::to_vec(&normalized)
            .map_err(|e| AppError::Protocol(format!("Failed to encode discovery packet: {e}")))?;
        if bytes.len() > MAX_DISCOVERY_PACKET_BYTES {
            return Err(AppError::Protocol(
                "Discovery packet exceeds maximum 1024-byte limit.".to_string(),
            ));
        }
        Ok(bytes)
    }

    pub fn decode(bytes: &[u8]) -> AppResult<Self> {
        if bytes.is_empty() || bytes.len() > MAX_DISCOVERY_PACKET_BYTES {
            return Err(AppError::Protocol(
                "Discovery packet length must be between 1 and 1024 bytes.".to_string(),
            ));
        }

        let mut packet: Self = serde_json::from_slice(bytes)
            .map_err(|e| AppError::Protocol(format!("Malformed discovery packet: {e}")))?;

        if packet.proto != PROTOCOL_VERSION {
            return Err(AppError::Protocol(
                "Unsupported discovery protocol version.".to_string(),
            ));
        }
        if packet.device_id.trim().is_empty() {
            return Err(AppError::Protocol(
                "Discovery missing deviceId.".to_string(),
            ));
        }
        if packet.device_name.trim().is_empty() {
            return Err(AppError::Protocol(
                "Discovery missing deviceName.".to_string(),
            ));
        }
        if packet.platform.trim().is_empty() {
            return Err(AppError::Protocol(
                "Discovery missing platform.".to_string(),
            ));
        }
        if !is_valid_port(packet.https_port) {
            return Err(AppError::Protocol(
                "Discovery invalid httpsPort.".to_string(),
            ));
        }

        packet.cert_fp = packet.cert_fp.to_ascii_lowercase();
        if packet.packet_type == DiscoveryPacketType::Response
            && !is_valid_sha256_hex(&packet.cert_fp)
        {
            return Err(AppError::Protocol(
                "DISCOVER_RES certFp must be 64 lowercase hex characters.".to_string(),
            ));
        }

        packet.mac_address = packet.mac_address.and_then(|mac| {
            let trimmed = mac.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            }
        });

        Ok(packet)
    }
}
