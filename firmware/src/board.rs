//! Board-specific metadata and pin mappings for supported ESP32-S3 targets.

const ENABLED_BOARDS: usize = (cfg!(feature = "board-devkit") as usize)
    + (cfg!(feature = "board-s3-zero") as usize)
    + (cfg!(feature = "board-supermini") as usize)
    + (cfg!(feature = "board-t-dongle-s3") as usize)
    + (cfg!(feature = "board-pendrive-s3") as usize);

const _: () = assert!(
    ENABLED_BOARDS == 1,
    "Enable exactly one board feature: board-devkit, board-s3-zero, board-supermini, board-t-dongle-s3, or board-pendrive-s3."
);

#[cfg(feature = "board-devkit")]
pub const BOARD_ID: u8 = 0;
#[cfg(feature = "board-devkit")]
pub const BOARD_NAME: &str = "ESP32-S3-DevKitC-1";

#[cfg(feature = "board-s3-zero")]
pub const BOARD_ID: u8 = 1;
#[cfg(feature = "board-s3-zero")]
pub const BOARD_NAME: &str = "ESP32-S3-Zero";

#[cfg(feature = "board-supermini")]
pub const BOARD_ID: u8 = 2;
#[cfg(feature = "board-supermini")]
pub const BOARD_NAME: &str = "ESP32-S3 SuperMini";

#[cfg(feature = "board-t-dongle-s3")]
pub const BOARD_ID: u8 = 3;
#[cfg(feature = "board-t-dongle-s3")]
pub const BOARD_NAME: &str = "LILYGO T-Dongle-S3";

#[cfg(feature = "board-pendrive-s3")]
pub const BOARD_ID: u8 = 4;
#[cfg(feature = "board-pendrive-s3")]
pub const BOARD_NAME: &str = "ThingPulse Pendrive S3";
