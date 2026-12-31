use std::path::{Path, PathBuf};

use crate::core::error::{AppError, AppResult};
use crate::core::protocol::constants::{
    MAX_BROWSE_REL_PATH_LEN, MAX_TRANSFER_REL_PATH_DEPTH, MAX_TRANSFER_REL_PATH_LEN,
    TRANSFER_PART_SUFFIX,
};

/// Maximum sanitized filename length in Unicode scalar values (matches Dart).
pub const MAX_FILE_NAME_LENGTH: usize = 180;
/// Maximum preserved file extension length including the leading dot.
pub const MAX_EXTENSION_LENGTH: usize = 24;
/// Maximum collision suffixes tried (`name (1).ext` .. `name (9999).ext`).
pub const MAX_COLLISION_ATTEMPTS: usize = 9999;

/// Validated, collision-safe local destination paths strictly confined inside
/// the configured download root directory.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SafeFileTarget {
    pub file_name: String,
    pub target_path: PathBuf,
    pub part_path: PathBuf,
}

/// Sanitizes an untrusted peer-supplied filename into a safe single basename.
///
/// Mirrors `lib/core/security/path_sanitizer.dart` byte-for-byte in behavior:
/// - rejects empty/whitespace-only names, `.`, `..`, and C0/DEL/C1 control chars
/// - strips POSIX `/` and Windows `\` directory components (takes last non-empty segment)
/// - replaces NTFS forbidden chars `< > : " / \ | ? *` with `_`
/// - trims whitespace and strips trailing `.` and ` `
/// - neutralizes Windows reserved device names (`CON`, `PRN`, `AUX`, `NUL`,
///   `COM1-9`, `LPT1-9` including superscript `¹²³`) by prefixing `_`
/// - caps length to `MAX_FILE_NAME_LENGTH` while preserving extensions `<= MAX_EXTENSION_LENGTH`
pub fn sanitize_file_name(raw_name: &str) -> AppResult<String> {
    if raw_name.trim().is_empty() {
        return Err(AppError::Validation("File name cannot be empty.".into()));
    }

    for ch in raw_name.chars() {
        let code = ch as u32;
        if code <= 0x1F || code == 0x7F || (0x80..=0x9F).contains(&code) {
            return Err(AppError::Validation(
                "File name contains forbidden control characters.".into(),
            ));
        }
    }

    // Strip any POSIX or Windows directory components by splitting on both
    // separators and taking the final non-empty segment.
    let last_segment = raw_name
        .split(['/', '\\'])
        .rfind(|s| !s.is_empty())
        .ok_or_else(|| AppError::Validation("File name is invalid.".into()))?;

    if last_segment == "." || last_segment == ".." {
        return Err(AppError::Validation(
            "File name cannot be \".\" or \"..\".".into(),
        ));
    }

    let mut candidate: String = last_segment
        .chars()
        .map(|ch| if is_ntfs_forbidden(ch) { '_' } else { ch })
        .collect();
    candidate = strip_trailing_dots_and_spaces(candidate.trim());

    if candidate.is_empty() || candidate == "." || candidate == ".." {
        return Err(AppError::Validation(
            "File name is invalid after sanitization.".into(),
        ));
    }

    candidate = neutralize_windows_reserved_name(&candidate);
    candidate = cap_length_preserving_extension(&candidate);
    candidate = strip_trailing_dots_and_spaces(&candidate);

    if candidate.is_empty() || candidate == "." || candidate == ".." {
        return Err(AppError::Validation(
            "File name is invalid after sanitization.".into(),
        ));
    }

    candidate = neutralize_windows_reserved_name(&candidate);
    Ok(candidate)
}

