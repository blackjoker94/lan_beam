use std::fmt;
use std::io::Cursor;
use std::net::{IpAddr, Ipv4Addr};
use std::sync::Arc;

use rcgen::{CertificateParams, DnType, KeyPair, SanType, PKCS_ECDSA_P256_SHA256};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, ServerName, UnixTime};
use rustls::version::TLS13;
use rustls::{
    ClientConfig, DigitallySignedStruct, Error as TlsError, ServerConfig, SignatureScheme,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::core::error::{AppError, AppResult};
use crate::core::protocol::constants::is_valid_sha256_hex;
use crate::core::security::hmac_verifier::constant_time_eq;

/// Persisted device cryptographic identity material with redacted `Debug`.
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeviceIdentityMaterial {
    pub device_id: String,
    pub certificate_pem: String,
    pub private_key_pem: String,
    pub cert_fingerprint: String,
}

impl fmt::Debug for DeviceIdentityMaterial {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let short_fp = self.cert_fingerprint.get(..8).unwrap_or("");
        f.debug_struct("DeviceIdentityMaterial")
            .field("device_id", &self.device_id)
            .field("cert_fingerprint", &format!("{short_fp}..."))
            .field("private_key_pem", &"[REDACTED]")
            .finish()
    }
}

/// Installs the `ring` crypto provider as the process default for `rustls`.
/// Safe to call multiple times (subsequent calls are ignored).
#[allow(deprecated)]
pub fn install_crypto_provider() {
    let _ = rustls::crypto::ring::default_provider().install_default();
}

/// Generates a new ECDSA P-256 self-signed X.509 certificate matching Dart's
/// `CertificateService` identity format.
pub fn generate_identity() -> AppResult<DeviceIdentityMaterial> {
    let device_id = Uuid::new_v4().to_string();
    let mut params = CertificateParams::default();
    params
        .distinguished_name
        .push(DnType::CommonName, format!("lanbeam-{device_id}"));
    params
        .distinguished_name
        .push(DnType::OrganizationName, "LanBeam");
    params.subject_alt_names = vec![
        SanType::DnsName(
            "localhost"
                .try_into()
                .map_err(|e| AppError::Tls(format!("Invalid SAN DNS name: {e}")))?,
        ),
        SanType::IpAddress(IpAddr::V4(Ipv4Addr::LOCALHOST)),
    ];

    let key_pair = KeyPair::generate_for(&PKCS_ECDSA_P256_SHA256)
        .map_err(|e| AppError::Tls(format!("Failed to generate ECDSA P-256 keypair: {e}")))?;
    let cert = params
        .self_signed(&key_pair)
        .map_err(|e| AppError::Tls(format!("Failed to self-sign X.509 certificate: {e}")))?;

    let certificate_pem = cert.pem();
    let private_key_pem = key_pair.serialize_pem();
    let cert_fingerprint = fingerprint_from_der(cert.der().as_ref());

    Ok(DeviceIdentityMaterial {
        device_id,
        certificate_pem,
        private_key_pem,
        cert_fingerprint,
    })
}

/// Computes the 64-character lowercase hex SHA-256 digest of DER bytes.
pub fn fingerprint_from_der(der_bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(der_bytes);
    hex::encode(hasher.finalize())
}

/// Computes the 64-character lowercase hex SHA-256 digest of a PEM certificate.
pub fn fingerprint_from_pem(pem: &str) -> AppResult<String> {
    let mut cursor = Cursor::new(pem.as_bytes());
    let certs: Vec<CertificateDer<'static>> = rustls_pemfile::certs(&mut cursor)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| AppError::Tls(format!("Failed to parse certificate PEM: {e}")))?;
    let first = certs
        .first()
        .ok_or_else(|| AppError::Tls("Certificate PEM contains no certificates.".to_string()))?;
    Ok(fingerprint_from_der(first.as_ref()))
}

