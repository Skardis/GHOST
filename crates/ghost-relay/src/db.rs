use rusqlite::{params, Connection, OptionalExtension};
use std::sync::{Arc, Mutex};
use uuid::Uuid;

use crate::auth::{constant_time_equal_str, generate_room_code, generate_token, hash_token, now_unix};
use crate::models::{FriendRequestItemDto, PendingSessionRequestDto, UserDto};

pub const AUTH_TOKEN_TTL_SECS: i64 = 30 * 24 * 3600;
pub const FRIEND_SESSION_TTL_SECS: i64 = 3600;

#[derive(Clone)]
pub struct Database {
    conn: Arc<Mutex<Connection>>,
}

#[derive(Debug, Clone)]
pub struct FriendRow {
    pub friendship_id: String,
    pub peer: UserDto,
    pub i_allow_them: bool,
    pub my_scopes_for_them: Vec<String>,
    pub they_allow_me: bool,
    pub their_scopes_for_me: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct SessionRecord {
    pub id: String,
    pub kind: String,
    pub host_user_id: Option<String>,
    pub client_user_id: Option<String>,
    pub host_name: String,
    pub host_public_key: String,
    pub client_name: Option<String>,
    pub client_public_key: Option<String>,
    pub host_token_hash: String,
    pub client_token_hash: Option<String>,
    pub scopes: Vec<String>,
    pub status: String,
    pub auto_approved: bool,
    pub expires_at: i64,
}

#[derive(Debug, Clone)]
pub struct AuthUserWithHash {
    pub user: UserDto,
    pub password_hash: String,
    pub email_verified: bool,
}

impl Database {
    pub fn open(path: &str) -> Result<Self, rusqlite::Error> {
        let conn = if path == ":memory:" {
            Connection::open_in_memory()?
        } else {
            Connection::open(path)?
        };
        conn.execute_batch(
            "
            PRAGMA journal_mode = WAL;
            PRAGMA foreign_keys = ON;

            CREATE TABLE IF NOT EXISTS users (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                email TEXT NOT NULL UNIQUE,
                password_hash TEXT NOT NULL,
                public_key TEXT NOT NULL,
                email_verified INTEGER NOT NULL DEFAULT 1,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS email_verifications (
                email TEXT PRIMARY KEY,
                code_hash TEXT NOT NULL,
                attempts INTEGER NOT NULL DEFAULT 0,
                expires_at INTEGER NOT NULL,
                last_sent_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS auth_tokens (
                token_hash TEXT PRIMARY KEY,
                user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                expires_at INTEGER NOT NULL,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS friendships (
                id TEXT PRIMARY KEY,
                requester_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                addressee_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                status TEXT NOT NULL,
                requester_allows_addressee INTEGER NOT NULL DEFAULT 0,
                addressee_allows_requester INTEGER NOT NULL DEFAULT 0,
                requester_scopes TEXT NOT NULL DEFAULT '[\"type\"]',
                addressee_scopes TEXT NOT NULL DEFAULT '[\"type\"]',
                created_at INTEGER NOT NULL,
                UNIQUE(requester_id, addressee_id)
            );

            CREATE TABLE IF NOT EXISTS sessions (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                host_user_id TEXT REFERENCES users(id) ON DELETE CASCADE,
                client_user_id TEXT REFERENCES users(id) ON DELETE CASCADE,
                host_name TEXT NOT NULL,
                host_public_key TEXT NOT NULL,
                client_name TEXT,
                client_public_key TEXT,
                host_token_hash TEXT NOT NULL,
                client_token_hash TEXT,
                scopes TEXT NOT NULL,
                status TEXT NOT NULL,
                auto_approved INTEGER NOT NULL DEFAULT 0,
                expires_at INTEGER NOT NULL,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS guest_rooms (
                room_code TEXT PRIMARY KEY,
                session_id TEXT NOT NULL UNIQUE REFERENCES sessions(id) ON DELETE CASCADE,
                claimed INTEGER NOT NULL DEFAULT 0,
                expires_at INTEGER NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_friendships_req ON friendships(requester_id);
            CREATE INDEX IF NOT EXISTS idx_friendships_addr ON friendships(addressee_id);
            CREATE INDEX IF NOT EXISTS idx_sessions_exp ON sessions(expires_at);
            ",
        )?;
        let _ = conn.execute(
            "ALTER TABLE users ADD COLUMN email_verified INTEGER NOT NULL DEFAULT 1",
            [],
        );
        Ok(Self {
            conn: Arc::new(Mutex::new(conn)),
        })
    }

    pub fn create_user(
        &self,
        name: &str,
        email: &str,
        password_hash: &str,
        public_key: &str,
    ) -> Result<(UserDto, String), String> {
        let now = now_unix();
        let raw_token = generate_token();
        let token_hash = hash_token(&raw_token);

        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let exists: Option<(String, i64)> = conn
            .query_row(
                "SELECT id, email_verified FROM users WHERE email = ?1",
                params![email],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        if let Some((_, verified)) = exists.as_ref() {
            if *verified != 0 {
                return Err("EMAIL_EXISTS".to_string());
            }
        }

        let user_id = exists
            .as_ref()
            .map(|(id, _)| id.clone())
            .unwrap_or_else(|| Uuid::new_v4().to_string());

        if exists.is_some() {
            conn.execute(
                "UPDATE users SET name = ?1, password_hash = ?2, public_key = ?3, email_verified = 1 WHERE id = ?4",
                params![name, password_hash, public_key, user_id],
            )
            .map_err(|e| e.to_string())?;
        } else {
            conn.execute(
                "INSERT INTO users (id, name, email, password_hash, public_key, email_verified, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, 1, ?6)",
                params![user_id, name, email, password_hash, public_key, now],
            )
            .map_err(|e| e.to_string())?;
        }

        conn.execute(
            "INSERT INTO auth_tokens (token_hash, user_id, expires_at, created_at)
             VALUES (?1, ?2, ?3, ?4)",
            params![token_hash, user_id, now + AUTH_TOKEN_TTL_SECS, now],
        )
        .map_err(|e| e.to_string())?;

        Ok((
            UserDto {
                id: user_id,
                name: name.to_string(),
                email: email.to_string(),
                public_key: public_key.to_string(),
                created_at: now,
            },
            raw_token,
        ))
    }

    pub fn upsert_unverified_user_and_otp(
        &self,
        name: &str,
        email: &str,
        password_hash: &str,
        public_key: &str,
        code_hash: &str,
        ttl_secs: i64,
    ) -> Result<(), String> {
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let exists: Option<(String, i64)> = conn
            .query_row(
                "SELECT id, email_verified FROM users WHERE email = ?1",
                params![email],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        if let Some((_, verified)) = exists.as_ref() {
            if *verified != 0 {
                return Err("EMAIL_EXISTS".to_string());
            }
        }

        let user_id = exists
            .as_ref()
            .map(|(id, _)| id.clone())
            .unwrap_or_else(|| Uuid::new_v4().to_string());

        if exists.is_some() {
            conn.execute(
                "UPDATE users SET name = ?1, password_hash = ?2, public_key = ?3 WHERE id = ?4",
                params![name, password_hash, public_key, user_id],
            )
            .map_err(|e| e.to_string())?;
        } else {
            conn.execute(
                "INSERT INTO users (id, name, email, password_hash, public_key, email_verified, created_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, 0, ?6)",
                params![user_id, name, email, password_hash, public_key, now],
            )
            .map_err(|e| e.to_string())?;
        }

        conn.execute(
            "INSERT INTO email_verifications (email, code_hash, attempts, expires_at, last_sent_at)
             VALUES (?1, ?2, 0, ?3, ?4)
             ON CONFLICT(email) DO UPDATE SET
               code_hash = excluded.code_hash,
               attempts = 0,
               expires_at = excluded.expires_at,
               last_sent_at = excluded.last_sent_at",
            params![email, code_hash, now + ttl_secs, now],
        )
        .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn verify_email_otp(
        &self,
        email: &str,
        expected_code_hash: &str,
    ) -> Result<(UserDto, String), String> {
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let otp_row: Option<(String, i64, i64)> = conn
            .query_row(
                "SELECT code_hash, attempts, expires_at FROM email_verifications WHERE email = ?1",
                params![email],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some((stored_hash, attempts, expires_at)) = otp_row else {
            return Err("OTP_NOT_FOUND".to_string());
        };
        if expires_at <= now {
            let _ = conn.execute(
                "DELETE FROM email_verifications WHERE email = ?1",
                params![email],
            );
            return Err("OTP_EXPIRED".to_string());
        }
        if !constant_time_equal_str(expected_code_hash, &stored_hash) {
            let next_attempts = attempts + 1;
            if next_attempts >= 5 {
                let _ = conn.execute(
                    "DELETE FROM email_verifications WHERE email = ?1",
                    params![email],
                );
                return Err("OTP_TOO_MANY_ATTEMPTS".to_string());
            }
            conn.execute(
                "UPDATE email_verifications SET attempts = ?1 WHERE email = ?2",
                params![next_attempts, email],
            )
            .map_err(|e| e.to_string())?;
            return Err("INVALID_OTP".to_string());
        }

        let user: Option<UserDto> = conn
            .query_row(
                "SELECT id, name, email, public_key, created_at FROM users WHERE email = ?1",
                params![email],
                |row| {
                    Ok(UserDto {
                        id: row.get(0)?,
                        name: row.get(1)?,
                        email: row.get(2)?,
                        public_key: row.get(3)?,
                        created_at: row.get(4)?,
                    })
                },
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some(user) = user else {
            return Err("USER_NOT_FOUND".to_string());
        };

        conn.execute(
            "UPDATE users SET email_verified = 1 WHERE id = ?1",
            params![user.id],
        )
        .map_err(|e| e.to_string())?;
        conn.execute(
            "DELETE FROM email_verifications WHERE email = ?1",
            params![email],
        )
        .map_err(|e| e.to_string())?;

        let raw_token = generate_token();
        let token_hash = hash_token(&raw_token);
        conn.execute(
            "INSERT INTO auth_tokens (token_hash, user_id, expires_at, created_at)
             VALUES (?1, ?2, ?3, ?4)",
            params![token_hash, user.id, now + AUTH_TOKEN_TTL_SECS, now],
        )
        .map_err(|e| e.to_string())?;

        Ok((user, raw_token))
    }

    pub fn prepare_otp_resend(
        &self,
        email: &str,
        code_hash: &str,
        ttl_secs: i64,
    ) -> Result<String, String> {
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let row: Option<(String, i64)> = conn
            .query_row(
                "SELECT name, email_verified FROM users WHERE email = ?1",
                params![email],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some((name, verified)) = row else {
            return Err("USER_NOT_FOUND".to_string());
        };
        if verified != 0 {
            return Err("ALREADY_VERIFIED".to_string());
        }
        let last_sent: Option<i64> = conn
            .query_row(
                "SELECT last_sent_at FROM email_verifications WHERE email = ?1",
                params![email],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        if let Some(prev) = last_sent {
            if now - prev < 45 {
                return Err("COOLDOWN".to_string());
            }
        }
        conn.execute(
            "INSERT INTO email_verifications (email, code_hash, attempts, expires_at, last_sent_at)
             VALUES (?1, ?2, 0, ?3, ?4)
             ON CONFLICT(email) DO UPDATE SET
               code_hash = excluded.code_hash,
               attempts = 0,
               expires_at = excluded.expires_at,
               last_sent_at = excluded.last_sent_at",
            params![email, code_hash, now + ttl_secs, now],
        )
        .map_err(|e| e.to_string())?;
        Ok(name)
    }

    pub fn find_user_by_email(&self, email: &str) -> Result<Option<AuthUserWithHash>, String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        conn.query_row(
            "SELECT id, name, email, public_key, created_at, password_hash, email_verified
             FROM users WHERE email = ?1",
            params![email],
            |row| {
                Ok(AuthUserWithHash {
                    user: UserDto {
                        id: row.get(0)?,
                        name: row.get(1)?,
                        email: row.get(2)?,
                        public_key: row.get(3)?,
                        created_at: row.get(4)?,
                    },
                    password_hash: row.get(5)?,
                    email_verified: row.get::<_, i64>(6)? != 0,
                })
            },
        )
        .optional()
        .map_err(|e| e.to_string())
    }

    pub fn issue_auth_token(
        &self,
        user_id: &str,
        updated_public_key: Option<&str>,
    ) -> Result<(UserDto, String), String> {
        let now = now_unix();
        let raw_token = generate_token();
        let token_hash = hash_token(&raw_token);
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        if let Some(pk) = updated_public_key {
            conn.execute(
                "UPDATE users SET public_key = ?1 WHERE id = ?2",
                params![pk, user_id],
            )
            .map_err(|e| e.to_string())?;
        }
        conn.execute(
            "INSERT INTO auth_tokens (token_hash, user_id, expires_at, created_at)
             VALUES (?1, ?2, ?3, ?4)",
            params![token_hash, user_id, now + AUTH_TOKEN_TTL_SECS, now],
        )
        .map_err(|e| e.to_string())?;
        let user = conn
            .query_row(
                "SELECT id, name, email, public_key, created_at FROM users WHERE id = ?1",
                params![user_id],
                |row| {
                    Ok(UserDto {
                        id: row.get(0)?,
                        name: row.get(1)?,
                        email: row.get(2)?,
                        public_key: row.get(3)?,
                        created_at: row.get(4)?,
                    })
                },
            )
            .map_err(|e| e.to_string())?;
        Ok((user, raw_token))
    }

    pub fn authenticate_token(&self, raw_token: &str) -> Result<Option<UserDto>, String> {
        let token_hash = hash_token(raw_token);
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        conn.query_row(
            "SELECT u.id, u.name, u.email, u.public_key, u.created_at
             FROM auth_tokens t
             JOIN users u ON u.id = t.user_id
             WHERE t.token_hash = ?1 AND t.expires_at > ?2",
            params![token_hash, now],
            |row| {
                Ok(UserDto {
                    id: row.get(0)?,
                    name: row.get(1)?,
                    email: row.get(2)?,
                    public_key: row.get(3)?,
                    created_at: row.get(4)?,
                })
            },
        )
        .optional()
        .map_err(|e| e.to_string())
    }

    pub fn revoke_auth_token(&self, raw_token: &str) -> Result<(), String> {
        let token_hash = hash_token(raw_token);
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        conn.execute(
            "DELETE FROM auth_tokens WHERE token_hash = ?1",
            params![token_hash],
        )
        .map_err(|e| e.to_string())?;
        Ok(())
    }

    pub fn send_friend_request(
        &self,
        requester_id: &str,
        target_email: &str,
    ) -> Result<(String, String, String), String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let target: Option<String> = conn
            .query_row(
                "SELECT id FROM users WHERE email = ?1",
                params![target_email],
                |row| row.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some(target_id) = target else {
            return Err("USER_NOT_FOUND".to_string());
        };
        if target_id == requester_id {
            return Err("SELF_FRIEND".to_string());
        }

        let existing: Option<(String, String)> = conn
            .query_row(
                "SELECT id, status FROM friendships
                 WHERE (requester_id = ?1 AND addressee_id = ?2)
                    OR (requester_id = ?2 AND addressee_id = ?1)",
                params![requester_id, target_id],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;

        if let Some((fid, status)) = existing {
            if status == "accepted" {
                return Err("ALREADY_FRIENDS".to_string());
            }
            // If the target already requested us, auto-accept both ways!
            let is_reverse: Option<String> = conn
                .query_row(
                    "SELECT id FROM friendships
                     WHERE id = ?1 AND requester_id = ?2 AND addressee_id = ?3",
                    params![fid, target_id, requester_id],
                    |row| row.get(0),
                )
                .optional()
                .map_err(|e| e.to_string())?;
            if is_reverse.is_some() {
                conn.execute(
                    "UPDATE friendships SET status = 'accepted' WHERE id = ?1",
                    params![fid],
                )
                .map_err(|e| e.to_string())?;
                return Ok((fid, "accepted".to_string(), target_id));
            }
            return Err("REQUEST_EXISTS".to_string());
        }

        let fid = Uuid::new_v4().to_string();
        let now = now_unix();
        conn.execute(
            "INSERT INTO friendships (id, requester_id, addressee_id, status, created_at)
             VALUES (?1, ?2, ?3, 'pending', ?4)",
            params![fid, requester_id, target_id, now],
        )
        .map_err(|e| e.to_string())?;

        Ok((fid, "pending".to_string(), target_id))
    }

    pub fn accept_friend_request(
        &self,
        friendship_id: &str,
        acting_user_id: &str,
    ) -> Result<String, String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let row: Option<(String, String, String)> = conn
            .query_row(
                "SELECT requester_id, addressee_id, status FROM friendships WHERE id = ?1",
                params![friendship_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some((req_id, addr_id, status)) = row else {
            return Err("NOT_FOUND".to_string());
        };
        if addr_id != acting_user_id {
            return Err("FORBIDDEN".to_string());
        }
        if status == "pending" {
            conn.execute(
                "UPDATE friendships SET status = 'accepted' WHERE id = ?1",
                params![friendship_id],
            )
            .map_err(|e| e.to_string())?;
        }
        Ok(req_id)
    }

    pub fn delete_friendship(
        &self,
        friendship_id: &str,
        acting_user_id: &str,
    ) -> Result<Option<String>, String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let row: Option<(String, String)> = conn
            .query_row(
                "SELECT requester_id, addressee_id FROM friendships WHERE id = ?1",
                params![friendship_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some((req_id, addr_id)) = row else {
            return Err("NOT_FOUND".to_string());
        };
        if req_id != acting_user_id && addr_id != acting_user_id {
            return Err("FORBIDDEN".to_string());
        }
        let other_id = if req_id == acting_user_id {
            addr_id
        } else {
            req_id
        };
        conn.execute("DELETE FROM friendships WHERE id = ?1", params![friendship_id])
            .map_err(|e| e.to_string())?;
        Ok(Some(other_id))
    }

    pub fn update_friend_permissions(
        &self,
        friendship_id: &str,
        acting_user_id: &str,
        always_allow: bool,
        scopes: &[String],
    ) -> Result<String, String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let row: Option<(String, String, String)> = conn
            .query_row(
                "SELECT requester_id, addressee_id, status FROM friendships WHERE id = ?1",
                params![friendship_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some((req_id, addr_id, status)) = row else {
            return Err("NOT_FOUND".to_string());
        };
        if status != "accepted" {
            return Err("NOT_ACCEPTED".to_string());
        }
        let scopes_json = serde_json::to_string(scopes).unwrap_or_else(|_| "[\"type\"]".into());
        let allow_int: i64 = if always_allow { 1 } else { 0 };
        if req_id == acting_user_id {
            conn.execute(
                "UPDATE friendships
                 SET requester_allows_addressee = ?1, requester_scopes = ?2
                 WHERE id = ?3",
                params![allow_int, scopes_json, friendship_id],
            )
            .map_err(|e| e.to_string())?;
            Ok(addr_id)
        } else if addr_id == acting_user_id {
            conn.execute(
                "UPDATE friendships
                 SET addressee_allows_requester = ?1, addressee_scopes = ?2
                 WHERE id = ?3",
                params![allow_int, scopes_json, friendship_id],
            )
            .map_err(|e| e.to_string())?;
            Ok(req_id)
        } else {
            Err("FORBIDDEN".to_string())
        }
    }

    pub fn list_friends(
        &self,
        user_id: &str,
    ) -> Result<(Vec<FriendRow>, Vec<FriendRequestItemDto>, Vec<FriendRequestItemDto>), String>
    {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let mut stmt = conn
            .prepare(
                "SELECT f.id, f.requester_id, f.addressee_id, f.status,
                        f.requester_allows_addressee, f.addressee_allows_requester,
                        f.requester_scopes, f.addressee_scopes, f.created_at,
                        ru.id, ru.name, ru.email, ru.public_key, ru.created_at,
                        au.id, au.name, au.email, au.public_key, au.created_at
                 FROM friendships f
                 JOIN users ru ON ru.id = f.requester_id
                 JOIN users au ON au.id = f.addressee_id
                 WHERE f.requester_id = ?1 OR f.addressee_id = ?1
                 ORDER BY f.created_at DESC",
            )
            .map_err(|e| e.to_string())?;

        let rows = stmt
            .query_map(params![user_id], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, i64>(4)? != 0,
                    r.get::<_, i64>(5)? != 0,
                    r.get::<_, String>(6)?,
                    r.get::<_, String>(7)?,
                    r.get::<_, i64>(8)?,
                    UserDto {
                        id: r.get(9)?,
                        name: r.get(10)?,
                        email: r.get(11)?,
                        public_key: r.get(12)?,
                        created_at: r.get(13)?,
                    },
                    UserDto {
                        id: r.get(14)?,
                        name: r.get(15)?,
                        email: r.get(16)?,
                        public_key: r.get(17)?,
                        created_at: r.get(18)?,
                    },
                ))
            })
            .map_err(|e| e.to_string())?;

        let mut friends = Vec::new();
        let mut incoming = Vec::new();
        let mut outgoing = Vec::new();

        for item in rows {
            let (
                fid,
                req_id,
                _addr_id,
                status,
                req_allows,
                addr_allows,
                req_scopes_json,
                addr_scopes_json,
                created_at,
                req_user,
                addr_user,
            ) = item.map_err(|e| e.to_string())?;

            let req_scopes: Vec<String> =
                serde_json::from_str(&req_scopes_json).unwrap_or_else(|_| vec!["type".into()]);
            let addr_scopes: Vec<String> =
                serde_json::from_str(&addr_scopes_json).unwrap_or_else(|_| vec!["type".into()]);
            let is_requester = req_id == user_id;
            let peer = if is_requester { addr_user } else { req_user };

            if status == "accepted" {
                friends.push(FriendRow {
                    friendship_id: fid,
                    peer,
                    i_allow_them: if is_requester { req_allows } else { addr_allows },
                    my_scopes_for_them: if is_requester { req_scopes.clone() } else { addr_scopes.clone() },
                    they_allow_me: if is_requester { addr_allows } else { req_allows },
                    their_scopes_for_me: if is_requester { addr_scopes } else { req_scopes },
                });
            } else if is_requester {
                outgoing.push(FriendRequestItemDto {
                    friendship_id: fid,
                    user_id: peer.id,
                    name: peer.name,
                    email: peer.email,
                    public_key: peer.public_key,
                    created_at,
                });
            } else {
                incoming.push(FriendRequestItemDto {
                    friendship_id: fid,
                    user_id: peer.id,
                    name: peer.name,
                    email: peer.email,
                    public_key: peer.public_key,
                    created_at,
                });
            }
        }
        Ok((friends, incoming, outgoing))
    }

    pub fn list_pending_friend_invites(
        &self,
        client_user_id: &str,
    ) -> Result<Vec<(String, String, String, String, String, Vec<String>, i64)>, String> {
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let mut stmt = conn
            .prepare(
                "SELECT s.id, s.host_user_id, s.host_name, u.email, s.host_public_key,
                        s.scopes, s.expires_at
                 FROM sessions s
                 JOIN users u ON u.id = s.host_user_id
                 WHERE s.kind = 'friend'
                   AND s.client_user_id = ?1
                   AND s.status = 'approved'
                   AND s.auto_approved = 0
                   AND s.expires_at > ?2
                 ORDER BY s.created_at DESC",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params![client_user_id, now], |r| {
                let scopes_str: String = r.get(5)?;
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, String>(4)?,
                    serde_json::from_str::<Vec<String>>(&scopes_str)
                        .unwrap_or_else(|_| vec!["type".into()]),
                    r.get::<_, i64>(6)?,
                ))
            })
            .map_err(|e| e.to_string())?;
        let mut out = Vec::new();
        for item in rows {
            out.push(item.map_err(|e| e.to_string())?);
        }
        Ok(out)
    }

    pub fn list_pending_session_requests(
        &self,
        host_user_id: &str,
    ) -> Result<Vec<PendingSessionRequestDto>, String> {
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let mut stmt = conn
            .prepare(
                "SELECT s.id, s.client_name, u.email, s.client_public_key, s.scopes, s.expires_at
                 FROM sessions s
                 LEFT JOIN users u ON u.id = s.client_user_id
                 WHERE s.kind = 'friend'
                   AND s.host_user_id = ?1
                   AND s.status = 'pending'
                   AND s.expires_at > ?2
                 ORDER BY s.created_at DESC",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params![host_user_id, now], |r| {
                let scopes_str: String = r.get(4)?;
                Ok(PendingSessionRequestDto {
                    session_id: r.get(0)?,
                    client_name: r
                        .get::<_, Option<String>>(1)?
                        .unwrap_or_else(|| "Friend".into()),
                    client_email: r.get(2)?,
                    client_public_key: r.get::<_, Option<String>>(3)?.unwrap_or_default(),
                    scopes: serde_json::from_str::<Vec<String>>(&scopes_str)
                        .unwrap_or_else(|_| vec!["type".into()]),
                    expires_at: r.get(5)?,
                })
            })
            .map_err(|e| e.to_string())?;
        let mut out = Vec::new();
        for item in rows {
            out.push(item.map_err(|e| e.to_string())?);
        }
        Ok(out)
    }

    pub fn create_friend_session(
        &self,
        client_user: &UserDto,
        host_user_id: &str,
        requested_scopes: &[String],
    ) -> Result<(SessionRecord, String), String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let host_user: Option<UserDto> = conn
            .query_row(
                "SELECT id, name, email, public_key, created_at FROM users WHERE id = ?1",
                params![host_user_id],
                |r| {
                    Ok(UserDto {
                        id: r.get(0)?,
                        name: r.get(1)?,
                        email: r.get(2)?,
                        public_key: r.get(3)?,
                        created_at: r.get(4)?,
                    })
                },
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some(host) = host_user else {
            return Err("HOST_NOT_FOUND".to_string());
        };

        let f_row: Option<(String, String, i64, i64, String, String)> = conn
            .query_row(
                "SELECT requester_id, status,
                        requester_allows_addressee, addressee_allows_requester,
                        requester_scopes, addressee_scopes
                 FROM friendships
                 WHERE (requester_id = ?1 AND addressee_id = ?2)
                    OR (requester_id = ?2 AND addressee_id = ?1)",
                params![client_user.id, host_user_id],
                |r| {
                    Ok((
                        r.get(0)?,
                        r.get(1)?,
                        r.get(2)?,
                        r.get(3)?,
                        r.get(4)?,
                        r.get(5)?,
                    ))
                },
            )
            .optional()
            .map_err(|e| e.to_string())?;

        let Some((req_id, f_status, req_allows, addr_allows, req_scopes_s, addr_scopes_s)) = f_row
        else {
            return Err("NOT_FRIENDS".to_string());
        };
        if f_status != "accepted" {
            return Err("NOT_FRIENDS".to_string());
        }

        let host_allows = if req_id == host_user_id {
            req_allows != 0
        } else {
            addr_allows != 0
        };
        let host_scopes_json = if req_id == host_user_id {
            req_scopes_s
        } else {
            addr_scopes_s
        };
        let host_scopes: Vec<String> =
            serde_json::from_str(&host_scopes_json).unwrap_or_else(|_| vec!["type".into()]);
        let scopes_allowed = requested_scopes.iter().all(|s| host_scopes.contains(s));
        let auto_approved = host_allows && scopes_allowed;
        let status = if auto_approved { "approved" } else { "pending" };

        let session_id = Uuid::new_v4().to_string();
        let host_token = generate_token();
        let client_token = generate_token();
        let host_token_hash = hash_token(&host_token);
        let client_token_hash = hash_token(&client_token);
        let now = now_unix();
        let expires_at = now + FRIEND_SESSION_TTL_SECS;
        let scopes_json = serde_json::to_string(requested_scopes).unwrap_or_else(|_| "[\"type\"]".into());

        conn.execute(
            "INSERT INTO sessions (
                id, kind, host_user_id, client_user_id, host_name, host_public_key,
                client_name, client_public_key, host_token_hash, client_token_hash,
                scopes, status, auto_approved, expires_at, created_at
             ) VALUES (?1, 'friend', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)",
            params![
                session_id,
                host.id,
                client_user.id,
                host.name,
                host.public_key,
                client_user.name,
                client_user.public_key,
                host_token_hash,
                client_token_hash,
                scopes_json,
                status,
                if auto_approved { 1 } else { 0 },
                expires_at,
                now
            ],
        )
        .map_err(|e| e.to_string())?;

        Ok((
            SessionRecord {
                id: session_id,
                kind: "friend".into(),
                host_user_id: Some(host.id),
                client_user_id: Some(client_user.id.clone()),
                host_name: host.name,
                host_public_key: host.public_key,
                client_name: Some(client_user.name.clone()),
                client_public_key: Some(client_user.public_key.clone()),
                host_token_hash,
                client_token_hash: Some(client_token_hash),
                scopes: requested_scopes.to_vec(),
                status: status.into(),
                auto_approved,
                expires_at,
            },
            client_token,
        ))
    }

    pub fn list_accepted_friend_ids(&self, user_id: &str) -> Result<Vec<String>, String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let mut stmt = conn
            .prepare(
                "SELECT requester_id, addressee_id
                 FROM friendships
                 WHERE status = 'accepted' AND (requester_id = ?1 OR addressee_id = ?1)",
            )
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map(params![user_id], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
            })
            .map_err(|e| e.to_string())?;
        let mut ids = Vec::new();
        for item in rows {
            let (req_id, addr_id) = item.map_err(|e| e.to_string())?;
            ids.push(if req_id == user_id { addr_id } else { req_id });
        }
        Ok(ids)
    }

    pub fn create_friend_invite_session(
        &self,
        host_user: &UserDto,
        client_user_id: &str,
        scopes: &[String],
        ttl_seconds: i64,
    ) -> Result<(SessionRecord, String), String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let client_user: Option<UserDto> = conn
            .query_row(
                "SELECT id, name, email, public_key, created_at FROM users WHERE id = ?1",
                params![client_user_id],
                |r| {
                    Ok(UserDto {
                        id: r.get(0)?,
                        name: r.get(1)?,
                        email: r.get(2)?,
                        public_key: r.get(3)?,
                        created_at: r.get(4)?,
                    })
                },
            )
            .optional()
            .map_err(|e| e.to_string())?;
        let Some(peer) = client_user else {
            return Err("CLIENT_NOT_FOUND".to_string());
        };

        let status_row: Option<String> = conn
            .query_row(
                "SELECT status FROM friendships
                 WHERE (requester_id = ?1 AND addressee_id = ?2)
                    OR (requester_id = ?2 AND addressee_id = ?1)",
                params![host_user.id, client_user_id],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;
        if status_row.as_deref() != Some("accepted") {
            return Err("NOT_FRIENDS".to_string());
        }

        let session_id = Uuid::new_v4().to_string();
        let host_token = generate_token();
        let client_token = generate_token();
        let host_token_hash = hash_token(&host_token);
        let client_token_hash = hash_token(&client_token);
        let now = now_unix();
        let expires_at = now + ttl_seconds.clamp(60, 3600);
        let scopes_json = serde_json::to_string(scopes).unwrap_or_else(|_| "[\"type\"]".into());

        conn.execute(
            "INSERT INTO sessions (
                id, kind, host_user_id, client_user_id, host_name, host_public_key,
                client_name, client_public_key, host_token_hash, client_token_hash,
                scopes, status, auto_approved, expires_at, created_at
             ) VALUES (?1, 'friend', ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 'approved', 0, ?11, ?12)",
            params![
                session_id,
                host_user.id,
                peer.id,
                host_user.name,
                host_user.public_key,
                peer.name,
                peer.public_key,
                host_token_hash,
                client_token_hash,
                scopes_json,
                expires_at,
                now
            ],
        )
        .map_err(|e| e.to_string())?;

        Ok((
            SessionRecord {
                id: session_id,
                kind: "friend".into(),
                host_user_id: Some(host_user.id.clone()),
                client_user_id: Some(peer.id),
                host_name: host_user.name.clone(),
                host_public_key: host_user.public_key.clone(),
                client_name: Some(peer.name),
                client_public_key: Some(peer.public_key),
                host_token_hash,
                client_token_hash: Some(client_token_hash),
                scopes: scopes.to_vec(),
                status: "approved".into(),
                auto_approved: false,
                expires_at,
            },
            host_token,
        ))
    }

    pub fn respond_friend_session(
        &self,
        session_id: &str,
        host_user_id: &str,
        approve: bool,
    ) -> Result<SessionRecord, String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let sess = Self::get_session_conn(&conn, session_id)?
            .ok_or_else(|| "NOT_FOUND".to_string())?;
        if sess.host_user_id.as_deref() != Some(host_user_id) {
            return Err("FORBIDDEN".to_string());
        }
        if sess.expires_at <= now_unix() || sess.status == "revoked" {
            return Err("EXPIRED".to_string());
        }
        let next_status = if approve { "approved" } else { "denied" };
        conn.execute(
            "UPDATE sessions SET status = ?1 WHERE id = ?2",
            params![next_status, session_id],
        )
        .map_err(|e| e.to_string())?;
        let mut updated = sess;
        updated.status = next_status.into();
        Ok(updated)
    }

    pub fn create_guest_room(
        &self,
        host_name: &str,
        host_public_key: &str,
        scopes: &[String],
        ttl_seconds: i64,
    ) -> Result<(String, SessionRecord, String), String> {
        let now = now_unix();
        let ttl = ttl_seconds.clamp(60, 3600);
        let expires_at = now + ttl;
        let session_id = Uuid::new_v4().to_string();
        let host_token = generate_token();
        let host_token_hash = hash_token(&host_token);
        let scopes_json = serde_json::to_string(scopes).unwrap_or_else(|_| "[\"type\"]".into());

        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        conn.execute(
            "INSERT INTO sessions (
                id, kind, host_user_id, client_user_id, host_name, host_public_key,
                client_name, client_public_key, host_token_hash, client_token_hash,
                scopes, status, auto_approved, expires_at, created_at
             ) VALUES (?1, 'guest', NULL, NULL, ?2, ?3, NULL, NULL, ?4, NULL, ?5, 'approved', 0, ?6, ?7)",
            params![
                session_id,
                host_name,
                host_public_key,
                host_token_hash,
                scopes_json,
                expires_at,
                now
            ],
        )
        .map_err(|e| e.to_string())?;

        let mut room_code = generate_room_code();
        for _ in 0..8 {
            let exists: Option<String> = conn
                .query_row(
                    "SELECT room_code FROM guest_rooms WHERE room_code = ?1",
                    params![room_code],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| e.to_string())?;
            if exists.is_none() {
                break;
            }
            room_code = generate_room_code();
        }

        conn.execute(
            "INSERT INTO guest_rooms (room_code, session_id, claimed, expires_at)
             VALUES (?1, ?2, 0, ?3)",
            params![room_code, session_id, expires_at],
        )
        .map_err(|e| e.to_string())?;

        Ok((
            room_code,
            SessionRecord {
                id: session_id,
                kind: "guest".into(),
                host_user_id: None,
                client_user_id: None,
                host_name: host_name.to_string(),
                host_public_key: host_public_key.to_string(),
                client_name: None,
                client_public_key: None,
                host_token_hash,
                client_token_hash: None,
                scopes: scopes.to_vec(),
                status: "approved".into(),
                auto_approved: false,
                expires_at,
            },
            host_token,
        ))
    }

    pub fn join_guest_room(
        &self,
        room_code: &str,
        guest_name: &str,
        guest_public_key: &str,
    ) -> Result<(SessionRecord, String), String> {
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let row: Option<(String, i64, i64)> = conn
            .query_row(
                "SELECT session_id, claimed, expires_at FROM guest_rooms WHERE room_code = ?1",
                params![room_code],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()
            .map_err(|e| e.to_string())?;

        let Some((session_id, claimed, exp)) = row else {
            return Err("NOT_FOUND".to_string());
        };
        if claimed != 0 {
            return Err("ALREADY_CLAIMED".to_string());
        }
        if exp <= now {
            return Err("EXPIRED".to_string());
        }
        let sess = Self::get_session_conn(&conn, &session_id)?
            .ok_or_else(|| "NOT_FOUND".to_string())?;
        if sess.status == "revoked" {
            return Err("EXPIRED".to_string());
        }

        let changed = conn
            .execute(
                "UPDATE guest_rooms SET claimed = 1 WHERE room_code = ?1 AND claimed = 0",
                params![room_code],
            )
            .map_err(|e| e.to_string())?;
        if changed == 0 {
            return Err("ALREADY_CLAIMED".to_string());
        }

        let guest_token = generate_token();
        let guest_token_hash = hash_token(&guest_token);
        conn.execute(
            "UPDATE sessions
             SET client_name = ?1, client_public_key = ?2, client_token_hash = ?3
             WHERE id = ?4",
            params![guest_name, guest_public_key, guest_token_hash, session_id],
        )
        .map_err(|e| e.to_string())?;

        let updated = Self::get_session_conn(&conn, &session_id)?
            .ok_or_else(|| "NOT_FOUND".to_string())?;
        Ok((updated, guest_token))
    }

    pub fn get_session(&self, session_id: &str) -> Result<Option<SessionRecord>, String> {
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        Self::get_session_conn(&conn, session_id)
    }

    pub fn authorize_session_peer(
        &self,
        session_id: &str,
        role: &str,
        raw_token: &str,
    ) -> Result<SessionRecord, String> {
        let token_hash = hash_token(raw_token);
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let sess = Self::get_session_conn(&conn, session_id)?
            .ok_or_else(|| "NOT_FOUND".to_string())?;
        if sess.expires_at <= now || sess.status == "revoked" || sess.status == "denied" {
            return Err("EXPIRED".to_string());
        }

        let authed_user_id: Option<String> = conn
            .query_row(
                "SELECT user_id FROM auth_tokens WHERE token_hash = ?1 AND expires_at > ?2",
                params![token_hash, now],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;

        let authorized = match role {
            "host" => {
                sess.host_token_hash == token_hash
                    || (sess.host_user_id.is_some() && sess.host_user_id == authed_user_id)
            }
            "client" => {
                sess.client_token_hash.as_deref() == Some(token_hash.as_str())
                    || (sess.client_user_id.is_some() && sess.client_user_id == authed_user_id)
            }
            _ => false,
        };
        if !authorized {
            return Err("UNAUTHORIZED".to_string());
        }
        Ok(sess)
    }

    pub fn revoke_session(&self, session_id: &str, raw_token: &str) -> Result<SessionRecord, String> {
        let token_hash = hash_token(raw_token);
        let now = now_unix();
        let conn = self.conn.lock().map_err(|_| "db lock poisoned".to_string())?;
        let sess = Self::get_session_conn(&conn, session_id)?
            .ok_or_else(|| "NOT_FOUND".to_string())?;

        let authed_user_id: Option<String> = conn
            .query_row(
                "SELECT user_id FROM auth_tokens WHERE token_hash = ?1 AND expires_at > ?2",
                params![token_hash, now],
                |r| r.get(0),
            )
            .optional()
            .map_err(|e| e.to_string())?;

        let authorized = sess.host_token_hash == token_hash
            || sess.client_token_hash.as_deref() == Some(token_hash.as_str())
            || (authed_user_id.is_some()
                && (sess.host_user_id == authed_user_id || sess.client_user_id == authed_user_id));
        if !authorized {
            return Err("FORBIDDEN".to_string());
        }

        conn.execute(
            "UPDATE sessions SET status = 'revoked' WHERE id = ?1",
            params![session_id],
        )
        .map_err(|e| e.to_string())?;
        let mut updated = sess;
        updated.status = "revoked".into();
        Ok(updated)
    }

    fn get_session_conn(
        conn: &Connection,
        session_id: &str,
    ) -> Result<Option<SessionRecord>, String> {
        conn.query_row(
            "SELECT id, kind, host_user_id, client_user_id, host_name, host_public_key,
                    client_name, client_public_key, host_token_hash, client_token_hash,
                    scopes, status, auto_approved, expires_at
             FROM sessions WHERE id = ?1",
            params![session_id],
            |r| {
                let scopes_s: String = r.get(10)?;
                let scopes: Vec<String> =
                    serde_json::from_str(&scopes_s).unwrap_or_else(|_| vec!["type".into()]);
                Ok(SessionRecord {
                    id: r.get(0)?,
                    kind: r.get(1)?,
                    host_user_id: r.get(2)?,
                    client_user_id: r.get(3)?,
                    host_name: r.get(4)?,
                    host_public_key: r.get(5)?,
                    client_name: r.get(6)?,
                    client_public_key: r.get(7)?,
                    host_token_hash: r.get(8)?,
                    client_token_hash: r.get(9)?,
                    scopes,
                    status: r.get(11)?,
                    auto_approved: r.get::<_, i64>(12)? != 0,
                    expires_at: r.get(13)?,
                })
            },
        )
        .optional()
        .map_err(|e| e.to_string())
    }
}
