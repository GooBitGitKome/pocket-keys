#![cfg_attr(
    all(target_os = "windows", not(debug_assertions)),
    windows_subsystem = "windows"
)]

use crate::commands::show_menu;
use crate::discovery::{CLEANUP_INCOMPLETE, get_adapter};
use crate::input::DesktopInput;
use crate::pairing_flow::pairing_step;
#[cfg(any(target_os = "macos", target_os = "windows"))]
use crate::power::POWER_WAKE;
#[cfg(target_os = "macos")]
use crate::power::{
    pk_install_power_notifications, pk_install_sleep_notifications, pk_remove_power_notifications,
    pk_remove_sleep_notifications,
};
#[cfg(target_os = "windows")]
use crate::power::{pk_windows_power_install, pk_windows_power_remove};
use crate::session::{REGISTRATION_REQUIRED, connection};
use crate::settings::load_auto_reconnect;
#[cfg(target_os = "macos")]
use crate::state::record_connection_timing;
use crate::state::{CREDENTIALS_UNAVAILABLE, Shared, Snapshot, update};
use btleplug::platform::Adapter;
use pocket_keys_receiver_core::processor::Processor;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::image::Image;
use tauri::tray::TrayIconBuilder;
use tauri::{Manager as TauriManager, WindowEvent};
use tauri_plugin_autostart::{MacosLauncher, ManagerExt as _};
use tokio::sync::Notify;

mod commands;
mod credentials;
mod discovery;
mod input;
mod pairing_flow;
mod permissions;
mod power;
mod secure_link;
mod session;
mod settings;
mod state;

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
            commands::get_status,
            permissions::get_mac_permissions,
            permissions::request_mac_accessibility_permission,
            permissions::open_mac_permission_settings,
            commands::set_autostart,
            commands::start_pairing,
            commands::rescan_pairing_candidates,
            commands::choose_pairing_candidate,
            commands::cancel_pairing,
            commands::remove_registration,
            commands::reconnect_now,
            commands::cancel_auto_hide,
            commands::set_auto_reconnect,
            commands::hide_menu,
            commands::request_quit,
            commands::receiver_update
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
