import {
  constantTimeEqualStr,
  generateOtp6,
  generateRoomCode,
  generateToken,
  hashEmailOtp,
  hashPassword,
  hashToken,
  normalizeEmail,
  normalizeRoomCode,
  nowUnix,
  sanitizeScopes,
  sendVerificationEmailResend,
  validateEd25519Pub,
  verifyPassword,
} from './auth';
import {
  DevicePlatform,
  Env,
  InboxStatusResponse,
  PresenceStatus,
  SessionRow,
  UserDeviceDto,
  UserDto,
} from './types';
import { checkClientVersion, resolveVersionPolicy } from './version';

export { InboxHub } from './inbox_do';
export { SessionRelay } from './session_do';

const AUTH_TOKEN_TTL_SECS = 30 * 24 * 3600;
const FRIEND_SESSION_TTL_SECS = 3600;
const MAX_JSON_BODY_BYTES = 16 * 1024;
const DOWNLOAD_CACHE_TTL_MS = 5 * 60 * 1000;

const ALLOWED_DOWNLOAD_ASSETS = new Set([
  'ghost-android.apk',
  'ghost-devkit.bin',
  'ghost-devkit-full.bin',
  'ghost-s3-zero.bin',
  'ghost-s3-zero-full.bin',
  'ghost-supermini.bin',
  'ghost-supermini-full.bin',
  'ghost-t-dongle-s3.bin',
  'ghost-t-dongle-s3-full.bin',
  'ghost-pendrive-s3.bin',
  'ghost-pendrive-s3-full.bin',
  'SHA256SUMS.txt',
  'SHA256SUMS-app.txt',
]);

interface CachedAssetEntry {
  apiUrl: string;
  browserUrl: string;
  size: number;
  tag: string;
}

interface DownloadCatalogCache {
  repo: string;
  fetchedAtMs: number;
  appTag: string | null;
  firmwareTag: string | null;
  assets: Record<string, CachedAssetEntry>;
}

let downloadCache: DownloadCatalogCache | null = null;

async function fetchDownloadCatalog(env: Env): Promise<DownloadCatalogCache | null> {
  const repo = (env.VERSION_CHECK_REPO?.trim() || 'Skardis/GHOST').replace(/^\/+|\/+$/g, '');
  if (
    downloadCache &&
    downloadCache.repo === repo &&
    Date.now() - downloadCache.fetchedAtMs < DOWNLOAD_CACHE_TTL_MS
  ) {
    return downloadCache;
  }

  const headers: Record<string, string> = {
    Accept: 'application/vnd.github+json',
    'User-Agent': 'ghost-relay-downloader/1.0',
  };
  const ghToken = env.GITHUB_TOKEN?.trim();
  if (ghToken) {
    headers.Authorization = `Bearer ${ghToken}`;
  }

  const res = await fetch(`https://api.github.com/repos/${repo}/releases?per_page=20`, {
    headers,
  });
  if (!res.ok) {
    return downloadCache;
  }

  const releases = (await res.json()) as Array<{
    tag_name?: string;
    draft?: boolean;
    prerelease?: boolean;
    assets?: Array<{
      name?: string;
      size?: number;
      url?: string;
      browser_download_url?: string;
    }>;
  }>;

  const assets: Record<string, CachedAssetEntry> = {};
  let appTag: string | null = null;
  let firmwareTag: string | null = null;

  for (const rel of releases) {
    if (rel.draft || rel.prerelease) continue;
    const tag = rel.tag_name?.trim() || '';
    for (const a of rel.assets ?? []) {
      const name = a.name?.trim() || '';
      if (!ALLOWED_DOWNLOAD_ASSETS.has(name) || assets[name]) continue;
      if (!a.url && !a.browser_download_url) continue;
      assets[name] = {
        apiUrl: a.url || '',
        browserUrl: a.browser_download_url || '',
        size: typeof a.size === 'number' ? a.size : 0,
        tag,
      };
      if (name === 'ghost-android.apk' && !appTag) appTag = tag;
      if (name.startsWith('ghost-') && name.endsWith('.bin') && !firmwareTag) {
        firmwareTag = tag;
      }
    }
    if (Object.keys(assets).length >= ALLOWED_DOWNLOAD_ASSETS.size) {
      break;
    }
  }

  downloadCache = {
    repo,
    fetchedAtMs: Date.now(),
    appTag,
    firmwareTag,
    assets,
  };
  return downloadCache;
}

const SECURITY_HEADERS: Record<string, string> = {
  'X-Content-Type-Options': 'nosniff',
  'Cache-Control': 'no-store',
  'X-Robots-Tag': 'noindex, nofollow',
};

const CORS_HEADERS: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, PATCH, DELETE, OPTIONS',
  'Access-Control-Allow-Headers':
    'Content-Type, Authorization, X-Session-Token, X-Ghost-Key, X-Ghost-App-Version',
};

function jsonResp(
  data: unknown,
  status = 200,
  extraHeaders?: Record<string, string>,
): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      'Content-Type': 'application/json',
      ...SECURITY_HEADERS,
      ...CORS_HEADERS,
      ...extraHeaders,
    },
  });
}

function errResp(
  status: number,
  code: string,
  message: string,
  extraHeaders?: Record<string, string>,
): Response {
  return jsonResp({ error: code, message }, status, extraHeaders);
}

function clientIp(request: Request): string {
  return (
    request.headers.get('CF-Connecting-IP')?.trim() ||
    request.headers.get('X-Forwarded-For')?.split(',')[0]?.trim() ||
    'unknown'
  );
}

async function readJsonBody(request: Request): Promise<Record<string, unknown> | Response> {
  const lenHeader = Number(request.headers.get('Content-Length') ?? '0');
  if (Number.isFinite(lenHeader) && lenHeader > MAX_JSON_BODY_BYTES) {
    return errResp(413, 'PAYLOAD_TOO_LARGE', 'Request body exceeds 16 KiB limit');
  }
  const text = await request.text();
  if (new TextEncoder().encode(text).byteLength > MAX_JSON_BODY_BYTES) {
    return errResp(413, 'PAYLOAD_TOO_LARGE', 'Request body exceeds 16 KiB limit');
  }
  if (!text.trim()) return {};
  try {
    const parsed = JSON.parse(text);
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return errResp(400, 'INVALID_JSON', 'Expected JSON object');
    }
    return parsed as Record<string, unknown>;
  } catch {
    return errResp(400, 'INVALID_JSON', 'Malformed JSON body');
  }
}

async function checkRateLimit(
  env: Env,
  bucket: string,
  ip: string,
  maxHits: number,
  windowSecs: number,
): Promise<Response | null> {
  const now = nowUnix();
  const key = `${bucket}:${ip}`;
  const row = await env.DB.prepare(
    'SELECT hits, reset_at FROM rate_limits WHERE bucket_key = ?1',
  )
    .bind(key)
    .first<{ hits: number; reset_at: number }>();

  if (!row || row.reset_at <= now) {
    const resetAt = now + windowSecs;
    await env.DB.prepare(
      `INSERT INTO rate_limits (bucket_key, hits, reset_at) VALUES (?1, 1, ?2)
       ON CONFLICT(bucket_key) DO UPDATE SET hits = 1, reset_at = excluded.reset_at`,
    )
      .bind(key, resetAt)
      .run();
    return null;
  }

  if (row.hits >= maxHits) {
    const retryAfter = Math.max(1, row.reset_at - now);
    return errResp(
      429,
      'RATE_LIMITED',
      'Too many requests, try again shortly',
      { 'Retry-After': String(retryAfter) },
    );
  }

  await env.DB.prepare('UPDATE rate_limits SET hits = hits + 1 WHERE bucket_key = ?1')
    .bind(key)
    .run();
  return null;
}

async function requireAccessKey(env: Env, request: Request): Promise<Response | null> {
  const expected = env.GHOST_ACCESS_KEY?.trim();
  if (!expected) return null;
  const supplied = request.headers.get('X-Ghost-Key')?.trim() ?? '';
  if (!supplied || !(await constantTimeEqualStr(supplied, expected))) {
    return errResp(403, 'ACCESS_KEY_REQUIRED', 'Valid X-Ghost-Key server access key required');
  }
  return null;
}

function extractBearer(request: Request): string | null {
  const auth = request.headers.get('Authorization');
  if (!auth) return null;
  if (!auth.toLowerCase().startsWith('bearer ')) return null;
  const tok = auth.slice(7).trim();
  return tok.length > 0 ? tok : null;
}

