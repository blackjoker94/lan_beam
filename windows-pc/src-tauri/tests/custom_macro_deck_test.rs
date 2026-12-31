use std::sync::{Arc, Mutex};

use lanbeam_hub_lib::core::error::AppResult;
use lanbeam_hub_lib::core::network::https_wss_server::Clock;
use lanbeam_hub_lib::core::network::udp_input_listener::UdpInputListener;
use lanbeam_hub_lib::core::platform::input_send_win::InMemoryInputControlService;
use lanbeam_hub_lib::domain::entities::{CustomMacro, MacroAction, MacroModifier, SystemMacroKind};
use lanbeam_hub_lib::domain::input_service::{InputPeerContext, InputService};
use tokio::sync::RwLock;

struct FixedClock;
impl Clock for FixedClock {
    fn now_ms(&self) -> i64 {
        1_767_015_000_000
    }
}

struct FakeMacroPeerCtx {
    saved: Mutex<Option<Vec<CustomMacro>>>,
    opened_urls: Mutex<Vec<String>>,
}

impl FakeMacroPeerCtx {
    fn new() -> Self {
        Self {
            saved: Mutex::new(None),
            opened_urls: Mutex::new(Vec::new()),
        }
    }
}

impl InputPeerContext for FakeMacroPeerCtx {
    fn online_peer_ids(&self) -> Vec<String> {
        vec!["phone-1".to_string()]
    }
    fn lookup_peer_auth_token(&self, device_id: &str) -> Option<String> {
        (device_id == "phone-1").then(|| "tok_123".to_string())
    }
    fn load_custom_macros(&self) -> Option<Vec<CustomMacro>> {
        self.saved.lock().unwrap().clone()
    }
    fn save_custom_macros(&self, macros: Vec<CustomMacro>) -> AppResult<()> {
        *self.saved.lock().unwrap() = Some(macros);
        Ok(())
    }
    fn open_macro_url(&self, url: &str) -> AppResult<()> {
        self.opened_urls.lock().unwrap().push(url.to_string());
        Ok(())
    }
}

#[tokio::test]
async fn custom_macro_deck_persists_validates_redacts_and_executes_by_id() {
    let input_ctl = Arc::new(InMemoryInputControlService::new());
    let udp = Arc::new(UdpInputListener::new());
    let peer_ctx = Arc::new(FakeMacroPeerCtx::new());
    let svc = InputService::new(
        input_ctl.clone(),
        udp,
        Arc::new(FixedClock),
        Arc::new(RwLock::new(None)),
        peer_ctx.clone(),
    );

    // 1. Starter macros loaded when vault is empty.
    let initial = svc.snapshot();
    assert!(!initial.macros.is_empty());

    // 2. Reject invalid key chord VK, non-http URL, and non-.exe/.lnk LaunchApp.
    let bad_vk = svc
        .upsert_macro(CustomMacro {
            id: "m-bad-vk".into(),
            label: "Bad VK".into(),
            icon: "bolt".into(),
            accent: "neutral".into(),
            action: MacroAction::KeyChord {
                virtual_key: 0x01,
                modifiers: vec![],
                key_label: "LButton".into(),
            },
        })
        .await;
    assert!(bad_vk.is_err());

    let bad_url = svc
        .upsert_macro(CustomMacro {
            id: "m-bad-url".into(),
            label: "Bad URL".into(),
            icon: "globe".into(),
            accent: "cyan".into(),
            action: MacroAction::OpenUrl {
                url: "javascript:alert(1)".into(),
            },
        })
        .await;
    assert!(bad_url.is_err());

    let bad_app = svc
        .upsert_macro(CustomMacro {
            id: "m-bad-app".into(),
            label: "Bad App".into(),
            icon: "rocket".into(),
            accent: "amber".into(),
            action: MacroAction::LaunchApp {
                exe_path: "relative/script.bat".into(),
                args: vec![],
            },
        })
        .await;
    assert!(bad_app.is_err());

    // 3. Upsert valid KeyChord, OpenUrl, and SystemAction macros and verify persistence.
    svc.upsert_macro(CustomMacro {
        id: "m-term".into(),
        label: "Terminal".into(),
        icon: "terminal".into(),
        accent: "signal".into(),
        action: MacroAction::KeyChord {
            virtual_key: 0x54,
            modifiers: vec![MacroModifier::Ctrl, MacroModifier::Shift],
            key_label: "T".into(),
        },
    })
    .await
    .expect("upsert key chord");

    let url_macro = CustomMacro {
        id: "m-docs".into(),
        label: "Docs".into(),
        icon: "globe".into(),
        accent: "cyan".into(),
        action: MacroAction::OpenUrl {
            url: "https://internal.local/secret-path".into(),
        },
    };
    let remote = url_macro.to_remote_view();
    assert!(!remote.action_summary.contains("secret-path"));
    assert_eq!(remote.action_summary, "Open Link");
    svc.upsert_macro(url_macro).await.expect("upsert url");

    svc.upsert_macro(CustomMacro {
        id: "m-lock".into(),
        label: "Lock".into(),
        icon: "lock".into(),
        accent: "danger".into(),
        action: MacroAction::SystemAction {
            action: SystemMacroKind::LockPc,
        },
    })
    .await
    .expect("upsert lock");

    assert!(peer_ctx.saved.lock().unwrap().is_some());

    // 4. Triggering by ID executes typed action; unknown ID returns error.
    let (label_t, _) = svc.trigger_macro_by_id("m-term").await.expect("run term");
    assert_eq!(label_t, "Terminal");

    let (_, _) = svc.trigger_macro_by_id("m-docs").await.expect("run docs");
    assert_eq!(
        peer_ctx.opened_urls.lock().unwrap().as_slice(),
        &["https://internal.local/secret-path".to_string()]
    );

    let (_, _) = svc.trigger_macro_by_id("m-lock").await.expect("run lock");
    assert!(svc.trigger_macro_by_id("m-does-not-exist").await.is_err());

    svc.upsert_macro(CustomMacro {
        id: "m-wake".into(),
        label: "Wake Screen".into(),
        icon: "monitor".into(),
        accent: "signal".into(),
        action: MacroAction::SystemAction {
            action: SystemMacroKind::WakeScreen,
        },
    })
    .await
    .expect("upsert wake screen");
    let (label_w, _) = svc.trigger_macro_by_id("m-wake").await.expect("run wake");
    assert_eq!(label_w, "Wake Screen");
    assert!(input_ctl.recorded_actions().contains(
        &lanbeam_hub_lib::core::platform::input_send_win::RecordedInputAction::MovieHotkey(
            lanbeam_hub_lib::core::platform::input_send_win::MovieHotkey::ScreenWake,
        )
    ));

    // 5. Delete and Reset Defaults work cleanly.
    let after_del = svc.delete_macro("m-term").await.expect("delete");
    assert!(!after_del.macros.iter().any(|m| m.id == "m-term"));

    let after_reset = svc.reset_default_macros().await.expect("reset");
    assert!(!after_reset.macros.is_empty());
}
