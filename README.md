# GHOST — Gateway HID Over Secure Tunnel

**GHOST** is an open-source **ESP32-S3** hardware dongle written in `no_std` Rust paired with a cross-platform **Flutter** companion app. Plug it into any PC, laptop, tablet, or phone and it behaves as a standard **USB HID keyboard, high-resolution touchpad/mouse, FIDO2 passkey authenticator, and optional USB flash drive** controlled over an end-to-end encrypted Bluetooth Low Energy (BLE) tunnel.

**Interactive 3D showcase, docs & browser Web Flasher:** [ghost.martinskarda.cz](https://ghost.martinskarda.cz) · [ghost.martinskarda.com](https://ghost.martinskarda.com)

---

## Highlights (v0.4.0)

- **Blind-Type Keyboard (Batch & Live):** Type passwords or text via XKB-parsed layouts (`US`, `CZ`, `SK`, `DE`, `UK`, plus custom JSON layouts). Supports sticky modifiers (`Ctrl`, `Alt`, `Win`, `Shift`), arrows, nav keys, `F1–F12`, and Android Share Target (*Share → Type via GHOST*).
- **Direct Bitwarden & Vaultwarden Integration:** Log in directly with PBKDF2/Argon2id KDF, 2FA (`TwoFactorProviders` & `TwoFactorProviders2`), per-cipher keys, and optional self-signed certificate support.
- **Touchpad, Hybrid & Mouse + 12× Hi-Res Scroll:** Multi-touch gestures, physical Left/Scroll/Right strip, USB HID High-Resolution Wheel (`0x48`), 500 Hz dongle interpolation, optional kinetic momentum scroll, and Mouse Jiggler.
- **Media & Presenter Remote:** System volume, hold-to-seek arrows, active player controls, display brightness, and presentation stopwatch with Next/Prev/`F5`/`B`/`Esc`.
- **FIDO2 / CTAP2 Passkeys:** Store up to 50 resident credentials on the dongle with phone biometric approval (UV) and passphrase-encrypted backup/restore.
- **Quick Presets & Home Widgets:** Multi-step encrypted macros pinned to `4×4`, `4×2`, or `2×2` Android home screen widgets.
- **Internal USB Storage & Safe Diagnostics:** On-demand virtual FAT12/32 drive over direct Wi-Fi SoftAP plus privacy-safe `CRASH.TXT` diagnostics (never logs typed text).
- **GHOST Link (Optional E2EE Remote Typing):** Let a trusted friend or IT engineer blind-type through your dongle over the internet via the free public relay or your own self-hosted Rust / Cloudflare Worker server.
- **Dual-Slot Wireless BLE OTA:** Signed-hash (`SHA-256`) firmware updates downloaded straight from GitHub Releases with mutual app/firmware version gating.
- **Experimental Proximity Auto-Lock:** Optional BLE RSSI hysteresis auto-lock/unlock gated under *Settings → Security → Experimental features* (off by default).

---

## Security Architecture

- **No passwords stored on the dongle.** The only persistent secret on ESP32-S3 flash is a 32-byte `pairing_key` created during physical pairing.
- **Physical confirmation required:** Pairing a new phone requires holding the physical **BOOT** button (`GPIO0`) on the ESP32-S3 and verifying a matching 6-digit **SAS** code.
- **Forward-secret E2E encryption:** Every BLE session performs fresh **X25519** key exchange, **HMAC-SHA256** mutual authentication, and **ChaCha20-Poly1305** AEAD encryption with strictly monotonic 64-bit counters (replay protection).
- **Memory zeroization:** Sensitive keys and keystroke buffers are zeroized from RAM immediately after typing, abort, or disconnect.

---

## Supported ESP32-S3 Boards

| Board ID | Cargo Feature | Board Name | Status LED | Form Factor | Release Binaries |
| :---: | --- | --- | --- | --- | --- |
| `0` | `board-devkit` | **ESP32-S3-DevKitC-1** | WS2812B `GPIO48` | Dual USB-C dev board | `ghost-devkit.bin` / `ghost-devkit-full.bin` |
| `1` | `board-s3-zero` | **Waveshare ESP32-S3-Zero** | WS2812B `GPIO21` | Recommended DIY dongle | `ghost-s3-zero.bin` / `ghost-s3-zero-full.bin` |
| `2` | `board-supermini` | **ESP32-S3 SuperMini** | WS2812B `GPIO48` | Compact breakout | `ghost-supermini.bin` / `ghost-supermini-full.bin` |
| `3` | `board-t-dongle-s3` | **LILYGO T-Dongle-S3** | APA102 `GPIO40`/`39` | USB-A stick | `ghost-t-dongle-s3.bin` / `ghost-t-dongle-s3-full.bin` |
| `4` | `board-pendrive-s3` | **ThingPulse Pendrive S3** | WS2812B `GPIO5` | Native USB-C stick | `ghost-pendrive-s3.bin` / `ghost-pendrive-s3-full.bin` |

> **Recommended ~$10 DIY build:** Waveshare `ESP32-S3-Zero` + compact USB-C male-to-male coupler (`DLTech010`) + caliper-calibrated 3D-printed case from [`case_model/`](case_model/) (4× M2 screws, no soldering required).

---

## Install & Flash

### 1. Flash Firmware (No Toolchain Required)
Open the browser-based **Web Flasher** at **[ghost.martinskarda.cz/flash](https://ghost.martinskarda.cz/flash)** (Chrome, Edge, or Brave on desktop):
1. Select your ESP32-S3 board.
2. Hold **BOOT**, plug the board into USB, and release **BOOT**.
3. Click **Connect & Flash**.

### 2. Install the Android App
- **Direct APK:** Download `ghost-android.apk` from [GitHub Releases](https://github.com/Skardis/GHOST/releases/latest) or [ghost.martinskarda.cz](https://ghost.martinskarda.cz).
- **Obtainium (recommended for auto-updates):** Import [`distribution/obtainium.json`](distribution/obtainium.json) in Obtainium or add `https://github.com/Skardis/GHOST` with APK filter `ghost-android\.apk$`.
- **F-Droid / IzzyOnDroid:** Fastlane store metadata ([`fastlane/metadata/android/`](fastlane/metadata/android/)) and build recipe ([`distribution/fdroid-dev.ghost.ghost_app.yml`](distribution/fdroid-dev.ghost.ghost_app.yml)) are included and ready for submission.

---

## Repository Layout

- [`crates/ghost-proto`](crates/ghost-proto) — Shared `no_std` Rust protocol crate (framing, X25519, HKDF, ChaCha20-Poly1305, command codec, tests).
- [`firmware`](firmware) — `no_std` ESP32-S3 firmware (`esp-hal`, `esp-rtos`/Embassy, `trouble-host`, `embassy-usb`).
- [`app`](app) — Cross-platform Flutter client (Android & iOS).
- [`crates/ghost-relay`](crates/ghost-relay) — Self-hosted Rust WebSocket relay server for GHOST Link.
- [`server/cloudflare-worker`](server/cloudflare-worker) — Cloudflare Worker relay + D1 + Durable Objects + website/download proxy.
- [`site`](site) — Interactive 3D showcase, docs, playable simulator, and WebSerial Web Flasher (Vite + TypeScript + Three.js + `esptool-js`).
- [`case_model`](case_model) — Parametric OpenSCAD enclosure and STL exports.
- [`docs`](docs) — Protocol specifications ([`PROTOCOL.md`](docs/PROTOCOL.md), [`REMOTE_PROTOCOL.md`](docs/REMOTE_PROTOCOL.md)) and [`PRIVACY.md`](docs/PRIVACY.md).

---

## Building from Source

```bash
# Shared protocol tests
cd crates/ghost-proto && cargo test

# Firmware (all 5 boards -> OTA + merged WebFlash images)
source ~/export-esp.sh
./firmware/build_ota.sh

# Android app
cd app && flutter test && flutter build apk --release

# Website & Web Flasher
cd site && npm install && npm run build
```

### Self-Hosting GHOST Link Relay

```bash
# Option A: Self-hosted Rust binary
cd crates/ghost-relay
GHOST_ACCESS_KEY="ghost_change_me" cargo run --release -- --bind 0.0.0.0:8787

# Option B: Cloudflare Worker (free tier)
cd server/cloudflare-worker
npm install
npx wrangler d1 create ghost-relay-db
npx wrangler d1 execute ghost-relay-db --remote --file=schema.sql
npx wrangler secret put GHOST_ACCESS_KEY
npx wrangler deploy
```

---

## License

Released under the [MIT License](LICENSE).
