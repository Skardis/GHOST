#![cfg_attr(not(test), no_std)]

pub mod cbor;
pub mod command;
pub mod crypto;
pub mod framing;
pub mod session;

/// GHOST BLE Service UUID: 67686f73-7401-4000-8000-000000000001
pub const SERVICE_UUID_STR: &str = "67686f73-7401-4000-8000-000000000001";
/// GHOST RX Characteristic UUID (Phone -> ESP32): 67686f73-7401-4000-8000-000000000002
pub const RX_CHAR_UUID_STR: &str = "67686f73-7401-4000-8000-000000000002";
/// GHOST TX Characteristic UUID (ESP32 -> Phone): 67686f73-7401-4000-8000-000000000003
pub const TX_CHAR_UUID_STR: &str = "67686f73-7401-4000-8000-000000000003";

/// Protocol firmware version advertised in ACK responses.
pub const FW_VERSION_MAJOR: u8 = 2;
pub const FW_VERSION_MINOR: u8 = 4;

/// Minimum mobile/desktop app version required by this firmware.
pub const MIN_APP_VERSION_MAJOR: u8 = 2;
pub const MIN_APP_VERSION_MINOR: u8 = 1;
