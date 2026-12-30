use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{ContinuitySettings, ContinuitySnapshot};
use crate::state::AppState;

#[tauri::command]
pub fn get_continuity_snapshot(state: State<'_, AppState>) -> ContinuitySnapshot {
    state.hub.continuity().snapshot()
}

#[tauri::command]
pub fn update_continuity_settings(
    state: State<'_, AppState>,
    settings: ContinuitySettings,
) -> AppResult<ContinuitySnapshot> {
    state.hub.continuity().update_settings(settings)
}

#[tauri::command]
pub async fn ring_phone(
    state: State<'_, AppState>,
    peer_device_id: Option<String>,
    duration_sec: Option<u32>,
) -> AppResult<ContinuitySnapshot> {
    state
        .hub
        .continuity()
        .ring_phone(peer_device_id.as_deref(), duration_sec)
        .await
}

#[tauri::command]
pub async fn stop_phone_ring(
    state: State<'_, AppState>,
    peer_device_id: Option<String>,
) -> AppResult<ContinuitySnapshot> {
    state
        .hub
        .continuity()
        .stop_phone_ring(peer_device_id.as_deref())
        .await
}

#[tauri::command]
pub fn copy_otp_to_clipboard(state: State<'_, AppState>, code: String) -> AppResult<()> {
    state.hub.continuity().copy_otp_to_clipboard(&code)
}

#[tauri::command]
pub fn clear_mirrored_notifications(state: State<'_, AppState>) -> AppResult<ContinuitySnapshot> {
    state.hub.continuity().clear_notifications()
}
