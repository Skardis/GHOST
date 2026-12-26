import './styles.css';

import { InteractiveGuide } from './components/InteractiveGuide';
import { WebFlasher } from './components/WebFlasher';
import { DOC_GROUPS, DOC_SECTIONS, type DocSection } from './data/docs';
import { detectInitialLang, saveLang, STRINGS, type Lang } from './data/i18n';
import { DongleScene, type ProjectedCallout } from './scene/DongleScene';
import { highlightElementMatches, searchDocs } from './utils/docSearch';

const GITHUB_URL = 'https://github.com/Skardis/GHOST';
const RELEASES_URL = 'https://github.com/Skardis/GHOST/releases';
const IS_LOCAL_DEV =
  window.location.hostname === 'localhost' || window.location.hostname === '127.0.0.1';

interface DownloadCatalog {
  appTag: string | null;
  firmwareTag: string | null;
  assets: Record<string, { tag: string; size: number; url: string }>;
}

let lang: Lang = detectInitialLang();
let guideInstance: InteractiveGuide | null = null;
let flasherInstance: WebFlasher | null = null;
let docSearchQuery = '';
let docMatchMarks: HTMLElement[] = [];
let docActiveMatchIdx = -1;
let downloadModalOpen = false;
let mobileMenuOpen = false;
let currentScrollU = 0;
let calloutAlpha = 0;
let lastCalloutTime = performance.now();
let catalog: DownloadCatalog | null = null;

const appRoot = document.getElementById('app')!;
const sceneCanvas = document.getElementById('scene-canvas') as HTMLCanvasElement;
const calloutLayer = document.getElementById('callout-layer')!;

let cachedFooterSlot: HTMLElement | null = null;
let cachedFooterEl: HTMLElement | null = null;
let isFooterPinned = false;

function measureFooterSlot(): void {
  if (!cachedFooterSlot || !cachedFooterEl) return;
  const h = cachedFooterEl.offsetHeight;
  if (h > 0) cachedFooterSlot.style.minHeight = `${h}px`;
}

function updateFooterPin(): void {
  if (!cachedFooterEl) return;
  const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
  const atBottom = maxScroll === 0 || window.scrollY >= maxScroll - 2;
  if (atBottom !== isFooterPinned) {
    cachedFooterEl.classList.toggle('is-bottom-pinned', atBottom);
    isFooterPinned = atBottom;
  }
}

const CALLOUT_COLORS: Record<ProjectedCallout['id'], string> = {
  enclosure: '#38bdf8',
  esp32: '#34d399',
  coupler: '#f59e0b',
  ledButtons: '#a78bfa',
};

// Build callout SVG + DOM once
const calloutSvg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
calloutSvg.classList.add('callout-svg');
calloutLayer.appendChild(calloutSvg);

const calloutIds: ProjectedCallout['id'][] = ['enclosure', 'esp32', 'coupler', 'ledButtons'];
const calloutEls: Record<ProjectedCallout['id'], HTMLDivElement> = {
  enclosure: document.createElement('div'),
  esp32: document.createElement('div'),
  coupler: document.createElement('div'),
  ledButtons: document.createElement('div'),
};
const calloutLines: Record<ProjectedCallout['id'], SVGPolylineElement> = {
  enclosure: document.createElementNS('http://www.w3.org/2000/svg', 'polyline'),
  esp32: document.createElementNS('http://www.w3.org/2000/svg', 'polyline'),
  coupler: document.createElementNS('http://www.w3.org/2000/svg', 'polyline'),
  ledButtons: document.createElementNS('http://www.w3.org/2000/svg', 'polyline'),
};
const calloutHalos: Record<ProjectedCallout['id'], SVGCircleElement> = {
  enclosure: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  esp32: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  coupler: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  ledButtons: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
};
const calloutDots: Record<ProjectedCallout['id'], SVGCircleElement> = {
  enclosure: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  esp32: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  coupler: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
  ledButtons: document.createElementNS('http://www.w3.org/2000/svg', 'circle'),
};

