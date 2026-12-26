#!/usr/bin/env bash
set -euo pipefail

if ! command -v xtensa-esp32s3-elf-gcc >/dev/null 2>&1 && [ -f "$HOME/export-esp.sh" ]; then
  # shellcheck disable=SC1091
  . "$HOME/export-esp.sh"
fi

cd "$(dirname "$0")"
mkdir -p ota_images
rm -f ota_images/ghost-*.bin ota_images/SHA256SUMS.txt

BOARDS=(
  "board-devkit:ghost-devkit"
  "board-s3-zero:ghost-s3-zero"
  "board-supermini:ghost-supermini"
  "board-t-dongle-s3:ghost-t-dongle-s3"
  "board-pendrive-s3:ghost-pendrive-s3"
)

for entry in "${BOARDS[@]}"; do
  feat="${entry%%:*}"
  slug="${entry##*:}"
  echo "Building ${slug} (${feat}) release..."
  cargo build --release --locked --no-default-features --features "$feat"
  elf="target/xtensa-esp32s3-none-elf/release/ghost-firmware"

  # 1. App-only OTA image (for wireless BLE updates)
  espflash save-image --chip esp32s3 "$elf" "ota_images/${slug}.bin"

  # 2. Merged factory image at 0x0 (for browser Web Flasher / first USB install)
  espflash save-image --chip esp32s3 --merge \
    --partition-table partitions.csv \
    --flash-size 4mb \
    "$elf" "ota_images/${slug}-full.bin"
done

(cd ota_images && sha256sum ghost-*.bin > SHA256SUMS.txt)

fw_major=$(sed -n 's/^pub const FW_VERSION_MAJOR: u8 = \([0-9]*\);/\1/p' ../crates/ghost-proto/src/lib.rs)
fw_minor=$(sed -n 's/^pub const FW_VERSION_MINOR: u8 = \([0-9]*\);/\1/p' ../crates/ghost-proto/src/lib.rs)
fw_patch=$(sed -n 's/^pub const FW_VERSION_PATCH: u8 = \([0-9]*\);/\1/p' ../crates/ghost-proto/src/lib.rs)

ls -lh ota_images/
echo ""
echo "Ready for GitHub Release tag v${fw_major}.${fw_minor}.${fw_patch} (Skardis/GHOST):"
for entry in "${BOARDS[@]}"; do
  slug="${entry##*:}"
  echo "  - firmware/ota_images/${slug}.bin"
  echo "  - firmware/ota_images/${slug}-full.bin"
done
echo "  - firmware/ota_images/SHA256SUMS.txt"
