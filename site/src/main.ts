import './styles.css';

import { InteractiveGuide } from './components/InteractiveGuide';
import { DOC_GROUPS, DOC_SECTIONS, type DocSection } from './data/docs';
import { detectInitialLang, saveLang, STRINGS, type Lang } from './data/i18n';
import { DongleScene, type InspectMode, type ProjectedCallout } from './scene/DongleScene';

const GITHUB_URL = 'https://github.com/Skardis/GHOST';
const RELEASES_URL = 'https://github.com/Skardis/GHOST/releases/latest';

let lang: Lang = detectInitialLang();
let activeMode: InspectMode = 'scroll';
let orbitEnabled = false;
let manualLed: number | null = null;
let latestTagLabel = 'v3.2';
let latestReleaseHref = RELEASES_URL;
let guideInstance: InteractiveGuide | null = null;
let docSearchQuery = '';

const appRoot = document.getElementById('app')!;
const sceneCanvas = document.getElementById('scene-canvas') as HTMLCanvasElement;
const calloutLayer = document.getElementById('callout-layer')!;

const LED_SWATCHES = [
  { hex: null, color: '#38bdf8', label: 'Auto' },
  { hex: 0x34d399, color: '#34d399', label: 'Emerald' },
  { hex: 0xa78bfa, color: '#a78bfa', label: 'Violet' },
  { hex: 0xf59e0b, color: '#f59e0b', label: 'Amber' },
  { hex: 0xf43f5e, color: '#f43f5e', label: 'Rose' },
];

// Build callout SVG + DOM once
const calloutSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
calloutSvg.classList.add('callout-svg');
calloutLayer.appendChild(calloutSvg);

const calloutIds: ProjectedCallout['id'][] = ['esp32', 'ledButtons', 'coupler', 'enclosure'];
const calloutEls: Record<ProjectedCallout['id'], HTMLDivElement> = {
  esp32: document.createElement('div'),
  ledButtons: document.createElement('div'),
  coupler: document.createElement('div'),
  enclosure: document.createElement('div'),
};
const calloutLines: Record<ProjectedCallout['id'], SVGLineElement> = {
  esp32: document.createElementNS('http://www.w3.org/2000/svg', 'line'),
  ledButtons: document.createElementNS('http://www.w3.org/2000/svg', 'line'),
  coupler: document.createElementNS('http://www.w3.org/2000/svg', 'line'),
  enclosure: document.createElementNS('http://www.w3.org/2000/svg', 'line'),
};
const calloutDots: Record<ProjectedCallout['id'], SVGCircleElement> = {
  esp32: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  ledButtons: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  coupler: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  enclosure: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
};

for (const id of calloutIds) {
  calloutEls[id].className = 'callout-card';
  calloutEls[id].style.opacity = '0';
  calloutLayer.appendChild(calloutEls[id]);

  calloutLines[id].setAttribute('stroke', 'rgba(56, 189, 248, 0.72)');
  calloutLines[id].setAttribute('stroke-width', '1.5');
  calloutLines[id].setAttribute('stroke-dasharray', '4 3');
  calloutSvg.appendChild(calloutLines[id]);

  calloutDots[id].setAttribute('r', '4');
  calloutDots[id].setAttribute('fill', '#38bdf8');
  calloutSvg.appendChild(calloutDots[id]);
}

function updateCalloutCopy(): void {
  const c = STRINGS[lang].callouts;
  for (const id of calloutIds) {
    calloutEls[id].innerHTML = `
      <h4>${c[id].title}</h4>
      <div class="callout-spec">${c[id].spec}</div>
      <p>${c[id].desc}</p>
    `;
  }
}

function parseRoute(): { view: 'home' | 'guide' | 'docs'; slug: string } {
  const p = window.location.pathname.replace(/\/+$/, '') || '/';
  if (p === '/guide') return { view: 'guide', slug: '' };
  if (p === '/privacy') return { view: 'docs', slug: 'privacy' };
  if (p === '/docs') return { view: 'docs', slug: 'overview' };
  if (p.startsWith('/docs/')) {
    const slug = p.slice(6);
    const match = DOC_SECTIONS.find((d) => d.slug === slug);
    return { view: 'docs', slug: match ? match.slug : 'overview' };
  }
  return { view: 'home', slug: '' };
}

