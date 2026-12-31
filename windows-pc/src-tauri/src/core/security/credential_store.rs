use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Arc;

use serde::{Deserialize, Serialize};

use super::cert_service::DeviceIdentityMaterial;
use crate::core::error::{AppError, AppResult};
use crate::domain::entities::{
    CaptureSettings, ContinuitySettings, CustomMacro, MeshSyncRule, PinnedMediaRoot,
    StoredTrustedDevice,
};

/// Persisted encrypted vault holding the local TLS identity, paired device
/// credentials, and selected active target PC/phone.
#[derive(Debug, Default, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VaultData {
    pub identity: Option<DeviceIdentityMaterial>,
    pub trusted_devices: HashMap<String, StoredTrustedDevice>,
    pub active_target_id: Option<String>,
    #[serde(default)]
    pub auto_sync_peer_ids: HashSet<String>,
    #[serde(default)]
    pub download_directory: Option<String>,
    #[serde(default)]
    pub continuity_settings: Option<ContinuitySettings>,
    #[serde(default)]
    pub mesh_sync_rules: Vec<MeshSyncRule>,
    #[serde(default)]
    pub pinned_media_roots: Vec<PinnedMediaRoot>,
    #[serde(default)]
    pub capture_settings: Option<CaptureSettings>,
    #[serde(default)]
    pub custom_macros: Option<Vec<CustomMacro>>,
}

/// Abstract credential store enabling deterministic in-memory unit/integration tests.
pub trait CredentialStore: Send + Sync {
    fn load(&self) -> AppResult<VaultData>;
    fn save(&self, vault: &VaultData) -> AppResult<()>;
}

/// Thread-safe in-memory store used in deterministic tests.
#[derive(Default)]
pub struct InMemoryCredentialStore {
    inner: std::sync::Mutex<VaultData>,
}

impl InMemoryCredentialStore {
    pub fn new() -> Self {
        Self::default()
    }
}

impl CredentialStore for InMemoryCredentialStore {
    fn load(&self) -> AppResult<VaultData> {
        let guard = self
            .inner
            .lock()
            .map_err(|_| AppError::Storage("In-memory store lock poisoned.".to_string()))?;
        Ok(guard.clone())
    }

    fn save(&self, vault: &VaultData) -> AppResult<()> {
        let mut guard = self
            .inner
            .lock()
            .map_err(|_| AppError::Storage("In-memory store lock poisoned.".to_string()))?;
        *guard = vault.clone();
        Ok(())
    }
}

/// Windows DPAPI-encrypted vault persisted atomically at
/// `%LOCALAPPDATA%\LanBeam\vault.dpapi` (or a custom path in tests).
/// Avoids Windows Credential Manager's 2.5 KB per-entry size cap.
pub struct DpapiCredentialStore {
    path: PathBuf,
    guard: Arc<std::sync::Mutex<()>>,
}

impl DpapiCredentialStore {
    pub fn new(path: PathBuf) -> Self {
        Self {
            path,
            guard: Arc::new(std::sync::Mutex::new(())),
        }
    }

    pub fn default_windows_path() -> AppResult<PathBuf> {
        let base = dirs::data_local_dir().ok_or_else(|| {
            AppError::Storage("Unable to resolve local application data directory.".to_string())
        })?;
        Ok(base.join("LanBeam").join("vault.dpapi"))
    }

    pub fn path(&self) -> &PathBuf {
        &self.path
    }
}

impl CredentialStore for DpapiCredentialStore {
    fn load(&self) -> AppResult<VaultData> {
        let _lock = self
            .guard
            .lock()
            .map_err(|_| AppError::Storage("Vault lock poisoned.".to_string()))?;
        if !self.path.exists() {
            return Ok(VaultData::default());
        }
        let ciphertext = std::fs::read(&self.path)
            .map_err(|e| AppError::Storage(format!("Failed to read vault file: {e}")))?;
        let plaintext = platform_unprotect(&ciphertext)?;
        serde_json::from_slice(&plaintext)
            .map_err(|e| AppError::Storage(format!("Failed to decode vault payload: {e}")))
    }

    fn save(&self, vault: &VaultData) -> AppResult<()> {
        let _lock = self
            .guard
            .lock()
            .map_err(|_| AppError::Storage("Vault lock poisoned.".to_string()))?;
        let plaintext = serde_json::to_vec(vault)
            .map_err(|e| AppError::Storage(format!("Failed to serialize vault: {e}")))?;
        let ciphertext = platform_protect(&plaintext)?;

        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| AppError::Storage(format!("Failed to create vault directory: {e}")))?;
        }

        let tmp_path = self.path.with_extension("dpapi.tmp");
        std::fs::write(&tmp_path, &ciphertext)
            .map_err(|e| AppError::Storage(format!("Failed to write temporary vault file: {e}")))?;
        std::fs::rename(&tmp_path, &self.path)
            .map_err(|e| AppError::Storage(format!("Failed to commit vault file: {e}")))?;
        Ok(())
    }
}

