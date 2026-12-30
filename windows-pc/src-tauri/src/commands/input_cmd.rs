use tauri::State;

use crate::core::error::AppResult;
use crate::domain::entities::{InputMovieHotkey, InputSnapshot};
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
