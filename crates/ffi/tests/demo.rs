//! The FFI surface end to end, on demo data: nothing on disk is touched.

use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use usagetray_ffi::{
    format_cost, format_tokens, refresh_choices, CoreConfig, CoreObserver, CoreState, CostMode,
    UsageCore,
};

struct Observer(Mutex<Sender<CoreState>>);

impl CoreObserver for Observer {
    fn on_state(&self, state: CoreState) {
        let _ = self.0.lock().unwrap().send(state);
    }
    fn notify(&self, _title: String, _body: String) {}
}

fn demo() -> (Arc<UsageCore>, std::sync::mpsc::Receiver<CoreState>) {
    let (tx, rx) = channel();
    let core = UsageCore::new(
        CoreConfig {
            data_dir: None,
            demo: true,
        },
        Arc::new(Observer(Mutex::new(tx))),
    )
    .expect("demo core");
    (core, rx)
}

#[test]
fn the_observer_gets_the_first_state_without_asking() {
    let (_core, rx) = demo();
    let state = rx
        .recv_timeout(Duration::from_secs(5))
        .expect("a first state");
    assert!(state.demo);
    assert!(!state.accounts.is_empty());
    assert!(state.accounts.iter().any(|a| !a.windows.is_empty()));
}

#[test]
fn settings_round_trip_and_publish() {
    let (core, rx) = demo();
    rx.recv_timeout(Duration::from_secs(5)).unwrap();
    let mut s = core.settings();
    s.notifications = !s.notifications;
    s.cost_mode = CostMode::Tokens;
    core.set_settings(s.clone());
    assert_eq!(core.settings(), s);
    let published = rx
        .recv_timeout(Duration::from_secs(5))
        .expect("a state after the change");
    assert_eq!(published.settings, s);
}

#[test]
fn usage_report_reads_the_demo_store() {
    let (core, _rx) = demo();
    let report = core.usage_report("7d".into(), "provider".into(), CostMode::Usd);
    assert!(report.demo);
    assert!(report.total.total > 0);
    assert!(!report.rows.is_empty());
}

#[test]
fn dropping_the_core_inside_a_callback_does_not_panic() {
    struct Dropper(Mutex<Option<Arc<UsageCore>>>, Mutex<Sender<()>>);
    impl CoreObserver for Dropper {
        fn on_state(&self, _: CoreState) {
            self.0.lock().unwrap().take();
            let _ = self.1.lock().unwrap().send(());
        }
        fn notify(&self, _: String, _: String) {}
    }
    let (tx, rx) = channel();
    let observer = Arc::new(Dropper(Mutex::new(None), Mutex::new(tx)));
    let core = UsageCore::new(
        CoreConfig {
            data_dir: None,
            demo: true,
        },
        observer.clone(),
    )
    .unwrap();
    *observer.0.lock().unwrap() = Some(core);
    rx.recv_timeout(Duration::from_secs(5))
        .expect("callback ran");
}

#[test]
fn formatting_matches_the_other_apps() {
    assert_eq!(format_tokens(12_345), "12k");
    assert_eq!(format_tokens(3_400_000), "3.4M");
    assert_eq!(format_cost(1.234, CostMode::Usd), "$1.23");
    assert_eq!(format_cost(20_350.4, CostMode::Idr), "Rp20.350");
    assert_eq!(format_cost(1.0, CostMode::Tokens), "");
    let choices = refresh_choices();
    assert!(!choices.is_empty());
    assert!(choices.windows(2).all(|w| w[0] < w[1]));
}

#[test]
fn idr_rate_is_positive() {
    let (core, _rx) = demo();
    assert!(core.idr_rate() > 0.0);
}
