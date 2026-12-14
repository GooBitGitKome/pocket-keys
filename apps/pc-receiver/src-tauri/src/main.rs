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
use btleplug::{api::CentralEvent, platform::Peripheral};
use btleplug::{
    api::{Central, Manager as _, Peripheral as _, ScanFilter, WriteType},
    platform::{Adapter, Manager},
};
use futures::{FutureExt, StreamExt};
use pocket_keys_receiver_core::{
    RX_UUID, SERVICE_UUID, STATUS_UUID, TX_UUID, processor::Processor,
};
use serde::Serialize;
use tauri::{Emitter, Manager as TauriManager, WindowEvent, image::Image, tray::TrayIconBuilder};
use tauri_plugin_autostart::{MacosLauncher, ManagerExt as _};
use tokio::sync::Notify;
use uuid::Uuid;

mod input;
mod power;
use input::DesktopInput;

/// Shown while no peer has completed device pairing; connection and input stay disabled.
const PAIRING_REQUIRED: &str = "ペアリング機能が完成するまで接続と入力を無効にしています";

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
    peer_pinned: bool,
    can_pin_peer: bool,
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

struct Shared {
    status: Mutex<Snapshot>,
    wake: Notify,
    urgent_attempt: AtomicBool,
    waiting: AtomicBool,
    quitting: AtomicBool,
    suspended: AtomicBool,
    hide_after_connect: AtomicBool,
    /// Set only by a completed device-pairing authentication; gates every BLE connection.
    peer_authenticated: AtomicBool,
    pinned_peer: Mutex<Option<String>>,
    connected_peer: Mutex<Option<String>>,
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
    let mut status = shared.status.lock().expect("status lock");
    status.revision += 1;
    status.state = state;
    status.detail = detail;
    status.input_ready = input::input_ready();
    let snapshot = status.clone();
    drop(status);
    let _ = app.emit("receiver-status", snapshot);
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
    shared.status.lock().expect("status lock").clone()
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
fn set_peer_pin(
    enabled: bool,
    app: tauri::AppHandle,
    shared: tauri::State<'_, Arc<Shared>>,
) -> Result<Snapshot, &'static str> {
    let peer = if enabled {
        shared
            .connected_peer
            .lock()
            .expect("peer lock")
            .clone()
            .ok_or("接続中の端末がありません")?
    } else {
        String::new()
    };
    save_peer(&app, &peer)?;
    *shared.pinned_peer.lock().expect("peer lock") = if enabled { Some(peer) } else { None };
    let mut status = shared.status.lock().expect("status lock");
    status.peer_pinned = enabled;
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

fn peer_path(app: &tauri::AppHandle) -> Result<std::path::PathBuf, &'static str> {
    app.path()
        .app_config_dir()
        .map(|dir| dir.join("receiver-peer"))
        .map_err(|_| "端末固定を保存できません")
}

fn load_peer(app: &tauri::AppHandle) -> Option<String> {
    let value = fs::read_to_string(peer_path(app).ok()?).ok()?;
    if value.is_empty() || value.len() > 128 || !value.is_ascii() {
        None
    } else {
        Some(value)
    }
}

fn save_peer(app: &tauri::AppHandle, peer: &str) -> Result<(), &'static str> {
    let path = peer_path(app)?;
    fs::create_dir_all(path.parent().ok_or("端末固定を保存できません")?)
        .map_err(|_| "端末固定を保存できません")?;
    let temporary = path.with_extension("tmp");
    fs::write(&temporary, peer.as_bytes()).map_err(|_| "端末固定を保存できません")?;
    fs::rename(&temporary, &path).map_err(|_| "端末固定を保存できません")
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

