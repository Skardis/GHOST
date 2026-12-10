# GHOST — Gateway HID Over Secure Tunnel

**GHOST** je projekt hardwarové „klíčenky“ na bázi **ESP32-S3** (napsané v `no_std` Rustu) a multiplatformní mobilní aplikace (**Flutter** pro Android i iOS).

Po zapojení do libovolného PC, telefonu nebo tabletu se ESP32-S3 chová jako **standardní USB HID klávesnice** a přes **end-to-end šifrovaný Bluetooth Low Energy (BLE) tunel** napíše heslo odeslané z telefonu.

---

## Bezpečnostní architektura

- **ESP32-S3 nikdy neukládá žádná hesla.** Pokud ti dongle někdo ukradne nebo ztratíš, ze SPI flash paměti nezjistí žádné heslo ani údaje z trezoru.
- Jediný trvalý údaj ve flash paměti ESP32-S3 (`0x3F0000`) je 32bajtový párovací klíč (`pairing_key`) vytvořený při párování.
- **Párování vyžaduje fyzické potvrzení:** nový telefon nelze spárovat na dálku — po zadání párování je nutné na ESP32-S3 fyzicky stisknout tlačítko **BOOT** (GPIO0) a v aplikaci zkontrolovat 6místný **SAS** kód.
- **Forward-secret E2E šifrování:** každé BLE připojení provádí čerstvou X25519 výměnu klíčů, vzájemnou autentizaci (`HMAC-SHA256`) pomocí `pairing_key`, a všechny příkazy jsou šifrované pomocí **ChaCha20-Poly1305** s ochranou proti replay útokům (striktně rostoucí 64bitové čítače).
- Po napsání hesla (nebo při přerušení / odpojení) ESP32-S3 okamžitě vynuluje (`zeroize`) všechny klíče i buffery kláves v RAM.

---

## Proč nelze automaticky detekovat rozložení klávesnice PC

Standardní protokol **USB HID Keyboard** je jednosměrný vzhledem k rozložení (OS pouze hlásí LED indikátory Num/Caps/Scroll Lock). Klávesnice posílá fyzické *scancody* kláves (např. `0x1E` = klávesa vedle Esc), a teprve operační systém na cílovém PC rozhoduje, zda z `0x1E` vznikne `1` (US), `+` (CZ), nebo `&` (FR).

GHOST to řeší čistě v mobilní aplikaci před zašifrováním:
- V aplikaci jedním klepnutím přepínáš cílové rozložení: **US QWERTY**, **CZ QWERTZ**, nebo **CZ QWERTY**.
- Aplikace přeloží heslo (včetně české diakritiky, `Shift` číslic na CZ a `AltGr` znaků jako `@ # $ { } [ ] \ |`) na přesné USB HID scancody pro dané rozložení.
- Pokud by heslo obsahovalo znak, který na zvoleném rozložení nejde napsat (např. `€` na US), aplikace tě předem upozorní.

---

## Struktura projektu

- [`crates/ghost-proto`](crates/ghost-proto) — sdílená `no_std` Rust knihovna protokolu GHOST v1 (chunking, X25519, HKDF, ChaCha20-Poly1305, kodek příkazů) + testy.
- [`firmware`](firmware) — firmware pro ESP32-S3 (`esp-hal` + `esp-rtos`/Embassy + `esp-radio` + `trouble-host` BLE + `embassy-usb` HID klávesnice).
- [`app`](app) — multiplatformní Flutter aplikace (Android + iOS) s podporou standalone režimu i volitelného přímého napojení na **Bitwarden / self-hosted Vaultwarden**.
- [`docs/PROTOCOL.md`](docs/PROTOCOL.md) — kompletní specifikace protokolu GHOST v1.

---

## Hardware & zapojení portů

### 1. ESP32-S3-DevKitC-1 (výchozí feature `board-devkit`)
Na běžném ESP32-S3 DevKitu jsou **dva USB-C porty**:
- **UART port** (USB-UART převodník): slouží k **flashování a čtení logů** (`espflash flash --monitor`).
- **USB port** (nativní USB OTG na `GPIO19 = D-`, `GPIO20 = D+`): slouží jako **USB HID klávesnice** pro cílové PC!
- RGB stavová LED (WS2812B): `GPIO48`.

