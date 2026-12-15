# GHOST v1 Protocol Specification

**GHOST** (*Gateway HID Over Secure Tunnel*) is an end-to-end encrypted BLE-to-USB-HID bridge protocol designed so that the ESP32-S3 USB dongle **never stores any user passwords or vault secrets**. The only persistent secret on the ESP32-S3 is a 32-byte pairwise pre-shared key (`pairing_key`) established via physical confirmation.

---

## 1. BLE GATT Service & Characteristics

- **Advertising Name**: `GHOST-XXXX` (last 2 bytes of device MAC/random static address in uppercase hex)
- **Service UUID**: `67686f73-7401-4000-8000-000000000001`
- **RX Characteristic** (Phone → ESP32, `Write` & `WriteWithoutResponse`):
  `67686f73-7401-4000-8000-000000000002`
- **TX Characteristic** (ESP32 → Phone, `Notify`):
  `67686f73-7401-4000-8000-000000000003`

---

## 2. BLE Chunk Framing Layer

Because BLE ATT payloads can be as small as 20 bytes (default ATT MTU 23) or up to ~244 bytes (ATT MTU 247), GHOST frames every protocol message into 1 or more chunks:

- **Maximum reassembled message size**: `MAX_MSG_LEN = 1536` bytes.
- **Flags byte**:
  - Bit 0 (`0x01`): `START` — first chunk of a message
  - Bit 1 (`0x02`): `END` — final chunk of a message
  - A single-chunk message has `flags = 0x03`.
- **First chunk (`flags & 0x01 != 0`)** (minimum 4-byte header):
  ```
  [flags: u8] [seq: u8] [total_len: u16 LE] [payload...]
  ```
- **Continuation chunk (`flags & 0x01 == 0`)** (2-byte header):
  ```
  [flags: u8] [seq: u8] [payload...]
  ```
- `seq` starts at `0` on `START` and increments by `1` (mod 256) for each subsequent chunk.
- Receiver validates:
  - `total_len > 0` and `total_len <= MAX_MSG_LEN`
  - Monotonic `seq`
  - Accumulated bytes never exceed `total_len`, and exact match when `END` is set.
- Both sides zeroize chunk buffers after processing.

---

## 3. Cryptographic Primitives

- **Key Exchange**: X25519
- **Hash / HMAC / KDF**: SHA-256, HMAC-SHA256, HKDF-SHA256
- **AEAD**: ChaCha20-Poly1305 (12-byte nonce, 16-byte tag)

---

## 4. Pairing Flow (Physical Confirmation Required)

Pairing only succeeds when the ESP32-S3 is in **Pairing Mode** (unpaired on first boot, or user held `BOOT` for ≥ 3 seconds).

1. **Phone → ESP32** `0x20 PairHello` (33 bytes):
   `[0x20 | phone_ephem_pk(32)]`
2. **ESP32 → Phone** `0x21 PairReply` (33 bytes):
   `[0x21 | esp_ephem_pk(32)]`
3. **Both sides compute**:
   - `ecdh = X25519(my_ephem_sk, peer_ephem_pk)` (reject all-zero shared secret)
   - `pair_hash = SHA256("GHOST-PAIR-v1" || phone_ephem_pk || esp_ephem_pk)`
   - **6-digit SAS code**: `u32::from_be_bytes(pair_hash[0..4]) % 1_000_000` (formatted `000000`..`999999`)
   - `pending_pairing_key = HKDF-SHA256(ikm = ecdh, salt = pair_hash, info = "GHOST-PSK-v1")` (32 bytes)
4. **Physical confirmation**:
   - Mobile app displays the 6-digit SAS code.
   - User verifies the pairing request and presses the physical `BOOT` button (GPIO0) on the ESP32-S3.
   - ESP32 persists `pairing_key` to flash and sends **ESP32 → Phone** `0x22 PairComplete`:
     - `[0x22 | 0x00]` on confirmation
     - `[0x22 | 0x01]` on timeout or cancellation (and wipes `pending_pairing_key`)

