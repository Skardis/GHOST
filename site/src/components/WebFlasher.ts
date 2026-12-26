import { ESPLoader, Transport, type IEspLoaderTerminal } from 'esptool-js';

import type { Lang } from '../data/i18n';

export interface FlasherBoard {
  id: number;
  slug: string;
  name: string;
  formFactor: { en: string; cz: string };
  ledSpec: string;
  otaFile: string;
  fullFile: string;
}

export const FLASHABLE_BOARDS: FlasherBoard[] = [
  {
    id: 1,
    slug: 'ghost-s3-zero',
    name: 'Waveshare ESP32-S3-Zero',
    formFactor: { en: 'Recommended DIY dongle', cz: 'Doporučený DIY dongle' },
    ledSpec: 'WS2812B / GPIO21',
    otaFile: 'ghost-s3-zero.bin',
    fullFile: 'ghost-s3-zero-full.bin',
  },
  {
    id: 0,
    slug: 'ghost-devkit',
    name: 'ESP32-S3-DevKitC-1',
    formFactor: { en: 'Dual USB-C dev board', cz: 'Vývojová deska (2x USB-C)' },
    ledSpec: 'WS2812B / GPIO48',
    otaFile: 'ghost-devkit.bin',
    fullFile: 'ghost-devkit-full.bin',
  },
  {
    id: 2,
    slug: 'ghost-supermini',
    name: 'ESP32-S3 SuperMini',
    formFactor: { en: 'Compact breakout', cz: 'Kompaktní modul' },
    ledSpec: 'WS2812B / GPIO48',
    otaFile: 'ghost-supermini.bin',
    fullFile: 'ghost-supermini-full.bin',
  },
  {
    id: 3,
    slug: 'ghost-t-dongle-s3',
    name: 'LILYGO T-Dongle-S3',
    formFactor: { en: 'USB-A stick', cz: 'USB-A flashka' },
    ledSpec: 'APA102 / GPIO40/39',
    otaFile: 'ghost-t-dongle-s3.bin',
    fullFile: 'ghost-t-dongle-s3-full.bin',
  },
  {
    id: 4,
    slug: 'ghost-pendrive-s3',
    name: 'ThingPulse Pendrive S3',
    formFactor: { en: 'Native USB-C stick', cz: 'Nativní USB-C flashka' },
    ledSpec: 'WS2812B / GPIO5',
    otaFile: 'ghost-pendrive-s3.bin',
    fullFile: 'ghost-pendrive-s3-full.bin',
  },
];

type WebSerialPort = ConstructorParameters<typeof Transport>[0];

type SerialNavigator = Navigator & {
  serial?: {
    requestPort: () => Promise<WebSerialPort>;
  };
};

interface FlasherState {
  boardSlug: string;
  source: 'remote' | 'local';
  localFile: File | null;
  localAddress: number;
  eraseAll: boolean;
  busy: boolean;
  progress: number;
  status: string;
  statusKind: 'idle' | 'working' | 'ok' | 'error';
  logs: string[];
}