/// Builds a strict TLS 1.3-only `rustls::ServerConfig` using the `ring` provider.
pub fn build_tls13_server_config(
    identity: &DeviceIdentityMaterial,
) -> AppResult<Arc<ServerConfig>> {
    install_crypto_provider();

    let mut cert_cursor = Cursor::new(identity.certificate_pem.as_bytes());
    let certs: Vec<CertificateDer<'static>> = rustls_pemfile::certs(&mut cert_cursor)
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| AppError::Tls(format!("Failed to parse server cert PEM: {e}")))?;
    if certs.is_empty() {
        return Err(AppError::Tls(
            "Server certificate PEM is empty.".to_string(),
        ));
    }

    let mut key_cursor = Cursor::new(identity.private_key_pem.as_bytes());
    let private_key: PrivateKeyDer<'static> = rustls_pemfile::private_key(&mut key_cursor)
        .map_err(|e| AppError::Tls(format!("Failed to parse server private key PEM: {e}")))?
        .ok_or_else(|| AppError::Tls("Server private key PEM is empty.".to_string()))?;

    #[allow(deprecated)]
    let config =
        ServerConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
            .with_protocol_versions(&[&TLS13])
            .map_err(|e| AppError::Tls(format!("Failed to enforce TLS 1.3: {e}")))?
            .with_no_client_auth()
            .with_single_cert(certs, private_key)
            .map_err(|e| AppError::Tls(format!("Invalid TLS certificate/key pair: {e}")))?;

    Ok(Arc::new(config))
}

#[derive(Debug)]
struct PinnedCertVerifier {
    expected_fp: String,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl ServerCertVerifier for PinnedCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        let actual_fp = fingerprint_from_der(end_entity.as_ref());
        if constant_time_eq(&actual_fp, &self.expected_fp) {
            Ok(ServerCertVerified::assertion())
        } else {
            Err(TlsError::General(
                "TLS certificate fingerprint mismatch.".to_string(),
            ))
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

#[derive(Debug)]
struct TofuCapturingCertVerifier {
    captured_fp: Arc<std::sync::Mutex<Option<String>>>,
    provider: Arc<rustls::crypto::CryptoProvider>,
}

impl ServerCertVerifier for TofuCapturingCertVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, TlsError> {
        let fp = fingerprint_from_der(end_entity.as_ref());
        let mut guard = self
            .captured_fp
            .lock()
            .map_err(|_| TlsError::General("TOFU capture lock poisoned.".to_string()))?;
        *guard = Some(fp);
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, TlsError> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

/// Builds a strict TLS 1.3-only `rustls::ClientConfig` pinned to an exact
/// 64-char SHA-256 DER certificate fingerprint.
pub fn build_pinned_tls13_client_config(expected_cert_fp: &str) -> AppResult<Arc<ClientConfig>> {
    install_crypto_provider();
    let normalized = expected_cert_fp.trim().to_ascii_lowercase();
    if !is_valid_sha256_hex(&normalized) {
        return Err(AppError::Validation(
            "Invalid server certificate SHA-256 fingerprint.".to_string(),
        ));
    }

    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = ClientConfig::builder_with_provider(Arc::clone(&provider))
        .with_protocol_versions(&[&TLS13])
        .map_err(|e| AppError::Tls(format!("Failed to enforce TLS 1.3: {e}")))?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(PinnedCertVerifier {
            expected_fp: normalized,
            provider,
        }))
        .with_no_client_auth();

    Ok(Arc::new(config))
}

/// Builds a strict TLS 1.3-only `rustls::ClientConfig` that captures the peer
/// certificate DER SHA-256 fingerprint during Manual IP+PIN `/api/v1/info`
/// discovery before pinning the subsequent `/api/v1/pair/complete` request.
pub fn build_tofu_capturing_tls13_client_config(
    captured_fp: Arc<std::sync::Mutex<Option<String>>>,
) -> AppResult<Arc<ClientConfig>> {
    install_crypto_provider();

    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = ClientConfig::builder_with_provider(Arc::clone(&provider))
        .with_protocol_versions(&[&TLS13])
        .map_err(|e| AppError::Tls(format!("Failed to enforce TLS 1.3: {e}")))?
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(TofuCapturingCertVerifier {
            captured_fp,
            provider,
        }))
        .with_no_client_auth();

    Ok(Arc::new(config))
}
