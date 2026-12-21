use std::{
    cell::RefCell,
    ffi::c_void,
    sync::Mutex,
    thread,
    time::{Duration, Instant},
};

#[cfg(target_os = "macos")]
use std::{ffi::CString, sync::mpsc};

use enigo::{
    Axis, Button, Coordinate,
    Direction::{Click, Press, Release},
    Enigo, Key, Keyboard, Mouse, Settings,
};
use pocket_keys_receiver_core::{message::Message, processor::InputSink};
use tauri::Manager;

#[cfg(target_os = "windows")]
#[path = "windows_clipboard.rs"]
mod windows_clipboard;

pub struct DesktopInput {
    app: tauri::AppHandle,
    last_timing: Mutex<Option<InputTiming>>,
    drag_held: bool,
}
#[derive(Clone, Copy)]
pub struct InputTiming {
    pub dispatch_ms: u64,
    pub input_ms: u64,
}
impl DesktopInput {
    pub fn new(app: tauri::AppHandle) -> Self {
        Self {
            app,
            last_timing: Mutex::new(None),
            drag_held: false,
        }
    }
    pub fn take_last_timing(&self) -> Option<InputTiming> {
        self.last_timing.lock().ok()?.take()
    }
}

pub fn input_ready() -> bool {
    #[cfg(target_os = "macos")]
    {
        unsafe { AXIsProcessTrusted() }
    }
    #[cfg(target_os = "windows")]
    {
        true
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        false
    }
}

pub fn clipboard_read_failure_detail() -> &'static str {
    #[cfg(target_os = "windows")]
    {
        windows_clipboard::read_failure_detail()
    }
    #[cfg(not(target_os = "windows"))]
    {
        "クリップボードの内容を退避できません。形式を確認してください"
    }
}

fn primary() -> Key {
    if cfg!(target_os = "macos") {
        Key::Meta
    } else {
        Key::Control
    }
}

fn key(name: &str) -> Option<Key> {
    Some(match name {
        "command" => Key::Meta,
        "ctrl" => Key::Control,
        "option" | "alt" => Key::Alt,
        "shift" => Key::Shift,
        "primary" => primary(),
        "tab" => Key::Tab,
        "delete" => Key::Delete,
        "backspace" => Key::Backspace,
        "enter" => Key::Return,
        "space" => Key::Space,
        "escape" => Key::Escape,
        "left" => Key::LeftArrow,
        "right" => Key::RightArrow,
        "up" => Key::UpArrow,
        "down" => Key::DownArrow,
        "home" => Key::Home,
        "end" => Key::End,
        "pageUp" => Key::PageUp,
        "pageDown" => Key::PageDown,
        "f1" => Key::F1,
        "f2" => Key::F2,
        "f3" => Key::F3,
        "f4" => Key::F4,
        "f5" => Key::F5,
        "f6" => Key::F6,
        "f7" => Key::F7,
        "f8" => Key::F8,
        "f9" => Key::F9,
        "f10" => Key::F10,
        "f11" => Key::F11,
        "f12" => Key::F12,
        s if s.len() == 1 => Key::Unicode(s.chars().next()?),
        _ => return None,
    })
}

fn chord(enigo: &mut Enigo, modifiers: &[&str], name: &str) -> Result<(), &'static str> {
    let mut pressed = Vec::new();
    let mut failed = false;
    for modifier in modifiers {
        let Some(k) = key(modifier) else {
            failed = true;
            break;
        };
        if pressed.contains(&k) {
            continue;
        }
        if enigo.key(k, Press).is_err() {
            failed = true;
            break;
        }
        pressed.push(k);
    }
    if !failed {
        if let Some(k) = key(name) {
            if enigo.key(k, Click).is_err() {
                failed = true;
            }
        } else {
            failed = true;
        }
    }
    for k in pressed.into_iter().rev() {
        if enigo.key(k, Release).is_err() {
            failed = true;
        }
    }
    if failed { Err("INPUT_FAILED") } else { Ok(()) }
}

