use serde::ser::SerializeStruct;
use serde::{Serialize, Serializer};
use thiserror::Error;

/// Unified error type crossing domain, infrastructure, and Tauri IPC boundaries.
#[derive(Debug, Error)]
pub enum AppError {
    #[error("{0}")]
    Validation(String),
    #[error("{0}")]
    Auth(String),
    #[error("{0}")]
    PairingLocked(String),
    #[error("{0}")]
    NotFound(String),
    #[error("{0}")]
    Network(String),
    #[error("{0}")]
    Tls(String),
    #[error("{0}")]
    Storage(String),
    #[error("{0}")]
    Protocol(String),
    #[error("{0}")]
    Platform(String),
    #[error("{0}")]
    Internal(String),
}

impl AppError {
    pub fn code(&self) -> &'static str {
        match self {
            Self::Validation(_) => "validation",
            Self::Auth(_) => "auth",
            Self::PairingLocked(_) => "pairing_locked",
            Self::NotFound(_) => "not_found",
            Self::Network(_) => "network",
            Self::Tls(_) => "tls",
            Self::Storage(_) => "storage",
            Self::Protocol(_) => "protocol",
            Self::Platform(_) => "platform",
            Self::Internal(_) => "internal",
        }
    }
}

impl Serialize for AppError {
    fn serialize<S>(&self, serializer: S) -> Result<S::Ok, S::Error>
    where
        S: Serializer,
    {
        let mut state = serializer.serialize_struct("AppError", 2)?;
        state.serialize_field("code", self.code())?;
        state.serialize_field("message", &self.to_string())?;
        state.end()
    }
}

pub type AppResult<T> = Result<T, AppError>;