#[cfg(target_os = "macos")]
async fn scan_candidate(
    app: &tauri::AppHandle,
    shared: &Shared,
    adapter: &Adapter,
    service: Uuid,
    scan_seconds: u64,
    attempt_started: Instant,
) -> Result<Option<Peripheral>, &'static str> {
    // Keep CoreBluetooth's peripheral handles across scans. clear_peripherals()
    // cancels their connections asynchronously, so calling it immediately
    // before every scan can race the next connect request. Only events observed
    // by this scan may contribute a candidate below.
    let mut events = adapter.events().await.map_err(|_| "スキャンできません")?;
    let pinned = shared.pinned_peer.lock().expect("peer lock").clone();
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
                        if !services.contains(&service)
                            || pinned.as_ref().is_some_and(|value| id.to_string() != *value) {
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
                        if matches.len() > 1 {
                            break Ok(());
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
                && pinned
                    .as_ref()
                    .is_none_or(|value| device.id().to_string() == *value)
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
    if matches.len() > 1 {
        record_connection_timing(app, shared, "scan_ambiguous", attempt_started.elapsed());
        return Err("候補が複数あります。接続先の確認が必要です");
    }
    let Some(id) = matches.into_iter().next() else {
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
    };
    record_connection_timing(app, shared, "scan_selected", attempt_started.elapsed());
    adapter
        .peripheral(&id)
        .await
        .map(Some)
        .map_err(|_| "iPhoneを検出できません")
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
    let status_id = Uuid::parse_str(STATUS_UUID).map_err(|_| "設定エラー")?;
    #[cfg(target_os = "macos")]
    let attempt_started = Instant::now();
    update(app, shared, "reconnecting", "iPhoneを探しています");
    #[cfg(target_os = "macos")]
    let device =
        match scan_candidate(app, shared, adapter, service, scan_seconds, attempt_started).await? {
            Some(device) => device,
            None => return Ok(false),
        };
    #[cfg(not(target_os = "macos"))]
    let device = {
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
        let mut matches = Vec::new();
        for device in devices {
            if device
                .properties()
                .await
                .ok()
                .flatten()
                .is_some_and(|p| p.services.contains(&service))
            {
                matches.push(device);
            }
        }
        if let Some(pinned) = shared.pinned_peer.lock().expect("peer lock").clone() {
            matches.retain(|device| device.id().to_string() == pinned);
        }
        if matches.len() > 1 {
            return Err("候補が複数あります。接続先の確認が必要です");
        }
        matches.pop().ok_or("iPhoneを検出できません")?
    };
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
                    match tokio::time::timeout(Duration::from_secs(1), device.is_connected()).await
                    {
                        Ok(Ok(true)) => "link_up_after_timeout",
                        Ok(Ok(false)) => "link_down_after_timeout",
                        _ => "link_state_unknown",
                    };
                record_connection_timing(app, shared, phase, attempt_started.elapsed());
            }
        }
        cleanup_link(&device).await?;
        return Err(reason);
    }
    #[cfg(target_os = "macos")]
    record_connection_timing(app, shared, "connect_ready", attempt_started.elapsed());
    let discovery_result = match tokio::time::timeout_at(deadline, device.discover_services()).await
    {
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
        return Err(reason);
    }
    #[cfg(target_os = "macos")]
    record_connection_timing(app, shared, "services_ready", attempt_started.elapsed());
    if shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
    {
        cleanup_link(&device).await?;
        return Ok(false);
    }
    let result = connected_session(
        app,
        shared,
        processor,
        &device,
        tx,
        rx,
        status_id,
        process_started,
    )
    .await;
    *shared.connected_peer.lock().expect("peer lock") = None;
    shared.status.lock().expect("status lock").can_pin_peer = false;
    let cleanup = cleanup_link(&device).await;
    processor.disconnect();
    cleanup?;
    result.map(|_| true)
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

async fn connected_session(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    device: &btleplug::platform::Peripheral,
    tx: Uuid,
    rx: Uuid,
    status_id: Uuid,
    process_started: Instant,
) -> Result<(), &'static str> {
    let chars = device.characteristics();
    let tx_char = chars
        .iter()
        .find(|c| c.uuid == tx)
        .cloned()
        .ok_or("TXがありません")?;
    let rx_char = chars
        .iter()
        .find(|c| c.uuid == rx)
        .cloned()
        .ok_or("RXがありません")?;
    let status_char = chars
        .iter()
        .find(|c| c.uuid == status_id)
        .cloned()
        .ok_or("Statusがありません")?;
    let notifications = device
        .notifications()
        .await
        .map_err(|_| "通知を受信できません")?;
    device
        .subscribe(&tx_char)
        .await
        .map_err(|_| "通知を購読できません")?;
    let result = active_session(
        app,
        shared,
        processor,
        device,
        &tx_char,
        &rx_char,
        &status_char,
        tx,
        notifications,
        process_started,
    )
    .await;
    let _ = tokio::time::timeout(Duration::from_secs(5), device.unsubscribe(&tx_char)).await;
    result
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

