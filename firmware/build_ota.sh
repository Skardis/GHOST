#!/usr/bin/env bash
set -euo pipefail

if ! command -v xtensa-esp32s3-elf-gcc >/dev/null 2>&1 && [ -f "$HOME/export-esp.sh" ]; then
  # shellcheck disable=SC1091
  . "$HOME/export-esp.sh"
fi

cd "$(dirname "$0")"
mkdir -p ota_images

echo "Building ESP32-S3-DevKitC-1 release..."
cargo build --release --locked --no-default-features --features board-devkit
espflash save-image --chip esp32s3 \
  target/xtensa-esp32s3-none-elf/release/ghost-firmware \
  ota_images/ghost-devkit.bin

echo "Building ESP32-S3-Zero release..."
cargo build --release --locked --no-default-features --features board-s3-zero
espflash save-image --chip esp32s3 \
  target/xtensa-esp32s3-none-elf/release/ghost-firmware \
  ota_images/ghost-s3-zero.bin

(cd ota_images && sha256sum ghost-devkit.bin ghost-s3-zero.bin > SHA256SUMS.txt)

fw_major=$(sed -n 's/^pub const FW_VERSION_MAJOR: u8 = \([0-9]*\);/\1/p' ../crates/ghost-proto/src/lib.rs)
fw_minor=$(sed -n 's/^pub const FW_VERSION_MINOR: u8 = \([0-9]*\);/\1/p' ../crates/ghost-proto/src/lib.rs)

ls -lh ota_images/
echo ""
echo "Ready for GitHub Release tag v${fw_major}.${fw_minor} (Skardis/GHOST):"
echo "  - firmware/ota_images/ghost-devkit.bin"
echo "  - firmware/ota_images/ghost-s3-zero.bin"
echo "  - firmware/ota_images/SHA256SUMS.txt"
