use lanbeam_hub_lib::core::platform::media_control_win::{
    media_router, DetectedPlayerWindow, MediaDispatchPlan, MediaPlayerKind,
};

#[test]
fn classifies_players_browsers_and_unknown_windows() {
    assert_eq!(
        media_router::classify_player("PotPlayerMini64.exe", "PotPlayer64", "Movie - PotPlayer"),
        MediaPlayerKind::PotPlayer
    );
    assert_eq!(
        media_router::classify_player("custom.exe", "PotPlayer", "Clip"),
        MediaPlayerKind::PotPlayer
    );
    assert_eq!(
        media_router::classify_player("mpc-hc64.exe", "MediaPlayerClassicW", "Show.mkv"),
        MediaPlayerKind::Mpc
    );
    assert_eq!(
        media_router::classify_player("mpc-be64.exe", "Other", "Show.mkv"),
        MediaPlayerKind::Mpc
    );
    assert_eq!(
        media_router::classify_player("vlc.exe", "Qt5QWindowIcon", "Concert - VLC media player"),
        MediaPlayerKind::Vlc
    );
    assert_eq!(
        media_router::classify_player("mpv.exe", "mpv", "Anime.mkv"),
        MediaPlayerKind::Mpv
    );
    assert_eq!(
        media_router::classify_player("Spotify.exe", "Chrome_WidgetWin_0", "Track Name"),
        MediaPlayerKind::Spotify
    );
    assert_eq!(
        media_router::classify_player(
            "chrome.exe",
            "Chrome_WidgetWin_1",
            "YouTube - Google Chrome"
        ),
        MediaPlayerKind::Browser
    );
    assert_eq!(
        media_router::classify_player("explorer.exe", "CabinetWClass", "Downloads"),
        MediaPlayerKind::Unknown
    );
}

#[test]
fn select_best_player_prefers_foreground_and_media_browser_hints() {
    let bg_pot = DetectedPlayerWindow {
        hwnd: 100,
        process_name: "PotPlayerMini64.exe".into(),
        window_class: "PotPlayer64".into(),
        title: "Movie - PotPlayer".into(),
        kind: MediaPlayerKind::PotPlayer,
        is_foreground: false,
    };
    let fg_vlc = DetectedPlayerWindow {
        hwnd: 200,
        process_name: "vlc.exe".into(),
        window_class: "Qt5QWindowIcon".into(),
        title: "Video - VLC media player".into(),
        kind: MediaPlayerKind::Vlc,
        is_foreground: true,
    };
    assert_eq!(
        media_router::select_best_player(&[bg_pot, fg_vlc.clone()]),
        Some(fg_vlc)
    );

    let generic_tab = DetectedPlayerWindow {
        hwnd: 1,
        process_name: "chrome.exe".into(),
        window_class: "Chrome_WidgetWin_1".into(),
        title: "Docs - Google Chrome".into(),
        kind: MediaPlayerKind::Browser,
        is_foreground: false,
    };
    let yt_tab = DetectedPlayerWindow {
        hwnd: 2,
        process_name: "chrome.exe".into(),
        window_class: "Chrome_WidgetWin_1".into(),
        title: "Lofi Beats - YouTube - Google Chrome".into(),
        kind: MediaPlayerKind::Browser,
        is_foreground: false,
    };
    assert_eq!(
        media_router::select_best_player(&[generic_tab, yt_tab.clone()]),
        Some(yt_tab)
    );
}

#[test]
fn clean_window_title_strips_known_suffixes() {
    assert_eq!(
        media_router::clean_window_title("Blade Runner 2049 - PotPlayer"),
        "Blade Runner 2049"
    );
    assert_eq!(
        media_router::clean_window_title("Flutter Tutorial - YouTube - Google Chrome"),
        "Flutter Tutorial - YouTube"
    );
    assert_eq!(
        media_router::clean_window_title("Clip - Microsoft\u{200B} Edge"),
        "Clip"
    );
}

