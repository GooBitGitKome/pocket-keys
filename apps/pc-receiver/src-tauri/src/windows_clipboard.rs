//! Windows clipboard adapter. Preserve copyable global-memory formats,
//! including registered formats added by other applications, before paste.
use std::{
    ffi::c_void,
    ptr,
    sync::atomic::{AtomicU8, Ordering},
};

// Only the failure stage is retained. No clipboard content or format names are logged.
static READ_FAILURE_STAGE: AtomicU8 = AtomicU8::new(0);

fn read_error(stage: u8) -> &'static str {
    READ_FAILURE_STAGE.store(stage, Ordering::Relaxed);
    "CLIPBOARD_READ_FAILED"
}

pub fn read_failure_detail() -> &'static str {
    match READ_FAILURE_STAGE.load(Ordering::Relaxed) {
        1 => "クリップボード用のウィンドウを作成できません",
        2 => "クリップボードを開けません",
        3 => "退避できないクリップボード形式が含まれています",
        5 => "クリップボードの形式を列挙できません",
        6 => "退避中にクリップボードが変更されました",
        _ => "クリップボードの内容を退避できません。形式を確認してください",
    }
}

const CF_UNICODETEXT: u32 = 13;
const GMEM_MOVEABLE: u32 = 2;
const MAX_FORMATS: usize = 32;
const MAX_FORMAT_BYTES: usize = 16 * 1024 * 1024;
const MAX_TOTAL_BYTES: usize = 64 * 1024 * 1024;

// Private formats are owned/freed by their original owner, not by the system.
// An invisible message-only window cannot take over that ownership contract.
fn is_private_format(format: u32) -> bool {
    (0x0200..=0x03ff).contains(&format)
}

struct SavedFormat {
    id: u32,
    bytes: Vec<u8>,
}

#[link(name = "user32")]
unsafe extern "system" {
    fn CreateWindowExW(
        ex_style: u32,
        class_name: *const u16,
        window_name: *const u16,
        style: u32,
        x: i32,
        y: i32,
        width: i32,
        height: i32,
        parent: *mut c_void,
        menu: *mut c_void,
        instance: *mut c_void,
        parameter: *mut c_void,
    ) -> *mut c_void;
    fn DestroyWindow(window: *mut c_void) -> i32;
    fn OpenClipboard(owner: *mut c_void) -> i32;
    fn CloseClipboard() -> i32;
    fn EnumClipboardFormats(format: u32) -> u32;
    fn GetClipboardData(format: u32) -> *mut c_void;
    fn SetClipboardData(format: u32, memory: *mut c_void) -> *mut c_void;
    fn EmptyClipboard() -> i32;
    fn GetClipboardSequenceNumber() -> u32;
}
#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetModuleHandleW(module_name: *const u16) -> *mut c_void;
    fn GlobalAlloc(flags: u32, bytes: usize) -> *mut c_void;
    fn GlobalLock(memory: *mut c_void) -> *mut c_void;
    fn GlobalUnlock(memory: *mut c_void) -> i32;
    fn GlobalFree(memory: *mut c_void) -> *mut c_void;
    fn GlobalSize(memory: *mut c_void) -> usize;
    fn GetLastError() -> u32;
    fn SetLastError(code: u32);
}

// EmptyClipboard must assign a real window as owner before SetClipboardData.
// A message-only window stays invisible and lives through paste and restore.
struct Owner(*mut c_void);
impl Owner {
    fn new() -> Result<Self, &'static str> {
        let class: Vec<u16> = "STATIC\0".encode_utf16().collect();
        let instance = unsafe { GetModuleHandleW(ptr::null()) };
        if instance.is_null() {
            return Err("CLIPBOARD_READ_FAILED");
        }
        let message_only_parent = -3isize as *mut c_void;
        let window = unsafe {
            CreateWindowExW(
                0,
                class.as_ptr(),
                ptr::null(),
                0,
                0,
                0,
                0,
                0,
                message_only_parent,
                ptr::null_mut(),
                instance,
                ptr::null_mut(),
            )
        };
        if window.is_null() {
            Err("CLIPBOARD_READ_FAILED")
        } else {
            Ok(Self(window))
        }
    }
}
impl Drop for Owner {
    fn drop(&mut self) {
        unsafe { DestroyWindow(self.0) };
    }
}

