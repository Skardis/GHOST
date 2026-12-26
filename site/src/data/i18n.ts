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
    flash: string;
    docs: string;
    privacy: string;
    download: string;
  };
  hero: {
    title: string;
    subtitle: string;
    ctaGuide: string;
    ctaDownload: string;
    ctaDocs: string;
    scrollAria: string;
  };
  downloadModal: {
    title: string;
    subtitle: string;
    appTitle: string;
    appDesc: string;
    appBtn: string;
    fwTitle: string;
    fwDesc: string;
    fwZeroBtn: string;
    fwDevkitBtn: string;
    fwSuperMiniBtn: string;
    fwTDongleBtn: string;
    fwPendriveBtn: string;
    flashBrowserBtn: string;
    caseTitle: string;
    caseDesc: string;
    caseStlBtn: string;
    caseScadBtn: string;
    allVersions: string;
    close: string;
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
      caseTitle: string;
      caseDesc: string;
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
    searchMatches: string;
    searchInSections: string;
    clearSearch: string;
    prevMatch: string;
    nextMatch: string;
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
      flash: 'Flash',
      docs: 'Docs',
      privacy: 'Privacy',
      download: 'Download',
    },
    hero: {
      title: 'Your phone becomes a hardware USB security key & wireless HID.',
      subtitle:
        'Type passwords blindly, scroll smoothly with 12x high-resolution HID, confirm FIDO2 passkeys, and type remotely over an encrypted tunnel. No drivers needed on the PC.',
      ctaGuide: 'Start Interactive Guide',
      ctaDownload: 'Download',
      ctaDocs: 'Read Docs',
      scrollAria: 'Scroll to next section',
    },
    downloadModal: {
      title: 'Download GHOST',
      subtitle: 'Pick what you need. Files download directly from this site.',
      appTitle: 'Android App (.apk)',
      appDesc: 'Companion app for pairing, typing, touchpad, media remote, FIDO2, and OTA updates.',
      appBtn: 'Download APK',
      fwTitle: 'ESP32-S3 Firmware (.bin)',
      fwDesc: 'Pick your exact board model before downloading.',
      fwZeroBtn: 'ESP32-S3-Zero',
      fwDevkitBtn: 'ESP32-S3-DevKit',
      fwSuperMiniBtn: 'S3 SuperMini',
      fwTDongleBtn: 'T-Dongle-S3',
      fwPendriveBtn: 'Pendrive S3',
      flashBrowserBtn: 'Flash via USB (Browser)',
      caseTitle: '3D-Printed Enclosure',
      caseDesc: 'Calibrated STL ready for slicing, or the parametric OpenSCAD source.',
      caseStlBtn: 'case.stl',
      caseScadBtn: 'case.scad',
      allVersions: 'Check all versions on GitHub',
      close: 'Close',
    },
    chapters: {
      hid: {
        eyebrow: 'USB HID',
        title: 'Standard USB HID that works everywhere',
        body: 'Plugs into Windows, Linux, macOS, BIOS, or locked login screens as a composite USB keyboard, mouse, media remote, and optional mass storage drive.',
        bullets: [
          'Batch & Live Keyboard with XKB layouts (US, CZ, SK, DE, UK & custom JSON)',
          '12x USB HID High-Resolution Wheel + 500 Hz smoothing & kinetic scroll',
          'Media & Presenter Remote (system/player volume, seek, fullscreen, brightness)',
          'Quick Presets, Android Home Widgets & Mouse Jiggler',
        ],
      },
      security: {
        eyebrow: 'Security',
        title: 'End-to-end encrypted, no telemetry',
        body: 'Every command over Bluetooth LE is mutually authenticated with per-device keys and verified via a 6-digit SAS code on pairing. With optional GHOST Link, you can log a friend into a shared account (like Netflix or HBO) or type credentials remotely through their dongle without ever telling them your password or sending it over chat.',
        bullets: [
          'FIDO2 / CTAPHID resident passkeys (up to 50) with biometric approval',
          'Dual-slot BLE OTA updates with SHA-256 verification from GitHub Releases',
          'GHOST Link: log friends into shared accounts (Netflix, HBO, etc.) without revealing the password (E2EE relay or self-host)',
          'Crash logs (CRASH.TXT) that never log typed text',
        ],
      },
      build: {
        eyebrow: 'Open Hardware',
        title: 'Build your own for ~€10.',
        body: 'Waveshare ESP32-S3-Zero and DLTech010 coupler inside a caliper-calibrated 3D-printed case.',
        dlStl: 'Download case.stl',
        dlScad: 'OpenSCAD Source',
        openDocs: 'Assembly Guide',
      },
      next: {
        eyebrow: 'Explore',
        title: 'Interactive simulator and full docs',
        body: 'Try GHOST features in your browser before building, or open the firmware, protocol, and 3D case documentation.',
        guideTitle: 'Playable Interactive Guide',
        guideDesc: '4 hands-on missions: Flash & Boot, SAS Pairing, Blind-Type, and live E2EE GHOST Link.',
        guideBtn: 'Launch Simulator',
        docsTitle: 'Technical Documentation',
        docsDesc: 'BOM, 3D print tolerances, espflash commands, custom XKB layouts, ghost-proto, and relay deploy.',
        docsBtn: 'Browse Docs',
        caseTitle: '3D Enclosure Files',
        caseDesc: 'Download the calibrated STL ready for slicing or customize tolerances in OpenSCAD.',
      },
    },
    callouts: {
      esp32: {
        title: 'Waveshare ESP32-S3-Zero',
        spec: '17.97 x 23.82 x 4.75 mm',
        desc: 'Dual-core Xtensa LX7 with native USB-FS OTG, 2.4 GHz BLE 5.0 & Wi-Fi, 4 MB Flash.',
      },
      ledButtons: {
        title: 'WS2812 RGB + BOOT / RST',
        spec: 'Y = 15.45 mm from rear',
        desc: 'Lid cutouts line up with the status LED, pairing/DFU BOOT button, and Reset.',
      },
      coupler: {
        title: 'DLTech010 USB-C Coupler',
        spec: '10.75 x 19.00 x 6.20 mm',
        desc: 'Coaxial male-to-male plug keeps the front flush for full engagement in recessed laptop ports.',
      },
      enclosure: {
        title: '3D-Printed Case',
        spec: 'PETG / PLA, 4x M2 screws',
        desc: 'Stepped front neck with reversible snap-on cap and crush-rib or foam-tape retention.',
      },
    },
    docs: {
      searchPlaceholder: 'Search docs...',
      noResults: 'No matching sections found.',
      searchMatches: 'matches',
      searchInSections: 'in',
      clearSearch: 'Clear',
      prevMatch: 'Prev',
      nextMatch: 'Next',
      copy: 'Copy',
      copied: 'Copied',
      downloadStl: 'Download STL (ready to slice)',
      downloadScad: 'Download OpenSCAD (.scad)',
    },
    footer: {
      tagline: 'Open-source wireless USB HID and security key.',
      github: 'GitHub',
      releases: 'Releases',
      privacy: 'Privacy Policy',
    },
  },
  cz: {
    nav: {
      overview: 'Přehled',
      guide: 'Průvodce',
      flash: 'Flasher',
      docs: 'Dokumentace',
      privacy: 'Soukromí',
      download: 'Stáhnout',
    },
    hero: {
      title: 'Z mobilu hardwarový USB klíč a bezdrátové HID zařízení.',
      subtitle:
        'Piš hesla naslepo, scrolluj s 12x high-res přesností, potvrzuj FIDO2 passkeys a piš na dálku přes E2EE tunel, bez jakýchkoliv ovladačů v PC.',
      ctaGuide: 'Spustit interaktivní průvodce',
      ctaDownload: 'Stáhnout',
      ctaDocs: 'Otevřít dokumentaci',
      scrollAria: 'Posunout na další sekci',
    },
    downloadModal: {
      title: 'Stáhnout GHOST',
      subtitle: 'Vyber, co potřebuješ. Soubory se stáhnou přímo odsud.',
      appTitle: 'Android aplikace (.apk)',
      appDesc: 'Aplikace pro párování, psaní, touchpad, ovládání médií, FIDO2 i OTA aktualizace.',
      appBtn: 'Stáhnout APK',
      fwTitle: 'ESP32-S3 Firmware (.bin)',
      fwDesc: 'Před stažením vyber přesný typ své desky.',
      fwZeroBtn: 'ESP32-S3-Zero',
      fwDevkitBtn: 'ESP32-S3-DevKit',
      fwSuperMiniBtn: 'S3 SuperMini',
      fwTDongleBtn: 'T-Dongle-S3',
      fwPendriveBtn: 'Pendrive S3',
      flashBrowserBtn: 'Flashnout přes USB (prohlížeč)',
      caseTitle: '3D tištěná krabička',
      caseDesc: 'Hotové STL do sliceru nebo parametrický zdroják v OpenSCADu.',
      caseStlBtn: 'case.stl',
      caseScadBtn: 'case.scad',
      allVersions: 'Zobrazit všechny verze na GitHubu',
      close: 'Zavřít',
    },
    chapters: {
      hid: {
        eyebrow: 'USB HID',
        title: 'Standardní USB HID, které funguje všude',
        body: 'Připojuje se do Windows, Linuxu, macOS, BIOSu i zamčené obrazovky jako kompozitní USB klávesnice, myš, ovladač médií a volitelná flashka.',
        bullets: [
          'Batch i Live klávesnice s XKB rozloženími (US, CZ, SK, DE, UK a vlastní JSON)',
          '12x USB HID High-Resolution Wheel + 500 Hz vyhlazování a kinetic scroll',
          'Media & Presenter ovladač (hlasitost systému i přehrávače, přetáčení, fullscreen, jas)',
          'Quick Presety, widgety na plochu Androidu a Mouse Jiggler',
        ],
      },
      security: {
        eyebrow: 'Bezpečnost',
        title: 'End-to-end šifrování bez telemetrie',
        body: 'Veškerá komunikace přes Bluetooth LE je ověřená per-device klíči a 6místným SAS kódem při párování. S volitelným GHOST Linkem můžeš na dálku přihlásit kamaráda do sdíleného účtu (např. Netflix, HBO) nebo mu zadat heslo přes jeho dongle, aniž bys mu ho musel říkat nebo posílat v chatu.',
        bullets: [
          'FIDO2 / CTAPHID passkeys (až 50 klíčů) s potvrzením biometrikou',
          'Dual-slot BLE OTA aktualizace s SHA-256 kontrolou z GitHub Releases',
          'GHOST Link: přihlášení kamaráda do sdíleného účtu (Netflix, HBO apod.) bez prozrazení hesla (E2EE relay nebo vlastní server)',
          'Crash logy (CRASH.TXT), které nikdy nezapisují psaný text',
        ],
      },
      build: {
        eyebrow: 'Open Hardware',
        title: 'Postav si vlastní za cca 250 Kč.',
        body: 'Waveshare ESP32-S3-Zero a USB-C redukce DLTech010 v přesně odměřené 3D krabičce.',
        dlStl: 'Stáhnout case.stl',
        dlScad: 'OpenSCAD zdroják',
        openDocs: 'Návod na stavbu',
      },
      next: {
        eyebrow: 'Další krok',
        title: 'Interaktivní simulátor a dokumentace',
        body: 'Projdi si funkce GHOST přímo v prohlížeči dřív, než začneš stavět, nebo si stáhni podklady pro 3D tisk a vlastní úpravy.',
        guideTitle: 'Interaktivní průvodce',
        guideDesc: '4 praktické mise: Flash & Boot, SAS párování, slepé psaní a živý E2EE GHOST Link.',
        guideBtn: 'Spustit simulátor',
        docsTitle: 'Technická dokumentace',
        docsDesc: 'BOM, tolerance 3D tisku, příkazy espflash, vlastní layouty, ghost-proto a nasazení relay serveru.',
        docsBtn: 'Procházet dokumentaci',
        caseTitle: '3D krabička ke stažení',
        caseDesc: 'Hotové STL připravené do sliceru nebo úprava rozměrů a tolerancí v OpenSCADu.',
      },
    },
    callouts: {
      esp32: {
        title: 'Waveshare ESP32-S3-Zero',
        spec: '17,97 x 23,82 x 4,75 mm',
        desc: 'Dvoujádrový Xtensa LX7 s nativním USB-FS OTG, BLE 5.0, Wi-Fi a 4 MB Flash.',
      },
      ledButtons: {
        title: 'WS2812 RGB + BOOT / RST',
        spec: 'Y = 15,45 mm od zadní hrany',
        desc: 'Otvory ve víku přesně lícují se stavovou LED, párovacím/DFU tlačítkem BOOT a Resetem.',
      },
      coupler: {
        title: 'DLTech010 USB-C redukce',
        spec: '10,75 x 19,00 x 6,20 mm',
        desc: 'Souosá redukce samec-samec lícující s čelem pro plné zasunutí i do zapuštěných portů.',
      },
      enclosure: {
        title: '3D tištěná krabička',
        spec: 'PETG / PLA, 4x M2 šroubek',
        desc: 'Osazený krček pro otočnou krytku a žebra (nebo pěnová páska) proti vysunutí redukce.',
      },
    },
    docs: {
      searchPlaceholder: 'Hledat v dokumentaci...',
      noResults: 'Nic nenalezeno.',
      searchMatches: 'výskytů',
      searchInSections: 'v',
      clearSearch: 'Zrušit',
      prevMatch: 'Předchozí',
      nextMatch: 'Další',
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
