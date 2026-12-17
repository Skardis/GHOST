import { ALLOWED_SCOPES } from './types';

const ROOM_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

export function nowUnix(): number {
  return Math.floor(Date.now() / 1000);
}

export function base64UrlEncode(bytes: Uint8Array): string {
  let bin = '';
  for (let i = 0; i < bytes.length; i++) {
    bin += String.fromCharCode(bytes[i]);
  }
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function base64UrlDecode(str: string): Uint8Array | null {
  try {
    const pad = '='.repeat((4 - (str.length % 4)) % 4);
    const b64 = (str + pad).replace(/-/g, '+').replace(/_/g, '/');
    const bin = atob(b64);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) {
      out[i] = bin.charCodeAt(i);
    }
    return out;
  } catch {
    return null;
  }
}

export function generateToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return base64UrlEncode(bytes);
}

export async function hashToken(token: string): Promise<string> {
  const data = new TextEncoder().encode(token);
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', data));
  return base64UrlEncode(digest);
}

export async function constantTimeEqualStr(a: string, b: string): Promise<boolean> {
  const enc = new TextEncoder();
  const ha = new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(a)));
  const hb = new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(b)));
  let diff = 0;
  for (let i = 0; i < ha.length; i++) {
    diff |= ha[i] ^ hb[i];
  }
  return diff === 0;
}

export async function hashPassword(password: string): Promise<string> {
  const salt = new Uint8Array(16);
  crypto.getRandomValues(salt);
  const iterations = 100_000;
  const derived = await derivePbkdf2(password, salt, iterations);
  return `pbkdf2$${iterations}$${base64UrlEncode(salt)}$${base64UrlEncode(derived)}`;
}

export async function verifyPassword(password: string, stored: string): Promise<boolean> {
  const parts = stored.split('$');
  if (parts.length !== 4 || parts[0] !== 'pbkdf2') return false;
  const iterations = Number(parts[1]);
  if (!Number.isFinite(iterations) || iterations < 10_000) return false;
  const salt = base64UrlDecode(parts[2]);
  const expected = base64UrlDecode(parts[3]);
  if (!salt || !expected) return false;
  const actual = await derivePbkdf2(password, salt, iterations);
  if (actual.length !== expected.length) return false;
  let diff = 0;
  for (let i = 0; i < actual.length; i++) {
    diff |= actual[i] ^ expected[i];
  }
  return diff === 0;
}

async function derivePbkdf2(
  password: string,
  salt: Uint8Array,
  iterations: number,
): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(password),
    'PBKDF2',
    false,
    ['deriveBits'],
  );
  const bits = await crypto.subtle.deriveBits(
    { name: 'PBKDF2', hash: 'SHA-256', salt, iterations },
    key,
    256,
  );
  return new Uint8Array(bits);
}

export function normalizeEmail(email: string): string | null {
  const trimmed = email.trim().toLowerCase();
  if (trimmed.length < 5 || trimmed.length > 254 || /\s/.test(trimmed)) return null;
  const at = trimmed.indexOf('@');
  if (at <= 0) return null;
  const domain = trimmed.slice(at + 1);
  if (domain.length < 3 || !domain.includes('.')) return null;
  return trimmed;
}

export function validateEd25519Pub(raw: string): string | null {
  const trimmed = raw.trim();
  const decoded = base64UrlDecode(trimmed);
  if (!decoded || decoded.length !== 32) return null;
  return trimmed;
}

export function generateRoomCode(): string {
  const raw = new Uint8Array(8);
  crypto.getRandomValues(raw);
  let out = '';
  for (let i = 0; i < 8; i++) {
    if (i === 4) out += '-';
    out += ROOM_ALPHABET[raw[i] % ROOM_ALPHABET.length];
  }
  return out;
}

export function normalizeRoomCode(raw: string): string | null {
  const clean = raw
    .trim()
    .toUpperCase()
    .replace(/[^A-Z0-9]/g, '');
  if (clean.length !== 8) return null;
  for (const ch of clean) {
    if (!ROOM_ALPHABET.includes(ch)) return null;
  }
  return `${clean.slice(0, 4)}-${clean.slice(4, 8)}`;
}

export function sanitizeScopes(requested?: unknown): string[] {
  const out: string[] = [];
  if (Array.isArray(requested)) {
    for (const item of requested) {
      if (typeof item === 'string') {
        const norm = item.trim().toLowerCase();
        if (ALLOWED_SCOPES.has(norm) && !out.includes(norm)) {
          out.push(norm);
        }
      }
    }
  }
  if (out.length === 0) out.push('type');
  return out;
}

export function generateOtp6(): string {
  const arr = new Uint32Array(1);
  crypto.getRandomValues(arr);
  return String(arr[0] % 1_000_000).padStart(6, '0');
}

export async function hashEmailOtp(email: string, code: string): Promise<string> {
  return hashToken(`GHOST-OTP:${email.trim().toLowerCase()}:${code.trim()}`);
}

export async function sendVerificationEmailResend(
  apiKey: string,
  from: string,
  toEmail: string,
  name: string,
  code: string,
): Promise<void> {
  const res = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${apiKey}`,
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      from,
      to: [toEmail],
      subject: `GHOST Link verification code: ${code}`,
      text: `Hi ${name},\n\nYour GHOST Link verification code is:\n\n${code}\n\nThis code expires in 15 minutes. If you did not request it, ignore this email.\n`,
    }),
  });
  if (!res.ok) {
    const errText = await res.text();
    throw new Error(`Email delivery failed (${res.status}): ${errText}`);
  }
}
