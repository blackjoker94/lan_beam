use std::fmt;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use super::constants::MAX_WS_FRAME_BYTES;
use crate::core::error::{AppError, AppResult};

/// Bidirectional WSS control message envelope for `lanbeam/1`.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WireEnvelope {
    pub id: String,
    #[serde(rename = "type")]
    pub event_type: String,
    pub ts: i64,
    #[serde(default)]
    pub payload: Map<String, Value>,
}

impl fmt::Debug for WireEnvelope {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WireEnvelope")
            .field("id", &self.id)
            .field("event_type", &self.event_type)
            .field("ts", &self.ts)
            .finish()
    }
}

impl WireEnvelope {
    pub fn new(
        id: impl Into<String>,
        event_type: impl Into<String>,
        ts: i64,
        payload: Map<String, Value>,
    ) -> Self {
        Self {
            id: id.into(),
            event_type: event_type.into(),
            ts,
            payload,
        }
    }

    pub fn encode(&self) -> AppResult<String> {
        if self.id.trim().is_empty() || self.event_type.trim().is_empty() {
            return Err(AppError::Protocol(
                "Envelope id and type must be non-empty.".to_string(),
            ));
        }
        let encoded = serde_json::to_string(self)
            .map_err(|e| AppError::Protocol(format!("Failed to encode envelope: {e}")))?;
        if encoded.len() > MAX_WS_FRAME_BYTES {
            return Err(AppError::Protocol(
                "Envelope exceeds maximum allowed WebSocket frame size (64 KB).".to_string(),
            ));
        }
        Ok(encoded)
    }

    pub fn decode(raw: &str) -> AppResult<Self> {
        if raw.is_empty() || raw.len() > MAX_WS_FRAME_BYTES {
            return Err(AppError::Protocol(
                "Envelope frame size is out of bounds.".to_string(),
            ));
        }

        let value: Value = serde_json::from_str(raw)
            .map_err(|e| AppError::Protocol(format!("Malformed envelope JSON: {e}")))?;
        let obj = value
            .as_object()
            .ok_or_else(|| AppError::Protocol("Envelope JSON must be an object.".to_string()))?;

        let id = obj
            .get("id")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .ok_or_else(|| AppError::Protocol("Envelope missing valid string id.".to_string()))?;
        let event_type = obj
            .get("type")
            .and_then(Value::as_str)
            .filter(|s| !s.trim().is_empty())
            .ok_or_else(|| AppError::Protocol("Envelope missing valid string type.".to_string()))?;
        let ts = obj
            .get("ts")
            .and_then(Value::as_i64)
            .ok_or_else(|| AppError::Protocol("Envelope missing valid integer ts.".to_string()))?;

        let payload = match obj.get("payload") {
            None | Some(Value::Null) => Map::new(),
            Some(Value::Object(map)) => map.clone(),
            Some(_) => {
                return Err(AppError::Protocol(
                    "Envelope payload must be a JSON object.".to_string(),
                ));
            }
        };

        Ok(Self {
            id: id.to_string(),
            event_type: event_type.to_string(),
            ts,
            payload,
        })
    }
}
