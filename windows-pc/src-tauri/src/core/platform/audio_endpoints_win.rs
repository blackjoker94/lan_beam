use std::sync::{Arc, Mutex};

use serde::{Deserialize, Serialize};

/// Pure-Rust audio output endpoint category matching Dart `AudioEndpointCategory`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AudioEndpointCategory {
    Speakers,
    Headphones,
    HdmiTv,
    Bluetooth,
    Usb,
    Other,
}

impl AudioEndpointCategory {
    pub fn wire_value(self) -> &'static str {
        match self {
            Self::Speakers => "speakers",
            Self::Headphones => "headphones",
            Self::HdmiTv => "hdmi_tv",
            Self::Bluetooth => "bluetooth",
            Self::Usb => "usb",
            Self::Other => "other",
        }
    }

    pub fn try_parse(raw: &str) -> Option<Self> {
        match raw.trim() {
            "speakers" => Some(Self::Speakers),
            "headphones" => Some(Self::Headphones),
            "hdmi_tv" => Some(Self::HdmiTv),
            "bluetooth" => Some(Self::Bluetooth),
            "usb" => Some(Self::Usb),
            "other" => Some(Self::Other),
            _ => None,
        }
    }
}

/// Snapshot of a local OS audio output endpoint.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalAudioEndpoint {
    pub id: String,
    pub name: String,
    pub category: AudioEndpointCategory,
    pub is_default: bool,
}

/// Classifies a Windows friendly endpoint name into an icon category.
pub fn classify_audio_endpoint(friendly_name: &str) -> AudioEndpointCategory {
    let lower = friendly_name.to_ascii_lowercase();
    if lower.contains("headphone")
        || lower.contains("headset")
        || lower.contains("earbud")
        || lower.contains("airpods")
        || lower.contains("buds")
    {
        return AudioEndpointCategory::Headphones;
    }
    if lower.contains("hdmi")
        || lower.contains("displayport")
        || lower.contains("nvidia")
        || lower.contains("amd high definition")
        || lower.contains("oled")
        || lower.contains("tv")
        || lower.contains("monitor")
    {
        return AudioEndpointCategory::HdmiTv;
    }
    if lower.contains("bluetooth") || lower.contains("bt ") {
        return AudioEndpointCategory::Bluetooth;
    }
    if lower.contains("speaker") || lower.contains("realtek") || lower.contains("line") {
        return AudioEndpointCategory::Speakers;
    }
    if lower.contains("usb") || lower.contains("dac") {
        return AudioEndpointCategory::Usb;
    }
    AudioEndpointCategory::Other
}

/// Splits `"Speakers (Realtek High Definition Audio)"` into
/// `("Speakers", "Realtek High Definition Audio")`.
pub fn split_audio_endpoint_name(friendly_name: &str) -> (String, String) {
    let trimmed = friendly_name.trim();
    if let (Some(open), Some(close)) = (trimmed.find('('), trimmed.rfind(')')) {
        if open > 0 && close > open {
            let title = trimmed[..open].trim();
            let subtitle = trimmed[open + 1..close].trim();
            if !title.is_empty() {
                return (title.to_string(), subtitle.to_string());
            }
        }
    }
    (trimmed.to_string(), String::new())
}

/// Platform abstraction for listing and switching Windows default audio outputs.
pub trait AudioOutputService: Send + Sync {
    fn list_outputs(&self) -> Vec<LocalAudioEndpoint>;
    fn set_default_output(&self, endpoint_id: &str) -> bool;
}

/// Production Windows Core Audio implementation (`IMMDeviceEnumerator` + `IPolicyConfig`).
#[derive(Debug, Default)]
pub struct WindowsAudioOutputService;

impl WindowsAudioOutputService {
    pub fn new() -> Self {
        Self
    }
}

