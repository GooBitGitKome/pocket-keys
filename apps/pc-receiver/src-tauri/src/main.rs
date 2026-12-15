#![cfg_attr(
    all(target_os = "windows", not(debug_assertions)),
    windows_subsystem = "windows"
)]

use std::{
    fs,
    sync::{
        Arc, Mutex, OnceLock, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

#[cfg(target_os = "macos")]
use std::collections::HashSet;

#[cfg(target_os = "macos")]
use btleplug::api::CentralEvent;
use btleplug::{
    api::{Central, Manager as _, Peripheral as _, ScanFilter},
    platform::{Adapter, Manager},
};
use futures::{FutureExt, StreamExt};
use pocket_keys_receiver_core::{RX_UUID, SERVICE_UUID, TX_UUID, processor::Processor};
use serde::Serialize;
use tauri::{Emitter, Manager as TauriManager, WindowEvent, image::Image, tray::TrayIconBuilder};
use tauri_plugin_autostart::{MacosLauncher, ManagerExt as _};
use tokio::sync::Notify;
use uuid::Uuid;

mod credentials;
mod input;
mod power;
mod secure_link;
use credentials::Credentials;
use input::DesktopInput;
use pocket_keys_receiver_core::{
    pairing::{
        MAX_PIN_ATTEMPTS, Pin, PinRejected, PinWindow, PublicKey, Registration, RegistrationError,
        TransactionId,
    },
    secure::{Session, StaticKeys},
};
use secure_link::Link;
use serde_json::{Value, json};
use zeroize::Zeroizing;

/// Shown while no iPhone is registered; connection and input stay disabled.
const REGISTRATION_REQUIRED: &str = "iPhoneを登録すると接続できます";
const CREDENTIALS_UNAVAILABLE: &str = "鍵を読み込めません。アプリを再起動してください";
const PAIRING_CANCELLED: &str = "登録を取り消しました";
/// Shown while a registration whose `pair_committed` was lost is confirmed with `pair_recover`.
const RECOVERING_REGISTRATION: &str = "iPhoneとの登録を確定しています";
const RECOVERY_REJECTED: &str = "iPhoneで登録を確認できませんでした。もう一度登録してください";
/// Most advertising devices tried per connection attempt; each has its own link and KK deadlines.
const MAX_CANDIDATES: usize = 3;

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Snapshot {
    revision: u64,
    state: &'static str,
    detail: &'static str,
    last_connection_error: Option<&'static str>,
    auto_reconnect: bool,
    input_ready: bool,
    autostart: bool,
    registration: &'static str,
    pairing: Option<PairingView>,
    connection_timings: Vec<ConnectionTiming>,
    input_timings: Vec<InputTimingSnapshot>,
}
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct InputTimingSnapshot {
    message_id: Option<String>,
    frame_assembly_ms: Option<u64>,
    processing_ms: u64,
    dispatch_ms: Option<u64>,
    input_ms: Option<u64>,
    status_ms: u64,
    ack_write_ms: u64,
}

fn push_input_timing(samples: &mut Vec<InputTimingSnapshot>, timing: InputTimingSnapshot) {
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
struct ConnectionTiming {
    phase: &'static str,
    elapsed_ms: u64,
}

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Candidate {
    id: String,
    name: String,
    rssi: Option<i16>,
}

/// Pairing progress shown in the menu. The PIN appears only here, never in logs.
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct PairingView {
    phase: &'static str,
    candidates: Vec<Candidate>,
    pin: Option<String>,
    remaining_attempts: u8,
    expires_in_seconds: u64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum PairingPhase {
    Scanning,
    Choosing,
    Pairing,
}

struct PairingRequest {
    phase: PairingPhase,
    candidates: Vec<Candidate>,
    chosen: Option<String>,
    pin: Option<(Pin, PinWindow)>,
}

struct Shared {
    status: Mutex<Snapshot>,
    wake: Notify,
    urgent_attempt: AtomicBool,
    waiting: AtomicBool,
    quitting: AtomicBool,
    suspended: AtomicBool,
    hide_after_connect: AtomicBool,
    /// `None` when the OS credential store could not be read; no connection is attempted then.
    credentials: Mutex<Option<Credentials>>,
    pairing: Mutex<Option<PairingRequest>>,
    /// Set by `remove_registration` while it holds the credentials lock, after the removal was saved.
    unpair_requested: AtomicBool,
    /// Device id of the iPhone that last passed KK; tried first when several devices advertise.
    last_authenticated: Mutex<Option<String>>,
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
static POWER_WAKE: OnceLock<Weak<Shared>> = OnceLock::new();

#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn pk_install_power_notifications() -> i32;
    fn pk_remove_power_notifications();
    fn pk_install_sleep_notifications() -> i32;
    fn pk_remove_sleep_notifications();
    fn pk_activity_begin();
    fn pk_activity_end();
    fn pk_bluetooth_authorization() -> i32;
    fn pk_request_accessibility_permission() -> i32;
}

#[cfg(target_os = "windows")]
unsafe extern "C" {
    fn pk_windows_power_install() -> i32;
    fn pk_windows_power_remove();
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
#[unsafe(no_mangle)]
pub extern "C" fn pk_power_changed() {
    if let Some(shared) = POWER_WAKE.get().and_then(Weak::upgrade) {
        shared.wake.notify_one();
    }
}

#[cfg(any(target_os = "macos", target_os = "windows"))]
#[unsafe(no_mangle)]
pub extern "C" fn pk_sleep_changed(sleeping: i32) {
    if let Some(shared) = POWER_WAKE.get().and_then(Weak::upgrade) {
        shared.suspended.store(sleeping != 0, Ordering::SeqCst);
        if sleeping == 0 {
            shared.urgent_attempt.store(true, Ordering::SeqCst);
        }
        shared.wake.notify_one();
    }
}

fn update(app: &tauri::AppHandle, shared: &Shared, state: &'static str, detail: &'static str) {
    {
        let mut status = shared.status.lock().expect("status lock");
        status.state = state;
        status.detail = detail;
        status.input_ready = input::input_ready();
    }
    publish(app, shared);
}

fn views(shared: &Shared) -> (&'static str, Option<PairingView>) {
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
fn publish(app: &tauri::AppHandle, shared: &Shared) -> Snapshot {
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
fn change_registration(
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
fn discard_provisional(shared: &Shared, transaction: &TransactionId) {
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
fn peer_revoked(shared: &Shared, peer: &PublicKey) -> bool {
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

fn connection_stopped(shared: &Shared) -> bool {
    shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
}

fn own_keys(shared: &Shared) -> Result<StaticKeys, &'static str> {
    let guard = shared.credentials.lock().expect("credentials lock");
    let credentials = guard.as_ref().ok_or(CREDENTIALS_UNAVAILABLE)?;
    StaticKeys::from_private(Zeroizing::new(credentials.keys.private_bytes().to_vec()))
        .map_err(|_| CREDENTIALS_UNAVAILABLE)
}

#[cfg(target_os = "macos")]
fn record_connection_timing(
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

#[tauri::command]
fn get_status(shared: tauri::State<'_, Arc<Shared>>) -> Snapshot {
    let (registration, pairing) = views(&shared);
    let mut status = shared.status.lock().expect("status lock");
    status.registration = registration;
    status.pairing = pairing;
    status.clone()
}

#[tauri::command]
fn start_pairing(
    app: tauri::AppHandle,
    shared: tauri::State<'_, Arc<Shared>>,
) -> Result<Snapshot, &'static str> {
    match shared
        .credentials
        .lock()
        .expect("credentials lock")
        .as_ref()
    {
        None => return Err(CREDENTIALS_UNAVAILABLE),
        Some(c) if c.registration.is_registered() => {
            return Err("登録済みのiPhoneを削除してから登録してください");
        }
        Some(_) => {}
    }
    *shared.pairing.lock().expect("pairing lock") = Some(PairingRequest {
        phase: PairingPhase::Scanning,
        candidates: Vec::new(),
        chosen: None,
        pin: None,
    });
    shared.urgent_attempt.store(true, Ordering::SeqCst);
    shared.wake.notify_one();
    Ok(publish(&app, &shared))
}

#[tauri::command]
fn rescan_pairing_candidates(
    app: tauri::AppHandle,
    shared: tauri::State<'_, Arc<Shared>>,
) -> Result<Snapshot, &'static str> {
    {
        let mut pairing = shared.pairing.lock().expect("pairing lock");
        let request = pairing.as_mut().ok_or("登録を開始してください")?;
        if request.phase != PairingPhase::Choosing {
            return Err("iPhoneを探しています");
        }
        request.phase = PairingPhase::Scanning;
        request.candidates.clear();
    }
    shared.wake.notify_one();
    Ok(publish(&app, &shared))
}

/// Explicit candidate selection; the PIN and its 5-minute window start here.
#[tauri::command]
fn choose_pairing_candidate(
    id: String,
    app: tauri::AppHandle,
    shared: tauri::State<'_, Arc<Shared>>,
) -> Result<Snapshot, &'static str> {
    {
        let mut pairing = shared.pairing.lock().expect("pairing lock");
        let request = pairing.as_mut().ok_or("登録を開始してください")?;
        if request.phase != PairingPhase::Choosing || !request.candidates.iter().any(|c| c.id == id)
        {
            return Err("候補を選び直してください");
        }
        let pin = Pin::generate().map_err(|_| "PINを作成できません")?;
        request.pin = Some((pin, PinWindow::new(Instant::now())));
        request.chosen = Some(id);
        request.phase = PairingPhase::Pairing;
    }
    shared.wake.notify_one();
    Ok(publish(&app, &shared))
}

#[tauri::command]
fn cancel_pairing(app: tauri::AppHandle, shared: tauri::State<'_, Arc<Shared>>) -> Snapshot {
    shared.pairing.lock().expect("pairing lock").take();
    shared.wake.notify_one();
    publish(&app, &shared)
}

/// Removes the registration locally; an active session sends `unpair` and closes.
#[tauri::command]
fn remove_registration(
    app: tauri::AppHandle,
    shared: tauri::State<'_, Arc<Shared>>,
) -> Result<Snapshot, &'static str> {
    {
        let mut guard = shared.credentials.lock().expect("credentials lock");
        let credentials = guard.as_mut().ok_or(CREDENTIALS_UNAVAILABLE)?;
        let previous = std::mem::replace(&mut credentials.registration, Registration::None);
        if let Err(reason) = credentials::save(credentials) {
            credentials.registration = previous;
            return Err(reason);
        }
        // Set before the lock is released, so a session that sees the removal also sees the request.
        shared.unpair_requested.store(true, Ordering::SeqCst);
    }
    shared.wake.notify_one();
    update(&app, &shared, "disconnected", REGISTRATION_REQUIRED);
    Ok(get_status(shared))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct MacPermissions {
    accessibility: bool,
    bluetooth: &'static str,
}

#[tauri::command]
fn get_mac_permissions() -> Option<MacPermissions> {
    #[cfg(target_os = "macos")]
    {
        let bluetooth = match unsafe { pk_bluetooth_authorization() } {
            0 => "notDetermined",
            1 => "restricted",
            2 => "denied",
            3 => "allowed",
            _ => "unknown",
        };
        Some(MacPermissions {
            accessibility: input::input_ready(),
            bluetooth,
        })
    }
    #[cfg(not(target_os = "macos"))]
    {
        None
    }
}

#[tauri::command]
fn request_mac_accessibility_permission() -> Option<MacPermissions> {
    #[cfg(target_os = "macos")]
    unsafe {
        pk_request_accessibility_permission();
    }
    get_mac_permissions()
}

#[tauri::command]
fn open_mac_permission_settings(app: tauri::AppHandle, kind: &str) -> Result<(), &'static str> {
    #[cfg(target_os = "macos")]
    {
        let page = match kind {
            "accessibility" => "Privacy_Accessibility",
            "bluetooth" => "Privacy_Bluetooth",
            _ => return Err("設定項目が不正です"),
        };
        let url = format!("x-apple.systempreferences:com.apple.preference.security?{page}");
        std::process::Command::new("open")
            .arg(url)
            .status()
            .map_err(|_| "システム設定を開けません")?
            .success()
            .then_some(())
            .ok_or("システム設定を開けません")?;
        if let Some(window) = app.get_webview_window("main") {
            let _ = window.hide();
        }
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = app;
        let _ = kind;
        Err("この操作はmacOS専用です")
    }
}

#[tauri::command]
fn set_autostart(
    enabled: bool,
    app: tauri::AppHandle,
    shared: tauri::State<'_, Arc<Shared>>,
) -> Result<Snapshot, &'static str> {
    // Registration changes only after an explicit click in the settings panel.
    if enabled {
        app.autolaunch().enable()
    } else {
        app.autolaunch().disable()
    }
    .map_err(|_| "自動起動の設定を変更できません")?;
    let mut status = shared.status.lock().expect("status lock");
    status.autostart = app.autolaunch().is_enabled().unwrap_or(false);
    status.revision += 1;
    let snapshot = status.clone();
    drop(status);
    let _ = app.emit("receiver-status", snapshot.clone());
    Ok(snapshot)
}

#[tauri::command]
fn reconnect_now(shared: tauri::State<'_, Arc<Shared>>) -> Snapshot {
    let status = shared.status.lock().expect("status lock").clone();
    let waiting = shared.waiting.load(Ordering::SeqCst);
    if status.auto_reconnect && waiting {
        shared.hide_after_connect.store(true, Ordering::SeqCst);
        shared.urgent_attempt.store(true, Ordering::SeqCst);
        shared.wake.notify_one();
    }
    get_status(shared)
}

#[tauri::command]
fn cancel_auto_hide(shared: tauri::State<'_, Arc<Shared>>) {
    shared.hide_after_connect.store(false, Ordering::SeqCst);
}

#[tauri::command]
fn set_auto_reconnect(
    enabled: bool,
    shared: tauri::State<'_, Arc<Shared>>,
    app: tauri::AppHandle,
) -> Result<Snapshot, &'static str> {
    save_auto_reconnect(&app, enabled)?;
    {
        let mut status = shared.status.lock().expect("status lock");
        status.auto_reconnect = enabled;
    }
    if enabled {
        shared.urgent_attempt.store(true, Ordering::SeqCst);
        update(&app, &shared, "reconnecting", "接続を探しています");
    } else {
        update(&app, &shared, "disconnected", "自動再接続を停止しました");
    }
    shared.wake.notify_one();
    Ok(get_status(shared))
}

fn settings_path(app: &tauri::AppHandle) -> Result<std::path::PathBuf, &'static str> {
    app.path()
        .app_config_dir()
        .map(|dir| dir.join("receiver-state"))
        .map_err(|_| "設定を保存できません")
}

fn load_auto_reconnect(app: &tauri::AppHandle) -> bool {
    let Ok(path) = settings_path(app) else {
        return false;
    };
    match fs::read(path) {
        Ok(bytes) => bytes == b"1",
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => true,
        Err(_) => false,
    }
}

fn save_auto_reconnect(app: &tauri::AppHandle, enabled: bool) -> Result<(), &'static str> {
    let path = settings_path(app)?;
    fs::create_dir_all(path.parent().ok_or("設定を保存できません")?)
        .map_err(|_| "設定を保存できません")?;
    let temporary = path.with_extension("tmp");
    fs::write(&temporary, if enabled { b"1" } else { b"0" }).map_err(|_| "設定を保存できません")?;
    fs::rename(&temporary, &path).map_err(|_| "設定を保存できません")
}

#[tauri::command]
fn hide_menu(app: tauri::AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.hide();
    }
}

#[tauri::command]
fn request_quit(shared: tauri::State<'_, Arc<Shared>>) {
    shared.quitting.store(true, Ordering::SeqCst);
    shared.wake.notify_one();
}

fn show_menu(app: &tauri::AppHandle) {
    if let Some(shared) = app.try_state::<Arc<Shared>>() {
        let reconnecting = {
            let status = shared.status.lock().expect("status lock");
            status.state != "connected" && status.auto_reconnect
        };
        shared
            .hide_after_connect
            .store(reconnecting, Ordering::SeqCst);
    }
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.center();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

async fn make_adapter() -> Result<Adapter, &'static str> {
    let manager = Manager::new()
        .await
        .map_err(|_| "Bluetoothを利用できません")?;
    manager
        .adapters()
        .await
        .map_err(|_| "Bluetoothを利用できません")?
        .into_iter()
        .next()
        .ok_or("Bluetoothアダプターがありません")
}

/// A device advertising the PocketKeys service; KK decides whether it is the registered iPhone.
struct Advertiser {
    id: String,
    rssi: Option<i16>,
    device: btleplug::platform::Peripheral,
}

/// Order to try advertisers: the device that last authenticated, then the strongest signal.
fn rank_advertisers(advertisers: &mut Vec<Advertiser>, preferred: Option<&str>) {
    advertisers.sort_by_key(|advertiser| {
        (
            Some(advertiser.id.as_str()) != preferred,
            std::cmp::Reverse(advertiser.rssi),
        )
    });
    advertisers.truncate(MAX_CANDIDATES);
}

#[cfg(target_os = "macos")]
async fn scan_candidates(
    app: &tauri::AppHandle,
    shared: &Shared,
    adapter: &Adapter,
    service: Uuid,
    scan_seconds: u64,
    attempt_started: Instant,
) -> Result<Option<Vec<Advertiser>>, &'static str> {
    // Keep CoreBluetooth's peripheral handles across scans. clear_peripherals()
    // cancels their connections asynchronously, so calling it immediately
    // before every scan can race the next connect request. Only events observed
    // by this scan may contribute a candidate below.
    let mut events = adapter.events().await.map_err(|_| "スキャンできません")?;
    let scan_deadline = tokio::time::Instant::now() + Duration::from_secs(scan_seconds);
    let mut first_match_at = None;
    let mut matches = HashSet::new();
    let mut seen_this_scan = HashSet::new();
    let mut fresh_discoveries = HashSet::new();
    record_connection_timing(app, shared, "scan_start", attempt_started.elapsed());
    // Match the Python receiver: scan without an OS service filter, then
    // inspect the advertised service UUID in this process. CoreBluetooth may
    // otherwise omit a peripheral before we can examine its advertisement.
    adapter
        .start_scan(ScanFilter::default())
        .await
        .map_err(|_| "スキャンできません")?;
    let scanned = loop {
        // The native CoreBluetooth probe completed a link after waiting between
        // discovery and connect. Give the advertisement a short settling period
        // even for a pinned peer; keep the original deadline when no match exists.
        let until = first_match_at
            .map(|first: tokio::time::Instant| first + Duration::from_secs(2))
            .unwrap_or(scan_deadline);
        tokio::select! {
            event = tokio::time::timeout_at(until, events.next()) => {
                match event {
                    Ok(Some(CentralEvent::ServicesAdvertisement { id, services })) => {
                        seen_this_scan.insert(id.clone());
                        if !services.contains(&service) {
                            continue;
                        }
                        if matches.insert(id) && matches.len() == 1 {
                            record_connection_timing(
                                app,
                                shared,
                                "advertisement_seen",
                                attempt_started.elapsed(),
                            );
                        }
                        first_match_at.get_or_insert_with(tokio::time::Instant::now);
                    }
                    Ok(Some(CentralEvent::DeviceDiscovered(id))) => {
                        fresh_discoveries.insert(id.clone());
                        seen_this_scan.insert(id);
                    }
                    Ok(Some(CentralEvent::DeviceUpdated(id))) => {
                        seen_this_scan.insert(id);
                    }
                    Ok(Some(_)) => {}
                    Ok(None) => break Err("スキャンできません"),
                    Err(_) => break Ok(()),
                }
            }
            _ = shared.wake.notified() => {
                if shared.quitting.load(Ordering::SeqCst)
                    || shared.suspended.load(Ordering::SeqCst)
                    || !shared.status.lock().expect("status lock").auto_reconnect {
                    break Ok(());
                }
            }
        }
    };
    let _ = adapter.stop_scan().await;
    scanned?;
    if shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
    {
        record_connection_timing(app, shared, "scan_cancelled", attempt_started.elapsed());
        return Ok(None);
    }
    // The event stream is bounded. A newly discovered handle may have refreshed
    // properties even if its ServicesAdvertisement event was lost. An existing
    // handle can retain an old service UUID, so never use its cached properties
    // as a substitute for a current ServicesAdvertisement event.
    let property_matches = tokio::time::timeout(Duration::from_secs(2), async {
        let mut found = HashSet::new();
        for id in &fresh_discoveries {
            let Ok(device) = adapter.peripheral(id).await else {
                continue;
            };
            if device
                .properties()
                .await
                .ok()
                .flatten()
                .is_some_and(|properties| properties.services.contains(&service))
            {
                found.insert(device.id());
            }
        }
        found
    })
    .await
    .map_err(|_| "スキャンを確認できません")?;
    if matches.is_empty() && !property_matches.is_empty() {
        record_connection_timing(
            app,
            shared,
            "scan_properties_match",
            attempt_started.elapsed(),
        );
    }
    matches.extend(property_matches);
    if matches.is_empty() {
        if !seen_this_scan.is_empty() {
            record_connection_timing(
                app,
                shared,
                "scan_other_devices_seen",
                attempt_started.elapsed(),
            );
        }
        record_connection_timing(app, shared, "scan_no_match", attempt_started.elapsed());
        return Err("iPhoneを検出できません");
    }
    record_connection_timing(
        app,
        shared,
        if matches.len() > 1 {
            "scan_multiple"
        } else {
            "scan_selected"
        },
        attempt_started.elapsed(),
    );
    let mut advertisers = Vec::with_capacity(matches.len());
    for id in matches {
        if let Ok(device) = adapter.peripheral(&id).await {
            let rssi = device
                .properties()
                .await
                .ok()
                .flatten()
                .and_then(|properties| properties.rssi);
            advertisers.push(Advertiser {
                id: id.to_string(),
                rssi,
                device,
            });
        }
    }
    if advertisers.is_empty() {
        return Err("iPhoneを検出できません");
    }
    Ok(Some(advertisers))
}

