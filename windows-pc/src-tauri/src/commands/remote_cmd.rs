use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{MediaAction, PowerMode, RemoteSnapshot};
use crate::state::AppState;

#[tauri::command]
pub fn get_remote_snapshot(state: State<'_, AppState>) -> RemoteSnapshot {
    state.hub.remote().snapshot()
}

#[tauri::command]
pub async fn refresh_remote_state(state: State<'_, AppState>) -> AppResult<RemoteSnapshot> {
    state.hub.remote().refresh_state().await
}

#[tauri::command]
pub async fn execute_media_command(
    state: State<'_, AppState>,
    action: MediaAction,
    volume_percent: Option<i32>,
) -> AppResult<RemoteSnapshot> {
    state
        .hub
        .remote()
        .execute_media_command(action, volume_percent)
        .await
}

#[tauri::command]
pub fn schedule_power_timer(
    state: State<'_, AppState>,
    mode: PowerMode,
    duration_sec: u32,
) -> AppResult<RemoteSnapshot> {
    state.hub.remote().schedule_power_timer(mode, duration_sec)
}

#[tauri::command]
pub fn cancel_power_timer(state: State<'_, AppState>) -> RemoteSnapshot {
    state.hub.remote().cancel_power_timer()
}
