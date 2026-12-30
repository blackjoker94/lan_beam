use std::sync::Arc;

use tokio_util::sync::CancellationToken;

use crate::domain::services::HubService;

/// Shared application state managed by Tauri.
#[derive(Clone)]
pub struct AppState {
    pub hub: Arc<HubService>,
    pub cancel_token: CancellationToken,
}
