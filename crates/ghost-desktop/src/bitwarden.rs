use aes::Aes256;
use anyhow::{bail, Context, Result};
use argon2::{Algorithm, Argon2, Params, Version};
use base64::Engine as _;
use cbc::cipher::{block_padding::Pkcs7, BlockDecryptMut, KeyIvInit};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use pbkdf2::pbkdf2_hmac;
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, Zeroizing};

use crate::models::VaultLoginItem;

type Aes256CbcDec = cbc::Decryptor<Aes256>;
type HmacSha256 = Hmac<Sha256>;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PreloginResponse {
    #[serde(default)]
    kdf: u8,
    kdf_iterations: Option<u32>,
    kdf_memory: Option<u32>,
    kdf_parallelism: Option<u32>,
}

#[derive(Deserialize)]
struct TokenResponse {
    access_token: String,
    #[serde(rename = "Key")]
    key: Option<String>,
}

#[derive(Deserialize)]
struct SyncResponse {
    #[serde(default)]
    ciphers: Vec<CipherPayload>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct CipherPayload {
    #[serde(default)]
    id: String,
    #[serde(rename = "type", default)]
    cipher_type: u8,
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    deleted_date: Option<String>,
    #[serde(default)]
    login: Option<LoginPayload>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LoginPayload {
    username: Option<String>,
    password: Option<String>,
    totp: Option<String>,
    #[serde(default)]
    uris: Vec<UriPayload>,
}

#[derive(Deserialize)]
struct UriPayload {
    uri: Option<String>,
}

#[derive(Clone, Zeroize)]
pub struct SymmetricKeys {
    enc_key: [u8; 32],
    mac_key: [u8; 32],
}

impl Drop for SymmetricKeys {
    fn drop(&mut self) {
        self.zeroize();
    }
}

pub struct BitwardenClient {
    server_url: String,
    allow_self_signed: bool,
    access_token: Option<Zeroizing<String>>,
    sym_keys: Option<SymmetricKeys>,
    items: Vec<VaultLoginItem>,
}

impl Default for BitwardenClient {
    fn default() -> Self {
        Self::new()
    }
}

impl BitwardenClient {
    pub fn new() -> Self {
        Self {
            server_url: "https://vault.bitwarden.com".to_string(),
            allow_self_signed: false,
            access_token: None,
            sym_keys: None,
            items: Vec::new(),
        }
    }

    pub fn lock(&mut self) {
        self.access_token = None;
        self.sym_keys = None;
        self.items.clear();
    }

    fn http_client(allow_self_signed: bool) -> Result<reqwest::Client> {
        Ok(reqwest::Client::builder()
            .danger_accept_invalid_certs(allow_self_signed)
            .build()?)
    }

    pub async fn login_and_sync(
        &mut self,
        server_url: &str,
        email: &str,
        master_password: &str,
        allow_self_signed: bool,
        two_factor_code: Option<&str>,
    ) -> Result<Vec<VaultLoginItem>> {
        let base = server_url.trim().trim_end_matches('/').to_string();
        let email_norm = email.trim().to_ascii_lowercase();
        if base.is_empty() || email_norm.is_empty() || master_password.is_empty() {
            bail!("Server URL, email, and master password are required");
        }
        let client = Self::http_client(allow_self_signed)?;

        // 1. Prelogin KDF params
        let pre: PreloginResponse = client
            .post(format!("{base}/api/accounts/prelogin"))
            .header(CONTENT_TYPE, "application/json")
            .json(&serde_json::json!({ "email": email_norm }))
            .send()
            .await
            .context("Bitwarden prelogin request failed")?
            .error_for_status()
            .context("Bitwarden prelogin rejected")?
            .json()
            .await?;

        let master_key = derive_master_key(
            master_password,
            &email_norm,
            pre.kdf,
            pre.kdf_iterations.unwrap_or(600_000),
            pre.kdf_memory.unwrap_or(64),
            pre.kdf_parallelism.unwrap_or(4),
        )?;
        let login_hash = derive_login_hash(&master_key, master_password);

        // 2. OAuth2 password token grant
        let identity_url = if base == "https://vault.bitwarden.com" {
            "https://identity.bitwarden.com/connect/token".to_string()
        } else {
            format!("{base}/identity/connect/token")
        };

        let mut form = vec![
            ("grant_type", "password".to_string()),
            ("username", email_norm.clone()),
            ("password", login_hash),
            ("scope", "api offline_access".to_string()),
            ("client_id", "desktop".to_string()),
            ("deviceType", "8".to_string()),
            ("deviceIdentifier", uuid::Uuid::new_v4().to_string()),
            ("deviceName", "GHOST-Desktop".to_string()),
        ];
        if let Some(code) = two_factor_code.map(str::trim).filter(|s| !s.is_empty()) {
            form.push(("twoFactorToken", code.to_string()));
            form.push(("twoFactorProvider", "0".to_string()));
            form.push(("twoFactorRemember", "0".to_string()));
        }

        let token_resp = client
            .post(&identity_url)
            .form(&form)
            .send()
            .await
            .context("Bitwarden token request failed")?;
        if !token_resp.status().is_success() {
            let status = token_resp.status();
            let text = token_resp.text().await.unwrap_or_default();
            bail!("Bitwarden login failed ({status}): {text}");
        }
        let tok: TokenResponse = token_resp.json().await?;
        let protected_key = tok
            .key
            .as_deref()
            .context("Bitwarden token response missing encrypted symmetric key")?;

        let stretched = stretch_master_key(&master_key)?;
        let sym_keys = decrypt_symmetric_key(protected_key, &stretched)?;

        self.server_url = base;
        self.allow_self_signed = allow_self_signed;
        self.access_token = Some(Zeroizing::new(tok.access_token));
        self.sym_keys = Some(sym_keys);

        self.sync().await
    }

    pub async fn sync(&mut self) -> Result<Vec<VaultLoginItem>> {
        let token = self
            .access_token
            .as_ref()
            .context("Bitwarden vault is locked")?;
        let sym = self
            .sym_keys
            .as_ref()
            .context("Bitwarden keys unavailable")?;

        let client = Self::http_client(self.allow_self_signed)?;
        let resp: SyncResponse = client
            .get(format!("{}/api/sync?excludeDomains=true", self.server_url))
            .header(AUTHORIZATION, format!("Bearer {}", token.as_str()))
            .send()
            .await
            .context("Bitwarden sync failed")?
            .error_for_status()
            .context("Bitwarden sync rejected")?
            .json()
            .await?;

        let mut items = Vec::new();
        for c in resp.ciphers {
            if c.cipher_type != 1 || c.deleted_date.is_some() {
                continue;
            }
            let Some(login) = c.login else { continue };
            let name = c
                .name
                .as_deref()
                .and_then(|s| decrypt_enc_string(s, sym).ok())
                .unwrap_or_else(|| "Untitled".to_string());
            let username = login
                .username
                .as_deref()
                .and_then(|s| decrypt_enc_string(s, sym).ok())
                .unwrap_or_default();
            let password = login
                .password
                .as_deref()
                .and_then(|s| decrypt_enc_string(s, sym).ok())
                .unwrap_or_default();
            let totp = login
                .totp
                .as_deref()
                .and_then(|s| decrypt_enc_string(s, sym).ok())
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty());
            let mut uris = Vec::new();
            for u in login.uris {
                if let Some(raw_uri) = u.uri {
                    if let Ok(dec) = decrypt_enc_string(&raw_uri, sym) {
                        if !dec.is_empty() {
                            uris.push(dec);
                        }
                    }
                }
            }
            items.push(VaultLoginItem {
                id: c.id,
                name,
                username,
                password,
                uris,
                totp,
            });
        }

        items.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
        self.items = items.clone();
        Ok(items)
    }
}

fn derive_master_key(
    password: &str,
    email_lower: &str,
    kdf: u8,
    iterations: u32,
    memory_mb: u32,
    parallelism: u32,
) -> Result<[u8; 32]> {
    let mut out = [0u8; 32];
    if kdf == 1 {
        let salt = Sha256::digest(email_lower.as_bytes());
        let params = Params::new(
            memory_mb.saturating_mul(1024),
            iterations,
            parallelism,
            Some(32),
        )
        .map_err(|e| anyhow::anyhow!("Invalid Argon2id params: {e}"))?;
        let argon2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);
        argon2
            .hash_password_into(password.as_bytes(), &salt, &mut out)
            .map_err(|e| anyhow::anyhow!("Argon2id KDF failed: {e}"))?;
    } else {
        pbkdf2_hmac::<Sha256>(password.as_bytes(), email_lower.as_bytes(), iterations, &mut out);
    }
    Ok(out)
}