async fn connection(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    adapter: &Adapter,
    scan_seconds: u64,
    connect_seconds: u64,
    process_started: Instant,
) -> Result<bool, &'static str> {
    let service = Uuid::parse_str(SERVICE_UUID).map_err(|_| "設定エラー")?;
    let tx = Uuid::parse_str(TX_UUID).map_err(|_| "設定エラー")?;
    let rx = Uuid::parse_str(RX_UUID).map_err(|_| "設定エラー")?;
    #[cfg(target_os = "macos")]
    let attempt_started = Instant::now();
    update(app, shared, "reconnecting", "iPhoneを探しています");
    #[cfg(target_os = "macos")]
    let mut advertisers = match scan_candidates(
        app,
        shared,
        adapter,
        service,
        scan_seconds,
        attempt_started,
    )
    .await?
    {
        Some(advertisers) => advertisers,
        None => return Ok(false),
    };
    #[cfg(not(target_os = "macos"))]
    let mut advertisers = {
        adapter
            .start_scan(ScanFilter {
                services: vec![service],
            })
            .await
            .map_err(|_| "スキャンできません")?;
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_secs(scan_seconds)) => {},
            _ = shared.wake.notified() => {
                let _ = adapter.stop_scan().await;
                if shared.quitting.load(Ordering::SeqCst) || shared.suspended.load(Ordering::SeqCst) || !shared.status.lock().expect("status lock").auto_reconnect {
                    return Ok(false);
                }
            }
        }
        let devices = adapter
            .peripherals()
            .await
            .map_err(|_| "スキャンできません");
        let _ = adapter.stop_scan().await;
        let devices = devices?;
        let mut advertisers = Vec::new();
        for device in devices {
            if let Some(properties) = device
                .properties()
                .await
                .ok()
                .flatten()
                .filter(|p| p.services.contains(&service))
            {
                advertisers.push(Advertiser {
                    id: device.id().to_string(),
                    rssi: properties.rssi,
                    device,
                });
            }
        }
        if advertisers.is_empty() {
            return Err("iPhoneを検出できません");
        }
        advertisers
    };
    let preferred = shared
        .last_authenticated
        .lock()
        .expect("last authenticated lock")
        .clone();
    rank_advertisers(&mut advertisers, preferred.as_deref());
    // Other devices may advertise the service too. One that fails before KK authenticates it is
    // not the registered iPhone; the attempt fails only when none authenticates.
    let mut first_error = None;
    for Advertiser { id, device, .. } in advertisers {
        if connection_stopped(shared) {
            return Ok(false);
        }
        update(app, shared, "reconnecting", "接続を準備しています");
        #[cfg(target_os = "macos")]
        record_connection_timing(app, shared, "connect_start", attempt_started.elapsed());
        let deadline = tokio::time::Instant::now() + Duration::from_secs(connect_seconds);
        let connect_result = match tokio::time::timeout_at(deadline, device.connect()).await {
            Ok(Ok(())) => Ok(()),
            Ok(Err(_)) => Err("BLE接続に失敗しました"),
            Err(_) => Err("BLE接続がタイムアウトしました"),
        };
        if let Err(reason) = connect_result {
            #[cfg(target_os = "macos")]
            {
                record_connection_timing(
                    app,
                    shared,
                    if reason == "BLE接続がタイムアウトしました" {
                        "connect_timeout"
                    } else {
                        "connect_error"
                    },
                    attempt_started.elapsed(),
                );
                if reason == "BLE接続がタイムアウトしました" {
                    let phase =
                        match tokio::time::timeout(Duration::from_secs(1), device.is_connected())
                            .await
                        {
                            Ok(Ok(true)) => "link_up_after_timeout",
                            Ok(Ok(false)) => "link_down_after_timeout",
                            _ => "link_state_unknown",
                        };
                    record_connection_timing(app, shared, phase, attempt_started.elapsed());
                }
            }
            cleanup_link(&device).await?;
            first_error.get_or_insert(reason);
            continue;
        }
        #[cfg(target_os = "macos")]
        record_connection_timing(app, shared, "connect_ready", attempt_started.elapsed());
        let discovery_result =
            match tokio::time::timeout_at(deadline, device.discover_services()).await {
                Ok(Ok(())) => Ok(()),
                Ok(Err(_)) => Err("サービスを確認できません"),
                Err(_) => Err("サービス確認がタイムアウトしました"),
            };
        if let Err(reason) = discovery_result {
            #[cfg(target_os = "macos")]
            record_connection_timing(
                app,
                shared,
                if reason == "サービス確認がタイムアウトしました" {
                    "services_timeout"
                } else {
                    "services_error"
                },
                attempt_started.elapsed(),
            );
            cleanup_link(&device).await?;
            first_error.get_or_insert(reason);
            continue;
        }
        #[cfg(target_os = "macos")]
        record_connection_timing(app, shared, "services_ready", attempt_started.elapsed());
        if connection_stopped(shared) {
            cleanup_link(&device).await?;
            return Ok(false);
        }
        let end = connected_session(app, shared, processor, &device, tx, rx, process_started).await;
        let cleanup = cleanup_link(&device).await;
        processor.disconnect();
        cleanup?;
        match end {
            SessionEnd::Unauthenticated(reason) => {
                first_error.get_or_insert(reason);
            }
            SessionEnd::Stopped(reason) => return Err(reason),
            SessionEnd::Authenticated(result) => {
                *shared
                    .last_authenticated
                    .lock()
                    .expect("last authenticated lock") = Some(id);
                return result.map(|()| true);
            }
        }
    }
    Err(first_error.unwrap_or("iPhoneを検出できません"))
}

