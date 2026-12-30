use std::collections::HashMap;
use std::fmt;

use qrcode::render::svg;
use qrcode::{EcLevel, QrCode};
use url::Url;

use super::constants::{
    is_valid_ipv4, is_valid_pin, is_valid_port, is_valid_sha256_hex, MAX_QR_URI_LENGTH, QR_HOST,
    QR_SCHEME, QR_VERSION,
};
use crate::core::error::{AppError, AppResult};

/// Multi-IP QR pairing URI payload:
/// `lanbeam://pair?v=1&id=...&name=...&ips=...&port=...&fp=...&nonce=...&pin=...`
#[derive(Clone, PartialEq, Eq)]
pub struct PairingQrPayload {
    pub version: String,
    pub device_id: String,
    pub device_name: String,
    pub ips: Vec<String>,
    pub port: u16,
    pub cert_fp: String,
    pub nonce: String,
    pub pin: String,
}

impl fmt::Debug for PairingQrPayload {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PairingQrPayload")
            .field("version", &self.version)
            .field("device_id", &self.device_id)
            .field("device_name", &self.device_name)
            .field("ips", &self.ips)
            .field("port", &self.port)
            .field("cert_fp", &self.cert_fp)
            .field("nonce", &"[REDACTED]")
            .field("pin", &"[REDACTED]")
            .finish()
    }
}

impl PairingQrPayload {
    pub fn to_uri(&self) -> AppResult<String> {
        let normalized_fp = self.cert_fp.to_ascii_lowercase();
        let valid_ips: Vec<&str> = self
            .ips
            .iter()
            .map(String::as_str)
            .filter(|ip| is_valid_ipv4(ip))
            .collect();

        if valid_ips.is_empty() {
            return Err(AppError::Validation(
                "QR payload requires at least one valid IPv4 address.".to_string(),
            ));
        }
        if !is_valid_port(self.port) {
            return Err(AppError::Validation(
                "QR payload port is out of range.".to_string(),
            ));
        }
        if !is_valid_sha256_hex(&normalized_fp) {
            return Err(AppError::Validation(
                "QR payload certFp must be 64 lowercase hex chars.".to_string(),
            ));
        }
        if !is_valid_pin(&self.pin) {
            return Err(AppError::Validation(
                "QR payload PIN must be exactly 6 digits.".to_string(),
            ));
        }
        if self.nonce.trim().is_empty() || self.device_id.trim().is_empty() {
            return Err(AppError::Validation(
                "QR payload id and nonce are required.".to_string(),
            ));
        }
        if self.device_name.trim().is_empty() {
            return Err(AppError::Validation(
                "QR payload device name is required.".to_string(),
            ));
        }

        let mut url = Url::parse(&format!("{QR_SCHEME}://{QR_HOST}"))
            .map_err(|e| AppError::Internal(format!("Failed to build QR base URI: {e}")))?;

        let ips_joined = valid_ips.join(",");
        url.query_pairs_mut()
            .append_pair("v", &self.version)
            .append_pair("id", &self.device_id)
            .append_pair("name", &self.device_name)
            .append_pair("ips", &ips_joined)
            .append_pair("port", &self.port.to_string())
            .append_pair("fp", &normalized_fp)
            .append_pair("nonce", &self.nonce)
            .append_pair("pin", &self.pin);

        Ok(url.to_string())
    }

    pub fn parse(raw: &str) -> AppResult<Self> {
        let trimmed = raw.trim();
        if trimmed.is_empty() || trimmed.len() > MAX_QR_URI_LENGTH {
            return Err(AppError::Protocol(
                "QR URI is empty or exceeds maximum length.".to_string(),
            ));
        }

        let url = Url::parse(trimmed)
            .map_err(|_| AppError::Protocol("QR code is not a valid URI.".to_string()))?;

        if url.scheme() != QR_SCHEME || url.host_str() != Some(QR_HOST) {
            return Err(AppError::Protocol(
                "QR code is not a valid LanBeam pairing URI.".to_string(),
            ));
        }

        let params: HashMap<String, String> = url
            .query_pairs()
            .map(|(k, v)| (k.into_owned(), v.into_owned()))
            .collect();

        let version = params.get("v").map(String::as_str).unwrap_or("");
        if version != QR_VERSION {
            return Err(AppError::Protocol(format!(
                "Unsupported pairing QR version: {version}"
            )));
        }

        let device_id = params.get("id").map(|s| s.trim()).unwrap_or("");
        let device_name = params.get("name").map(|s| s.trim()).unwrap_or("");
        let ips_raw = params.get("ips").map(|s| s.trim()).unwrap_or("");
        let port_raw = params.get("port").map(|s| s.trim()).unwrap_or("");
        let cert_fp = params
            .get("fp")
            .map(|s| s.trim().to_ascii_lowercase())
            .unwrap_or_default();
        let nonce = params.get("nonce").map(|s| s.trim()).unwrap_or("");
        let pin = params.get("pin").map(|s| s.trim()).unwrap_or("");

        if device_id.is_empty() {
            return Err(AppError::Protocol("QR code missing device id.".to_string()));
        }
        if device_name.is_empty() {
            return Err(AppError::Protocol(
                "QR code missing device name.".to_string(),
            ));
        }

        let ips: Vec<String> = ips_raw
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .collect();
        if ips.is_empty() || ips.iter().any(|ip| !is_valid_ipv4(ip)) {
            return Err(AppError::Protocol(
                "QR code contains invalid IPv4 addresses.".to_string(),
            ));
        }

        let port = port_raw
            .parse::<u16>()
            .map_err(|_| AppError::Protocol("QR code contains an invalid port.".to_string()))?;
        if !is_valid_port(port) {
            return Err(AppError::Protocol(
                "QR code contains an invalid port.".to_string(),
            ));
        }

        if !is_valid_sha256_hex(&cert_fp) {
            return Err(AppError::Protocol(
                "QR code certificate fingerprint is invalid.".to_string(),
            ));
        }

        if nonce.is_empty() {
            return Err(AppError::Protocol(
                "QR code missing pairing nonce.".to_string(),
            ));
        }

        if !is_valid_pin(pin) {
            return Err(AppError::Protocol(
                "QR code PIN must be 6 digits.".to_string(),
            ));
        }

        Ok(Self {
            version: version.to_string(),
            device_id: device_id.to_string(),
            device_name: device_name.to_string(),
            ips,
            port,
            cert_fp,
            nonce: nonce.to_string(),
            pin: pin.to_string(),
        })
    }
}

/// Renders a crisp monochrome SVG matrix for the given QR URI.
pub fn render_qr_svg(data: &str) -> AppResult<String> {
    let code = QrCode::with_error_correction_level(data.as_bytes(), EcLevel::M)
        .map_err(|e| AppError::Internal(format!("QR generation failed: {e}")))?;
    Ok(code
        .render::<svg::Color<'_>>()
        .quiet_zone(false)
        .dark_color(svg::Color("#0B0E13"))
        .light_color(svg::Color("#F8FAFC"))
        .build())
}