struct Open;
impl Open {
    fn new(owner: &Owner, code: &'static str) -> Result<Self, &'static str> {
        if unsafe { OpenClipboard(owner.0) } == 0 {
            Err(code)
        } else {
            Ok(Self)
        }
    }
}
impl Drop for Open {
    fn drop(&mut self) {
        unsafe { CloseClipboard() };
    }
}

pub struct Snapshot {
    owner: Owner,
    formats: Vec<SavedFormat>,
    sequence: u32,
}

impl Snapshot {
    pub fn capture() -> Result<Self, &'static str> {
        READ_FAILURE_STAGE.store(0, Ordering::Relaxed);
        let owner = Owner::new().map_err(|_| read_error(1))?;
        let _open = Open::new(&owner, "CLIPBOARD_READ_FAILED").map_err(|_| read_error(2))?;
        let sequence = unsafe { GetClipboardSequenceNumber() };
        let mut format = 0;
        let mut formats = Vec::new();
        let mut total = 0usize;
        loop {
            unsafe { SetLastError(0) };
            format = unsafe { EnumClipboardFormats(format) };
            if format == 0 {
                if unsafe { GetLastError() } != 0 {
                    return Err(read_error(5));
                }
                break;
            }
            if formats.len() >= MAX_FORMATS || is_private_format(format) {
                return Err(read_error(3));
            }
            let handle = unsafe { GetClipboardData(format) };
            if handle.is_null() {
                return Err(read_error(3));
            }
            let bytes = unsafe { GlobalSize(handle) };
            if bytes == 0 || bytes > MAX_FORMAT_BYTES {
                return Err(read_error(3));
            }
            total = total.checked_add(bytes).ok_or_else(|| read_error(3))?;
            if total > MAX_TOTAL_BYTES {
                return Err(read_error(3));
            }
            let pointer = unsafe { GlobalLock(handle) } as *const u8;
            if pointer.is_null() {
                return Err(read_error(3));
            }
            let data = unsafe { std::slice::from_raw_parts(pointer, bytes) }.to_vec();
            unsafe { GlobalUnlock(handle) };
            formats.push(SavedFormat {
                id: format,
                bytes: data,
            });
        }
        Ok(Self {
            owner,
            formats,
            sequence,
        })
    }

    pub fn replace(&self, text: &str) -> Result<u32, &'static str> {
        let _open = Open::new(&self.owner, "CLIPBOARD_WRITE_FAILED")?;
        if unsafe { GetClipboardSequenceNumber() } != self.sequence {
            return Err(read_error(6));
        }
        if let Err(code) = write_open(Some(text), "CLIPBOARD_WRITE_FAILED") {
            // OpenClipboard remains held, so another application cannot copy
            // between the failed replacement and this best-effort recovery.
            if unsafe { GetClipboardSequenceNumber() } != self.sequence {
                let _ = write_formats_open(&self.formats, "CLIPBOARD_RESTORE_FAILED");
            }
            return Err(code);
        }
        Ok(unsafe { GetClipboardSequenceNumber() })
    }

    pub fn restore(&self, stamp: u32) -> Result<(), &'static str> {
        let _open = Open::new(&self.owner, "CLIPBOARD_RESTORE_FAILED")?;
        if unsafe { GetClipboardSequenceNumber() } != stamp {
            return Ok(());
        }
        write_formats_open(&self.formats, "CLIPBOARD_RESTORE_FAILED")
    }
}

// Allocate all replacement handles before clearing the clipboard. Any handle
// not transferred to Windows is freed, including after a partial failure.
struct PendingHandles(Vec<(u32, *mut c_void)>);
impl Drop for PendingHandles {
    fn drop(&mut self) {
        for (_, handle) in &self.0 {
            if !handle.is_null() {
                unsafe { GlobalFree(*handle) };
            }
        }
    }
}

fn allocate(bytes: &[u8], code: &'static str) -> Result<*mut c_void, &'static str> {
    let handle = unsafe { GlobalAlloc(GMEM_MOVEABLE, bytes.len()) };
    if handle.is_null() {
        return Err(code);
    }
    let pointer = unsafe { GlobalLock(handle) } as *mut u8;
    if pointer.is_null() {
        unsafe { GlobalFree(handle) };
        return Err(code);
    }
    unsafe {
        ptr::copy_nonoverlapping(bytes.as_ptr(), pointer, bytes.len());
        GlobalUnlock(handle);
    }
    Ok(handle)
}

fn write_formats_open(formats: &[SavedFormat], code: &'static str) -> Result<(), &'static str> {
    let mut pending = PendingHandles(Vec::with_capacity(formats.len()));
    for format in formats {
        pending.0.push((format.id, allocate(&format.bytes, code)?));
    }
    if unsafe { EmptyClipboard() } == 0 {
        return Err(code);
    }
    for (format, handle) in &mut pending.0 {
        if unsafe { SetClipboardData(*format, *handle) }.is_null() {
            return Err(code);
        }
        // Ownership moved to the clipboard.
        *handle = ptr::null_mut();
    }
    Ok(())
}

fn write_open(text: Option<&str>, code: &'static str) -> Result<(), &'static str> {
    let Some(text) = text else {
        return if unsafe { EmptyClipboard() } != 0 {
            Ok(())
        } else {
            Err(code)
        };
    };
    let data: Vec<u16> = text.encode_utf16().chain(std::iter::once(0)).collect();
    let bytes = data.len() * 2;
    let handle = unsafe { GlobalAlloc(GMEM_MOVEABLE, bytes) };
    if handle.is_null() {
        return Err(code);
    }
    let pointer = unsafe { GlobalLock(handle) } as *mut u16;
    if pointer.is_null() {
        unsafe { GlobalFree(handle) };
        return Err(code);
    }
    unsafe {
        ptr::copy_nonoverlapping(data.as_ptr(), pointer, data.len());
        GlobalUnlock(handle);
    }
    if unsafe { EmptyClipboard() } == 0 {
        unsafe { GlobalFree(handle) };
        return Err(code);
    }
    if unsafe { SetClipboardData(CF_UNICODETEXT, handle) }.is_null() {
        unsafe { GlobalFree(handle) };
        return Err(code);
    }
    // The clipboard owns the handle after SetClipboardData succeeds.
    Ok(())
}