fn command(enigo: &mut Enigo, name: &str) -> Result<(), &'static str> {
    let p = if cfg!(target_os = "macos") {
        "command"
    } else {
        "ctrl"
    };
    match name {
        "copy" => chord(enigo, &[p], "c"),
        "paste" => chord(enigo, &[p], "v"),
        "undo" => chord(enigo, &[p], "z"),
        "selectAll" => chord(enigo, &[p], "a"),
        "cut" => chord(enigo, &[p], "x"),
        "save" => chord(enigo, &[p], "s"),
        "find" => chord(enigo, &[p], "f"),
        "bold" => chord(enigo, &[p], "b"),
        "italic" => chord(enigo, &[p], "i"),
        "underline" => chord(enigo, &[p], "u"),
        "link" => chord(enigo, &[p], "k"),
        "print" => chord(enigo, &[p], "p"),
        "cellFormat" => chord(enigo, &[p], "1"),
        "saveAs" => chord(enigo, &[p, "shift"], "s"),
        "findReplace" if cfg!(target_os = "macos") => chord(enigo, &[p, "shift"], "h"),
        "findReplace" => chord(enigo, &[p], "h"),
        "redo" if cfg!(target_os = "macos") => chord(enigo, &[p, "shift"], "z"),
        "redo" => chord(enigo, &[p], "y"),
        "cursorLeft" => chord(enigo, &[], "left"),
        "cursorRight" => chord(enigo, &[], "right"),
        "cursorUp" => chord(enigo, &[], "up"),
        "cursorDown" => chord(enigo, &[], "down"),
        other => chord(enigo, &[], other),
    }
}

#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn pk_clipboard_snapshot() -> *mut c_void;
    fn pk_clipboard_write(
        snapshot: *mut c_void,
        utf8: *const std::ffi::c_char,
        stamp: *mut i64,
    ) -> i32;
    fn pk_clipboard_restore(snapshot: *mut c_void, stamp: i64) -> i32;
    fn pk_clipboard_release(snapshot: *mut c_void);
    fn AXIsProcessTrusted() -> bool;
    fn pk_foreground_is_other_app() -> i32;
    fn pk_is_main_thread() -> i32;
}

#[cfg(target_os = "windows")]
#[link(name = "user32")]
unsafe extern "system" {
    fn GetForegroundWindow() -> *mut c_void;
    fn GetWindowThreadProcessId(window: *mut c_void, process_id: *mut u32) -> u32;
}

fn foreground_safe() -> bool {
    #[cfg(target_os = "macos")]
    {
        unsafe { pk_foreground_is_other_app() == 1 }
    }
    #[cfg(target_os = "windows")]
    {
        let window = unsafe { GetForegroundWindow() };
        if window.is_null() {
            return false;
        }
        let mut process_id = 0;
        unsafe {
            GetWindowThreadProcessId(window, &mut process_id) != 0
                && process_id != std::process::id()
        }
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        false
    }
}

#[cfg(target_os = "macos")]
struct Snapshot(*mut c_void);
#[cfg(target_os = "macos")]
impl Drop for Snapshot {
    fn drop(&mut self) {
        unsafe { pk_clipboard_release(self.0) };
    }
}

#[cfg(target_os = "macos")]
fn paste_text(enigo: &mut Enigo, text: &str) -> Result<(), &'static str> {
    let text = CString::new(text).map_err(|_| "INVALID_PAYLOAD")?;
    let snapshot = Snapshot(unsafe { pk_clipboard_snapshot() });
    if snapshot.0.is_null() {
        return Err("CLIPBOARD_READ_FAILED");
    }
    let mut stamp = 0i64;
    if unsafe { pk_clipboard_write(snapshot.0, text.as_ptr(), &mut stamp) } != 0 {
        return Err("CLIPBOARD_WRITE_FAILED");
    }
    let paste = chord(enigo, &["command"], "v").map_err(|_| "PASTE_FAILED");
    thread::sleep(Duration::from_millis(150));
    // Restore failure does not turn an issued paste into a retry.
    let _ = unsafe { pk_clipboard_restore(snapshot.0, stamp) };
    paste
}

