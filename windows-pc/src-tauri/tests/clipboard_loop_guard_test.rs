use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::Arc;

use lanbeam_hub_lib::core::network::https_wss_server::Clock;
use lanbeam_hub_lib::core::platform::clipboard_win::ClipboardLoopGuard;

struct ManualClock(AtomicI64);

impl ManualClock {
    fn new(start_ms: i64) -> Self {
        Self(AtomicI64::new(start_ms))
    }

    fn advance_secs(&self, secs: i64) {
        self.0.fetch_add(secs * 1000, Ordering::SeqCst);
    }
}

impl Clock for ManualClock {
    fn now_ms(&self) -> i64 {
        self.0.load(Ordering::SeqCst)
    }
}

#[test]
fn computes_deterministic_lowercase_sha256_digest() {
    assert_eq!(
        ClipboardLoopGuard::compute_sha256("hello"),
        "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    );
}

#[test]
fn suppresses_echo_immediately_after_remote_receive() {
    let clock = Arc::new(ManualClock::new(1_000_000));
    let mut guard = ClipboardLoopGuard::with_default_window(clock);
    let hash = ClipboardLoopGuard::compute_sha256("from-phone");
    guard.record_remote_received(&hash);
    assert!(guard.should_suppress_auto_sync(&hash));
}

#[test]
fn suppresses_duplicate_after_outbound_send() {
    let clock = Arc::new(ManualClock::new(1_000_000));
    let mut guard = ClipboardLoopGuard::with_default_window(clock);
    let hash = ClipboardLoopGuard::compute_sha256("from-pc");
    guard.record_outbound_sent(&hash);
    assert!(guard.should_suppress_auto_sync(&hash));
}

#[test]
fn allows_distinct_newly_copied_text() {
    let clock = Arc::new(ManualClock::new(1_000_000));
    let mut guard = ClipboardLoopGuard::with_default_window(clock);
    guard.record_remote_received(&ClipboardLoopGuard::compute_sha256("old"));
    let next = ClipboardLoopGuard::compute_sha256("new-copy");
    assert!(!guard.should_suppress_auto_sync(&next));
}

#[test]
fn expires_old_remote_hash_after_suppression_window() {
    let clock = Arc::new(ManualClock::new(1_000_000));
    let mut guard = ClipboardLoopGuard::with_default_window(clock.clone());
    let first = ClipboardLoopGuard::compute_sha256("first");
    let second = ClipboardLoopGuard::compute_sha256("second");

    guard.record_remote_received(&first);
    guard.mark_local_observed(&second);
    assert!(guard.should_suppress_auto_sync(&first));

    clock.advance_secs(16);
    assert!(!guard.should_suppress_auto_sync(&first));
}