---

## 5. Authenticated Session Handshake (Forward Secrecy + Mutual Auth)

Every BLE connection performs a fresh ephemeral X25519 handshake authenticated by `pairing_key`:

1. **Phone → ESP32** `0x01 ClientHello` (49 bytes):
   `[0x01 | c_pk(32) | c_nonce(16)]`
2. **ESP32 → Phone** `0x02 ServerHello` (81 bytes):
   `[0x02 | s_pk(32) | s_nonce(16) | server_auth(32)]`
   If ESP32 is unpaired, it responds with `0x04 AuthResult [0x04, 0x02]` (`NotPaired`).
3. **Key & Auth Derivation**:
   - `ecdh = X25519(sk, peer_pk)` (reject all-zero shared secret)
   - `transcript = SHA256("GHOST-v1" || c_pk || c_nonce || s_pk || s_nonce)`
   - `ikm = ecdh(32) || pairing_key(32)` (64 bytes)
   - `okm = HKDF-SHA256(ikm = ikm, salt = transcript, info = "GHOST-SESSION-v1")` (64 bytes)
     - `c2s_key = okm[0..32]`
     - `s2c_key = okm[32..64]`
   - `server_auth = HMAC-SHA256(key = pairing_key, msg = b"S" || transcript)`
   - `client_auth = HMAC-SHA256(key = pairing_key, msg = b"C" || transcript)`
4. Phone verifies `server_auth` in constant time, then sends **Phone → ESP32** `0x03 ClientAuth` (33 bytes):
   `[0x03 | client_auth(32)]`
5. ESP32 verifies `client_auth` in constant time, activates session keys, and replies **ESP32 → Phone** `0x04 AuthResult` (2 bytes):
   - `[0x04 | 0x00]` = `Ok`
   - `[0x04 | 0x01]` = `AuthFailed`
   - `[0x04 | 0x02]` = `NotPaired`

---

## 6. Encrypted Transport Frames

- `0x10 ClientData` (direction = `0x01`, encrypted with `c2s_key`)
- `0x11 ServerData` (direction = `0x02`, encrypted with `s2c_key`)

Wire format:
```
[msg_type: u8] [counter: u64 LE] [ciphertext || poly1305_tag(16)]
```
- **Nonce (12 bytes)**: `[direction(1), 0x00, 0x00, 0x00, counter_u64_le(8)]`
- **AAD (9 bytes)**: `[msg_type(1), counter_u64_le(8)]`
- **Replay Protection**: Counters start at `1` and must be strictly monotonic (`counter > last_rx_counter`).
- All session keys are wrapped in `ZeroizeOnDrop` and wiped immediately on disconnect.

---

## 7. Encrypted Application Commands

### Phone → ESP32 (inside `0x10 ClientData`)
- `0x01 TYPE_KEYSTROKES`:
  ```
  [0x01] [delay_ms: u8] [count: u16 LE] [(modifier: u8, keycode: u8) * count]
  ```
  - Maximum `count`: `512` entries.
  - Special pause entry: `modifier == 0xFF` instructs the firmware to sleep `(keycode as u32) * 10` ms (e.g. `(0xFF, 20)` = 200 ms delay between username `Tab` and password).
- `0x02 PING`:
  `[0x02]`
- `0x03 ABORT`:
  `[0x03]` — aborts any currently playing keystroke sequence.
- `0x04 SET_LED_CONFIG`:
  ```
  [0x04] [mode: u8] [brightness: u8] [rgb_idle_usb(3)] [rgb_idle_no_usb(3)] [rgb_connected(3)] [rgb_typing(3)] [rgb_pairing(3)] [rgb_error(3)]
  ```
  - `mode`: `0x00` Normal, `0x01` ActivityOnly (off when idle/connected), `0x02` Off/Stealth (off except physical BOOT pairing confirmation).
  - `brightness`: `5..=100`.
  - Saved persistently to ESP32-S3 flash.
- `0x05 GET_LED_CONFIG`:
  `[0x05]` — returns `0x82 RSP_LED_CONFIG`.
