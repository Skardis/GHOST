import './styles.css';

import { InteractiveGuide } from './components/InteractiveGuide';
import { DOC_GROUPS, DOC_SECTIONS, type DocSection } from './data/docs';
import { detectInitialLang, saveLang, STRINGS, type Lang } from './data/i18n';
import { DongleScene, type ProjectedCallout } from './scene/DongleScene';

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
let docSearchQuery = '';
let downloadModalOpen = false;
let currentScrollU = 0;
let catalog: DownloadCatalog | null = null;

const appRoot = document.getElementById('app')!;
const sceneCanvas = document.getElementById('scene-canvas') as HTMLCanvasElement;
const calloutLayer = document.getElementById('callout-layer')!;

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
  const nearExplodeChapter = currentScrollU >= 0.62 && currentScrollU <= 0.88;
  const showCallouts =
    route.view === 'home' &&
    !downloadModalOpen &&
    nearExplodeChapter &&
    explodeAmount > 0.55 &&
    window.innerWidth >= 1024;

  const alpha = showCallouts ? Math.min(1, (explodeAmount - 0.55) / 0.35) : 0;
  calloutLayer.style.display = alpha > 0.02 ? 'block' : 'none';
  if (alpha <= 0.02) return;

  const w = window.innerWidth;
  const h = window.innerHeight;
  const cardW = 224;
  const railX = Math.max(20, Math.min(44, w * 0.03));

  const cardTargets: Record<ProjectedCallout['id'], { cx: number; cy: number; left: boolean }> = {
    esp32: { cx: railX, cy: Math.max(130, h * 0.24), left: true },
    enclosure: { cx: railX, cy: Math.min(h - 230, h * 0.56), left: true },
    ledButtons: { cx: w - railX - cardW, cy: Math.max(130, h * 0.24), left: false },
    coupler: { cx: w - railX - cardW, cy: Math.min(h - 230, h * 0.56), left: false },
  };

  for (const pt of callouts) {
    const card = calloutEls[pt.id];
    const line = calloutLines[pt.id];
    const dot = calloutDots[pt.id];
    const t = cardTargets[pt.id];

    card.style.left = `${t.cx}px`;
    card.style.top = `${t.cy}px`;
    card.style.opacity = `${pt.visible ? alpha : 0}`;

    const lineX2 = t.left ? t.cx + cardW : t.cx;
    const lineY2 = t.cy + 40;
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
  const route = parseRoute();
  if (route.view !== 'home') return;
  const maxScroll = Math.max(1, document.documentElement.scrollHeight - window.innerHeight);
  // Strictly clamp scrollY so rubber-band overscroll never pushes the 3D model off-pose
  const clampedY = Math.max(0, Math.min(maxScroll, window.scrollY));
  currentScrollU = clampedY / maxScroll;
  scene.setScrollTimeline(currentScrollU);
}

window.addEventListener('scroll', syncScrollToScene, { passive: true });
window.addEventListener('resize', syncScrollToScene, { passive: true });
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
        <button class="btn btn-primary btn-sm" data-open-download>${t.download}</button>
      </div>
    </header>
  `;
}

function renderDownloadModal(): string {
  if (!downloadModalOpen) return '';
  const dm = STRINGS[lang].downloadModal;
  const apkMeta = catalog?.assets['ghost-android.apk'];
  const zeroMeta = catalog?.assets['ghost-s3-zero.bin'];
  const devkitMeta = catalog?.assets['ghost-devkit.bin'];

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
              <a class="btn btn-ghost btn-sm" href="${assetHref('ghost-s3-zero.bin')}" download="ghost-s3-zero.bin">
                ${dm.fwZeroBtn}${zeroMeta?.size ? ` (${formatBytes(zeroMeta.size)})` : ''}
              </a>
              <a class="btn btn-ghost btn-sm" href="${assetHref('ghost-devkit.bin')}" download="ghost-devkit.bin">
                ${dm.fwDevkitBtn}${devkitMeta?.size ? ` (${formatBytes(devkitMeta.size)})` : ''}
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
          <div class="scroll-hint">${s.hero.scrollHint}</div>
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

      <!-- Chapter 3: Exploded Build View (open center for 3D dongle & outer callouts) -->
      <section class="chapter chapter-explode" data-chapter="3">
        <div class="explode-header">
          <div class="eyebrow">${s.chapters.build.eyebrow}</div>
          <h2>${s.chapters.build.title}</h2>
          <p>${s.chapters.build.body}</p>
        </div>
        <div class="explode-actions glass-panel">
          <a class="btn btn-primary btn-sm" href="/downloads/ghost-case.stl" download>${s.chapters.build.dlStl}</a>
          <a class="btn btn-ghost btn-sm" href="/downloads/ghost-case.scad" download>${s.chapters.build.dlScad}</a>
          <a class="btn btn-accent btn-sm" href="/docs/hardware" data-nav="/docs/hardware">${s.chapters.build.openDocs}</a>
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
  } else {
    scene.setDimmed(true);
    appRoot.innerHTML =
      renderNavbar('docs', route.slug) + renderDocs(route.slug) + renderDownloadModal();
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

  document.querySelectorAll<HTMLElement>('[data-open-download]').forEach((el) => {
    el.addEventListener('click', () => {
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
  if (e.key === 'Escape' && downloadModalOpen) {
    downloadModalOpen = false;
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
