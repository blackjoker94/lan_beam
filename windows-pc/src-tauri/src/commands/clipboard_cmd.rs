use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{BeamTarget, ClipboardBeamItem, ClipboardSnapshot};
use crate::state::AppState;

#[tauri::command]
pub fn get_clipboard_snapshot(state: State<'_, AppState>) -> AppResult<ClipboardSnapshot> {
    Ok(state.hub.clipboard().snapshot())
}

#[tauri::command]
pub fn read_local_clipboard(state: State<'_, AppState>) -> AppResult<Option<String>> {
    state.hub.clipboard().read_local_clipboard()
}

#[tauri::command]
pub fn copy_text_locally(state: State<'_, AppState>, text: String) -> AppResult<()> {
    state.hub.clipboard().write_local_clipboard(&text)
}

#[tauri::command]
pub async fn push_clipboard(
    state: State<'_, AppState>,
    text: String,
    target: BeamTarget,
) -> AppResult<ClipboardBeamItem> {
    state.hub.clipboard().push_clipboard(&text, target).await
}

#[tauri::command]
pub async fn pull_clipboard(
    state: State<'_, AppState>,
    peer_device_id: Option<String>,
) -> AppResult<ClipboardBeamItem> {
    state
        .hub
        .clipboard()
        .pull_clipboard(peer_device_id.as_deref())
        .await
}

#[tauri::command]
pub async fn send_url(
    state: State<'_, AppState>,
    url: String,
    target: BeamTarget,
) -> AppResult<ClipboardBeamItem> {
    state.hub.clipboard().send_url(&url, target).await
}

#[tauri::command]
pub fn open_url_locally(state: State<'_, AppState>, url: String) -> AppResult<()> {
    state.hub.clipboard().open_url_locally(&url)
}

#[tauri::command]
pub fn set_auto_sync(
    state: State<'_, AppState>,
    peer_device_id: String,
    enabled: bool,
) -> AppResult<()> {
    state
        .hub
        .clipboard()
        .set_auto_sync_for_peer(&peer_device_id, enabled)
}

#[tauri::command]
pub fn clear_clipboard_history(state: State<'_, AppState>) -> AppResult<()> {
    state.hub.clipboard().clear_history();
    Ok(())
}
