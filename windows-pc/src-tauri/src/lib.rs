#![cfg_attr(not(test), deny(clippy::unwrap_used, clippy::expect_used))]

pub mod commands;
pub mod core;
pub mod domain;
pub mod state;

use std::sync::Arc;

use tauri::{DragDropEvent, Emitter, Manager, WindowEvent};
use tokio_util::sync::CancellationToken;

use crate::core::network::nic_enumerator::SystemNicEnumerator;
use crate::core::platform::autostart_win::is_minimized_launch_arg;
use crate::core::platform::clipboard_win::{TauriUrlLauncher, WindowsClipboardProvider};
use crate::core::platform::single_instance_win::{
    acquire_default_single_instance, SingleInstanceOutcome,
};
use crate::core::platform::tray_window::{
    handle_window_close_requested, setup_tray, show_main_window,
};
use crate::core::security::cert_service::install_crypto_provider;
use crate::core::security::credential_store::DpapiCredentialStore;
use crate::domain::services::HubService;
use crate::state::AppState;

pub const EVENT_HUB_STATE_CHANGED: &str = "hub://state-changed";
pub const EVENT_CLIPBOARD_STATE_CHANGED: &str = "clipboard://state-changed";
pub const EVENT_TRANSFER_STATE_CHANGED: &str = "transfer://state-changed";
pub const EVENT_TRANSFER_DRAG_STATE: &str = "transfer://drag-state";
pub const EVENT_TRANSFER_FILES_DROPPED: &str = "transfer://files-dropped";
pub const EVENT_REMOTE_STATE_CHANGED: &str = "remote://state-changed";
pub const EVENT_INPUT_STATE_CHANGED: &str = "input://state-changed";
pub const EVENT_HUD_STATE_CHANGED: &str = "hud://state-changed";
pub const EVENT_CONTINUITY_STATE_CHANGED: &str = "continuity://state-changed";
pub const EVENT_MESH_STATE_CHANGED: &str = "mesh://state-changed";
pub const EVENT_STREAM_STATE_CHANGED: &str = "stream://state-changed";
pub const EVENT_CAPTURE_STATE_CHANGED: &str = "capture://state-changed";

