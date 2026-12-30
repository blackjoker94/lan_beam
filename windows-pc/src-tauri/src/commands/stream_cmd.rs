use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::StreamSnapshot;
use crate::state::AppState;

#[tauri::command]
pub fn get_stream_snapshot(state: State<'_, AppState>) -> StreamSnapshot {
    state.hub.stream().snapshot()
}

#[tauri::command]
pub async fn pick_media_root_folder(state: State<'_, AppState>) -> AppResult<Option<String>> {
    state.hub.stream().pick_media_root_folder().await
}

#[tauri::command]
pub async fn add_pinned_media_root(
    state: State<'_, AppState>,
    path: String,
    label: Option<String>,
) -> AppResult<StreamSnapshot> {
    state
        .hub
        .stream()
        .add_pinned_root(&path, label.as_deref())
        .await
}

#[tauri::command]
pub async fn toggle_pinned_media_root(
    state: State<'_, AppState>,
    root_id: String,
    enabled: bool,
) -> AppResult<StreamSnapshot> {
    state
        .hub
        .stream()
        .toggle_pinned_root(&root_id, enabled)
        .await
}

#[tauri::command]
pub async fn remove_pinned_media_root(
    state: State<'_, AppState>,
    root_id: String,
) -> AppResult<StreamSnapshot> {
    state.hub.stream().remove_pinned_root(&root_id).await
}

#[tauri::command]
pub fn stop_stream_session(state: State<'_, AppState>, session_id: String) -> StreamSnapshot {
    state.hub.stream().stop_stream_session(&session_id)
}
