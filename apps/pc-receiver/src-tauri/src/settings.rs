use std::fs;
use tauri::Manager as TauriManager;

pub(crate) fn settings_path(app: &tauri::AppHandle) -> Result<std::path::PathBuf, &'static str> {
    app.path()
        .app_config_dir()
        .map(|dir| dir.join("receiver-state"))
        .map_err(|_| "設定を保存できません")
}

pub(crate) fn load_auto_reconnect(app: &tauri::AppHandle) -> bool {
    let Ok(path) = settings_path(app) else {
        return false;
    };
    match fs::read(path) {
        Ok(bytes) => bytes == b"1",
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => true,
        Err(_) => false,
    }
}

pub(crate) fn save_auto_reconnect(
    app: &tauri::AppHandle,
    enabled: bool,
) -> Result<(), &'static str> {
    let path = settings_path(app)?;
    fs::create_dir_all(path.parent().ok_or("設定を保存できません")?)
        .map_err(|_| "設定を保存できません")?;
    let temporary = path.with_extension("tmp");
    fs::write(&temporary, if enabled { b"1" } else { b"0" }).map_err(|_| "設定を保存できません")?;
    fs::rename(&temporary, &path).map_err(|_| "設定を保存できません")
}