for (const id of calloutIds) {
  const accent = CALLOUT_COLORS[id];
  const isLeft = id === 'enclosure' || id === 'esp32';
  calloutEls[id].className = `callout-card ${isLeft ? 'callout-left' : 'callout-right'}`;
  calloutEls[id].style.setProperty('--callout-accent', accent);
  calloutEls[id].style.opacity = '0';
  calloutLayer.appendChild(calloutEls[id]);

  calloutLines[id].setAttribute('fill', 'none');
  calloutLines[id].setAttribute('stroke', accent);
  calloutLines[id].setAttribute('stroke-width', '1.6');
  calloutLines[id].setAttribute('stroke-opacity', '0.85');
  calloutSvg.appendChild(calloutLines[id]);

  calloutHalos[id].setAttribute('r', '8.5');
  calloutHalos[id].setAttribute('fill', accent);
  calloutHalos[id].setAttribute('fill-opacity', '0.22');
  calloutHalos[id].setAttribute('stroke', accent);
  calloutHalos[id].setAttribute('stroke-width', '1.2');
  calloutSvg.appendChild(calloutHalos[id]);

  calloutDots[id].setAttribute('r', '3.5');
  calloutDots[id].setAttribute('fill', accent);
  calloutSvg.appendChild(calloutDots[id]);
}

function updateCalloutCopy(): void {
  const c = STRINGS[lang].callouts;
  for (const id of calloutIds) {
    calloutEls[id].innerHTML = `
      <div class="callout-title-row">
        <span class="callout-swatch" style="background:${CALLOUT_COLORS[id]}"></span>
        <h4>${c[id].title}</h4>
      </div>
      <div class="callout-spec" style="color:${CALLOUT_COLORS[id]}">${c[id].spec}</div>
      <p>${c[id].desc}</p>
    `;
  }
}

function parseRoute(): { view: 'home' | 'guide' | 'flash' | 'docs'; slug: string } {
  const p = window.location.pathname.replace(/\/+$/, '') || '/';
  if (p === '/guide') return { view: 'guide', slug: '' };
  if (p === '/flash') return { view: 'flash', slug: '' };
  if (p === '/privacy') return { view: 'docs', slug: 'privacy' };
  if (p === '/docs') return { view: 'docs', slug: 'overview' };
  if (p.startsWith('/docs/')) {
    const slug = p.slice(6);
    const match = DOC_SECTIONS.find((d) => d.slug === slug);
    return { view: 'docs', slug: match ? match.slug : 'overview' };
  }
  return { view: 'home', slug: '' };
}

function smoothstep01(edge0: number, edge1: number, x: number): number {
  const t = Math.max(0, Math.min(1, (x - edge0) / (edge1 - edge0)));
  return t * t * (3 - 2 * t);
}