async fn active_session(
    app: &tauri::AppHandle,
    shared: &Shared,
    processor: &mut Processor<DesktopInput>,
    device: &btleplug::platform::Peripheral,
    _tx_char: &btleplug::api::Characteristic,
    rx_char: &btleplug::api::Characteristic,
    status_char: &btleplug::api::Characteristic,
    tx: Uuid,
    mut notifications: impl futures::Stream<Item = btleplug::api::ValueNotification> + Unpin,
    process_started: Instant,
) -> Result<(), &'static str> {
    if !shared.peer_authenticated.load(Ordering::SeqCst) {
        return Err(PAIRING_REQUIRED);
    }
    let _activity = InputActivity::begin();
    let hello = serde_json::json!({"type":"hello","version":2,"protocol_version":2,
        "specification_version":"2.7","application_version":env!("CARGO_PKG_VERSION"),"platform":if cfg!(target_os="macos") {"macOS"} else {"Windows"},
        "capabilities":["sender_info","office_shortcuts","trackpad","trackpad_unacked_v1","trackpad_drag_v1","trackpad_double_click_v1"]});
    let bytes = serde_json::to_vec(&hello).map_err(|_| "設定エラー")?;
    device
        .write(&rx_char, &bytes, WriteType::WithResponse)
        .await
        .map_err(|_| "helloを送れません")?;
    if shared.quitting.load(Ordering::SeqCst)
        || shared.suspended.load(Ordering::SeqCst)
        || !shared.status.lock().expect("status lock").auto_reconnect
    {
        return Ok(());
    }
    *shared.connected_peer.lock().expect("peer lock") = Some(device.id().to_string());
    {
        let mut status = shared.status.lock().expect("status lock");
        status.can_pin_peer = true;
    }
    update(app, shared, "connected", "iPhoneからの通信を待っています");
    let mut hide_at = (shared.hide_after_connect.load(Ordering::SeqCst) && input::input_ready())
        .then(|| tokio::time::Instant::now() + Duration::from_secs(2));
    let mut heartbeat = tokio::time::interval(Duration::from_secs(30));
    heartbeat.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        if shared.suspended.load(Ordering::SeqCst) {
            break;
        }
        tokio::select! {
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
            _ = shared.wake.notified() => {
                if shared.quitting.load(Ordering::SeqCst) || shared.suspended.load(Ordering::SeqCst) || !shared.status.lock().expect("status lock").auto_reconnect { break; }
            }
            item = notifications.next() => {
                let Some(first) = item else { break; };
                // Drain frames that are already waiting, merging movement, before
                // executing it. btleplug silently drops the oldest of 16 otherwise.
                let mut next = Some(first);
                let mut drained = 0;
                while let Some(item) = next.take() {
                    drained += 1;
                    if item.uuid == tx {
                        let processing_started = Instant::now();
                        if let Some(ack) = processor.receive_queued(&item.value, process_started.elapsed().as_millis() as u64) {
                            let processing_ms = processing_started.elapsed().as_millis() as u64;
                            let frame_assembly_ms = processor.take_last_frame_assembly_ms();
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
                            let result = serde_json::to_vec(&ack).map_err(|_| "ACKを作成できません")?;
                            let ack_started = Instant::now();
                            device.write(&status_char, &result, WriteType::WithResponse).await.map_err(|_| "ACKを送れません")?;
                            let timing = InputTimingSnapshot {
                                message_id: ack.get("id").and_then(|value| value.as_str()).map(str::to_owned),
                                frame_assembly_ms,
                                processing_ms,
                                dispatch_ms: input_timing.map(|value| value.dispatch_ms),
                                input_ms: input_timing.map(|value| value.input_ms),
                                status_ms,
                                ack_write_ms: ack_started.elapsed().as_millis() as u64,
                            };
                            let mut status = shared.status.lock().expect("status lock");
                            push_input_timing(&mut status.input_timings, timing);
                            // The next ordinary status update or menu open includes this sample.
                            // Avoid an extra UI event on every input.
                        }
                    }
                    if drained < 64 {
                        next = notifications.next().now_or_never().flatten();
                    }
                }
                processor.flush_pointer();
            }
        }
        if !device.is_connected().await.unwrap_or(false) {
            break;
        }
    }
    shared.hide_after_connect.store(false, Ordering::SeqCst);
    shared.status.lock().expect("status lock").can_pin_peer = false;
    Ok(())
}

