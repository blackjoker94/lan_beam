use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::HudSnapshot;
use crate::state::AppState;

#[tauri::command]
pub fn get_hud_snapshot(state: State<'_, AppState>) -> HudSnapshot {
    state.hub.hud().snapshot()
}

#[tauri::command]
pub async fn refresh_hud(state: State<'_, AppState>) -> AppResult<HudSnapshot> {
    state.hub.hud().refresh_local_host().await
}

#[tauri::command]
pub async fn switch_audio_output(
    state: State<'_, AppState>,
    endpoint_id: String,
) -> AppResult<HudSnapshot> {
    state.hub.hud().switch_audio_output(&endpoint_id).await
}

#[tauri::command]
pub async fn wake_device(
    state: State<'_, AppState>,
    mac_address: String,
    last_known_host: Option<String>,
) -> AppResult<usize> {
    state
        .hub
        .hud()
        .wake_device(&mac_address, last_known_host)
        .await
}
