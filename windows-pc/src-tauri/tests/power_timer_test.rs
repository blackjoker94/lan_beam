use std::sync::atomic::{AtomicI64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::Duration;

use lanbeam_hub_lib::core::network::https_wss_server::Clock;
use lanbeam_hub_lib::core::platform::power_control_win::{
    PowerActionExecutor, PowerTimerService, SystemPowerMode,
};
use lanbeam_hub_lib::core::protocol::constants::MAX_POWER_TIMER_SECONDS;
use tokio::sync::Notify;
use tokio_util::sync::CancellationToken;

struct ManualClock(AtomicI64);
impl ManualClock {
    fn new(ms: i64) -> Self {
        Self(AtomicI64::new(ms))
    }
}
impl Clock for ManualClock {
    fn now_ms(&self) -> i64 {
        self.0.load(Ordering::SeqCst)
    }
}

#[derive(Default)]
struct FakePowerExecutor {
    sleep_calls: AtomicUsize,
    shutdown_calls: AtomicUsize,
    executed: Notify,
}
impl PowerActionExecutor for FakePowerExecutor {
    fn sleep_now(&self) -> bool {
        self.sleep_calls.fetch_add(1, Ordering::SeqCst);
        self.executed.notify_one();
        true
    }
    fn shutdown_now(&self) -> bool {
        self.shutdown_calls.fetch_add(1, Ordering::SeqCst);
        self.executed.notify_one();
        true
    }
}

#[tokio::test(start_paused = true)]
async fn counts_down_each_second_and_executes_sleep_at_zero() {
    let executor = Arc::new(FakePowerExecutor::default());
    let cancel = CancellationToken::new();
    let svc = PowerTimerService::new(
        Arc::clone(&executor) as Arc<dyn PowerActionExecutor>,
        Arc::new(ManualClock::new(1_767_015_000_000)),
        cancel.clone(),
    );
    let mut rx = svc.subscribe();

    let first = svc
        .schedule(SystemPowerMode::Sleep, 3)
        .expect("schedule sleep");
    assert!(first.active);
    assert_eq!(first.remaining_sec, 3);
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 3);

    tokio::task::yield_now().await;
    tokio::time::advance(Duration::from_secs(1)).await;
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 2);

    tokio::time::advance(Duration::from_secs(1)).await;
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 1);

    tokio::time::advance(Duration::from_secs(1)).await;
    let final_tick = rx.recv().await.unwrap();
    assert!(!final_tick.active);
    assert_eq!(final_tick.remaining_sec, 0);

    // Wait deterministically for spawn_blocking executor to finish.
    executor.executed.notified().await;
    assert_eq!(executor.sleep_calls.load(Ordering::SeqCst), 1);
    assert_eq!(executor.shutdown_calls.load(Ordering::SeqCst), 0);
    cancel.cancel();
}

#[tokio::test(start_paused = true)]
async fn cancel_stops_countdown_and_prevents_execution() {
    let executor = Arc::new(FakePowerExecutor::default());
    let cancel = CancellationToken::new();
    let svc = PowerTimerService::new(
        Arc::clone(&executor) as Arc<dyn PowerActionExecutor>,
        Arc::new(ManualClock::new(1_767_015_000_000)),
        cancel.clone(),
    );
    let mut rx = svc.subscribe();

    svc.schedule(SystemPowerMode::Shutdown, 5)
        .expect("schedule shutdown");
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 5);
    tokio::task::yield_now().await;

    tokio::time::advance(Duration::from_secs(1)).await;
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 4);
    tokio::time::advance(Duration::from_secs(1)).await;
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 3);
    assert_eq!(svc.current_tick().remaining_sec, 3);

    let stopped = svc.cancel();
    assert!(!stopped.active);
    assert!(!svc.current_tick().active);

    for _ in 0..10 {
        tokio::time::advance(Duration::from_secs(1)).await;
        tokio::task::yield_now().await;
    }
    assert_eq!(executor.shutdown_calls.load(Ordering::SeqCst), 0);
    assert_eq!(executor.sleep_calls.load(Ordering::SeqCst), 0);
    cancel.cancel();
}

#[tokio::test(start_paused = true)]
async fn rescheduling_replaces_previous_timer_cleanly() {
    let executor = Arc::new(FakePowerExecutor::default());
    let cancel = CancellationToken::new();
    let svc = PowerTimerService::new(
        Arc::clone(&executor) as Arc<dyn PowerActionExecutor>,
        Arc::new(ManualClock::new(1_767_015_000_000)),
        cancel.clone(),
    );
    let mut rx = svc.subscribe();

    svc.schedule(SystemPowerMode::Sleep, 2)
        .expect("first timer");
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 2);
    tokio::task::yield_now().await;
    tokio::time::advance(Duration::from_secs(1)).await;
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 1);

    svc.schedule(SystemPowerMode::Shutdown, 3)
        .expect("second timer");
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 3);
    tokio::task::yield_now().await;

    tokio::time::advance(Duration::from_secs(1)).await;
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 2);
    tokio::time::advance(Duration::from_secs(1)).await;
    assert_eq!(rx.recv().await.unwrap().remaining_sec, 1);
    assert_eq!(executor.sleep_calls.load(Ordering::SeqCst), 0);
    assert_eq!(executor.shutdown_calls.load(Ordering::SeqCst), 0);
    assert_eq!(svc.current_tick().mode, Some(SystemPowerMode::Shutdown));
    assert_eq!(svc.current_tick().remaining_sec, 1);

    tokio::time::advance(Duration::from_secs(1)).await;
    assert!(!rx.recv().await.unwrap().active);
    executor.executed.notified().await;
    assert_eq!(executor.shutdown_calls.load(Ordering::SeqCst), 1);
    assert_eq!(executor.sleep_calls.load(Ordering::SeqCst), 0);
    cancel.cancel();
}

#[tokio::test]
async fn rejects_durations_outside_valid_bounds() {
    let svc = PowerTimerService::new(
        Arc::new(FakePowerExecutor::default()),
        Arc::new(ManualClock::new(1_767_015_000_000)),
        CancellationToken::new(),
    );
    assert!(svc.schedule(SystemPowerMode::Sleep, 0).is_err());
    assert!(svc
        .schedule(SystemPowerMode::Sleep, MAX_POWER_TIMER_SECONDS + 1)
        .is_err());
}