/// How a session with one advertising device ended.
enum SessionEnd {
    /// The device was not authenticated as the registered iPhone (GATT setup or KK failed).
    Unauthenticated(&'static str),
    /// Stopped before KK for a reason unrelated to the device.
    Stopped(&'static str),
    /// KK authenticated the registered iPhone; the session ran and ended with this result.
    Authenticated(Result<(), &'static str>),
}

const CLEANUP_INCOMPLETE: &str = "接続の終了を確認できません。アプリを再起動してください";

async fn cleanup_link(device: &btleplug::platform::Peripheral) -> Result<(), &'static str> {
    let _ = tokio::time::timeout(Duration::from_secs(5), device.disconnect()).await;
    if tokio::time::timeout(Duration::from_secs(2), device.is_connected())
        .await
        .unwrap_or(Ok(true))
        .unwrap_or(true)
    {
        return Err(CLEANUP_INCOMPLETE);
    }
    Ok(())
}

fn find_characteristic(
    device: &btleplug::platform::Peripheral,
    id: Uuid,
    missing: &'static str,
) -> Result<btleplug::api::Characteristic, &'static str> {
    device
        .characteristics()
        .into_iter()
        .find(|c| c.uuid == id)
        .ok_or(missing)
}

async fn connected_session(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    device: &btleplug::platform::Peripheral,
    tx: Uuid,
    rx: Uuid,
    process_started: Instant,
) -> SessionEnd {
    let setup = async {
        let tx_char = find_characteristic(device, tx, "TXがありません")?;
        let rx_char = find_characteristic(device, rx, "RXがありません")?;
        let notifications = device
            .notifications()
            .await
            .map_err(|_| "通知を受信できません")?;
        device
            .subscribe(&tx_char)
            .await
            .map_err(|_| "通知を購読できません")?;
        Ok::<_, &'static str>((tx_char, rx_char, notifications))
    }
    .await;
    let (tx_char, rx_char, notifications) = match setup {
        Ok(setup) => setup,
        Err(reason) => return SessionEnd::Unauthenticated(reason),
    };
    let link = Link::new(device, &rx_char, tx, notifications);
    let end = active_session(app, shared, processor, link, process_started).await;
    let _ = tokio::time::timeout(Duration::from_secs(5), device.unsubscribe(&tx_char)).await;
    end
}

/// Keeps macOS from throttling the hidden receiver while a session is active.
struct InputActivity;
impl InputActivity {
    fn begin() -> Self {
        #[cfg(target_os = "macos")]
        unsafe {
            pk_activity_begin();
        }
        Self
    }
}
impl Drop for InputActivity {
    fn drop(&mut self) {
        #[cfg(target_os = "macos")]
        unsafe {
            pk_activity_end();
        }
    }
}

fn message_type(bytes: &[u8]) -> Option<String> {
    serde_json::from_slice::<Value>(bytes)
        .ok()?
        .get("type")?
        .as_str()
        .map(str::to_owned)
}

/// Authenticates the registered (or provisional) iPhone with Noise KK, completes a provisional
/// registration with `pair_recover`, then handles encrypted traffic only.
async fn active_session<S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin>(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    mut link: Link<'_, S>,
    process_started: Instant,
) -> SessionEnd {
    // Cleared before the registration is read: a later removal is seen by `peer_revoked`, with the
    // request set.
    shared.unpair_requested.store(false, Ordering::SeqCst);
    let (peer, recover) = {
        let guard = shared.credentials.lock().expect("credentials lock");
        let Some(credentials) = guard.as_ref() else {
            return SessionEnd::Stopped(CREDENTIALS_UNAVAILABLE);
        };
        let registration = &credentials.registration;
        let Some(peer) = registration.connectable_peer(credentials::now()) else {
            return SessionEnd::Stopped(REGISTRATION_REQUIRED);
        };
        let recover = match registration {
            Registration::Provisional { transaction, .. } => Some(*transaction),
            _ => None,
        };
        (*peer, recover)
    };
    let keys = match own_keys(shared) {
        Ok(keys) => keys,
        Err(reason) => return SessionEnd::Stopped(reason),
    };
    update(
        app,
        shared,
        "reconnecting",
        if recover.is_some() {
            RECOVERING_REGISTRATION
        } else {
            "iPhoneを認証しています"
        },
    );
    let connected = secure_link::connect(&mut link, &keys, &peer).await;
    drop(keys);
    let mut session = match connected {
        Ok(session) => session,
        Err(reason) => return SessionEnd::Unauthenticated(reason),
    };
    if peer_revoked(shared, &peer) {
        return SessionEnd::Authenticated(
            if send_unpair_if_requested(shared, &mut link, &mut session).await {
                Ok(())
            } else {
                Err(REGISTRATION_REQUIRED)
            },
        );
    }
    if let Some(transaction) = recover {
        if let Err(reason) =
            recover_registration(shared, &mut link, &mut session, &transaction).await
        {
            return SessionEnd::Authenticated(Err(reason));
        }
    }
    SessionEnd::Authenticated(
        serve_session(
            app,
            shared,
            processor,
            link,
            session,
            &peer,
            process_started,
        )
        .await,
    )
}

/// Tells the iPhone that its registration was removed on this PC, when that ended the session.
async fn send_unpair_if_requested<
    S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin,
>(
    shared: &Shared,
    link: &mut Link<'_, S>,
    session: &mut Session,
) -> bool {
    if !shared.unpair_requested.swap(false, Ordering::SeqCst) {
        return false;
    }
    let _ = link
        .send_sealed(session, &secure_link::pairing_message("unpair", json!({})))
        .await;
    true
}

/// Completes a provisional registration whose `pair_committed` was lost. The iPhone answers
/// `pair_recover` with the proof only the two parties of that XXpsk0 handshake can compute.
async fn recover_registration<
    S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin,
>(
    shared: &Shared,
    link: &mut Link<'_, S>,
    session: &mut Session,
    transaction: &TransactionId,
) -> Result<(), &'static str> {
    let request = secure_link::pairing_message(
        "pair_recover",
        json!({"transaction": secure_link::encode_transaction(transaction)}),
    );
    link.send_sealed(session, &request).await?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    let reply = match link
        .expect_sealed(session, "pair_recovered", deadline)
        .await
    {
        Ok(reply) => reply,
        Err(secure_link::PEER_ABORTED) => {
            discard_provisional(shared, transaction);
            return Err(RECOVERY_REJECTED);
        }
        // The link failed: the provisional registration stays for another attempt until it expires.
        Err(reason) => return Err(reason),
    };
    let proof = secure_link::decode_proof(&reply)
        .ok()
        .filter(|_| secure_link::transaction_matches(&reply, transaction));
    let recovered = match proof {
        Some(proof) => change_registration(shared, |registration| {
            registration
                .recover(transaction, &proof, credentials::now())
                .map_err(|error| match error {
                    RegistrationError::ProofMismatch => RECOVERY_REJECTED,
                    _ => "登録を確定できません",
                })
        }),
        None => Err(RECOVERY_REJECTED),
    };
    if recovered == Err(RECOVERY_REJECTED) {
        link.abort_sealed(session, "failed").await;
        discard_provisional(shared, transaction);
    }
    recovered
}