function extractSessionOrBearer(request: Request): string | null {
  const xTok = request.headers.get('X-Session-Token')?.trim();
  if (xTok) return xTok;
  return extractBearer(request);
}

async function authenticateBearer(
  env: Env,
  rawToken: string,
): Promise<UserDto | null> {
  const tHash = await hashToken(rawToken);
  const now = nowUnix();
  const row = await env.DB.prepare(
    `SELECT u.id, u.name, u.email, u.public_key, u.created_at
     FROM auth_tokens t
     JOIN users u ON u.id = t.user_id
     WHERE t.token_hash = ?1 AND t.expires_at > ?2`,
  )
    .bind(tHash, now)
    .first<{
      id: string;
      name: string;
      email: string;
      public_key: string;
      created_at: number;
    }>();

  if (!row) return null;
  return {
    id: row.id,
    name: row.name,
    email: row.email,
    publicKey: row.public_key,
    createdAt: row.created_at,
  };
}

async function requireUser(
  env: Env,
  request: Request,
): Promise<{ user: UserDto; token: string } | Response> {
  const token = extractBearer(request);
  if (!token) return errResp(401, 'UNAUTHORIZED', 'Missing Bearer token');
  const user = await authenticateBearer(env, token);
  if (!user) return errResp(401, 'UNAUTHORIZED', 'Invalid or expired token');
  return { user, token };
}

let devicesTableEnsured = false;

async function ensureDevicesTable(env: Env): Promise<void> {
  if (devicesTableEnsured) return;
  await env.DB.prepare(
    `CREATE TABLE IF NOT EXISTS user_devices (
       id TEXT PRIMARY KEY,
       user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
       name TEXT NOT NULL,
       platform TEXT NOT NULL,
       public_key TEXT NOT NULL,
       allow_direct_input INTEGER NOT NULL DEFAULT 1,
       last_seen_at INTEGER NOT NULL,
       created_at INTEGER NOT NULL
     )`,
  ).run();
  await env.DB.prepare(
    `CREATE INDEX IF NOT EXISTS idx_user_devices_user ON user_devices(user_id)`,
  ).run();
  devicesTableEnsured = true;
}

function normalizePlatform(raw: unknown): DevicePlatform {
  if (typeof raw !== 'string') return 'unknown';
  const v = raw.trim().toLowerCase();
  if (v === 'linux' || v === 'windows' || v === 'macos' || v === 'android' || v === 'ios') {
    return v;
  }
  return 'unknown';
}

function sanitizeDeviceId(raw: unknown): string | null {
  if (typeof raw !== 'string') return null;
  const trimmed = raw.trim();
  if (trimmed.length < 4 || trimmed.length > 64) return null;
  if (!/^[A-Za-z0-9_-]+$/.test(trimmed)) return null;
  return trimmed;
}

interface UserDeviceRow {
  id: string;
  user_id: string;
  name: string;
  platform: string;
  public_key: string;
  allow_direct_input: number;
  last_seen_at: number;
  created_at: number;
}

function toUserDeviceDto(
  row: UserDeviceRow,
  status: InboxStatusResponse,
): UserDeviceDto {
  const live = status.devices?.[row.id];
  return {
    id: row.id,
    name: row.name,
    platform: normalizePlatform(row.platform),
    publicKey: row.public_key,
    allowDirectInput: row.allow_direct_input !== 0,
    online: live?.online ?? false,
    hosting: live?.hosting ?? false,
    dongleName: live?.dongleName ?? null,
    directInputReady: live?.directInputReady ?? false,
    lastSeenAt: row.last_seen_at,
    createdAt: row.created_at,
  };
}

async function notifyUserInbox(
  env: Env,
  userId: string,
  payload: unknown,
  targetDeviceId?: string,
): Promise<void> {
  const id = env.INBOX_HUB.idFromName(userId);
  const stub = env.INBOX_HUB.get(id);
  const targetUrl = targetDeviceId
    ? `https://do.internal/notify?targetDeviceId=${encodeURIComponent(targetDeviceId)}`
    : 'https://do.internal/notify';
  await stub.fetch(targetUrl, {
    method: 'POST',
    body: JSON.stringify(payload),
  });
}

async function disconnectUserDevice(
  env: Env,
  userId: string,
  targetDeviceId: string,
): Promise<void> {
  const id = env.INBOX_HUB.idFromName(userId);
  const stub = env.INBOX_HUB.get(id);
  await stub.fetch(
    `https://do.internal/disconnect-device?targetDeviceId=${encodeURIComponent(targetDeviceId)}`,
    { method: 'POST' },
  );
}

async function getInboxStatus(env: Env, userId: string): Promise<InboxStatusResponse> {
  const id = env.INBOX_HUB.idFromName(userId);
  const stub = env.INBOX_HUB.get(id);
  const res = await stub.fetch('https://do.internal/status');
  const data = (await res.json()) as Partial<InboxStatusResponse>;
  return {
    online: Boolean(data.online),
    hosting: Boolean(data.hosting),
    hostingDongleName: data.hostingDongleName ?? null,
    devices: data.devices ?? {},
  };
}

async function getUserPresence(env: Env, userId: string): Promise<PresenceStatus> {
  const full = await getInboxStatus(env, userId);
  return {
    online: full.online,
    hosting: full.hosting,
    hostingDongleName: full.hostingDongleName,
  };
}