async fn receiver_loop(app: tauri::AppHandle, shared: Arc<Shared>) {
    let mut processor = Processor::new(DesktopInput::new(app.clone()));
    let process_started = Instant::now();
    #[cfg(target_os = "macos")]
    let mut mac_adapter: Option<Adapter> = None;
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
        if !shared.status.lock().expect("status lock").auto_reconnect {
            update(&app, &shared, "disconnected", "自動再接続を停止しました");
            shared.wake.notified().await;
            continue;
        }
        if !shared.peer_authenticated.load(Ordering::SeqCst) {
            update(&app, &shared, "disconnected", PAIRING_REQUIRED);
            shared.wake.notified().await;
            continue;
        }
        let external = power::external_power();
        shared.urgent_attempt.store(false, Ordering::SeqCst);
        #[cfg(target_os = "macos")]
        record_connection_timing(&app, &shared, "adapter_start", Duration::ZERO);
        #[cfg(target_os = "macos")]
        let adapter_started = Instant::now();
        #[cfg(target_os = "macos")]
        let adapter = match mac_adapter.as_ref() {
            Some(adapter) => Ok(adapter.clone()),
            None => make_adapter().await.inspect(|adapter| {
                mac_adapter = Some(adapter.clone());
            }),
        };
        #[cfg(not(target_os = "macos"))]
        let adapter = make_adapter().await;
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
async fn receiver_update(app: tauri::AppHandle, install_version: Option<String>) -> Result<Option<String>, String> {
    #[cfg(target_os = "macos")]
    {
        use tauri_plugin_updater::UpdaterExt;
        let key = option_env!("POCKETKEYS_UPDATE_PUBLIC_KEY")
            .filter(|key| !key.is_empty())
            .ok_or("このビルドには更新用の公開鍵が設定されていません")?;
        let endpoint = "https://github.com/GooBitGitKome/pocket-keys/releases/latest/download/latest.json"
            .parse().map_err(|_| "更新先の設定が正しくありません")?;
        let updater = app.updater_builder().pubkey(key)
            .endpoints(vec![endpoint]).and_then(|builder| builder.build())
            .map_err(|error| error.to_string())?;
        let update = updater.check().await.map_err(|error| error.to_string())?;
        let Some(update) = update else { return Ok(None) };
        if let Some(version) = install_version {
            if version != update.version {
                return Err("更新対象のバージョンが変わりました。もう一度確認してください".into());
            }
            update.download_and_install(|_, _| {}, || {}).await.map_err(|error| error.to_string())?;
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
                peer_pinned: false,
                can_pin_peer: false,
                connection_timings: Vec::new(),
                input_timings: Vec::new(),
            }),
            wake: Notify::new(),
            urgent_attempt: AtomicBool::new(false),
            waiting: AtomicBool::new(false),
            quitting: AtomicBool::new(false),
            peer_authenticated: AtomicBool::new(false),
            suspended: AtomicBool::new(false),
            hide_after_connect: AtomicBool::new(false),
            pinned_peer: Mutex::new(None),
            connected_peer: Mutex::new(None),
        }))
        .invoke_handler(tauri::generate_handler![
            get_status,
            get_mac_permissions,
            request_mac_accessibility_permission,
            open_mac_permission_settings,
            set_autostart,
            set_peer_pin,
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
                let peer = load_peer(app.handle());
                status.peer_pinned = peer.is_some();
                *state.pinned_peer.lock().expect("peer lock") = peer;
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
