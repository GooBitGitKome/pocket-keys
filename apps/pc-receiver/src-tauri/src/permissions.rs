use crate::input;
#[cfg(target_os = "macos")]
use crate::power::{pk_bluetooth_authorization, pk_request_accessibility_permission};
use serde::Serialize;
use tauri::Manager as TauriManager;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct MacPermissions {
    accessibility: bool,
    bluetooth: &'static str,
}

#[tauri::command]
pub(crate) fn get_mac_permissions() -> Option<MacPermissions> {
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
pub(crate) fn request_mac_accessibility_permission() -> Option<MacPermissions> {
    #[cfg(target_os = "macos")]
    unsafe {
        pk_request_accessibility_permission();
    }
    get_mac_permissions()
}

#[tauri::command]
pub(crate) fn open_mac_permission_settings(
    app: tauri::AppHandle,
    kind: &str,
) -> Result<(), &'static str> {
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