#[cfg(target_os = "windows")]
fn paste_text(enigo: &mut Enigo, text: &str) -> Result<(), &'static str> {
    let snapshot = windows_clipboard::Snapshot::capture()?;
    let stamp = snapshot.replace(text)?;
    let result = chord(enigo, &["ctrl"], "v").map_err(|_| "PASTE_FAILED");
    thread::sleep(Duration::from_millis(150));
    let _ = snapshot.restore(stamp);
    result
}

#[cfg(not(any(target_os = "macos", target_os = "windows")))]
fn paste_text(_: &mut Enigo, _: &str) -> Result<(), &'static str> {
    Err("CLIPBOARD_READ_FAILED")
}

thread_local! {
    /// One input connection per thread (on macOS, the AppKit main thread). enigo's macOS `Drop`
    /// sleeps about 20 ms for every event posted since creation, so a per-event instance blocked
    /// the main thread for each movement, click and shortcut and throttled input below the
    /// iPhone's send rate. A long-lived instance also keeps double-click timing consistent.
    static ENIGO: RefCell<Option<Enigo>> = const { RefCell::new(None) };
}

/// Runs `action` with this thread's input connection, creating it on first use. A failed creation
/// (e.g. missing permission) is not cached, so input works once the permission is granted.
fn with_enigo(
    action: impl FnOnce(&mut Enigo) -> Result<(), &'static str>,
) -> Result<(), &'static str> {
    ENIGO.with(|cell| {
        let mut slot = cell.borrow_mut();
        if slot.is_none() {
            *slot = Some(Enigo::new(&Settings::default()).map_err(|_| "INPUT_FAILED")?);
        }
        action(slot.as_mut().expect("created above"))
    })
}

fn execute_direct(app: &tauri::AppHandle, message: &Message) -> Result<(), &'static str> {
    // HIToolbox's layout lookup, used by enigo on macOS, requires the AppKit main queue.
    #[cfg(target_os = "macos")]
    if unsafe { pk_is_main_thread() } != 1 {
        return Err("INPUT_FAILED");
    }
    // A visible receiver window must never become the paste target.
    if app
        .get_webview_window("main")
        .is_some_and(|w| w.is_focused().unwrap_or(true))
    {
        return Err("INPUT_FAILED");
    }
    if !foreground_safe() {
        return Err("INPUT_FAILED");
    }
    #[cfg(target_os = "macos")]
    if !unsafe { AXIsProcessTrusted() } {
        return Err("INPUT_FAILED");
    }
    with_enigo(|enigo| match message.kind.as_str() {
        "text" => paste_text(
            enigo,
            message.payload["text"].as_str().ok_or("INVALID_PAYLOAD")?,
        ),
        "command" => command(
            enigo,
            message.payload["command"]
                .as_str()
                .ok_or("INVALID_PAYLOAD")?,
        ),
        "keyCombination" => {
            let mods: Vec<&str> = message.payload["modifiers"]
                .as_array()
                .ok_or("INVALID_PAYLOAD")?
                .iter()
                .map(|v| v.as_str().unwrap_or(""))
                .collect();
            chord(
                enigo,
                &mods,
                message.payload["key"].as_str().ok_or("INVALID_PAYLOAD")?,
            )
        }
        "pointer" => match message.payload["action"]
            .as_str()
            .ok_or("INVALID_PAYLOAD")?
        {
            "move" => enigo
                .move_mouse(
                    message.payload["x"].as_i64().ok_or("INVALID_PAYLOAD")? as i32,
                    message.payload["y"].as_i64().ok_or("INVALID_PAYLOAD")? as i32,
                    Coordinate::Rel,
                )
                .map_err(|_| "INPUT_FAILED"),
            "scroll" => {
                let x = message.payload["x"].as_i64().ok_or("INVALID_PAYLOAD")? as i32;
                let y = message.payload["y"].as_i64().ok_or("INVALID_PAYLOAD")? as i32;
                // enigo waits about 20 ms per event, so do not post empty axes.
                if x != 0 {
                    enigo
                        .scroll(x, Axis::Horizontal)
                        .map_err(|_| "INPUT_FAILED")?;
                }
                if y != 0 {
                    enigo
                        .scroll(-y, Axis::Vertical)
                        .map_err(|_| "INPUT_FAILED")?;
                }
                Ok(())
            }
            "dragStart" => enigo.button(Button::Left, Press).map_err(|_| "INPUT_FAILED"),
            "dragEnd" => enigo.button(Button::Left, Release).map_err(|_| "INPUT_FAILED"),
            "click" => {
                let button = match message.payload["button"]
                    .as_str()
                    .ok_or("INVALID_PAYLOAD")?
                {
                    "doubleLeft" => {
                        enigo.button(Button::Left, Click).map_err(|_| "INPUT_FAILED")?;
                        return enigo.button(Button::Left, Click).map_err(|_| "INPUT_FAILED");
                    }
                    "left" => Button::Left,
                    "right" => Button::Right,
                    "middle" => Button::Middle,
                    _ => return Err("INVALID_PAYLOAD"),
                };
                enigo.button(button, Click).map_err(|_| "INPUT_FAILED")
            }
            _ => Err("INVALID_PAYLOAD"),
        },
        _ => Err("CAPABILITY_UNSUPPORTED"),
    })
}

