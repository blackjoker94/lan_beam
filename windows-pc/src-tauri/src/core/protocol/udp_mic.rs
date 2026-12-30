use std::fmt;

use hmac::{Hmac, Mac};
use sha2::Sha256;
use subtle::ConstantTimeEq;

use crate::core::protocol::constants::MAX_MIC_UDP_PACKET_BYTES;

type HmacSha256 = Hmac<Sha256>;

pub const MIC_PACKET_MAGIC: &[u8; 4] = b"LBM1";
pub const MIC_PACKET_HEADER_LEN: usize = 17;
pub const MIC_PACKET_MAC_LEN: usize = 32;
pub const MAX_MIC_ID_LEN: usize = 64;
pub const MAX_MIC_PCM_PAYLOAD_BYTES: usize = 1200;

/// Authenticated binary UDP PCM audio packet for Phase 10 (`v2.0`) LAN Mic.
///
/// Binary layout (big-endian header, little-endian 16-bit mono PCM payload,
/// trailing 32-byte raw HMAC-SHA256):
/// - `[0..4]` magic `"LBM1"`
/// - `[4..8]` `seq: u32` (big-endian, `>= 1`)
/// - `[8..12]` `sample_rate: u32` (big-endian, `16_000` or `48_000`)
/// - `[12]` `flags: u8` (`0` = mono 16-bit LE)
/// - `[13]` `device_id_len: u8` (`1..=64`)
/// - `[14]` `session_id_len: u8` (`1..=64`)
/// - `[15..17]` `pcm_len: u16` (big-endian, `2..=1200`, even)
/// - `[17..17+d]` `device_id` (UTF-8)
/// - `[17+d..17+d+s]` `session_id` (UTF-8)
/// - `[17+d+s..17+d+s+p]` `pcm_le` (raw signed 16-bit LE mono PCM)
/// - `[total-32..total]` `mac: [u8; 32]`
#[derive(Clone, PartialEq, Eq)]
pub struct UdpMicPacket {
    pub seq: u32,
    pub sample_rate: u32,
    pub device_id: String,
    pub session_id: String,
    pub pcm_le: Vec<u8>,
    pub mac: [u8; MIC_PACKET_MAC_LEN],
}

impl fmt::Debug for UdpMicPacket {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("UdpMicPacket")
            .field("seq", &self.seq)
            .field("sample_rate", &self.sample_rate)
            .field("device_id", &self.device_id)
            .field("session_id", &"[REDACTED]")
            .field("pcm_bytes", &self.pcm_le.len())
            .field("mac", &"[REDACTED]")
            .finish()
    }
}

impl UdpMicPacket {
    /// Returns true if `sample_rate` is one of the allowed LAN Mic sample rates.
    pub fn is_valid_sample_rate(sample_rate: u32) -> bool {
        sample_rate == 16_000 || sample_rate == 48_000
    }

    /// Signs and constructs a new `UdpMicPacket` if all fields satisfy protocol bounds.
    pub fn sign(
        auth_token: &str,
        device_id: impl Into<String>,
        session_id: impl Into<String>,
        seq: u32,
        sample_rate: u32,
        pcm_le: Vec<u8>,
    ) -> Option<Self> {
        let device_id = device_id.into();
        let session_id = session_id.into();
        if !validate_fields(
            auth_token,
            &device_id,
            &session_id,
            seq,
            sample_rate,
            &pcm_le,
        ) {
            return None;
        }
        let body = encode_body(seq, sample_rate, &device_id, &session_id, &pcm_le)?;
        let mac = compute_mac_bytes(auth_token, &body)?;
        Some(Self {
            seq,
            sample_rate,
            device_id,
            session_id,
            pcm_le,
            mac,
        })
    }

    /// Encodes the packet (header + payload + 32-byte HMAC) into raw bytes.
    pub fn encode(&self) -> Option<Vec<u8>> {
        if !Self::is_valid_sample_rate(self.sample_rate)
            || self.seq == 0
            || self.device_id.is_empty()
            || self.device_id.len() > MAX_MIC_ID_LEN
            || self.session_id.is_empty()
            || self.session_id.len() > MAX_MIC_ID_LEN
            || self.pcm_le.len() < 2
            || self.pcm_le.len() > MAX_MIC_PCM_PAYLOAD_BYTES
            || self.pcm_le.len() % 2 != 0
        {
            return None;
        }
        let mut out = encode_body(
            self.seq,
            self.sample_rate,
            &self.device_id,
            &self.session_id,
            &self.pcm_le,
        )?;
        out.extend_from_slice(&self.mac);
        if out.len() > MAX_MIC_UDP_PACKET_BYTES {
            return None;
        }
        Some(out)
    }

