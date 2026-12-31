use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use crate::core::error::{AppError, AppResult};

/// File metadata selected for outbound transfer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PickedFileItem {
    pub path: PathBuf,
    pub file_name: String,
    pub size_bytes: u64,
    pub mime_type: String,
    pub relative_path: Option<String>,
}

/// Infers a conservative MIME type from a file name's extension.
pub fn infer_mime_type_from_name(file_name: &str) -> String {
    let ext = Path::new(file_name)
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();

    let mime = match ext.as_str() {
        "jpg" | "jpeg" => "image/jpeg",
        "png" => "image/png",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "bmp" => "image/bmp",
        "svg" => "image/svg+xml",
        "heic" | "heif" => "image/heic",
        "mp4" | "m4v" => "video/mp4",
        "mov" => "video/quicktime",
        "mkv" => "video/x-matroska",
        "webm" => "video/webm",
        "avi" => "video/x-msvideo",
        "mp3" => "audio/mpeg",
        "wav" => "audio/wav",
        "flac" => "audio/flac",
        "m4a" | "aac" => "audio/mp4",
        "ogg" => "audio/ogg",
        "pdf" => "application/pdf",
        "zip" => "application/zip",
        "tar" => "application/x-tar",
        "gz" => "application/gzip",
        "7z" => "application/x-7z-compressed",
        "apk" => "application/vnd.android.package-archive",
        "txt" | "log" | "md" => "text/plain",
        "json" => "application/json",
        "csv" => "text/csv",
        "xml" => "application/xml",
        "html" | "htm" => "text/html",
        "doc" | "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls" | "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "ppt" | "pptx" => {
            "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        }
        "exe" => "application/octet-stream",
        _ => "application/octet-stream",
    };
    mime.to_string()
}

/// Platform abstraction for native file/folder pickers, downloads directory
/// lookup, and OS file/explorer open actions.
pub trait FileTransferPlatform: Send + Sync {
    fn default_download_directory(&self) -> AppResult<PathBuf>;
    fn ensure_directory(&self, dir: &Path) -> AppResult<()>;
    fn pick_files(&self) -> AppResult<Vec<PickedFileItem>>;
    fn pick_folder_files(&self) -> AppResult<Vec<PickedFileItem>>;
    fn pick_download_directory(&self, initial_dir: &Path) -> AppResult<Option<PathBuf>>;
    fn resolve_paths(&self, paths: &[PathBuf]) -> AppResult<Vec<PickedFileItem>>;
    fn open_file(&self, path: &Path) -> AppResult<()>;
    fn show_in_folder(&self, path: &Path) -> AppResult<()>;
}

/// Recursively collects regular files from `paths` (single files or directories),
/// preserving POSIX-normalized `relative_path` for directory trees.
pub fn collect_files_from_paths(paths: &[PathBuf]) -> AppResult<Vec<PickedFileItem>> {
    let mut results = Vec::new();
    for path in paths {
        let base_parent = if path.is_dir() {
            path.parent().map(Path::to_path_buf)
        } else {
            None
        };
        collect_path_recursive(path, base_parent.as_deref(), &mut results)?;
    }
    Ok(results)
}

fn collect_path_recursive(
    path: &Path,
    base_parent: Option<&Path>,
    out: &mut Vec<PickedFileItem>,
) -> AppResult<()> {
    let meta = std::fs::symlink_metadata(path)
        .map_err(|e| AppError::Storage(format!("Cannot inspect path {}: {e}", path.display())))?;
    // Skip symlinks to avoid looping or escaping user-selected directories.
    if meta.file_type().is_symlink() {
        return Ok(());
    }
    if meta.is_file() {
        let file_name = path
            .file_name()
            .and_then(|n| n.to_str())
            .filter(|s| !s.is_empty())
            .ok_or_else(|| AppError::Validation(format!("Invalid file name: {}", path.display())))?
            .to_string();
        let mime_type = infer_mime_type_from_name(&file_name);
        let relative_path = base_parent.and_then(|root| {
            path.strip_prefix(root).ok().map(|rel| {
                rel.components()
                    .filter_map(|c| c.as_os_str().to_str())
                    .collect::<Vec<_>>()
                    .join("/")
            })
        });
        out.push(PickedFileItem {
            path: path.to_path_buf(),
            file_name,
            size_bytes: meta.len(),
            mime_type,
            relative_path,
        });
        return Ok(());
    }
    if meta.is_dir() {
        let entries = std::fs::read_dir(path).map_err(|e| {
            AppError::Storage(format!("Cannot read directory {}: {e}", path.display()))
        })?;
        let mut children: Vec<PathBuf> = Vec::new();
        for entry in entries {
            let entry = entry.map_err(|e| {
                AppError::Storage(format!("Failed reading entry in {}: {e}", path.display()))
            })?;
            children.push(entry.path());
        }
        children.sort();
        for child in children {
            collect_path_recursive(&child, base_parent, out)?;
        }
    }
    Ok(())
}

