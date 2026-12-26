const ZERO_WIDTH_RE = /[\u200B-\u200F\u202A-\u202E\uFEFF]/g;
const DIACRITICS_RE = /[\u0300-\u036f]/g;

const HOMOGLYPHS: Record<string, string> = {
  '\u0430': 'a', // а
  '\u0432': 'b', // в
  '\u0441': 'c', // с
  '\u0435': 'e', // е
  '\u043d': 'h', // н
  '\u0456': 'i', // і
  '\u0457': 'i', // ї
  '\u0458': 'j', // ј
  '\u043a': 'k', // к
  '\u043c': 'm', // м
  '\u043e': 'o', // о
  '\u0440': 'p', // р
  '\u0442': 't', // т
  '\u0443': 'y', // у
  '\u0445': 'x', // х
  '\u0455': 's', // ѕ
  '\u043f': 'n', // п
  '\u0433': 'r', // г
  '\u03b1': 'a', // α
  '\u03b5': 'e', // ε
  '\u03b9': 'i', // ι
  '\u03bf': 'o', // ο
  '\u03c1': 'p', // ρ
  '\u03c5': 'u', // υ
  '\u03c7': 'x', // χ
};

const SAFE_WORDS = new Set([
  'montenegro',
  'nigeria',
  'niger',
  'snigger',
  'assassin',
  'assistant',
  'classic',
  'class',
  'password',
  'button',
  'title',
  'cocktail',
  'cockpit',
  'scunthorpe',
  'hello',
  'hunter',
]);

const SLUR_REGEXES: RegExp[] = [
  /n+i+g{2,}/,
  /n+g{2,}[eai]/,
];

const SEVERE_SUBSTRINGS: string[] = [
  'fagot',
  'trany',
  'hitler',
  'heilhitler',
  'siegheil',
  'swastika',
  'retard',
  'wetback',
  'raghead',
  'towelhead',
  'kurva',
  'kokot',
  'zmrd',
  'mrdat',
  'mrdka',
];

const BLOCKED_WORDS: string[] = [
  'negr',
  'negri',
  'negro',
  'fag',
  'dyke',
  'kike',
  'nazi',
  'chink',
  'spic',
  'coon',
  'cunt',
  'pica',
  'pico',
  'fuck',
  'fucker',
  'fucking',
  'shit',
  'bitch',
  'whore',
  'slut',
];

const BLOCKED_WORD_RES: RegExp[] = BLOCKED_WORDS.map(
  (w) => new RegExp(`\\b${w}\\b`),
);

function mapHomoglyphs(text: string): string {
  let out = '';
  for (const ch of text) {
    out += HOMOGLYPHS[ch] ?? ch;
  }
  return out;
}

function mapAsciiArt(text: string): string {
  return text
    .replace(/\|\\\|/g, 'n')
    .replace(/\/\\\//g, 'n')
    .replace(/\|\\\/\|/g, 'm')
    .replace(/!\//g, 'n')
    .replace(/\|\\/g, 'n')
    .replace(/\|\//g, 'n')
    .replace(/\\\//g, 'v')
    .replace(/\|</g, 'k')
    .replace(/\|\)/g, 'd')
    .replace(/\|3/g, 'b');
}

function mapLeet(text: string, pipeOneAs: 'i' | 'l'): string {
  let out = '';
  for (const ch of text) {
    switch (ch) {
      case '0':
        out += 'o';
        break;
      case '1':
      case '|':
        out += pipeOneAs;
        break;
      case '2':
        out += 'z';
        break;
      case '3':
      case '\u20ac':
        out += 'e';
        break;
      case '4':
      case '@':
      case '^':
        out += 'a';
        break;
      case '5':
      case '$':
        out += 's';
        break;
      case '6':
      case '9':
        out += 'g';
        break;
      case '7':
      case '+':
        out += 't';
        break;
      case '8':
        out += 'b';
        break;
      case '!':
      case '\u00a1':
        out += 'i';
        break;
      default:
        out += ch;
        break;
    }
  }
  return out;
}

function checkVariant(mapped: string): boolean {
  const wordsArr = mapped
    .replace(/[^a-z]+/g, ' ')
    .trim()
    .split(/\s+/)
    .filter((w) => w && !SAFE_WORDS.has(w));

  if (!wordsArr.length) return false;

  const words = wordsArr.join(' ');
  const joined = wordsArr.join('');
  const squeezedJoined = joined.replace(/([a-z])\1+/g, '$1');
  const squeezedWords = words.replace(/([a-z])\1+/g, '$1');

  for (const re of SLUR_REGEXES) {
    if (re.test(joined)) return true;
  }
  for (const sub of SEVERE_SUBSTRINGS) {
    if (squeezedJoined.includes(sub)) return true;
  }
  for (const re of BLOCKED_WORD_RES) {
    if (re.test(squeezedWords)) return true;
  }
  return false;
}

export function containsBlockedContent(input: string): boolean {
  if (!input) return false;
  const cleaned = mapHomoglyphs(
    input
      .replace(ZERO_WIDTH_RE, '')
      .normalize('NFKD')
      .replace(DIACRITICS_RE, '')
      .toLowerCase(),
  );
  const artMapped = mapAsciiArt(cleaned);
  return checkVariant(mapLeet(artMapped, 'i')) || checkVariant(mapLeet(artMapped, 'l'));
}
