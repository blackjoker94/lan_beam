use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{BeamTarget, TransferSnapshot};
use crate::state::AppState;

#[tauri::command]
pub fn get_transfer_snapshot(state: State<'_, AppState>) -> TransferSnapshot {
    state.hub.transfer().snapshot()
}

#[tauri::command]
pub async fn pick_and_send_files(
    state: State<'_, AppState>,
    target: BeamTarget,
) -> AppResult<usize> {
    state.hub.transfer().pick_and_send_files(target).await
}

#[tauri::command]
pub async fn pick_and_send_folder(
    state: State<'_, AppState>,
    target: BeamTarget,
) -> AppResult<usize> {
    state.hub.transfer().pick_and_send_folder(target).await
}

#[tauri::command]
pub async fn send_file_paths(
    state: State<'_, AppState>,
    paths: Vec<String>,
    target: BeamTarget,
) -> AppResult<usize> {
    state.hub.transfer().send_file_paths(paths, target).await
}

#[tauri::command]
pub async fn accept_incoming_offer(state: State<'_, AppState>, batch_id: String) -> AppResult<()> {
    state.hub.transfer().accept_incoming_offer(&batch_id).await
}

#[tauri::command]
pub async fn decline_incoming_offer(state: State<'_, AppState>, batch_id: String) -> AppResult<()> {
    state.hub.transfer().decline_incoming_offer(&batch_id).await
}

#[tauri::command]
pub async fn cancel_transfer(state: State<'_, AppState>, transfer_id: String) -> AppResult<()> {
    state.hub.transfer().cancel_transfer(&transfer_id).await
}

#[tauri::command]
pub async fn resume_transfer(state: State<'_, AppState>, transfer_id: String) -> AppResult<()> {
    state.hub.transfer().resume_transfer(&transfer_id).await
}

#[tauri::command]
pub async fn change_download_directory(state: State<'_, AppState>) -> AppResult<String> {
    state.hub.transfer().change_download_directory().await
}

#[tauri::command]
pub fn open_transfer_file(state: State<'_, AppState>, transfer_id: String) -> AppResult<()> {
    state.hub.transfer().open_file(&transfer_id)
}

#[tauri::command]
pub fn show_transfer_in_folder(state: State<'_, AppState>, transfer_id: String) -> AppResult<()> {
    state.hub.transfer().show_in_folder(&transfer_id)
}

#[tauri::command]
pub fn clear_completed_transfers(state: State<'_, AppState>) {
    state.hub.transfer().clear_completed();
}
