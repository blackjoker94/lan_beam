use std::fmt;

use crate::core::protocol::constants::MAX_AUDIO_FRAME_PCM_BYTES;

pub const AUDIO_FRAME_MAGIC: &[u8; 4] = b"LBA1";
pub const AUDIO_FRAME_HEADER_LEN: usize = 12;
pub const AUDIO_FRAME_FLAG_SILENT: u16 = 0x0001;

/// Framed binary stereo 16-bit LE PCM packet for v2.1 Private Listening
/// (`PC Audio -> Phone` over pinned TLS 1.3 `GET /api/v1/audio/listen`).
///
/// Big-endian 12-byte header:
/// - `[0..4]` magic `"LBA1"`
/// - `[4..8]` `seq: u32` (`>= 1`)
/// - `[8..10]` `pcm_len: u16` (`4..=15360`, multiple of 4; `0` allowed when `AUDIO_FRAME_FLAG_SILENT` set)
/// - `[10..12]` `flags: u16` (bit 0 = silent frame)
/// - `[12..12+pcm_len]` interleaved stereo signed 16-bit LE PCM (`L0, R0, L1, R1, ...`)
#[derive(Clone, PartialEq, Eq)]
pub struct AudioFrame {
    pub seq: u32,
    pub flags: u16,
    pub pcm_le: Vec<u8>,
}

impl fmt::Debug for AudioFrame {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AudioFrame")
            .field("seq", &self.seq)
            .field("flags", &self.flags)
            .field("pcm_bytes", &self.pcm_le.len())
            .finish()
    }
}

impl AudioFrame {
    pub fn is_silent(&self) -> bool {
        (self.flags & AUDIO_FRAME_FLAG_SILENT) != 0
    }

    pub fn validate_header(seq: u32, pcm_len: usize, flags: u16) -> bool {
        if seq == 0 || pcm_len > MAX_AUDIO_FRAME_PCM_BYTES {
            return false;
        }
        if (flags & AUDIO_FRAME_FLAG_SILENT) != 0 && pcm_len == 0 {
            return true;
        }
        pcm_len >= 4 && pcm_len % 4 == 0
    }
}

/// Encodes an `LBA1` stereo PCM16 frame into a contiguous wire buffer.
pub fn encode_audio_frame(seq: u32, flags: u16, pcm_le: &[u8]) -> Option<Vec<u8>> {
    if !AudioFrame::validate_header(seq, pcm_le.len(), flags) {
        return None;
    }
    let pcm_len = u16::try_from(pcm_le.len()).ok()?;
    let mut out = Vec::with_capacity(AUDIO_FRAME_HEADER_LEN + pcm_le.len());
    out.extend_from_slice(AUDIO_FRAME_MAGIC);
    out.extend_from_slice(&seq.to_be_bytes());
    out.extend_from_slice(&pcm_len.to_be_bytes());
    out.extend_from_slice(&flags.to_be_bytes());
    out.extend_from_slice(pcm_le);
    Some(out)
}

/// Strictly decodes a single complete `LBA1` frame from raw bytes.
pub fn decode_audio_frame(bytes: &[u8]) -> Option<AudioFrame> {
    if bytes.len() < AUDIO_FRAME_HEADER_LEN {
        return None;
    }
    if &bytes[0..4] != AUDIO_FRAME_MAGIC {
        return None;
    }
    let seq = u32::from_be_bytes([bytes[4], bytes[5], bytes[6], bytes[7]]);
    let pcm_len = u16::from_be_bytes([bytes[8], bytes[9]]) as usize;
    let flags = u16::from_be_bytes([bytes[10], bytes[11]]);
    if !AudioFrame::validate_header(seq, pcm_len, flags) {
        return None;
    }
    let expected = AUDIO_FRAME_HEADER_LEN.checked_add(pcm_len)?;
    if bytes.len() != expected {
        return None;
    }
    Some(AudioFrame {
        seq,
        flags,
        pcm_le: bytes[AUDIO_FRAME_HEADER_LEN..expected].to_vec(),
    })
}