### 2. Waveshare ESP32-S3-Zero (feature `board-s3-zero`)
Až dorazí kompaktní **ESP32-S3-Zero**:
- Má jediný USB-C port přímo na nativních pinech `GPIO19`/`GPIO20`.
- Při flashování podrž `BOOT` + připoj do USB (nebo použij bootloader režim), poté po restartu funguje přímo jako USB HID klávesnice.
- RGB stavová LED (WS2812B): `GPIO21`.

### Význam stavové RGB LED a tlačítka BOOT (GPIO0)
- **Pomalé fialové dýchání:** ESP32 není spárovaný (čeká na první párování).
- **Rychlé modré blikání:** aktivní párovací režim / čeká na stisk **BOOT** pro potvrzení SAS.
- **Tlumená azurová:** spárováno, USB HID port není připojený k PC (nebo čeká na enumeraci).
- **Tlumená zelená:** spárováno, USB HID klávesnice je připravena.
- **Jasně zelená:** připojen a autentizován telefon přes BLE.
- **Oranžové blikání:** probíhá psaní hesla do PC.
- **Červené blikání:** chyba autentizace / neplatný rámec.

Ovládání tlačítkem **BOOT** (`GPIO0`):
- **Krátký stisk** během párování: potvrdí párování a uloží `pairing_key` do flash.
- **Podržení ≥ 3 sekundy:** zapne párovací režim na 60 sekund (pro spárování nového telefonu).
- **Podržení ≥ 10 sekund:** tovární reset (smaže `pairing_key` z flash).

---

## Sestavení a nahrání

### 1. Test protokolu (`ghost-proto`)
```bash
cd crates/ghost-proto
cargo test
```

### 2. Sestavení a flashnutí firmwaru (`firmware`)
Načti prostředí pro ESP toolchain (`~/export-esp.sh`):

```bash
source ~/export-esp.sh
cd firmware

# Pro ESP32-S3 DevKitC-1 (výchozí):
cargo +esp build --release
espflash flash --monitor target/xtensa-esp32s3-none-elf/release/ghost-firmware

# Až přejdeš na ESP32-S3-Zero:
cargo +esp build --release --no-default-features --features board-s3-zero
espflash flash --monitor target/xtensa-esp32s3-none-elf/release/ghost-firmware
```

> **Poznámka pro DevKitC-1:** Flashuj přes port **UART** (aby šly i logy) a po nahrání zapoj kabel (nebo druhý kabel) do portu **USB** směrem do cílového PC.

### 3. Mobilní aplikace (`app`)
Na stroji s nainstalovaným Flutter SDK (a Android SDK / Xcode pro iOS):

```bash
cd app
flutter pub get
flutter test
```

Pro vytvoření nativních build souborů (`android/` gradle wrapper, `ios/` Runner projekt) při zachování připraveného `AndroidManifest.xml` a `Info.plist` spusť jednou:
```bash
flutter create --project-name ghost_app --org dev.ghost .
flutter build apk --release   # Android
# nebo na macOS:
flutter build ios --release   # iOS
```

---

## Volitelné napojení na Bitwarden / Vaultwarden (Raspberry Pi)

V záložce **Settings** lze přepínačem **Enable Vault tab** zapnout nebo úplně vypnout záložku **Vault**:
- **Když je vypnutý (výchozí stav):** aplikace má jen čisté záložky **Send**, **Devices**, **Settings**. Heslo můžeš napsat ručně, vložit, nebo použít systémový **Bitwarden Autofill** přímo v poli hesla na záložce **Send**.
- **Když je zapnutý:** zobrazí se záložka **Vault**, která umí přímo komunikovat s **Bitwarden Cloud** (`vault.bitwarden.com` / `vault.bitwarden.eu`) i s vlastním **Vaultwardenem na Raspberry Pi**:
  1. Do **Server URL** zadej adresu svého Raspberry Pi (např. `https://vault.mojedomena.cz` nebo přes Tailscale `https://rpi.tailnet.ts.net`).
  2. Pokud máš na lokální síti self-signed TLS certifikát, můžeš zapnout **Allow self-signed HTTPS certificate** (jinak vždy preferuj platný HTTPS certifikát přes Tailscale / Caddy / Let's Encrypt).
  3. Podporuje jak `PBKDF2-SHA256`, tak `Argon2id` KDF i 2FA (TOTP autentikátor).
  4. Dešifrovaný trezor zůstává pouze v paměti RAM aplikace (tlačítkem zámku jej okamžitě smažeš z RAM).
