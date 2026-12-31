use std::path::Path;
use std::sync::Arc;

use lanbeam_hub_lib::core::network::nic_enumerator::{NetworkInterfaceEndpoint, NicEnumerator};
use lanbeam_hub_lib::core::platform::autostart_win::{
    format_autostart_command, is_minimized_launch_arg, is_valid_autostart_value,
    InMemoryAutostartService,
};
use lanbeam_hub_lib::core::platform::clipboard_win::InMemoryClipboardProvider;
use lanbeam_hub_lib::core::security::credential_store::InMemoryCredentialStore;
use lanbeam_hub_lib::domain::services::HubService;
use tokio_util::sync::CancellationToken;

struct DummyNicEnumerator;

impl NicEnumerator for DummyNicEnumerator {
    fn active_ipv4_endpoints(&self) -> Vec<NetworkInterfaceEndpoint> {
        vec![NetworkInterfaceEndpoint {
            interface_name: "Ethernet".to_string(),
            ip_address: "192.168.1.10".to_string(),
            broadcast_address: "192.168.1.255".to_string(),
            gateway_candidate: "192.168.1.1".to_string(),
            mac_address: None,
            is_virtual: false,
        }]
    }
}

#[test]
fn format_autostart_command_quotes_path_and_appends_minimized() {
    let path = Path::new(r"C:\Program Files\LanBeam\lanbeam-hub.exe");
    assert_eq!(
        format_autostart_command(path),
        "\"C:\\Program Files\\LanBeam\\lanbeam-hub.exe\" --minimized"
    );
}

#[test]
fn is_minimized_launch_arg_detects_supported_flags() {
    assert!(is_minimized_launch_arg(["lanbeam-hub.exe", "--minimized"]));
    assert!(is_minimized_launch_arg(["lanbeam-hub.exe", "--autostart"]));
    assert!(is_minimized_launch_arg(["--MINIMIZED"]));
    assert!(!is_minimized_launch_arg(["lanbeam-hub.exe"]));
    assert!(!is_minimized_launch_arg(Vec::<&str>::new()));
}

#[test]
fn is_valid_autostart_value_rejects_blank_and_nul_only_strings() {
    assert!(!is_valid_autostart_value(""));
    assert!(!is_valid_autostart_value("\0\0"));
    assert!(!is_valid_autostart_value("   \0"));
    assert!(is_valid_autostart_value(
        "\"C:\\Program Files\\LanBeam\\lanbeam-hub.exe\" --minimized\0"
    ));
}

#[test]
fn hub_service_toggles_autostart_and_broadcasts_snapshot() {
    let autostart = Arc::new(InMemoryAutostartService::new(false));
    let cancel = CancellationToken::new();
    let hub = HubService::with_autostart(
        Arc::new(InMemoryCredentialStore::new()),
        Arc::new(DummyNicEnumerator),
        Arc::new(InMemoryClipboardProvider::default()),
        autostart,
        cancel.clone(),
    );

    let mut rx = hub.subscribe();
    assert!(!hub.is_autostart_enabled());
    assert!(!hub.snapshot().autostart_enabled);

    let enabled = hub.set_autostart_enabled(true).expect("enable autostart");
    assert!(enabled);
    assert!(hub.is_autostart_enabled());
    assert!(rx.has_changed().unwrap_or(false));
    assert!(rx.borrow_and_update().autostart_enabled);

    let disabled = hub.set_autostart_enabled(false).expect("disable autostart");
    assert!(!disabled);
    assert!(!hub.snapshot().autostart_enabled);
    cancel.cancel();
}