- `0x06 MOUSE_REPORT`:
  ```
  [0x06] [buttons: u8] [dx: i8] [dy: i8] [wheel: i8] [pan: i8]
  ```
  - `buttons` bitmask: bit `0` = Left, bit `1` = Right, bit `2` = Middle.
  - Fire-and-forget (does not emit an ACK response, keeping touchpad latency low).
- `0x07 CONSUMER_KEY`:
  ```
  [0x07] [usage_id: u16 LE]
  ```
  - Standard USB HID Consumer Page (`0x0C`) usage ID (e.g. `0x00CD` Play/Pause, `0x00E9` Volume Up, `0x00EA` Volume Down, `0x00E2` Mute, `0x00B5` Next, `0x00B6` Prev).
- `0x08 SET_JIGGLER`:
  ```
  [0x08] [enabled: u8] [interval_secs: u8]
  ```
  - `enabled`: `0x00` off, `0x01` active (`±1 px` relative mouse micro-jiggle every `interval_secs`, clamped `5..=255`).
- `0x09 GET_JIGGLER`:
  `[0x09]` — returns `0x83 RSP_JIGGLER_STATE`.
- `0x0A FIDO_RESPONSE`:
  `[0x0A] [decision: u8 (0=Denied, 1=ApprovedUp, 2=ApprovedUv)]` — approves or denies pending FIDO2 User Presence / User Verification check.
- `0x0B SET_DRIVE_MODE`:
  `[0x0B] [mode: u8 (0=Off, 1=Internal, 2=DirectWifi)] [disk_size_mb: u16 LE]` — switches USB Mass Storage drive mode and returns `0x85 RSP_DRIVE_STATE`.
- `0x0C GET_DRIVE_STATE`:
  `[0x0C]` — returns `0x85 RSP_DRIVE_STATE`.
- `0x0D STORAGE_READ_SECTOR`:
  `[0x0D] [lba: u32 LE]` — reads one 512-byte sector from Internal Flash FAT12 disk (`0x86 RSP_SECTOR_DATA`).
- `0x0E STORAGE_WRITE_SECTOR`:
  `[0x0E] [lba: u32 LE] [data(512)]` — writes one 512-byte sector to Internal Flash disk (`0x81 ACK`).
- `0x0F STORAGE_FORMAT`:
  `[0x0F]` — formats the 1.25 MB Internal Flash disk to clean FAT12 (`0x81 ACK`).
- `0x10 FIDO_LIST_INFO`:
  `[0x10]` — returns `0x87 RSP_FIDO_INFO`.
- `0x11 SET_MOUSE_ENABLED`:
  `[0x11] [enabled: u8]` — enables or disables the dynamic USB HID Mouse interface on demand (`0x81 ACK`).
- `0x12 FIDO_READ_CRED`:
  `[0x12] [slot: u8]` — reads a resident passkey slot (`0x88 RSP_FIDO_CRED`).
- `0x13 FIDO_LIST_SLOTS`:
  `[0x13]` — lists occupied resident passkey slots (`0x89 RSP_FIDO_SLOTS`).
- `0x14 FIDO_DELETE_CRED`:
  `[0x14] [slot: u8]` — deletes a single resident passkey slot (`0x81 ACK`).
- `0x15 FIDO_EXPORT_STATE`:
  `[0x15]` — exports FIDO2 master secret & sign counter (`0x8A RSP_FIDO_STATE`).
- `0x16 FIDO_IMPORT_STATE`:
  `[0x16] [master_secret(32)] [sign_counter: u32 LE] [clear_creds: u8]` (`0x81 ACK`).
- `0x17 FIDO_IMPORT_CRED`:
  `[0x17] [rp_id_hash(32)] [cred_nonce(16)] [u_len] [user_id...] [r_len] [rp_id...] [n_len] [user_name...]` (`0x81 ACK`).
- `0x18 RESET_DONGLE`:
  `[0x18] [flags: u8]` — selective reset (`0x01` Pairing, `0x02` LED, `0x04` FIDO2, `0x08` Internal Storage).
