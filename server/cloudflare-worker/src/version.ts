import { Env } from './types';

export interface ParsedSemver {
  major: number;
  minor: number;
  patch: number;
  preRelease: string | null;
  normalized: string;
}

export interface VersionPolicyState {
  mode: 'disabled' | 'fixed' | 'latest';
  requiredVersion: string | null;
  match: 'gte' | 'exact';
  allowPrereleaseClients: boolean;
  latestIncludePrerelease: boolean;
  repo: string;
  status:
    | 'disabled'
    | 'enforcing'
    | 'invalid_config'
    | 'github_auth_required'
    | 'github_unavailable';
}

export interface ClientVersionCheckResult {
  ok: boolean;
  message?: string;
  requiredVersion?: string;
  match?: 'gte' | 'exact';
  allowPrereleaseClients?: boolean;
}

const DEFAULT_REPO = 'Skardis/GHOST';
const CACHE_TTL_MS = 15 * 60 * 1000;

interface CachedLatest {
  key: string;
  parsed: ParsedSemver | null;
  status: VersionPolicyState['status'];
  fetchedAtMs: number;
}

let latestCache: CachedLatest | null = null;

function parseBoolEnv(raw: string | undefined, fallback: boolean): boolean {
  if (!raw) return fallback;
  const v = raw.trim().toLowerCase();
  if (v === 'true' || v === '1' || v === 'yes') return true;
  if (v === 'false' || v === '0' || v === 'no') return false;
  return fallback;
}

export function parseSemver(raw: string): ParsedSemver | null {
  let s = raw.trim();
  if (!s) return null;
  const lower = s.toLowerCase();
  if (lower.startsWith('app-v')) {
    s = s.slice(5);
  } else if (lower.startsWith('app-')) {
    s = s.slice(4);
  } else if (lower.startsWith('v')) {
    s = s.slice(1);
  }

  const plusIdx = s.indexOf('+');
  if (plusIdx >= 0) {
    s = s.slice(0, plusIdx);
  }

  let preRelease: string | null = null;
  const dashIdx = s.indexOf('-');
  if (dashIdx >= 0) {
    const pre = s.slice(dashIdx + 1).trim();
    if (pre.length > 0) preRelease = pre;
    s = s.slice(0, dashIdx);
  }

  const parts = s.split('.');
  if (parts.length < 2 || parts.length > 3) return null;
  const major = Number(parts[0]);
  const minor = Number(parts[1]);
  const patch = parts.length >= 3 ? Number(parts[2]) : 0;
  if (
    !Number.isInteger(major) ||
    !Number.isInteger(minor) ||
    !Number.isInteger(patch) ||
    major < 0 ||
    minor < 0 ||
    patch < 0
  ) {
    return null;
  }

  const normalized = preRelease
    ? `${major}.${minor}.${patch}-${preRelease}`
    : `${major}.${minor}.${patch}`;
  return { major, minor, patch, preRelease, normalized };
}

function comparePrePart(a: string, b: string): number {
  const aNum = /^\d+$/.test(a);
  const bNum = /^\d+$/.test(b);
  if (aNum && bNum) return Number(a) - Number(b);
  if (aNum !== bNum) return aNum ? -1 : 1;
  return a < b ? -1 : a > b ? 1 : 0;
}

export function compareSemver(a: ParsedSemver, b: ParsedSemver): number {
  if (a.major !== b.major) return a.major - b.major;
  if (a.minor !== b.minor) return a.minor - b.minor;
  if (a.patch !== b.patch) return a.patch - b.patch;
  if (a.preRelease === null && b.preRelease === null) return 0;
  if (a.preRelease === null) return 1;
  if (b.preRelease === null) return -1;

  const ap = a.preRelease.split('.');
  const bp = b.preRelease.split('.');
  const len = Math.max(ap.length, bp.length);
  for (let i = 0; i < len; i++) {
    if (i >= ap.length) return -1;
    if (i >= bp.length) return 1;
    const cmp = comparePrePart(ap[i], bp[i]);
    if (cmp !== 0) return cmp;
  }
  return 0;
}

interface GitHubReleaseItem {
  tag_name?: string;
  draft?: boolean;
  prerelease?: boolean;
}

