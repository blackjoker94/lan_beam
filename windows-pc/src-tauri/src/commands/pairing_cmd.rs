use tauri::{AppHandle, State};

use crate::core::error::AppResult;
use crate::core::platform::tray_window::{graceful_quit, sync_autostart_menu_checked};
use crate::domain::entities::{HubSnapshot, PairingSessionView};
use crate::state::AppState;

#[tauri::command]
pub fn get_hub_snapshot(state: State<'_, AppState>) -> AppResult<HubSnapshot> {
    Ok(state.hub.snapshot())
}

#[tauri::command]
pub async fn open_pairing_session(state: State<'_, AppState>) -> AppResult<PairingSessionView> {
    state.hub.open_pairing_session().await
}

#[tauri::command]
pub async fn close_pairing_session(state: State<'_, AppState>) -> AppResult<()> {
    state.hub.close_pairing_session().await
}

#[tauri::command]
pub fn refresh_discovery(state: State<'_, AppState>) -> AppResult<()> {
    state.hub.refresh_discovery();
    Ok(())
}

#[tauri::command]
pub async fn unpair_device(state: State<'_, AppState>, device_id: String) -> AppResult<()> {
    state.hub.unpair_device(&device_id).await
}

#[tauri::command]
pub fn select_active_target(state: State<'_, AppState>, device_id: String) -> AppResult<()> {
    state.hub.select_active_target(&device_id)
}

#[tauri::command]
pub fn set_autostart_enabled(
    app: AppHandle,
    state: State<'_, AppState>,
    enabled: bool,
) -> AppResult<bool> {
    let actual = state.hub.set_autostart_enabled(enabled)?;
    sync_autostart_menu_checked(&app, actual);
    Ok(actual)
}

#[tauri::command]
pub async fn quit_app(app: AppHandle) -> AppResult<()> {
    graceful_quit(&app).await;
    Ok(())
}