/// Handles encrypted traffic with the authenticated, registered iPhone `peer`.
async fn serve_session<S: futures::Stream<Item = btleplug::api::ValueNotification> + Unpin>(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    mut link: Link<'_, S>,
    mut session: Session,
    peer: &PublicKey,
    process_started: Instant,
) -> Result<(), &'static str> {
    let _activity = InputActivity::begin();
    let hello = json!({"type":"hello","version":2,"protocol_version":2,
        "specification_version":"2.7","application_version":env!("CARGO_PKG_VERSION"),"platform":if cfg!(target_os="macos") {"macOS"} else {"Windows"},
        "capabilities":["sender_info","office_shortcuts","trackpad","trackpad_unacked_v1","trackpad_drag_v1","trackpad_double_click_v1"]});
    link.send_sealed(&mut session, &hello).await?;
    if shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
    {
        return Ok(());
    }
    update(app, shared, "connected", "iPhoneからの通信を待っています");
    let mut hide_at = (shared.hide_after_connect.load(Ordering::SeqCst) && input::input_ready())
        .then(|| tokio::time::Instant::now() + Duration::from_secs(2));
    let mut heartbeat = tokio::time::interval(Duration::from_secs(30));
    heartbeat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    'session: loop {
        if shared.suspended.load(Ordering::SeqCst) {
            break;
        }
        tokio::select! {
            // A removal or stop request wins over frames that are already waiting.
            biased;
            _ = shared.wake.notified() => {
                if peer_revoked(shared, peer) {
                    send_unpair_if_requested(shared, &mut link, &mut session).await;
                    break;
                }
                if connection_stopped(shared) { break; }
            }
            _ = heartbeat.tick() => {},
            _ = async {
                if let Some(at) = hide_at { tokio::time::sleep_until(at).await; }
                else { std::future::pending::<()>().await; }
            } => {
                hide_at = None;
                if shared.hide_after_connect.swap(false, Ordering::SeqCst) {
                    if let Some(window) = app.get_webview_window("main") { let _ = window.hide(); }
                }
            }
            item = link.notifications.next() => {
                let Some(first) = item else { break; };
                // Drain frames that are already waiting, merging movement, before
                // executing it. btleplug silently drops the oldest of 16 otherwise.
                let mut next = Some(first);
                let mut drained = 0;
                while let Some(item) = next.take() {
                    drained += 1;
                    if link.is_tx(&item) {
                        let processing_started = Instant::now();
                        if let Some(bytes) = link.open_frame(&mut session, &item.value)? {
                            if message_type(&bytes).as_deref() == Some("unpair") {
                                change_registration(shared, |registration| {
                                    registration.remove();
                                    Ok(())
                                })?;
                                update(app, shared, "disconnected", "iPhoneで登録が解除されました");
                                return Ok(());
                            }
                            if peer_revoked(shared, peer) {
                                send_unpair_if_requested(shared, &mut link, &mut session).await;
                                break 'session;
                            }
                            if let Some(ack) = processor.receive_message(&bytes, process_started.elapsed().as_millis() as u64) {
                                let processing_ms = processing_started.elapsed().as_millis() as u64;
                                let input_timing = processor.input().take_last_timing();
                                let detail = match ack.get("error").and_then(|value| value.as_str()) {
                                    Some("CLIPBOARD_READ_FAILED") => input::clipboard_read_failure_detail(),
                                    Some("CLIPBOARD_WRITE_FAILED") => "クリップボードへ本文を書き込めません",
                                    Some("PASTE_FAILED") => "貼り付け操作を送れません",
                                    Some("INPUT_FAILED") => "入力先と権限を確認してください",
                                    Some(_) => "受信データを処理できません",
                                    None => "iPhoneからの通信を待っています",
                                };
                                let status_started = Instant::now();
                                update(app, shared, "connected", detail);
                                let status_ms = status_started.elapsed().as_millis() as u64;
                                let ack_started = Instant::now();
                                link.send_sealed(&mut session, &ack).await?;
                                let timing = InputTimingSnapshot {
                                    message_id: ack.get("id").and_then(|value| value.as_str()).map(str::to_owned),
                                    frame_assembly_ms: None,
                                    processing_ms,
                                    dispatch_ms: input_timing.map(|value| value.dispatch_ms),
                                    input_ms: input_timing.map(|value| value.input_ms),
                                    status_ms,
                                    ack_write_ms: ack_started.elapsed().as_millis() as u64,
                                };
                                let mut status = shared.status.lock().expect("status lock");
                                push_input_timing(&mut status.input_timings, timing);
                            }
                        }
                    }
                    if drained < 64 {
                        next = link.notifications.next().now_or_never().flatten();
                    }
                }
                processor.flush_pointer();
            }
        }
        if !link.is_connected().await {
            break;
        }
    }
    shared.hide_after_connect.store(false, Ordering::SeqCst);
    Ok(())
}