impl AudioOutputService for WindowsAudioOutputService {
    fn list_outputs(&self) -> Vec<LocalAudioEndpoint> {
        #[cfg(windows)]
        {
            win32_audio::list_outputs()
        }
        #[cfg(not(windows))]
        {
            Vec::new()
        }
    }

    fn set_default_output(&self, endpoint_id: &str) -> bool {
        #[cfg(windows)]
        {
            win32_audio::set_default_output(endpoint_id)
        }
        #[cfg(not(windows))]
        {
            let _ = endpoint_id;
            false
        }
    }
}

/// Deterministic in-memory mock for unit and WSS integration tests.
#[derive(Clone, Default)]
pub struct InMemoryAudioOutputService {
    endpoints: Arc<Mutex<Vec<LocalAudioEndpoint>>>,
}

impl InMemoryAudioOutputService {
    pub fn new(endpoints: Vec<LocalAudioEndpoint>) -> Self {
        Self {
            endpoints: Arc::new(Mutex::new(endpoints)),
        }
    }
}

impl AudioOutputService for InMemoryAudioOutputService {
    fn list_outputs(&self) -> Vec<LocalAudioEndpoint> {
        self.endpoints
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    fn set_default_output(&self, endpoint_id: &str) -> bool {
        let mut guard = self.endpoints.lock().unwrap_or_else(|e| e.into_inner());
        if !guard.iter().any(|e| e.id == endpoint_id) {
            return false;
        }
        for ep in guard.iter_mut() {
            ep.is_default = ep.id == endpoint_id;
        }
        true
    }
}

#[cfg(windows)]
mod win32_audio {
    use std::ffi::c_void;

    use windows::core::{IUnknown, Interface, GUID, HRESULT, HSTRING, PCWSTR, PWSTR};
    use windows::Win32::Foundation::{PROPERTYKEY, S_FALSE, S_OK};
    use windows::Win32::Media::Audio::{
        eMultimedia, eRender, IMMDeviceEnumerator, MMDeviceEnumerator, DEVICE_STATE_ACTIVE,
    };
    use windows::Win32::System::Com::StructuredStorage::{PropVariantClear, PROPVARIANT};
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_ALL,
        COINIT_APARTMENTTHREADED, STGM_READ,
    };
    use windows::Win32::System::Variant::VT_LPWSTR;

    use super::{classify_audio_endpoint, LocalAudioEndpoint};
    use crate::core::protocol::constants::MAX_AUDIO_ENDPOINTS;

    const CLSID_POLICY_CONFIG_CLIENT: GUID =
        GUID::from_u128(0x870af99c_171d_4f9e_af0d_e63df40c2bc9);
    const IID_IPOLICY_CONFIG: GUID = GUID::from_u128(0xf8679f50_850a_41cf_9c72_430f290290c8);
    const PKEY_DEVICE_FRIENDLY_NAME: PROPERTYKEY = PROPERTYKEY {
        fmtid: GUID::from_u128(0xa45c254e_df1c_4efd_8020_67d146a850e0),
        pid: 14,
    };

    struct ComGuard {
        should_uninit: bool,
    }
    impl Drop for ComGuard {
        fn drop(&mut self) {
            if self.should_uninit {
                unsafe { CoUninitialize() };
            }
        }
    }

