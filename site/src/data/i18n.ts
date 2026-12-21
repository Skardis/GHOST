export type Lang = 'en' | 'cz';

export function detectInitialLang(): Lang {
  try {
    const saved = localStorage.getItem('ghost_site_lang');
    if (saved === 'en' || saved === 'cz') return saved;
  } catch {
    // ignore storage failures
  }
  const nav = (navigator.language || 'en').toLowerCase();
  if (nav.startsWith('cs') || nav.startsWith('sk')) return 'cz';
  return 'en';
}

export function saveLang(lang: Lang): void {
  try {
    localStorage.setItem('ghost_site_lang', lang);
  } catch {
    // ignore
  }
}

export interface SiteStrings {
  nav: {
    overview: string;
    guide: string;
    docs: string;
    privacy: string;
    download: string;
  };
  toolbar: {
    scroll: string;
    assembled: string;
    exploded: string;
    xray: string;
    orbit: string;
    orbitActive: string;
    led: string;
  };
  hero: {
    badge: string;
    title: string;
    subtitle: string;
    ctaGuide: string;
    ctaDownload: string;
    ctaDocs: string;
    scrollHint: string;
  };
  chapters: {
    hid: {
      eyebrow: string;
      title: string;
      body: string;
      bullets: string[];
    };
    security: {
      eyebrow: string;
      title: string;
      body: string;
      bullets: string[];
    };
    build: {
      eyebrow: string;
      title: string;
      body: string;
      dlStl: string;
      dlScad: string;
      openDocs: string;
    };
    next: {
      eyebrow: string;
      title: string;
      body: string;
      guideTitle: string;
      guideDesc: string;
      guideBtn: string;
      docsTitle: string;
      docsDesc: string;
      docsBtn: string;
    };
  };
  callouts: {
    esp32: { title: string; spec: string; desc: string };
    ledButtons: { title: string; spec: string; desc: string };
    coupler: { title: string; spec: string; desc: string };
    enclosure: { title: string; spec: string; desc: string };
  };
  docs: {
    searchPlaceholder: string;
    noResults: string;
    copy: string;
    copied: string;
    downloadStl: string;
    downloadScad: string;
  };
  footer: {
    tagline: string;
    github: string;
    releases: string;
    privacy: string;
  };
}