function formatFileSize(bytes: number): string {
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(2)} MB`;
  return `${Math.round(bytes / 1024)} KB`;
}

function escapeHtml(raw: string): string {
  return raw
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export class WebFlasher {
  private readonly root: HTMLElement;
  private readonly lang: Lang;
  private readonly assetUrlFor: (filename: string) => string;
  private readonly getFirmwareTag: () => string | null;
  private state: FlasherState = {
    boardSlug: 'ghost-s3-zero',
    source: 'remote',
    localFile: null,
    localAddress: 0x0,
    eraseAll: false,
    busy: false,
    progress: 0,
    status: '',
    statusKind: 'idle',
    logs: [],
  };

  constructor(
    root: HTMLElement,
    lang: Lang,
    assetUrlFor: (filename: string) => string,
    getFirmwareTag: () => string | null,
  ) {
    this.root = root;
    this.lang = lang;
    this.assetUrlFor = assetUrlFor;
    this.getFirmwareTag = getFirmwareTag;
    this.render();
  }

  public destroy(): void {
    // Nothing persistent to cancel while idle.
  }

  private get selectedBoard(): FlasherBoard {
    return FLASHABLE_BOARDS.find((b) => b.slug === this.state.boardSlug) ?? FLASHABLE_BOARDS[0];
  }

  private get isSerialSupported(): boolean {
    return typeof navigator !== 'undefined' && Boolean((navigator as SerialNavigator).serial);
  }

  private appendLog(line: string): void {
    const cleaned = line.replace(/\r/g, '');
    if (!cleaned.trim()) return;
    this.state.logs.push(cleaned);
    if (this.state.logs.length > 220) {
      this.state.logs.splice(0, this.state.logs.length - 220);
    }
    const logEl = this.root.querySelector<HTMLElement>('#flash-log');
    if (logEl) {
      logEl.textContent = this.state.logs.join('\n');
      logEl.scrollTop = logEl.scrollHeight;
    }
  }

  private setStatus(status: string, kind: FlasherState['statusKind']): void {
    this.state.status = status;
    this.state.statusKind = kind;
    const statusEl = this.root.querySelector<HTMLElement>('#flash-status');
    if (statusEl) {
      statusEl.textContent = status;
      statusEl.className = `flash-status flash-status-${kind}`;
    }
  }

  private setProgress(pct: number): void {
    const clamped = Math.max(0, Math.min(100, Math.round(pct)));
    this.state.progress = clamped;
    const bar = this.root.querySelector<HTMLElement>('#flash-progress-fill');
    const lbl = this.root.querySelector<HTMLElement>('#flash-progress-label');
    if (bar) bar.style.width = `${clamped}%`;
    if (lbl) lbl.textContent = `${clamped}%`;
  }

  private applyLocalFile(file: File): void {
    const cz = this.lang === 'cz';
    if (!file.name.toLowerCase().endsWith('.bin')) {
      this.setStatus(
        cz
          ? 'Vyber prosím soubor s příponou .bin.'
          : 'Please choose a .bin firmware file.',
        'error',
      );
      return;
    }
    this.state.localFile = file;
    if (file.name.toLowerCase().includes('full') || file.size >= 2 * 1024 * 1024) {
      this.state.localAddress = 0x0;
    } else {
      this.state.localAddress = 0x10000;
    }
    if (this.state.statusKind === 'error') {
      this.state.status = '';
      this.state.statusKind = 'idle';
    }
    this.render();
  }

  private async loadFirmwareBytes(): Promise<{ bytes: Uint8Array; address: number; label: string }> {
    const cz = this.lang === 'cz';
    if (this.state.source === 'local') {
      if (!this.state.localFile) {
        throw new Error(
          cz ? 'Nejdřív vyber lokální .bin soubor.' : 'Please choose a local .bin file first.',
        );
      }
      const buf = await this.state.localFile.arrayBuffer();
      return {
        bytes: new Uint8Array(buf),
        address: this.state.localAddress,
        label: this.state.localFile.name,
      };
    }

    const board = this.selectedBoard;
    const url = this.assetUrlFor(board.fullFile);
    this.appendLog(
      cz ? `Stahuji ${board.fullFile}...` : `Downloading ${board.fullFile}...`,
    );
    const res = await fetch(url);
    if (!res.ok) {
      throw new Error(
        cz
          ? `Nepodařilo se stáhnout ${board.fullFile} (HTTP ${res.status}). Pokud aktuální release ještě neobsahuje sloučený *-full.bin obraz, použij režim „Lokální .bin soubor“ nebo vyčkej na další vydání.`
          : `Could not download ${board.fullFile} (HTTP ${res.status}). If the current release does not yet include the merged *-full.bin factory image, switch to "Local .bin file" or wait for the next release.`,
      );
    }
    const buf = await res.arrayBuffer();
    return {
      bytes: new Uint8Array(buf),
      address: 0x0,
      label: board.fullFile,
    };
  }

  private async startFlash(): Promise<void> {
    if (this.state.busy) return;
    const cz = this.lang === 'cz';
    const serial = (navigator as SerialNavigator).serial;
    if (!serial) {
      this.setStatus(
        cz
          ? 'WebSerial není v tomto prohlížeči podporován. Použij Chrome, Edge nebo Brave na PC.'
          : 'WebSerial is not supported in this browser. Use desktop Chrome, Edge, or Brave.',
        'error',
      );
      return;
    }

    this.state.busy = true;
    this.state.logs = [];
    this.render();
    this.setProgress(0);
    this.setStatus(cz ? 'Čekám na výběr USB portu...' : 'Waiting for USB port selection...', 'working');

    let port: WebSerialPort | null = null;
    let transport: Transport | null = null;

    try {
      port = await serial.requestPort();
      const fw = await this.loadFirmwareBytes();
      this.appendLog(
        cz
          ? `Připraveno: ${fw.label} (${(fw.bytes.byteLength / 1024).toFixed(0)} KB @ 0x${fw.address.toString(16)})`
          : `Loaded: ${fw.label} (${(fw.bytes.byteLength / 1024).toFixed(0)} KB @ 0x${fw.address.toString(16)})`,
      );

      transport = new Transport(port, true);
      const terminal: IEspLoaderTerminal = {
        clean: () => {
          this.state.logs = [];
        },
        writeLine: (data: string) => {
          this.appendLog(data);
        },
        write: (data: string) => {
          if (data.includes('\n')) {
            for (const part of data.split('\n')) {
              this.appendLog(part);
            }
          } else {
            this.appendLog(data);
          }
        },
      };

      const loader = new ESPLoader({
        transport,
        baudrate: 115200,
        terminal,
      });

      this.setStatus(
        cz ? 'Připojuji se k ESP32-S3 bootloaderu...' : 'Connecting to ESP32-S3 bootloader...',
        'working',
      );
      const chip = await loader.main();
      this.appendLog(cz ? `Detekovaný čip: ${chip}` : `Detected chip: ${chip}`);

      if (!chip.toLowerCase().includes('esp32-s3')) {
        throw new Error(
          cz
            ? `Nepodporovaný čip (${chip}). GHOST vyžaduje ESP32-S3.`
            : `Unsupported chip (${chip}). GHOST requires ESP32-S3.`,
        );
      }

      this.setStatus(
        cz ? 'Nahrávám firmware do flash paměti...' : 'Flashing firmware to device...',
        'working',
      );
      await loader.writeFlash({
        fileArray: [{ data: fw.bytes, address: fw.address }],
        flashMode: 'keep',
        flashFreq: 'keep',
        flashSize: 'keep',
        eraseAll: this.state.eraseAll,
        compress: true,
        reportProgress: (_idx, written, total) => {
          if (total > 0) {
            this.setProgress((written / total) * 100);
          }
        },
      });

      this.setProgress(100);
      this.appendLog(cz ? 'Restartuji dongle...' : 'Resetting dongle...');
      try {
        await loader.after('hard_reset');
      } catch {
        // Native USB-OTG disconnects immediately on reset, which is expected.
      }

      this.setStatus(
        cz
          ? 'Hotovo! Firmware je nahraný. Připoj se z aplikace GHOST (LED bude pomalu dýchat).'
          : 'Done! Firmware flashed. Pair from the GHOST app (LED will slowly breathe).',
        'ok',
      );
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      this.appendLog(`ERROR: ${msg}`);
      this.setStatus(msg, 'error');
    } finally {
      if (transport) {
        try {
          await transport.disconnect();
        } catch {
          // ignore disconnect errors after reset
        }
      }
      this.state.busy = false;
      const btn = this.root.querySelector<HTMLButtonElement>('#flash-start-btn');
      if (btn) btn.disabled = false;
    }
  }

  private render(): void {
    const cz = this.lang === 'cz';
    const fwTag = this.getFirmwareTag();
    const supported = this.isSerialSupported;
    const board = this.selectedBoard;

    this.root.innerHTML = `
      <div class="flasher-shell">
        <div class="flasher-head">
          <div>
            <div class="eyebrow">WebSerial USB Flasher</div>
            <h1>${cz ? 'Nahraj GHOST firmware bez instalace nástrojů' : 'Flash GHOST firmware straight from your browser'}</h1>
            <p class="muted">
              ${
                cz
                  ? 'Vyber svou ESP32-S3 desku, podrž tlačítko BOOT, zapoj USB a klikni na nahrát. Žádný Python ani espflash není potřeba.'
                  : 'Select your ESP32-S3 board, hold the BOOT button while plugging in USB, and click flash. No Python or espflash required.'
              }
            </p>
          </div>
          ${fwTag ? `<div class="dl-ver">${fwTag}</div>` : ''}
        </div>

        ${
          !supported
            ? `
          <div class="doc-callout warn">
            <strong>${cz ? 'WebSerial není dostupný:' : 'WebSerial unavailable:'}</strong>
            ${
              cz
                ? ' Tento prohlížeč nepodporuje přímý přístup k USB sériovému portu. Otevři stránku v desktopovém <strong>Chrome, Edge nebo Brave</strong>, případně si stáhni <code>.bin</code> níže a nahraj ho přes <code>espflash</code>.'
                : ' This browser does not support WebSerial. Open this page in desktop <strong>Chrome, Edge, or Brave</strong>, or download the <code>.bin</code> below and flash via <code>espflash</code>.'
            }
          </div>
        `
            : ''
        }

        <div class="flasher-card glass-panel">
          <h3>${cz ? '1. Vyber desku' : '1. Choose your board'}</h3>
          <div class="board-grid">
            ${FLASHABLE_BOARDS.map(
              (b) => `
              <button
                type="button"
                class="board-option ${b.slug === board.slug ? 'active' : ''}"
                data-board-slug="${b.slug}"
                ${this.state.busy ? 'disabled' : ''}
              >
                <div class="board-option-title">${b.name}</div>
                <div class="board-option-meta">${b.formFactor[this.lang]}</div>
                <div class="board-option-led mono">${b.ledSpec}</div>
              </button>
            `,
            ).join('')}
          </div>

          <h3>${cz ? '2. Zdroj firmwaru' : '2. Firmware source'}</h3>
          <div class="flasher-source-row">
            <button type="button" class="btn btn-sm ${this.state.source === 'remote' ? 'btn-primary' : 'btn-ghost'}" data-source="remote" ${this.state.busy ? 'disabled' : ''}>
              ${cz ? 'Nejnovější oficiální release' : 'Latest official release'}
            </button>
            <button type="button" class="btn btn-sm ${this.state.source === 'local' ? 'btn-primary' : 'btn-ghost'}" data-source="local" ${this.state.busy ? 'disabled' : ''}>
              ${cz ? 'Lokální .bin soubor' : 'Local .bin file'}
            </button>
          </div>

          ${
            this.state.source === 'local'
              ? `
            <div class="flasher-local-box">
              <input id="flash-file-input" class="flash-file-hidden" type="file" accept=".bin" ${this.state.busy ? 'disabled' : ''} />
              <div
                id="flash-dropzone"
                class="flash-dropzone ${this.state.localFile ? 'has-file' : ''} ${this.state.busy ? 'is-disabled' : ''}"
                role="button"
                tabindex="${this.state.busy ? -1 : 0}"
                aria-label="${cz ? 'Vybrat nebo přetáhnout .bin soubor' : 'Select or drop a .bin file'}"
              >
                ${
                  this.state.localFile
                    ? `
                  <div class="flash-file-row">
                    <div class="flash-file-meta">
                      <span class="flash-drop-icon ok" aria-hidden="true">
                        <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
                          <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"></path>
                          <polyline points="14 2 14 8 20 8"></polyline>
                          <polyline points="9 15 11 17 15 13"></polyline>
                        </svg>
                      </span>
                      <div class="flash-file-text">
                        <span class="flash-file-name mono">${escapeHtml(this.state.localFile.name)}</span>
                        <span class="flash-file-size mono">${formatFileSize(this.state.localFile.size)}</span>
                      </div>
                    </div>
                    <div class="flash-file-actions">
                      <button type="button" id="flash-file-change" class="btn btn-ghost btn-sm" ${this.state.busy ? 'disabled' : ''}>${cz ? 'Změnit' : 'Change'}</button>
                      <button type="button" id="flash-file-clear" class="flash-file-clear" aria-label="${cz ? 'Odebrat soubor' : 'Remove file'}" ${this.state.busy ? 'disabled' : ''}>×</button>
                    </div>
                  </div>
                `
                    : `
                  <span class="flash-drop-icon" aria-hidden="true">
                    <svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
                      <path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"></path>
                      <polyline points="17 8 12 3 7 8"></polyline>
                      <line x1="12" y1="3" x2="12" y2="15"></line>
                    </svg>
                  </span>
                  <div class="flash-drop-title">${cz ? 'Přetáhni .bin soubor sem nebo klikni pro výběr' : 'Drop a .bin file here or click to browse'}</div>
                  <div class="flash-drop-sub">${cz ? 'Podporuje sloučený *-full.bin (0x0) i OTA *.bin (0x10000)' : 'Supports merged *-full.bin (0x0) or OTA *.bin (0x10000)'}</div>
                `
                }
              </div>
              <div class="flasher-offset-row">
                <label class="flasher-offset-chip ${this.state.localAddress === 0x0 ? 'active' : ''}">
                  <input type="radio" name="flash-offset" value="0" ${this.state.localAddress === 0x0 ? 'checked' : ''} ${this.state.busy ? 'disabled' : ''} />
                  <code>0x0</code>
                  <span>${cz ? 'Sloučený obraz (*-full.bin)' : 'Merged full image (*-full.bin)'}</span>
                </label>
                <label class="flasher-offset-chip ${this.state.localAddress === 0x10000 ? 'active' : ''}">
                  <input type="radio" name="flash-offset" value="65536" ${this.state.localAddress === 0x10000 ? 'checked' : ''} ${this.state.busy ? 'disabled' : ''} />
                  <code>0x10000</code>
                  <span>${cz ? 'Pouze app / OTA obraz (*.bin)' : 'App-only OTA image (*.bin)'}</span>
                </label>
              </div>
            </div>
          `
              : `
            <p class="flasher-hint">
              ${
                cz
                  ? `Bude stažen a nahrán <code>${board.fullFile}</code> na adresu <code>0x0</code>. Potřebuješ jen soubor? `
                  : `Will download and flash <code>${board.fullFile}</code> at offset <code>0x0</code>. Just need the file? `
              }
              <a href="${this.assetUrlFor(board.fullFile)}" download="${board.fullFile}">${cz ? 'Stáhnout -full.bin' : 'Download -full.bin'}</a> |
              <a href="${this.assetUrlFor(board.otaFile)}" download="${board.otaFile}">${cz ? 'Stáhnout OTA .bin' : 'Download OTA .bin'}</a>
            </p>
          `
          }

          <div class="flasher-steps">
            <ol>
              <li>${cz ? 'Podrž na desce tlačítko <strong>BOOT</strong> (GPIO0).' : 'Hold the physical <strong>BOOT</strong> button (GPIO0) on the board.'}</li>
              <li>${cz ? 'Zapoj desku do PC přes USB-C (u DevKitC-1 použij port <strong>UART</strong>, po flashi přepoj do <strong>USB</strong>).' : 'Plug the board into your PC via USB (on DevKitC-1 use the <strong>UART</strong> port to flash, then switch to <strong>USB</strong> for use).'}</li>
              <li>${cz ? 'Pusť tlačítko <strong>BOOT</strong> a klikni na <strong>Připojit a nahrát</strong>.' : 'Release <strong>BOOT</strong> and click <strong>Connect &amp; Flash</strong>.'}</li>
            </ol>
          </div>

          <label class="flasher-checkbox">
            <input id="flash-erase-toggle" type="checkbox" ${this.state.eraseAll ? 'checked' : ''} ${this.state.busy ? 'disabled' : ''} />
            <span>${cz ? 'Smazat celou flash paměť před nahráním (odstraní i staré párování a passkeys)' : 'Erase entire flash first (wipes existing pairing key and passkeys)'}</span>
          </label>

          <div class="flasher-actions">
            <button id="flash-start-btn" type="button" class="btn btn-primary" ${!supported || this.state.busy ? 'disabled' : ''}>
              ${this.state.busy ? (cz ? 'Nahrávám...' : 'Flashing...') : cz ? 'Připojit a nahrát firmware' : 'Connect & Flash Firmware'}
            </button>
            <div class="flash-progress">
              <div class="flash-progress-track">
                <div id="flash-progress-fill" class="flash-progress-fill" style="width:${this.state.progress}%"></div>
              </div>
              <span id="flash-progress-label" class="mono">${this.state.progress}%</span>
            </div>
          </div>

          <div id="flash-status" class="flash-status flash-status-${this.state.statusKind}">
            ${this.state.status || (cz ? 'Připraveno k připojení.' : 'Ready to connect.')}
          </div>

          <pre id="flash-log" class="flash-log mono">${this.state.logs.join('\n') || (cz ? '// Výstup sériové linky se zobrazí tady...' : '// Serial flash log output will appear here...')}</pre>
        </div>
      </div>
    `;

    this.bind();
  }

  private bind(): void {
    this.root.querySelectorAll<HTMLButtonElement>('[data-board-slug]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const slug = btn.dataset.boardSlug;
        if (!slug || this.state.busy) return;
        this.state.boardSlug = slug;
        this.render();
      });
    });

    this.root.querySelectorAll<HTMLButtonElement>('[data-source]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const src = btn.dataset.source === 'local' ? 'local' : 'remote';
        if (this.state.busy || this.state.source === src) return;
        this.state.source = src;
        this.render();
      });
    });

    const fileInput = this.root.querySelector<HTMLInputElement>('#flash-file-input');
    const dropzone = this.root.querySelector<HTMLElement>('#flash-dropzone');

    fileInput?.addEventListener('change', () => {
      const file = fileInput.files?.[0];
      if (file) this.applyLocalFile(file);
    });

    dropzone?.addEventListener('click', (e) => {
      if (this.state.busy) return;
      const target = e.target as HTMLElement | null;
      if (target?.closest('#flash-file-clear')) return;
      fileInput?.click();
    });

    dropzone?.addEventListener('keydown', (e) => {
      if (this.state.busy) return;
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        fileInput?.click();
      }
    });

    this.root.querySelector<HTMLButtonElement>('#flash-file-change')?.addEventListener('click', (e) => {
      e.stopPropagation();
      if (!this.state.busy) fileInput?.click();
    });

    this.root.querySelector<HTMLButtonElement>('#flash-file-clear')?.addEventListener('click', (e) => {
      e.stopPropagation();
      if (this.state.busy) return;
      this.state.localFile = null;
      if (fileInput) fileInput.value = '';
      this.render();
    });

    if (dropzone) {
      let dragDepth = 0;
      dropzone.addEventListener('dragenter', (e) => {
        e.preventDefault();
        if (this.state.busy) return;
        dragDepth++;
        dropzone.classList.add('is-dragover');
      });
      dropzone.addEventListener('dragover', (e) => {
        e.preventDefault();
        if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy';
      });
      dropzone.addEventListener('dragleave', () => {
        dragDepth = Math.max(0, dragDepth - 1);
        if (dragDepth === 0) dropzone.classList.remove('is-dragover');
      });
      dropzone.addEventListener('drop', (e) => {
        e.preventDefault();
        dragDepth = 0;
        dropzone.classList.remove('is-dragover');
        if (this.state.busy) return;
        const file = e.dataTransfer?.files?.[0];
        if (file) this.applyLocalFile(file);
      });
    }

    this.root.querySelectorAll<HTMLInputElement>('input[name="flash-offset"]').forEach((radio) => {
      radio.addEventListener('change', () => {
        this.state.localAddress = Number(radio.value) === 0x10000 ? 0x10000 : 0x0;
        this.render();
      });
    });

    this.root.querySelector<HTMLInputElement>('#flash-erase-toggle')?.addEventListener('change', (e) => {
      this.state.eraseAll = (e.currentTarget as HTMLInputElement).checked;
    });

    this.root.querySelector<HTMLButtonElement>('#flash-start-btn')?.addEventListener('click', () => {
      void this.startFlash();
    });
  }
}
