use lanbeam_hub_lib::core::platform::input_send_win::{
    input_router, HotkeyDispatchPlan, MovieHotkey, SpecialKey,
};
use lanbeam_hub_lib::core::platform::media_control_win::{DetectedPlayerWindow, MediaPlayerKind};
use lanbeam_hub_lib::core::protocol::constants::MAX_POINTER_DELTA;

#[test]
fn clamps_deltas_and_scales_pointer_with_velocity_acceleration() {
    assert_eq!(input_router::clamp_delta(9999), MAX_POINTER_DELTA);
    assert_eq!(input_router::clamp_delta(-9999), -MAX_POINTER_DELTA);
    assert_eq!(input_router::clamp_delta_f64(12.6), 13);
    assert_eq!(input_router::clamp_delta_f64(f64::NAN), 0);

    let (slow_x, _) = input_router::scale_pointer_delta(2.0, 0.0, 1.5);
    let (fast_x, _) = input_router::scale_pointer_delta(30.0, 0.0, 1.5);
    assert!(slow_x > 0);
    assert!(fast_x > slow_x * 15);
}

#[test]
fn maps_special_keys_to_win32_virtual_keys() {
    assert_eq!(
        input_router::map_special_key_to_vk(SpecialKey::Enter),
        input_router::VK_RETURN
    );
    assert_eq!(
        input_router::map_special_key_to_vk(SpecialKey::Backspace),
        input_router::VK_BACK
    );
    assert_eq!(
        input_router::map_special_key_to_vk(SpecialKey::Escape),
        input_router::VK_ESCAPE
    );
    assert_eq!(
        input_router::map_special_key_to_vk(SpecialKey::Tab),
        input_router::VK_TAB
    );
    assert_eq!(
        input_router::map_special_key_to_vk(SpecialKey::Space),
        input_router::VK_SPACE
    );
}

#[test]
fn plans_player_aware_movie_hotkeys() {
    let pot = DetectedPlayerWindow {
        hwnd: 10,
        process_name: "PotPlayerMini64.exe".into(),
        window_class: "PotPlayer64".into(),
        title: "Movie - PotPlayer".into(),
        kind: MediaPlayerKind::PotPlayer,
        is_foreground: true,
    };
    let mpc = DetectedPlayerWindow {
        hwnd: 20,
        process_name: "mpc-hc64.exe".into(),
        window_class: "MediaPlayerClassicW".into(),
        title: "Film.mkv".into(),
        kind: MediaPlayerKind::Mpc,
        is_foreground: true,
    };
    let vlc = DetectedPlayerWindow {
        hwnd: 30,
        process_name: "vlc.exe".into(),
        window_class: "Qt5QWindowIcon".into(),
        title: "Show - VLC media player".into(),
        kind: MediaPlayerKind::Vlc,
        is_foreground: true,
    };
    let mpv = DetectedPlayerWindow {
        hwnd: 40,
        process_name: "mpv.exe".into(),
        window_class: "mpv".into(),
        title: "Anime.mkv".into(),
        kind: MediaPlayerKind::Mpv,
        is_foreground: true,
    };
    let browser = DetectedPlayerWindow {
        hwnd: 50,
        process_name: "brave.exe".into(),
        window_class: "Chrome_WidgetWin_1".into(),
        title: "YouTube - Brave".into(),
        kind: MediaPlayerKind::Browser,
        is_foreground: true,
    };

    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::ScreenOff, Some(&pot)),
        HotkeyDispatchPlan::MonitorPowerOff
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::ScreenWake, Some(&pot)),
        HotkeyDispatchPlan::MonitorWake
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::ScreenWake, None),
        HotkeyDispatchPlan::MonitorWake
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::Fullscreen, Some(&pot)),
        HotkeyDispatchPlan::KeyChord {
            target_hwnd: Some(10),
            virtual_key: input_router::VK_RETURN,
            modifier_keys: Vec::new(),
        }
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::Fullscreen, Some(&mpc)),
        HotkeyDispatchPlan::KeyChord {
            target_hwnd: Some(20),
            virtual_key: input_router::VK_RETURN,
            modifier_keys: vec![input_router::VK_MENU],
        }
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::Fullscreen, Some(&browser)),
        HotkeyDispatchPlan::KeyChord {
            target_hwnd: Some(50),
            virtual_key: input_router::VK_KEY_F,
            modifier_keys: Vec::new(),
        }
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::Subtitles, Some(&pot)),
        HotkeyDispatchPlan::KeyChord {
            target_hwnd: Some(10),
            virtual_key: input_router::VK_KEY_L,
            modifier_keys: Vec::new(),
        }
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::Subtitles, Some(&browser)),
        HotkeyDispatchPlan::KeyChord {
            target_hwnd: Some(50),
            virtual_key: input_router::VK_KEY_C,
            modifier_keys: Vec::new(),
        }
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::AudioTrack, Some(&vlc)),
        HotkeyDispatchPlan::KeyChord {
            target_hwnd: Some(30),
            virtual_key: input_router::VK_KEY_B,
            modifier_keys: Vec::new(),
        }
    );
    assert_eq!(
        input_router::plan_movie_hotkey(MovieHotkey::AudioTrack, Some(&mpv)),
        HotkeyDispatchPlan::KeyChord {
            target_hwnd: Some(40),
            virtual_key: input_router::VK_KEY_3,
            modifier_keys: vec![input_router::VK_SHIFT],
        }
    );
}