function updateCalloutPositions(callouts: ProjectedCallout[], explodeAmount: number): void {
  updateFooterPin();
  const now = performance.now();
  const dt = Math.min(0.05, Math.max(0.001, (now - lastCalloutTime) / 1000));
  lastCalloutTime = now;

  const route = parseRoute();
  const scrollWindow =
    smoothstep01(0.61, 0.68, currentScrollU) *
    (1 - smoothstep01(0.81, 0.89, currentScrollU));
  const explodeFactor = smoothstep01(0.55, 0.86, explodeAmount);
  const canShow =
    route.view === 'home' && !downloadModalOpen && window.innerWidth >= 1024;
  const targetAlpha = canShow ? Math.min(1, scrollWindow * explodeFactor) : 0;

  const rate = targetAlpha < calloutAlpha ? 9.5 : 8.0;
  calloutAlpha += (targetAlpha - calloutAlpha) * (1 - Math.exp(-dt * rate));
  if (targetAlpha === 0 && calloutAlpha < 0.004) {
    calloutAlpha = 0;
  }

  if (calloutAlpha <= 0.004) {
    calloutLayer.style.display = 'none';
    return;
  }

  calloutLayer.style.display = 'block';
  const eased = calloutAlpha * calloutAlpha * (3 - 2 * calloutAlpha);

  const w = window.innerWidth;
  const h = window.innerHeight;
  const cardW = w < 1220 ? 196 : 228;
  const railX = Math.max(20, Math.min(44, w * 0.032));

  // Non-crossing quadrant mapping matching exact 3D layer heights
  const cardTargets: Record<ProjectedCallout['id'], { cx: number; cy: number; left: boolean }> = {
    enclosure: { cx: railX, cy: Math.max(158, h * 0.25), left: true },
    esp32: { cx: railX, cy: Math.min(h - 210, h * 0.6), left: true },
    coupler: { cx: w - railX - cardW, cy: Math.max(158, h * 0.25), left: false },
    ledButtons: { cx: w - railX - cardW, cy: Math.min(h - 210, h * 0.6), left: false },
  };

  for (const pt of callouts) {
    const card = calloutEls[pt.id];
    const line = calloutLines[pt.id];
    const halo = calloutHalos[pt.id];
    const dot = calloutDots[pt.id];
    const t = cardTargets[pt.id];
    const itemAlpha = pt.visible ? eased : 0;
    const slideX = (t.left ? -1 : 1) * (1 - eased) * 16;
    const scale = 0.96 + 0.04 * eased;

    card.style.left = `${t.cx}px`;
    card.style.top = `${t.cy}px`;
    card.style.transform = `translate3d(${slideX.toFixed(2)}px, 0, 0) scale(${scale.toFixed(4)})`;
    card.style.opacity = `${itemAlpha}`;

    // Crisp 2-segment elbow polyline: card edge -> horizontal stub -> target dot
    const startX = t.left ? t.cx + cardW : t.cx;
    const startY = t.cy + 42;
    const elbowX = t.left ? startX + 30 : startX - 30;
    const elbowY = startY;
    line.setAttribute('points', `${startX},${startY} ${elbowX},${elbowY} ${pt.x},${pt.y}`);
    line.setAttribute('opacity', `${itemAlpha}`);

    halo.setAttribute('cx', `${pt.x}`);
    halo.setAttribute('cy', `${pt.y}`);
    halo.setAttribute('opacity', `${itemAlpha}`);

    dot.setAttribute('cx', `${pt.x}`);
    dot.setAttribute('cy', `${pt.y}`);
    dot.setAttribute('opacity', `${itemAlpha}`);
  }
}

const scene = new DongleScene(sceneCanvas, updateCalloutPositions);
updateCalloutCopy();

