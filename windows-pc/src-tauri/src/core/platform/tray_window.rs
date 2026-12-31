use std::sync::{Arc, Mutex};

use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Manager, Window, WindowEvent};

use crate::state::AppState;

pub const TRAY_ID: &str = "lanbeam-tray";
const MENU_OPEN: &str = "open";
const MENU_NEW_CODE: &str = "new_code";
const MENU_AUTOSTART: &str = "autostart";
const MENU_QUIT: &str = "quit";

#[derive(Clone, Default)]
pub struct TrayMenuState {
    autostart_item: Arc<Mutex<Option<CheckMenuItem<tauri::Wry>>>>,
}

/// Synchronizes the system tray `Start with Windows (Minimized)` checkmark
/// when toggled from the WebView2 UI.
pub fn sync_autostart_menu_checked(app: &AppHandle, enabled: bool) {
    if let Some(menu_state) = app.try_state::<TrayMenuState>() {
        if let Ok(guard) = menu_state.autostart_item.lock() {
            if let Some(item) = guard.as_ref() {
                let _ = item.set_checked(enabled);
            }
        }
    }
}

/// Configures the native Windows system tray icon and context menu.
pub fn setup_tray(app: &AppHandle) -> tauri::Result<()> {
    let initial_autostart = app
        .try_state::<AppState>()
        .map(|s| s.hub.is_autostart_enabled())
        .unwrap_or(false);

    let open_item = MenuItem::with_id(app, MENU_OPEN, "Open LanBeam", true, None::<&str>)?;
    let new_code_item =
        MenuItem::with_id(app, MENU_NEW_CODE, "New Pairing Code", true, None::<&str>)?;
    let autostart_item = CheckMenuItem::with_id(
        app,
        MENU_AUTOSTART,
        "Start with Windows (Minimized)",
        true,
        initial_autostart,
        None::<&str>,
    )?;
    let separator = PredefinedMenuItem::separator(app)?;
    let quit_item = MenuItem::with_id(app, MENU_QUIT, "Quit LanBeam", true, None::<&str>)?;

    let menu_state = TrayMenuState {
        autostart_item: Arc::new(Mutex::new(Some(autostart_item.clone()))),
    };
    app.manage(menu_state);

    let menu = Menu::with_items(
        app,
        &[
            &open_item,
            &new_code_item,
            &autostart_item,
            &separator,
            &quit_item,
        ],
    )?;

    let mut builder = TrayIconBuilder::with_id(TRAY_ID)
        .tooltip("LanBeam — Local Mesh Hub")
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(|app_handle, event| match event.id.as_ref() {
            MENU_OPEN => show_main_window(app_handle),
            MENU_NEW_CODE => {
                show_main_window(app_handle);
                let handle = app_handle.clone();
                tauri::async_runtime::spawn(async move {
                    if let Some(state) = handle.try_state::<AppState>() {
                        let _ = state.hub.open_pairing_session().await;
                    }
                });
            }
            MENU_AUTOSTART => {
                if let Some(state) = app_handle.try_state::<AppState>() {
                    let current = state.hub.is_autostart_enabled();
                    let next = !current;
                    match state.hub.set_autostart_enabled(next) {
                        Ok(actual) => sync_autostart_menu_checked(app_handle, actual),
                        Err(_) => sync_autostart_menu_checked(app_handle, current),
                    }
                }
            }
            MENU_QUIT => {
                let handle = app_handle.clone();
                tauri::async_runtime::spawn(async move {
                    graceful_quit(&handle).await;
                });
            }
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                show_main_window(tray.app_handle());
            }
        });

    if let Some(icon) = app.default_window_icon() {
        builder = builder.icon(icon.clone());
    }

    let _ = builder.build(app)?;
    Ok(())
}

/// Keeps the background LAN bridge alive when the user clicks the window Close (`X`) button.
pub fn handle_window_close_requested(window: &Window, event: &WindowEvent) {
    if let WindowEvent::CloseRequested { api, .. } = event {
        let _ = window.hide();
        api.prevent_close();
    }
}

pub fn show_main_window(app: &AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

/// Cancels all background network tasks, removes the tray icon, and exits cleanly.
pub async fn graceful_quit(app: &AppHandle) {
    if let Some(state) = app.try_state::<AppState>() {
        let _ = tokio::time::timeout(std::time::Duration::from_secs(2), state.hub.shutdown()).await;
    }
    let _ = app.remove_tray_by_id(TRAY_ID);
    app.exit(0);
}
