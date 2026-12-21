use crate::credentials::{self, Credentials};
use crate::input;
use pocket_keys_receiver_core::pairing::{
    MAX_PIN_ATTEMPTS, Pin, PinWindow, PublicKey, Registration, TransactionId,
};
use pocket_keys_receiver_core::secure::StaticKeys;
use serde::Serialize;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};
use tauri::Emitter;
use tokio::sync::Notify;
use zeroize::Zeroizing;

pub(crate) const CREDENTIALS_UNAVAILABLE: &str = "鍵を読み込めません。アプリを再起動してください";

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Snapshot {
    pub(crate) revision: u64,
    pub(crate) state: &'static str,
    pub(crate) detail: &'static str,
    pub(crate) last_connection_error: Option<&'static str>,
    pub(crate) auto_reconnect: bool,
    pub(crate) input_ready: bool,
    pub(crate) autostart: bool,
    pub(crate) registration: &'static str,
    pub(crate) pairing: Option<PairingView>,
    pub(crate) connection_timings: Vec<ConnectionTiming>,
    pub(crate) input_timings: Vec<InputTimingSnapshot>,
}
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct InputTimingSnapshot {
    pub(crate) message_id: Option<String>,
    pub(crate) frame_assembly_ms: Option<u64>,
    pub(crate) processing_ms: u64,
    pub(crate) dispatch_ms: Option<u64>,
    pub(crate) input_ms: Option<u64>,
    pub(crate) status_ms: u64,
    pub(crate) ack_write_ms: u64,
}

pub(crate) fn push_input_timing(
    samples: &mut Vec<InputTimingSnapshot>,
    timing: InputTimingSnapshot,
) {
    if samples.len() >= 12 {
        samples.remove(0);
    }
    samples.push(timing);
}

#[cfg(test)]
mod input_timing_tests {
    use super::{InputTimingSnapshot, push_input_timing};