    struct CoTaskMemPwstr(PWSTR);
    impl Drop for CoTaskMemPwstr {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CoTaskMemFree(Some(self.0 .0.cast())) };
            }
        }
    }

    struct PropVariantGuard(PROPVARIANT);
    impl Drop for PropVariantGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = PropVariantClear(&mut self.0);
            }
        }
    }

    struct RawComGuard(*mut c_void);
    impl Drop for RawComGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    let vtbl = *(self.0 as *mut *mut *const c_void);
                    let release: unsafe extern "system" fn(*mut c_void) -> u32 =
                        std::mem::transmute(*vtbl.add(2));
                    let _ = release(self.0);
                }
            }
        }
    }

    pub fn list_outputs() -> Vec<LocalAudioEndpoint> {
        unsafe {
            let hr = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
            let should_uninit = hr == S_OK || hr == S_FALSE;
            let _guard = ComGuard { should_uninit };
            if !should_uninit && hr.0 != 0x8001_0106u32 as i32 {
                return Vec::new();
            }

            let Ok(enumerator): Result<IMMDeviceEnumerator, _> =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)
            else {
                return Vec::new();
            };

            let default_id = enumerator
                .GetDefaultAudioEndpoint(eRender, eMultimedia)
                .ok()
                .and_then(|dev| dev.GetId().ok())
                .and_then(|raw| {
                    let pw = CoTaskMemPwstr(raw);
                    pw.0.to_string().ok()
                })
                .unwrap_or_default();

            let Ok(collection) = enumerator.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE) else {
                return Vec::new();
            };
            let Ok(count) = collection.GetCount() else {
                return Vec::new();
            };
            let limit = count.min(MAX_AUDIO_ENDPOINTS as u32);
            let mut results = Vec::new();

            for idx in 0..limit {
                let Ok(device) = collection.Item(idx) else {
                    continue;
                };
                let Ok(raw_id) = device.GetId() else {
                    continue;
                };
                let pw_id = CoTaskMemPwstr(raw_id);
                let Ok(id) = pw_id.0.to_string() else {
                    continue;
                };
                if id.is_empty() {
                    continue;
                }

                let mut name = id.clone();
                if let Ok(store) = device.OpenPropertyStore(STGM_READ) {
                    if let Ok(pv) = store.GetValue(&PKEY_DEVICE_FRIENDLY_NAME) {
                        let pv_guard = PropVariantGuard(pv);
                        let inner = &pv_guard.0.Anonymous.Anonymous;
                        if inner.vt == VT_LPWSTR && !inner.Anonymous.pwszVal.is_null() {
                            if let Ok(friendly) = inner.Anonymous.pwszVal.to_string() {
                                if !friendly.trim().is_empty() {
                                    name = friendly;
                                }
                            }
                        }
                    }
                }

                results.push(LocalAudioEndpoint {
                    category: classify_audio_endpoint(&name),
                    is_default: id == default_id,
                    id,
                    name,
                });
            }

            results
        }
    }

    pub fn set_default_output(endpoint_id: &str) -> bool {
        let trimmed = endpoint_id.trim();
        if trimmed.is_empty() {
            return false;
        }
        unsafe {
            let hr = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
            let should_uninit = hr == S_OK || hr == S_FALSE;
            let _guard = ComGuard { should_uninit };
            if !should_uninit && hr.0 != 0x8001_0106u32 as i32 {
                return false;
            }

            let Ok(unknown): Result<IUnknown, _> =
                CoCreateInstance(&CLSID_POLICY_CONFIG_CLIENT, None, CLSCTX_ALL)
            else {
                return false;
            };

            let mut raw_policy: *mut c_void = std::ptr::null_mut();
            let qi_hr = (Interface::vtable(&unknown).QueryInterface)(
                Interface::as_raw(&unknown),
                &IID_IPOLICY_CONFIG,
                &mut raw_policy,
            );
            if qi_hr.is_err() || raw_policy.is_null() {
                return false;
            }
            let _policy_guard = RawComGuard(raw_policy);

            let vtbl = *(raw_policy as *mut *mut *const c_void);
            let set_default_fn: unsafe extern "system" fn(*mut c_void, PCWSTR, u32) -> HRESULT =
                std::mem::transmute(*vtbl.add(13));

            let hid = HSTRING::from(trimmed);
            let mut ok = true;
            // Roles: 0 = eConsole, 1 = eMultimedia, 2 = eCommunications
            for role in 0u32..3 {
                if set_default_fn(raw_policy, PCWSTR(hid.as_ptr()), role).is_err() {
                    ok = false;
                }
            }
            ok
        }
    }
}