export const STRINGS: Record<Lang, SiteStrings> = {
  en: {
    nav: {
      overview: 'Overview',
      guide: 'Guide',
      docs: 'Docs',
      privacy: 'Privacy',
      download: 'Download',
    },
    toolbar: {
      scroll: 'Scroll',
      assembled: 'Assembled',
      exploded: 'Exploded',
      xray: 'X-Ray',
      orbit: 'Orbit',
      orbitActive: 'Drag to rotate',
      led: 'LED',
    },
    hero: {
      badge: 'OPEN-SOURCE · ESP32-S3 · RUST + FLUTTER',
      title: 'Your phone becomes a hardware USB security key & wireless HID.',
      subtitle:
        'Blind-type passwords, glide with 12× high-resolution scrolling, sign FIDO2 passkeys, and type remotely over an end-to-end encrypted tunnel — zero drivers on any PC.',
      ctaGuide: 'Start Interactive Guide',
      ctaDownload: 'Latest Release',
      ctaDocs: 'Read Docs',
      scrollHint: 'Scroll to explore inside the dongle',
    },
    chapters: {
      hid: {
        eyebrow: '01 · ZERO-DRIVER USB HID',
        title: 'Feels like wired hardware. Works everywhere.',
        body: 'Plugs into Windows, Linux, macOS, BIOS, or locked login screens as a composite USB keyboard, mouse, media remote, and optional mass storage drive.',
        bullets: [
          'Batch & Live Keyboard with XKB layouts (US, CZ, SK, DE, UK & custom JSON)',
          '12× USB HID High-Resolution Wheel + 500 Hz smoothing & kinetic scroll',
          'Media & Presenter Remote (system/player volume, seek, fullscreen, brightness)',
          'Quick Presets, Android Home Widgets & Mouse Jiggler',
        ],
      },
      security: {
        eyebrow: '02 · HARDWARE-FIRST SECURITY',
        title: 'Encrypted end-to-end. Zero telemetry.',
        body: 'Every command over Bluetooth LE is mutually authenticated with per-device keys and verified via a 6-digit SAS code on pairing. Optional GHOST Link lets trusted friends type through your dongle remotely without the relay ever seeing plaintext.',
        bullets: [
          'FIDO2 / CTAPHID resident passkeys (up to 50) with biometric approval',
          'Dual-slot BLE OTA updates with SHA-256 verification from GitHub Releases',
          'GHOST Link E2EE remote blind-typing (Cloudflare Worker or Rust self-host)',
          'Privacy-safe crash diagnostics (CRASH.TXT) — never logs keystrokes',
        ],
      },
      build: {
        eyebrow: '03 · OPEN HARDWARE · EXPLODED VIEW',
        title: 'Build your own for ~€10.',
        body: 'No custom PCB soldering required. Drop a Waveshare ESP32-S3-Zero and a DLTech010 USB-C male-to-male coupler into our caliper-calibrated 3D-printed enclosure with coaxial alignment and a reversible protective cap.',
        dlStl: 'Download case.stl',
        dlScad: 'OpenSCAD Source',
        openDocs: 'Assembly Guide',
      },
      next: {
        eyebrow: '04 · LEARN & CUSTOMIZE',
        title: 'Hands-on simulator & full engineering docs.',
        body: 'Test every GHOST feature right in your browser before picking up a soldering iron, or dive into the binary protocol, flashing instructions, and self-hosting guides.',
        guideTitle: 'Playable Interactive Guide',
        guideDesc: '5 hands-on missions: Flash, SAS Pairing, Blind-Type, 12× Scroll comparison, and live E2EE GHOST Link.',
        guideBtn: 'Launch Simulator →',
        docsTitle: 'Technical Documentation',
        docsDesc: 'BOM, 3D print tolerances, espflash commands, custom XKB layouts, ghost-proto, and Cloudflare/Rust relay deploy.',
        docsBtn: 'Browse Docs →',
      },
    },
    callouts: {
      esp32: {
        title: 'Waveshare ESP32-S3-Zero',
        spec: '17.97 × 23.82 × 4.75 mm',
        desc: 'Dual-core Xtensa LX7 with native USB-FS OTG, 2.4 GHz BLE 5.0 & Wi-Fi, 4 MB Flash.',
      },
      ledButtons: {
        title: 'WS2812 RGB + BOOT / RST',
        spec: 'Y = 15.45 mm from rear',
        desc: 'Precision lid holes align directly with status LED, pairing/DFU BOOT button, and Reset.',
      },
      coupler: {
        title: 'DLTech010 USB-C Coupler',
        spec: '10.75 × 19.00 × 6.20 mm',
        desc: 'Coaxial male-to-male plug keeps the front flush for full engagement in recessed laptop ports.',
      },
      enclosure: {
        title: '3D-Printed Rugged Case',
        spec: 'PETG / PLA · 4× M2 screws',
        desc: 'Stepped front neck with reversible snap-on cap and crush-rib or foam-tape retention.',
      },
    },
    docs: {
      searchPlaceholder: 'Search docs...',
      noResults: 'No matching sections found.',
      copy: 'Copy',
      copied: 'Copied',
      downloadStl: 'Download STL (ready to slice)',
      downloadScad: 'Download OpenSCAD (.scad)',
    },
    footer: {
      tagline: 'Open-source wireless USB HID & security key suite.',
      github: 'GitHub',
      releases: 'Releases',
      privacy: 'Privacy Policy',
    },
  },
  cz: {
    nav: {
      overview: 'Přehled',
      guide: 'Průvodce',
      docs: 'Dokumentace',
      privacy: 'Soukromí',
      download: 'Stáhnout',
    },
    toolbar: {
      scroll: 'Scroll',
      assembled: 'Složený',
      exploded: 'Rozložený',
      xray: 'Rentgen',
      orbit: 'Otáčet',
      orbitActive: 'Tažením otáčíš',
      led: 'LED',
    },
    hero: {
      badge: 'OPEN-SOURCE · ESP32-S3 · RUST + FLUTTER',
      title: 'Z mobilu hardwarový USB klíč a bezdrátové HID zařízení.',
      subtitle:
        'Slepo-piš hesla, plynule scrolluj s 12× high-res přesností, potvrzuj FIDO2 passkeys a piš na dálku přes E2EE tunel — bez jakýchkoliv driverů v PC.',
      ctaGuide: 'Spustit interaktivní průvodce',
      ctaDownload: 'Nejnovější verze',
      ctaDocs: 'Otevřít dokumentaci',
      scrollHint: 'Scrolluj a podívej se dovnitř donglu',
    },
    chapters: {
      hid: {
        eyebrow: '01 · USB HID BEZ DRIVERŮ',
        title: 'Chová se jako drátový hardware. Funguje všude.',
        body: 'Připojuje se do Windows, Linuxu, macOS, BIOSu i zamčené obrazovky jako kompozitní USB klávesnice, myš, ovladač médií a volitelná flashka.',
        bullets: [
          'Batch i Live klávesnice s XKB rozloženími (US, CZ, SK, DE, UK a vlastní JSON)',
          '12× USB HID High-Resolution Wheel + 500 Hz vyhlazování a kinetic scroll',
          'Media & Presenter ovladač (hlasitost systému i přehrávače, přetáčení, fullscreen, jas)',
          'Quick Presety, widgety na plochu Androidu a Mouse Jiggler',
        ],
      },
      security: {
        eyebrow: '02 · BEZPEČNOST NA PRVNÍM MÍSTĚ',
        title: 'End-to-end šifrování. Nulová telemetrie.',
        body: 'Veškerá komunikace přes Bluetooth LE je ověřená per-device klíči a 6místným SAS kódem při párování. Volitelný GHOST Link umožní kamarádovi nebo IT technikovi psát přes tvůj dongle na dálku, aniž by relay server cokoliv přečetl.',
        bullets: [
          'FIDO2 / CTAPHID passkeys (až 50 klíčů) s potvrzením biometrikou',
          'Dual-slot BLE OTA aktualizace s SHA-256 kontrolou z GitHub Releases',
          'GHOST Link E2EE vzdálené psaní (Cloudflare Worker nebo vlastní Rust server)',
          'Bezpečné crash logy (CRASH.TXT) — nikdy nezapisují psaný text',
        ],
      },
      build: {
        eyebrow: '03 · OPEN HARDWARE · ROZLOŽENÝ MODEL',
        title: 'Postav si vlastní za cca 250 Kč.',
        body: 'Bez pájení vlastní desky. Vlož Waveshare ESP32-S3-Zero a USB-C samec-samec redukci DLTech010 do naší šuplerou odměřené 3D krabičky se souosým vedením a nacvakávací krytkou.',
        dlStl: 'Stáhnout case.stl',
        dlScad: 'OpenSCAD zdroják',
        openDocs: 'Návod na stavbu',
      },
      next: {
        eyebrow: '04 · VYZKOUŠEJ A UPRAV SI',
        title: 'Hraný simulátor i kompletní technická dokumentace.',
        body: 'Projdi si všechny funkce GHOST přímo v prohlížeči dřív, než vezmeš do ruky šroubovák, nebo se ponoř do binárního protokolu, flashování a self-hostingu.',
        guideTitle: 'Interaktivní „hraný“ průvodce',
        guideDesc: '5 praktických misí: Flash, SAS párování, slepé psaní, porovnání 12× scrollu a živý E2EE GHOST Link.',
        guideBtn: 'Spustit simulátor →',
        docsTitle: 'Technická dokumentace',
        docsDesc: 'BOM, tolerance 3D tisku, příkazy espflash, vlastní layouty, ghost-proto a nasazení relay serveru.',
        docsBtn: 'Procházet dokumentaci →',
      },
    },
    callouts: {
      esp32: {
        title: 'Waveshare ESP32-S3-Zero',
        spec: '17,97 × 23,82 × 4,75 mm',
        desc: 'Dvoujádrový Xtensa LX7 s nativním USB-FS OTG, BLE 5.0, Wi-Fi a 4 MB Flash.',
      },
      ledButtons: {
        title: 'WS2812 RGB + BOOT / RST',
        spec: 'Y = 15,45 mm od zadní hrany',
        desc: 'Otvory ve víku přesně lícují se stavovou LED, párovacím/DFU tlačítkem BOOT a Resetem.',
      },
      coupler: {
        title: 'DLTech010 USB-C redukce',
        spec: '10,75 × 19,00 × 6,20 mm',
        desc: 'Souosá redukce samec-samec lícující s čelem pro plné zasunutí i do zapuštěných portů.',
      },
      enclosure: {
        title: '3D tištěná krabička',
        spec: 'PETG / PLA · 4× M2 šroubek',
        desc: 'Osazený krček pro otočnou krytku a žebra (nebo pěnová páska) proti vysunutí redukce.',
      },
    },
    docs: {
      searchPlaceholder: 'Hledat v dokumentaci...',
      noResults: 'Nic nenalezeno.',
      copy: 'Kopírovat',
      copied: 'Zkopírováno',
      downloadStl: 'Stáhnout STL (připravené pro slicer)',
      downloadScad: 'Stáhnout OpenSCAD (.scad)',
    },
    footer: {
      tagline: 'Open-source bezdrátový USB HID a bezpečnostní klíč.',
      github: 'GitHub',
      releases: 'Releases',
      privacy: 'Ochrana soukromí',
    },
  },
};
