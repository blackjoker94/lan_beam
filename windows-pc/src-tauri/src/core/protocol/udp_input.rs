use std::fmt;

use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use sha2::Sha256;

use super::constants::{
    is_valid_sha256_hex, MAX_POINTER_DELTA, MAX_UDP_INPUT_PACKET_BYTES, PROTOCOL_VERSION,
};
use crate::core::security::hmac_verifier::constant_time_eq;

type HmacSha256 = Hmac<Sha256>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UdpInputKind {
    Move,
    Scroll,
}

impl UdpInputKind {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Move => "m",
            Self::Scroll => "s",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw {
            "m" => Some(Self::Move),
            "s" => Some(Self::Scroll),
            _ => None,
        }
    }
}

/// Canonical HMAC signature builder for Phase 5 low-latency UDP input packets.
/// Verified against Dart in `protocol_golden_test.rs`.
pub struct UdpInputPacket;

impl UdpInputPacket {
    pub fn signature_message(
        sender_device_id: &str,
        session_id: &str,
        seq: i64,
        kind: UdpInputKind,
        dx: i32,
        dy: i32,
    ) -> String {
        format!(
            "{PROTOCOL_VERSION}|input|{sender_device_id}|{session_id}|{seq}|{}|{dx}|{dy}",
            kind.wire_value()
        )
    }

    pub fn compute_mac(
        auth_token: &str,
        sender_device_id: &str,
        session_id: &str,
        seq: i64,
        kind: UdpInputKind,
        dx: i32,
        dy: i32,
    ) -> String {
        let message = Self::signature_message(sender_device_id, session_id, seq, kind, dx, dy);
        // HMAC-SHA256 accepts keys of any length.
        let Ok(mut mac) = HmacSha256::new_from_slice(auth_token.as_bytes()) else {
            return String::new();
        };
        mac.update(message.as_bytes());
        hex::encode(mac.finalize().into_bytes())
    }
}

#[derive(Serialize, Deserialize)]
struct WireUdpDatagram {
    p: String,
    d: String,
    sid: String,
    seq: i64,
    t: String,
    dx: i32,
    dy: i32,
    mac: String,
}

/// Authenticated low-latency UDP input datagram for relative pointer move or
/// scroll deltas. Redacts `session_id` and `mac` in `fmt::Debug`.
#[derive(Clone, PartialEq, Eq)]
pub struct UdpInputDatagram {
    pub protocol: String,
    pub sender_device_id: String,
    pub session_id: String,
    pub seq: i64,
    pub kind: UdpInputKind,
    pub dx: i32,
    pub dy: i32,
    pub mac: String,
}

impl fmt::Debug for UdpInputDatagram {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("UdpInputDatagram")
            .field("protocol", &self.protocol)
            .field("sender_device_id", &self.sender_device_id)
            .field("session_id", &"[REDACTED]")
            .field("seq", &self.seq)
            .field("kind", &self.kind)
            .field("dx", &self.dx)
            .field("dy", &self.dy)
            .field("mac", &"[REDACTED]")
            .finish()
    }
}

impl UdpInputDatagram {
    /// Creates a signed datagram with deltas clamped to `±MAX_POINTER_DELTA`.
    pub fn signed(
        sender_device_id: impl Into<String>,
        session_id: impl Into<String>,
        auth_token: &str,
        seq: i64,
        kind: UdpInputKind,
        dx: i32,
        dy: i32,
    ) -> Self {
        let sender_device_id = sender_device_id.into();
        let session_id = session_id.into();
        let clamped_dx = dx.clamp(-MAX_POINTER_DELTA, MAX_POINTER_DELTA);
        let clamped_dy = dy.clamp(-MAX_POINTER_DELTA, MAX_POINTER_DELTA);
        let mac = UdpInputPacket::compute_mac(
            auth_token,
            &sender_device_id,
            &session_id,
            seq,
            kind,
            clamped_dx,
            clamped_dy,
        );
        Self {
            protocol: PROTOCOL_VERSION.to_string(),
            sender_device_id,
            session_id,
            seq,
            kind,
            dx: clamped_dx,
            dy: clamped_dy,
            mac,
        }
    }

    /// Encodes this datagram as compact UTF-8 JSON bytes.
    pub fn to_bytes(&self) -> Vec<u8> {
        let wire = WireUdpDatagram {
            p: self.protocol.clone(),
            d: self.sender_device_id.clone(),
            sid: self.session_id.clone(),
            seq: self.seq,
            t: self.kind.wire_value().to_string(),
            dx: self.dx,
            dy: self.dy,
            mac: self.mac.clone(),
        };
        serde_json::to_vec(&wire).unwrap_or_default()
    }

    /// Parses raw datagram bytes, rejecting oversized, malformed, or out-of-range payloads.
    pub fn try_parse_bytes(bytes: &[u8]) -> Option<Self> {
        if bytes.is_empty() || bytes.len() > MAX_UDP_INPUT_PACKET_BYTES {
            return None;
        }
        let wire: WireUdpDatagram = serde_json::from_slice(bytes).ok()?;
        let sender = wire.d.trim();
        let sid = wire.sid.trim();
        let mac_lower = wire.mac.to_ascii_lowercase();

        if wire.p != PROTOCOL_VERSION
            || sender.is_empty()
            || sid.is_empty()
            || wire.seq <= 0
            || wire.dx.saturating_abs() > MAX_POINTER_DELTA
            || wire.dy.saturating_abs() > MAX_POINTER_DELTA
            || !is_valid_sha256_hex(&mac_lower)
        {
            return None;
        }
        let kind = UdpInputKind::try_parse(&wire.t)?;
        Some(Self {
            protocol: wire.p,
            sender_device_id: sender.to_string(),
            session_id: sid.to_string(),
            seq: wire.seq,
            kind,
            dx: wire.dx,
            dy: wire.dy,
            mac: mac_lower,
        })
    }

    /// Verifies the datagram HMAC tag in constant time against `auth_token`.
    pub fn verify_mac(&self, auth_token: &str) -> bool {
        if auth_token.is_empty() {
            return false;
        }
        let expected = UdpInputPacket::compute_mac(
            auth_token,
            &self.sender_device_id,
            &self.session_id,
            self.seq,
            self.kind,
            self.dx,
            self.dy,
        );
        constant_time_eq(&self.mac, &expected)
    }
}
