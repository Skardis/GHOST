import type { DocSection } from '../data/docs';
import type { Lang } from '../data/i18n';

export interface DocSearchHit {
  slug: string;
  group: DocSection['group'];
  title: string;
  matchedHeading: string | null;
  snippetHtml: string;
  matchCount: number;
  score: number;
}

function escapeHtml(raw: string): string {
  return raw
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

export function normalizeSearch(input: string): string {
  return input
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase();
}

export function tokenizeQuery(query: string): string[] {
  const parts = normalizeSearch(query.trim()).split(/\s+/).filter(Boolean);
  return Array.from(new Set(parts));
}

export function stripHtmlToText(html: string): string {
  return html
    .replace(/<\/?(?:p|div|li|ul|ol|h[1-6]|tr|td|th|br|pre|code|table|thead|tbody)[^>]*>/gi, ' ')
    .replace(/<[^>]+>/g, '')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&nbsp;/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

interface NormalizedMap {
  norm: string;
  starts: number[];
  ends: number[];
}

function buildNormalizedMap(raw: string): NormalizedMap {
  let norm = '';
  const starts: number[] = [];
  const ends: number[] = [];
  for (let i = 0; i < raw.length; ) {
    const cp = raw.codePointAt(i)!;
    const ch = String.fromCodePoint(cp);
    const nextIdx = i + ch.length;
    const n = normalizeSearch(ch);
    for (let j = 0; j < n.length; j++) {
      norm += n[j];
      starts.push(i);
      ends.push(nextIdx);
    }
    i = nextIdx;
  }
  return { norm, starts, ends };
}

interface MatchRange {
  start: number;
  end: number;
}

function findTokenRanges(raw: string, tokens: string[]): MatchRange[] {
  if (!tokens.length || !raw) return [];
  const { norm, starts, ends } = buildNormalizedMap(raw);
  if (!norm) return [];

  const found: MatchRange[] = [];
  for (const tok of tokens) {
    let from = 0;
    while (from <= norm.length - tok.length) {
      const idx = norm.indexOf(tok, from);
      if (idx === -1) break;
      const start = starts[idx];
      const end = ends[idx + tok.length - 1];
      if (end > start) {
        found.push({ start, end });
      }
      from = idx + tok.length;
    }
  }
  if (!found.length) return [];

  found.sort((a, b) => a.start - b.start || b.end - a.end);
  const merged: MatchRange[] = [found[0]];
  for (let i = 1; i < found.length; i++) {
    const prev = merged[merged.length - 1];
    const cur = found[i];
    if (cur.start <= prev.end) {
      if (cur.end > prev.end) prev.end = cur.end;
    } else {
      merged.push(cur);
    }
  }
  return merged;
}

function countTokenOccurrences(normText: string, tokens: string[]): number {
  let count = 0;
  for (const tok of tokens) {
    let from = 0;
    while (from <= normText.length - tok.length) {
      const idx = normText.indexOf(tok, from);
      if (idx === -1) break;
      count++;
      from = idx + tok.length;
    }
  }
  return count;
}

function buildSnippetHtml(text: string, tokens: string[], maxLen = 110): string {
  const ranges = findTokenRanges(text, tokens);
  if (!ranges.length) {
    const clipped = text.length > maxLen ? `${text.slice(0, maxLen).trimEnd()}...` : text;
    return escapeHtml(clipped);
  }

  const first = ranges[0];
  let sliceStart = Math.max(0, first.start - 36);
  let sliceEnd = Math.min(text.length, sliceStart + maxLen);
  if (sliceEnd - sliceStart < maxLen && sliceStart > 0) {
    sliceStart = Math.max(0, sliceEnd - maxLen);
  }
  if (sliceStart > 0) {
    const spaceIdx = text.indexOf(' ', sliceStart);
    if (spaceIdx !== -1 && spaceIdx < first.start) {
      sliceStart = spaceIdx + 1;
    }
  }
  if (sliceEnd < text.length) {
    const lastSpace = text.lastIndexOf(' ', sliceEnd);
    if (lastSpace > first.end) {
      sliceEnd = lastSpace;
    }
  }

  let out = sliceStart > 0 ? '...' : '';
  let cursor = sliceStart;
  for (const r of ranges) {
    if (r.end <= sliceStart) continue;
    if (r.start >= sliceEnd) break;
    const s = Math.max(r.start, sliceStart);
    const e = Math.min(r.end, sliceEnd);
    if (s > cursor) out += escapeHtml(text.slice(cursor, s));
    out += `<mark>${escapeHtml(text.slice(s, e))}</mark>`;
    cursor = e;
  }
  if (cursor < sliceEnd) out += escapeHtml(text.slice(cursor, sliceEnd));
  if (sliceEnd < text.length) out += '...';
  return out;
}

interface HtmlBlock {
  heading: string | null;
  text: string;
}

function splitHtmlIntoBlocks(html: string): HtmlBlock[] {
  const blocks: HtmlBlock[] = [];
  const regex = /<h3[^>]*>([\s\S]*?)<\/h3>/gi;
  let lastIndex = 0;
  let currentHeading: string | null = null;
  let match: RegExpExecArray | null;

  while ((match = regex.exec(html)) !== null) {
    const chunk = html.slice(lastIndex, match.index);
    const text = stripHtmlToText(chunk);
    if (text || currentHeading) {
      blocks.push({ heading: currentHeading, text });
    }
    currentHeading = stripHtmlToText(match[1]) || null;
    lastIndex = regex.lastIndex;
  }

  const tailText = stripHtmlToText(html.slice(lastIndex));
  if (tailText || currentHeading) {
    blocks.push({ heading: currentHeading, text: tailText });
  }
  return blocks;
}

export function searchDocs(sections: DocSection[], lang: Lang, query: string): DocSearchHit[] {
  const tokens = tokenizeQuery(query);
  if (!tokens.length) return [];

  const hits: DocSearchHit[] = [];

  for (const sec of sections) {
    const title = sec.title[lang];
    const summary = sec.summary[lang];
    const bodyText = stripHtmlToText(sec.html[lang]);
    const haystack = normalizeSearch(`${title} ${summary} ${sec.keywords} ${bodyText}`);

    if (!tokens.every((t) => haystack.includes(t))) continue;

    const normTitle = normalizeSearch(title);
    const normSummary = normalizeSearch(summary);
    let score = 0;

    for (const t of tokens) {
      if (normTitle.includes(t)) score += 30;
      if (normSummary.includes(t)) score += 12;
    }

    const blocks = splitHtmlIntoBlocks(sec.html[lang]);
    let bestHeading: string | null = null;
    let bestBlockText = summary || bodyText;
    let bestBlockScore = -1;

    for (const block of blocks) {
      const normHead = block.heading ? normalizeSearch(block.heading) : '';
      const normBody = normalizeSearch(block.text);
      let blockScore = 0;
      let bodyMatched = false;
      for (const t of tokens) {
        if (normHead && normHead.includes(t)) {
          score += 20;
          blockScore += 20;
        }
        if (normBody.includes(t)) {
          score += 5;
          blockScore += 5;
          bodyMatched = true;
        }
      }
      if (blockScore > bestBlockScore && (bodyMatched || normHead)) {
        bestBlockScore = blockScore;
        bestHeading = block.heading;
        bestBlockText = block.text || block.heading || bestBlockText;
      }
    }

    if (bestBlockScore <= 0 && !tokens.some((t) => normSummary.includes(t))) {
      bestBlockText = bodyText || summary;
    } else if (bestBlockScore <= 0 && tokens.some((t) => normSummary.includes(t))) {
      bestBlockText = summary;
      bestHeading = null;
    }

    const matchCount = countTokenOccurrences(
      normalizeSearch(`${title} ${summary} ${bodyText}`),
      tokens,
    );

    hits.push({
      slug: sec.slug,
      group: sec.group,
      title,
      matchedHeading: bestHeading,
      snippetHtml: buildSnippetHtml(bestBlockText, tokens),
      matchCount: Math.max(1, matchCount),
      score,
    });
  }

  hits.sort((a, b) => b.score - a.score || b.matchCount - a.matchCount);
  return hits;
}

export function highlightElementMatches(container: HTMLElement, query: string): HTMLElement[] {
  // Remove previous highlights and merge adjacent text nodes.
  const existing = container.querySelectorAll('mark.doc-highlight');
  existing.forEach((mark) => {
    const parent = mark.parentNode;
    if (!parent) return;
    parent.replaceChild(document.createTextNode(mark.textContent ?? ''), mark);
    parent.normalize();
  });

  const tokens = tokenizeQuery(query);
  if (!tokens.length) return [];

  const textNodes: Text[] = [];
  const walker = document.createTreeWalker(container, NodeFilter.SHOW_TEXT, {
    acceptNode(node) {
      const parent = node.parentElement;
      if (!parent || !node.nodeValue) return NodeFilter.FILTER_REJECT;
      if (
        parent.closest('.copy-btn, .docs-match-bar, button, input, script, style')
      ) {
        return NodeFilter.FILTER_REJECT;
      }
      return NodeFilter.FILTER_ACCEPT;
    },
  });

  let currentNode: Node | null;
  while ((currentNode = walker.nextNode()) !== null) {
    textNodes.push(currentNode as Text);
  }

  const createdMarks: HTMLElement[] = [];

  for (const node of textNodes) {
    const raw = node.nodeValue ?? '';
    const ranges = findTokenRanges(raw, tokens);
    if (!ranges.length) continue;

    const frag = document.createDocumentFragment();
    let cursor = 0;
    for (const r of ranges) {
      if (r.start > cursor) {
        frag.appendChild(document.createTextNode(raw.slice(cursor, r.start)));
      }
      const mark = document.createElement('mark');
      mark.className = 'doc-highlight';
      mark.textContent = raw.slice(r.start, r.end);
      frag.appendChild(mark);
      createdMarks.push(mark);
      cursor = r.end;
    }
    if (cursor < raw.length) {
      frag.appendChild(document.createTextNode(raw.slice(cursor)));
    }
    node.parentNode?.replaceChild(frag, node);
  }

  return createdMarks;
}