pub fn run() {
    let minimized_launch = is_minimized_launch_arg(std::env::args());
    let mut single_instance_guard = match acquire_default_single_instance(!minimized_launch) {
        SingleInstanceOutcome::Primary(guard) => Some(guard),
        SingleInstanceOutcome::SecondarySignaled => return,
    };

    install_crypto_provider();

    let cancel_token = CancellationToken::new();
    let store_path = DpapiCredentialStore::default_windows_path()
        .unwrap_or_else(|_| std::env::temp_dir().join("LanBeam").join("vault.dpapi"));
    let store = Arc::new(DpapiCredentialStore::new(store_path));
    let nic_enumerator = Arc::new(SystemNicEnumerator);
    let clipboard_provider = Arc::new(WindowsClipboardProvider);
    let hub = Arc::new(HubService::new(
        store,
        nic_enumerator,
        clipboard_provider,
        cancel_token.clone(),
    ));

    let app_state = AppState {
        hub: Arc::clone(&hub),
        cancel_token,
    };

    let result = tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .manage(app_state)
        .on_window_event(|window, event| {
            if let WindowEvent::DragDrop(drag) = event {
                match drag {
                    DragDropEvent::Enter { .. } | DragDropEvent::Over { .. } => {
                        let _ = window.emit(EVENT_TRANSFER_DRAG_STATE, true);
                    }
                    DragDropEvent::Leave => {
                        let _ = window.emit(EVENT_TRANSFER_DRAG_STATE, false);
                    }
                    DragDropEvent::Drop { paths, .. } => {
                        let _ = window.emit(EVENT_TRANSFER_DRAG_STATE, false);
                        let path_strings: Vec<String> = paths
                            .iter()
                            .map(|p| p.to_string_lossy().to_string())
                            .collect();
                        if !path_strings.is_empty() {
                            let _ = window.emit(EVENT_TRANSFER_FILES_DROPPED, path_strings);
                        }
                    }
                    _ => {}
                }
            }
            handle_window_close_requested(window, event);
        })
        .invoke_handler(tauri::generate_handler![
            commands::pairing_cmd::get_hub_snapshot,
            commands::pairing_cmd::open_pairing_session,
            commands::pairing_cmd::close_pairing_session,
            commands::pairing_cmd::refresh_discovery,
            commands::pairing_cmd::unpair_device,
            commands::pairing_cmd::select_active_target,
            commands::pairing_cmd::set_autostart_enabled,
            commands::pairing_cmd::quit_app,
            commands::clipboard_cmd::get_clipboard_snapshot,
            commands::clipboard_cmd::read_local_clipboard,
            commands::clipboard_cmd::copy_text_locally,
            commands::clipboard_cmd::push_clipboard,
            commands::clipboard_cmd::pull_clipboard,
            commands::clipboard_cmd::send_url,
            commands::clipboard_cmd::open_url_locally,
            commands::clipboard_cmd::set_auto_sync,
            commands::clipboard_cmd::clear_clipboard_history,
            commands::clipboard_cmd::push_clipboard_image,
            commands::clipboard_cmd::pull_clipboard_image,
            commands::clipboard_cmd::copy_image_locally,
            commands::clipboard_cmd::has_local_clipboard_image,
            commands::transfer_cmd::get_transfer_snapshot,
            commands::transfer_cmd::pick_and_send_files,
            commands::transfer_cmd::pick_and_send_folder,
            commands::transfer_cmd::send_file_paths,
            commands::transfer_cmd::accept_incoming_offer,
            commands::transfer_cmd::decline_incoming_offer,
            commands::transfer_cmd::cancel_transfer,
            commands::transfer_cmd::resume_transfer,
            commands::transfer_cmd::change_download_directory,
            commands::transfer_cmd::open_transfer_file,
            commands::transfer_cmd::show_transfer_in_folder,
            commands::transfer_cmd::clear_completed_transfers,
            commands::remote_cmd::get_remote_snapshot,
            commands::remote_cmd::refresh_remote_state,
            commands::remote_cmd::execute_media_command,
            commands::remote_cmd::schedule_power_timer,
            commands::remote_cmd::cancel_power_timer,
            commands::input_cmd::get_input_snapshot,
            commands::input_cmd::trigger_movie_hotkey,
            commands::input_cmd::upsert_custom_macro,
            commands::input_cmd::delete_custom_macro,
            commands::input_cmd::reset_default_macros,
            commands::input_cmd::trigger_custom_macro,
            commands::input_cmd::pick_macro_executable,
            commands::hud_cmd::get_hud_snapshot,
            commands::hud_cmd::refresh_hud,
            commands::hud_cmd::switch_audio_output,
            commands::hud_cmd::wake_device,
            commands::continuity_cmd::get_continuity_snapshot,
            commands::continuity_cmd::update_continuity_settings,
            commands::continuity_cmd::ring_phone,
            commands::continuity_cmd::stop_phone_ring,
            commands::continuity_cmd::copy_otp_to_clipboard,
            commands::continuity_cmd::clear_mirrored_notifications,
            commands::mesh_cmd::get_mesh_snapshot,
            commands::mesh_cmd::pair_pc_manual,
            commands::mesh_cmd::pair_pc_qr_uri,
            commands::mesh_cmd::pick_sync_rule_folder,
            commands::mesh_cmd::add_sync_rule,
            commands::mesh_cmd::toggle_sync_rule,
            commands::mesh_cmd::remove_sync_rule,
            commands::mesh_cmd::trigger_beam_folder_scan,
            commands::stream_cmd::get_stream_snapshot,
            commands::stream_cmd::pick_media_root_folder,
            commands::stream_cmd::add_pinned_media_root,
            commands::stream_cmd::toggle_pinned_media_root,
            commands::stream_cmd::remove_pinned_media_root,
            commands::stream_cmd::stop_stream_session,
            commands::capture_cmd::get_capture_snapshot,
            commands::capture_cmd::update_capture_settings,
            commands::capture_cmd::refresh_capture_displays,
            commands::capture_cmd::stop_screen_peek,
            commands::capture_cmd::stop_lan_mic,
            commands::capture_cmd::stop_lan_cam,
            commands::capture_cmd::get_latest_cam_frame,
            commands::capture_cmd::stop_pc_audio_listen,
        ])
        .setup(move |app| {
            setup_tray(app.handle())?;
            if let Some(mut guard) = single_instance_guard.take() {
                let focus_handle = app.handle().clone();
                guard.spawn_focus_listener(move || {
                    show_main_window(&focus_handle);
                });
                app.manage(guard);
            }
            if !minimized_launch {
                show_main_window(app.handle());
            }

            let handle = app.handle().clone();
            let state = app.state::<AppState>().inner().clone();
            state
                .hub
                .set_url_launcher(Arc::new(TauriUrlLauncher::new(handle.clone())));
            let mut rx = state.hub.subscribe();
            let cancel = state.cancel_token.clone();
            let hub_handle = handle.clone();

            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = cancel.cancelled() => break,
                        changed = rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = rx.borrow().clone();
                            let _ = hub_handle.emit(EVENT_HUB_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut clip_rx = state.hub.clipboard().subscribe();
            let clip_cancel = state.cancel_token.clone();
            let clip_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = clip_cancel.cancelled() => break,
                        changed = clip_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = clip_rx.borrow().clone();
                            let _ = clip_handle.emit(EVENT_CLIPBOARD_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut xfer_rx = state.hub.transfer().subscribe();
            let xfer_cancel = state.cancel_token.clone();
            let xfer_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = xfer_cancel.cancelled() => break,
                        changed = xfer_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = xfer_rx.borrow().clone();
                            let _ = xfer_handle.emit(EVENT_TRANSFER_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut remote_rx = state.hub.remote().subscribe();
            let remote_cancel = state.cancel_token.clone();
            let remote_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = remote_cancel.cancelled() => break,
                        changed = remote_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = remote_rx.borrow().clone();
                            let _ = remote_handle.emit(EVENT_REMOTE_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut input_rx = state.hub.input().subscribe();
            let input_cancel = state.cancel_token.clone();
            let input_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = input_cancel.cancelled() => break,
                        changed = input_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = input_rx.borrow().clone();
                            let _ = input_handle.emit(EVENT_INPUT_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut hud_rx = state.hub.hud().subscribe();
            let hud_cancel = state.cancel_token.clone();
            let hud_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = hud_cancel.cancelled() => break,
                        changed = hud_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = hud_rx.borrow().clone();
                            let _ = hud_handle.emit(EVENT_HUD_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut cont_rx = state.hub.continuity().subscribe();
            let cont_cancel = state.cancel_token.clone();
            let cont_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = cont_cancel.cancelled() => break,
                        changed = cont_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = cont_rx.borrow().clone();
                            let _ = cont_handle.emit(EVENT_CONTINUITY_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut mesh_rx = state.hub.mesh().subscribe();
            let mesh_cancel = state.cancel_token.clone();
            let mesh_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = mesh_cancel.cancelled() => break,
                        changed = mesh_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = mesh_rx.borrow().clone();
                            let _ = mesh_handle.emit(EVENT_MESH_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut stream_rx = state.hub.stream().subscribe();
            let stream_cancel = state.cancel_token.clone();
            let stream_handle = handle.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = stream_cancel.cancelled() => break,
                        changed = stream_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = stream_rx.borrow().clone();
                            let _ = stream_handle.emit(EVENT_STREAM_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let mut capture_rx = state.hub.capture().subscribe();
            let capture_cancel = state.cancel_token.clone();
            tauri::async_runtime::spawn(async move {
                loop {
                    tokio::select! {
                        _ = capture_cancel.cancelled() => break,
                        changed = capture_rx.changed() => {
                            if changed.is_err() {
                                break;
                            }
                            let snap = capture_rx.borrow().clone();
                            let _ = handle.emit(EVENT_CAPTURE_STATE_CHANGED, snap);
                        }
                    }
                }
            });

            let hub_for_start = Arc::clone(&state.hub);
            tauri::async_runtime::spawn(async move {
                if let Err(err) = hub_for_start.start().await {
                    hub_for_start.set_startup_error(err.to_string());
                }
            });

            Ok(())
        })
        .run(tauri::generate_context!());

    if let Err(err) = result {
        eprintln!("LanBeam terminated with error: {err}");
    }
}
