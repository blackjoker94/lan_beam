use std::sync::{Arc, RwLock};

use axum::body::{Body, Bytes};
use axum::extract::{Path as AxumPath, Query};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde::Deserialize;
use serde_json::json;

use crate::core::error::AppResult;
use crate::core::platform::clipboard_win::ClipboardImageData;
use crate::core::protocol::constants::MAX_CLIPBOARD_IMAGE_BYTES;
use crate::domain::entities::ClipboardBeamItem;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardImageQuery {
    #[serde(default)]
    pub request_id: Option<String>,
    #[serde(default)]
    pub auto_sync: Option<bool>,
}

/// Callback handler implemented by `ClipboardService` to avoid circular ownership
/// with `HttpsWssServer`.
pub trait ClipboardImageHandler: Send + Sync {
    fn ingest_incoming_image(
        &self,
        peer_device_id: &str,
        png_bytes: Vec<u8>,
        claimed_sha256: Option<&str>,
        request_id: Option<&str>,
        auto_sync: bool,
    ) -> AppResult<ClipboardBeamItem>;

    fn capture_current_image(&self) -> AppResult<Option<(String, String, ClipboardImageData)>>;
    fn lookup_cached_image(&self, image_id: &str) -> Option<ClipboardImageData>;
}

/// Authenticated HTTPS bridge for v2.1 memory-only PNG image clipboard sync.
#[derive(Default)]
pub struct ClipboardImageBridge {
    handler: RwLock<Option<Arc<dyn ClipboardImageHandler>>>,
}

impl ClipboardImageBridge {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn set_handler(&self, handler: Arc<dyn ClipboardImageHandler>) {
        if let Ok(mut guard) = self.handler.write() {
            *guard = Some(handler);
        }
    }

    fn handler(&self) -> Option<Arc<dyn ClipboardImageHandler>> {
        self.handler.read().ok().and_then(|g| g.clone())
    }

    /// `POST /api/v1/clipboard/image`
    pub async fn handle_upload_image(
        &self,
        peer_device_id: &str,
        Query(query): Query<ClipboardImageQuery>,
        headers: HeaderMap,
        body: Bytes,
    ) -> Response {
        let Some(handler) = self.handler() else {
            return json_error(
                StatusCode::SERVICE_UNAVAILABLE,
                "Clipboard image service unavailable.",
            );
        };
        if body.is_empty() || body.len() > MAX_CLIPBOARD_IMAGE_BYTES {
            return json_error(
                StatusCode::BAD_REQUEST,
                "Clipboard image must be between 1 byte and 10 MB.",
            );
        }
        let claimed_sha = headers
            .get("x-lanbeam-sha256")
            .and_then(|v| v.to_str().ok())
            .map(str::trim);
        let auto_sync = query.auto_sync.unwrap_or(false);
        let req_id = query.request_id.as_deref();

        match handler.ingest_incoming_image(
            peer_device_id,
            body.to_vec(),
            claimed_sha,
            req_id,
            auto_sync,
        ) {
            Ok(item) => (
                StatusCode::OK,
                Json(json!({
                    "ok": true,
                    "id": item.id,
                    "imageId": item.image_id,
                    "sha256": item.sha256,
                    "width": item.image_width,
                    "height": item.image_height,
                    "sizeBytes": item.image_size_bytes,
                })),
            )
                .into_response(),
            Err(err) => json_error(StatusCode::BAD_REQUEST, &err.to_string()),
        }
    }

    /// `GET /api/v1/clipboard/image/current`
    pub async fn handle_get_current_image(&self) -> Response {
        let Some(handler) = self.handler() else {
            return json_error(
                StatusCode::SERVICE_UNAVAILABLE,
                "Clipboard image service unavailable.",
            );
        };
        match handler.capture_current_image() {
            Ok(Some((image_id, sha256, data))) => Response::builder()
                .status(StatusCode::OK)
                .header(header::CONTENT_TYPE, "image/png")
                .header(header::CACHE_CONTROL, "no-store")
                .header(header::CONTENT_LENGTH, data.png_bytes.len().to_string())
                .header("x-lanbeam-image-id", image_id)
                .header("x-lanbeam-sha256", sha256)
                .header("x-lanbeam-width", data.width.to_string())
                .header("x-lanbeam-height", data.height.to_string())
                .body(Body::from(data.png_bytes))
                .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response()),
            Ok(None) => StatusCode::NO_CONTENT.into_response(),
            Err(err) => json_error(StatusCode::INTERNAL_SERVER_ERROR, &err.to_string()),
        }
    }

    /// `GET /api/v1/clipboard/image/{image_id}`
    pub async fn handle_get_cached_image(&self, AxumPath(image_id): AxumPath<String>) -> Response {
        let Some(handler) = self.handler() else {
            return json_error(
                StatusCode::SERVICE_UNAVAILABLE,
                "Clipboard image service unavailable.",
            );
        };
        let Some(data) = handler.lookup_cached_image(image_id.trim()) else {
            return json_error(StatusCode::NOT_FOUND, "Clipboard image not found.");
        };
        Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, "image/png")
            .header(header::CACHE_CONTROL, "no-store")
            .header(header::CONTENT_LENGTH, data.png_bytes.len().to_string())
            .header("x-lanbeam-width", data.width.to_string())
            .header("x-lanbeam-height", data.height.to_string())
            .body(Body::from(data.png_bytes))
            .unwrap_or_else(|_| StatusCode::INTERNAL_SERVER_ERROR.into_response())
    }
}

fn json_error(status: StatusCode, message: &str) -> Response {
    (status, Json(json!({ "error": message }))).into_response()
}
