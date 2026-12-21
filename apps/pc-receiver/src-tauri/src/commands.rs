use crate::credentials;
use crate::session::REGISTRATION_REQUIRED;
use crate::settings::save_auto_reconnect;
use crate::state::{
    CREDENTIALS_UNAVAILABLE, PairingPhase, PairingRequest, Shared, Snapshot, publish, update, views,
};
use pocket_keys_receiver_core::pairing::{Pin, PinWindow, Registration};
use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Instant;
use tauri::{Emitter, Manager as TauriManager};
use tauri_plugin_autostart::ManagerExt as _;

#[tauri::command]
pub(crate) fn get_status(shared: tauri::State<'_, Arc<Shared>>) -> Snapshot {
    let (registration, pairing) = views(&shared);
    let mut status = shared.status.lock().expect("status lock");
    status.registration = registration;
    status.pairing = pairing;
    status.clone()
}

#[tauri::command]
pub(crate) fn start_pairing(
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
pub(crate) fn rescan_pairing_candidates(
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
pub(crate) fn choose_pairing_candidate(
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
pub(crate) fn cancel_pairing(
    app: tauri::AppHandle,
    shared: tauri::State<'_, Arc<Shared>>,
) -> Snapshot {
    shared.pairing.lock().expect("pairing lock").take();
    shared.wake.notify_one();
    publish(&app, &shared)
}

/// Removes the registration locally; an active session sends `unpair` and closes.
#[tauri::command]
pub(crate) fn remove_registration(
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

#[tauri::command]
pub(crate) fn set_autostart(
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
pub(crate) fn reconnect_now(shared: tauri::State<'_, Arc<Shared>>) -> Snapshot {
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
pub(crate) fn cancel_auto_hide(shared: tauri::State<'_, Arc<Shared>>) {
    shared.hide_after_connect.store(false, Ordering::SeqCst);
}

#[tauri::command]
pub(crate) fn set_auto_reconnect(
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

#[tauri::command]
pub(crate) fn hide_menu(app: tauri::AppHandle) {
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.hide();
    }
}

#[tauri::command]
pub(crate) fn request_quit(shared: tauri::State<'_, Arc<Shared>>) {
    shared.quitting.store(true, Ordering::SeqCst);
    shared.wake.notify_one();
}

pub(crate) fn show_menu(app: &tauri::AppHandle) {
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

#[tauri::command]
pub(crate) async fn receiver_update(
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
