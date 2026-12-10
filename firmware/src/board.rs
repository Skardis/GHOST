//! Board-specific pin mappings for ESP32-S3-DevKitC-1 (`board-devkit`)
//! and Waveshare ESP32-S3-Zero (`board-s3-zero`).

#[cfg(all(feature = "board-devkit", feature = "board-s3-zero"))]
compile_error!("Enable only one board feature: either `board-devkit` or `board-s3-zero`.");

#[cfg(not(any(feature = "board-devkit", feature = "board-s3-zero")))]
compile_error!("Enable a board feature: `board-devkit` (default) or `board-s3-zero`.");

#[cfg(feature = "board-devkit")]
pub const BOARD_NAME: &str = "ESP32-S3-DevKitC-1";

#[cfg(feature = "board-s3-zero")]
pub const BOARD_NAME: &str = "ESP32-S3-Zero";