/// Resolves a collision-safe final path and `.lanbeam.part` path strictly
/// inside `download_root`, using a caller-supplied existence check for
/// deterministic testing.
pub fn resolve_safe_target_path_with<F>(
    download_root: &Path,
    raw_name: &str,
    mut exists_check: F,
) -> AppResult<SafeFileTarget>
where
    F: FnMut(&Path) -> bool,
{
    let sanitized = sanitize_file_name(raw_name)?;
    let root = normalize_root(download_root)?;

    let (stem, ext) = split_stem_and_ext(&sanitized);

    for attempt in 0..=MAX_COLLISION_ATTEMPTS {
        let candidate_name = if attempt == 0 {
            sanitized.clone()
        } else {
            format!("{stem} ({attempt}){ext}")
        };

        let target_path = root.join(&candidate_name);
        let part_name = format!("{candidate_name}{TRANSFER_PART_SUFFIX}");
        let part_path = root.join(&part_name);

        if target_path.parent() != Some(root.as_path())
            || part_path.parent() != Some(root.as_path())
        {
            return Err(AppError::Validation(
                "Resolved transfer path escapes download root.".into(),
            ));
        }

        if !exists_check(&target_path) && !exists_check(&part_path) {
            return Ok(SafeFileTarget {
                file_name: candidate_name,
                target_path,
                part_path,
            });
        }
    }

    Err(AppError::Validation(
        "Too many colliding files with the same name in download folder.".into(),
    ))
}

/// Sanitizes an untrusted folder-transfer relative path (e.g. `"Trip/Day 1/photo.jpg"`)
/// into safe path segments strictly bounded by depth and length.
///
/// Mirrors `PathSanitizer.sanitizeRelativePath` in Dart:
/// - rejects empty/whitespace strings, length > `MAX_TRANSFER_REL_PATH_LEN`
/// - rejects C0/DEL/C1 control chars, `:`, leading `/` or `\`
/// - rejects `.` and `..` traversal segments
/// - sanitizes every segment via `sanitize_file_name`
/// - requires `1..=MAX_TRANSFER_REL_PATH_DEPTH` segments
pub fn sanitize_relative_path(raw_rel_path: &str) -> AppResult<Vec<String>> {
    if raw_rel_path.trim().is_empty() {
        return Err(AppError::Validation(
            "Relative path cannot be empty.".into(),
        ));
    }
    if raw_rel_path.len() > MAX_TRANSFER_REL_PATH_LEN {
        return Err(AppError::Validation("Relative path is too long.".into()));
    }
    for ch in raw_rel_path.chars() {
        let code = ch as u32;
        if code <= 0x1F || code == 0x7F || (0x80..=0x9F).contains(&code) {
            return Err(AppError::Validation(
                "Relative path contains forbidden control characters.".into(),
            ));
        }
        if ch == ':' {
            return Err(AppError::Validation(
                "Relative path cannot contain drive prefixes or colons.".into(),
            ));
        }
    }
    if raw_rel_path.starts_with('/') || raw_rel_path.starts_with('\\') {
        return Err(AppError::Validation(
            "Relative path cannot be absolute.".into(),
        ));
    }

    let mut segments = Vec::new();
    for raw_seg in raw_rel_path.split(['/', '\\']) {
        if raw_seg.is_empty() {
            continue;
        }
        if raw_seg == "." || raw_seg == ".." {
            return Err(AppError::Validation(
                "Path traversal segments are forbidden.".into(),
            ));
        }
        let clean = sanitize_file_name(raw_seg)?;
        segments.push(clean);
    }

    if segments.is_empty() {
        return Err(AppError::Validation(
            "Relative path has no valid segments.".into(),
        ));
    }
    if segments.len() > MAX_TRANSFER_REL_PATH_DEPTH {
        return Err(AppError::Validation(
            "Relative path exceeds maximum folder nesting depth.".into(),
        ));
    }
    Ok(segments)
}

