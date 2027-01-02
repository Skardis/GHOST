export interface Env {
  DB: D1Database;
  INBOX_HUB: DurableObjectNamespace;
  SESSION_RELAY: DurableObjectNamespace;
  ASSETS?: Fetcher;
  GHOST_ACCESS_KEY?: string;
  ALLOW_REGISTRATION?: string;
  RESEND_API_KEY?: string;
  EMAIL_FROM?: string;
  REQUIRED_APP_VERSION?: string;
  APP_VERSION_MATCH?: string;
  LATEST_INCLUDE_PRERELEASE?: string;
  ALLOW_PRERELEASE_CLIENTS?: string;
  VERSION_CHECK_REPO?: string;
  GITHUB_TOKEN?: string;
}

export interface UserDto {
  id: string;
  name: string;
  email: string;
  publicKey: string;
  createdAt: number;
}

export interface SessionRow {
  id: string;
  kind: string;
  host_user_id: string | null;
  client_user_id: string | null;
  host_name: string;
  host_public_key: string;
  client_name: string | null;
  client_public_key: string | null;
  host_token_hash: string;
  client_token_hash: string | null;
  scopes: string;
  status: string;
  auto_approved: number;
  expires_at: number;
  created_at: number;
}

export type DevicePlatform = 'linux' | 'windows' | 'macos' | 'android' | 'ios' | 'unknown';

export interface PresenceStatus {
  online: boolean;
  hosting: boolean;
  hostingDongleName: string | null;
}

export interface DevicePresence {
  deviceId: string;
  online: boolean;
  hosting: boolean;
  dongleName: string | null;
  directInputReady: boolean;
}

export interface InboxStatusResponse extends PresenceStatus {
  devices: Record<string, DevicePresence>;
}

export interface UserDeviceDto {
  id: string;
  name: string;
  platform: DevicePlatform;
  publicKey: string;
  allowDirectInput: boolean;
  online: boolean;
  hosting: boolean;
  dongleName: string | null;
  directInputReady: boolean;
  lastSeenAt: number;
  createdAt: number;
}

export const ALLOWED_SCOPES = new Set(['type', 'text', 'media', 'mouse']);
export const MAX_WS_TEXT_BYTES = 65536;
