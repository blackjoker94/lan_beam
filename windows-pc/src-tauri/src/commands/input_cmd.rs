use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{CustomMacro, InputMovieHotkey, InputSnapshot};
use crate::state::AppState;

#[tauri::command]
pub fn get_input_snapshot(state: State<'_, AppState>) -> InputSnapshot {
    state.hub.input().snapshot()
}

#[tauri::command]
pub async fn trigger_movie_hotkey(
    state: State<'_, AppState>,
    hotkey: InputMovieHotkey,
) -> AppResult<InputSnapshot> {
    state.hub.input().trigger_movie_hotkey(hotkey).await
}

#[tauri::command]
pub async fn upsert_custom_macro(
    state: State<'_, AppState>,
    macro_def: CustomMacro,
) -> AppResult<InputSnapshot> {
    state.hub.input().upsert_macro(macro_def).await
}

#[tauri::command]
pub async fn delete_custom_macro(
    state: State<'_, AppState>,
    macro_id: String,
) -> AppResult<InputSnapshot> {
    state.hub.input().delete_macro(&macro_id).await
}

#[tauri::command]
pub async fn reset_default_macros(state: State<'_, AppState>) -> AppResult<InputSnapshot> {
    state.hub.input().reset_default_macros().await
}

#[tauri::command]
pub async fn trigger_custom_macro(
    state: State<'_, AppState>,
    macro_id: String,
) -> AppResult<InputSnapshot> {
    let (_, snap) = state.hub.input().trigger_macro_by_id(&macro_id).await?;
    Ok(snap)
}

#[tauri::command]
pub async fn pick_macro_executable(state: State<'_, AppState>) -> AppResult<Option<String>> {
    state.hub.input().pick_macro_app_path().await
}
