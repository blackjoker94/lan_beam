use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{MeshSnapshot, SyncRuleKind};
use crate::state::AppState;

#[tauri::command]
pub fn get_mesh_snapshot(state: State<'_, AppState>) -> MeshSnapshot {
    state.hub.mesh().snapshot()
}

#[tauri::command]
pub async fn pair_pc_manual(
    state: State<'_, AppState>,
    host: String,
    port: u16,
    pin: String,
) -> AppResult<MeshSnapshot> {
    state.hub.mesh().pair_pc_manual(&host, port, &pin).await
}

#[tauri::command]
pub async fn pair_pc_qr_uri(state: State<'_, AppState>, uri: String) -> AppResult<MeshSnapshot> {
    state.hub.mesh().pair_pc_qr_uri(&uri).await
}

#[tauri::command]
pub async fn pick_sync_rule_folder(state: State<'_, AppState>) -> AppResult<Option<String>> {
    state.hub.mesh().pick_sync_rule_folder().await
}

#[tauri::command]
pub fn add_sync_rule(
    state: State<'_, AppState>,
    kind: SyncRuleKind,
    local_dir: String,
    peer_device_id: String,
    source_label: Option<String>,
) -> AppResult<MeshSnapshot> {
    state
        .hub
        .mesh()
        .add_sync_rule(kind, local_dir, peer_device_id, source_label)
}

#[tauri::command]
pub fn toggle_sync_rule(
    state: State<'_, AppState>,
    rule_id: String,
    enabled: bool,
) -> AppResult<MeshSnapshot> {
    state.hub.mesh().toggle_sync_rule(&rule_id, enabled)
}

#[tauri::command]
pub fn remove_sync_rule(state: State<'_, AppState>, rule_id: String) -> AppResult<MeshSnapshot> {
    state.hub.mesh().remove_sync_rule(&rule_id)
}

#[tauri::command]
pub async fn trigger_beam_folder_scan(state: State<'_, AppState>) -> AppResult<usize> {
    state.hub.mesh().scan_beam_folders_once().await
}