/// Production Windows adapter using Win32 `IFileOpenDialog` and `tauri-plugin-opener`.
#[derive(Default)]
pub struct WindowsFileTransferPlatform;

impl WindowsFileTransferPlatform {
    pub fn new() -> Self {
        Self
    }
}

impl FileTransferPlatform for WindowsFileTransferPlatform {
    fn default_download_directory(&self) -> AppResult<PathBuf> {
        let base = dirs::download_dir()
            .or_else(dirs::home_dir)
            .ok_or_else(|| AppError::Platform("Could not resolve Downloads directory.".into()))?;
        let dir = base.join("LanBeam");
        self.ensure_directory(&dir)?;
        Ok(dir)
    }

    fn ensure_directory(&self, dir: &Path) -> AppResult<()> {
        std::fs::create_dir_all(dir).map_err(|e| {
            AppError::Storage(format!(
                "Failed to create download directory {}: {e}",
                dir.display()
            ))
        })
    }

    fn pick_files(&self) -> AppResult<Vec<PickedFileItem>> {
        let paths = open_file_dialog(DialogMode::MultiFiles, None)?;
        collect_files_from_paths(&paths)
    }

    fn pick_folder_files(&self) -> AppResult<Vec<PickedFileItem>> {
        let paths = open_file_dialog(DialogMode::Folder, None)?;
        collect_files_from_paths(&paths)
    }

    fn pick_download_directory(&self, initial_dir: &Path) -> AppResult<Option<PathBuf>> {
        let paths = open_file_dialog(DialogMode::Folder, Some(initial_dir))?;
        Ok(paths.into_iter().next())
    }

    fn resolve_paths(&self, paths: &[PathBuf]) -> AppResult<Vec<PickedFileItem>> {
        collect_files_from_paths(paths)
    }

    fn open_file(&self, path: &Path) -> AppResult<()> {
        let target = path.to_string_lossy().to_string();
        tauri_plugin_opener::open_path(target, None::<&str>)
            .map_err(|e| AppError::Platform(format!("Failed to open file: {e}")))
    }

    fn show_in_folder(&self, path: &Path) -> AppResult<()> {
        tauri_plugin_opener::reveal_item_in_dir(path)
            .map_err(|e| AppError::Platform(format!("Failed to reveal file in folder: {e}")))
    }
}

#[derive(Debug, Clone, Copy)]
enum DialogMode {
    MultiFiles,
    Folder,
}