/// Lists advertising PocketKeys iPhones for explicit selection.
async fn scan_all(shared: &Shared, adapter: &Adapter) -> Result<Vec<Candidate>, &'static str> {
    let service = Uuid::parse_str(SERVICE_UUID).map_err(|_| "設定エラー")?;
    adapter
        .start_scan(ScanFilter::default())
        .await
        .map_err(|_| "スキャンできません")?;
    let deadline = tokio::time::Instant::now() + Duration::from_secs(6);
    loop {
        tokio::select! {
            _ = tokio::time::sleep_until(deadline) => break,
            _ = shared.wake.notified() => {
                if shared.quitting.load(Ordering::SeqCst) || shared.pairing.lock().expect("pairing lock").is_none() {
                    break;
                }
            }
        }
    }
    let devices = adapter.peripherals().await;
    let _ = adapter.stop_scan().await;
    let mut found = Vec::new();
    for device in devices.map_err(|_| "スキャンできません")? {
        if let Ok(Some(properties)) = device.properties().await {
            if properties.services.contains(&service) {
                found.push(Candidate {
                    id: device.id().to_string(),
                    name: properties.local_name.unwrap_or_else(|| "名前なし".into()),
                    rssi: properties.rssi,
                });
            }
        }
    }
    found.sort_by_key(|c| std::cmp::Reverse(c.rssi));
    Ok(found)
}