async function fetchLatestRepoVersion(
  repo: string,
  includePrerelease: boolean,
  token: string,
): Promise<{ parsed: ParsedSemver | null; status: VersionPolicyState['status'] }> {
  const cacheKey = `${repo}|${includePrerelease}|${token ? 'auth' : 'anon'}`;
  const now = Date.now();
  if (
    latestCache &&
    latestCache.key === cacheKey &&
    now - latestCache.fetchedAtMs < CACHE_TTL_MS
  ) {
    return { parsed: latestCache.parsed, status: latestCache.status };
  }

  try {
    const headers: Record<string, string> = {
      Accept: 'application/vnd.github+json',
      'User-Agent': 'ghost-relay',
      'X-GitHub-Api-Version': '2022-11-28',
    };
    if (token) {
      headers['Authorization'] = `Bearer ${token}`;
    }

    const resp = await fetch(
      `https://api.github.com/repos/${repo}/releases?per_page=20`,
      { headers },
    );

    if (resp.status === 401 || resp.status === 403 || resp.status === 404) {
      if (latestCache && latestCache.key === cacheKey && latestCache.parsed) {
        return { parsed: latestCache.parsed, status: latestCache.status };
      }
      const status: VersionPolicyState['status'] = token
        ? 'github_unavailable'
        : 'github_auth_required';
      latestCache = { key: cacheKey, parsed: null, status, fetchedAtMs: now };
      return { parsed: null, status };
    }

    if (!resp.ok) {
      if (latestCache && latestCache.key === cacheKey && latestCache.parsed) {
        return { parsed: latestCache.parsed, status: latestCache.status };
      }
      return { parsed: null, status: 'github_unavailable' };
    }

    const releases = (await resp.json()) as GitHubReleaseItem[];
    let best: ParsedSemver | null = null;
    for (const rel of releases) {
      if (rel.draft) continue;
      const tag = (rel.tag_name ?? '').trim();
      if (!tag || tag.toLowerCase().startsWith('fw-')) continue;
      const parsed = parseSemver(tag);
      if (!parsed) continue;
      const isPre = Boolean(rel.prerelease) || parsed.preRelease !== null;
      if (!includePrerelease && isPre) continue;
      if (!best || compareSemver(parsed, best) > 0) {
        best = parsed;
      }
    }

    const status: VersionPolicyState['status'] = best ? 'enforcing' : 'github_unavailable';
    latestCache = { key: cacheKey, parsed: best, status, fetchedAtMs: now };
    return { parsed: best, status };
  } catch {
    if (latestCache && latestCache.key === cacheKey && latestCache.parsed) {
      return { parsed: latestCache.parsed, status: latestCache.status };
    }
    return { parsed: null, status: 'github_unavailable' };
  }
}

export async function resolveVersionPolicy(env: Env): Promise<VersionPolicyState> {
  const rawReq = (env.REQUIRED_APP_VERSION ?? '').trim();
  const match: 'gte' | 'exact' =
    (env.APP_VERSION_MATCH ?? '').trim().toLowerCase() === 'exact' ? 'exact' : 'gte';
  const latestIncludePrerelease = parseBoolEnv(env.LATEST_INCLUDE_PRERELEASE, false);
  const allowPrereleaseClients = parseBoolEnv(env.ALLOW_PRERELEASE_CLIENTS, false);
  const repo = (env.VERSION_CHECK_REPO ?? '').trim() || DEFAULT_REPO;
  const ghToken = (env.GITHUB_TOKEN ?? '').trim();

  if (!rawReq || rawReq.toLowerCase() === 'off' || rawReq.toLowerCase() === 'none') {
    return {
      mode: 'disabled',
      requiredVersion: null,
      match,
      allowPrereleaseClients,
      latestIncludePrerelease,
      repo,
      status: 'disabled',
    };
  }

  if (rawReq.toLowerCase() === 'latest') {
    const resolved = await fetchLatestRepoVersion(repo, latestIncludePrerelease, ghToken);
    return {
      mode: 'latest',
      requiredVersion: resolved.parsed?.normalized ?? null,
      match,
      allowPrereleaseClients,
      latestIncludePrerelease,
      repo,
      status: resolved.status,
    };
  }

  const parsedFixed = parseSemver(rawReq);
  if (!parsedFixed) {
    return {
      mode: 'fixed',
      requiredVersion: null,
      match,
      allowPrereleaseClients,
      latestIncludePrerelease,
      repo,
      status: 'invalid_config',
    };
  }

  return {
    mode: 'fixed',
    requiredVersion: parsedFixed.normalized,
    match,
    allowPrereleaseClients,
    latestIncludePrerelease,
    repo,
    status: 'enforcing',
  };
}

export function checkClientVersion(
  policy: VersionPolicyState,
  clientVersionRaw: string | null,
): ClientVersionCheckResult {
  if (policy.status !== 'enforcing' || !policy.requiredVersion) {
    return { ok: true };
  }

  const required = parseSemver(policy.requiredVersion);
  if (!required) return { ok: true };

  const client = clientVersionRaw ? parseSemver(clientVersionRaw) : null;
  if (!client) {
    return {
      ok: false,
      requiredVersion: required.normalized,
      match: policy.match,
      allowPrereleaseClients: policy.allowPrereleaseClients,
      message:
        policy.match === 'exact'
          ? `This server requires GHOST App v${required.normalized}. Please update your app.`
          : `This server requires GHOST App v${required.normalized} or newer. Please update your app.`,
    };
  }

  if (policy.match === 'exact') {
    if (compareSemver(client, required) !== 0) {
      return {
        ok: false,
        requiredVersion: required.normalized,
        match: policy.match,
        allowPrereleaseClients: policy.allowPrereleaseClients,
        message: `Server requires exact GHOST App v${required.normalized} (you have v${client.normalized}).`,
      };
    }
    return { ok: true };
  }

  if (!policy.allowPrereleaseClients && client.preRelease !== null) {
    return {
      ok: false,
      requiredVersion: required.normalized,
      match: policy.match,
      allowPrereleaseClients: policy.allowPrereleaseClients,
      message: `Beta/prerelease builds are disabled on this server. Install stable GHOST App v${required.normalized} or newer.`,
    };
  }

  if (compareSemver(client, required) < 0) {
    return {
      ok: false,
      requiredVersion: required.normalized,
      match: policy.match,
      allowPrereleaseClients: policy.allowPrereleaseClients,
      message: `GHOST App v${client.normalized} is outdated. Update to v${required.normalized} or newer.`,
    };
  }

  return { ok: true };
}