#[test]
fn plan_command_maps_all_three_tiers_and_clamps_volume() {
    assert_eq!(
        media_router::plan_command("play_pause", None, None),
        Some(MediaDispatchPlan::GlobalMediaKey {
            virtual_key: media_router::VK_MEDIA_PLAY_PAUSE
        })
    );
    assert_eq!(
        media_router::plan_command("next", None, None),
        Some(MediaDispatchPlan::GlobalMediaKey {
            virtual_key: media_router::VK_MEDIA_NEXT_TRACK
        })
    );
    assert_eq!(
        media_router::plan_command("prev", None, None),
        Some(MediaDispatchPlan::GlobalMediaKey {
            virtual_key: media_router::VK_MEDIA_PREV_TRACK
        })
    );

    let pot = DetectedPlayerWindow {
        hwnd: 42,
        process_name: "PotPlayerMini64.exe".into(),
        window_class: "PotPlayer64".into(),
        title: "Blade Runner - PotPlayer".into(),
        kind: MediaPlayerKind::PotPlayer,
        is_foreground: false,
    };
    assert_eq!(
        media_router::plan_command("seek_back", None, Some(&pot)),
        Some(MediaDispatchPlan::WindowCommand {
            hwnd: 42,
            command_id: media_router::POT_SEEK_BACK_SHORT
        })
    );
    assert_eq!(
        media_router::plan_command("seek_forward_long", None, Some(&pot)),
        Some(MediaDispatchPlan::WindowCommand {
            hwnd: 42,
            command_id: media_router::POT_SEEK_FORWARD_LONG
        })
    );

    let mpc = DetectedPlayerWindow {
        hwnd: 99,
        process_name: "mpc-hc64.exe".into(),
        window_class: "MediaPlayerClassicW".into(),
        title: "Dune.mkv".into(),
        kind: MediaPlayerKind::Mpc,
        is_foreground: false,
    };
    assert_eq!(
        media_router::plan_command("seek_back_long", None, Some(&mpc)),
        Some(MediaDispatchPlan::WindowCommand {
            hwnd: 99,
            command_id: media_router::MPC_SEEK_BACK_LARGE
        })
    );

    let browser = DetectedPlayerWindow {
        hwnd: 77,
        process_name: "chrome.exe".into(),
        window_class: "Chrome_WidgetWin_1".into(),
        title: "YouTube - Google Chrome".into(),
        kind: MediaPlayerKind::Browser,
        is_foreground: true,
    };
    assert_eq!(
        media_router::plan_command("seek_back_long", None, Some(&browser)),
        Some(MediaDispatchPlan::WindowKeyChord {
            target_hwnd: Some(77),
            virtual_key: media_router::VK_KEY_J,
            modifier_keys: Vec::new(),
        })
    );

    let vlc = DetectedPlayerWindow {
        hwnd: 12,
        process_name: "vlc.exe".into(),
        window_class: "Qt5QWindowIcon".into(),
        title: "Movie - VLC media player".into(),
        kind: MediaPlayerKind::Vlc,
        is_foreground: true,
    };
    assert_eq!(
        media_router::plan_command("seek_forward", None, Some(&vlc)),
        Some(MediaDispatchPlan::WindowKeyChord {
            target_hwnd: Some(12),
            virtual_key: media_router::VK_RIGHT,
            modifier_keys: vec![media_router::VK_SHIFT],
        })
    );

    assert_eq!(
        media_router::plan_command("volume_set", Some(140), None),
        Some(MediaDispatchPlan::VolumeSet {
            volume_percent: 100
        })
    );
    assert_eq!(
        media_router::plan_command("volume_set", Some(-5), None),
        Some(MediaDispatchPlan::VolumeSet { volume_percent: 0 })
    );
    assert_eq!(
        media_router::plan_command("mute_toggle", None, None),
        Some(MediaDispatchPlan::MuteToggle)
    );
    assert_eq!(
        media_router::plan_command("invalid_action", None, None),
        None
    );
}
