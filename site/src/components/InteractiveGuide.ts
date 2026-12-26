import type { Lang } from '../data/i18n';
import { containsBlockedContent } from '../utils/contentFilter';

export interface GuideCallbacks {
  onLedColorChange?: (hex: number | null) => void;
  onModeHint?: (mode: 'assembled' | 'exploded' | 'xray' | 'scroll') => void;
}

interface MissionState {
  completed: Set<number>;
  active: number;
  // Mission 1: Flash
  bootHeld: boolean;
  flashing: boolean;
  flashPct: number;
  flashStage: string;
  // Mission 2: Pair & SAS
  scanned: boolean;
  mitmDemo: boolean;
  paired: boolean;
  // Mission 3: Type
  layout: 'cz_qwertz' | 'us';
  typedText: string;
  pcBuffer: string;
  typeWarning: string;
  // Mission 4: GHOST Link E2EE
  linkSecret: string;
  linkCipher: string;
  linkDelivered: string;
  linkWarning: string;
}

const TOTAL_MISSIONS = 4;

function toFakeHex(text: string): string {
  const bytes = new TextEncoder().encode(text || 'secret');
  const out: string[] = [];
  for (let i = 0; i < Math.min(bytes.length, 24); i++) {
    out.push(((bytes[i] * 37 + i * 19 + 0xa5) & 0xff).toString(16).padStart(2, '0'));
  }
  return out.join(' ');
}

