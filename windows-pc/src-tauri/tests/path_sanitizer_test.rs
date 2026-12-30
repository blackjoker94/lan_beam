use std::collections::HashSet;
use std::path::PathBuf;

use lanbeam_hub_lib::core::security::path_sanitizer::{
    resolve_safe_target_path_with, sanitize_file_name, MAX_FILE_NAME_LENGTH,
};

#[test]
fn strips_posix_and_windows_traversal_segments() {
    assert_eq!(sanitize_file_name("../../etc/passwd").unwrap(), "passwd");
    assert_eq!(
        sanitize_file_name(r"..\..\Windows\System32\evil.exe").unwrap(),
        "evil.exe"
    );
    assert_eq!(
        sanitize_file_name(r"mixed/path\to/../final.apk").unwrap(),
        "final.apk"
    );
}

#[test]
fn replaces_ntfs_forbidden_chars_and_trailing_dots_or_spaces() {
    assert_eq!(
        sanitize_file_name("a<b>c:d\"e|f?g*.txt").unwrap(),
        "a_b_c_d_e_f_g_.txt"
    );
    assert_eq!(
        sanitize_file_name("invoice.pdf...   ").unwrap(),
        "invoice.pdf"
    );
    assert_eq!(sanitize_file_name("  photo.png  ").unwrap(), "photo.png");
}

#[test]
fn neutralizes_windows_reserved_device_names_including_superscripts() {
    for reserved in [
        "CON",
        "con.txt",
        "PRN.log",
        "AUX.bin",
        "NUL",
        "COM1.dat",
        "com9.txt",
        "COM¹.txt",
        "LPT1.prn",
        "lpt9",
        "LPT².log",
        "LPT³.log",
    ] {
        let sanitized = sanitize_file_name(reserved).unwrap();
        assert!(
            sanitized.starts_with('_'),
            "expected reserved name {reserved} to be prefixed with _, got {sanitized}"
        );
    }
}

#[test]
fn rejects_empty_dot_dotdot_and_control_characters() {
    for bad in [
        "",
        "   ",
        ".",
        "..",
        "///",
        "\\\\\\",
        "...",
        "file\0name.txt",
        "file\nname.txt",
        "file\rname.txt",
        "file\x1fname.txt",
        "file\x7fname.txt",
        "file\u{0085}name.txt",
    ] {
        assert!(
            sanitize_file_name(bad).is_err(),
            "expected rejection for {bad:?}"
        );
    }
}

#[test]
fn caps_long_filenames_while_preserving_extension() {
    let long_stem = "a".repeat(250);
    let raw = format!("{long_stem}.mp4");
    let sanitized = sanitize_file_name(&raw).unwrap();
    assert_eq!(sanitized.chars().count(), MAX_FILE_NAME_LENGTH);
    assert!(sanitized.ends_with(".mp4"));
}

#[test]
fn collision_resolution_checks_both_final_target_and_part_file() {
    let root = PathBuf::from(if cfg!(windows) {
        r"C:\LanBeamDownloads"
    } else {
        "/tmp/lanbeam_downloads"
    });
    let mut existing = HashSet::new();
    existing.insert(root.join("report.pdf"));
    existing.insert(root.join("report (1).pdf.lanbeam.part"));

    let target = resolve_safe_target_path_with(&root, "report.pdf", |p| existing.contains(p))
        .expect("should resolve collision-safe target");

    assert_eq!(target.file_name, "report (2).pdf");
    assert_eq!(target.target_path, root.join("report (2).pdf"));
    assert_eq!(target.part_path, root.join("report (2).pdf.lanbeam.part"));
    assert_eq!(target.target_path.parent(), Some(root.as_path()));
    assert_eq!(target.part_path.parent(), Some(root.as_path()));
}
