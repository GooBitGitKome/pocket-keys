use crate::state::Shared;
use std::sync::atomic::Ordering;
use std::sync::{OnceLock, Weak};

#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn pk_external_power() -> i32;
}

#[cfg(target_os = "windows")]
#[repr(C)]
struct SystemPowerStatus {
    ac_line_status: u8,
    battery_flag: u8,
    battery_life_percent: u8,
    system_status_flag: u8,
    battery_life_time: u32,
    battery_full_life_time: u32,
}

#[cfg(target_os = "windows")]
#[link(name = "kernel32")]
unsafe extern "system" {
    fn GetSystemPowerStatus(status: *mut SystemPowerStatus) -> i32;
}

pub fn external_power() -> bool {
    #[cfg(target_os = "macos")]
    {
        unsafe { pk_external_power() == 1 }
    }
    #[cfg(target_os = "windows")]
    {
        let mut status = SystemPowerStatus {
            ac_line_status: 255,
            battery_flag: 255,
            battery_life_percent: 255,
            system_status_flag: 0,
            battery_life_time: 0,
            battery_full_life_time: 0,
        };
        unsafe {
            GetSystemPowerStatus(&mut status) != 0
                && status.ac_line_status == 1
                && status.system_status_flag == 0
        }
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        false
    }
}

pub fn retry_delay(failures: u32, disconnected_seconds: u64, external: bool) -> u64 {
    if disconnected_seconds >= 3600 {
        return if external { 60 } else { 300 };
    }
    if external {
        match failures {
            0 | 1 => 2,
            2 => 5,
            3 => 10,
            _ => 30,
        }
    } else {
        match failures {
            0 | 1 => 5,
            2 => 15,
            3 => 30,
            _ => 120,
        }
    }
}

pub fn retry_delay_after_attempt(
    failures: u32,
    disconnected_seconds: u64,
    external: bool,
    link_timed_out: bool,
) -> u64 {
    let delay = retry_delay(failures, disconnected_seconds, external);
    if link_timed_out && disconnected_seconds < 600 {
        delay.min(15)
    } else {
        delay
    }
}

#[cfg(test)]
mod tests {
    use super::{retry_delay, retry_delay_after_attempt};
    #[test]
    fn backoff_profiles() {
        assert_eq!(retry_delay(1, 0, true), 2);
        assert_eq!(retry_delay(2, 0, false), 15);
        assert_eq!(retry_delay(9, 3600, true), 60);
        assert_eq!(retry_delay(9, 3600, false), 300);
    }

    #[test]
    fn observed_link_timeout_retries_before_long_idle_backoff() {
        assert_eq!(retry_delay_after_attempt(4, 120, false, true), 15);
        assert_eq!(retry_delay_after_attempt(4, 120, false, false), 120);
        assert_eq!(retry_delay_after_attempt(9, 600, false, true), 120);
        assert_eq!(retry_delay_after_attempt(9, 3600, false, true), 300);
    }
}
#[cfg(any(target_os = "macos", target_os = "windows"))]
pub(crate) static POWER_WAKE: OnceLock<Weak<Shared>> = OnceLock::new();

#[cfg(target_os = "macos")]
unsafe extern "C" {
    pub(crate) fn pk_install_power_notifications() -> i32;
    pub(crate) fn pk_remove_power_notifications();
    pub(crate) fn pk_install_sleep_notifications() -> i32;
    pub(crate) fn pk_remove_sleep_notifications();
    fn pk_activity_begin();
    fn pk_activity_end();
    pub(crate) fn pk_bluetooth_authorization() -> i32;
    pub(crate) fn pk_request_accessibility_permission() -> i32;
}

#[cfg(target_os = "windows")]
unsafe extern "C" {
    pub(crate) fn pk_windows_power_install() -> i32;
    pub(crate) fn pk_windows_power_remove();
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

/// Keeps macOS from throttling the hidden receiver while a session is active.
pub(crate) struct InputActivity;
impl InputActivity {
    pub(crate) fn begin() -> Self {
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