/// Resolves a collision-safe target path and `.lanbeam.part` path strictly inside
/// `download_root`, preserving sanitized subdirectories when `raw_rel_path` is provided.
pub fn resolve_safe_relative_target_path_with<F>(
    download_root: &Path,
    raw_rel_path: Option<&str>,
    raw_file_name: &str,
    mut exists_check: F,
) -> AppResult<SafeFileTarget>
where
    F: FnMut(&Path) -> bool,
{
    let Some(rel) = raw_rel_path.map(str::trim).filter(|s| !s.is_empty()) else {
        return resolve_safe_target_path_with(download_root, raw_file_name, exists_check);
    };

    let segments = sanitize_relative_path(rel)?;
    let root = normalize_root(download_root)?;

    let (dir_segments, leaf_name) = match segments.split_last() {
        Some((last, rest)) => (rest, last.as_str()),
        None => {
            return Err(AppError::Validation(
                "Relative path has no leaf file name.".into(),
            ))
        }
    };

    let mut target_dir = root.clone();
    for seg in dir_segments {
        target_dir.push(seg);
        if let Ok(sym_meta) = std::fs::symlink_metadata(&target_dir) {
            if sym_meta.file_type().is_symlink() {
                return Err(AppError::Auth(
                    "Symlink directories cannot be traversed during folder transfer.".into(),
                ));
            }
        }
    }

    if !target_dir.starts_with(&root) {
        return Err(AppError::Validation(
            "Resolved folder path escapes download root.".into(),
        ));
    }

    let (stem, ext) = split_stem_and_ext(leaf_name);
    for attempt in 0..=MAX_COLLISION_ATTEMPTS {
        let candidate_name = if attempt == 0 {
            leaf_name.to_string()
        } else {
            format!("{stem} ({attempt}){ext}")
        };
        let target_path = target_dir.join(&candidate_name);
        let part_name = format!("{candidate_name}{TRANSFER_PART_SUFFIX}");
        let part_path = target_dir.join(&part_name);

        if target_path.parent() != Some(target_dir.as_path())
            || part_path.parent() != Some(target_dir.as_path())
            || !target_path.starts_with(&root)
            || !part_path.starts_with(&root)
        {
            return Err(AppError::Validation(
                "Resolved transfer path escapes download root.".into(),
            ));
        }

        if !exists_check(&target_path) && !exists_check(&part_path) {
            return Ok(SafeFileTarget {
                file_name: candidate_name,
                target_path,
                part_path,
            });
        }
    }

    Err(AppError::Validation(
        "Too many colliding files with the same name in destination folder.".into(),
    ))
}

/// Resolves a collision-safe target path strictly inside `download_root` with optional
/// preserved subdirectory tree.
pub fn resolve_safe_relative_target_path(
    download_root: &Path,
    raw_rel_path: Option<&str>,
    raw_file_name: &str,
) -> AppResult<SafeFileTarget> {
    resolve_safe_relative_target_path_with(download_root, raw_rel_path, raw_file_name, |p| {
        p.exists()
    })
}

/// Resolves a collision-safe final path and `.lanbeam.part` path strictly
/// inside `download_root` using filesystem existence checks.
pub fn resolve_safe_target_path(download_root: &Path, raw_name: &str) -> AppResult<SafeFileTarget> {
    resolve_safe_target_path_with(download_root, raw_name, |p| p.exists())
}

fn normalize_root(download_root: &Path) -> AppResult<PathBuf> {
    let raw = download_root.as_os_str();
    if raw.is_empty() {
        return Err(AppError::Validation(
            "Download root cannot be empty.".into(),
        ));
    }
    if download_root.is_absolute() {
        Ok(download_root.to_path_buf())
    } else {
        std::env::current_dir()
            .map(|cwd| cwd.join(download_root))
            .map_err(|e| AppError::Storage(format!("Failed to resolve download root: {e}")))
    }
}

fn is_ntfs_forbidden(ch: char) -> bool {
    matches!(ch, '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*')
}

fn strip_trailing_dots_and_spaces(input: &str) -> String {
    input.trim_end_matches(['.', ' ']).to_string()
}

fn is_windows_reserved_stem(stem: &str) -> bool {
    let trimmed = stem.trim();
    let upper = trimmed.to_ascii_uppercase();
    if matches!(upper.as_str(), "CON" | "PRN" | "AUX" | "NUL") {
        return true;
    }
    let rest = if let Some(r) = upper.strip_prefix("COM") {
        r
    } else if let Some(r) = upper.strip_prefix("LPT") {
        r
    } else {
        return false;
    };
    let mut chars = rest.chars();
    match (chars.next(), chars.next()) {
        (Some(d), None) => matches!(d, '1'..='9' | '¹' | '²' | '³'),
        _ => false,
    }
}

