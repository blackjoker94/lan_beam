use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::sync::Arc;

use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::https_wss_server::{
    HttpsWssServer, ServerCallbacks, ServerPairingSessionState,
};
use lanbeam_hub_lib::core::security::cert_service::{
    fingerprint_from_der, generate_identity, install_crypto_provider,
};
use lanbeam_hub_lib::core::security::hmac_verifier::constant_time_eq;
use lanbeam_hub_lib::domain::entities::StoredTrustedDevice;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, Error as TlsError, SignatureScheme};
use tokio_util::sync::CancellationToken;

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
                "TLS certificate fingerprint mismatch".into(),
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

struct NoopCallbacks;

impl ServerCallbacks for NoopCallbacks {
    fn lookup_client_auth(&self, _device_id: &str) -> Option<String> {
        None
    }
    fn on_client_paired(&self, _credential: StoredTrustedDevice) -> AppResult<()> {
        Ok(())
    }
    fn on_client_revoked(&self, _device_id: &str) -> AppResult<()> {
        Ok(())
    }
    fn on_pairing_session_changed(&self, _session: Option<ServerPairingSessionState>) {}
    fn on_connected_clients_changed(&self, _client_ids: HashSet<String>) {}
}

#[allow(deprecated)]
fn build_pinned_client(expected_fp: &str) -> reqwest::Client {
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let tls_config = ClientConfig::builder_with_provider(Arc::clone(&provider))
        .with_safe_default_protocol_versions()
        .expect("tls versions")
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(PinnedCertVerifier {
            expected_fp: expected_fp.to_string(),
            provider,
        }))
        .with_no_client_auth();

    reqwest::Client::builder()
        .use_preconfigured_tls(tls_config)
        .build()
        .expect("reqwest client")
}

#[tokio::test]
async fn pinned_tls13_accepts_matching_fingerprint_and_rejects_mismatch() {
    install_crypto_provider();
    let identity = generate_identity().expect("identity");
    let cancel = CancellationToken::new();
    let server = HttpsWssServer::with_defaults(
        identity.clone(),
        "Test-PC".to_string(),
        Some("AA:BB:CC:DD:EE:FF".to_string()),
        Arc::new(NoopCallbacks),
    );
    let port = server
        .start(
            SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), 0),
            cancel.clone(),
        )
        .await
        .expect("start server");

    let url = format!("https://127.0.0.1:{port}/api/v1/info");

    // Matching certFp succeeds.
    let good_client = build_pinned_client(&identity.cert_fingerprint);
    let res = good_client.get(&url).send().await.expect("pinned GET");
    assert_eq!(res.status(), reqwest::StatusCode::OK);
    let json: serde_json::Value = res.json().await.expect("json");
    assert_eq!(json["certFp"], identity.cert_fingerprint);
    assert_eq!(json["deviceId"], identity.device_id);
    assert_eq!(json["proto"], "lanbeam/1");

    // Mismatched certFp fails TLS handshake.
    let bad_client = build_pinned_client(&"0".repeat(64));
    let err = bad_client.get(&url).send().await;
    assert!(err.is_err(), "expected TLS pin rejection");

    cancel.cancel();
}