#[cfg(windows)]
fn platform_protect(plaintext: &[u8]) -> AppResult<Vec<u8>> {
    use windows::Win32::Foundation::LocalFree;
    use windows::Win32::Security::Cryptography::{
        CryptProtectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    struct LocalMemGuard(*mut core::ffi::c_void);
    impl Drop for LocalMemGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    let _ = LocalFree(Some(windows::Win32::Foundation::HLOCAL(self.0)));
                }
            }
        }
    }

    let data_in = CRYPT_INTEGER_BLOB {
        cbData: u32::try_from(plaintext.len())
            .map_err(|_| AppError::Storage("Vault payload exceeds u32 size limit.".to_string()))?,
        pbData: plaintext.as_ptr() as *mut u8,
    };
    let mut data_out = CRYPT_INTEGER_BLOB::default();

    unsafe {
        CryptProtectData(
            &data_in,
            None,
            None,
            None,
            None,
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut data_out,
        )
        .map_err(|e| AppError::Storage(format!("DPAPI CryptProtectData failed: {e}")))?;
    }

    let _guard = LocalMemGuard(data_out.pbData.cast());
    if data_out.pbData.is_null() {
        return Err(AppError::Storage(
            "DPAPI returned empty ciphertext buffer.".to_string(),
        ));
    }
    let slice = unsafe { std::slice::from_raw_parts(data_out.pbData, data_out.cbData as usize) };
    Ok(slice.to_vec())
}

#[cfg(windows)]
fn platform_unprotect(ciphertext: &[u8]) -> AppResult<Vec<u8>> {
    use windows::Win32::Foundation::LocalFree;
    use windows::Win32::Security::Cryptography::{
        CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    struct LocalMemGuard(*mut core::ffi::c_void);
    impl Drop for LocalMemGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    let _ = LocalFree(Some(windows::Win32::Foundation::HLOCAL(self.0)));
                }
            }
        }
    }

    let data_in = CRYPT_INTEGER_BLOB {
        cbData: u32::try_from(ciphertext.len())
            .map_err(|_| AppError::Storage("Vault ciphertext exceeds u32 limit.".to_string()))?,
        pbData: ciphertext.as_ptr() as *mut u8,
    };
    let mut data_out = CRYPT_INTEGER_BLOB::default();

    unsafe {
        CryptUnprotectData(
            &data_in,
            None,
            None,
            None,
            None,
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut data_out,
        )
        .map_err(|e| AppError::Storage(format!("DPAPI CryptUnprotectData failed: {e}")))?;
    }

    let _guard = LocalMemGuard(data_out.pbData.cast());
    if data_out.pbData.is_null() {
        return Err(AppError::Storage(
            "DPAPI returned empty plaintext buffer.".to_string(),
        ));
    }
    let slice = unsafe { std::slice::from_raw_parts(data_out.pbData, data_out.cbData as usize) };
    Ok(slice.to_vec())
}

#[cfg(not(windows))]
fn platform_protect(_plaintext: &[u8]) -> AppResult<Vec<u8>> {
    Err(AppError::Platform(
        "DPAPI credential storage is only supported on Windows.".to_string(),
    ))
}

#[cfg(not(windows))]
fn platform_unprotect(_ciphertext: &[u8]) -> AppResult<Vec<u8>> {
    Err(AppError::Platform(
        "DPAPI credential storage is only supported on Windows.".to_string(),
    ))
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;
    use crate::core::security::cert_service::generate_identity;

    #[test]
    fn dpapi_round_trip_encrypts_vault_without_plaintext_leak() {
        let dir = tempfile::tempdir().expect("tempdir");
        let path = dir.path().join("vault.dpapi");
        let store = DpapiCredentialStore::new(path.clone());

        let identity = generate_identity().expect("generate identity");
        let secret_token = "tok_super_secret_dpapi_test_value_999";
        let mut vault = VaultData {
            identity: Some(identity.clone()),
            trusted_devices: HashMap::new(),
            active_target_id: Some("phone-1".to_string()),
            auto_sync_peer_ids: HashSet::new(),
            download_directory: None,
            continuity_settings: None,
            mesh_sync_rules: Vec::new(),
            pinned_media_roots: Vec::new(),
            capture_settings: None,
            custom_macros: None,
        };
        vault.trusted_devices.insert(
            "phone-1".to_string(),
            StoredTrustedDevice {
                device_id: "phone-1".to_string(),
                device_name: "Pixel-8".to_string(),
                platform: "android".to_string(),
                cert_fingerprint: "a".repeat(64),
                auth_token: secret_token.to_string(),
                last_known_host: "192.168.1.42".to_string(),
                last_known_port: 45821,
                capabilities: vec!["pairing.v1".to_string()],
                mac_address: None,
                paired_at_ms: 1_767_012_000_000,
                last_seen_at_ms: 1_767_012_000_000,
                outbound_mesh: false,
            },
        );

        store.save(&vault).expect("save vault");
        let raw_bytes = std::fs::read(&path).expect("read encrypted vault");
        let raw_lossy = String::from_utf8_lossy(&raw_bytes);
        assert!(
            !raw_lossy.contains(secret_token),
            "DPAPI ciphertext must never contain raw authToken"
        );
        assert!(
            !raw_lossy.contains("BEGIN PRIVATE KEY"),
            "DPAPI ciphertext must never contain raw private key PEM"
        );

        let loaded = store.load().expect("load vault");
        assert_eq!(loaded.active_target_id.as_deref(), Some("phone-1"));
        assert_eq!(loaded.trusted_devices["phone-1"].auth_token, secret_token);
        assert_eq!(
            loaded.identity.expect("identity").cert_fingerprint,
            identity.cert_fingerprint
        );
    }
}