async fn pairing_cancelled(shared: &Shared) {
    loop {
        shared.wake.notified().await;
        if shared.quitting.load(Ordering::SeqCst)
            || shared.pairing.lock().expect("pairing lock").is_none()
        {
            return;
        }
    }
}

fn record_pin_failure(shared: &Shared) {
    if let Some((_, window)) = shared
        .pairing
        .lock()
        .expect("pairing lock")
        .as_mut()
        .and_then(|request| request.pin.as_mut())
    {
        window.record_failure();
    }
}

fn pin_remaining(shared: &Shared) -> Duration {
    shared
        .pairing
        .lock()
        .expect("pairing lock")
        .as_ref()
        .and_then(|request| request.pin.as_ref())
        .map_or(Duration::ZERO, |(_, window)| {
            window.remaining_time(Instant::now())
        })
}

/// `begun` is set to the transaction once its provisional registration was saved.
async fn pair_device(
    app: &tauri::AppHandle,
    shared: &Shared,
    adapter: &Adapter,
    id: &str,
    pin: &Pin,
    deadline: tokio::time::Instant,
    begun: &mut Option<TransactionId>,
) -> Result<(), &'static str> {
    let device = adapter
        .peripherals()
        .await
        .map_err(|_| "スキャンできません")?
        .into_iter()
        .find(|device| device.id().to_string() == id)
        .ok_or("選択したiPhoneが見つかりません。もう一度探してください")?;
    update(
        app,
        shared,
        "reconnecting",
        "選択したiPhoneに接続しています",
    );
    let connect_deadline = tokio::time::Instant::now() + Duration::from_secs(15);
    let linked = async {
        tokio::time::timeout_at(connect_deadline, device.connect())
            .await
            .map_err(|_| "BLE接続がタイムアウトしました")?
            .map_err(|_| "BLE接続に失敗しました")?;
        tokio::time::timeout_at(connect_deadline, device.discover_services())
            .await
            .map_err(|_| "サービス確認がタイムアウトしました")?
            .map_err(|_| "サービスを確認できません")
    }
    .await;
    let result = match linked {
        Ok(()) => tokio::select! {
            result = pair_on_device(app, shared, &device, pin, deadline, begun) => result,
            _ = pairing_cancelled(shared) => Err(PAIRING_CANCELLED),
        },
        Err(reason) => Err(reason),
    };
    cleanup_link(&device).await?;
    result
}

/// CPace + XXpsk0, provisional registration, then the encrypted commit exchange.
async fn pair_on_device(
    app: &tauri::AppHandle,
    shared: &Shared,
    device: &btleplug::platform::Peripheral,
    pin: &Pin,
    deadline: tokio::time::Instant,
    begun: &mut Option<TransactionId>,
) -> Result<(), &'static str> {
    let tx = Uuid::parse_str(TX_UUID).map_err(|_| "設定エラー")?;
    let rx = Uuid::parse_str(RX_UUID).map_err(|_| "設定エラー")?;
    let tx_char = find_characteristic(device, tx, "TXがありません")?;
    let rx_char = find_characteristic(device, rx, "RXがありません")?;
    let notifications = device
        .notifications()
        .await
        .map_err(|_| "通知を受信できません")?;
    device
        .subscribe(&tx_char)
        .await
        .map_err(|_| "通知を購読できません")?;
    let keys = own_keys(shared)?;
    let mut link = Link::new(device, &rx_char, tx, notifications);
    update(app, shared, "reconnecting", "iPhoneにPINを入力してください");
    let run = secure_link::pair(&mut link, pin, &keys, deadline).await;
    drop(keys);
    let answered = run.answered;
    let outcome = async {
        let secure_link::Paired {
            peer,
            transaction,
            proof,
            mut session,
        } = run.result?;
        let remaining = pin_remaining(shared);
        change_registration(shared, |registration| {
            registration
                .begin(peer, transaction, proof, remaining, credentials::now())
                .map_err(|_| "登録済みのiPhoneがあります")
        })?;
        *begun = Some(transaction);
        link.send_sealed(
            &mut session,
            &secure_link::pairing_message(
                "pair_commit",
                json!({"transaction": secure_link::encode_transaction(&transaction)}),
            ),
        )
        .await?;
        let reply = link
            .expect_sealed(
                &mut session,
                "pair_committed",
                tokio::time::Instant::now() + Duration::from_secs(15),
            )
            .await?;
        if !secure_link::transaction_matches(&reply, &transaction) {
            return Err(secure_link::PROTOCOL_ERROR);
        }
        change_registration(shared, |registration| {
            registration
                .commit(&transaction, credentials::now())
                .map_err(|_| "登録を確定できません")
        })
    }
    .await;
    // Once the provisional registration exists the PIN was proven; a later failure is recovered
    // with KK instead of counting against the PIN.
    if outcome.is_err() && answered && begun.is_none() {
        record_pin_failure(shared);
    }
    outcome
}

async fn get_adapter(cache: &mut Option<Adapter>) -> Result<Adapter, &'static str> {
    // CoreBluetooth peripheral handles belong to one adapter; reuse it on macOS.
    if cfg!(target_os = "macos") {
        if let Some(adapter) = cache.as_ref() {
            return Ok(adapter.clone());
        }
    }
    let adapter = make_adapter().await?;
    if cfg!(target_os = "macos") {
        *cache = Some(adapter.clone());
    }
    Ok(adapter)
}