function updateCalloutPositions(callouts: ProjectedCallout[], explodeAmount: number): void {
  const route = parseRoute();
  const showCallouts =
    route.view === 'home' && explodeAmount > 0.45 && window.innerWidth >= 920;

  const alpha = showCallouts ? Math.min(1, (explodeAmount - 0.45) / 0.4) : 0;
  calloutLayer.style.display = alpha > 0.02 ? 'block' : 'none';
  if (alpha <= 0.02) return;

  const w = window.innerWidth;
  const h = window.innerHeight;

  const cardTargets: Record<ProjectedCallout['id'], { cx: number; cy: number }> = {
    esp32: { cx: Math.max(24, w * 0.05), cy: Math.max(92, h * 0.2) },
    enclosure: { cx: Math.max(24, w * 0.05), cy: Math.min(h - 240, h * 0.54) },
    ledButtons: { cx: Math.min(w - 272, w * 0.74), cy: Math.max(92, h * 0.18) },
    coupler: { cx: Math.min(w - 272, w * 0.74), cy: Math.min(h - 240, h * 0.54) },
  };

  for (const pt of callouts) {
    const card = calloutEls[pt.id];
    const line = calloutLines[pt.id];
    const dot = calloutDots[pt.id];
    const t = cardTargets[pt.id];
    const isLeft = pt.id === 'esp32' || pt.id === 'enclosure';

    card.style.left = `${t.cx}px`;
    card.style.top = `${t.cy}px`;
    card.style.opacity = `${pt.visible ? alpha : 0}`;

    const lineX2 = isLeft ? t.cx + 248 : t.cx;
    const lineY2 = t.cy + 36;
    line.setAttribute('x1', `${pt.x}`);
    line.setAttribute('y1', `${pt.y}`);
    line.setAttribute('x2', `${lineX2}`);
    line.setAttribute('y2', `${lineY2}`);
    line.setAttribute('opacity', `${pt.visible ? alpha : 0}`);

    dot.setAttribute('cx', `${pt.x}`);
    dot.setAttribute('cy', `${pt.y}`);
    dot.setAttribute('opacity', `${pt.visible ? alpha : 0}`);
  }
}

const scene = new DongleScene(sceneCanvas, updateCalloutPositions);
updateCalloutCopy();

function navigate(path: string): void {
  if (window.location.pathname !== path) {
    window.history.pushState({}, '', path);
  }
  window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
  renderApp();
}

function syncScrollToScene(): void {
  const route = parseRoute();
  if (route.view !== 'home') return;
  const sections = Array.from(document.querySelectorAll<HTMLElement>('[data-chapter]'));
  if (sections.length === 0) return;

  const vh = window.innerHeight;
  const mid = vh * 0.45;
  let activeChapter = 0;
  let progress = 0;

  for (const sec of sections) {
    const rect = sec.getBoundingClientRect();
    const ch = Number(sec.dataset.chapter ?? '0');
    if (rect.top <= mid && rect.bottom >= mid) {
      activeChapter = ch;
      progress = Math.max(0, Math.min(1, (mid - rect.top) / Math.max(1, rect.height)));
      break;
    }
    if (rect.top < mid) {
      activeChapter = ch;
      progress = 1;
    }
  }
  scene.setScrollState(activeChapter, progress);
}

window.addEventListener('scroll', syncScrollToScene, { passive: true });
window.addEventListener('popstate', () => renderApp());

function renderNavbar(activeView: 'home' | 'guide' | 'docs', activeSlug: string): string {
  const t = STRINGS[lang].nav;
  return `
    <header class="navbar">
      <a class="brand" href="/" data-nav="/">
        <img src="/favicon.svg" alt="GHOST" />
        <span>GHOST</span>
      </a>
      <nav class="nav-links">
        <a class="nav-link ${activeView === 'home' ? 'active' : ''}" href="/" data-nav="/">${t.overview}</a>
        <a class="nav-link ${activeView === 'guide' ? 'active' : ''}" href="/guide" data-nav="/guide">${t.guide}</a>
        <a class="nav-link ${activeView === 'docs' && activeSlug !== 'privacy' ? 'active' : ''}" href="/docs" data-nav="/docs">${t.docs}</a>
        <a class="nav-link ${activeView === 'docs' && activeSlug === 'privacy' ? 'active' : ''}" href="/privacy" data-nav="/privacy">${t.privacy}</a>
      </nav>
      <div class="nav-actions">
        <div class="lang-toggle" role="group" aria-label="Language">
          <button data-lang="en" class="${lang === 'en' ? 'active' : ''}">EN</button>
          <button data-lang="cz" class="${lang === 'cz' ? 'active' : ''}">CZ</button>
        </div>
        <a class="btn btn-primary btn-sm" href="${latestReleaseHref}" target="_blank" rel="noopener">${t.download} ${latestTagLabel}</a>
      </div>
    </header>
  `;
}

