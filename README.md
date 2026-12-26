# GHOST (Gateway HID Over Secure Tunnel)

Open-source ESP32-S3 USB dongle written in `no_std` Rust with a Flutter companion app. Plug it into a PC, tablet, or phone and it acts as a USB HID keyboard, touchpad/mouse, FIDO2 passkey authenticator, and optional USB flash drive, controlled over encrypted BLE.

Docs, 3D case view, and browser Web Flasher: [ghost.martinskarda.cz](https://ghost.martinskarda.cz) | [ghost.martinskarda.com](https://ghost.martinskarda.com)

## Screenshots

<p align="center">
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/1_type.png" width="180" alt="Type tab with presets" />
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/2_touchpad.png" width="180" alt="Touchpad and Hybrid mode" />
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/3_media.png" width="180" alt="Media remote" />
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/5_vault.png" width="180" alt="Bitwarden / Vaultwarden Vault" />
  <img src="fastlane/metadata/android/en-US/images/phoneScreenshots/7_updates.png" width="180" alt="OTA updates and settings" />
</p>

## Features (v0.5.0)

- **Keyboard (Batch & Live):** Types passwords and text using XKB layouts (`US`, `CZ`, `SK`, `DE`, `UK`, or custom JSON). Supports sticky modifiers (`Ctrl`, `Alt`, `Win`, `Shift`), arrows, nav keys, `F1-F12`, and Android Share Target (Share -> Type via GHOST).
- **Password Vaults & 2FA:** Direct Bitwarden / Vaultwarden login (PBKDF2/Argon2id, 2FA, biometric unlock, encrypted offline cache, optional self-signed TLS certs) and offline KeePass (`.kdbx` 3.1/4.x) vault with key file support and live TOTP (2FA) codes.
- **Touchpad, Hybrid & Mouse:** Multi-touch gestures, physical Left/Scroll/Right strip, USB HID High-Resolution Wheel (`0x48`), 500 Hz interpolation on the dongle, optional momentum scroll, and Mouse Jiggler.
- **Media, Presenter, Air Mouse & Macro Deck:** System volume, hold-to-seek arrows, player controls, brightness, presentation stopwatch with Next/Prev/`F5`/`B`/`Esc`, gyroscope Air Mouse pointer, and a customizable icon-only Macro Deck (with portrait and landscape fullscreen).
- **FIDO2 / CTAP2 Passkeys:** Up to 50 resident keys on the dongle with phone biometric approval and passphrase-encrypted backup/restore.
- **Presets, Widgets & Quick Settings:** Multi-step macros, `4x4`, `4x2`, or `2x2` Android home screen widgets, and an Android Quick Settings Tile for launching a preset.
- **Multi-Phone & Stealth USB:** Pair up to 60 phones/tablets with in-app management and switch live between normal GHOST and generic USB Keyboard identity (optionally hiding FIDO2).
- **USB Storage & Diagnostics:** On-demand virtual FAT12/32 drive over direct Wi-Fi SoftAP and `CRASH.TXT` logs (typed text is never logged).
- **GHOST Link (optional):** Log friends into shared accounts (Netflix, HBO, etc.) or type credentials remotely through their dongle without telling them the password. End-to-end encrypted over the public relay or your own Rust / Cloudflare Worker server.
- **Dual-slot BLE OTA & 15 Languages:** `SHA-256` verified firmware updates from GitHub Releases with app/firmware version compatibility checks, and an in-app language picker supporting 15 languages plus system default.
- **Proximity Auto-Lock (experimental):** Optional BLE RSSI auto-lock/unlock under Settings -> Security -> Experimental features (off by default).

## Security

- No passwords are stored on the dongle. Flash only stores a 32-byte `pairing_key` created during pairing.
- Pairing a new phone requires holding the physical **BOOT** button (`GPIO0`) and confirming a matching 6-digit **SAS** code.
- Each BLE session uses ephemeral **X25519** key exchange, **HMAC-SHA256** mutual authentication, and **ChaCha20-Poly1305** with monotonic 64-bit counters for replay protection.
- Keys and keystroke buffers are zeroized from RAM after typing, abort, or disconnect.

## Supported ESP32-S3 Boards

| Board ID | Cargo Feature | Board Name | Status LED | Form Factor | Release Binaries |
| :---: | --- | --- | --- | --- | --- |
| `0` | `board-devkit` | **ESP32-S3-DevKitC-1** | WS2812B `GPIO48` | Dual USB-C dev board | `ghost-devkit.bin` / `ghost-devkit-full.bin` |
| `1` | `board-s3-zero` | **Waveshare ESP32-S3-Zero** | WS2812B `GPIO21` | Compact DIY dongle | `ghost-s3-zero.bin` / `ghost-s3-zero-full.bin` |
| `2` | `board-supermini` | **ESP32-S3 SuperMini** | WS2812B `GPIO48` | Compact breakout | `ghost-supermini.bin` / `ghost-supermini-full.bin` |
| `3` | `board-t-dongle-s3` | **LILYGO T-Dongle-S3** | APA102 `GPIO40`/`39` | USB-A stick | `ghost-t-dongle-s3.bin` / `ghost-t-dongle-s3-full.bin` |
| `4` | `board-pendrive-s3` | **ThingPulse Pendrive S3** | WS2812B `GPIO5` | Native USB-C stick | `ghost-pendrive-s3.bin` / `ghost-pendrive-s3-full.bin` |

The cheapest DIY build (~$10) is a Waveshare `ESP32-S3-Zero` with a USB-C male-to-male coupler (`DLTech010`) and the 3D-printed case from [`case_model/`](case_model/) (4x M2 screws, no soldering).

## Install & Flash

### Firmware

Open **[ghost.martinskarda.cz/flash](https://ghost.martinskarda.cz/flash)** in Chrome, Edge, or Brave on desktop:

1. Pick your ESP32-S3 board.
2. Hold **BOOT**, plug the board into USB, and release **BOOT**.
3. Click **Connect & Flash**.

### Android App

- **Direct APK:** Download `ghost-android.apk` from [GitHub Releases](https://github.com/Skardis/GHOST/releases/latest) or [ghost.martinskarda.cz](https://ghost.martinskarda.cz).
- **Obtainium:** Import [`distribution/obtainium.json`](distribution/obtainium.json) or add `https://github.com/Skardis/GHOST` with APK filter `ghost-android\.apk$`.
- **F-Droid / IzzyOnDroid:** Fastlane metadata ([`fastlane/metadata/android/`](fastlane/metadata/android/)) and recipe ([`distribution/fdroid-dev.ghost.ghost_app.yml`](distribution/fdroid-dev.ghost.ghost_app.yml)) are in the repo.

## Repository Layout

- [`crates/ghost-proto`](crates/ghost-proto): Shared `no_std` Rust protocol crate (framing, X25519, HKDF, ChaCha20-Poly1305, command codec, tests).
- [`firmware`](firmware): `no_std` ESP32-S3 firmware (`esp-hal`, `esp-rtos`/Embassy, `trouble-host`, `embassy-usb`).
- [`app`](app): Flutter client (Android & iOS).
- [`crates/ghost-relay`](crates/ghost-relay): Self-hosted Rust WebSocket relay for GHOST Link.
- [`server/cloudflare-worker`](server/cloudflare-worker): Cloudflare Worker relay (D1, Durable Objects, site and download proxy).
- [`site`](site): Site, docs, simulator, and WebSerial flasher (Vite + TypeScript + Three.js + `esptool-js`).
- [`case_model`](case_model): Parametric OpenSCAD case and STL files.
- [`docs`](docs): Protocol specs ([`PROTOCOL.md`](docs/PROTOCOL.md), [`REMOTE_PROTOCOL.md`](docs/REMOTE_PROTOCOL.md)) and [`PRIVACY.md`](docs/PRIVACY.md).

## Building from Source

```bash
# Shared protocol tests
cd crates/ghost-proto && cargo test

# Firmware (all 5 boards: OTA + merged WebFlash images)
source ~/export-esp.sh
./firmware/build_ota.sh

# Android app
cd app && flutter test && flutter build apk --release

# Website & Web Flasher
cd site && npm install && npm run build
```

### Self-Hosting GHOST Link Relay

```bash
# Option A: Rust binary
cd crates/ghost-relay
GHOST_ACCESS_KEY="ghost_change_me" cargo run --release -- --bind 0.0.0.0:8787

# Option B: Cloudflare Worker
cd server/cloudflare-worker
npm install
npx wrangler d1 create ghost-relay-db
npx wrangler d1 execute ghost-relay-db --remote --file=schema.sql
npx wrangler secret put GHOST_ACCESS_KEY
npx wrangler deploy
```

## License

[MIT License](LICENSE).