function formatBytes(bytes: number | undefined): string {
  if (!bytes || bytes <= 0) return '';
  if (bytes >= 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${Math.round(bytes / 1024)} KB`;
}

function assetHref(filename: string): string {
  if (catalog?.assets[filename]?.url) {
    return catalog.assets[filename].url;
  }
  if (IS_LOCAL_DEV) {
    return `${RELEASES_URL}/download/${filename}`;
  }
  return `/api/download/asset/${encodeURIComponent(filename)}`;
}

function navigate(path: string): void {
  mobileMenuOpen = false;
  const currentPath = window.location.pathname.replace(/\/+$/, '') || '/';
  const targetPath = path.replace(/\/+$/, '') || '/';
  if (currentPath === targetPath) {
    if (targetPath === '/') {
      window.scrollTo({ top: 0, behavior: 'smooth' });
    }
    return;
  }
  window.history.pushState({}, '', path);
  window.scrollTo({ top: 0, behavior: 'instant' as ScrollBehavior });
  renderApp();
}

function syncScrollToScene(): void {
  updateFooterPin();
  const route = parseRoute();
  if (route.view !== 'home') return;
  const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
  const clampedY = Math.max(0, Math.min(maxScroll, window.scrollY));
  currentScrollU = clampedY / maxScroll;
  scene.setScrollTimeline(currentScrollU);
}

window.addEventListener('scroll', syncScrollToScene, { passive: true });
window.addEventListener(
  'resize',
  () => {
    measureFooterSlot();
    syncScrollToScene();
  },
  { passive: true },
);
window.addEventListener('popstate', () => renderApp());

function renderNavbar(activeView: 'home' | 'guide' | 'flash' | 'docs', activeSlug: string): string {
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
        <a class="nav-link ${activeView === 'flash' ? 'active' : ''}" href="/flash" data-nav="/flash">${t.flash}</a>
        <a class="nav-link ${activeView === 'docs' && activeSlug !== 'privacy' ? 'active' : ''}" href="/docs" data-nav="/docs">${t.docs}</a>
        <a class="nav-link ${activeView === 'docs' && activeSlug === 'privacy' ? 'active' : ''}" href="/privacy" data-nav="/privacy">${t.privacy}</a>
      </nav>
      <div class="nav-actions">
        <div class="lang-toggle" role="group" aria-label="Language">
          <button data-lang="en" class="${lang === 'en' ? 'active' : ''}">EN</button>
          <button data-lang="cz" class="${lang === 'cz' ? 'active' : ''}">CZ</button>
        </div>
        <button class="btn btn-primary btn-sm" data-open-download>${t.download}</button>
        <button class="nav-menu-btn" id="nav-menu-toggle" type="button" aria-label="Menu" aria-expanded="${mobileMenuOpen}">
          <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true">
            ${
              mobileMenuOpen
                ? '<line x1="6" y1="6" x2="18" y2="18"></line><line x1="18" y1="6" x2="6" y2="18"></line>'
                : '<line x1="4" y1="7" x2="20" y2="7"></line><line x1="4" y1="12" x2="20" y2="12"></line><line x1="4" y1="17" x2="20" y2="17"></line>'
            }
          </svg>
        </button>
      </div>
    </header>
    ${
      mobileMenuOpen
        ? `<nav class="mobile-nav-drawer" aria-label="Mobile navigation">
            <a class="nav-link ${activeView === 'home' ? 'active' : ''}" href="/" data-nav="/">${t.overview}</a>
            <a class="nav-link ${activeView === 'guide' ? 'active' : ''}" href="/guide" data-nav="/guide">${t.guide}</a>
            <a class="nav-link ${activeView === 'flash' ? 'active' : ''}" href="/flash" data-nav="/flash">${t.flash}</a>
            <a class="nav-link ${activeView === 'docs' && activeSlug !== 'privacy' ? 'active' : ''}" href="/docs" data-nav="/docs">${t.docs}</a>
            <a class="nav-link ${activeView === 'docs' && activeSlug === 'privacy' ? 'active' : ''}" href="/privacy" data-nav="/privacy">${t.privacy}</a>
          </nav>`
        : ''
    }
  `;
}

function renderDownloadModal(): string {
  if (!downloadModalOpen) return '';
  const dm = STRINGS[lang].downloadModal;
  const apkMeta = catalog?.assets['ghost-android.apk'];
  const zeroMeta = catalog?.assets['ghost-s3-zero.bin'];
  const devkitMeta = catalog?.assets['ghost-devkit.bin'];
  const superMiniMeta = catalog?.assets['ghost-supermini.bin'];
  const tDongleMeta = catalog?.assets['ghost-t-dongle-s3.bin'];
  const pendriveMeta = catalog?.assets['ghost-pendrive-s3.bin'];

  return `
    <div class="modal-backdrop" id="download-backdrop">
      <div class="download-modal glass-panel" role="dialog" aria-modal="true" aria-labelledby="dl-title">
        <div class="modal-head">
          <div>
            <h2 id="dl-title">${dm.title}</h2>
            <p class="muted">${dm.subtitle}</p>
          </div>
          <button class="modal-close" id="close-download" aria-label="${dm.close}">×</button>
        </div>

        <div class="dl-options">
          <div class="dl-item">
            <div>
              <h3>${dm.appTitle}${apkMeta?.tag ? ` <span class="dl-ver">${apkMeta.tag}</span>` : ''}</h3>
              <p>${dm.appDesc}</p>
            </div>
            <a class="btn btn-primary btn-sm" href="${assetHref('ghost-android.apk')}" download="ghost-android.apk">
              ${dm.appBtn}${apkMeta?.size ? ` (${formatBytes(apkMeta.size)})` : ''}
            </a>
          </div>

          <div class="dl-item dl-item-col">
            <div>
              <h3>${dm.fwTitle}${zeroMeta?.tag ? ` <span class="dl-ver">${zeroMeta.tag}</span>` : ''}</h3>
              <p>${dm.fwDesc}</p>
            </div>
            <div class="btn-row">
              <a class="btn btn-accent btn-sm" href="/flash" data-nav="/flash" data-close-modal>${dm.flashBrowserBtn}</a>
              <a class="btn btn-ghost btn-sm" href="${assetHref('ghost-s3-zero.bin')}" download="ghost-s3-zero.bin">
                ${dm.fwZeroBtn}${zeroMeta?.size ? ` (${formatBytes(zeroMeta.size)})` : ''}
              </a>
              <a class="btn btn-ghost btn-sm" href="${assetHref('ghost-devkit.bin')}" download="ghost-devkit.bin">
                ${dm.fwDevkitBtn}${devkitMeta?.size ? ` (${formatBytes(devkitMeta.size)})` : ''}
              </a>
              <a class="btn btn-ghost btn-sm" href="${assetHref('ghost-supermini.bin')}" download="ghost-supermini.bin">
                ${dm.fwSuperMiniBtn}${superMiniMeta?.size ? ` (${formatBytes(superMiniMeta.size)})` : ''}
              </a>
              <a class="btn btn-ghost btn-sm" href="${assetHref('ghost-t-dongle-s3.bin')}" download="ghost-t-dongle-s3.bin">
                ${dm.fwTDongleBtn}${tDongleMeta?.size ? ` (${formatBytes(tDongleMeta.size)})` : ''}
              </a>
              <a class="btn btn-ghost btn-sm" href="${assetHref('ghost-pendrive-s3.bin')}" download="ghost-pendrive-s3.bin">
                ${dm.fwPendriveBtn}${pendriveMeta?.size ? ` (${formatBytes(pendriveMeta.size)})` : ''}
              </a>
            </div>
          </div>

          <div class="dl-item dl-item-col">
            <div>
              <h3>${dm.caseTitle}</h3>
              <p>${dm.caseDesc}</p>
            </div>
            <div class="btn-row">
              <a class="btn btn-ghost btn-sm" href="/downloads/ghost-case.stl" download>${dm.caseStlBtn}</a>
              <a class="btn btn-ghost btn-sm" href="/downloads/ghost-case.scad" download>${dm.caseScadBtn}</a>
            </div>
          </div>
        </div>

        <div class="modal-foot">
          <a href="${RELEASES_URL}" target="_blank" rel="noopener">${dm.allVersions}</a>
        </div>
      </div>
    </div>
  `;
}

function renderFooter(): string {
  const f = STRINGS[lang].footer;
  return `
    <div class="footer-slot">
      <footer class="site-footer">
        <div><strong>GHOST</strong> - ${f.tagline}</div>
        <div class="footer-links">
          <a href="${GITHUB_URL}" target="_blank" rel="noopener">${f.github}</a>
          <a href="${RELEASES_URL}" target="_blank" rel="noopener">${f.releases}</a>
          <a href="/privacy" data-nav="/privacy">${f.privacy}</a>
        </div>
      </footer>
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
          <h1>${s.hero.title}</h1>
          <p>${s.hero.subtitle}</p>
          <div class="btn-row">
            <a class="btn btn-primary" href="/guide" data-nav="/guide">${s.hero.ctaGuide}</a>
            <button class="btn btn-ghost" data-open-download>${s.hero.ctaDownload}</button>
            <a class="btn btn-ghost" href="/docs" data-nav="/docs">${s.hero.ctaDocs}</a>
          </div>
        </div>
        <button type="button" class="scroll-down-btn" data-scroll-next aria-label="${s.hero.scrollAria}">
          <svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
            <polyline points="6 9 12 15 18 9"></polyline>
          </svg>
        </button>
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

      <!-- Chapter 3: Exploded Build View (anchored top title, clean open canvas, zero floating bar) -->
      <section class="chapter chapter-explode" data-chapter="3">
        <div class="explode-header glass-panel">
          <div class="eyebrow">${s.chapters.build.eyebrow}</div>
          <h2>${s.chapters.build.title}</h2>
          <p>${s.chapters.build.body}</p>
        </div>
      </section>

      <!-- Chapter 4: Action Hub (Guide, Docs, 3D Case) -->
      <section class="chapter chapter-center" data-chapter="4">
        <div class="hub-intro glass-panel">
          <div class="eyebrow">${s.chapters.next.eyebrow}</div>
          <h2>${s.chapters.next.title}</h2>
          <p>${s.chapters.next.body}</p>
        </div>
        <div class="next-cards next-cards-3">
          <div class="next-card glass-panel">
            <h3>${s.chapters.next.guideTitle}</h3>
            <p>${s.chapters.next.guideDesc}</p>
            <a class="btn btn-primary btn-sm" href="/guide" data-nav="/guide">${s.chapters.next.guideBtn}</a>
          </div>
          <div class="next-card glass-panel">
            <h3>${s.chapters.next.docsTitle}</h3>
            <p>${s.chapters.next.docsDesc}</p>
            <a class="btn btn-ghost btn-sm" href="/docs" data-nav="/docs">${s.chapters.next.docsBtn}</a>
          </div>
          <div class="next-card glass-panel">
            <h3>${s.chapters.next.caseTitle}</h3>
            <p>${s.chapters.next.caseDesc}</p>
            <div class="btn-row">
              <a class="btn btn-ghost btn-sm" href="/downloads/ghost-case.stl" download>${s.chapters.build.dlStl}</a>
              <a class="btn btn-accent btn-sm" href="/docs/hardware" data-nav="/docs/hardware">${s.chapters.build.openDocs}</a>
            </div>
          </div>
        </div>
      </section>
    </main>
    ${renderFooter()}
  `;
}

function renderDocsSidebarContent(activeSlug: string): string {
  const ds = STRINGS[lang].docs;
  const q = docSearchQuery.trim();
  if (!q) {
    const grouped = (['start', 'build', 'software', 'advanced', 'legal'] as const)
      .map((g) => ({
        group: g,
        label: DOC_GROUPS[g][lang],
        items: DOC_SECTIONS.filter((s) => s.group === g),
      }))
      .filter((g) => g.items.length > 0);

    return grouped
      .map(
        (g) => `
          <div class="docs-group-title">${g.label}</div>
          ${g.items
            .map(
              (item) =>
                `<a class="docs-nav-item ${item.slug === activeSlug ? 'active' : ''}" href="/docs/${item.slug}" data-nav="/docs/${item.slug}">${item.title[lang]}</a>`,
            )
            .join('')}
        `,
      )
      .join('');
  }

  const hits = searchDocs(DOC_SECTIONS, lang, q);
  if (hits.length === 0) {
    return `<div class="dim docs-search-empty">${ds.noResults}</div>`;
  }

  const totalMatches = hits.reduce((sum, h) => sum + h.matchCount, 0);
  const meta = `<div class="docs-search-meta">${totalMatches} ${ds.searchMatches} ${ds.searchInSections} ${hits.length}</div>`;
  const list = hits
    .map(
      (h) => `
        <a class="docs-search-hit ${h.slug === activeSlug ? 'active' : ''}" href="/docs/${h.slug}" data-nav="/docs/${h.slug}">
          <div class="docs-hit-head">
            <span class="docs-hit-title">${h.title}</span>
            <span class="docs-hit-count">${h.matchCount}</span>
          </div>
          ${h.matchedHeading ? `<div class="docs-hit-sub">${h.matchedHeading}</div>` : ''}
          <div class="docs-hit-snippet">${h.snippetHtml}</div>
        </a>
      `,
    )
    .join('');

  return meta + list;
}

function renderDocs(slug: string): string {
  const ds = STRINGS[lang].docs;
  const current: DocSection =
    DOC_SECTIONS.find((sec) => sec.slug === slug) ?? DOC_SECTIONS[0];

  return `
    <main class="page-wrap">
      <div class="docs-layout">
        <aside class="docs-sidebar glass-panel">
          <div class="docs-search-wrap">
            <input
              id="docs-search-input"
              class="docs-search"
              type="search"
              value="${docSearchQuery.replace(/"/g, '&quot;')}"
              placeholder="${ds.searchPlaceholder}"
              autocomplete="off"
            />
            <button
              type="button"
              id="docs-search-clear"
              class="docs-search-clear ${docSearchQuery.trim() ? '' : 'hidden'}"
              aria-label="${ds.clearSearch}"
            >×</button>
          </div>
          <div id="docs-nav-list">${renderDocsSidebarContent(current.slug)}</div>
        </aside>
        <article class="docs-article glass-panel">
          <div class="eyebrow">${DOC_GROUPS[current.group][lang]}</div>
          <h1>${current.title[lang]}</h1>
          <p class="docs-summary">${current.summary[lang]}</p>
          <div id="docs-match-bar"></div>
          <div id="docs-article-body">${current.html[lang]}</div>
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
  if (flasherInstance) {
    flasherInstance.destroy();
    flasherInstance = null;
  }

  const route = parseRoute();
  updateCalloutCopy();

  if (route.view === 'home') {
    scene.setDimmed(false);
    scene.setLedColor(null);
    scene.setInspectMode('scroll');
    appRoot.innerHTML = renderNavbar('home', '') + renderHome() + renderDownloadModal();
    syncScrollToScene();
  } else if (route.view === 'guide') {
    scene.setDimmed(true);
    appRoot.innerHTML =
      renderNavbar('guide', '') +
      `<main class="page-wrap"><div id="guide-mount"></div></main>` +
      renderFooter() +
      renderDownloadModal();
    const mount = document.getElementById('guide-mount')!;
    guideInstance = new InteractiveGuide(mount, lang, {
      onLedColorChange: (hex) => scene.setLedColor(hex),
      onModeHint: (m) => scene.setInspectMode(m),
    });
  } else if (route.view === 'flash') {
    scene.setDimmed(true);
    scene.setLedColor(null);
    scene.setInspectMode('assembled');
    appRoot.innerHTML =
      renderNavbar('flash', '') +
      `<main class="page-wrap"><div id="flash-mount"></div></main>` +
      renderFooter() +
      renderDownloadModal();
    const mount = document.getElementById('flash-mount')!;
    flasherInstance = new WebFlasher(
      mount,
      lang,
      assetHref,
      () => catalog?.firmwareTag ?? null,
    );
  } else {
    scene.setDimmed(true);
    scene.setLedColor(null);
    appRoot.innerHTML =
      renderNavbar('docs', route.slug) + renderDocs(route.slug) + renderDownloadModal();
    bindDocsEvents();
  }

  isFooterPinned = false;
  cachedFooterSlot = appRoot.querySelector('.footer-slot');
  cachedFooterEl = appRoot.querySelector('.site-footer');
  measureFooterSlot();
  updateFooterPin();
  bindGlobalEvents();
}

function bindNavLinks(scope: ParentNode): void {
  scope.querySelectorAll<HTMLAnchorElement>('a[data-nav]').forEach((a) => {
    a.addEventListener('click', (e) => {
      e.preventDefault();
      if (a.hasAttribute('data-close-modal')) {
        downloadModalOpen = false;
      }
      navigate(a.dataset.nav || '/');
    });
  });
}

function focusDocMatch(index: number): void {
  if (!docMatchMarks.length) return;
  const wrapped = ((index % docMatchMarks.length) + docMatchMarks.length) % docMatchMarks.length;
  if (docActiveMatchIdx >= 0 && docActiveMatchIdx < docMatchMarks.length) {
    docMatchMarks[docActiveMatchIdx].classList.remove('active');
  }
  docActiveMatchIdx = wrapped;
  const active = docMatchMarks[docActiveMatchIdx];
  active.classList.add('active');
  active.scrollIntoView({ behavior: 'smooth', block: 'center' });
  const counter = document.getElementById('docs-match-counter');
  if (counter) {
    counter.textContent = `${docActiveMatchIdx + 1} / ${docMatchMarks.length}`;
  }
}

function applyDocsSearchUI(slug: string, scrollToFirst: boolean): void {
  const ds = STRINGS[lang].docs;
  const q = docSearchQuery.trim();
  const clearBtn = document.getElementById('docs-search-clear');
  if (clearBtn) clearBtn.classList.toggle('hidden', !q);

  const navList = document.getElementById('docs-nav-list');
  if (navList) {
    navList.innerHTML = renderDocsSidebarContent(slug);
    bindNavLinks(navList);
  }

  const bodyEl = document.getElementById('docs-article-body');
  const matchBar = document.getElementById('docs-match-bar');
  docMatchMarks = bodyEl ? highlightElementMatches(bodyEl, q) : [];
  docActiveMatchIdx = -1;

  if (!matchBar) return;
  if (!q || docMatchMarks.length === 0) {
    matchBar.innerHTML = '';
    return;
  }

  matchBar.innerHTML = `
    <div class="docs-match-bar">
      <span class="docs-match-info">
        <strong id="docs-match-counter">1 / ${docMatchMarks.length}</strong>
        <span>${ds.searchMatches}</span>
      </span>
      <div class="docs-match-actions">
        <button type="button" class="btn btn-ghost btn-sm" id="docs-match-prev">${ds.prevMatch}</button>
        <button type="button" class="btn btn-ghost btn-sm" id="docs-match-next">${ds.nextMatch}</button>
        <button type="button" class="btn btn-ghost btn-sm" id="docs-match-clear">${ds.clearSearch}</button>
      </div>
    </div>
  `;

  docActiveMatchIdx = 0;
  docMatchMarks[0].classList.add('active');
  if (scrollToFirst) {
    window.setTimeout(() => {
      docMatchMarks[0]?.scrollIntoView({ behavior: 'smooth', block: 'center' });
    }, 60);
  }

  document.getElementById('docs-match-prev')?.addEventListener('click', () => {
    focusDocMatch(docActiveMatchIdx - 1);
  });
  document.getElementById('docs-match-next')?.addEventListener('click', () => {
    focusDocMatch(docActiveMatchIdx + 1);
  });
  document.getElementById('docs-match-clear')?.addEventListener('click', () => {
    clearDocsSearch();
  });
}

function clearDocsSearch(): void {
  docSearchQuery = '';
  const input = document.getElementById('docs-search-input') as HTMLInputElement | null;
  if (input) {
    input.value = '';
    input.focus();
  }
  applyDocsSearchUI(parseRoute().slug, false);
}

function bindDocsEvents(): void {
  const input = document.getElementById('docs-search-input') as HTMLInputElement | null;
  input?.addEventListener('input', () => {
    docSearchQuery = input.value;
    applyDocsSearchUI(parseRoute().slug, false);
  });
  input?.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && docMatchMarks.length > 0) {
      e.preventDefault();
      focusDocMatch(docActiveMatchIdx + (e.shiftKey ? -1 : 1));
    }
  });
  document.getElementById('docs-search-clear')?.addEventListener('click', () => {
    clearDocsSearch();
  });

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

  applyDocsSearchUI(parseRoute().slug, Boolean(docSearchQuery.trim()));
}

function bindGlobalEvents(): void {
  bindNavLinks(document);

  document.getElementById('nav-menu-toggle')?.addEventListener('click', () => {
    mobileMenuOpen = !mobileMenuOpen;
    renderApp();
  });

  document.querySelectorAll<HTMLButtonElement>('[data-scroll-next]').forEach((btn) => {
    btn.addEventListener('click', () => {
      document.querySelector('[data-chapter="1"]')?.scrollIntoView({ behavior: 'smooth' });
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

  document.querySelectorAll<HTMLElement>('[data-open-download]').forEach((el) => {
    el.addEventListener('click', () => {
      mobileMenuOpen = false;
      downloadModalOpen = true;
      renderApp();
    });
  });

  document.getElementById('close-download')?.addEventListener('click', () => {
    downloadModalOpen = false;
    renderApp();
  });

  document.getElementById('download-backdrop')?.addEventListener('click', (e) => {
    if (e.target === e.currentTarget) {
      downloadModalOpen = false;
      renderApp();
    }
  });
}

window.addEventListener('keydown', (e) => {
  if (e.key === 'Escape' && (downloadModalOpen || mobileMenuOpen)) {
    downloadModalOpen = false;
    mobileMenuOpen = false;
    renderApp();
  }
});

// Load direct download catalog from our Worker proxy
fetch('/api/download/latest')
  .then((r) => (r.ok ? r.json() : null))
  .then((data: DownloadCatalog | null) => {
    if (data && data.assets) {
      catalog = data;
      if (downloadModalOpen) renderApp();
    }
  })
  .catch(() => {
    // fallback URLs remain active
  });

document.documentElement.lang = lang === 'cz' ? 'cs' : 'en';
renderApp();