function renderFooter(): string {
  const f = STRINGS[lang].footer;
  return `
    <footer class="site-footer">
      <div><strong>GHOST</strong> · ${f.tagline}</div>
      <div class="footer-links">
        <a href="${GITHUB_URL}" target="_blank" rel="noopener">${f.github}</a>
        <a href="${RELEASES_URL}" target="_blank" rel="noopener">${f.releases}</a>
        <a href="/privacy" data-nav="/privacy">${f.privacy}</a>
      </div>
    </footer>
  `;
}

function renderToolbar(): string {
  const tb = STRINGS[lang].toolbar;
  return `
    <div class="inspect-toolbar" role="toolbar" aria-label="3D controls">
      <button data-mode="scroll" class="${activeMode === 'scroll' ? 'active' : ''}">${tb.scroll}</button>
      <button data-mode="assembled" class="${activeMode === 'assembled' ? 'active' : ''}">${tb.assembled}</button>
      <button data-mode="exploded" class="${activeMode === 'exploded' ? 'active' : ''}">${tb.exploded}</button>
      <button data-mode="xray" class="${activeMode === 'xray' ? 'active' : ''}">${tb.xray}</button>
      <span class="tb-sep"></span>
      <button id="toggle-orbit" class="${orbitEnabled ? 'orbit-on' : ''}">${orbitEnabled ? tb.orbitActive : tb.orbit}</button>
      <span class="tb-sep"></span>
      ${LED_SWATCHES.map(
        (s) =>
          `<button class="led-dot ${manualLed === s.hex ? 'active' : ''}" data-led="${s.hex ?? 'auto'}" title="${tb.led}: ${s.label}" style="background:${s.color}"></button>`,
      ).join('')}
    </div>
  `;
}

function renderHome(): string {
  const s = STRINGS[lang];
  return `
    <main>
      <!-- Chapter 0: Hero -->
      <section class="chapter chapter-left" data-chapter="0">
        <div class="hero-block">
          <div class="hero-badge">${s.hero.badge}</div>
          <h1>${s.hero.title}</h1>
          <p>${s.hero.subtitle}</p>
          <div class="btn-row">
            <a class="btn btn-primary" href="/guide" data-nav="/guide">${s.hero.ctaGuide}</a>
            <a class="btn btn-ghost" href="${latestReleaseHref}" target="_blank" rel="noopener">⬇ ${s.hero.ctaDownload} (${latestTagLabel})</a>
            <a class="btn btn-ghost" href="/docs" data-nav="/docs">${s.hero.ctaDocs}</a>
          </div>
          <div class="scroll-hint">↓ ${s.hero.scrollHint}</div>
        </div>
      </section>

      <!-- Chapter 1: Wireless HID -->
      <section class="chapter chapter-right" data-chapter="1">
        <div class="story-card glass-panel">
          <div class="eyebrow">${s.chapters.hid.eyebrow}</div>
          <h2>${s.chapters.hid.title}</h2>
          <p>${s.chapters.hid.body}</p>
          <ul class="feature-list">
            ${s.chapters.hid.bullets.map((b) => `<li>${b}</li>`).join('')}
          </ul>
        </div>
      </section>

      <!-- Chapter 2: Security & X-Ray -->
      <section class="chapter chapter-left" data-chapter="2">
        <div class="story-card glass-panel">
          <div class="eyebrow">${s.chapters.security.eyebrow}</div>
          <h2>${s.chapters.security.title}</h2>
          <p>${s.chapters.security.body}</p>
          <ul class="feature-list">
            ${s.chapters.security.bullets.map((b) => `<li>${b}</li>`).join('')}
          </ul>
        </div>
      </section>

      <!-- Chapter 3: Exploded Build View with Live 3D Callouts -->
      <section class="chapter chapter-explode" data-chapter="3">
        <div class="story-card-wide glass-panel">
          <div class="eyebrow">${s.chapters.build.eyebrow}</div>
          <h2>${s.chapters.build.title}</h2>
          <p>${s.chapters.build.body}</p>
          <div class="btn-row" style="justify-content:center">
            <a class="btn btn-primary" href="/downloads/ghost-case.stl" download>⬇ ${s.chapters.build.dlStl}</a>
            <a class="btn btn-ghost" href="/downloads/ghost-case.scad" download>⬇ ${s.chapters.build.dlScad}</a>
            <a class="btn btn-accent" href="/docs/hardware" data-nav="/docs/hardware">${s.chapters.build.openDocs} →</a>
          </div>
        </div>
      </section>

      <!-- Chapter 4: Guide & Docs Hub -->
      <section class="chapter chapter-center" data-chapter="4">
        <div style="max-width:680px">
          <div class="eyebrow">${s.chapters.next.eyebrow}</div>
          <h2 style="font-size:clamp(26px,3.4vw,40px);margin:0 0 12px">${s.chapters.next.title}</h2>
          <p style="color:var(--muted);margin:0">${s.chapters.next.body}</p>
        </div>
        <div class="next-cards">
          <div class="next-card glass-panel">
            <h3>${s.chapters.next.guideTitle}</h3>
            <p>${s.chapters.next.guideDesc}</p>
            <a class="btn btn-primary" href="/guide" data-nav="/guide">${s.chapters.next.guideBtn}</a>
          </div>
          <div class="next-card glass-panel">
            <h3>${s.chapters.next.docsTitle}</h3>
            <p>${s.chapters.next.docsDesc}</p>
            <a class="btn btn-ghost" href="/docs" data-nav="/docs">${s.chapters.next.docsBtn}</a>
          </div>
        </div>
      </section>
    </main>
    ${renderFooter()}
    ${renderToolbar()}
  `;
}