/// One step of the explicit pairing flow: scan, wait for a choice, or run the PIN exchange.
async fn pairing_step(
    app: &tauri::AppHandle,
    shared: &Shared,
    phase: PairingPhase,
    cache: &mut Option<Adapter>,
) {
    match phase {
        PairingPhase::Choosing => {
            update(
                app,
                shared,
                "disconnected",
                "登録するiPhoneを選んでください",
            );
            shared.wake.notified().await;
        }
        PairingPhase::Scanning => {
            update(
                app,
                shared,
                "reconnecting",
                "登録できるiPhoneを探しています",
            );
            let found = match get_adapter(cache).await {
                Ok(adapter) => scan_all(shared, &adapter).await,
                Err(reason) => Err(reason),
            };
            if let Some(request) = shared
                .pairing
                .lock()
                .expect("pairing lock")
                .as_mut()
                .filter(|request| request.phase == PairingPhase::Scanning)
            {
                request.phase = PairingPhase::Choosing;
                request.candidates = found.as_ref().map_or_else(|_| Vec::new(), Clone::clone);
            }
            shared
                .status
                .lock()
                .expect("status lock")
                .last_connection_error = found.err();
            publish(app, shared);
        }
        PairingPhase::Pairing => {
            let prepared = {
                let mut pairing = shared.pairing.lock().expect("pairing lock");
                let now = Instant::now();
                let checked = pairing.as_ref().and_then(|request| {
                    let (pin, window) = request.pin.as_ref()?;
                    Some(window.check(now).map(|()| {
                        (
                            Pin::parse(pin.as_str()).expect("stored PIN is valid"),
                            tokio::time::Instant::now() + window.remaining_time(now),
                            request.chosen.clone().unwrap_or_default(),
                        )
                    }))
                });
                if matches!(checked, Some(Err(_)) | None) {
                    pairing.take();
                }
                checked
            };
            let (pin, deadline, id) = match prepared {
                Some(Ok(values)) => values,
                Some(Err(PinRejected::TooManyAttempts)) => {
                    update(
                        app,
                        shared,
                        "disconnected",
                        "PINの試行回数が上限に達しました。もう一度登録を始めてください",
                    );
                    return;
                }
                Some(Err(PinRejected::Expired)) => {
                    update(
                        app,
                        shared,
                        "disconnected",
                        "PINの有効期限が切れました。もう一度登録を始めてください",
                    );
                    return;
                }
                None => return,
            };
            let mut begun = None;
            let result = match get_adapter(cache).await {
                Ok(adapter) => {
                    pair_device(app, shared, &adapter, &id, &pin, deadline, &mut begun).await
                }
                Err(reason) => Err(reason),
            };
            match result {
                Ok(()) => {
                    shared.pairing.lock().expect("pairing lock").take();
                    shared
                        .status
                        .lock()
                        .expect("status lock")
                        .last_connection_error = None;
                    shared.urgent_attempt.store(true, Ordering::SeqCst);
                    update(
                        app,
                        shared,
                        "reconnecting",
                        "iPhoneを登録しました。接続しています",
                    );
                }
                Err(reason) => {
                    shared
                        .status
                        .lock()
                        .expect("status lock")
                        .last_connection_error = Some(reason);
                    if let Some(transaction) = begun {
                        let cancelled = shared
                            .pairing
                            .lock()
                            .expect("pairing lock")
                            .take()
                            .is_none();
                        if cancelled {
                            // Cancelled after the PIN was proven: the registration must not complete later.
                            discard_provisional(shared, &transaction);
                            update(app, shared, "disconnected", reason);
                        } else {
                            // `pair_committed` was lost. End the request (a new PIN exchange would only
                            // get `busy`) and confirm the registration over KK with `pair_recover`.
                            shared.urgent_attempt.store(true, Ordering::SeqCst);
                            update(app, shared, "reconnecting", RECOVERING_REGISTRATION);
                        }
                        return;
                    }
                    if shared.pairing.lock().expect("pairing lock").is_none() {
                        update(app, shared, "disconnected", reason);
                        return;
                    }
                    update(app, shared, "reconnecting", reason);
                    tokio::select! {
                        _ = tokio::time::sleep(Duration::from_secs(2)) => {},
                        _ = pairing_cancelled(shared) => {},
                    }
                }
            }
        }
    }
}

async fn receiver_loop(app: tauri::AppHandle, shared: Arc<Shared>) {
    let mut processor = Processor::new(DesktopInput::new(app.clone()));
    let process_started = Instant::now();
    let mut adapter_cache: Option<Adapter> = None;
    let mut failures = 0u32;
    let mut disconnected_since = Instant::now();
    loop {
        if shared.quitting.load(Ordering::SeqCst) {
            break;
        }
        if shared.suspended.load(Ordering::SeqCst) {
            update(&app, &shared, "disconnected", "PCのスリープ中です");
            shared.wake.notified().await;
            continue;
        }
        let pairing_phase = shared
            .pairing
            .lock()
            .expect("pairing lock")
            .as_ref()
            .map(|request| request.phase);
        if let Some(phase) = pairing_phase {
            pairing_step(&app, &shared, phase, &mut adapter_cache).await;
            processor.disconnect();
            continue;
        }
        if !shared.status.lock().expect("status lock").auto_reconnect {
            update(&app, &shared, "disconnected", "自動再接続を停止しました");
            shared.wake.notified().await;
            continue;
        }
        let connectable = {
            let mut guard = shared.credentials.lock().expect("credentials lock");
            guard.as_mut().map(|credentials| {
                let now = credentials::now();
                if credentials.registration.connectable_peer(now).is_none()
                    && credentials.registration.expire(now)
                {
                    // An expired provisional registration is dropped; failing to persist only delays it.
                    let _ = credentials::save(credentials);
                }
                credentials.registration.connectable_peer(now).is_some()
            })
        };
        if connectable != Some(true) {
            update(
                &app,
                &shared,
                "disconnected",
                if connectable.is_none() {
                    CREDENTIALS_UNAVAILABLE
                } else {
                    REGISTRATION_REQUIRED
                },
            );
            shared.wake.notified().await;
            continue;
        }
        let external = power::external_power();
        shared.urgent_attempt.store(false, Ordering::SeqCst);
        #[cfg(target_os = "macos")]
        record_connection_timing(&app, &shared, "adapter_start", Duration::ZERO);
        #[cfg(target_os = "macos")]
        let adapter_started = Instant::now();
        let adapter = get_adapter(&mut adapter_cache).await;
        #[cfg(target_os = "macos")]
        record_connection_timing(
            &app,
            &shared,
            if adapter.is_ok() {
                "adapter_ready"
            } else {
                "adapter_error"
            },
            adapter_started.elapsed(),
        );
        let result = match adapter {
            Ok(adapter) => {
                connection(
                    &app,
                    &shared,
                    &mut processor,
                    &adapter,
                    if external { 5 } else { 3 },
                    if external { 15 } else { 10 },
                    process_started,
                )
                .await
            }
            Err(reason) => Err(reason),
        };
        processor.disconnect();
        if shared.quitting.load(Ordering::SeqCst) {
            break;
        }
        if shared.suspended.load(Ordering::SeqCst) {
            continue;
        }
        if !shared.status.lock().expect("status lock").auto_reconnect {
            continue;
        }
        if matches!(result, Err(CLEANUP_INCOMPLETE)) {
            update(&app, &shared, "disconnected", CLEANUP_INCOMPLETE);
            while !shared.quitting.load(Ordering::SeqCst) {
                shared.wake.notified().await;
            }
            break;
        }
        if matches!(result, Ok(true)) {
            failures = 0;
            disconnected_since = Instant::now();
            shared
                .status
                .lock()
                .expect("status lock")
                .last_connection_error = None;
        }
        let adapter_blocked = matches!(
            result,
            Err("Bluetoothを利用できません"
                | "Bluetoothアダプターがありません"
                | "スキャンできません")
        );
        #[cfg(target_os = "macos")]
        let link_timed_out = matches!(result, Err("BLE接続がタイムアウトしました"));
        #[cfg(not(target_os = "macos"))]
        let link_timed_out = false;
        if let Err(reason) = result {
            shared
                .status
                .lock()
                .expect("status lock")
                .last_connection_error = Some(reason);
            update(
                &app,
                &shared,
                if adapter_blocked {
                    "disconnected"
                } else {
                    "reconnecting"
                },
                reason,
            );
        } else {
            update(&app, &shared, "reconnecting", "省電力で接続を待っています");
        }
        failures = failures.saturating_add(1);
        let delay = power::retry_delay_after_attempt(
            failures,
            disconnected_since.elapsed().as_secs(),
            external,
            link_timed_out,
        )
        .max(if adapter_blocked { 60 } else { 0 });
        let cleanup_finished = Instant::now();
        let mut until = cleanup_finished + Duration::from_secs(delay);
        let mut wait_external = external;
        shared.waiting.store(true, Ordering::SeqCst);
        loop {
            let remaining = until.saturating_duration_since(Instant::now());
            if remaining.is_zero() || shared.quitting.load(Ordering::SeqCst) {
                break;
            }
            tokio::select! {
                _ = tokio::time::sleep(remaining.min(Duration::from_secs(60))) => {
                    let latest = power::external_power();
                    if latest != wait_external {
                        wait_external = latest;
                        let new_delay = power::retry_delay_after_attempt(
                            failures, disconnected_since.elapsed().as_secs(), latest, link_timed_out,
                        )
                            .max(if adapter_blocked { 60 } else { 0 });
                        until = cleanup_finished + Duration::from_secs(new_delay);
                    }
                },
                _ = shared.wake.notified() => {
                    if shared.urgent_attempt.swap(false, Ordering::SeqCst)
                        || shared.quitting.load(Ordering::SeqCst)
                        || shared.suspended.load(Ordering::SeqCst)
                        || !shared.status.lock().expect("status lock").auto_reconnect { break; }
                    let latest = power::external_power();
                    if latest != wait_external {
                        wait_external = latest;
                        let new_delay = power::retry_delay_after_attempt(
                            failures, disconnected_since.elapsed().as_secs(), latest, link_timed_out,
                        )
                            .max(if adapter_blocked { 60 } else { 0 });
                        until = cleanup_finished + Duration::from_secs(new_delay);
                    }
                },
            }
        }
        shared.waiting.store(false, Ordering::SeqCst);
    }
    app.exit(0);
}