function parseScopes(raw: string): string[] {
  try {
    const arr = JSON.parse(raw);
    return Array.isArray(arr) ? arr.filter((x): x is string => typeof x === 'string') : ['type'];
  } catch {
    return ['type'];
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === 'OPTIONS') {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const url = new URL(request.url);
    const path = url.pathname;
    const method = request.method;

    try {
      if (
        (method === 'GET' || method === 'HEAD') &&
        !path.startsWith('/api/') &&
        !path.startsWith('/ws/') &&
        env.ASSETS
      ) {
        const assetRes = await env.ASSETS.fetch(request);
        if (assetRes.status !== 404 || path.includes('.')) {
          return assetRes;
        }
        return env.ASSETS.fetch(new Request(new URL('/', request.url), request));
      }

      if (method === 'GET' && path === '/api/download/latest') {
        const catalog = await fetchDownloadCatalog(env);
        if (!catalog) {
          return errResp(502, 'RELEASES_UNAVAILABLE', 'Could not fetch GitHub releases');
        }
        const summary: Record<string, { tag: string; size: number; url: string }> = {};
        for (const [name, entry] of Object.entries(catalog.assets)) {
          summary[name] = {
            tag: entry.tag,
            size: entry.size,
            url: `/api/download/asset/${encodeURIComponent(name)}`,
          };
        }
        return jsonResp(
          {
            repo: catalog.repo,
            appTag: catalog.appTag,
            firmwareTag: catalog.firmwareTag,
            assets: summary,
          },
          200,
          { 'Cache-Control': 'public, max-age=300' },
        );
      }

      const dlMatch = path.match(/^\/api\/download\/asset\/([^/]+)$/);
      if ((method === 'GET' || method === 'HEAD') && dlMatch) {
        const filename = decodeURIComponent(dlMatch[1]);
        if (!ALLOWED_DOWNLOAD_ASSETS.has(filename)) {
          return errResp(404, 'ASSET_NOT_FOUND', 'Unknown release asset');
        }
        const catalog = await fetchDownloadCatalog(env);
        const entry = catalog?.assets[filename];
        if (!entry) {
          return errResp(404, 'ASSET_NOT_FOUND', 'Release asset not found');
        }
        const ghToken = env.GITHUB_TOKEN?.trim();
        const upstreamHeaders: Record<string, string> = {
          'User-Agent': 'ghost-relay-downloader/1.0',
          Accept: 'application/octet-stream',
        };
        const targetUrl = ghToken && entry.apiUrl ? entry.apiUrl : entry.browserUrl || entry.apiUrl;
        if (ghToken && entry.apiUrl) {
          upstreamHeaders.Authorization = `Bearer ${ghToken}`;
        }
        const upstream = await fetch(targetUrl, {
          method: 'GET',
          headers: upstreamHeaders,
          redirect: 'follow',
        });
        if (!upstream.ok) {
          return errResp(502, 'UPSTREAM_ERROR', `Failed to fetch asset (${upstream.status})`);
        }
        const contentType = filename.endsWith('.apk')
          ? 'application/vnd.android.package-archive'
          : filename.endsWith('.txt')
            ? 'text/plain; charset=utf-8'
            : 'application/octet-stream';
        const respHeaders = new Headers({
          'Content-Type': contentType,
          'Content-Disposition': `attachment; filename="${filename}"`,
          'X-Content-Type-Options': 'nosniff',
          'Cache-Control': 'public, max-age=300',
        });
        const upstreamLen = upstream.headers.get('Content-Length');
        if (upstreamLen) respHeaders.set('Content-Length', upstreamLen);
        return new Response(method === 'HEAD' ? null : upstream.body, {
          status: 200,
          headers: respHeaders,
        });
      }

      if (method === 'GET' && path === '/api/v1/health') {
        const versionPolicy = await resolveVersionPolicy(env);
        return jsonResp({
          ok: true,
          server: 'ghost-relay-cloudflare',
          version: '2.0.0',
          p2pSignaling: true,
          accessKeyRequired: Boolean(env.GHOST_ACCESS_KEY?.trim()),
          registrationOpen: env.ALLOW_REGISTRATION !== 'false',
          emailVerificationRequired: Boolean(env.RESEND_API_KEY?.trim()),
          minAppVersion: versionPolicy.requiredVersion,
          versionPolicy,
        });
      }

      if (path.startsWith('/api/v1/') || path === '/ws/inbox') {
        const versionPolicy = await resolveVersionPolicy(env);
        const clientVer =
          request.headers.get('X-Ghost-App-Version') ?? url.searchParams.get('v');
        const check = checkClientVersion(versionPolicy, clientVer);
        if (!check.ok) {
          return jsonResp(
            {
              error: 'APP_UPDATE_REQUIRED',
              message: check.message ?? 'Please update GHOST App',
              requiredVersion: check.requiredVersion ?? null,
              match: check.match ?? 'gte',
              allowPrereleaseClients: check.allowPrereleaseClients ?? false,
            },
            426,
          );
        }
      }

      if (method === 'POST' && path === '/api/v1/auth/register') {
        if (env.ALLOW_REGISTRATION === 'false') {
          return errResp(403, 'REGISTRATION_DISABLED', 'Public registration is disabled on this server');
        }
        const accessErr = await requireAccessKey(env, request);
        if (accessErr) return accessErr;
        const limitErr = await checkRateLimit(env, 'register', clientIp(request), 5, 600);
        if (limitErr) return limitErr;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const name = typeof body.name === 'string' ? body.name.trim() : '';
        const email = typeof body.email === 'string' ? normalizeEmail(body.email) : null;
        const password = typeof body.password === 'string' ? body.password : '';
        const publicKey =
          typeof body.publicKey === 'string' ? validateEd25519Pub(body.publicKey) : null;

        if (!name || name.length > 64) {
          return errResp(400, 'INVALID_NAME', 'Name must be 1..64 characters');
        }
        if (!email) return errResp(400, 'INVALID_EMAIL', 'Invalid email address');
        if (password.length < 8 || password.length > 256) {
          return errResp(400, 'INVALID_PASSWORD', 'Password must be at least 8 characters');
        }
        if (!publicKey) {
          return errResp(400, 'INVALID_PUBLIC_KEY', 'Expected base64url 32-byte Ed25519 public key');
        }

        const existing = await env.DB.prepare(
          'SELECT id, email_verified FROM users WHERE email = ?1',
        )
          .bind(email)
          .first<{ id: string; email_verified: number }>();
        if (existing && existing.email_verified !== 0) {
          return errResp(409, 'EMAIL_EXISTS', 'An account with this email already exists');
        }

        const now = nowUnix();
        const pwHash = await hashPassword(password);
        const resendKey = env.RESEND_API_KEY?.trim() ?? '';

        if (resendKey.length > 0) {
          const userId = existing?.id ?? crypto.randomUUID();
          const code = generateOtp6();
          const codeHash = await hashEmailOtp(email, code);
          const expiresAt = now + 900;
          const from = env.EMAIL_FROM?.trim() || 'GHOST Link <noreply@martinskarda.cz>';

          if (existing) {
            await env.DB.prepare(
              'UPDATE users SET name = ?1, password_hash = ?2, public_key = ?3 WHERE id = ?4',
            )
              .bind(name, pwHash, publicKey, userId)
              .run();
          } else {
            await env.DB.prepare(
              `INSERT INTO users (id, name, email, password_hash, public_key, email_verified, created_at)
               VALUES (?1, ?2, ?3, ?4, ?5, 0, ?6)`,
            )
              .bind(userId, name, email, pwHash, publicKey, now)
              .run();
          }

          await env.DB.prepare(
            `INSERT INTO email_verifications (email, code_hash, attempts, expires_at, last_sent_at)
             VALUES (?1, ?2, 0, ?3, ?4)
             ON CONFLICT(email) DO UPDATE SET
               code_hash = excluded.code_hash,
               attempts = 0,
               expires_at = excluded.expires_at,
               last_sent_at = excluded.last_sent_at`,
          )
            .bind(email, codeHash, expiresAt, now)
            .run();

          await sendVerificationEmailResend(resendKey, from, email, name, code);

          return jsonResp(
            {
              verificationRequired: true,
              email,
              expiresInSeconds: 900,
            },
            202,
          );
        }

        const userId = existing?.id ?? crypto.randomUUID();
        const token = generateToken();
        const tHash = await hashToken(token);

        await env.DB.batch([
          existing
            ? env.DB.prepare(
                'UPDATE users SET name = ?1, password_hash = ?2, public_key = ?3, email_verified = 1 WHERE id = ?4',
              ).bind(name, pwHash, publicKey, userId)
            : env.DB.prepare(
                `INSERT INTO users (id, name, email, password_hash, public_key, email_verified, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, 1, ?6)`,
              ).bind(userId, name, email, pwHash, publicKey, now),
          env.DB.prepare(
            `INSERT INTO auth_tokens (token_hash, user_id, expires_at, created_at)
             VALUES (?1, ?2, ?3, ?4)`,
          ).bind(tHash, userId, now + AUTH_TOKEN_TTL_SECS, now),
        ]);

        return jsonResp(
          {
            verificationRequired: false,
            token,
            user: { id: userId, name, email, publicKey, createdAt: now },
          },
          201,
        );
      }

      if (method === 'POST' && path === '/api/v1/auth/verify-email') {
        const limitErr = await checkRateLimit(env, 'verify_email', clientIp(request), 10, 300);
        if (limitErr) return limitErr;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const email = typeof body.email === 'string' ? normalizeEmail(body.email) : null;
        const code = typeof body.code === 'string' ? body.code.trim() : '';
        if (!email) return errResp(400, 'INVALID_EMAIL', 'Invalid email address');
        if (!/^\d{6}$/.test(code)) {
          return errResp(400, 'INVALID_CODE', 'Enter the 6-digit verification code');
        }

        const otpRow = await env.DB.prepare(
          'SELECT code_hash, attempts, expires_at FROM email_verifications WHERE email = ?1',
        )
          .bind(email)
          .first<{ code_hash: string; attempts: number; expires_at: number }>();
        if (!otpRow) {
          return errResp(404, 'OTP_NOT_FOUND', 'No active verification code for this email');
        }
        const now = nowUnix();
        if (otpRow.expires_at <= now) {
          await env.DB.prepare('DELETE FROM email_verifications WHERE email = ?1').bind(email).run();
          return errResp(410, 'OTP_EXPIRED', 'Verification code expired — request a new one');
        }

        const expectedHash = await hashEmailOtp(email, code);
        if (!(await constantTimeEqualStr(expectedHash, otpRow.code_hash))) {
          const nextAttempts = otpRow.attempts + 1;
          if (nextAttempts >= 5) {
            await env.DB.prepare('DELETE FROM email_verifications WHERE email = ?1')
              .bind(email)
              .run();
            return errResp(
              429,
              'OTP_TOO_MANY_ATTEMPTS',
              'Too many wrong attempts — request a new code',
            );
          }
          await env.DB.prepare(
            'UPDATE email_verifications SET attempts = ?1 WHERE email = ?2',
          )
            .bind(nextAttempts, email)
            .run();
          return errResp(400, 'INVALID_OTP', 'Incorrect verification code');
        }

        const userRow = await env.DB.prepare(
          'SELECT id, name, email, public_key, created_at FROM users WHERE email = ?1',
        )
          .bind(email)
          .first<{
            id: string;
            name: string;
            email: string;
            public_key: string;
            created_at: number;
          }>();
        if (!userRow) return errResp(404, 'USER_NOT_FOUND', 'Account not found');

        const token = generateToken();
        const tHash = await hashToken(token);
        await env.DB.batch([
          env.DB.prepare('UPDATE users SET email_verified = 1 WHERE id = ?1').bind(userRow.id),
          env.DB.prepare('DELETE FROM email_verifications WHERE email = ?1').bind(email),
          env.DB.prepare(
            `INSERT INTO auth_tokens (token_hash, user_id, expires_at, created_at)
             VALUES (?1, ?2, ?3, ?4)`,
          ).bind(tHash, userRow.id, now + AUTH_TOKEN_TTL_SECS, now),
        ]);

        return jsonResp({
          token,
          user: {
            id: userRow.id,
            name: userRow.name,
            email: userRow.email,
            publicKey: userRow.public_key,
            createdAt: userRow.created_at,
          },
        });
      }

      if (method === 'POST' && path === '/api/v1/auth/resend-code') {
        const limitErr = await checkRateLimit(env, 'resend_code', clientIp(request), 4, 600);
        if (limitErr) return limitErr;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const email = typeof body.email === 'string' ? normalizeEmail(body.email) : null;
        if (!email) return errResp(400, 'INVALID_EMAIL', 'Invalid email address');

        const resendKey = env.RESEND_API_KEY?.trim() ?? '';
        if (!resendKey) {
          return errResp(400, 'VERIFICATION_NOT_ENABLED', 'Email verification is not enabled');
        }

        const userRow = await env.DB.prepare(
          'SELECT id, name, email_verified FROM users WHERE email = ?1',
        )
          .bind(email)
          .first<{ id: string; name: string; email_verified: number }>();
        if (!userRow) return errResp(404, 'USER_NOT_FOUND', 'Account not found');
        if (userRow.email_verified !== 0) {
          return errResp(400, 'ALREADY_VERIFIED', 'Email is already verified');
        }

        const now = nowUnix();
        const prev = await env.DB.prepare(
          'SELECT last_sent_at FROM email_verifications WHERE email = ?1',
        )
          .bind(email)
          .first<{ last_sent_at: number }>();
        if (prev && now - prev.last_sent_at < 45) {
          return errResp(429, 'COOLDOWN', 'Wait 45 seconds before requesting another code');
        }

        const code = generateOtp6();
        const codeHash = await hashEmailOtp(email, code);
        const from = env.EMAIL_FROM?.trim() || 'GHOST Link <noreply@martinskarda.cz>';
        await env.DB.prepare(
          `INSERT INTO email_verifications (email, code_hash, attempts, expires_at, last_sent_at)
           VALUES (?1, ?2, 0, ?3, ?4)
           ON CONFLICT(email) DO UPDATE SET
             code_hash = excluded.code_hash,
             attempts = 0,
             expires_at = excluded.expires_at,
             last_sent_at = excluded.last_sent_at`,
        )
          .bind(email, codeHash, now + 900, now)
          .run();

        await sendVerificationEmailResend(resendKey, from, email, userRow.name, code);
        return jsonResp({ ok: true, expiresInSeconds: 900 });
      }

      if (method === 'POST' && path === '/api/v1/auth/login') {
        const limitErr = await checkRateLimit(env, 'login', clientIp(request), 12, 300);
        if (limitErr) return limitErr;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const email = typeof body.email === 'string' ? normalizeEmail(body.email) : null;
        const password = typeof body.password === 'string' ? body.password : '';
        if (!email) return errResp(401, 'INVALID_CREDENTIALS', 'Invalid email or password');

        const row = await env.DB.prepare(
          'SELECT id, name, email, password_hash, public_key, email_verified, created_at FROM users WHERE email = ?1',
        )
          .bind(email)
          .first<{
            id: string;
            name: string;
            email: string;
            password_hash: string;
            public_key: string;
            email_verified: number;
            created_at: number;
          }>();

        if (!row || !(await verifyPassword(password, row.password_hash))) {
          return errResp(401, 'INVALID_CREDENTIALS', 'Invalid email or password');
        }
        if (row.email_verified === 0) {
          return errResp(
            403,
            'EMAIL_NOT_VERIFIED',
            'Please verify your email address with the 6-digit code first',
          );
        }

        let pk = row.public_key;
        if (typeof body.publicKey === 'string' && body.publicKey.trim().length > 0) {
          const valid = validateEd25519Pub(body.publicKey);
          if (!valid) return errResp(400, 'INVALID_PUBLIC_KEY', 'Invalid Ed25519 public key');
          pk = valid;
          await env.DB.prepare('UPDATE users SET public_key = ?1 WHERE id = ?2')
            .bind(pk, row.id)
            .run();
        }

        const now = nowUnix();
        const token = generateToken();
        const tHash = await hashToken(token);
        await env.DB.prepare(
          `INSERT INTO auth_tokens (token_hash, user_id, expires_at, created_at)
           VALUES (?1, ?2, ?3, ?4)`,
        )
          .bind(tHash, row.id, now + AUTH_TOKEN_TTL_SECS, now)
          .run();

        return jsonResp({
          token,
          user: {
            id: row.id,
            name: row.name,
            email: row.email,
            publicKey: pk,
            createdAt: row.created_at,
          },
        });
      }

      if (method === 'GET' && path === '/api/v1/auth/me') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        return jsonResp({ user: auth.user });
      }

      if (method === 'POST' && path === '/api/v1/auth/logout') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const tHash = await hashToken(auth.token);
        await env.DB.prepare('DELETE FROM auth_tokens WHERE token_hash = ?1').bind(tHash).run();
        return jsonResp({ ok: true });
      }

      if (method === 'POST' && path === '/api/v1/devices/register') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        await ensureDevicesTable(env);
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;

        const rawId = typeof body.deviceId === 'string' ? body.deviceId.trim() : '';
        const deviceId = rawId.length > 0 ? sanitizeDeviceId(rawId) : crypto.randomUUID();
        if (!deviceId) {
          return errResp(400, 'INVALID_DEVICE_ID', 'deviceId must be 4..64 chars [A-Za-z0-9_-]');
        }
        const name = typeof body.name === 'string' ? body.name.trim() : '';
        if (!name || name.length > 64) {
          return errResp(400, 'INVALID_NAME', 'name must be 1..64 characters');
        }
        const platform = normalizePlatform(body.platform);
        const publicKey =
          typeof body.publicKey === 'string' ? validateEd25519Pub(body.publicKey) : null;
        if (!publicKey) {
          return errResp(400, 'INVALID_PUBLIC_KEY', 'Invalid Ed25519 public key');
        }
        const allowDirectInput = body.allowDirectInput === undefined ? true : Boolean(body.allowDirectInput);

        const existing = await env.DB.prepare('SELECT user_id FROM user_devices WHERE id = ?1')
          .bind(deviceId)
          .first<{ user_id: string }>();
        if (existing && existing.user_id !== auth.user.id) {
          return errResp(403, 'FORBIDDEN', 'Device ID belongs to another account');
        }

        const now = nowUnix();
        await env.DB.prepare(
          `INSERT INTO user_devices (id, user_id, name, platform, public_key, allow_direct_input, last_seen_at, created_at)
           VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7)
           ON CONFLICT(id) DO UPDATE SET
             name = excluded.name,
             platform = excluded.platform,
             public_key = excluded.public_key,
             allow_direct_input = excluded.allow_direct_input,
             last_seen_at = excluded.last_seen_at`,
        )
          .bind(deviceId, auth.user.id, name, platform, publicKey, allowDirectInput ? 1 : 0, now)
          .run();

        const row = await env.DB.prepare('SELECT * FROM user_devices WHERE id = ?1')
          .bind(deviceId)
          .first<UserDeviceRow>();
        const status = await getInboxStatus(env, auth.user.id);
        await notifyUserInbox(env, auth.user.id, { t: 'devices_changed' });
        return jsonResp({ device: row ? toUserDeviceDto(row, status) : null });
      }

      if (method === 'GET' && path === '/api/v1/devices') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        await ensureDevicesTable(env);

        const { results } = await env.DB.prepare(
          'SELECT * FROM user_devices WHERE user_id = ?1 ORDER BY last_seen_at DESC',
        )
          .bind(auth.user.id)
          .all<UserDeviceRow>();
        const status = await getInboxStatus(env, auth.user.id);
        return jsonResp({
          devices: results.map((r) => toUserDeviceDto(r, status)),
        });
      }

      const deviceMatch = path.match(/^\/api\/v1\/devices\/([^/]+)$/);
      if (deviceMatch && (method === 'PATCH' || method === 'DELETE')) {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        await ensureDevicesTable(env);
        const deviceId = decodeURIComponent(deviceMatch[1]).trim();
        const existing = await env.DB.prepare(
          'SELECT * FROM user_devices WHERE id = ?1 AND user_id = ?2',
        )
          .bind(deviceId, auth.user.id)
          .first<UserDeviceRow>();
        if (!existing) {
          return errResp(404, 'DEVICE_NOT_FOUND', 'Device not found');
        }

        if (method === 'DELETE') {
          await env.DB.prepare('DELETE FROM user_devices WHERE id = ?1 AND user_id = ?2')
            .bind(deviceId, auth.user.id)
            .run();
          await disconnectUserDevice(env, auth.user.id, deviceId).catch(() => {});
          await notifyUserInbox(env, auth.user.id, { t: 'devices_changed' });
          return jsonResp({ ok: true });
        }

        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        let nextName = existing.name;
        if (typeof body.name === 'string') {
          const t = body.name.trim();
          if (!t || t.length > 64) {
            return errResp(400, 'INVALID_NAME', 'name must be 1..64 characters');
          }
          nextName = t;
        }
        const nextAllow =
          typeof body.allowDirectInput === 'boolean'
            ? body.allowDirectInput
            : existing.allow_direct_input !== 0;

        await env.DB.prepare(
          'UPDATE user_devices SET name = ?1, allow_direct_input = ?2 WHERE id = ?3 AND user_id = ?4',
        )
          .bind(nextName, nextAllow ? 1 : 0, deviceId, auth.user.id)
          .run();
        const updated = await env.DB.prepare(
          'SELECT * FROM user_devices WHERE id = ?1 AND user_id = ?2',
        )
          .bind(deviceId, auth.user.id)
          .first<UserDeviceRow>();
        const status = await getInboxStatus(env, auth.user.id);
        await notifyUserInbox(env, auth.user.id, { t: 'devices_changed' });
        return jsonResp({ device: updated ? toUserDeviceDto(updated, status) : null });
      }

      if (method === 'POST' && path === '/api/v1/sessions/device') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        await ensureDevicesTable(env);
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;

        const targetDeviceId =
          typeof body.targetDeviceId === 'string' ? body.targetDeviceId.trim() : '';
        const sourceDeviceId =
          typeof body.sourceDeviceId === 'string' ? body.sourceDeviceId.trim() : '';
        if (!targetDeviceId) {
          return errResp(400, 'INVALID_TARGET', 'targetDeviceId is required');
        }
        if (sourceDeviceId && sourceDeviceId === targetDeviceId) {
          return errResp(400, 'INVALID_TARGET', 'Cannot connect a device to itself');
        }

        const rawScopes =
          Array.isArray(body.scopes) && body.scopes.length > 0
            ? body.scopes
            : ['type', 'text', 'media', 'mouse'];
        const scopes = sanitizeScopes(rawScopes);

        const target = await env.DB.prepare(
          'SELECT * FROM user_devices WHERE id = ?1 AND user_id = ?2',
        )
          .bind(targetDeviceId, auth.user.id)
          .first<UserDeviceRow>();
        if (!target) {
          return errResp(404, 'DEVICE_NOT_FOUND', 'Target device not found');
        }

        let sourceName = auth.user.name;
        let sourcePlatform: DevicePlatform = 'unknown';
        let sourcePublicKey = auth.user.publicKey;
        if (sourceDeviceId) {
          const src = await env.DB.prepare(
            'SELECT * FROM user_devices WHERE id = ?1 AND user_id = ?2',
          )
            .bind(sourceDeviceId, auth.user.id)
            .first<UserDeviceRow>();
          if (src) {
            sourceName = src.name;
            sourcePlatform = normalizePlatform(src.platform);
            sourcePublicKey = src.public_key;
          }
        }

        const sessionId = crypto.randomUUID();
        const hostToken = generateToken();
        const clientToken = generateToken();
        const hostTokenHash = await hashToken(hostToken);
        const clientTokenHash = await hashToken(clientToken);
        const now = nowUnix();
        const expiresAt = now + FRIEND_SESSION_TTL_SECS;

        await env.DB.prepare(
          `INSERT INTO sessions (
             id, kind, host_user_id, client_user_id, host_name, host_public_key,
             client_name, client_public_key, host_token_hash, client_token_hash,
             scopes, status, auto_approved, expires_at, created_at
           ) VALUES (?1, 'device', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 'approved', 1, ?11, ?12)`,
        )
          .bind(
            sessionId,
            auth.user.id,
            auth.user.id,
            target.name,
            target.public_key,
            sourceName,
            sourcePublicKey,
            hostTokenHash,
            clientTokenHash,
            JSON.stringify(scopes),
            expiresAt,
            now,
          )
          .run();

        await notifyUserInbox(
          env,
          auth.user.id,
          {
            t: 'device_session_incoming',
            sessionId,
            hostToken,
            sourceDeviceId: sourceDeviceId || null,
            sourceName,
            sourcePlatform,
            sourcePublicKey,
            targetDeviceId: target.id,
            scopes,
            expiresAt,
          },
          target.id,
        );

        return jsonResp(
          {
            sessionId,
            status: 'approved',
            autoApproved: true,
            clientToken,
            hostName: target.name,
            hostPublicKey: target.public_key,
            targetDeviceId: target.id,
            targetPlatform: normalizePlatform(target.platform),
            scopes,
            expiresAt,
          },
          201,
        );
      }

      if (method === 'GET' && path === '/api/v1/friends') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const userId = auth.user.id;

        const { results } = await env.DB.prepare(
          `SELECT f.id AS fid, f.requester_id, f.addressee_id, f.status,
                  f.requester_allows_addressee, f.addressee_allows_requester,
                  f.requester_scopes, f.addressee_scopes, f.created_at AS f_created,
                  ru.id AS rid, ru.name AS rname, ru.email AS remail, ru.public_key AS rpk,
                  au.id AS aid, au.name AS aname, au.email AS aemail, au.public_key AS apk
           FROM friendships f
           JOIN users ru ON ru.id = f.requester_id
           JOIN users au ON au.id = f.addressee_id
           WHERE f.requester_id = ?1 OR f.addressee_id = ?1
           ORDER BY f.created_at DESC`,
        )
          .bind(userId)
          .all<Record<string, unknown>>();

        const friends: Array<Record<string, unknown>> = [];
        const incomingRequests: Array<Record<string, unknown>> = [];
        const outgoingRequests: Array<Record<string, unknown>> = [];

        for (const r of results) {
          const isReq = r.requester_id === userId;
          const peerId = String(isReq ? r.aid : r.rid);
          const peerName = String(isReq ? r.aname : r.rname);
          const peerEmail = String(isReq ? r.aemail : r.remail);
          const peerPk = String(isReq ? r.apk : r.rpk);

          if (r.status === 'accepted') {
            const presence = await getUserPresence(env, peerId);
            const reqAllows = Number(r.requester_allows_addressee) !== 0;
            const addrAllows = Number(r.addressee_allows_requester) !== 0;
            const reqScopes = parseScopes(String(r.requester_scopes));
            const addrScopes = parseScopes(String(r.addressee_scopes));
            friends.push({
              friendshipId: r.fid,
              userId: peerId,
              name: peerName,
              email: peerEmail,
              publicKey: peerPk,
              iAllowThem: isReq ? reqAllows : addrAllows,
              myScopesForThem: isReq ? reqScopes : addrScopes,
              theyAllowMe: isReq ? addrAllows : reqAllows,
              theirScopesForMe: isReq ? addrScopes : reqScopes,
              online: presence.online,
              hosting: presence.hosting,
              hostingDongleName: presence.hostingDongleName,
            });
          } else {
            const item = {
              friendshipId: r.fid,
              userId: peerId,
              name: peerName,
              email: peerEmail,
              publicKey: peerPk,
              createdAt: Number(r.f_created),
            };
            if (isReq) outgoingRequests.push(item);
            else incomingRequests.push(item);
          }
        }

        const now = nowUnix();
        const pendingInvites: Array<Record<string, unknown>> = [];
        const inviteRows = await env.DB.prepare(
          `SELECT s.id, s.host_user_id, s.host_name, s.host_public_key, s.scopes, s.expires_at,
                  u.email AS host_email
           FROM sessions s
           JOIN users u ON u.id = s.host_user_id
           WHERE s.kind = 'friend'
             AND s.client_user_id = ?1
             AND s.status = 'approved'
             AND s.auto_approved = 0
             AND s.expires_at > ?2
           ORDER BY s.created_at DESC`,
        )
          .bind(userId, now)
          .all<Record<string, unknown>>();
        for (const r of inviteRows.results) {
          const hostUserId = String(r.host_user_id);
          const presence = await getUserPresence(env, hostUserId);
          pendingInvites.push({
            sessionId: String(r.id),
            hostUserId,
            hostName: String(r.host_name),
            hostEmail: String(r.host_email ?? ''),
            hostPublicKey: String(r.host_public_key),
            dongleName: presence.hostingDongleName ?? 'GHOST Dongle',
            scopes: parseScopes(String(r.scopes)),
            expiresAt: Number(r.expires_at),
          });
        }

        const pendingSessionRequests: Array<Record<string, unknown>> = [];
        const reqRows = await env.DB.prepare(
          `SELECT s.id, s.client_name, s.client_public_key, s.scopes, s.expires_at,
                  u.email AS client_email
           FROM sessions s
           LEFT JOIN users u ON u.id = s.client_user_id
           WHERE s.kind = 'friend'
             AND s.host_user_id = ?1
             AND s.status = 'pending'
             AND s.expires_at > ?2
           ORDER BY s.created_at DESC`,
        )
          .bind(userId, now)
          .all<Record<string, unknown>>();
        for (const r of reqRows.results) {
          pendingSessionRequests.push({
            sessionId: String(r.id),
            clientName: String(r.client_name ?? 'Friend'),
            clientEmail: r.client_email ? String(r.client_email) : null,
            clientPublicKey: String(r.client_public_key ?? ''),
            scopes: parseScopes(String(r.scopes)),
            expiresAt: Number(r.expires_at),
          });
        }

        return jsonResp({
          friends,
          incomingRequests,
          outgoingRequests,
          pendingInvites,
          pendingSessionRequests,
        });
      }

      if (method === 'POST' && path === '/api/v1/friends/request') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const email = typeof body.email === 'string' ? normalizeEmail(body.email) : null;
        if (!email) return errResp(400, 'INVALID_EMAIL', 'Invalid email address');

        const target = await env.DB.prepare('SELECT id FROM users WHERE email = ?1')
          .bind(email)
          .first<{ id: string }>();
        if (!target) return errResp(404, 'USER_NOT_FOUND', 'No user found with that email');
        if (target.id === auth.user.id) {
          return errResp(400, 'SELF_FRIEND', 'Cannot add yourself as a friend');
        }

        const existing = await env.DB.prepare(
          `SELECT id, requester_id, status FROM friendships
           WHERE (requester_id = ?1 AND addressee_id = ?2)
              OR (requester_id = ?2 AND addressee_id = ?1)`,
        )
          .bind(auth.user.id, target.id)
          .first<{ id: string; requester_id: string; status: string }>();

        if (existing) {
          if (existing.status === 'accepted') {
            return errResp(409, 'ALREADY_FRIENDS', 'Already connected as friends');
          }
          if (existing.requester_id === target.id) {
            await env.DB.prepare("UPDATE friendships SET status = 'accepted' WHERE id = ?1")
              .bind(existing.id)
              .run();
            await notifyUserInbox(env, target.id, { t: 'friend_update' });
            return jsonResp({ friendshipId: existing.id, status: 'accepted' }, 201);
          }
          return errResp(409, 'REQUEST_EXISTS', 'Friend request already pending');
        }

        const fid = crypto.randomUUID();
        const now = nowUnix();
        await env.DB.prepare(
          `INSERT INTO friendships (id, requester_id, addressee_id, status, created_at)
           VALUES (?1, ?2, ?3, 'pending', ?4)`,
        )
          .bind(fid, auth.user.id, target.id, now)
          .run();
        await notifyUserInbox(env, target.id, { t: 'friend_update' });
        return jsonResp({ friendshipId: fid, status: 'pending' }, 201);
      }

      const acceptMatch = path.match(/^\/api\/v1\/friends\/([^/]+)\/accept$/);
      if (method === 'POST' && acceptMatch) {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const fid = acceptMatch[1];
        const row = await env.DB.prepare(
          'SELECT requester_id, addressee_id, status FROM friendships WHERE id = ?1',
        )
          .bind(fid)
          .first<{ requester_id: string; addressee_id: string; status: string }>();
        if (!row) return errResp(404, 'NOT_FOUND', 'Request not found');
        if (row.addressee_id !== auth.user.id) {
          return errResp(403, 'FORBIDDEN', 'Only the recipient can accept');
        }
        if (row.status === 'pending') {
          await env.DB.prepare("UPDATE friendships SET status = 'accepted' WHERE id = ?1")
            .bind(fid)
            .run();
        }
        await notifyUserInbox(env, row.requester_id, { t: 'friend_update' });
        return jsonResp({ ok: true });
      }

      const permMatch = path.match(/^\/api\/v1\/friends\/([^/]+)\/permissions$/);
      if (method === 'PATCH' && permMatch) {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const fid = permMatch[1];
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const alwaysAllow = Boolean(body.alwaysAllow);
        const scopes = sanitizeScopes(body.scopes);
        const row = await env.DB.prepare(
          'SELECT requester_id, addressee_id, status FROM friendships WHERE id = ?1',
        )
          .bind(fid)
          .first<{ requester_id: string; addressee_id: string; status: string }>();
        if (!row) return errResp(404, 'NOT_FOUND', 'Friendship not found');
        if (row.status !== 'accepted') {
          return errResp(400, 'NOT_ACCEPTED', 'Friend request has not been accepted yet');
        }
        const scopesJson = JSON.stringify(scopes);
        const allowInt = alwaysAllow ? 1 : 0;
        let otherId: string;
        if (row.requester_id === auth.user.id) {
          otherId = row.addressee_id;
          await env.DB.prepare(
            'UPDATE friendships SET requester_allows_addressee = ?1, requester_scopes = ?2 WHERE id = ?3',
          )
            .bind(allowInt, scopesJson, fid)
            .run();
        } else if (row.addressee_id === auth.user.id) {
          otherId = row.requester_id;
          await env.DB.prepare(
            'UPDATE friendships SET addressee_allows_requester = ?1, addressee_scopes = ?2 WHERE id = ?3',
          )
            .bind(allowInt, scopesJson, fid)
            .run();
        } else {
          return errResp(403, 'FORBIDDEN', 'Not allowed');
        }
        await notifyUserInbox(env, otherId, { t: 'friend_update' });
        return jsonResp({ ok: true, alwaysAllow, scopes });
      }

      const deleteFriendMatch = path.match(/^\/api\/v1\/friends\/([^/]+)$/);
      if (method === 'DELETE' && deleteFriendMatch) {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const fid = deleteFriendMatch[1];
        const row = await env.DB.prepare(
          'SELECT requester_id, addressee_id FROM friendships WHERE id = ?1',
        )
          .bind(fid)
          .first<{ requester_id: string; addressee_id: string }>();
        if (!row) return errResp(404, 'NOT_FOUND', 'Friendship not found');
        if (row.requester_id !== auth.user.id && row.addressee_id !== auth.user.id) {
          return errResp(403, 'FORBIDDEN', 'Not allowed');
        }
        const otherId = row.requester_id === auth.user.id ? row.addressee_id : row.requester_id;
        await env.DB.prepare('DELETE FROM friendships WHERE id = ?1').bind(fid).run();
        await notifyUserInbox(env, otherId, { t: 'friend_update' });
        return jsonResp({ ok: true });
      }

      if (method === 'POST' && path === '/api/v1/sessions/friend') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const hostUserId = typeof body.hostUserId === 'string' ? body.hostUserId.trim() : '';
        const scopes = sanitizeScopes(body.scopes);

        const host = await env.DB.prepare(
          'SELECT id, name, email, public_key FROM users WHERE id = ?1',
        )
          .bind(hostUserId)
          .first<{ id: string; name: string; email: string; public_key: string }>();
        if (!host) return errResp(404, 'HOST_NOT_FOUND', 'Target user not found');

        const f = await env.DB.prepare(
          `SELECT requester_id, status,
                  requester_allows_addressee, addressee_allows_requester,
                  requester_scopes, addressee_scopes
           FROM friendships
           WHERE (requester_id = ?1 AND addressee_id = ?2)
              OR (requester_id = ?2 AND addressee_id = ?1)`,
        )
          .bind(auth.user.id, hostUserId)
          .first<{
            requester_id: string;
            status: string;
            requester_allows_addressee: number;
            addressee_allows_requester: number;
            requester_scopes: string;
            addressee_scopes: string;
          }>();
        if (!f || f.status !== 'accepted') {
          return errResp(403, 'NOT_FRIENDS', 'You must be accepted friends to connect');
        }

        const hostAllows =
          (f.requester_id === hostUserId
            ? f.requester_allows_addressee
            : f.addressee_allows_requester) !== 0;
        const hostScopes = parseScopes(
          f.requester_id === hostUserId ? f.requester_scopes : f.addressee_scopes,
        );
        const autoApproved = hostAllows && scopes.every((s) => hostScopes.includes(s));
        const status = autoApproved ? 'approved' : 'pending';

        const sessionId = crypto.randomUUID();
        const hostToken = generateToken();
        const clientToken = generateToken();
        const hostTokenHash = await hashToken(hostToken);
        const clientTokenHash = await hashToken(clientToken);
        const now = nowUnix();
        const expiresAt = now + FRIEND_SESSION_TTL_SECS;

        await env.DB.prepare(
          `INSERT INTO sessions (
             id, kind, host_user_id, client_user_id, host_name, host_public_key,
             client_name, client_public_key, host_token_hash, client_token_hash,
             scopes, status, auto_approved, expires_at, created_at
           ) VALUES (?1, 'friend', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)`,
        )
          .bind(
            sessionId,
            host.id,
            auth.user.id,
            host.name,
            host.public_key,
            auth.user.name,
            auth.user.publicKey,
            hostTokenHash,
            clientTokenHash,
            JSON.stringify(scopes),
            status,
            autoApproved ? 1 : 0,
            expiresAt,
            now,
          )
          .run();

        await notifyUserInbox(env, host.id, {
          t: autoApproved ? 'session_auto_approved' : 'session_request',
          sessionId,
          clientUserId: auth.user.id,
          clientName: auth.user.name,
          clientEmail: auth.user.email,
          clientPublicKey: auth.user.publicKey,
          scopes,
        });

        return jsonResp(
          {
            sessionId,
            status,
            autoApproved,
            clientToken,
            hostName: host.name,
            hostPublicKey: host.public_key,
            scopes,
            expiresAt,
          },
          201,
        );
      }

      if (method === 'POST' && path === '/api/v1/sessions/invite') {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const clientUserId =
          typeof body.clientUserId === 'string' ? body.clientUserId.trim() : '';
        const dongleName =
          typeof body.dongleName === 'string' ? body.dongleName.trim() : 'GHOST Dongle';
        const scopes = sanitizeScopes(body.scopes);
        const rawTtl = typeof body.ttlSeconds === 'number' ? body.ttlSeconds : 900;
        const ttl = Math.min(3600, Math.max(60, Math.floor(rawTtl)));

        const peer = await env.DB.prepare(
          'SELECT id, name, email, public_key FROM users WHERE id = ?1',
        )
          .bind(clientUserId)
          .first<{ id: string; name: string; email: string; public_key: string }>();
        if (!peer) return errResp(404, 'CLIENT_NOT_FOUND', 'Friend not found');

        const f = await env.DB.prepare(
          `SELECT status FROM friendships
           WHERE (requester_id = ?1 AND addressee_id = ?2)
              OR (requester_id = ?2 AND addressee_id = ?1)`,
        )
          .bind(auth.user.id, clientUserId)
          .first<{ status: string }>();
        if (!f || f.status !== 'accepted') {
          return errResp(403, 'NOT_FRIENDS', 'You must be accepted friends to invite');
        }

        const sessionId = crypto.randomUUID();
        const hostToken = generateToken();
        const clientToken = generateToken();
        const hostTokenHash = await hashToken(hostToken);
        const clientTokenHash = await hashToken(clientToken);
        const now = nowUnix();
        const expiresAt = now + ttl;

        await env.DB.prepare(
          `INSERT INTO sessions (
             id, kind, host_user_id, client_user_id, host_name, host_public_key,
             client_name, client_public_key, host_token_hash, client_token_hash,
             scopes, status, auto_approved, expires_at, created_at
           ) VALUES (?1, 'friend', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 'approved', 0, ?11, ?12)`,
        )
          .bind(
            sessionId,
            auth.user.id,
            peer.id,
            auth.user.name,
            auth.user.publicKey,
            peer.name,
            peer.public_key,
            hostTokenHash,
            clientTokenHash,
            JSON.stringify(scopes),
            expiresAt,
            now,
          )
          .run();

        await notifyUserInbox(env, peer.id, {
          t: 'session_invite',
          sessionId,
          hostUserId: auth.user.id,
          hostName: auth.user.name,
          hostEmail: auth.user.email,
          hostPublicKey: auth.user.publicKey,
          dongleName,
          scopes,
          expiresAt,
        });

        return jsonResp(
          {
            sessionId,
            status: 'approved',
            hostToken,
            clientName: peer.name,
            clientPublicKey: peer.public_key,
            scopes,
            expiresAt,
          },
          201,
        );
      }

      const respondMatch = path.match(/^\/api\/v1\/sessions\/([^/]+)\/respond$/);
      if (method === 'POST' && respondMatch) {
        const auth = await requireUser(env, request);
        if (auth instanceof Response) return auth;
        const sessionId = respondMatch[1];
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const approve = Boolean(body.approve);

        const sess = await env.DB.prepare('SELECT * FROM sessions WHERE id = ?1')
          .bind(sessionId)
          .first<SessionRow>();
        if (!sess) return errResp(404, 'NOT_FOUND', 'Session not found');
        if (sess.host_user_id !== auth.user.id) {
          return errResp(403, 'FORBIDDEN', 'Not the host');
        }
        if (sess.expires_at <= nowUnix() || sess.status === 'revoked') {
          return errResp(410, 'EXPIRED', 'Session expired or revoked');
        }
        const nextStatus = approve ? 'approved' : 'denied';
        await env.DB.prepare('UPDATE sessions SET status = ?1 WHERE id = ?2')
          .bind(nextStatus, sessionId)
          .run();

        if (sess.client_user_id) {
          await notifyUserInbox(
            env,
            sess.client_user_id,
            approve
              ? {
                  t: 'session_approved',
                  sessionId: sess.id,
                  hostUserId: auth.user.id,
                  hostName: sess.host_name,
                  hostPublicKey: sess.host_public_key,
                  scopes: parseScopes(sess.scopes),
                }
              : { t: 'session_denied', sessionId: sess.id },
          );
        }

        return jsonResp({ ok: true, status: nextStatus });
      }

      const revokeMatch = path.match(/^\/api\/v1\/sessions\/([^/]+)\/revoke$/);
      if (method === 'POST' && revokeMatch) {
        const sessionId = revokeMatch[1];
        const rawTok = extractSessionOrBearer(request);
        if (!rawTok) return errResp(401, 'UNAUTHORIZED', 'Missing session or bearer token');

        const sess = await env.DB.prepare('SELECT * FROM sessions WHERE id = ?1')
          .bind(sessionId)
          .first<SessionRow>();
        if (!sess) return errResp(404, 'NOT_FOUND', 'Session not found');

        const tokHash = await hashToken(rawTok);
        const authedUser = await authenticateBearer(env, rawTok);
        const authorized =
          sess.host_token_hash === tokHash ||
          sess.client_token_hash === tokHash ||
          (authedUser !== null &&
            (sess.host_user_id === authedUser.id || sess.client_user_id === authedUser.id));
        if (!authorized) return errResp(403, 'FORBIDDEN', 'Not allowed');

        await env.DB.prepare("UPDATE sessions SET status = 'revoked' WHERE id = ?1")
          .bind(sessionId)
          .run();

        const msg = { t: 'session_revoked', sessionId };
        if (sess.host_user_id) await notifyUserInbox(env, sess.host_user_id, msg);
        if (sess.client_user_id) await notifyUserInbox(env, sess.client_user_id, msg);

        const doId = env.SESSION_RELAY.idFromName(sessionId);
        await env.SESSION_RELAY.get(doId).fetch('https://do.internal/revoke', {
          method: 'POST',
          body: JSON.stringify(msg),
        });

        return jsonResp({ ok: true });
      }

      if (method === 'POST' && path === '/api/v1/rooms') {
        const accessErr = await requireAccessKey(env, request);
        if (accessErr) return accessErr;
        const limitErr = await checkRateLimit(env, 'rooms_create', clientIp(request), 10, 600);
        if (limitErr) return limitErr;
        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const hostName = typeof body.hostName === 'string' ? body.hostName.trim() : '';
        const hostPublicKey =
          typeof body.hostPublicKey === 'string' ? validateEd25519Pub(body.hostPublicKey) : null;
        if (!hostName || hostName.length > 64) {
          return errResp(400, 'INVALID_NAME', 'hostName must be 1..64 characters');
        }
        if (!hostPublicKey) {
          return errResp(400, 'INVALID_PUBLIC_KEY', 'Invalid Ed25519 hostPublicKey');
        }
        const scopes = sanitizeScopes(body.scopes);
        const rawTtl = typeof body.ttlSeconds === 'number' ? body.ttlSeconds : 900;
        const ttl = Math.min(3600, Math.max(60, Math.floor(rawTtl)));

        const now = nowUnix();
        const expiresAt = now + ttl;
        const sessionId = crypto.randomUUID();
        const hostToken = generateToken();
        const hostTokenHash = await hashToken(hostToken);
        const roomCode = generateRoomCode();

        await env.DB.batch([
          env.DB.prepare(
            `INSERT INTO sessions (
               id, kind, host_user_id, client_user_id, host_name, host_public_key,
               client_name, client_public_key, host_token_hash, client_token_hash,
               scopes, status, auto_approved, expires_at, created_at
             ) VALUES (?1, 'guest', NULL, NULL, ?2, ?3, NULL, NULL, ?4, NULL, ?5, 'approved', 0, ?6, ?7)`,
          ).bind(
            sessionId,
            hostName,
            hostPublicKey,
            hostTokenHash,
            JSON.stringify(scopes),
            expiresAt,
            now,
          ),
          env.DB.prepare(
            `INSERT INTO guest_rooms (room_code, session_id, claimed, expires_at)
             VALUES (?1, ?2, 0, ?3)`,
          ).bind(roomCode, sessionId, expiresAt),
        ]);

        return jsonResp(
          {
            roomCode,
            sessionId,
            hostToken,
            expiresAt,
            scopes,
          },
          201,
        );
      }

      const joinMatch = path.match(/^\/api\/v1\/rooms\/([^/]+)\/join$/);
      if (method === 'POST' && joinMatch) {
        const limitErr = await checkRateLimit(env, 'rooms_join', clientIp(request), 10, 300);
        if (limitErr) return limitErr;
        const code = normalizeRoomCode(decodeURIComponent(joinMatch[1]));
        if (!code) return errResp(400, 'INVALID_CODE', 'Invalid 8-character room code');

        const body = await readJsonBody(request);
        if (body instanceof Response) return body;
        const guestName = typeof body.guestName === 'string' ? body.guestName.trim() : '';
        const guestPublicKey =
          typeof body.guestPublicKey === 'string' ? validateEd25519Pub(body.guestPublicKey) : null;
        if (!guestName || guestName.length > 64) {
          return errResp(400, 'INVALID_NAME', 'guestName must be 1..64 characters');
        }
        if (!guestPublicKey) {
          return errResp(400, 'INVALID_PUBLIC_KEY', 'Invalid Ed25519 guestPublicKey');
        }

        const room = await env.DB.prepare(
          'SELECT session_id, claimed, expires_at FROM guest_rooms WHERE room_code = ?1',
        )
          .bind(code)
          .first<{ session_id: string; claimed: number; expires_at: number }>();
        if (!room) return errResp(404, 'ROOM_NOT_FOUND', 'Room code not found');
        if (room.claimed !== 0) {
          return errResp(409, 'ROOM_ALREADY_CLAIMED', 'This one-time code has already been used');
        }
        if (room.expires_at <= nowUnix()) {
          return errResp(410, 'ROOM_EXPIRED', 'Room code has expired or was revoked');
        }

        const sess = await env.DB.prepare('SELECT * FROM sessions WHERE id = ?1')
          .bind(room.session_id)
          .first<SessionRow>();
        if (!sess || sess.status === 'revoked') {
          return errResp(410, 'ROOM_EXPIRED', 'Room code has expired or was revoked');
        }

        const claimRes = await env.DB.prepare(
          'UPDATE guest_rooms SET claimed = 1 WHERE room_code = ?1 AND claimed = 0',
        )
          .bind(code)
          .run();
        if ((claimRes.meta?.changes ?? 0) === 0) {
          return errResp(409, 'ROOM_ALREADY_CLAIMED', 'This one-time code has already been used');
        }

        const guestToken = generateToken();
        const guestTokenHash = await hashToken(guestToken);
        await env.DB.prepare(
          'UPDATE sessions SET client_name = ?1, client_public_key = ?2, client_token_hash = ?3 WHERE id = ?4',
        )
          .bind(guestName, guestPublicKey, guestTokenHash, sess.id)
          .run();

        const doId = env.SESSION_RELAY.idFromName(sess.id);
        await env.SESSION_RELAY.get(doId).fetch('https://do.internal/notify-host', {
          method: 'POST',
          body: JSON.stringify({
            t: 'guest_claimed',
            sessionId: sess.id,
            guestName,
            guestPublicKey,
          }),
        });

        return jsonResp({
          sessionId: sess.id,
          guestToken,
          hostName: sess.host_name,
          hostPublicKey: sess.host_public_key,
          scopes: parseScopes(sess.scopes),
          expiresAt: sess.expires_at,
        });
      }

      if (method === 'GET' && path === '/ws/inbox') {
        const token = url.searchParams.get('token')?.trim();
        if (!token) return errResp(401, 'UNAUTHORIZED', 'Missing token');
        const user = await authenticateBearer(env, token);
        if (!user) return errResp(401, 'UNAUTHORIZED', 'Invalid auth token');
        const rawDeviceId = url.searchParams.get('deviceId')?.trim() ?? '';
        const deviceId = rawDeviceId.length > 0 ? sanitizeDeviceId(rawDeviceId) : null;
        if (deviceId) {
          await ensureDevicesTable(env);
          await env.DB.prepare(
            'UPDATE user_devices SET last_seen_at = ?1 WHERE id = ?2 AND user_id = ?3',
          )
            .bind(nowUnix(), deviceId, user.id)
            .run()
            .catch(() => {});
        }
        const doId = env.INBOX_HUB.idFromName(user.id);
        const doUrl = new URL(request.url);
        doUrl.searchParams.set('userId', user.id);
        if (deviceId) {
          doUrl.searchParams.set('deviceId', deviceId);
        }
        return env.INBOX_HUB.get(doId).fetch(new Request(doUrl.toString(), request));
      }

      const wsSessionMatch = path.match(/^\/ws\/session\/([^/]+)$/);
      if (method === 'GET' && wsSessionMatch) {
        const sessionId = wsSessionMatch[1];
        const token = url.searchParams.get('token')?.trim() ?? '';
        const role = (url.searchParams.get('role')?.trim() ?? '').toLowerCase();
        if (role !== 'host' && role !== 'client') {
          return errResp(400, 'INVALID_ROLE', 'role must be host or client');
        }
        const sess = await env.DB.prepare('SELECT * FROM sessions WHERE id = ?1')
          .bind(sessionId)
          .first<SessionRow>();
        if (!sess) return errResp(404, 'NOT_FOUND', 'Session not found');
        if (sess.expires_at <= nowUnix() || sess.status === 'revoked' || sess.status === 'denied') {
          return errResp(410, 'EXPIRED', 'Session expired or revoked');
        }
        const tokHash = await hashToken(token);
        const authedUser = await authenticateBearer(env, token);
        const ok =
          role === 'host'
            ? sess.host_token_hash === tokHash ||
              (sess.host_user_id !== null && sess.host_user_id === authedUser?.id)
            : sess.client_token_hash === tokHash ||
              (sess.client_user_id !== null && sess.client_user_id === authedUser?.id);
        if (!ok) return errResp(401, 'UNAUTHORIZED', 'Invalid session token');

        const doId = env.SESSION_RELAY.idFromName(sessionId);
        return env.SESSION_RELAY.get(doId).fetch(request);
      }

      return errResp(404, 'NOT_FOUND', 'Unknown endpoint');
    } catch (e) {
      return errResp(500, 'INTERNAL_ERROR', e instanceof Error ? e.message : String(e));
    }
  },
};