#[cfg(windows)]
fn open_file_dialog(mode: DialogMode, initial_dir: Option<&Path>) -> AppResult<Vec<PathBuf>> {
    use windows::core::{HSTRING, PWSTR};
    use windows::Win32::Foundation::{ERROR_CANCELLED, S_FALSE, S_OK};
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize, CLSCTX_INPROC_SERVER,
        COINIT_APARTMENTTHREADED,
    };
    use windows::Win32::UI::Shell::{
        FileOpenDialog, IFileOpenDialog, IShellItem, SHCreateItemFromParsingName,
        FOS_ALLOWMULTISELECT, FOS_FILEMUSTEXIST, FOS_FORCEFILESYSTEM, FOS_NOCHANGEDIR,
        FOS_PATHMUSTEXIST, FOS_PICKFOLDERS, SIGDN_FILESYSPATH,
    };

    struct ComGuard {
        should_uninit: bool,
    }
    impl Drop for ComGuard {
        fn drop(&mut self) {
            if self.should_uninit {
                unsafe { CoUninitialize() };
            }
        }
    }

    struct CoTaskMemPwstr(PWSTR);
    impl Drop for CoTaskMemPwstr {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CoTaskMemFree(Some(self.0 .0.cast())) };
            }
        }
    }

    unsafe {
        let hr = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
        let should_uninit = hr == S_OK || hr == S_FALSE;
        let _guard = ComGuard { should_uninit };
        if !should_uninit && hr.0 != 0x8001_0106u32 as i32 {
            return Err(AppError::Platform(format!(
                "COM initialization failed: HRESULT(0x{:08X})",
                hr.0
            )));
        }

        let dialog: IFileOpenDialog = CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)
            .map_err(|e| AppError::Platform(format!("Failed to create file dialog: {e}")))?;

        let mut opts = dialog
            .GetOptions()
            .map_err(|e| AppError::Platform(format!("Failed to read dialog options: {e}")))?;
        opts |= FOS_FORCEFILESYSTEM | FOS_NOCHANGEDIR | FOS_PATHMUSTEXIST;
        match mode {
            DialogMode::MultiFiles => {
                opts |= FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST;
            }
            DialogMode::Folder => {
                opts |= FOS_PICKFOLDERS;
            }
        }
        dialog
            .SetOptions(opts)
            .map_err(|e| AppError::Platform(format!("Failed to set dialog options: {e}")))?;

        if let Some(dir) = initial_dir {
            if dir.exists() {
                let hdir = HSTRING::from(dir.as_os_str());
                if let Ok(item) = SHCreateItemFromParsingName::<_, _, IShellItem>(&hdir, None) {
                    let _ = dialog.SetFolder(&item);
                }
            }
        }

        if let Err(err) = dialog.Show(None) {
            let cancelled_hr = windows::core::HRESULT::from_win32(ERROR_CANCELLED.0);
            if err.code() == cancelled_hr {
                return Ok(Vec::new());
            }
            return Err(AppError::Platform(format!("File dialog failed: {err}")));
        }

        match mode {
            DialogMode::MultiFiles => {
                let items = dialog
                    .GetResults()
                    .map_err(|e| AppError::Platform(format!("Failed to get picked files: {e}")))?;
                let count = items.GetCount().map_err(|e| {
                    AppError::Platform(format!("Failed to count picked files: {e}"))
                })?;
                let mut paths = Vec::with_capacity(count as usize);
                for idx in 0..count {
                    let item: IShellItem = items.GetItemAt(idx).map_err(|e| {
                        AppError::Platform(format!("Failed to read picked item: {e}"))
                    })?;
                    let raw = item.GetDisplayName(SIGDN_FILESYSPATH).map_err(|e| {
                        AppError::Platform(format!("Failed to read file path: {e}"))
                    })?;
                    let pwstr = CoTaskMemPwstr(raw);
                    let s = pwstr.0.to_string().map_err(|e| {
                        AppError::Platform(format!("Invalid UTF-16 file path: {e}"))
                    })?;
                    paths.push(PathBuf::from(s));
                }
                Ok(paths)
            }
            DialogMode::Folder => {
                let item = dialog
                    .GetResult()
                    .map_err(|e| AppError::Platform(format!("Failed to get picked folder: {e}")))?;
                let raw = item
                    .GetDisplayName(SIGDN_FILESYSPATH)
                    .map_err(|e| AppError::Platform(format!("Failed to read folder path: {e}")))?;
                let pwstr = CoTaskMemPwstr(raw);
                let s = pwstr
                    .0
                    .to_string()
                    .map_err(|e| AppError::Platform(format!("Invalid UTF-16 folder path: {e}")))?;
                Ok(vec![PathBuf::from(s)])
            }
        }
    }
}

#[cfg(not(windows))]
fn open_file_dialog(_mode: DialogMode, _initial_dir: Option<&Path>) -> AppResult<Vec<PathBuf>> {
    Err(AppError::Platform(
        "Native Win32 file dialogs are only available on Windows.".into(),
    ))
}

/// Deterministic in-memory adapter for unit and integration tests.
#[derive(Clone)]
pub struct InMemoryFileTransferPlatform {
    download_dir: Arc<Mutex<PathBuf>>,
    opened: Arc<Mutex<Vec<PathBuf>>>,
    revealed: Arc<Mutex<Vec<PathBuf>>>,
}

impl InMemoryFileTransferPlatform {
    pub fn new(download_dir: PathBuf) -> Self {
        Self {
            download_dir: Arc::new(Mutex::new(download_dir)),
            opened: Arc::new(Mutex::new(Vec::new())),
            revealed: Arc::new(Mutex::new(Vec::new())),
        }
    }

    pub fn opened_paths(&self) -> Vec<PathBuf> {
        self.opened
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }

    pub fn revealed_paths(&self) -> Vec<PathBuf> {
        self.revealed
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

impl FileTransferPlatform for InMemoryFileTransferPlatform {
    fn default_download_directory(&self) -> AppResult<PathBuf> {
        let dir = self
            .download_dir
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .clone();
        self.ensure_directory(&dir)?;
        Ok(dir)
    }

    fn ensure_directory(&self, dir: &Path) -> AppResult<()> {
        std::fs::create_dir_all(dir)
            .map_err(|e| AppError::Storage(format!("Failed to create dir {}: {e}", dir.display())))
    }

    fn pick_files(&self) -> AppResult<Vec<PickedFileItem>> {
        Ok(Vec::new())
    }

    fn pick_folder_files(&self) -> AppResult<Vec<PickedFileItem>> {
        Ok(Vec::new())
    }

    fn pick_download_directory(&self, _initial_dir: &Path) -> AppResult<Option<PathBuf>> {
        Ok(None)
    }

    fn resolve_paths(&self, paths: &[PathBuf]) -> AppResult<Vec<PickedFileItem>> {
        collect_files_from_paths(paths)
    }

    fn open_file(&self, path: &Path) -> AppResult<()> {
        self.opened
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(path.to_path_buf());
        Ok(())
    }

    fn show_in_folder(&self, path: &Path) -> AppResult<()> {
        self.revealed
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push(path.to_path_buf());
        Ok(())
    }
}