    /// Strictly decodes raw bytes into a `UdpMicPacket` without verifying the HMAC.
    pub fn decode(bytes: &[u8]) -> Option<Self> {
        if bytes.len() < MIC_PACKET_HEADER_LEN + MIC_PACKET_MAC_LEN
            || bytes.len() > MAX_MIC_UDP_PACKET_BYTES
        {
            return None;
        }
        if &bytes[0..4] != MIC_PACKET_MAGIC {
            return None;
        }
        let seq = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
        if seq == 0 {
            return None;
        }
        let sample_rate = u32::from_be_bytes([bytes[8], bytes[9], bytes[10], bytes[11]]);
        if !Self::is_valid_sample_rate(sample_rate) {
            return None;
        }
        let flags = bytes[12];
        if flags != 0 {
            return None;
        }
        let dev_len = bytes[13] as usize;
        let sess_len = bytes[14] as usize;
        let pcm_len = u16::from_be_bytes([bytes[15], bytes[16]]) as usize;

        if dev_len == 0
            || dev_len > MAX_MIC_ID_LEN
            || sess_len == 0
            || sess_len > MAX_MIC_ID_LEN
            || !(2..=MAX_MIC_PCM_PAYLOAD_BYTES).contains(&pcm_len)
            || pcm_len % 2 != 0
        {
            return None;
        }

        let expected_len = MIC_PACKET_HEADER_LEN
            .checked_add(dev_len)?
            .checked_add(sess_len)?
            .checked_add(pcm_len)?
            .checked_add(MIC_PACKET_MAC_LEN)?;
        if bytes.len() != expected_len {
            return None;
        }

        let dev_start = MIC_PACKET_HEADER_LEN;
        let dev_end = dev_start + dev_len;
        let sess_end = dev_end + sess_len;
        let pcm_end = sess_end + pcm_len;

        let device_id = std::str::from_utf8(&bytes[dev_start..dev_end])
            .ok()?
            .to_string();
        let session_id = std::str::from_utf8(&bytes[dev_end..sess_end])
            .ok()?
            .to_string();
        if device_id.is_empty() || session_id.is_empty() {
            return None;
        }
        let pcm_le = bytes[sess_end..pcm_end].to_vec();
        let mut mac = [0u8; MIC_PACKET_MAC_LEN];
        mac.copy_from_slice(&bytes[pcm_end..expected_len]);

        Some(Self {
            seq,
            sample_rate,
            device_id,
            session_id,
            pcm_le,
            mac,
        })
    }

    /// Verifies the trailing 32-byte HMAC-SHA256 in constant time.
    pub fn verify_mac(&self, auth_token: &str) -> bool {
        if auth_token.is_empty() {
            return false;
        }
        let Some(body) = encode_body(
            self.seq,
            self.sample_rate,
            &self.device_id,
            &self.session_id,
            &self.pcm_le,
        ) else {
            return false;
        };
        let Some(expected) = compute_mac_bytes(auth_token, &body) else {
            return false;
        };
        bool::from(self.mac.ct_eq(&expected))
    }
}

fn validate_fields(
    auth_token: &str,
    device_id: &str,
    session_id: &str,
    seq: u32,
    sample_rate: u32,
    pcm_le: &[u8],
) -> bool {
    !auth_token.is_empty()
        && seq >= 1
        && UdpMicPacket::is_valid_sample_rate(sample_rate)
        && !device_id.is_empty()
        && device_id.len() <= MAX_MIC_ID_LEN
        && !session_id.is_empty()
        && session_id.len() <= MAX_MIC_ID_LEN
        && pcm_le.len() >= 2
        && pcm_le.len() <= MAX_MIC_PCM_PAYLOAD_BYTES
        && pcm_le.len() % 2 == 0
}

fn encode_body(
    seq: u32,
    sample_rate: u32,
    device_id: &str,
    session_id: &str,
    pcm_le: &[u8],
) -> Option<Vec<u8>> {
    let dev_bytes = device_id.as_bytes();
    let sess_bytes = session_id.as_bytes();
    let dev_len = u8::try_from(dev_bytes.len()).ok()?;
    let sess_len = u8::try_from(sess_bytes.len()).ok()?;
    let pcm_len = u16::try_from(pcm_le.len()).ok()?;

    let total_body = MIC_PACKET_HEADER_LEN
        .checked_add(dev_bytes.len())?
        .checked_add(sess_bytes.len())?
        .checked_add(pcm_le.len())?;
    if total_body + MIC_PACKET_MAC_LEN > MAX_MIC_UDP_PACKET_BYTES {
        return None;
    }

    let mut out = Vec::with_capacity(total_body + MIC_PACKET_MAC_LEN);
    out.extend_from_slice(MIC_PACKET_MAGIC);
    out.extend_from_slice(&seq.to_be_bytes());
    out.extend_from_slice(&sample_rate.to_be_bytes());
    out.push(0); // flags: mono 16-bit LE
    out.push(dev_len);
    out.push(sess_len);
    out.extend_from_slice(&pcm_len.to_be_bytes());
    out.extend_from_slice(dev_bytes);
    out.extend_from_slice(sess_bytes);
    out.extend_from_slice(pcm_le);
    Some(out)
}

fn compute_mac_bytes(auth_token: &str, body: &[u8]) -> Option<[u8; MIC_PACKET_MAC_LEN]> {
    let mut mac = HmacSha256::new_from_slice(auth_token.as_bytes()).ok()?;
    mac.update(body);
    let result = mac.finalize().into_bytes();
    let mut out = [0u8; MIC_PACKET_MAC_LEN];
    out.copy_from_slice(&result);
    Some(out)
}