impl InputSink for DesktopInput {
    fn disconnect(&mut self) {
        if self.drag_held {
            let release = Message {
                id: String::new(),
                kind: "pointer".into(),
                payload: [("action".into(), "dragEnd".into())].into_iter().collect(),
            };
            let _ = self.execute(&release);
        }
    }

    fn execute(&mut self, message: &Message) -> Result<(), &'static str> {
        let drag_action = if message.kind == "pointer" { message.payload["action"].as_str() } else { None };
        if drag_action == Some("dragStart") {
            if self.drag_held { return Ok(()); }
            self.drag_held = true;
        }
        if drag_action == Some("dragEnd") && !self.drag_held { return Ok(()); }
        let result = self.dispatch(message);
        if result.is_ok() && drag_action == Some("dragEnd") { self.drag_held = false; }
        result
    }
}

impl DesktopInput {
    fn dispatch(&self, message: &Message) -> Result<(), &'static str> {
        #[cfg(target_os = "macos")]
        {
            let started = Instant::now();
            let app = self.app.clone();
            let message = message.clone();
            let (sender, receiver) = mpsc::sync_channel(1);
            self.app
                .run_on_main_thread(move || {
                    let dispatch_ms = started.elapsed().as_millis() as u64;
                    let input_started = Instant::now();
                    let result = execute_direct(&app, &message);
                    let _ = sender.send((
                        result,
                        InputTiming {
                            dispatch_ms,
                            input_ms: input_started.elapsed().as_millis() as u64,
                        },
                    ));
                })
                .map_err(|_| "INPUT_FAILED")?;
            let (result, timing) = receiver.recv().map_err(|_| "INPUT_FAILED")?;
            if let Ok(mut last) = self.last_timing.lock() {
                *last = Some(timing);
            }
            return result;
        }
        #[cfg(not(target_os = "macos"))]
        {
            let started = Instant::now();
            let result = execute_direct(&self.app, message);
            if let Ok(mut last) = self.last_timing.lock() {
                *last = Some(InputTiming {
                    dispatch_ms: 0,
                    input_ms: started.elapsed().as_millis() as u64,
                });
            }
            result
        }
    }
}
