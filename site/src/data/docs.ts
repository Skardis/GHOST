import type { Lang } from './i18n';

export interface DocSection {
  slug: string;
  group: 'start' | 'build' | 'software' | 'advanced' | 'legal';
  title: Record<Lang, string>;
  summary: Record<Lang, string>;
  keywords: string;
  html: Record<Lang, string>;
}

export const DOC_GROUPS: Record<DocSection['group'], Record<Lang, string>> = {
  start: { en: 'Getting Started', cz: 'Začínáme' },
  build: { en: 'Hardware & 3D Case', cz: 'Hardware a 3D krabička' },
  software: { en: 'Firmware & Mobile App', cz: 'Firmware a aplikace' },
  advanced: { en: 'GHOST Link & Modding', cz: 'GHOST Link a úpravy' },
  legal: { en: 'Legal & Privacy', cz: 'Právní informace' },
};

export const DOC_SECTIONS: DocSection[] = [
  {
    slug: 'overview',
    group: 'start',
    title: {
      en: 'Architecture & Security Model',
      cz: 'Architektura a bezpečnostní model',
    },
    summary: {
      en: 'How the phone, ESP32-S3 dongle, USB HID interfaces, and optional GHOST Link relay fit together.',
      cz: 'Jak spolu komunikuje telefon, dongle ESP32-S3, USB HID rozhraní a volitelný GHOST Link relay.',
    },
    keywords: 'architecture overview ble crypto ecdh aes fido2 usb hid',
    html: {
      en: `
        <p>GHOST (<strong>Gateway HID Over Secure Tunnel</strong>) turns an inexpensive ESP32-S3 board into a pocket-sized USB composite device controlled wirelessly over Bluetooth Low Energy from your phone.</p>
        <div class="doc-grid-3">
          <div class="doc-card"><h4>Phone App (Flutter)</h4><p>Stores encrypted presets, Bitwarden/Vaultwarden access, XKB keyboard maps, FIDO2 approval UI, and sends authenticated commands over BLE.</p></div>
          <div class="doc-card"><h4>ESP32-S3 Dongle (Rust)</h4><p>No-std Embassy firmware exposing USB Boot Keyboard, Mouse + 12x Hi-Res Scroll + Media, FIDO2/CTAPHID, and optional FAT12/32 USB Mass Storage.</p></div>
          <div class="doc-card"><h4>GHOST Link (Optional)</h4><p>Log a friend into a shared account (Netflix, HBO, etc.) or help remotely without revealing your password. End-to-end encrypted via Cloudflare Worker or self-hosted Rust relay.</p></div>
        </div>
        <h3>Security guarantees</h3>
        <ul>
          <li><strong>No drivers on the target PC:</strong> Works in BIOS, Windows lock screen, Linux TTY, macOS, and locked-down corporate machines.</li>
          <li><strong>Per-device mutual authentication:</strong> Pairing derives a shared secret using ECDH (P-256) and verifies a 6-digit SAS code against MITM attacks.</li>
          <li><strong>Session encryption:</strong> All BLE commands (keystrokes, mouse reports, OTA chunks, FIDO2 backups) are encrypted and authenticated with monotonic counters to block replay attacks.</li>
          <li><strong>No keystroke logging:</strong> Firmware crash logs (<code>CRASH.TXT</code>) record only panic metadata, boot count, and module state, never typed text or passkeys.</li>
        </ul>
      `,
      cz: `
        <p>GHOST (<strong>Gateway HID Over Secure Tunnel</strong>) promění levnou desku ESP32-S3 v kapesní kompozitní USB zařízení ovládané bezdrátově přes Bluetooth LE z mobilu.</p>
        <div class="doc-grid-3">
          <div class="doc-card"><h4>Mobilní apka (Flutter)</h4><p>Uchovává šifrované presety, napojení na Bitwarden/Vaultwarden, XKB mapy klávesnic, schvalování FIDO2 a posílá šifrované příkazy přes BLE.</p></div>
          <div class="doc-card"><h4>ESP32-S3 dongle (Rust)</h4><p>Firmware v Rustu (Embassy) vystavuje USB klávesnici, myš s 12x high-res scrollem a médii, FIDO2/CTAPHID a volitelnou FAT12/32 flashku.</p></div>
          <div class="doc-card"><h4>GHOST Link (volitelný)</h4><p>Přihlas kamaráda do sdíleného účtu (Netflix, HBO apod.) nebo mu pomoz na dálku, aniž bys mu řekl heslo. End-to-end šifrované přes Cloudflare Worker nebo vlastní Rust server.</p></div>
        </div>
        <h3>Bezpečnostní záruky</h3>
        <ul>
          <li><strong>Žádné drivery v cílovém PC:</strong> Funguje v BIOSu, na zamykací obrazovce Windows, v Linux TTY i na macOS.</li>
          <li><strong>Vzájemná autentizace:</strong> Párování vygeneruje per-device klíč pomocí ECDH (P-256) a ověřuje 6místný SAS kód proti MITM útoku.</li>
          <li><strong>Šifrování relace:</strong> Všechny BLE příkazy (úhozy, myš, OTA chunky, FIDO2 zálohy) jsou šifrované a chráněné proti replay útokům.</li>
          <li><strong>Žádné logování textu:</strong> Diagnostika pádů (<code>CRASH.TXT</code>) ukládá jen metadata o restartu a stavu modulů, nikdy hesla ani psaný text.</li>
        </ul>
      `,
    },
  },
  {
    slug: 'hardware',
    group: 'build',
    title: {
      en: 'Hardware BOM & 3D Case Assembly',
      cz: 'Seznam dílů (BOM) a stavba 3D krabičky',
    },
    summary: {
      en: 'Exact caliper dimensions, STL/OpenSCAD downloads, print settings, and coupler retention tips.',
      cz: 'Přesné rozměry, soubory STL/OpenSCAD ke stažení, nastavení tisku a tipy proti vysunutí redukce.',
    },
    keywords: 'bom hardware esp32-s3-zero devkit dltech010 usb-c stl openscad 3d print case screws',
    html: {
      en: `
        <div class="doc-downloads">
          <a class="btn btn-primary" href="/downloads/ghost-case.stl" download>Download ghost-case.stl</a>
          <a class="btn btn-ghost" href="/downloads/ghost-case.scad" download>Download ghost-case.scad</a>
        </div>
        <h3>Bill of Materials (~€10 total)</h3>
        <table>
          <thead><tr><th>Part</th><th>Specification</th><th>Notes</th></tr></thead>
          <tbody>
            <tr><td><strong>MCU Board</strong></td><td>Waveshare ESP32-S3-Zero</td><td>4 MB Flash, native USB-FS OTG, WS2812 RGB, BOOT &amp; RST</td></tr>
            <tr><td><strong>USB-C Coupler</strong></td><td>DLTech010 (Male-to-Male)</td><td>10.75 x 19.00 x 6.20 mm body, 6.72 mm exposed plugs</td></tr>
            <tr><td><strong>Enclosure</strong></td><td>3D-printed <code>ghost-case.stl</code></td><td>PETG recommended (0.2 mm layer, 3 perimeters, no supports)</td></tr>
            <tr><td><strong>Fasteners</strong></td><td>4x M2 x 8 mm screws</td><td>Self-tapping default (<code>use_heatset_inserts = false</code>)</td></tr>
          </tbody>
        </table>
        <h3>Calibrated Dimensions (mm)</h3>
        <table>
          <thead><tr><th>Feature</th><th>Measurement</th></tr></thead>
          <tbody>
            <tr><td>ESP32-S3-Zero PCB / total height</td><td>17.97 x 23.82 mm, PCB 1.45 mm, total 4.75 mm</td></tr>
            <tr><td>USB-C centerline height</td><td>3.10 mm above PCB bottom (coaxial with coupler)</td></tr>
            <tr><td>Total mated internal length</td><td>46.03 mm (rear edge to coupler front face)</td></tr>
            <tr><td>Lid holes (from ESP rear edge)</td><td>Y = 15.45 mm, BOOT X = -4.09, LED X = +0.87, RST X = +4.82</td></tr>
          </tbody>
        </table>
        <div class="doc-callout warn">
          <strong>Preventing coupler pull-out in tight USB-C ports:</strong> Because <code>front_wall = 0.0 mm</code> keeps the metal plug flush for recessed laptops, use either <strong>a thin 0.5-0.8 mm double-sided foam/silicone tape strip on top of the coupler</strong> (set <code>enable_crush_ribs = false</code>) or a <strong>tiny drop of removable B-7000 adhesive on the coupler sides</strong> (keep <code>enable_crush_ribs = true</code>).
        </div>
      `,
      cz: `
        <div class="doc-downloads">
          <a class="btn btn-primary" href="/downloads/ghost-case.stl" download>Stáhnout ghost-case.stl</a>
          <a class="btn btn-ghost" href="/downloads/ghost-case.scad" download>Stáhnout ghost-case.scad</a>
        </div>
        <h3>Seznam dílů (cca 250 Kč celkem)</h3>
        <table>
          <thead><tr><th>Díl</th><th>Specifikace</th><th>Poznámka</th></tr></thead>
          <tbody>
            <tr><td><strong>Deska MCU</strong></td><td>Waveshare ESP32-S3-Zero</td><td>4 MB Flash, nativní USB-FS OTG, WS2812 RGB, BOOT &amp; RST</td></tr>
            <tr><td><strong>USB-C redukce</strong></td><td>DLTech010 (samec-samec)</td><td>Tělo 10,75 x 19,00 x 6,20 mm, konektory 6,72 mm</td></tr>
            <tr><td><strong>Krabička</strong></td><td>3D tisk <code>ghost-case.stl</code></td><td>Doporučeno PETG (vrstva 0,2 mm, 3 perimetry, bez podpor)</td></tr>
            <tr><td><strong>Šroubky</strong></td><td>4x M2 x 8 mm</td><td>Výchozí samořezné (<code>use_heatset_inserts = false</code>)</td></tr>
          </tbody>
        </table>
        <h3>Odměřené rozměry (mm)</h3>
        <table>
          <thead><tr><th>Parametr</th><th>Hodnota</th></tr></thead>
          <tbody>
            <tr><td>ESP32-S3-Zero deska / celková výška</td><td>17,97 x 23,82 mm, PCB 1,45 mm, celkem 4,75 mm</td></tr>
            <tr><td>Osa USB-C portu</td><td>3,10 mm nad spodkem PCB (souosé s redukcí)</td></tr>
            <tr><td>Celková vnitřní délka sestavy</td><td>46,03 mm (zadní hrana po čelo redukce)</td></tr>
            <tr><td>Otvory ve víku (od zadní hrany ESP)</td><td>Y = 15,45 mm, BOOT X = -4,09, LED X = +0,87, RST X = +4,82</td></tr>
          </tbody>
        </table>
        <div class="doc-callout warn">
          <strong>Proti vytažení redukce z těsného portu:</strong> Protože čelo nemá přední zarážku (<code>front_wall = 0.0 mm</code>), aby konektor dosáhl i do zapuštěných notebookových portů, doporučujeme buď <strong>proužek 0,5-0,8 mm oboustranné pěnové pásky shora mezi redukci a víko</strong> (<code>enable_crush_ribs = false</code>), nebo <strong>kapku rozebíratelného lepidla B-7000 na boky redukce</strong> (ponechat <code>enable_crush_ribs = true</code>).
        </div>
      `,
    },
  },
  {
    slug: 'flashing',
    group: 'software',
    title: {
      en: 'Flashing Firmware & Dual-Slot BLE OTA',
      cz: 'Flashování firmwaru a BLE OTA aktualizace',
    },
    summary: {
      en: 'First-time USB flash with partitions.csv and wireless SHA-256-verified updates from GitHub Releases.',
      cz: 'První nahrání přes USB s partitions.csv a bezdrátové aktualizace z GitHub Releases.',
    },
    keywords: 'flash espflash usb boot dfu ota partitions.csv s3-zero devkit sha256',
    html: {
      en: `
        <h3>1. First-time USB flash (sets up dual-slot OTA table)</h3>
        <p>Hold the <strong>BOOT</strong> button while plugging the ESP32-S3 into your PC to enter ROM download mode, then flash the release binary matching your board (or build from source):</p>
        <pre><code># Build &amp; flash ESP32-S3-Zero from source (requires espup toolchain)
source ~/export-esp.sh
cd firmware
cargo espflash flash --release --no-default-features --features board-s3-zero \\
  --partition-table partitions.csv

# Or for ESP32-S3-DevKitC-1
cargo espflash flash --release --no-default-features --features board-devkit \\
  --partition-table partitions.csv</code></pre>
        <h3>2. Wireless BLE OTA updates</h3>
        <p>After the initial USB flash, you never need to open the case again. Open <strong>Settings &gt; Updates &gt; Firmware Update (OTA)</strong> in the GHOST app:</p>
        <ul>
          <li>The app detects your board ID (<code>ESP32-S3-Zero</code> or <code>ESP32-S3-DevKit</code>) and checks GitHub Releases automatically.</li>
          <li>Downloaded binaries are cached locally and verified against <code>SHA256SUMS.txt</code> before flashing.</li>
          <li>Images write to the inactive OTA slot (<code>ota_0</code> / <code>ota_1</code>). After the dongle verifies the SHA-256 hash, it reboots into the new slot and the app automatically reconnects to verify the installed version.</li>
        </ul>
        <div class="doc-callout">
          <strong>Forks &amp; private repos:</strong> Configure your own <code>owner/repo</code> and optional fine-grained read-only PAT under <strong>Settings &gt; Updates &gt; GitHub Repository</strong>.
        </div>
      `,
      cz: `
        <h3>1. První nahrání přes USB (vytvoří dual-slot OTA tabulku)</h3>
        <p>Podrž tlačítko <strong>BOOT</strong> při zasunutí ESP32-S3 do PC pro vstup do bootloaderu a nahraj binárku pro svoji desku (nebo zkompiluj ze zdrojáků):</p>
        <pre><code># Build &amp; flash pro ESP32-S3-Zero
source ~/export-esp.sh
cd firmware
cargo espflash flash --release --no-default-features --features board-s3-zero \\
  --partition-table partitions.csv

# Nebo pro ESP32-S3-DevKitC-1
cargo espflash flash --release --no-default-features --features board-devkit \\
  --partition-table partitions.csv</code></pre>
        <h3>2. Bezdrátové BLE OTA aktualizace</h3>
        <p>Po prvním nahrání už krabičku nemusíš otevírat. V aplikaci jdi do <strong>Settings &gt; Updates &gt; Firmware Update (OTA)</strong>:</p>
        <ul>
          <li>Aplikace pozná typ desky (<code>ESP32-S3-Zero</code> nebo <code>ESP32-S3-DevKit</code>) a sama zkontroluje GitHub Releases.</li>
          <li>Stažený soubor se uloží do cache a před nahráním ověří přes <code>SHA256SUMS.txt</code>.</li>
          <li>Firmware se zapíše do neaktivního OTA slotu (<code>ota_0</code> / <code>ota_1</code>), dongle zkontroluje SHA-256, restartuje se a aplikace se sama znovu připojí pro ověření nové verze.</li>
        </ul>
        <div class="doc-callout">
          <strong>Vlastní fork / private repo:</strong> Pod <strong>Settings &gt; Updates &gt; GitHub Repository</strong> můžeš přepnout vlastní <code>owner/repo</code> i read-only PAT token.
        </div>
      `,
    },
  },
  {
    slug: 'app-guide',
    group: 'software',
    title: {
      en: 'Mobile App Features Guide',
      cz: 'Průvodce funkcemi mobilní aplikace',
    },
    summary: {
      en: 'Batch & Live Keyboard, 12x Hi-Res Touchpad, Media Remote, FIDO2, Storage, Diagnostics & Experimental Proximity.',
      cz: 'Batch & Live klávesnice, 12x Hi-Res Touchpad, Media ovladač, FIDO2, úložiště, diagnostika a experimentální Proximity.',
    },
    keywords: 'app guide live keyboard touchpad hybrid mouse high-res scroll media remote fido2 presets widget storage crash.txt proximity',
    html: {
      en: `
        <h3>Type tab: Batch &amp; Live Keyboard</h3>
        <ul>
          <li><strong>Batch mode:</strong> Paste secrets, use OS Autofill, or trigger <em>Share &gt; Type via GHOST</em>. Text is sent only when you press <strong>Type</strong> and cleared right after.</li>
          <li><strong>Live mode:</strong> Every keystroke streams immediately to the PC with tri-state sticky modifiers (<code>Ctrl</code>, <code>Alt</code>, <code>Win</code>, <code>Shift</code>: tap once to latch, twice to lock), navigation keys, arrows, and <code>F1-F12</code>.</li>
          <li><strong>Quick Presets:</strong> Build multi-step encrypted sequences (text, secret, special key, pause) and pin them to 4x4, 4x2, or 2x2 Android home widgets.</li>
        </ul>
        <h3>Touchpad, Hybrid &amp; Mouse + 12x Hi-Res Scroll</h3>
        <ul>
          <li>Three modes: <strong>Touchpad</strong> (gestures + drag-lock), <strong>Hybrid</strong> (gestures + physical Left/Scroll/Right strip), and <strong>Mouse</strong> (classic buttons + wheel strip).</li>
          <li><strong>12x USB HID High-Resolution Wheel (v0.3.2+):</strong> Smooth pixel-level micro-scrolling on Windows &amp; Linux, paired with 500 Hz dongle interpolation and optional <strong>Kinetic scroll (momentum)</strong>.</li>
          <li><strong>Mouse Jiggler:</strong> Subtle 1 px movement every 5-120 s to prevent corporate screensavers.</li>
        </ul>
        <h3>Media &amp; Presenter Remote</h3>
        <p>Icon-only <strong>System</strong> volume, transport with hold-to-seek arrows (<code>←</code> / <code>→</code>), active <strong>Player</strong> controls (<code>↓</code>, <code>M</code> mute, <code>↑</code>, <code>Space</code>, <code>F</code> fullscreen, <code>C</code> subtitles), and display brightness (<code>-/+</code>). Presenter tab includes stopwatch, large Next/Prev buttons, <code>F5</code>, <code>B</code> (black screen), and <code>Esc</code>.</p>
        <h3>Security Key (FIDO2), Storage &amp; Diagnostics</h3>
        <ul>
          <li><strong>FIDO2 / Passkeys:</strong> Up to 50 resident credentials stored on the dongle with phone biometric approval and passphrase-encrypted backup/restore.</li>
          <li><strong>Internal USB Storage:</strong> Expose a 64-256 MB virtual FAT12/32 drive over USB managed via direct phone Wi-Fi SoftAP (plus automatic <code>CRASH.TXT</code> crash log if the firmware ever panics).</li>
          <li><strong>Experimental Proximity Auto-Lock:</strong> Hidden under <strong>Settings &gt; Security &gt; Experimental features</strong> (off by default). Uses calibrated BLE RSSI hysteresis and armed-only unlock via Android Foreground Service.</li>
        </ul>
      `,
      cz: `
        <h3>Záložka Type: Batch a Live klávesnice</h3>
        <ul>
          <li><strong>Batch režim:</strong> Vlož heslo, použij Autofill nebo systémové <em>Sdílet &gt; Type via GHOST</em>. Text se odešle až po kliknutí na <strong>Type</strong> a pak se smaže z pole.</li>
          <li><strong>Live režim:</strong> Každý stisk jde okamžitě do PC. Podporuje sticky modifikátory (<code>Ctrl</code>, <code>Alt</code>, <code>Win</code>, <code>Shift</code>: 1x tap latch, 2x lock), navigační klávesy, šipky i <code>F1-F12</code>.</li>
          <li><strong>Quick Presety:</strong> Sestav šifrovaná makra (text, heslo, speciální klávesa, pauza) a připni je na 4x4, 4x2 nebo 2x2 widget na plochu Androidu.</li>
        </ul>
        <h3>Touchpad, Hybrid a Mouse + 12x Hi-Res Scroll</h3>
        <ul>
          <li>Tři režimy: <strong>Touchpad</strong> (gesta + double-tap drag), <strong>Hybrid</strong> (gesta + tlačítka a scroll pásek) a <strong>Mouse</strong> (klasická tlačítka + kolečko).</li>
          <li><strong>12x USB HID High-Resolution Wheel (v0.3.2+):</strong> Jemné mikro-scrolly po pixelech na Windows i Linuxu, 500 Hz interpolace na donglu a volitelný <strong>Kinetic scroll (setrvačnost)</strong>.</li>
          <li><strong>Mouse Jiggler:</strong> Nenápadný pohyb o 1 px každých 5-120 s proti usínání PC.</li>
        </ul>
        <h3>Media a Presenter ovladač</h3>
        <p>Čisté ikony pro <strong>System</strong> hlasitost, transport s podržením šipek pro přetáčení (<code>←</code> / <code>→</code>), ovládání <strong>Playeru</strong> (<code>↓</code>, <code>M</code> mute, <code>↑</code>, <code>Space</code>, <code>F</code> fullscreen, <code>C</code> titulky) a jas displeje (<code>-/+</code>). Presenter nabízí stopky, velká tlačítka Next/Prev, <code>F5</code>, <code>B</code> a <code>Esc</code>.</p>
        <h3>Security Key (FIDO2), úložiště a diagnostika</h3>
        <ul>
          <li><strong>FIDO2 / Passkeys:</strong> Až 50 residentních klíčů v donglu se schválením biometrikou v mobilu a šifrovanou zálohou.</li>
          <li><strong>Interní USB flashka:</strong> Virtuální 64-256 MB FAT12/32 disk spravovaný přes přímý Wi-Fi SoftAP z mobilu (včetně automatického souboru <code>CRASH.TXT</code> při pádu firmwaru).</li>
          <li><strong>Experimentální Proximity Auto-Lock:</strong> Skryté pod <strong>Settings &gt; Security &gt; Experimental features</strong> (výchozí vypnuto). Používá kalibrované RSSI, hysterezi a odemčení jen ze stavu <em>Armed</em>.</li>
        </ul>
      `,
    },
  },
  {
    slug: 'ghost-link',
    group: 'advanced',
    title: {
      en: 'GHOST Link & Self-Hosting Relay',
      cz: 'GHOST Link a vlastní server (self-hosting)',
    },
    summary: {
      en: 'Deploy your own Cloudflare Worker or Rust relay server with access keys, email OTP, and version gating.',
      cz: 'Jak nasadit vlastní Cloudflare Worker nebo Rust relay server včetně access key, e-mailového OTP a kontroly verzí.',
    },
    keywords: 'ghost link relay self-host cloudflare worker d1 durable objects rust resend version policy',
    html: {
      en: `
        <p><strong>GHOST Link</strong> lets you log a friend into a shared account (such as Netflix, HBO, or Spotify) or let an IT engineer enter credentials remotely through your connected dongle, without ever telling anyone the password or sending it over chat. Everything is end-to-end encrypted between the two phones, so neither the relay nor the other person sees the plaintext password.</p>
        <h3>Option 1: Cloudflare Worker (free tier)</h3>
        <pre><code>cd server/cloudflare-worker
npm install
npx wrangler d1 create ghost-relay-db
npx wrangler d1 execute ghost-relay-db --remote --file=schema.sql
npx wrangler secret put GHOST_ACCESS_KEY
npx wrangler secret put RESEND_API_KEY
npx wrangler deploy</code></pre>
        <h3>Option 2: Self-hosted Rust Relay (<code>ghost-relay</code>)</h3>
        <pre><code>cd crates/ghost-relay
GHOST_ACCESS_KEY="ghost_your_secret" cargo run --release -- --bind 0.0.0.0:8787</code></pre>
        <h3>Useful Environment Variables</h3>
        <table>
          <thead><tr><th>Variable</th><th>Purpose</th></tr></thead>
          <tbody>
            <tr><td><code>ALLOW_REGISTRATION</code></td><td>Set to <code>false</code> to lock signups for private teams</td></tr>
            <tr><td><code>RESEND_API_KEY</code> / <code>EMAIL_FROM</code></td><td>Enables 6-digit email OTP verification</td></tr>
            <tr><td><code>REQUIRED_APP_VERSION</code></td><td><code>latest</code> or explicit semver (e.g. <code>0.4.0</code>)</td></tr>
            <tr><td><code>APP_VERSION_MATCH</code></td><td><code>gte</code> (&gt;=) or <code>eq</code> (exact match)</td></tr>
            <tr><td><code>VERSION_CHECK_REPO</code></td><td>GitHub <code>owner/repo</code> queried for version gating</td></tr>
          </tbody>
        </table>
      `,
      cz: `
        <p><strong>GHOST Link</strong> slouží hlavně pro situace, kdy sdílíte účet (např. Netflix, HBO nebo Spotify) a nechceš kamarádovi heslo jen tak říkat nebo posílat v chatu, případně pro vzdálenou IT podporu. Oba se propojíte a jeden může druhého na dálku přihlásit přes jeho připojený dongle. Vše je šifrované end-to-end mezi telefony, takže heslo nevidí ani server, ani druhý člověk.</p>
        <h3>Varianta 1: Cloudflare Worker (zdarma)</h3>
        <pre><code>cd server/cloudflare-worker
npm install
npx wrangler d1 create ghost-relay-db
npx wrangler d1 execute ghost-relay-db --remote --file=schema.sql
npx wrangler secret put GHOST_ACCESS_KEY
npx wrangler secret put RESEND_API_KEY
npx wrangler deploy</code></pre>
        <h3>Varianta 2: Vlastní Rust server (<code>ghost-relay</code>)</h3>
        <pre><code>cd crates/ghost-relay
GHOST_ACCESS_KEY="ghost_moje_tajne_heslo" cargo run --release -- --bind 0.0.0.0:8787</code></pre>
        <h3>Důležité proměnné prostředí</h3>
        <table>
          <thead><tr><th>Proměnná</th><th>Účel</th></tr></thead>
          <tbody>
            <tr><td><code>ALLOW_REGISTRATION</code></td><td>Nastav na <code>false</code> pro uzavřený firemní/týmový server</td></tr>
            <tr><td><code>RESEND_API_KEY</code> / <code>EMAIL_FROM</code></td><td>Zapne 6místné ověřování e-mailu při registraci</td></tr>
            <tr><td><code>REQUIRED_APP_VERSION</code></td><td><code>latest</code> nebo konkrétní verze (např. <code>0.4.0</code>)</td></tr>
            <tr><td><code>APP_VERSION_MATCH</code></td><td><code>gte</code> (&gt;=) nebo <code>eq</code> (přesná shoda)</td></tr>
            <tr><td><code>VERSION_CHECK_REPO</code></td><td>GitHub <code>owner/repo</code> pro kontrolu nejnovější verze</td></tr>
          </tbody>
        </table>
      `,
    },
  },
  {
    slug: 'modding',
    group: 'advanced',
    title: {
      en: 'Customizing & Modding',
      cz: 'Úpravy, vlastní layouty a vývoj',
    },
    summary: {
      en: 'Create custom JSON keyboard layouts, adjust OpenSCAD tolerances, or extend ghost-proto commands.',
      cz: 'Tvorba vlastních JSON layoutů klávesnice, úprava tolerancí v OpenSCADu a rozšiřování ghost-proto.',
    },
    keywords: 'modding customize json keyboard layout xkb ghost-proto openscad tolerance fork build',
    html: {
      en: `
        <h3>Repository Layout</h3>
        <pre><code>GHOST/
├── app/                     # Flutter mobile client (Android / iOS)
├── firmware/                # ESP32-S3 no_std Rust firmware (Embassy)
├── crates/ghost-proto/      # Shared binary protocol, crypto &amp; tests
├── crates/ghost-relay/      # Self-hosted Rust GHOST Link relay
├── server/cloudflare-worker/# Cloudflare Worker + D1 + Durable Objects
├── case_model/              # Parametric OpenSCAD enclosure &amp; STL
└── site/                    # This 3D showcase, playable guide &amp; docs</code></pre>
        <h3>Editing 3D Case Tolerances</h3>
        <p>Open <code>case_model/case.scad</code> in OpenSCAD. Key variables you can tune for your printer or coupler:</p>
        <pre><code>tol = 0.4;                 // XY cavity clearance
adapter_z_clearance = 0.5; // Headroom above USB-C coupler
enable_crush_ribs = true;  // false = flat top pocket for foam tape
use_heatset_inserts = false; // true = 3.2 mm bore for M2x3 inserts</code></pre>
        <h3>Custom JSON Keyboard Layouts</h3>
        <p>Go to <strong>Settings &gt; Input &gt; Manage Keyboard Layouts</strong> to import directly from upstream XKB symbols or paste a custom JSON mapping characters to <code>[modifier, hidKeycode]</code> pairs.</p>
        <h3>Running Protocol Tests</h3>
        <pre><code>cd crates/ghost-proto &amp;&amp; cargo test
cd app &amp;&amp; flutter test</code></pre>
      `,
      cz: `
        <h3>Struktura repozitáře</h3>
        <pre><code>GHOST/
├── app/                     # Flutter mobilní aplikace (Android / iOS)
├── firmware/                # ESP32-S3 no_std Rust firmware (Embassy)
├── crates/ghost-proto/      # Sdílený binární protokol, krypto a testy
├── crates/ghost-relay/      # Samostatný Rust server pro GHOST Link
├── server/cloudflare-worker/# Cloudflare Worker + D1 + Durable Objects
├── case_model/              # Parametrická OpenSCAD krabička a STL
└── site/                    # Tento 3D web, hraný průvodce a dokumentace</code></pre>
        <h3>Úprava tolerancí 3D krabičky</h3>
        <p>Otevři <code>case_model/case.scad</code> v OpenSCADu. Hlavní parametry pro tvojí tiskárnu:</p>
        <pre><code>tol = 0.4;                 // XY vůle kolem elektroniky
adapter_z_clearance = 0.5; // Místo nad USB-C redukcí
enable_crush_ribs = true;  // false = hladká plocha pro pěnovou pásku
use_heatset_inserts = false; // true = díra 3,2 mm pro M2x3 závitové vložky</code></pre>
        <h3>Vlastní JSON layouty klávesnice</h3>
        <p>V <strong>Settings &gt; Input &gt; Manage Keyboard Layouts</strong> můžeš stáhnout libovolné XKB rozložení nebo vložit vlastní JSON mapující znaky na páry <code>[modifier, hidKeycode]</code>.</p>
        <h3>Spuštění testů protokolu</h3>
        <pre><code>cd crates/ghost-proto &amp;&amp; cargo test
cd app &amp;&amp; flutter test</code></pre>
      `,
    },
  },
  {
    slug: 'privacy',
    group: 'legal',
    title: {
      en: 'Privacy Policy',
      cz: 'Ochrana osobních údajů (Privacy Policy)',
    },
    summary: {
      en: 'No analytics, local-only mode by default, and minimal data handling for optional GHOST Link accounts.',
      cz: 'Žádná analytika, výchozí plně lokální režim a minimum údajů u volitelného účtu GHOST Link.',
    },
    keywords: 'privacy policy gdpr email data deletion e2ee telemetry',
    html: {
      en: `
        <p><em>Last updated: December 2026</em></p>
        <h3>1. Local-Only Mode (Default)</h3>
        <p>When using GHOST directly with your ESP32-S3 dongle over Bluetooth LE, <strong>no personal data leaves your devices</strong>. There is no analytics, tracking, or advertising SDK in the app, firmware, or this website.</p>
        <h3>2. Optional GHOST Link Account</h3>
        <p>If you choose to register on the default relay (<code>ghost.martinskarda.cz</code>), we store only:</p>
        <ul>
          <li>Your display name, email address (for login &amp; OTP verification), salted password hash, and public identity key.</li>
          <li>Temporary encrypted session metadata required to connect two peers.</li>
          <li><strong>End-to-end encrypted payloads:</strong> All typed text and secrets are encrypted on the sender's device before transit. The relay server cannot read or store plaintext.</li>
        </ul>
        <h3>3. Email Verification &amp; Third Parties</h3>
        <p>Verification codes are delivered via Resend solely for account confirmation. We never sell or share user emails with marketers or third-party trackers.</p>
        <h3>4. Self-Hosting &amp; Data Deletion</h3>
        <p>You can point the GHOST app to your own relay server at any time. To request deletion of an account on the default relay, contact the repository maintainer via GitHub Issues or email listed on <code>github.com/Skardis/GHOST</code>.</p>
      `,
      cz: `
        <p><em>Poslední aktualizace: prosinec 2026</em></p>
        <h3>1. Lokální režim (výchozí)</h3>
        <p>Při běžném používání GHOST s vlastním ESP32-S3 donglem přes Bluetooth LE <strong>neodchází z tvých zařízení žádná osobní data</strong>. Aplikace, firmware ani tento web neobsahují žádnou analytiku, sledovací skripty ani reklamy.</p>
        <h3>2. Volitelný účet GHOST Link</h3>
        <p>Pokud se rozhodneš vytvořit si účet na výchozím relay serveru (<code>ghost.martinskarda.cz</code>), ukládáme pouze:</p>
        <ul>
          <li>Zobrazované jméno, e-mail (pro přihlášení a ověření OTP kódu), hash hesla a veřejný kryptografický klíč.</li>
          <li>Dočasná metadata relace nutná pro propojení dvou uživatelů.</li>
          <li><strong>End-to-end šifrované zprávy:</strong> Veškeré psané texty a hesla se šifrují v mobilu odesílatele. Relay server nemá klíče a obsah nemůže přečíst.</li>
        </ul>
        <h3>3. Odesílání e-mailů a třetí strany</h3>
        <p>Ověřovací kódy odesíláme přes službu Resend výhradně za účelem potvrzení registrace. E-maily nikdy nikomu neprodáváme ani nepředáváme pro marketing.</p>
        <h3>4. Vlastní server a smazání údajů</h3>
        <p>Kdykoliv můžeš aplikaci přepnout na vlastní self-hosted server. Pro smazání účtu na výchozím relay serveru kontaktuj správce přes GitHub repozitář <code>github.com/Skardis/GHOST</code>.</p>
      `,
    },
  },
];
