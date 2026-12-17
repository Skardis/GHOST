use argon2::{
    password_hash::{PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2,
};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use rand::rngs::OsRng;
use rand::RngCore;
use sha2::{Digest, Sha256};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::models::ALLOWED_SCOPES;

const ROOM_ALPHABET: &[u8] = b"ABCDEFGHJKMNPQRSTUVWXYZ23456789";

pub fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

pub fn generate_token() -> String {
    let mut bytes = [0u8; 32];
    OsRng.fill_bytes(&mut bytes);
    URL_SAFE_NO_PAD.encode(bytes)
}

pub fn hash_token(token: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(token.as_bytes());
    let digest = hasher.finalize();
    URL_SAFE_NO_PAD.encode(digest)
}

pub fn constant_time_equal_str(a: &str, b: &str) -> bool {
    let ha = Sha256::digest(a.as_bytes());
    let hb = Sha256::digest(b.as_bytes());
    ha.iter()
        .zip(hb.iter())
        .fold(0u8, |acc, (x, y)| acc | (x ^ y))
        == 0
}

pub fn hash_password(password: &str) -> Result<String, String> {
    let salt = SaltString::generate(&mut OsRng);
    let argon2 = Argon2::default();
    argon2
        .hash_password(password.as_bytes(), &salt)
        .map(|ph| ph.to_string())
        .map_err(|e| format!("password hash failed: {e}"))
}

pub fn verify_password(password: &str, hash: &str) -> bool {
    let Ok(parsed) = PasswordHash::new(hash) else {
        return false;
    };
    Argon2::default()
        .verify_password(password.as_bytes(), &parsed)
        .is_ok()
}

pub fn normalize_email(email: &str) -> Option<String> {
    let trimmed = email.trim().to_ascii_lowercase();
    if trimmed.len() < 5 || trimmed.len() > 254 {
        return None;
    }
    let Some((local, domain)) = trimmed.split_once('@') else {
        return None;
    };
    if local.is_empty() || domain.len() < 3 || !domain.contains('.') {
        return None;
    }
    if trimmed.chars().any(|c| c.is_whitespace()) {
        return None;
    }
    Some(trimmed)
}

pub fn validate_ed25519_pub(b64: &str) -> Option<String> {
    let trimmed = b64.trim();
    let decoded = URL_SAFE_NO_PAD.decode(trimmed).ok()?;
    if decoded.len() != 32 {
        return None;
    }
    Some(trimmed.to_string())
}

pub fn generate_room_code() -> String {
    let mut raw = [0u8; 8];
    OsRng.fill_bytes(&mut raw);
    let mut out = String::with_capacity(9);
    for (i, b) in raw.iter().enumerate() {
        if i == 4 {
            out.push('-');
        }
        let idx = (*b as usize) % ROOM_ALPHABET.len();
        out.push(ROOM_ALPHABET[idx] as char);
    }
    out
}

pub fn normalize_room_code(raw: &str) -> Option<String> {
    let clean: String = raw
        .trim()
        .to_ascii_uppercase()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect();
    if clean.len() != 8 {
        return None;
    }
    if !clean.bytes().all(|b| ROOM_ALPHABET.contains(&b)) {
        return None;
    }
    Some(format!("{}-{}", &clean[0..4], &clean[4..8]))
}

pub fn sanitize_scopes(requested: Option<Vec<String>>) -> Vec<String> {
    let mut out = Vec::new();
    if let Some(items) = requested {
        for s in items {
            let trimmed = s.trim().to_ascii_lowercase();
            if ALLOWED_SCOPES.contains(&trimmed.as_str()) && !out.contains(&trimmed) {
                out.push(trimmed);
            }
        }
    }
    if out.is_empty() {
        out.push("type".to_string());
    }
    out
}