function escapeHtml(raw: string): string {
  return raw
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export class InteractiveGuide {
  private readonly root: HTMLElement;
  private readonly callbacks: GuideCallbacks;
  private lang: Lang;
  private state: MissionState = {
    completed: new Set<number>(),
    active: 0,
    bootHeld: false,
    flashing: false,
    flashPct: 0,
    flashStage: '',
    scanned: false,
    mitmDemo: false,
    paired: false,
    layout: 'cz_qwertz',
    typedText: '',
    pcBuffer: '',
    typeWarning: '',
    linkSecret: 'Hunter2!2026',
    linkCipher: '',
    linkDelivered: '',
    linkWarning: '',
  };
  private flashTimer = 0;

  constructor(root: HTMLElement, lang: Lang, callbacks: GuideCallbacks = {}) {
    this.root = root;
    this.lang = lang;
    this.callbacks = callbacks;
    this.callbacks.onLedColorChange?.(0xf59e0b);
    this.render();
  }

  private getLedStatus(): { hex: string; label: string } {
    const cz = this.lang === 'cz';
    const s = this.state;
    if (s.active === 0) {
      if (s.flashPct >= 100) {
        return { hex: '#38bdf8', label: cz ? 'BLE Ready' : 'BLE Ready' };
      }
      return { hex: '#f59e0b', label: 'BOOT / DFU' };
    }
    if (s.active === 1) {
      if (s.mitmDemo) return { hex: '#ef4444', label: 'MITM Mismatch' };
      if (s.paired) return { hex: '#34d399', label: 'Paired E2EE' };
      return { hex: '#38bdf8', label: cz ? 'BLE Párování' : 'BLE Pairing' };
    }
    if (s.active === 2) {
      return { hex: '#34d399', label: 'USB HID Ready' };
    }
    return { hex: '#a78bfa', label: 'GHOST Link E2EE' };
  }

  public setLang(lang: Lang): void {
    this.lang = lang;
    this.render();
  }

  public destroy(): void {
    window.clearInterval(this.flashTimer);
  }

  private completeMission(idx: number): void {
    this.state.completed.add(idx);
  }

  private setActive(idx: number): void {
    this.state.active = idx;
    if (idx === 0) {
      this.callbacks.onModeHint?.('exploded');
      this.callbacks.onLedColorChange?.(0xf59e0b);
    } else if (idx === 1) {
      this.callbacks.onModeHint?.('xray');
      this.callbacks.onLedColorChange?.(0x38bdf8);
    } else if (idx === 2) {
      this.callbacks.onModeHint?.('assembled');
      this.callbacks.onLedColorChange?.(0x34d399);
    } else {
      this.callbacks.onModeHint?.('xray');
      this.callbacks.onLedColorChange?.(0xa78bfa);
    }
    this.render();
  }

  private render(): void {
    const cz = this.lang === 'cz';
    const pct = Math.round((this.state.completed.size / TOTAL_MISSIONS) * 100);
    const titles = cz
      ? ['1. Flash & Boot', '2. BLE & SAS', '3. Slepé psaní', '4. GHOST Link']
      : ['1. Flash & Boot', '2. BLE & SAS', '3. Blind-Type', '4. GHOST Link'];

    this.root.innerHTML = `
      <div class="guide-shell">
        <header class="guide-header">
          <div>
            <div class="eyebrow">${cz ? 'INTERAKTIVNÍ SIMULÁTOR' : 'INTERACTIVE SIMULATOR'}</div>
            <h1>${cz ? 'Vyzkoušej si GHOST krok za krokem' : 'Try every GHOST feature hands-on'}</h1>
          </div>
          <div class="guide-progress-box">
            <div class="guide-progress-label">
              <span>${cz ? 'Postup' : 'Progress'}</span>
              <strong>${this.state.completed.size} / ${TOTAL_MISSIONS}</strong>
            </div>
            <div class="guide-progress-track">
              <div class="guide-progress-fill" style="width:${pct}%"></div>
            </div>
          </div>
        </header>

        <nav class="guide-tabs" role="tablist">
          ${titles
            .map(
              (t, i) => `
              <button
                class="guide-tab ${i === this.state.active ? 'active' : ''} ${this.state.completed.has(i) ? 'done' : ''}"
                data-mission="${i}"
              >
                <span class="guide-tab-dot">${this.state.completed.has(i) ? '✓' : i + 1}</span>
                <span>${t.replace(/^\d+\.\s*/, '')}</span>
              </button>`,
            )
            .join('')}
        </nav>

        <div class="guide-card glass-panel">
          ${this.renderActiveMission()}
        </div>

        <footer class="guide-footer-nav">
          <button class="btn btn-ghost" id="guide-prev" ${this.state.active === 0 ? 'disabled' : ''}>
            ${cz ? 'Předchozí' : 'Previous'}
          </button>
          <span class="guide-tip">
            ${
              this.state.completed.size === TOTAL_MISSIONS
                ? cz
                  ? 'Všech 4 misí dokončeno. Můžeš pokračovat do Dokumentace nebo stáhnout aplikaci.'
                  : 'All 4 missions completed. Ready for Docs or Downloads.'
                : (() => {
                    const led = this.getLedStatus();
                    return `<span class="guide-led-pill"><span class="guide-led-dot" style="background:${led.hex};box-shadow:0 0 10px ${led.hex}"></span><span>LED: ${led.label}</span></span>`;
                  })()
            }
          </span>
          <button class="btn btn-primary" id="guide-next" ${this.state.active === TOTAL_MISSIONS - 1 ? 'disabled' : ''}>
            ${cz ? 'Další mise' : 'Next Mission'}
          </button>
        </footer>
      </div>
    `;

    this.root.querySelectorAll<HTMLButtonElement>('[data-mission]').forEach((btn) => {
      btn.addEventListener('click', () => {
        this.setActive(Number(btn.dataset.mission));
      });
    });
    this.root.querySelector('#guide-prev')?.addEventListener('click', () => {
      if (this.state.active > 0) this.setActive(this.state.active - 1);
    });
    this.root.querySelector('#guide-next')?.addEventListener('click', () => {
      if (this.state.active < TOTAL_MISSIONS - 1) this.setActive(this.state.active + 1);
    });

    this.bindMissionEvents();
  }

  private renderActiveMission(): string {
    const cz = this.lang === 'cz';
    const s = this.state;

    if (s.active === 0) {
      return `
        <div class="mission-grid">
          <div>
            <h2>${cz ? 'Mise 1: Nahraj firmware do ESP32-S3' : 'Mission 1: Flash firmware to ESP32-S3'}</h2>
            <p class="muted">${cz ? 'Přepni ESP32-S3 do ROM download režimu tlačítkem BOOT a nahraj dual-slot OTA tabulku + firmware.' : 'Enter ROM download mode with the BOOT button and flash the dual-slot OTA table + firmware.'}</p>
            <div class="btn-row" style="margin-top:14px">
              <button class="btn ${s.bootHeld ? 'btn-accent' : 'btn-ghost'}" id="sim-boot">
                ${s.bootHeld ? (cz ? 'BOOT podržen (DFU ready)' : 'BOOT active (DFU ready)') : cz ? '1. Podrž BOOT + připoj USB' : '1. Hold BOOT + plug USB'}
              </button>
              <button class="btn btn-primary" id="sim-flash" ${!s.bootHeld || s.flashing ? 'disabled' : ''}>
                ${s.flashing ? (cz ? 'Nahrávám...' : 'Flashing...') : cz ? '2. Flashovat firmware' : '2. Flash Firmware'}
              </button>
            </div>
          </div>
          <div class="sim-terminal">
            <div class="sim-term-bar"><span>espflash - esp32s3</span><span class="sim-led ${s.flashPct >= 100 ? 'ok' : s.bootHeld ? 'warn' : ''}"></span></div>
            <div class="sim-term-body">${
              !s.bootHeld && s.flashPct === 0
                ? `<span class="dim">$ ${cz ? 'Čekám na BOOT režim...' : 'Waiting for BOOT download mode...'}</span>`
                : s.flashPct === 0
                  ? `<span class="ok">$ ROM download mode detected on /dev/ttyACM0</span>`
                  : `<div>$ writing ${escapeHtml(s.flashStage)}</div><div class="sim-bar"><div class="sim-bar-fill" style="width:${s.flashPct}%"></div></div><div>${s.flashPct}% ${s.flashPct >= 100 ? '<span class="ok">- Verified, BLE advertising GHOST-CA78</span>' : ''}</div>`
            }</div>
          </div>
        </div>
      `;
    }

    if (s.active === 1) {
      const sas = s.mitmDemo ? '914 022' : '482 917';
      return `
        <div class="mission-grid">
          <div>
            <h2>${cz ? 'Mise 2: BLE párování a ověření SAS kódu' : 'Mission 2: BLE pairing & SAS verification'}</h2>
            <p class="muted">${cz ? 'Při prvním spojení si mobil i dongle vymění klíče přes ECDH (P-256) a ukážou 6místný SAS kód. Ověř, že oba kódy sedí.' : 'On first pair, phone and dongle exchange keys via ECDH (P-256) and display a 6-digit SAS code. Verify both match.'}</p>
            <div class="btn-row">
              <button class="btn btn-ghost" id="sim-scan">${cz ? '1. Skenovat BLE' : '1. Scan BLE'}</button>
              <button class="btn btn-ghost" id="sim-mitm" ${!s.scanned ? 'disabled' : ''}>
                ${s.mitmDemo ? (cz ? 'Vrátit čisté spojení' : 'Restore clean link') : cz ? 'Simulovat MITM útok' : 'Simulate MITM mismatch'}
              </button>
            </div>
            <div class="btn-row" style="margin-top:14px">
              <button class="btn btn-danger" id="sim-reject" ${!s.scanned ? 'disabled' : ''}>${cz ? 'Odmítnout (kódy nesedí)' : 'Reject (Mismatch)'}</button>
              <button class="btn btn-primary" id="sim-confirm-sas" ${!s.scanned || s.mitmDemo ? 'disabled' : ''}>${cz ? 'Potvrdit shodu' : 'Confirm SAS Match'}</button>
            </div>
          </div>
          <div class="sas-pair">
            <div class="sas-device">
              <div class="sas-label">${cz ? 'Mobilní apka' : 'Phone App'}</div>
              <div class="sas-code">${s.scanned ? '482 917' : '--- ---'}</div>
            </div>
            <div class="sas-link ${s.paired ? 'ok' : s.mitmDemo ? 'bad' : ''}">
              ${s.paired ? 'E2EE' : s.mitmDemo ? 'MITM' : 'BLE'}
            </div>
            <div class="sas-device">
              <div class="sas-label">GHOST-CA78</div>
              <div class="sas-code ${s.mitmDemo ? 'bad' : ''}">${s.scanned ? sas : '--- ---'}</div>
            </div>
          </div>
        </div>
      `;
    }

    if (s.active === 2) {
      return `
        <div class="mission-grid">
          <div>
            <h2>${cz ? 'Mise 3: Slepé psaní, layouty a Quick Preset' : 'Mission 3: Blind-type, layouts & Quick Preset'}</h2>
            <p class="muted">${cz ? 'Napiš vlastní text nebo spusť login preset jedním klepnutím. Všimni si, jak layout správně mapuje Z/Y i speciální znaky.' : 'Type custom text or run a 1-tap login preset. Notice how layout profiles map Z/Y and special symbols.'}</p>
            <div class="btn-row">
              <button class="chip ${s.layout === 'cz_qwertz' ? 'active' : ''}" data-layout="cz_qwertz">CZ QWERTZ</button>
              <button class="chip ${s.layout === 'us' ? 'active' : ''}" data-layout="us">US QWERTY</button>
            </div>
            <div class="input-inline" style="margin-top:12px">
              <input id="sim-type-input" type="text" value="${escapeHtml(s.typedText)}" placeholder="${cz ? 'Např. Ahoj@2026' : 'e.g. Hello@2026'}" />
              <button class="btn btn-primary" id="sim-send-text">${cz ? 'Napsat' : 'Type'}</button>
            </div>
            ${s.typeWarning ? `<div class="sim-warn">${escapeHtml(s.typeWarning)}</div>` : ''}
            <div class="btn-row" style="margin-top:10px">
              <button class="btn btn-ghost" id="sim-preset">${cz ? 'Spustit Login Preset' : 'Run Login Preset'}</button>
              <button class="btn btn-ghost" id="sim-clear-pc">${cz ? 'Smazat PC' : 'Clear PC'}</button>
            </div>
          </div>
          <div class="sim-terminal">
            <div class="sim-term-bar"><span>${cz ? 'Cílové PC (USB HID klávesnice)' : 'Target PC (USB HID Keyboard)'}</span><span>${s.layout.toUpperCase()}</span></div>
            <div class="sim-term-body mono-output">${s.pcBuffer ? escapeHtml(s.pcBuffer) : `<span class="dim">${cz ? 'Kurzor čeká na úhozy z donglu...' : 'Cursor waiting for keystrokes from dongle...'}</span>`}<span class="cursor"></span></div>
          </div>
        </div>
      `;
    }

    return `
      <div class="mission-grid">
        <div>
          <h2>${cz ? 'Mise 4: GHOST Link (přihlášení kamaráda bez sdílení hesla)' : 'Mission 4: GHOST Link (log a friend in without sharing the password)'}</h2>
          <p class="muted">${cz ? 'Sdílíte s kamarádem účet (např. Netflix nebo HBO) a nechceš mu heslo jen tak říkat ani posílat v chatu? Oba se spojíte přes GHOST Link a ty ho přihlásíš na dálku přes jeho dongle. Relay server vidí jen zašifrované bajty a kamarád heslo vůbec neuvidí.' : 'Sharing an account like Netflix or HBO with a friend and do not want to tell them your password or paste it in chat? Connect via GHOST Link and log them in remotely through their dongle. The relay only sees encrypted bytes and your friend never sees the password.'}</p>
          <div class="input-inline">
            <input id="sim-link-input" type="text" value="${escapeHtml(s.linkSecret)}" />
            <button class="btn btn-primary" id="sim-link-send">${cz ? 'Zašifrovat &amp; poslat' : 'Encrypt &amp; Send'}</button>
          </div>
          ${s.linkWarning ? `<div class="sim-warn">${escapeHtml(s.linkWarning)}</div>` : ''}
        </div>
        <div class="e2ee-flow">
          <div class="e2ee-node">
            <small>Alice (${cz ? 'odesílatel' : 'sender'})</small>
            <strong>${s.linkWarning || containsBlockedContent(s.linkSecret) ? '[filtered]' : escapeHtml(s.linkSecret || '...')}</strong>
          </div>
          <div class="e2ee-node relay">
            <small>Relay (${cz ? 'slepý server' : 'blind server'})</small>
            <code>${s.linkCipher ? escapeHtml(s.linkCipher) : cz ? 'čeká na zašifrovaný rámec...' : 'waiting for ciphertext...'}</code>
          </div>
          <div class="e2ee-node ok">
            <small>Bob -&gt; USB PC</small>
            <strong>${s.linkDelivered ? `•••••••••••• (${cz ? 'napsáno do PC přes USB' : 'typed into PC via USB'})` : '-'}</strong>
          </div>
        </div>
      </div>
    `;
  }

  private bindMissionEvents(): void {
    // Mission 1
    this.root.querySelector('#sim-boot')?.addEventListener('click', () => {
      this.state.bootHeld = true;
      this.callbacks.onLedColorChange?.(0xf59e0b);
      this.render();
    });
    this.root.querySelector('#sim-flash')?.addEventListener('click', () => {
      this.state.flashing = true;
      this.state.flashPct = 8;
      this.state.flashStage = 'bootloader.bin';
      this.render();
      window.clearInterval(this.flashTimer);
      this.flashTimer = window.setInterval(() => {
        this.state.flashPct = Math.min(100, this.state.flashPct + 14);
        if (this.state.flashPct < 35) this.state.flashStage = 'bootloader.bin';
        else if (this.state.flashPct < 60) this.state.flashStage = 'partitions.csv (ota_0 + ota_1)';
        else this.state.flashStage = 'ghost-firmware.bin';

        if (this.state.flashPct >= 100) {
          window.clearInterval(this.flashTimer);
          this.state.flashing = false;
          this.completeMission(0);
          this.callbacks.onLedColorChange?.(0x38bdf8);
        }
        this.render();
      }, 170);
    });

    // Mission 2
    this.root.querySelector('#sim-scan')?.addEventListener('click', () => {
      this.state.scanned = true;
      this.state.paired = false;
      this.render();
    });
    this.root.querySelector('#sim-mitm')?.addEventListener('click', () => {
      this.state.mitmDemo = !this.state.mitmDemo;
      this.state.paired = false;
      this.callbacks.onLedColorChange?.(this.state.mitmDemo ? 0xef4444 : 0x38bdf8);
      this.render();
    });
    this.root.querySelector('#sim-reject')?.addEventListener('click', () => {
      this.state.scanned = false;
      this.state.mitmDemo = false;
      this.state.paired = false;
      this.render();
    });
    this.root.querySelector('#sim-confirm-sas')?.addEventListener('click', () => {
      this.state.paired = true;
      this.completeMission(1);
      this.callbacks.onLedColorChange?.(0x34d399);
      this.render();
    });

    // Mission 3
    this.root.querySelectorAll<HTMLButtonElement>('[data-layout]').forEach((b) => {
      b.addEventListener('click', () => {
        this.state.layout = b.dataset.layout === 'us' ? 'us' : 'cz_qwertz';
        this.render();
      });
    });
    const cz = this.lang === 'cz';
    const typeInput = this.root.querySelector<HTMLInputElement>('#sim-type-input');
    typeInput?.addEventListener('input', () => {
      this.state.typedText = typeInput.value;
      if (this.state.typeWarning) {
        this.state.typeWarning = '';
        this.root.querySelector('.sim-warn')?.remove();
      }
    });
    const sendTypedText = () => {
      const val = this.state.typedText.trim() || (this.state.layout === 'cz_qwertz' ? 'Ahoj@2026' : 'Hello@2026');
      if (containsBlockedContent(val)) {
        this.state.typeWarning = cz
          ? 'Tento text nelze v demu použít.'
          : 'This text cannot be used in the demo.';
        this.render();
        return;
      }
      this.state.typeWarning = '';
      const prefix = this.state.pcBuffer && !this.state.pcBuffer.endsWith('\n') ? '\n' : '';
      this.state.pcBuffer += `${prefix}[${this.state.layout}] ${val}`;
      this.completeMission(2);
      this.render();
    };
    typeInput?.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') {
        e.preventDefault();
        sendTypedText();
      }
    });
    this.root.querySelector('#sim-send-text')?.addEventListener('click', sendTypedText);
    this.root.querySelector('#sim-preset')?.addEventListener('click', () => {
      this.state.typeWarning = '';
      const prefix = this.state.pcBuffer && !this.state.pcBuffer.endsWith('\n') ? '\n' : '';
      this.state.pcBuffer += `${prefix}user.name\t••••••••••••↵\n`;
      this.completeMission(2);
      this.render();
    });
    this.root.querySelector('#sim-clear-pc')?.addEventListener('click', () => {
      this.state.typeWarning = '';
      this.state.pcBuffer = '';
      this.render();
    });

    // Mission 4 (GHOST Link)
    const linkInput = this.root.querySelector<HTMLInputElement>('#sim-link-input');
    linkInput?.addEventListener('input', () => {
      this.state.linkSecret = linkInput.value;
      if (this.state.linkWarning) {
        this.state.linkWarning = '';
        this.root.querySelector('.sim-warn')?.remove();
      }
    });
    this.root.querySelector('#sim-link-send')?.addEventListener('click', () => {
      const secret = this.state.linkSecret || 'Hunter2!2026';
      if (containsBlockedContent(secret)) {
        this.state.linkWarning = cz
          ? 'Tento text nelze v demu použít.'
          : 'This text cannot be used in the demo.';
        this.render();
        return;
      }
      this.state.linkWarning = '';
      this.state.linkCipher = toFakeHex(secret);
      this.state.linkDelivered = secret;
      this.completeMission(3);
      this.callbacks.onLedColorChange?.(0xa78bfa);
      this.render();
    });
  }
}
