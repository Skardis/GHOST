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

export interface PresenceStatus {
  online: boolean;
  hosting: boolean;
  hostingDongleName: string | null;
}

export const ALLOWED_SCOPES = new Set(['type']);
export const MAX_WS_TEXT_BYTES = 65536;