- `0x19 FIDO_SET_PIN` *(v1.6)*:
  `[0x19] [pin_len: u8] [pin_utf8...]` — `pin_len == 0` clears PIN, `4..=63` sets/changes CTAP2 Client PIN (`0x81 ACK`).
- `0x1A FIDO_SET_UV_CONFIG` *(v1.6)*:
  `[0x1A] [biometric_uv_enabled: u8]` — toggles phone biometric FIDO2 User Verification (`0x81 ACK`).
- `0x1B OTA_INFO` *(v1.6)*:
  `[0x1B]` — queries active OTA slot, board ID, max slot size, and firmware version (`0x8B RSP_OTA_INFO`).
- `0x1C OTA_BEGIN` *(v1.6)*:
  `[0x1C] [total_size: u32 LE] [sha256(32)]` — starts dual-slot BLE OTA firmware session (`0x81 ACK`).
- `0x1D OTA_CHUNK` *(v1.6)*:
  `[0x1D] [offset: u32 LE] [data(1..=512)]` — writes sequential firmware chunk into 4 KB buffered flash pages (`0x81 ACK`).
- `0x1E OTA_FINISH` *(v1.6)*:
  `[0x1E]` — flushes trailing page, verifies full-image SHA-256 in flash, activates next OTA slot, ACKs, and reboots (`0x81 ACK`).
- `0x1F OTA_ABORT` *(v1.6)*:
  `[0x1F]` — cancels in-progress OTA session (`0x81 ACK`).

### ESP32 → Phone (inside `0x11 ServerData`)
- `0x81 ACK`:
  ```
  [0x81] [cmd_type: u8] [status: u8] [usb_ready: u8] [fw_major: u8] [fw_minor: u8]
  ```
  - `status`: `0x00` OK, `0x01` Busy, `0x02` UsbNotReady, `0x03` Aborted, `0x04` InvalidCommand
  - `usb_ready`: `0x01` if USB HID interface is configured and active, `0x00` otherwise.
- `0x82 RSP_LED_CONFIG`:
  `[0x82] [20-byte LedConfig payload]`
- `0x83 RSP_JIGGLER_STATE`:
  `[0x83] [enabled: u8] [interval_secs: u8]`
- `0x84 EVT_FIDO_PROMPT`:
  `[0x84] [action: u8 (1=MakeCred, 2=GetAssertion, 3=Reset, 4=Dismiss)] [rp_len: u8] [rp_utf8...] [user_len: u8] [user_utf8...] [uv_required: u8 (optional)]`
- `0x85 RSP_DRIVE_STATE`:
  `[0x85] [mode: u8] [mounted: u8] [wifi_ready: u8] [disk_sectors: u32 LE] [ssid_len: u8] [ssid...] [pass_len: u8] [pass...] [token(16)]`
- `0x86 RSP_SECTOR_DATA`:
  `[0x86] [lba: u32 LE] [data(512)]`
- `0x87 RSP_FIDO_INFO`:
  `[0x87] [resident_count: u8] [max_resident: u8] [sign_counter: u32 LE] [pin_set: u8 (v1.6)] [pin_retries: u8 (v1.6)] [biometric_uv_enabled: u8 (v1.6)]`
- `0x88 RSP_FIDO_CRED`:
  `[0x88] [slot: u8] [valid: u8] ...`
- `0x89 RSP_FIDO_SLOTS`:
  `[0x89] [max_slots: u8] [count: u8] [slot_indices...]`
- `0x8A RSP_FIDO_STATE`:
  `[0x8A] [master_secret(32)] [sign_counter: u32 LE]`
- `0x8B RSP_OTA_INFO` *(v1.6)*:
  `[0x8B] [ota_supported: u8] [active_slot: u8] [board_id: u8] [max_slot_size: u32 LE] [fw_major: u8] [fw_minor: u8]`
- `0x8F ERROR`:
  `[0x8F] [error_code: u8]`