function renderDocs(slug: string): string {
  const ds = STRINGS[lang].docs;
  const q = docSearchQuery.trim().toLowerCase();
  const filtered = q
    ? DOC_SECTIONS.filter((sec) => {
        const hay = `${sec.title[lang]} ${sec.summary[lang]} ${sec.keywords} ${sec.html[lang]}`.toLowerCase();
        return hay.includes(q);
      })
    : DOC_SECTIONS;

  const current: DocSection =
    DOC_SECTIONS.find((sec) => sec.slug === slug) ?? DOC_SECTIONS[0];

  const grouped = (['start', 'build', 'software', 'advanced', 'legal'] as const)
    .map((g) => ({
      group: g,
      label: DOC_GROUPS[g][lang],
      items: filtered.filter((s) => s.group === g),
    }))
    .filter((g) => g.items.length > 0);

  return `
    <main class="page-wrap">
      <div class="docs-layout">
        <aside class="docs-sidebar glass-panel">
          <input
            id="docs-search-input"
            class="docs-search"
            type="search"
            value="${docSearchQuery.replace(/"/g, '&quot;')}"
            placeholder="${ds.searchPlaceholder}"
          />
          ${
            grouped.length === 0
              ? `<div class="dim" style="font-size:12.5px">${ds.noResults}</div>`
              : grouped
                  .map(
                    (g) => `
                    <div class="docs-group-title">${g.label}</div>
                    ${g.items
                      .map(
                        (item) =>
                          `<a class="docs-nav-item ${item.slug === current.slug ? 'active' : ''}" href="/docs/${item.slug}" data-nav="/docs/${item.slug}">${item.title[lang]}</a>`,
                      )
                      .join('')}
                  `,
                  )
                  .join('')
          }
        </aside>
        <article class="docs-article glass-panel">
          <div class="eyebrow">${DOC_GROUPS[current.group][lang]}</div>
          <h1>${current.title[lang]}</h1>
          <p class="docs-summary">${current.summary[lang]}</p>
          ${current.html[lang]}
        </article>
      </div>
    </main>
    ${renderFooter()}
  `;
}

function renderApp(): void {
  if (guideInstance) {
    guideInstance.destroy();
    guideInstance = null;
  }

  const route = parseRoute();
  updateCalloutCopy();

  if (route.view === 'home') {
    scene.setDimmed(false);
    scene.setInspectMode(activeMode);
    appRoot.innerHTML = renderNavbar('home', '') + renderHome();
    syncScrollToScene();
  } else if (route.view === 'guide') {
    scene.setDimmed(true);
    scene.setOrbitEnabled(false);
    orbitEnabled = false;
    appRoot.innerHTML =
      renderNavbar('guide', '') +
      `<main class="page-wrap"><div id="guide-mount"></div></main>` +
      renderFooter();
    const mount = document.getElementById('guide-mount')!;
    guideInstance = new InteractiveGuide(mount, lang, {
      onLedColorChange: (hex) => scene.setLedColor(hex),
      onModeHint: (m) => scene.setInspectMode(m),
    });
  } else {
    scene.setDimmed(true);
    scene.setOrbitEnabled(false);
    orbitEnabled = false;
    appRoot.innerHTML = renderNavbar('docs', route.slug) + renderDocs(route.slug);
    bindDocsEvents();
  }

  bindGlobalEvents();
}