fn derive_login_hash(master_key: &[u8; 32], password: &str) -> String {
    let mut hash = [0u8; 32];
    pbkdf2_hmac::<Sha256>(master_key, password.as_bytes(), 1, &mut hash);
    let b64 = base64::engine::general_purpose::STANDARD.encode(hash);
    hash.zeroize();
    b64
}

fn stretch_master_key(master_key: &[u8; 32]) -> Result<SymmetricKeys> {
    let hk = Hkdf::<Sha256>::from_prk(master_key)
        .map_err(|_| anyhow::anyhow!("HKDF master key stretch failed"))?;
    let mut enc_key = [0u8; 32];
    let mut mac_key = [0u8; 32];
    hk.expand(b"enc", &mut enc_key)
        .map_err(|_| anyhow::anyhow!("HKDF expand enc failed"))?;
    hk.expand(b"mac", &mut mac_key)
        .map_err(|_| anyhow::anyhow!("HKDF expand mac failed"))?;
    Ok(SymmetricKeys { enc_key, mac_key })
}

fn decrypt_symmetric_key(protected: &str, stretched: &SymmetricKeys) -> Result<SymmetricKeys> {
    let raw = decrypt_enc_bytes(protected, stretched)?;
    if raw.len() != 64 {
        bail!("Unexpected symmetric key length: {}", raw.len());
    }
    let mut enc_key = [0u8; 32];
    let mut mac_key = [0u8; 32];
    enc_key.copy_from_slice(&raw[..32]);
    mac_key.copy_from_slice(&raw[32..64]);
    Ok(SymmetricKeys { enc_key, mac_key })
}