fn neutralize_windows_reserved_name(file_name: &str) -> String {
    let stem = match file_name.find('.') {
        Some(idx) => &file_name[..idx],
        None => file_name,
    };
    if is_windows_reserved_stem(stem) {
        format!("_{file_name}")
    } else {
        file_name.to_string()
    }
}

fn split_stem_and_ext(file_name: &str) -> (&str, &str) {
    if let Some(dot_idx) = file_name.rfind('.') {
        if dot_idx > 0 && dot_idx < file_name.len() - 1 {
            return (&file_name[..dot_idx], &file_name[dot_idx..]);
        }
    }
    (file_name, "")
}

fn cap_length_preserving_extension(file_name: &str) -> String {
    let total_chars = file_name.chars().count();
    if total_chars <= MAX_FILE_NAME_LENGTH {
        return file_name.to_string();
    }

    let (stem, ext) = split_stem_and_ext(file_name);
    if !ext.is_empty() {
        let ext_chars = ext.chars().count();
        if ext_chars <= MAX_EXTENSION_LENGTH {
            let max_stem = MAX_FILE_NAME_LENGTH - ext_chars;
            let clipped: String = stem.chars().take(max_stem).collect();
            let clipped = strip_trailing_dots_and_spaces(&clipped);
            if !clipped.is_empty() {
                return format!("{clipped}{ext}");
            }
        }
    }
    file_name.chars().take(MAX_FILE_NAME_LENGTH).collect()
}

/// Resolves an untrusted relative path strictly inside `root_dir`, rejecting
/// traversal segments, drive prefixes, control characters, and symlinks that
/// point outside the canonicalized root directory.
pub fn resolve_pinned_relative_path(root_dir: &Path, relative_path: &str) -> AppResult<PathBuf> {
    if relative_path.len() > MAX_BROWSE_REL_PATH_LEN {
        return Err(AppError::Validation("Relative path is too long.".into()));
    }
    for ch in relative_path.chars() {
        let code = ch as u32;
        if code <= 0x1F || code == 0x7F || (0x80..=0x9F).contains(&code) {
            return Err(AppError::Validation(
                "Relative path contains forbidden control characters.".into(),
            ));
        }
        if ch == ':' {
            return Err(AppError::Validation(
                "Relative path cannot contain drive prefixes or colons.".into(),
            ));
        }
    }

    let trimmed = relative_path.trim();
    let canonical_root = std::fs::canonicalize(root_dir)
        .map_err(|e| AppError::NotFound(format!("Pinned folder is unavailable: {e}")))?;

    if trimmed.is_empty() {
        return Ok(canonical_root);
    }

    if trimmed.starts_with('/') || trimmed.starts_with('\\') {
        return Err(AppError::Validation(
            "Relative path cannot be absolute.".into(),
        ));
    }

    let mut joined = canonical_root.clone();
    for segment in trimmed.split(['/', '\\']) {
        if segment.is_empty() {
            continue;
        }
        if segment == "." || segment == ".." {
            return Err(AppError::Validation(
                "Path traversal segments are forbidden.".into(),
            ));
        }
        joined.push(segment);
        let sym_meta = std::fs::symlink_metadata(&joined)
            .map_err(|e| AppError::NotFound(format!("Requested path not found: {e}")))?;
        if sym_meta.file_type().is_symlink() {
            return Err(AppError::Auth(
                "Symlinks cannot be traversed inside pinned folders.".into(),
            ));
        }
    }

    let canonical_target = std::fs::canonicalize(&joined)
        .map_err(|e| AppError::NotFound(format!("Requested path not found: {e}")))?;
    if !canonical_target.starts_with(&canonical_root) {
        return Err(AppError::Auth(
            "Resolved path escapes pinned media root.".into(),
        ));
    }
    Ok(canonical_target)
}