function bindDocsEvents(): void {
  const input = document.getElementById('docs-search-input') as HTMLInputElement | null;
  input?.addEventListener('input', () => {
    docSearchQuery = input.value;
    const pos = input.selectionStart ?? docSearchQuery.length;
    renderApp();
    const nextInput = document.getElementById('docs-search-input') as HTMLInputElement | null;
    if (nextInput) {
      nextInput.focus();
      nextInput.setSelectionRange(pos, pos);
    }
  });

  // Add copy buttons to all code blocks
  const ds = STRINGS[lang].docs;
  document.querySelectorAll('.docs-article pre').forEach((pre) => {
    const btn = document.createElement('button');
    btn.className = 'copy-btn';
    btn.textContent = ds.copy;
    btn.addEventListener('click', () => {
      const code = pre.querySelector('code')?.textContent ?? pre.textContent ?? '';
      navigator.clipboard?.writeText(code.trim()).then(() => {
        btn.textContent = ds.copied;
        window.setTimeout(() => {
          btn.textContent = ds.copy;
        }, 1600);
      });
    });
    pre.appendChild(btn);
  });
}

function bindGlobalEvents(): void {
  document.querySelectorAll<HTMLAnchorElement>('a[data-nav]').forEach((a) => {
    a.addEventListener('click', (e) => {
      e.preventDefault();
      navigate(a.dataset.nav || '/');
    });
  });

  document.querySelectorAll<HTMLButtonElement>('[data-lang]').forEach((btn) => {
    btn.addEventListener('click', () => {
      const next = btn.dataset.lang === 'cz' ? 'cz' : 'en';
      if (next === lang) return;
      lang = next;
      saveLang(lang);
      document.documentElement.lang = lang === 'cz' ? 'cs' : 'en';
      renderApp();
    });
  });

  document.querySelectorAll<HTMLButtonElement>('.inspect-toolbar button[data-mode]').forEach((btn) => {
    btn.addEventListener('click', () => {
      activeMode = (btn.dataset.mode as InspectMode) || 'scroll';
      scene.setInspectMode(activeMode);
      document.querySelectorAll('.inspect-toolbar button[data-mode]').forEach((b) => {
        b.classList.toggle('active', b === btn);
      });
    });
  });

  document.getElementById('toggle-orbit')?.addEventListener('click', (e) => {
    orbitEnabled = !orbitEnabled;
    scene.setOrbitEnabled(orbitEnabled);
    const btn = e.currentTarget as HTMLButtonElement;
    btn.classList.toggle('orbit-on', orbitEnabled);
    btn.textContent = orbitEnabled
      ? STRINGS[lang].toolbar.orbitActive
      : STRINGS[lang].toolbar.orbit;
  });

  document.querySelectorAll<HTMLButtonElement>('.led-dot').forEach((btn) => {
    btn.addEventListener('click', () => {
      const raw = btn.dataset.led;
      manualLed = raw && raw !== 'auto' ? Number(raw) : null;
      scene.setLedColor(manualLed);
      document.querySelectorAll('.led-dot').forEach((b) => b.classList.toggle('active', b === btn));
    });
  });
}

// Best-effort fetch latest GitHub release tag (graceful fallback if private or offline)
fetch('https://api.github.com/repos/Skardis/GHOST/releases/latest')
  .then((r) => (r.ok ? r.json() : null))
  .then((data: { tag_name?: string; html_url?: string } | null) => {
    if (data?.tag_name) {
      latestTagLabel = data.tag_name;
      if (data.html_url) latestReleaseHref = data.html_url;
      document.querySelectorAll<HTMLAnchorElement>(`a[href="${RELEASES_URL}"]`).forEach((a) => {
        a.href = latestReleaseHref;
      });
    }
  })
  .catch(() => {
    // stay on default v3.2 / latest link
  });

document.documentElement.lang = lang === 'cz' ? 'cs' : 'en';
renderApp();