    #[test]
    fn samples_are_bounded_and_contain_only_timing_metadata() {
        let mut samples = Vec::new();
        for index in 0..20 {
            push_input_timing(
                &mut samples,
                InputTimingSnapshot {
                    message_id: Some(format!("synthetic-{index}")),
                    frame_assembly_ms: Some(index),
                    processing_ms: index,
                    dispatch_ms: Some(0),
                    input_ms: Some(0),
                    status_ms: 0,
                    ack_write_ms: 0,
                },
            );
        }
        assert_eq!(samples.len(), 12);
        assert_eq!(samples[0].message_id.as_deref(), Some("synthetic-8"));
        let json = serde_json::to_string(&samples).unwrap();
        assert!(!json.contains("command"));
        assert!(!json.contains("payload"));
        assert!(!json.contains("backspace"));
    }
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct ConnectionTiming {
    phase: &'static str,
    elapsed_ms: u64,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Candidate {
    pub(crate) id: String,
    pub(crate) name: String,
    pub(crate) rssi: Option<i16>,
}

/// Pairing progress shown in the menu. The PIN appears only here, never in logs.
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct PairingView {
    phase: &'static str,
    candidates: Vec<Candidate>,
    pin: Option<String>,
    remaining_attempts: u8,
    expires_in_seconds: u64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum PairingPhase {
    Scanning,
    Choosing,
    Pairing,
}

pub(crate) struct PairingRequest {
    pub(crate) phase: PairingPhase,
    pub(crate) candidates: Vec<Candidate>,
    pub(crate) chosen: Option<String>,
    pub(crate) pin: Option<(Pin, PinWindow)>,
}

pub(crate) struct Shared {
    pub(crate) status: Mutex<Snapshot>,
    pub(crate) wake: Notify,
    pub(crate) urgent_attempt: AtomicBool,
    pub(crate) waiting: AtomicBool,
    pub(crate) quitting: AtomicBool,
    pub(crate) suspended: AtomicBool,
    pub(crate) hide_after_connect: AtomicBool,
    /// `None` when the OS credential store could not be read; no connection is attempted then.
    pub(crate) credentials: Mutex<Option<Credentials>>,
    pub(crate) pairing: Mutex<Option<PairingRequest>>,
    /// Set by `remove_registration` while it holds the credentials lock, after the removal was saved.
    pub(crate) unpair_requested: AtomicBool,
    /// Device id of the iPhone that last passed KK; tried first when several devices advertise.
    pub(crate) last_authenticated: Mutex<Option<String>>,
}

pub(crate) fn update(
    app: &tauri::AppHandle,
    shared: &Shared,
    state: &'static str,
    detail: &'static str,
) {
    {
        let mut status = shared.status.lock().expect("status lock");
        status.state = state;
        status.detail = detail;
        status.input_ready = input::input_ready();
    }
    publish(app, shared);
}

/// Like `update`, but publishes only when the visible status changes. Called for every
/// acknowledged input, where an unconditional publish re-rendered the window each time.
pub(crate) fn update_if_changed(
    app: &tauri::AppHandle,
    shared: &Shared,
    state: &'static str,
    detail: &'static str,
) {
    let unchanged = {
        let status = shared.status.lock().expect("status lock");
        status.state == state
            && status.detail == detail
            && status.input_ready == input::input_ready()
    };
    if !unchanged {
        update(app, shared, state, detail);
    }
}

pub(crate) fn views(shared: &Shared) -> (&'static str, Option<PairingView>) {
    let registration = match shared
        .credentials
        .lock()
        .expect("credentials lock")
        .as_ref()
        .map(|c| &c.registration)
    {
        None => "unavailable",
        Some(Registration::None) => "none",
        Some(Registration::Provisional { .. }) => "provisional",
        Some(Registration::Registered { .. }) => "registered",
    };
    let now = Instant::now();
    let pairing = shared
        .pairing
        .lock()
        .expect("pairing lock")
        .as_ref()
        .map(|request| PairingView {
            phase: match request.phase {
                PairingPhase::Scanning => "scanning",
                PairingPhase::Choosing => "choosing",
                PairingPhase::Pairing => "pairing",
            },
            candidates: request.candidates.clone(),
            pin: request.pin.as_ref().map(|(pin, _)| pin.as_str().to_owned()),
            remaining_attempts: request
                .pin
                .as_ref()
                .map_or(MAX_PIN_ATTEMPTS, |(_, window)| window.remaining_attempts()),
            expires_in_seconds: request
                .pin
                .as_ref()
                .map_or(0, |(_, window)| window.remaining_time(now).as_secs()),
        });
    (registration, pairing)
}

/// Refreshes registration/pairing views and emits the snapshot.
pub(crate) fn publish(app: &tauri::AppHandle, shared: &Shared) -> Snapshot {
    let (registration, pairing) = views(shared);
    let mut status = shared.status.lock().expect("status lock");
    status.revision += 1;
    status.registration = registration;
    status.pairing = pairing;
    let snapshot = status.clone();
    drop(status);
    let _ = app.emit("receiver-status", snapshot.clone());
    snapshot
}

/// Applies a registration change and persists it; restores the previous state if saving fails.
pub(crate) fn change_registration(
    shared: &Shared,
    change: impl FnOnce(&mut Registration) -> Result<(), &'static str>,
) -> Result<(), &'static str> {
    let mut guard = shared.credentials.lock().expect("credentials lock");
    let credentials = guard.as_mut().ok_or(CREDENTIALS_UNAVAILABLE)?;
    let previous = credentials.registration.clone();
    let result =
        change(&mut credentials.registration).and_then(|()| credentials::save(credentials));
    if result.is_err() {
        credentials.registration = previous;
    }
    result
}

/// Drops the provisional registration of `transaction` if it is still the current one.
pub(crate) fn discard_provisional(shared: &Shared, transaction: &TransactionId) {
    // If saving fails the provisional registration stays until it expires.
    let _ = change_registration(shared, |registration| {
        if matches!(registration, Registration::Provisional { transaction: current, .. } if current == transaction)
        {
            registration.remove();
        }
        Ok(())
    });
}

/// Whether a session with `peer` must end: its registration was removed, replaced or has expired.
pub(crate) fn peer_revoked(shared: &Shared, peer: &PublicKey) -> bool {
    shared
        .credentials
        .lock()
        .expect("credentials lock")
        .as_ref()
        .and_then(|credentials| {
            credentials
                .registration
                .connectable_peer(credentials::now())
        })
        != Some(peer)
}

pub(crate) fn connection_stopped(shared: &Shared) -> bool {
    shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
}

pub(crate) fn own_keys(shared: &Shared) -> Result<StaticKeys, &'static str> {
    let guard = shared.credentials.lock().expect("credentials lock");
    let credentials = guard.as_ref().ok_or(CREDENTIALS_UNAVAILABLE)?;
    StaticKeys::from_private(Zeroizing::new(credentials.keys.private_bytes().to_vec()))
        .map_err(|_| CREDENTIALS_UNAVAILABLE)
}

#[cfg(target_os = "macos")]
pub(crate) fn record_connection_timing(
    app: &tauri::AppHandle,
    shared: &Shared,
    phase: &'static str,
    elapsed: Duration,
) {
    let mut status = shared.status.lock().expect("status lock");
    status.revision += 1;
    if status.connection_timings.len() == 12 {
        status.connection_timings.remove(0);
    }
    status.connection_timings.push(ConnectionTiming {
        phase,
        elapsed_ms: elapsed.as_millis().min(u64::MAX as u128) as u64,
    });
    let snapshot = status.clone();
    drop(status);
    let _ = app.emit("receiver-status", snapshot);
}
