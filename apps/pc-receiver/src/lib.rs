//! Protocol core for the future desktop receiver. No BLE or OS input side effects.
pub mod framing;
pub mod message;
pub mod pairing;
pub mod processor;
pub mod secure;

pub const SERVICE_UUID: &str = "b8300001-8aee-4b2c-9da7-50e441934d31";
pub const TX_UUID: &str = "b8300002-8aee-4b2c-9da7-50e441934d31";
pub const RX_UUID: &str = "b8300003-8aee-4b2c-9da7-50e441934d31";
pub const STATUS_UUID: &str = "b8300004-8aee-4b2c-9da7-50e441934d31";
pub const MAX_MESSAGE_BYTES: usize = 262_144;
