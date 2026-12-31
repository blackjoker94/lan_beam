use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{CaptureSettings, CaptureSnapshot, LatestCamFrameView};
use crate::state::AppState;

#[tauri::command]
pub fn get_capture_snapshot(state: State<'_, AppState>) -> CaptureSnapshot {
    state.hub.capture().snapshot()
}

#[tauri::command]
pub async fn update_capture_settings(
    state: State<'_, AppState>,
    settings: CaptureSettings,
) -> AppResult<CaptureSnapshot> {
    state.hub.capture().update_settings(settings).await
}

#[tauri::command]
pub async fn refresh_capture_displays(state: State<'_, AppState>) -> AppResult<CaptureSnapshot> {
    state.hub.capture().refresh_displays().await
}

#[tauri::command]
pub fn stop_screen_peek(state: State<'_, AppState>, session_id: String) -> CaptureSnapshot {
    state.hub.capture().stop_peek_session(&session_id)
}

#[tauri::command]
pub async fn stop_lan_mic(state: State<'_, AppState>) -> AppResult<CaptureSnapshot> {
    Ok(state.hub.capture().stop_lan_mic().await)
}

#[tauri::command]
pub async fn stop_lan_cam(state: State<'_, AppState>) -> AppResult<CaptureSnapshot> {
    Ok(state.hub.capture().stop_lan_cam().await)
}

#[tauri::command]
pub fn get_latest_cam_frame(state: State<'_, AppState>) -> Option<LatestCamFrameView> {
    state.hub.capture().get_latest_cam_frame()
}

#[tauri::command]
pub async fn stop_pc_audio_listen(
    state: State<'_, AppState>,
    session_id: Option<String>,
) -> AppResult<CaptureSnapshot> {
    Ok(state
        .hub
        .capture()
        .stop_pc_audio_listen(session_id.as_deref())
        .await)
}