#[tauri::command]
async fn receiver_update(
    app: tauri::AppHandle,
    install_version: Option<String>,
) -> Result<Option<String>, String> {
    #[cfg(target_os = "macos")]
    {
        use tauri_plugin_updater::UpdaterExt;
        let key = option_env!("POCKETKEYS_UPDATE_PUBLIC_KEY")
            .filter(|key| !key.is_empty())
            .ok_or("このビルドには更新用の公開鍵が設定されていません")?;
        let endpoint =
            "https://github.com/GooBitGitKome/pocket-keys/releases/latest/download/latest.json"
                .parse()
                .map_err(|_| "更新先の設定が正しくありません")?;
        let updater = app
            .updater_builder()
            .pubkey(key)
            .endpoints(vec![endpoint])
            .and_then(|builder| builder.build())
            .map_err(|error| error.to_string())?;
        let update = updater.check().await.map_err(|error| error.to_string())?;
        let Some(update) = update else {
            return Ok(None);
        };
        if let Some(version) = install_version {
            if version != update.version {
                return Err("更新対象のバージョンが変わりました。もう一度確認してください".into());
            }
            update
                .download_and_install(|_, _| {}, || {})
                .await
                .map_err(|error| error.to_string())?;
            app.restart();
        }
        Ok(Some(update.version))
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (app, install_version);
        Err("アプリ内更新はMac版で利用できます".into())
    }
}

fn main() {
    let builder = tauri::Builder::default();
    #[cfg(target_os = "macos")]
    let builder = match option_env!("POCKETKEYS_UPDATE_PUBLIC_KEY").filter(|key| !key.is_empty()) {
        Some(key) => builder.plugin(tauri_plugin_updater::Builder::new().pubkey(key).build()),
        None => builder,
    };
    builder
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            show_menu(app)
        }))
        .plugin(tauri_plugin_autostart::init(
            MacosLauncher::LaunchAgent,
            Some(vec!["--autostart".into()]),
        ))
        .manage(Arc::new(Shared {
            status: Mutex::new(Snapshot {
                revision: 0,
                state: "reconnecting",
                detail: "接続を準備しています",
                last_connection_error: None,
                auto_reconnect: true,
                input_ready: false,
                autostart: false,
                registration: "unavailable",
                pairing: None,
                connection_timings: Vec::new(),
                input_timings: Vec::new(),
            }),
            wake: Notify::new(),
            urgent_attempt: AtomicBool::new(false),
            waiting: AtomicBool::new(false),
            quitting: AtomicBool::new(false),
            suspended: AtomicBool::new(false),
            hide_after_connect: AtomicBool::new(false),
            credentials: Mutex::new(None),
            pairing: Mutex::new(None),
            unpair_requested: AtomicBool::new(false),
            last_authenticated: Mutex::new(None),
        }))
        .invoke_handler(tauri::generate_handler![
            get_status,
            get_mac_permissions,
            request_mac_accessibility_permission,
            open_mac_permission_settings,
            set_autostart,
            start_pairing,
            rescan_pairing_candidates,
            choose_pairing_candidate,
            cancel_pairing,
            remove_registration,
            reconnect_now,
            cancel_auto_hide,
            set_auto_reconnect,
            hide_menu,
            request_quit,
            receiver_update
        ])
        .setup(|app| {
            let state = app.state::<Arc<Shared>>();
            {
                let mut status = state.status.lock().expect("status lock");
                status.autostart = app.autolaunch().is_enabled().unwrap_or(false);
                status.auto_reconnect = load_auto_reconnect(app.handle());
                match credentials::load() {
                    Ok(credentials) => {
                        *state.credentials.lock().expect("credentials lock") = Some(credentials)
                    }
                    Err(reason) => status.last_connection_error = Some(reason),
                }
                if !status.auto_reconnect {
                    status.state = "disconnected";
                    status.detail = "自動再接続を停止しました";
                }
            }
            let handle = app.handle().clone();
            let shared = app.state::<Arc<Shared>>().inner().clone();
            #[cfg(target_os = "macos")]
            {
                let _ = POWER_WAKE.set(Arc::downgrade(&shared));
                let _ = unsafe { pk_install_power_notifications() };
                let _ = unsafe { pk_install_sleep_notifications() };
            }
            #[cfg(target_os = "windows")]
            {
                let _ = POWER_WAKE.set(Arc::downgrade(&shared));
                let _ = unsafe { pk_windows_power_install() };
            }
            tauri::async_runtime::spawn(receiver_loop(handle, shared));
            #[cfg(target_os = "macos")]
            let image = Image::new(include_bytes!("../icons/tray-macos.rgba"), 32, 32);
            #[cfg(not(target_os = "macos"))]
            let image = Image::new(include_bytes!("../icons/tray.rgba"), 32, 32);
            let handle = app.handle().clone();
            TrayIconBuilder::new()
                .icon(image)
                .icon_as_template(cfg!(target_os = "macos"))
                .on_tray_icon_event(move |_, _| show_menu(&handle))
                .build(app)?;
            if let Some(window) = app.get_webview_window("main") {
                #[cfg(target_os = "macos")]
                window.set_always_on_top(true)?;
                let hidden_window = window.clone();
                window.on_window_event(move |event| {
                    if let WindowEvent::CloseRequested { api, .. } = event {
                        api.prevent_close();
                        let _ = hidden_window.hide();
                    }
                });
            }
            if !std::env::args().any(|arg| arg == "--autostart") {
                show_menu(app.handle());
            }
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("PocketKeys receiver startup failed")
        .run(|app, event| {
            if matches!(event, tauri::RunEvent::Resumed) {
                let shared = app.state::<Arc<Shared>>();
                shared.urgent_attempt.store(true, Ordering::SeqCst);
                shared.wake.notify_one();
            }
            #[cfg(target_os = "macos")]
            if matches!(event, tauri::RunEvent::Exit) {
                unsafe { pk_remove_power_notifications() };
                unsafe { pk_remove_sleep_notifications() };
            }
            #[cfg(target_os = "windows")]
            if matches!(event, tauri::RunEvent::Exit) {
                unsafe { pk_windows_power_remove() };
            }
        });
}