pub fn decrypt_enc_string(enc: &str, keys: &SymmetricKeys) -> Result<String> {
    let plain = decrypt_enc_bytes(enc, keys)?;
    Ok(String::from_utf8(plain)?)
}

pub fn decrypt_enc_bytes(enc: &str, keys: &SymmetricKeys) -> Result<Vec<u8>> {
    let Some((type_str, rest)) = enc.split_once('.') else {
        bail!("Malformed EncString");
    };
    if type_str != "2" {
        bail!("Unsupported EncString cipher type {type_str}");
    }
    let parts: Vec<&str> = rest.split('|').collect();
    if parts.len() != 3 {
        bail!("Invalid EncString payload parts");
    }
    let iv = base64::engine::general_purpose::STANDARD.decode(parts[0])?;
    let ct = base64::engine::general_purpose::STANDARD.decode(parts[1])?;
    let mac_bytes = base64::engine::general_purpose::STANDARD.decode(parts[2])?;
    if iv.len() != 16 || mac_bytes.len() != 32 {
        bail!("Invalid IV or HMAC length");
    }

    let mut mac = HmacSha256::new_from_slice(&keys.mac_key)?;
    mac.update(&iv);
    mac.update(&ct);
    let computed = mac.finalize().into_bytes();
    if !bool::from(computed.ct_eq(&mac_bytes)) {
        bail!("Bitwarden EncString HMAC verification failed");
    }

    let dec = Aes256CbcDec::new_from_slices(&keys.enc_key, &iv)
        .map_err(|_| anyhow::anyhow!("Invalid AES-CBC key/iv"))?;
    let mut buf = ct;
    let plain = dec
        .decrypt_padded_mut::<Pkcs7>(&mut buf)
        .map_err(|_| anyhow::anyhow!("Bitwarden AES-CBC PKCS7 unpad failed"))?;
    Ok(plain.to_vec())
}

#[cfg(test)]
mod tests {
    use super::*;
    use cbc::cipher::{BlockEncryptMut, KeyIvInit};

    #[test]
    fn decrypts_type2_enc_string_roundtrip() {
        let keys = SymmetricKeys {
            enc_key: [0x11; 32],
            mac_key: [0x22; 32],
        };
        let iv = [0x33u8; 16];
        let mut buf = [0u8; 32];
        let msg = b"hunter2-secret";
        buf[..msg.len()].copy_from_slice(msg);
        let ct = cbc::Encryptor::<Aes256>::new_from_slices(&keys.enc_key, &iv)
            .unwrap()
            .encrypt_padded_mut::<Pkcs7>(&mut buf, msg.len())
            .unwrap()
            .to_vec();
        let mut mac = HmacSha256::new_from_slice(&keys.mac_key).unwrap();
        mac.update(&iv);
        mac.update(&ct);
        let tag = mac.finalize().into_bytes();

        let b64 = base64::engine::general_purpose::STANDARD;
        let enc = format!("2.{}|{}|{}", b64.encode(iv), b64.encode(&ct), b64.encode(tag));
        assert_eq!(decrypt_enc_string(&enc, &keys).unwrap(), "hunter2-secret");
    }
}
