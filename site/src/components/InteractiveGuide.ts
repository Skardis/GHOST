import type { Lang } from '../data/i18n';

export interface GuideCallbacks {
  onLedColorChange?: (hex: number | null) => void;
  onModeHint?: (mode: 'assembled' | 'exploded' | 'xray' | 'scroll') => void;
}

interface MissionState {
  completed: Set<number>;
  active: number;
  // Mission 1: Flash
  board: 's3-zero' | 'devkit';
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
  // Mission 4: Scroll
  scrollMode: 'hires' | 'classic';
  scrollPos: number;
  scrollEvents: number;
  // Mission 5: GHOST Link E2EE
  linkSecret: string;
  linkCipher: string;
  linkDelivered: string;
}

const TOTAL_MISSIONS = 5;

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
    board: 's3-zero',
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
    scrollMode: 'hires',
    scrollPos: 0,
    scrollEvents: 0,
    linkSecret: 'Hunter2!2026',
    linkCipher: '',
    linkDelivered: '',
  };
  private flashTimer = 0;

  constructor(root: HTMLElement, lang: Lang, callbacks: GuideCallbacks = {}) {
    this.root = root;
    this.lang = lang;
    this.callbacks = callbacks;
    this.render();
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
    } else if (idx === 3) {
      this.callbacks.onModeHint?.('assembled');
      this.callbacks.onLedColorChange?.(0x22d3ee);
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
      ? ['1. Flash & Boot', '2. BLE & SAS', '3. Slepé psaní', '4. 12× Scroll', '5. GHOST Link']
      : ['1. Flash & Boot', '2. BLE & SAS', '3. Blind-Type', '4. 12× Scroll', '5. GHOST Link'];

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
            ← ${cz ? 'Předchozí' : 'Previous'}
          </button>
          <span class="guide-tip">
            ${
              this.state.completed.size === TOTAL_MISSIONS
                ? cz
                  ? 'Všech 5 misí dokončeno. Můžeš pokračovat do Dokumentace nebo stáhnout aplikaci.'
                  : 'All 5 missions completed. Ready for Docs or Downloads.'
                : cz
                  ? 'Tip: sleduj barvu LED na 3D donglu v pozadí.'
                  : 'Tip: watch the 3D dongle LED react in the background.'
            }
          </span>
          <button class="btn btn-primary" id="guide-next" ${this.state.active === TOTAL_MISSIONS - 1 ? 'disabled' : ''}>
            ${cz ? 'Další mise' : 'Next Mission'} →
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
            <p class="muted">${cz ? 'Vyber svou desku, přepni ji do ROM download režimu tlačítkem BOOT a nahraj dual-slot OTA tabulku + firmware.' : 'Choose your board, enter ROM download mode with the BOOT button, and flash the dual-slot OTA table + firmware.'}</p>
            <div class="btn-row">
              <button class="chip ${s.board === 's3-zero' ? 'active' : ''}" data-board="s3-zero">ESP32-S3-Zero</button>
              <button class="chip ${s.board === 'devkit' ? 'active' : ''}" data-board="devkit">ESP32-S3-DevKit</button>
            </div>
            <div class="btn-row" style="margin-top:14px">
              <button class="btn ${s.bootHeld ? 'btn-accent' : 'btn-ghost'}" id="sim-boot">
                ${s.bootHeld ? (cz ? '✓ BOOT podržen (DFU ready)' : '✓ BOOT active (DFU ready)') : cz ? '1. Podrž BOOT + připoj USB' : '1. Hold BOOT + plug USB'}
              </button>
              <button class="btn btn-primary" id="sim-flash" ${!s.bootHeld || s.flashing ? 'disabled' : ''}>
                ${s.flashing ? (cz ? 'Nahrávám...' : 'Flashing...') : cz ? '2. Flashovat firmware' : '2. Flash Firmware'}
              </button>
            </div>
          </div>
          <div class="sim-terminal">
            <div class="sim-term-bar"><span>espflash · ${s.board === 's3-zero' ? 'board-s3-zero' : 'board-devkit'}</span><span class="sim-led ${s.flashPct >= 100 ? 'ok' : s.bootHeld ? 'warn' : ''}"></span></div>
            <div class="sim-term-body">
              ${
                !s.bootHeld && s.flashPct === 0
                  ? `<span class="dim">$ ${cz ? 'Čekám na BOOT režim...' : 'Waiting for BOOT download mode...'}</span>`
                  : s.flashPct === 0
                    ? `<span class="ok">$ ROM download mode detected on /dev/ttyACM0</span>`
                    : `<div>$ writing ${escapeHtml(s.flashStage)}</div>
                       <div class="sim-bar"><div class="sim-bar-fill" style="width:${s.flashPct}%"></div></div>
                       <div>${s.flashPct}% ${s.flashPct >= 100 ? '<span class="ok">— Verified &amp; BLE advertising GHOST-CA78!</span>' : ''}</div>`
              }
            </div>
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
              <button class="btn btn-primary" id="sim-confirm-sas" ${!s.scanned || s.mitmDemo ? 'disabled' : ''}>${cz ? '✓ Potvrdit shodu' : '✓ Confirm SAS Match'}</button>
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
            <p class="muted">${cz ? 'Napiš vlastní text nebo spusť login preset jedním klepnutím — všimni si, jak layout správně mapuje Z/Y i speciální znaky.' : 'Type custom text or run a 1-tap login preset — notice how layout profiles map Z/Y and special symbols.'}</p>
            <div class="btn-row">
              <button class="chip ${s.layout === 'cz_qwertz' ? 'active' : ''}" data-layout="cz_qwertz">CZ QWERTZ</button>
              <button class="chip ${s.layout === 'us' ? 'active' : ''}" data-layout="us">US QWERTY</button>
            </div>
            <div class="input-inline" style="margin-top:12px">
              <input id="sim-type-input" type="text" value="${escapeHtml(s.typedText)}" placeholder="${cz ? 'Např. Ahoj@2026' : 'e.g. Hello@2026'}" />
              <button class="btn btn-primary" id="sim-send-text">${cz ? 'Napsat' : 'Type'}</button>
            </div>
            <div class="btn-row" style="margin-top:10px">
              <button class="btn btn-ghost" id="sim-preset">${cz ? 'Spustit Login Preset' : 'Run Login Preset'}</button>
              <button class="btn btn-ghost" id="sim-clear-pc">${cz ? 'Smazat PC' : 'Clear PC'}</button>
            </div>
          </div>
          <div class="sim-terminal">
            <div class="sim-term-bar"><span>${cz ? 'Cílové PC (USB HID klávesnice)' : 'Target PC (USB HID Keyboard)'}</span><span>${s.layout.toUpperCase()}</span></div>
            <div class="sim-term-body mono-output">
              ${s.pcBuffer ? escapeHtml(s.pcBuffer) : `<span class="dim">${cz ? 'Kurzor čeká na úhozy z donglu...' : 'Cursor waiting for keystrokes from dongle...'}</span>`}<span class="cursor"></span>
            </div>
          </div>
        </div>
      `;
    }

    if (s.active === 3) {
      const modeName = s.scrollMode === 'hires'
        ? (cz ? 'High-Res (12x)' : 'High-Res (12x)')
        : (cz ? 'Klasické kolečko' : 'Classic Wheel');
      const lines = Array.from({ length: 24 }, (_, i) =>
        `<div class="scroll-row"><span>${String(i + 1).padStart(2, '0')}</span><span>${cz ? `Ukázkový řádek dokumentu — režim ${modeName}` : `Sample document line — ${modeName} mode`}</span></div>`,
      ).join('');
      return `
        <div class="mission-grid">
          <div>
            <h2>${cz ? 'Mise 4: Porovnej klasické kolečko vs. High-Res scroll' : 'Mission 4: Compare Classic Wheel vs. High-Res Scroll'}</h2>
            <p class="muted">${cz ? 'Scrolluj nebo táhni v ploše vpravo a přepínej režim. Klasické kolečko skáče po celých zubech, High-Res posouvá plynule po zlomcích.' : 'Scroll or drag inside the pad on the right and switch modes. Classic wheels jump in coarse notches; High-Res glides smoothly.'}</p>
            <div class="btn-row">
              <button class="chip ${s.scrollMode === 'hires' ? 'active' : ''}" data-scroll="hires">${cz ? 'High-Res (12x)' : 'High-Res (12x)'}</button>
              <button class="chip ${s.scrollMode === 'classic' ? 'active' : ''}" data-scroll="classic">${cz ? 'Klasické kolečko' : 'Classic Wheel'}</button>
            </div>
            <div class="scroll-stats">
              <div><small>${cz ? 'Pozice' : 'Offset'}</small><strong>${Math.round(s.scrollPos)} px</strong></div>
              <div><small>${cz ? 'Události' : 'Events'}</small><strong>${s.scrollEvents}</strong></div>
            </div>
          </div>
          <div class="sim-scroll-box" id="sim-scroll-pad">
            <div class="sim-scroll-inner" style="transform: translateY(${-s.scrollPos}px); transition: transform ${s.scrollMode === 'hires' ? '0.04s linear' : '0.0s'};">
              ${lines}
            </div>
            <div class="sim-scroll-hint">${cz ? 'Scrolluj kolečkem nebo tahem prstu' : 'Use mouse wheel or drag vertically'}</div>
          </div>
        </div>
      `;
    }

    return `
      <div class="mission-grid">
        <div>
          <h2>${cz ? 'Mise 5: GHOST Link E2EE vzdálený tunel' : 'Mission 5: GHOST Link E2EE remote tunnel'}</h2>
          <p class="muted">${cz ? 'Napiš tajný údaj u Alice a pošli ho Bobovi. Relay server přeposílá pouze nečitelné bajty — rozšifruje je až Bobův telefon a odešle přes USB dongle.' : 'Send a secret from Alice to Bob. The relay server only sees opaque ciphertext — Bob’s phone decrypts it and blind-types through his USB dongle.'}</p>
          <div class="input-inline">
            <input id="sim-link-input" type="text" value="${escapeHtml(s.linkSecret)}" />
            <button class="btn btn-primary" id="sim-link-send">${cz ? 'Zašifrovat &amp; poslat' : 'Encrypt &amp; Send'}</button>
          </div>
        </div>
        <div class="e2ee-flow">
          <div class="e2ee-node">
            <small>Alice (${cz ? 'odesílatel' : 'sender'})</small>
            <strong>${escapeHtml(s.linkSecret || '...')}</strong>
          </div>
          <div class="e2ee-node relay">
            <small>Relay (${cz ? 'slepý server' : 'blind server'})</small>
            <code>${s.linkCipher ? escapeHtml(s.linkCipher) : cz ? 'čeká na zašifrovaný rámec...' : 'waiting for ciphertext...'}</code>
          </div>
          <div class="e2ee-node ok">
            <small>Bob → USB PC</small>
            <strong>${s.linkDelivered ? escapeHtml(s.linkDelivered) : '—'}</strong>
          </div>
        </div>
      </div>
    `;
  }

  private bindMissionEvents(): void {
    // Mission 1
    this.root.querySelectorAll<HTMLButtonElement>('[data-board]').forEach((b) => {
      b.addEventListener('click', () => {
        this.state.board = b.dataset.board === 'devkit' ? 'devkit' : 's3-zero';
        this.render();
      });
    });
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
    const typeInput = this.root.querySelector<HTMLInputElement>('#sim-type-input');
    typeInput?.addEventListener('input', () => {
      this.state.typedText = typeInput.value;
    });
    this.root.querySelector('#sim-send-text')?.addEventListener('click', () => {
      const val = this.state.typedText.trim() || (this.state.layout === 'cz_qwertz' ? 'Ahoj@2026' : 'Hello@2026');
      this.state.pcBuffer += (this.state.pcBuffer ? '\n' : '') + `[${this.state.layout}] ${val}`;
      this.completeMission(2);
      this.render();
    });
    this.root.querySelector('#sim-preset')?.addEventListener('click', () => {
      this.state.pcBuffer += (this.state.pcBuffer ? '\n' : '') + 'martin.skarda\t••••••••••••↵';
      this.completeMission(2);
      this.render();
    });
    this.root.querySelector('#sim-clear-pc')?.addEventListener('click', () => {
      this.state.pcBuffer = '';
      this.render();
    });

    // Mission 4
    this.root.querySelectorAll<HTMLButtonElement>('[data-scroll]').forEach((b) => {
      b.addEventListener('click', () => {
        this.state.scrollMode = b.dataset.scroll === 'classic' ? 'classic' : 'hires';
        this.render();
      });
    });
    const scrollPad = this.root.querySelector<HTMLElement>('#sim-scroll-pad');
    if (scrollPad) {
      let dragging = false;
      let lastY = 0;
      const applyScroll = (deltaY: number) => {
        const step =
          this.state.scrollMode === 'hires'
            ? deltaY * 0.65
            : Math.sign(deltaY) * Math.max(1, Math.round(Math.abs(deltaY) / 48)) * 84;
        const prevPos = this.state.scrollPos;
        this.state.scrollPos = Math.max(0, Math.min(540, this.state.scrollPos + step));
        if (this.state.scrollPos !== prevPos) {
          this.state.scrollEvents += 1;
        }
        if (this.state.scrollEvents >= 3) {
          this.completeMission(3);
        }
        const inner = scrollPad.querySelector<HTMLElement>('.sim-scroll-inner');
        if (inner) inner.style.transform = `translateY(${-this.state.scrollPos}px)`;
        const stats = this.root.querySelectorAll('.scroll-stats strong');
        if (stats[0]) stats[0].textContent = `${Math.round(this.state.scrollPos)} px`;
        if (stats[1]) stats[1].textContent = `${this.state.scrollEvents}`;
      };
      scrollPad.addEventListener(
        'wheel',
        (e) => {
          e.preventDefault();
          applyScroll(e.deltaY);
        },
        { passive: false },
      );
      scrollPad.addEventListener('pointerdown', (e) => {
        dragging = true;
        lastY = e.clientY;
      });
      scrollPad.addEventListener('pointermove', (e) => {
        if (!dragging) return;
        const dy = lastY - e.clientY;
        lastY = e.clientY;
        if (Math.abs(dy) >= (this.state.scrollMode === 'hires' ? 2 : 18)) {
          applyScroll(dy);
        }
      });
      scrollPad.addEventListener('pointerup', () => {
        dragging = false;
      });
      scrollPad.addEventListener('pointerleave', () => {
        dragging = false;
      });
    }

    // Mission 5
    const linkInput = this.root.querySelector<HTMLInputElement>('#sim-link-input');
    linkInput?.addEventListener('input', () => {
      this.state.linkSecret = linkInput.value;
    });
    this.root.querySelector('#sim-link-send')?.addEventListener('click', () => {
      const secret = this.state.linkSecret || 'Hunter2!2026';
      this.state.linkCipher = toFakeHex(secret);
      this.state.linkDelivered = secret;
      this.completeMission(4);
      this.callbacks.onLedColorChange?.(0xa78bfa);
      this.render();
    });
  }
}
