use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{anyhow, bail, Context, Result};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine as _;
use chacha20poly1305::aead::{Aead, Payload};
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, Nonce};
use ed25519_dalek::{Signature, Signer, SigningKey, Verifier, VerifyingKey};
use futures::{SinkExt, StreamExt};
use hkdf::Hkdf;
use rand::rngs::OsRng;
use rand::RngCore;
use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use tokio::sync::{mpsc, oneshot, Mutex};
use tokio_tungstenite::tungstenite::Message;
use x25519_dalek::{EphemeralSecret, PublicKey as X25519PublicKey};
use zeroize::Zeroize;

use crate::os_input::LocalInputEngine;
use crate::storage::AppStorage;

pub const DEFAULT_LINK_SERVER_URL: &str = "https://ghost.martinskarda.cz";
const DEFAULT_PUBLIC_HOSTS: &[&str] = &["ghost.martinskarda.cz", "ghost.martinskarda.com"];
const BUILT_IN_PUBLIC_KEY_OBF: &[u8] = &[
    61, 50, 53, 41, 46, 5, 60, 20, 31, 24, 9, 27, 43, 107, 19, 23, 2, 61, 43, 61, 51, 0, 32, 9,
    29, 110, 2, 43, 23, 106,
];

pub const MSG_TYPE_KEYSTROKES: u8 = 0x01;
pub const MSG_ABORT_TYPING: u8 = 0x02;
pub const MSG_ACK: u8 = 0x03;
pub const MSG_CAPABILITIES: u8 = 0x04;
pub const MSG_PING: u8 = 0x05;
pub const MSG_CLOSE: u8 = 0x06;
pub const MSG_TYPE_TEXT: u8 = 0x07;
pub const MSG_CONSUMER_KEY: u8 = 0x08;
pub const MSG_MOUSE_REPORT: u8 = 0x09;

pub const ACK_OK: u8 = 0;
pub const ACK_NO_DONGLE: u8 = 1;
pub const ACK_USB_NOT_READY: u8 = 2;
pub const ACK_BUSY: u8 = 3;
pub const ACK_DENIED: u8 = 4;
pub const ACK_ERROR: u8 = 5;
pub const ACK_DIRECT_INPUT_DISABLED: u8 = 6;
pub const ACK_PERMISSION_REQUIRED: u8 = 7;

const DIR_C2H: u8 = 0x01;
const DIR_H2C: u8 = 0x02;

pub fn ack_label(code: u8) -> &'static str {
    match code {
        ACK_OK => "Sent to remote device",
        ACK_NO_DONGLE => "Host has no GHOST Dongle connected",
        ACK_USB_NOT_READY => "Remote dongle USB HID is not connected to PC",
        ACK_BUSY => "Remote device is busy",
        ACK_DENIED => "Permission denied by host",
        ACK_DIRECT_INPUT_DISABLED => "Direct input is disabled on target device",
        ACK_PERMISSION_REQUIRED => "Target device requires OS Accessibility permission",
        _ => "Remote command error",
    }
}

pub fn decode_built_in_access_key() -> String {
    BUILT_IN_PUBLIC_KEY_OBF
        .iter()
        .map(|b| (b ^ 0x5A) as char)
        .collect()
}

pub fn effective_access_key(server_url: &str, custom_key: &str) -> String {
    let trimmed = custom_key.trim();
    if !trimmed.is_empty() {
        return trimmed.to_string();
    }
    let lower = server_url.to_lowercase();
    if DEFAULT_PUBLIC_HOSTS.iter().any(|h| lower.contains(h)) {
        return decode_built_in_access_key();
    }
    String::new()
}

pub fn normalize_base_url(raw: &str) -> String {
    let s = raw.trim().trim_end_matches('/');
    if s.is_empty() {
        return DEFAULT_LINK_SERVER_URL.to_string();
    }
    if s.starts_with("http://") || s.starts_with("https://") {
        s.to_string()
    } else {
        format!("https://{s}")
    }
}

fn http_to_ws_base(raw: &str) -> String {
    let base = normalize_base_url(raw);
    if let Some(rest) = base.strip_prefix("https://") {
        format!("wss://{rest}")
    } else if let Some(rest) = base.strip_prefix("http://") {
        format!("ws://{rest}")
    } else {
        format!("wss://{base}")
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LinkRole {
    Host,
    Client,
}

impl LinkRole {
    fn as_str(self) -> &'static str {
        match self {
            Self::Host => "host",
            Self::Client => "client",
        }
    }
}

#[derive(Clone)]
pub struct LinkIdentity {
    signing_key: SigningKey,
    pub public_key_bytes: [u8; 32],
}

impl LinkIdentity {
    const STORAGE_KEY: &'static str = "link_ed25519_seed_v1";

    pub fn from_seed(seed: [u8; 32]) -> Self {
        let signing_key = SigningKey::from_bytes(&seed);
        let public_key_bytes = signing_key.verifying_key().to_bytes();
        Self {
            signing_key,
            public_key_bytes,
        }
    }

    pub fn load_or_create(storage: &AppStorage) -> Self {
        if let Some(existing) = storage.get_secret(Self::STORAGE_KEY) {
            if let Ok(bytes) = URL_SAFE_NO_PAD.decode(existing.trim().trim_end_matches('=')) {
                if bytes.len() == 32 {
                    let mut seed = [0u8; 32];
                    seed.copy_from_slice(&bytes);
                    let id = Self::from_seed(seed);
                    seed.zeroize();
                    return id;
                }
            }
        }
        let mut seed = [0u8; 32];
        OsRng.fill_bytes(&mut seed);
        let b64 = URL_SAFE_NO_PAD.encode(seed);
        let _ = storage.set_secret(Self::STORAGE_KEY, &b64);
        let id = Self::from_seed(seed);
        seed.zeroize();
        id
    }

    pub fn public_key_b64(&self) -> String {
        URL_SAFE_NO_PAD.encode(self.public_key_bytes)
    }

    #[allow(dead_code)]
    pub fn short_fingerprint(&self) -> String {
        self.public_key_bytes
            .iter()
            .take(6)
            .map(|b| format!("{b:02X}"))
            .collect::<Vec<_>>()
            .join(":")
    }

    pub fn sign(&self, message: &[u8]) -> [u8; 64] {
        self.signing_key.sign(message).to_bytes()
    }

    pub fn verify(pub_bytes: &[u8; 32], message: &[u8], sig_bytes: &[u8; 64]) -> bool {
        let Ok(vk) = VerifyingKey::from_bytes(pub_bytes) else {
            return false;
        };
        let sig = Signature::from_bytes(sig_bytes);
        vk.verify(message, &sig).is_ok()
    }
}

pub struct LinkE2eeSession {
    pub session_id: String,
    pub role: LinkRole,
    identity: LinkIdentity,
    eph_secret: Option<EphemeralSecret>,
    local_eph_pub: [u8; 32],
    local_nonce: [u8; 16],
    tx_key: Option<[u8; 32]>,
    rx_key: Option<[u8; 32]>,
    tx_counter: u64,
    rx_counter: u64,
    pub session_sas: Option<String>,
    pub peer_identity_pub: Option<String>,
}

impl Drop for LinkE2eeSession {
    fn drop(&mut self) {
        self.local_nonce.zeroize();
        if let Some(ref mut k) = self.tx_key {
            k.zeroize();
        }
        if let Some(ref mut k) = self.rx_key {
            k.zeroize();
        }
    }
}

impl LinkE2eeSession {
    pub fn create(session_id: String, role: LinkRole, identity: LinkIdentity) -> Self {
        let eph_secret = EphemeralSecret::random_from_rng(OsRng);
        let local_eph_pub = X25519PublicKey::from(&eph_secret).to_bytes();
        let mut local_nonce = [0u8; 16];
        OsRng.fill_bytes(&mut local_nonce);
        Self {
            session_id,
            role,
            identity,
            eph_secret: Some(eph_secret),
            local_eph_pub,
            local_nonce,
            tx_key: None,
            rx_key: None,
            tx_counter: 0,
            rx_counter: 0,
            session_sas: None,
            peer_identity_pub: None,
        }
    }

    pub fn is_ready(&self) -> bool {
        self.tx_key.is_some() && self.rx_key.is_some()
    }

    fn hello_sign_input(&self, role_str: &str, eph_pub: &[u8; 32], nonce: &[u8; 16]) -> Vec<u8> {
        let mut out = Vec::with_capacity(19 + self.session_id.len() + role_str.len() + 32 + 16);
        out.extend_from_slice(b"GHOST-LINK-HELLO-v1");
        out.extend_from_slice(self.session_id.as_bytes());
        out.extend_from_slice(role_str.as_bytes());
        out.extend_from_slice(eph_pub);
        out.extend_from_slice(nonce);
        out
    }

    pub fn build_hello_envelope(&self) -> Value {
        let role_str = self.role.as_str();
        let sig = self.identity.sign(&self.hello_sign_input(role_str, &self.local_eph_pub, &self.local_nonce));
        json!({
            "t": "e2ee_hello",
            "role": role_str,
            "idPub": self.identity.public_key_b64(),
            "ephPub": URL_SAFE_NO_PAD.encode(self.local_eph_pub),
            "nonce": URL_SAFE_NO_PAD.encode(self.local_nonce),
            "sig": URL_SAFE_NO_PAD.encode(sig),
        })
    }

    pub fn process_peer_hello(
        &mut self,
        envelope: &Value,
        expected_peer_pub: Option<&str>,
    ) -> Result<String> {
        if envelope.get("t").and_then(Value::as_str) != Some("e2ee_hello") {
            bail!("Expected e2ee_hello envelope");
        }
        let expected_role = match self.role {
            LinkRole::Host => "client",
            LinkRole::Client => "host",
        };
        let peer_role = envelope.get("role").and_then(Value::as_str).unwrap_or("");
        if peer_role != expected_role {
            bail!("Unexpected peer role in e2ee_hello");
        }

        let peer_id_pub_str = envelope.get("idPub").and_then(Value::as_str).unwrap_or("");
        let peer_id_pub = decode_fixed::<32>(peer_id_pub_str)?;
        let peer_eph_pub = decode_fixed::<32>(envelope.get("ephPub").and_then(Value::as_str).unwrap_or(""))?;
        let peer_nonce = decode_fixed::<16>(envelope.get("nonce").and_then(Value::as_str).unwrap_or(""))?;
        let peer_sig = decode_fixed::<64>(envelope.get("sig").and_then(Value::as_str).unwrap_or(""))?;

        if let Some(exp) = expected_peer_pub.filter(|s| !s.is_empty()) {
            let exp_bytes = decode_fixed::<32>(exp)?;
            if !bool::from(peer_id_pub.ct_eq(&exp_bytes)) {
                bail!("Peer identity key mismatch (MitM protection triggered)");
            }
        }

        let sig_input = self.hello_sign_input(peer_role, &peer_eph_pub, &peer_nonce);
        if !LinkIdentity::verify(&peer_id_pub, &sig_input, &peer_sig) {
            bail!("Invalid Ed25519 signature on e2ee_hello");
        }

        let eph_secret = self
            .eph_secret
            .take()
            .ok_or_else(|| anyhow!("Handshake already completed"))?;
        let mut shared = eph_secret
            .diffie_hellman(&X25519PublicKey::from(peer_eph_pub))
            .to_bytes();

        let (host_id, client_id, host_eph, client_eph, host_nonce, client_nonce) = match self.role {
            LinkRole::Host => (
                &self.identity.public_key_bytes,
                &peer_id_pub,
                &self.local_eph_pub,
                &peer_eph_pub,
                &self.local_nonce,
                &peer_nonce,
            ),
            LinkRole::Client => (
                &peer_id_pub,
                &self.identity.public_key_bytes,
                &peer_eph_pub,
                &self.local_eph_pub,
                &peer_nonce,
                &self.local_nonce,
            ),
        };

        let mut hasher = Sha256::new();
        hasher.update(b"GHOST-LINK-v1");
        hasher.update(self.session_id.as_bytes());
        hasher.update(host_id);
        hasher.update(client_id);
        hasher.update(host_eph);
        hasher.update(host_nonce);
        hasher.update(client_eph);
        hasher.update(client_nonce);
        let transcript: [u8; 32] = hasher.finalize().into();

        let hk = Hkdf::<Sha256>::new(Some(&transcript), &shared);
        shared.zeroize();
        let mut okm = [0u8; 64];
        hk.expand(b"GHOST-LINK-KEYS-v1", &mut okm)
            .map_err(|_| anyhow!("HKDF expand failed"))?;

        let mut c2h = [0u8; 32];
        let mut h2c = [0u8; 32];
        c2h.copy_from_slice(&okm[0..32]);
        h2c.copy_from_slice(&okm[32..64]);
        okm.zeroize();

        match self.role {
            LinkRole::Client => {
                self.tx_key = Some(c2h);
                self.rx_key = Some(h2c);
            }
            LinkRole::Host => {
                self.tx_key = Some(h2c);
                self.rx_key = Some(c2h);
            }
        }

        let mut sas_hasher = Sha256::new();
        sas_hasher.update(b"GHOST-LINK-SAS-v1");
        sas_hasher.update(transcript);
        let sas_digest: [u8; 32] = sas_hasher.finalize().into();
        let sas_raw = u32::from_be_bytes([sas_digest[0], sas_digest[1], sas_digest[2], sas_digest[3]]);
        let sas = format!("{:06}", sas_raw % 1_000_000);
        self.session_sas = Some(sas.clone());
        self.peer_identity_pub = Some(URL_SAFE_NO_PAD.encode(peer_id_pub));
        Ok(sas)
    }

    fn nonce(dir: u8, counter: u64) -> [u8; 12] {
        let mut out = [0u8; 12];
        out[0] = dir;
        out[4..12].copy_from_slice(&counter.to_le_bytes());
        out
    }

    fn aad(&self, msg_type: u8, counter: u64) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.session_id.len() + 9);
        out.extend_from_slice(self.session_id.as_bytes());
        out.push(msg_type);
        out.extend_from_slice(&counter.to_le_bytes());
        out
    }

    pub fn encrypt_envelope(&mut self, msg_type: u8, plaintext: &[u8]) -> Result<(u64, Value)> {
        let key = self.tx_key.ok_or_else(|| anyhow!("E2EE keys not ready"))?;
        self.tx_counter += 1;
        let counter = self.tx_counter;
        let dir = match self.role {
            LinkRole::Client => DIR_C2H,
            LinkRole::Host => DIR_H2C,
        };
        let cipher = ChaCha20Poly1305::new((&key).into());
        let nonce = Self::nonce(dir, counter);
        let aad = self.aad(msg_type, counter);
        let ct = cipher
            .encrypt(Nonce::from_slice(&nonce), Payload { msg: plaintext, aad: &aad })
            .map_err(|_| anyhow!("Encrypt failed"))?;
        Ok((
            counter,
            json!({
                "t": "e2ee_frame",
                "dir": dir,
                "counter": counter,
                "msgType": msg_type,
                "ct": URL_SAFE_NO_PAD.encode(ct),
            }),
        ))
    }

    pub fn decrypt_envelope(&mut self, envelope: &Value) -> Result<(u8, u64, Vec<u8>)> {
        let key = self.rx_key.ok_or_else(|| anyhow!("E2EE keys not ready"))?;
        if envelope.get("t").and_then(Value::as_str) != Some("e2ee_frame") {
            bail!("Expected e2ee_frame envelope");
        }
        let expected_dir = match self.role {
            LinkRole::Client => DIR_H2C,
            LinkRole::Host => DIR_C2H,
        };
        let dir = envelope.get("dir").and_then(Value::as_u64).unwrap_or(0) as u8;
        if dir != expected_dir {
            bail!("Invalid frame direction");
        }
        let counter = envelope.get("counter").and_then(Value::as_u64).unwrap_or(0);
        if counter == 0 || counter <= self.rx_counter {
            bail!("Replay or out-of-order frame counter");
        }
        let msg_type = envelope.get("msgType").and_then(Value::as_u64).ok_or_else(|| anyhow!("Missing msgType"))?;
        if msg_type > 255 {
            bail!("Invalid msgType");
        }
        let msg_type_u8 = msg_type as u8;
        let ct_b64 = envelope.get("ct").and_then(Value::as_str).unwrap_or("");
        let ct = URL_SAFE_NO_PAD
            .decode(ct_b64.trim().trim_end_matches('='))
            .map_err(|_| anyhow!("Invalid base64 ciphertext"))?;
        if ct.len() < 16 {
            bail!("Ciphertext too short");
        }
        let cipher = ChaCha20Poly1305::new((&key).into());
        let nonce = Self::nonce(dir, counter);
        let aad = self.aad(msg_type_u8, counter);
        let plain = cipher
            .decrypt(Nonce::from_slice(&nonce), Payload { msg: &ct, aad: &aad })
            .map_err(|_| anyhow!("Decryption authentication failed"))?;
        self.rx_counter = counter;
        Ok((msg_type_u8, counter, plain))
    }
}

fn decode_fixed<const N: usize>(raw: &str) -> Result<[u8; N]> {
    let bytes = URL_SAFE_NO_PAD
        .decode(raw.trim().trim_end_matches('='))
        .context("Invalid base64url field")?;
    if bytes.len() != N {
        bail!("Expected {N} bytes, got {}", bytes.len());
    }
    let mut out = [0u8; N];
    out.copy_from_slice(&bytes);
    Ok(out)
}

// --- Binary Payload Codecs ---

pub fn encode_type_keystrokes(keystrokes: &[(u8, u8)], delay_ms: u8) -> Result<Vec<u8>> {
    if keystrokes.len() > 512 {
        bail!("Keystroke batch exceeds 512 limit");
    }
    let count = keystrokes.len() as u16;
    let mut out = Vec::with_capacity(3 + keystrokes.len() * 2);
    out.push(delay_ms.clamp(2, 100));
    out.extend_from_slice(&count.to_le_bytes());
    for &(m, k) in keystrokes {
        out.push(m);
        out.push(k);
    }
    Ok(out)
}

pub fn decode_type_keystrokes(payload: &[u8]) -> Result<(u8, Vec<(u8, u8)>)> {
    if payload.len() < 3 {
        bail!("TYPE_KEYSTROKES payload too short");
    }
    let delay_ms = payload[0].clamp(2, 100);
    let count = u16::from_le_bytes([payload[1], payload[2]]) as usize;
    if count == 0 || count > 512 || payload.len() != 3 + count * 2 {
        bail!("Malformed TYPE_KEYSTROKES payload");
    }
    let mut list = Vec::with_capacity(count);
    for i in 0..count {
        list.push((payload[3 + i * 2], payload[3 + i * 2 + 1]));
    }
    Ok((delay_ms, list))
}

pub fn encode_ack(req_counter: u64, status: u8, detail: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(9 + detail.len());
    out.extend_from_slice(&req_counter.to_le_bytes());
    out.push(status);
    out.extend_from_slice(detail.as_bytes());
    out
}

pub fn decode_ack(payload: &[u8]) -> Result<(u64, u8, String)> {
    if payload.len() < 9 {
        bail!("ACK payload too short");
    }
    let mut cnt = [0u8; 8];
    cnt.copy_from_slice(&payload[0..8]);
    let req_counter = u64::from_le_bytes(cnt);
    let status = payload[8];
    let detail = String::from_utf8_lossy(&payload[9..]).to_string();
    Ok((req_counter, status, detail))
}

pub fn encode_type_text(text: &str, press_enter: bool, delay_ms: u8) -> Result<Vec<u8>> {
    let raw = serde_json::to_vec(&json!({
        "text": text,
        "pressEnter": press_enter,
        "delayMs": delay_ms.clamp(2, 100),
    }))?;
    if raw.len() > 4096 {
        bail!("TYPE_TEXT payload exceeds 4096 byte limit");
    }
    Ok(raw)
}

pub fn decode_type_text(payload: &[u8]) -> Result<(String, bool, u8)> {
    if payload.is_empty() || payload.len() > 4096 {
        bail!("Invalid TYPE_TEXT payload size");
    }
    let v: Value = serde_json::from_slice(payload)?;
    let text = v
        .get("text")
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("TYPE_TEXT missing text"))?
        .to_string();
    let press_enter = v.get("pressEnter").and_then(Value::as_bool).unwrap_or(false);
    let delay_ms = (v.get("delayMs").and_then(Value::as_u64).unwrap_or(12) as u8).clamp(2, 100);
    Ok((text, press_enter, delay_ms))
}

pub fn encode_consumer_key(usage_id: u16) -> Vec<u8> {
    usage_id.to_le_bytes().to_vec()
}

pub fn decode_consumer_key(payload: &[u8]) -> Result<u16> {
    if payload.len() != 2 {
        bail!("CONSUMER_KEY payload must be 2 bytes");
    }
    Ok(u16::from_le_bytes([payload[0], payload[1]]))
}

#[allow(dead_code)]
pub fn encode_mouse_report(buttons: u8, dx: i8, dy: i8, wheel: i8, pan: i8) -> Vec<u8> {
    vec![buttons & 0x07, dx as u8, dy as u8, wheel as u8, pan as u8]
}

pub fn decode_mouse_report(payload: &[u8]) -> Result<(u8, i8, i8, i8, i8)> {
    if payload.len() != 5 {
        bail!("MOUSE_REPORT payload must be 5 bytes");
    }
    Ok((
        payload[0] & 0x07,
        payload[1] as i8,
        payload[2] as i8,
        payload[3] as i8,
        payload[4] as i8,
    ))
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LinkCapabilitiesModel {
    #[serde(default = "default_caps_v")]
    pub v: u8,
    #[serde(default)]
    pub scopes: Vec<String>,
    #[serde(default)]
    pub dongle_name: String,
    #[serde(default)]
    pub usb_ready: bool,
    #[serde(default = "default_layout_us")]
    pub default_layout: String,
    #[serde(default)]
    pub direct_input_ready: bool,
    #[serde(default = "default_unknown")]
    pub platform: String,
    #[serde(default)]
    pub supports_text: bool,
    #[serde(default)]
    pub supports_media: bool,
    #[serde(default)]
    pub supports_mouse: bool,
    #[serde(default)]
    pub permission_note: Option<String>,
}

fn default_caps_v() -> u8 {
    1
}
fn default_layout_us() -> String {
    "us".to_string()
}
fn default_unknown() -> String {
    "unknown".to_string()
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LinkUserModel {
    pub id: String,
    pub name: String,
    pub email: String,
    #[serde(default)]
    pub public_key: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct LinkDeviceModel {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub public_key: String,
    #[serde(default = "default_true")]
    pub allow_direct_input: bool,
    #[serde(default)]
    pub online: bool,
    #[serde(default)]
    pub hosting: bool,
    #[serde(default)]
    pub dongle_name: Option<String>,
    #[serde(default)]
    pub direct_input_ready: bool,
}

fn default_true() -> bool {
    true
}

impl LinkDeviceModel {
    pub fn can_receive_commands(&self) -> bool {
        self.online && (self.direct_input_ready || self.hosting)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LinkActiveSessionModel {
    pub session_id: String,
    pub role: String, // "host" | "client"
    pub peer_name: String,
    pub target_device_id: Option<String>,
    pub sas: Option<String>,
    pub connected: bool,
    pub capabilities: Option<LinkCapabilitiesModel>,
    pub packets_handled: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LinkStateSnapshot {
    pub signed_in: bool,
    pub inbox_connected: bool,
    pub busy: bool,
    pub user: Option<LinkUserModel>,
    pub pending_verification_email: Option<String>,
    pub my_devices: Vec<LinkDeviceModel>,
    pub active_session: Option<LinkActiveSessionModel>,
    pub identity_fingerprint: String,
    pub last_error: Option<String>,
}

#[derive(Clone)]
pub struct LinkApiClient {
    http: Client,
}

impl LinkApiClient {
    pub fn new() -> Self {
        let http = Client::builder()
            .timeout(Duration::from_secs(15))
            .build()
            .expect("reqwest client");
        Self { http }
    }

    async fn req_json(
        &self,
        method: reqwest::Method,
        base_url: &str,
        path: &str,
        bearer: Option<&str>,
        access_key: Option<&str>,
        body: Option<Value>,
    ) -> Result<Value> {
        let url = format!("{}{}", normalize_base_url(base_url), path);
        let mut req = self
            .http
            .request(method, &url)
            .header("X-GHOST-App-Version", env!("CARGO_PKG_VERSION"));
        if let Some(tok) = bearer {
            req = req.bearer_auth(tok);
        }
        if let Some(key) = access_key.filter(|k| !k.is_empty()) {
            req = req.header("X-GHOST-Access-Key", key);
        }
        if let Some(b) = body {
            req = req.json(&b);
        }
        let resp = req.send().await.context("Network request failed")?;
        let status = resp.status();
        let text = resp.text().await.unwrap_or_default();
        if !status.is_success() {
            let msg = serde_json::from_str::<Value>(&text)
                .ok()
                .and_then(|v| v.get("error").or(v.get("message")).and_then(Value::as_str).map(str::to_string))
                .unwrap_or_else(|| format!("HTTP {}: {text}", status.as_u16()));
            bail!("{msg}");
        }
        if text.trim().is_empty() {
            return Ok(json!({}));
        }
        serde_json::from_str(&text).context("Invalid JSON response")
    }

    pub async fn login(
        &self,
        base_url: &str,
        email: &str,
        password: &str,
        public_key: &str,
    ) -> Result<(String, LinkUserModel)> {
        let v = self
            .req_json(
                reqwest::Method::POST,
                base_url,
                "/api/v1/auth/login",
                None,
                None,
                Some(json!({
                    "email": email,
                    "password": password,
                    "publicKey": public_key,
                })),
            )
            .await?;
        let token = v.get("token").and_then(Value::as_str).unwrap_or("").to_string();
        let user: LinkUserModel = serde_json::from_value(v.get("user").cloned().unwrap_or(json!({})))?;
        if token.is_empty() {
            bail!("Missing auth token in login response");
        }
        Ok((token, user))
    }

    pub async fn register(
        &self,
        base_url: &str,
        name: &str,
        email: &str,
        password: &str,
        public_key: &str,
        access_key: &str,
    ) -> Result<(bool, Option<String>, Option<LinkUserModel>)> {
        let v = self
            .req_json(
                reqwest::Method::POST,
                base_url,
                "/api/v1/auth/register",
                None,
                Some(access_key),
                Some(json!({
                    "name": name,
                    "email": email,
                    "password": password,
                    "publicKey": public_key,
                })),
            )
            .await?;
        if v.get("verificationRequired").and_then(Value::as_bool) == Some(true) {
            return Ok((true, None, None));
        }
        let token = v.get("token").and_then(Value::as_str).map(str::to_string);
        let user = v.get("user").and_then(|u| serde_json::from_value(u.clone()).ok());
        Ok((false, token, user))
    }

    pub async fn verify_email(&self, base_url: &str, email: &str, code: &str) -> Result<(String, LinkUserModel)> {
        let v = self
            .req_json(
                reqwest::Method::POST,
                base_url,
                "/api/v1/auth/verify-email",
                None,
                None,
                Some(json!({ "email": email, "code": code })),
            )
            .await?;
        let token = v.get("token").and_then(Value::as_str).unwrap_or("").to_string();
        let user: LinkUserModel = serde_json::from_value(v.get("user").cloned().unwrap_or(json!({})))?;
        Ok((token, user))
    }

    pub async fn me(&self, base_url: &str, token: &str) -> Result<LinkUserModel> {
        let v = self
            .req_json(reqwest::Method::GET, base_url, "/api/v1/auth/me", Some(token), None, None)
            .await?;
        let user_val = v.get("user").cloned().unwrap_or(v);
        Ok(serde_json::from_value(user_val)?)
    }

    pub async fn logout(&self, base_url: &str, token: &str) {
        let _ = self
            .req_json(reqwest::Method::POST, base_url, "/api/v1/auth/logout", Some(token), None, None)
            .await;
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn register_device(
        &self,
        base_url: &str,
        token: &str,
        device_id: &str,
        name: &str,
        platform: &str,
        public_key: &str,
        allow_direct_input: bool,
    ) -> Result<LinkDeviceModel> {
        let v = self
            .req_json(
                reqwest::Method::POST,
                base_url,
                "/api/v1/devices/register",
                Some(token),
                None,
                Some(json!({
                    "deviceId": device_id,
                    "name": name,
                    "platform": platform,
                    "publicKey": public_key,
                    "allowDirectInput": allow_direct_input,
                })),
            )
            .await?;
        Ok(serde_json::from_value(v.get("device").cloned().unwrap_or(json!({})))?)
    }

    pub async fn list_devices(&self, base_url: &str, token: &str) -> Result<Vec<LinkDeviceModel>> {
        let v = self
            .req_json(reqwest::Method::GET, base_url, "/api/v1/devices", Some(token), None, None)
            .await?;
        let list = v.get("devices").cloned().unwrap_or(json!([]));
        Ok(serde_json::from_value(list).unwrap_or_default())
    }

    pub async fn update_device(
        &self,
        base_url: &str,
        token: &str,
        device_id: &str,
        name: Option<&str>,
        allow_direct_input: Option<bool>,
    ) -> Result<()> {
        let mut body = serde_json::Map::new();
        if let Some(n) = name {
            body.insert("name".into(), json!(n));
        }
        if let Some(a) = allow_direct_input {
            body.insert("allowDirectInput".into(), json!(a));
        }
        let _ = self
            .req_json(
                reqwest::Method::PATCH,
                base_url,
                &format!("/api/v1/devices/{device_id}"),
                Some(token),
                None,
                Some(Value::Object(body)),
            )
            .await?;
        Ok(())
    }

    pub async fn delete_device(&self, base_url: &str, token: &str, device_id: &str) -> Result<()> {
        let _ = self
            .req_json(
                reqwest::Method::DELETE,
                base_url,
                &format!("/api/v1/devices/{device_id}"),
                Some(token),
                None,
                None,
            )
            .await?;
        Ok(())
    }

    pub async fn create_device_session(
        &self,
        base_url: &str,
        token: &str,
        target_device_id: &str,
        source_device_id: &str,
    ) -> Result<(String, String, String, String)> {
        let v = self
            .req_json(
                reqwest::Method::POST,
                base_url,
                "/api/v1/sessions/device",
                Some(token),
                None,
                Some(json!({
                    "targetDeviceId": target_device_id,
                    "sourceDeviceId": source_device_id,
                    "scopes": ["type", "text", "media", "mouse"],
                })),
            )
            .await?;
        let sid = v.get("sessionId").and_then(Value::as_str).unwrap_or("").to_string();
        let client_tok = v.get("clientToken").and_then(Value::as_str).unwrap_or("").to_string();
        let host_name = v.get("hostName").and_then(Value::as_str).unwrap_or("Device").to_string();
        let host_pub = v.get("hostPublicKey").and_then(Value::as_str).unwrap_or("").to_string();
        if sid.is_empty() || client_tok.is_empty() {
            bail!("Invalid device session response");
        }
        Ok((sid, client_tok, host_name, host_pub))
    }

    pub async fn revoke_session(&self, base_url: &str, token: &str, session_id: &str) {
        let _ = self
            .req_json(
                reqwest::Method::POST,
                base_url,
                &format!("/api/v1/sessions/{session_id}/revoke"),
                Some(token),
                None,
                None,
            )
            .await;
    }
}

pub enum LinkEvent {
    StateChanged(LinkStateSnapshot),
    IncomingDongleFallbackKeystrokes {
        keystrokes: Vec<(u8, u8)>,
        delay_ms: u8,
        reply: oneshot::Sender<(u8, String)>,
    },
    IncomingDongleFallbackConsumer {
        usage_id: u16,
        reply: oneshot::Sender<(u8, String)>,
    },
    IncomingDongleFallbackMouse {
        buttons: u8,
        dx: i8,
        dy: i8,
        wheel: i8,
        pan: i8,
        reply: oneshot::Sender<(u8, String)>,
    },
}

struct ActiveSessionHandle {
    session_id: String,
    target_device_id: Option<String>,
    role: LinkRole,
    e2ee: Arc<Mutex<LinkE2eeSession>>,
    ws_tx: mpsc::UnboundedSender<String>,
    pending_acks: Arc<Mutex<HashMap<u64, oneshot::Sender<(u8, String)>>>>,
    capabilities: Option<LinkCapabilitiesModel>,
}

pub struct LinkRuntime {
    pub api: LinkApiClient,
    pub identity: LinkIdentity,
    server_url: String,
    device_id: String,
    device_name: String,
    allow_direct_input: bool,
    auth_token: Option<String>,
    state: LinkStateSnapshot,
    os_input: Arc<LocalInputEngine>,
    event_tx: mpsc::UnboundedSender<LinkEvent>,
    inbox_tx: Option<mpsc::UnboundedSender<String>>,
    inbox_task: Option<tokio::task::JoinHandle<()>>,
    session_task: Option<tokio::task::JoinHandle<()>>,
    pub inbox_signal_rx: Option<mpsc::UnboundedReceiver<InboxSignal>>,
    pub session_signal_rx: Option<mpsc::UnboundedReceiver<SessionSignal>>,
    active_session: Option<ActiveSessionHandle>,
    dongle_present: bool,
    dongle_name: String,
    default_layout: String,
}

impl LinkRuntime {
    pub fn new(
        storage: &AppStorage,
        server_url: String,
        device_id: String,
        device_name: String,
        allow_direct_input: bool,
        os_input: Arc<LocalInputEngine>,
        event_tx: mpsc::UnboundedSender<LinkEvent>,
    ) -> Self {
        let identity = LinkIdentity::load_or_create(storage);
        let state = LinkStateSnapshot {
            identity_fingerprint: identity.short_fingerprint(),
            ..Default::default()
        };
        Self {
            api: LinkApiClient::new(),
            identity,
            server_url: normalize_base_url(&server_url),
            device_id,
            device_name,
            allow_direct_input,
            auth_token: None,
            state,
            os_input,
            event_tx,
            inbox_tx: None,
            inbox_task: None,
            session_task: None,
            inbox_signal_rx: None,
            session_signal_rx: None,
            active_session: None,
            dongle_present: false,
            dongle_name: String::new(),
            default_layout: "us".to_string(),
        }
    }

    pub fn snapshot(&self) -> LinkStateSnapshot {
        self.state.clone()
    }

    fn emit_state(&self) {
        let _ = self.event_tx.send(LinkEvent::StateChanged(self.state.clone()));
    }

    pub fn update_dongle_status(&mut self, present: bool, name: String, default_layout: String) {
        let changed = self.dongle_present != present
            || self.dongle_name != name
            || self.default_layout != default_layout;
        self.dongle_present = present;
        self.dongle_name = name;
        self.default_layout = default_layout;
        if changed {
            self.send_presence();
        }
    }

    pub fn send_presence(&self) {
        let Some(tx) = &self.inbox_tx else { return };
        let st = self.os_input.check_status();
        let direct_ready = self.allow_direct_input && st.permission == crate::os_input::PermissionState::Granted;
        let payload = json!({
            "t": "presence",
            "hosting": self.dongle_present,
            "dongleName": if self.dongle_present { Some(&self.dongle_name) } else { None },
            "directInputReady": direct_ready,
        });
        let _ = tx.send(payload.to_string());
    }

    pub fn has_saved_token(storage: &AppStorage) -> bool {
        storage
            .get_secret("link_auth_token_v1")
            .map(|s| !s.trim().is_empty())
            .unwrap_or(false)
    }

    pub async fn pause(&mut self) {
        self.stop_inbox();
        self.disconnect_session().await;
        self.state.inbox_connected = false;
        self.emit_state();
    }

    pub async fn reload_from_storage(
        &mut self,
        storage: &AppStorage,
        server_url: String,
        device_id: String,
        device_name: String,
        allow_direct_input: bool,
    ) -> bool {
        self.server_url = normalize_base_url(&server_url);
        self.device_id = device_id;
        self.device_name = device_name;
        self.allow_direct_input = allow_direct_input;
        self.identity = LinkIdentity::load_or_create(storage);
        self.state.identity_fingerprint = self.identity.short_fingerprint();
        self.auth_token = None;
        self.state.signed_in = false;
        self.state.inbox_connected = false;
        self.emit_state();
        self.restore_token(storage).await
    }

    pub async fn restore_token(&mut self, storage: &AppStorage) -> bool {
        let Some(tok) = storage.get_secret("link_auth_token_v1") else {
            return true;
        };
        if tok.trim().is_empty() {
            return true;
        }
        match self.api.me(&self.server_url, &tok).await {
            Ok(user) => {
                self.auth_token = Some(tok);
                self.state.signed_in = true;
                self.state.user = Some(user);
                self.state.last_error = None;
                self.register_and_refresh().await;
                self.emit_state();
                true
            }
            Err(e) => {
                if e.to_string().contains("401") || e.to_string().contains("Unauthorized") {
                    storage.delete_secret("link_auth_token_v1");
                    true
                } else {
                    tracing::debug!("GHOST Link token restore deferred (offline/network): {e}");
                    false
                }
            }
        }
    }

    pub async fn login(
        &mut self,
        storage: &AppStorage,
        server_url: String,
        email: String,
        password: String,
    ) -> Result<()> {
        self.server_url = normalize_base_url(&server_url);
        self.state.busy = true;
        self.state.last_error = None;
        self.emit_state();
        let res = self
            .api
            .login(&self.server_url, email.trim(), &password, &self.identity.public_key_b64())
            .await;
        self.state.busy = false;
        match res {
            Ok((tok, user)) => {
                let _ = storage.set_secret("link_auth_token_v1", &tok);
                self.auth_token = Some(tok);
                self.state.signed_in = true;
                self.state.user = Some(user);
                self.state.pending_verification_email = None;
                self.register_and_refresh().await;
                self.emit_state();
                Ok(())
            }
            Err(e) => {
                self.state.last_error = Some(e.to_string());
                self.emit_state();
                Err(e)
            }
        }
    }

    pub async fn register(
        &mut self,
        storage: &AppStorage,
        server_url: String,
        access_key: String,
        name: String,
        email: String,
        password: String,
    ) -> Result<()> {
        self.server_url = normalize_base_url(&server_url);
        let eff_key = effective_access_key(&self.server_url, &access_key);
        self.state.busy = true;
        self.state.last_error = None;
        self.emit_state();
        let res = self
            .api
            .register(
                &self.server_url,
                name.trim(),
                email.trim(),
                &password,
                &self.identity.public_key_b64(),
                &eff_key,
            )
            .await;
        self.state.busy = false;
        match res {
            Ok((needs_verify, tok_opt, user_opt)) => {
                if needs_verify {
                    self.state.pending_verification_email = Some(email.trim().to_string());
                } else if let (Some(tok), Some(user)) = (tok_opt, user_opt) {
                    let _ = storage.set_secret("link_auth_token_v1", &tok);
                    self.auth_token = Some(tok);
                    self.state.signed_in = true;
                    self.state.user = Some(user);
                    self.state.pending_verification_email = None;
                    self.register_and_refresh().await;
                }
                self.emit_state();
                Ok(())
            }
            Err(e) => {
                self.state.last_error = Some(e.to_string());
                self.emit_state();
                Err(e)
            }
        }
    }

    pub async fn verify_email(&mut self, storage: &AppStorage, code: String) -> Result<()> {
        let Some(email) = self.state.pending_verification_email.clone() else {
            bail!("No pending email verification");
        };
        self.state.busy = true;
        self.emit_state();
        let res = self.api.verify_email(&self.server_url, &email, code.trim()).await;
        self.state.busy = false;
        match res {
            Ok((tok, user)) => {
                let _ = storage.set_secret("link_auth_token_v1", &tok);
                self.auth_token = Some(tok);
                self.state.signed_in = true;
                self.state.user = Some(user);
                self.state.pending_verification_email = None;
                self.register_and_refresh().await;
                self.emit_state();
                Ok(())
            }
            Err(e) => {
                self.state.last_error = Some(e.to_string());
                self.emit_state();
                Err(e)
            }
        }
    }

    pub async fn logout(&mut self, storage: &AppStorage) {
        if let Some(tok) = self.auth_token.take() {
            self.api.logout(&self.server_url, &tok).await;
        }
        storage.delete_secret("link_auth_token_v1");
        self.stop_inbox();
        self.disconnect_session().await;
        self.state.signed_in = false;
        self.state.inbox_connected = false;
        self.state.user = None;
        self.state.my_devices.clear();
        self.state.pending_verification_email = None;
        self.state.last_error = None;
        self.emit_state();
    }

    async fn register_and_refresh(&mut self) {
        let Some(tok) = self.auth_token.clone() else {
            return;
        };
        let _ = self
            .api
            .register_device(
                &self.server_url,
                &tok,
                &self.device_id,
                &self.device_name,
                LocalInputEngine::current_platform(),
                &self.identity.public_key_b64(),
                self.allow_direct_input,
            )
            .await;
        let _ = self.refresh_devices().await;
        self.start_inbox_loop();
    }

    pub async fn refresh_devices(&mut self) -> Result<()> {
        let Some(tok) = self.auth_token.clone() else {
            return Ok(());
        };
        let devices = self.api.list_devices(&self.server_url, &tok).await?;
        self.state.my_devices = devices;
        self.emit_state();
        Ok(())
    }

    pub async fn set_allow_direct_input(&mut self, enabled: bool) {
        self.allow_direct_input = enabled;
        self.send_presence();
        if let Some(tok) = self.auth_token.clone() {
            let _ = self
                .api
                .update_device(&self.server_url, &tok, &self.device_id, None, Some(enabled))
                .await;
        }
    }

    pub async fn rename_device(&mut self, device_id: String, name: String) -> Result<()> {
        let trimmed = name.trim().to_string();
        if trimmed.is_empty() {
            return Ok(());
        }
        if device_id == self.device_id {
            self.device_name = trimmed.clone();
        }
        if let Some(tok) = self.auth_token.clone() {
            self.api
                .update_device(&self.server_url, &tok, &device_id, Some(&trimmed), None)
                .await?;
            let _ = self.refresh_devices().await;
        }
        Ok(())
    }

    pub async fn delete_device(&mut self, device_id: String) -> Result<()> {
        if let Some(tok) = self.auth_token.clone() {
            self.api.delete_device(&self.server_url, &tok, &device_id).await?;
            let _ = self.refresh_devices().await;
        }
        Ok(())
    }

    fn stop_inbox(&mut self) {
        self.inbox_tx = None;
        self.inbox_signal_rx = None;
        if let Some(h) = self.inbox_task.take() {
            h.abort();
        }
    }

    fn start_inbox_loop(&mut self) {
        self.stop_inbox();
        let Some(tok) = self.auth_token.clone() else {
            return;
        };
        let (tx, mut rx) = mpsc::unbounded_channel::<String>();
        self.inbox_tx = Some(tx.clone());

        let ws_url = format!(
            "{}/ws/inbox?token={}&v={}&deviceId={}",
            http_to_ws_base(&self.server_url),
            tok,
            env!("CARGO_PKG_VERSION"),
            self.device_id
        );
        let self_event_tx = self.event_tx.clone();
        let inbox_sender_for_events = tx;

        // Spawn persistent WS reader/writer bridged back to backend via a small internal channel
        let (raw_in_tx, raw_in_rx) = mpsc::unbounded_channel::<InboxSignal>();
        let handle = tokio::spawn(async move {
            loop {
                match tokio_tungstenite::connect_async(&ws_url).await {
                    Ok((ws_stream, _)) => {
                        let _ = raw_in_tx.send(InboxSignal::Connected);
                        let (mut sink, mut stream) = ws_stream.split();
                        loop {
                            tokio::select! {
                                Some(out) = rx.recv() => {
                                    if sink.send(Message::Text(out.into())).await.is_err() {
                                        break;
                                    }
                                }
                                msg = stream.next() => {
                                    match msg {
                                        Some(Ok(Message::Text(t))) => {
                                            let _ = raw_in_tx.send(InboxSignal::Text(t.to_string()));
                                        }
                                        Some(Ok(Message::Ping(p))) => {
                                            let _ = sink.send(Message::Pong(p)).await;
                                        }
                                        Some(Ok(Message::Close(_))) | None | Some(Err(_)) => break,
                                        _ => {}
                                    }
                                }
                            }
                        }
                    }
                    Err(_) => {}
                }
                let _ = raw_in_tx.send(InboxSignal::Disconnected);
                let _ = &self_event_tx;
                let _ = &inbox_sender_for_events;
                tokio::time::sleep(Duration::from_secs(6)).await;
            }
        });
        self.inbox_task = Some(handle);
        self.inbox_signal_rx = Some(raw_in_rx);
    }

    pub async fn connect_own_device(&mut self, device_id: &str) -> Result<()> {
        if let Some(active) = &self.active_session {
            if active.role == LinkRole::Client
                && active.target_device_id.as_deref() == Some(device_id)
                && active.e2ee.lock().await.is_ready()
            {
                return Ok(());
            }
        }
        let tok = self
            .auth_token
            .clone()
            .ok_or_else(|| anyhow!("Sign in to GHOST Link first"))?;
        let target = self
            .state
            .my_devices
            .iter()
            .find(|d| d.id == device_id)
            .cloned()
            .ok_or_else(|| anyhow!("Target device not found"))?;

        self.disconnect_session().await;
        let (sid, client_tok, host_name, host_pub) = self
            .api
            .create_device_session(&self.server_url, &tok, &target.id, &self.device_id)
            .await?;

        let expected = if !target.public_key.is_empty() {
            target.public_key
        } else {
            host_pub
        };
        let (ready_tx, ready_rx) = oneshot::channel();
        self.spawn_session_task(
            sid,
            client_tok,
            LinkRole::Client,
            host_name,
            Some(target.id),
            Some(expected),
            Some(ready_tx),
        )
        .await?;

        tokio::time::timeout(Duration::from_secs(10), ready_rx)
            .await
            .map_err(|_| anyhow!("Timed out waiting for {} to respond", target.name))?
            .map_err(|_| anyhow!("Session closed during handshake"))??;
        Ok(())
    }

    pub async fn accept_incoming_device_session(
        &mut self,
        session_id: String,
        host_token: String,
        source_device_id: Option<String>,
        source_name: String,
        source_pub_key: String,
    ) -> Result<()> {
        let mut trusted = self.state.my_devices.iter().any(|d| d.public_key == source_pub_key);
        if !trusted {
            let _ = self.refresh_devices().await;
            trusted = self.state.my_devices.iter().any(|d| d.public_key == source_pub_key);
        }
        if !trusted {
            bail!("Rejected untrusted device session request");
        }
        self.disconnect_session().await;
        self.spawn_session_task(
            session_id,
            host_token,
            LinkRole::Host,
            source_name,
            source_device_id,
            Some(source_pub_key),
            None,
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    async fn spawn_session_task(
        &mut self,
        session_id: String,
        token: String,
        role: LinkRole,
        peer_name: String,
        target_device_id: Option<String>,
        expected_peer_pub: Option<String>,
        ready_tx: Option<oneshot::Sender<Result<()>>>,
    ) -> Result<()> {
        let e2ee = Arc::new(Mutex::new(LinkE2eeSession::create(
            session_id.clone(),
            role,
            self.identity.clone(),
        )));
        let (ws_tx, mut ws_rx) = mpsc::unbounded_channel::<String>();
        let pending_acks: Arc<Mutex<HashMap<u64, oneshot::Sender<(u8, String)>>>> =
            Arc::new(Mutex::new(HashMap::new()));

        let ws_url = format!(
            "{}/ws/session/{}?token={}&role={}",
            http_to_ws_base(&self.server_url),
            session_id,
            token,
            role.as_str()
        );
        let (ws_stream, _) = tokio_tungstenite::connect_async(&ws_url)
            .await
            .context("Failed to connect session WebSocket")?;

        let hello = e2ee.lock().await.build_hello_envelope();
        let _ = ws_tx.send(hello.to_string());

        self.active_session = Some(ActiveSessionHandle {
            session_id: session_id.clone(),
            target_device_id: target_device_id.clone(),
            role,
            e2ee: Arc::clone(&e2ee),
            ws_tx: ws_tx.clone(),
            pending_acks: Arc::clone(&pending_acks),
            capabilities: None,
        });
        self.state.active_session = Some(LinkActiveSessionModel {
            session_id: session_id.clone(),
            role: role.as_str().to_string(),
            peer_name: peer_name.clone(),
            target_device_id,
            sas: None,
            connected: false,
            capabilities: None,
            packets_handled: 0,
        });
        self.emit_state();

        let os_input = Arc::clone(&self.os_input);
        let event_tx = self.event_tx.clone();
        let allow_direct = self.allow_direct_input;
        let dongle_present = self.dongle_present;
        let dongle_name = self.dongle_name.clone();
        let default_layout = self.default_layout.clone();
        let ws_tx_loop = ws_tx.clone();
        let mut ready_sender = ready_tx;
        let (sess_sig_tx, sess_sig_rx) = mpsc::unbounded_channel::<SessionSignal>();
        self.session_signal_rx = Some(sess_sig_rx);

        let task = tokio::spawn(async move {
            let (mut sink, mut stream) = ws_stream.split();
            let mut packets_handled = 0u64;
            loop {
                tokio::select! {
                    Some(out) = ws_rx.recv() => {
                        if sink.send(Message::Text(out.into())).await.is_err() {
                            break;
                        }
                    }
                    msg = stream.next() => {
                        let text = match msg {
                            Some(Ok(Message::Text(t))) => t.to_string(),
                            Some(Ok(Message::Ping(p))) => {
                                let _ = sink.send(Message::Pong(p)).await;
                                continue;
                            }
                            Some(Ok(Message::Close(_))) | None | Some(Err(_)) => break,
                            _ => continue,
                        };
                        let Ok(val) = serde_json::from_str::<Value>(&text) else {
                            continue;
                        };
                        match val.get("t").and_then(Value::as_str).unwrap_or("") {
                            "e2ee_hello" => {
                                let sas_res = e2ee.lock().await.process_peer_hello(&val, expected_peer_pub.as_deref());
                                match sas_res {
                                    Ok(sas) => {
                                        let _ = sess_sig_tx.send(SessionSignal::Connected { sas });
                                        if role == LinkRole::Host {
                                            let st = os_input.check_status();
                                            let direct_ready = allow_direct && st.permission == crate::os_input::PermissionState::Granted;
                                            let caps = LinkCapabilitiesModel {
                                                v: 2,
                                                scopes: vec!["type".into(), "text".into(), "media".into(), "mouse".into()],
                                                dongle_name: if dongle_present { dongle_name.clone() } else { String::new() },
                                                usb_ready: dongle_present,
                                                default_layout: default_layout.clone(),
                                                direct_input_ready: direct_ready,
                                                platform: st.platform.clone(),
                                                supports_text: direct_ready || dongle_present,
                                                supports_media: direct_ready || dongle_present,
                                                supports_mouse: direct_ready || dongle_present,
                                                permission_note: if !allow_direct {
                                                    Some("Direct input is disabled on this PC".into())
                                                } else if st.permission == crate::os_input::PermissionState::Locked {
                                                    Some(st.detail.clone())
                                                } else {
                                                    None
                                                },
                                            };
                                            if let Ok(payload) = serde_json::to_vec(&caps) {
                                                if let Ok((_, env)) = e2ee.lock().await.encrypt_envelope(MSG_CAPABILITIES, &payload) {
                                                    let _ = ws_tx_loop.send(env.to_string());
                                                }
                                            }
                                        }
                                        if let Some(tx) = ready_sender.take() {
                                            let _ = tx.send(Ok(()));
                                        }
                                    }
                                    Err(e) => {
                                        if let Some(tx) = ready_sender.take() {
                                            let _ = tx.send(Err(e));
                                        }
                                        break;
                                    }
                                }
                            }
                            "e2ee_frame" => {
                                let dec = e2ee.lock().await.decrypt_envelope(&val);
                                let Ok((msg_type, counter, mut payload)) = dec else {
                                    continue;
                                };
                                if role == LinkRole::Client {
                                    match msg_type {
                                        MSG_CAPABILITIES => {
                                            if let Ok(caps) = serde_json::from_slice::<LinkCapabilitiesModel>(&payload) {
                                                let _ = sess_sig_tx.send(SessionSignal::Capabilities(caps));
                                            }
                                        }
                                        MSG_ACK => {
                                            if let Ok((req_cnt, status, detail)) = decode_ack(&payload) {
                                                if let Some(tx) = pending_acks.lock().await.remove(&req_cnt) {
                                                    let _ = tx.send((status, detail));
                                                }
                                            }
                                        }
                                        MSG_CLOSE => break,
                                        _ => {}
                                    }
                                } else {
                                    let (ack_status, ack_detail) = match msg_type {
                                        MSG_TYPE_TEXT => {
                                            match decode_type_text(&payload) {
                                                Ok((txt, enter, delay)) => {
                                                    let st = os_input.check_status();
                                                    if !allow_direct {
                                                        (ACK_DIRECT_INPUT_DISABLED, "Direct input disabled on PC".to_string())
                                                    } else if st.permission == crate::os_input::PermissionState::Locked {
                                                        (ACK_PERMISSION_REQUIRED, st.detail)
                                                    } else {
                                                        match os_input.type_text(&txt, &default_layout, enter, delay) {
                                                            Ok(()) => (ACK_OK, "Typed on PC".to_string()),
                                                            Err(crate::os_input::LocalInputError::PermissionRequired(m)) => (ACK_PERMISSION_REQUIRED, m),
                                                            Err(e) => (ACK_ERROR, e.to_string()),
                                                        }
                                                    }
                                                }
                                                Err(e) => (ACK_ERROR, e.to_string()),
                                            }
                                        }
                                        MSG_TYPE_KEYSTROKES => {
                                            match decode_type_keystrokes(&payload) {
                                                Ok((delay, ks)) => {
                                                    let st = os_input.check_status();
                                                    if allow_direct && st.permission == crate::os_input::PermissionState::Granted {
                                                        match os_input.type_keystrokes(&ks, delay) {
                                                            Ok(()) => (ACK_OK, "Typed on PC".to_string()),
                                                            Err(e) => (ACK_ERROR, e.to_string()),
                                                        }
                                                    } else if dongle_present {
                                                        let (rtx, rrx) = oneshot::channel();
                                                        let _ = event_tx.send(LinkEvent::IncomingDongleFallbackKeystrokes {
                                                            keystrokes: ks,
                                                            delay_ms: delay,
                                                            reply: rtx,
                                                        });
                                                        rrx.await.unwrap_or((ACK_ERROR, "Dongle unavailable".into()))
                                                    } else if !allow_direct {
                                                        (ACK_DIRECT_INPUT_DISABLED, "Direct input disabled on PC".into())
                                                    } else {
                                                        (ACK_PERMISSION_REQUIRED, st.detail)
                                                    }
                                                }
                                                Err(e) => (ACK_ERROR, e.to_string()),
                                            }
                                        }
                                        MSG_CONSUMER_KEY => {
                                            match decode_consumer_key(&payload) {
                                                Ok(usage) => {
                                                    let st = os_input.check_status();
                                                    if allow_direct && st.permission == crate::os_input::PermissionState::Granted {
                                                        match os_input.send_consumer_key(usage) {
                                                            Ok(()) => (ACK_OK, "Media key sent".to_string()),
                                                            Err(e) => (ACK_ERROR, e.to_string()),
                                                        }
                                                    } else if dongle_present {
                                                        let (rtx, rrx) = oneshot::channel();
                                                        let _ = event_tx.send(LinkEvent::IncomingDongleFallbackConsumer {
                                                            usage_id: usage,
                                                            reply: rtx,
                                                        });
                                                        rrx.await.unwrap_or((ACK_ERROR, "Dongle unavailable".into()))
                                                    } else {
                                                        (ACK_PERMISSION_REQUIRED, st.detail)
                                                    }
                                                }
                                                Err(e) => (ACK_ERROR, e.to_string()),
                                            }
                                        }
                                        MSG_MOUSE_REPORT => {
                                            match decode_mouse_report(&payload) {
                                                Ok((btn, dx, dy, wheel, pan)) => {
                                                    let st = os_input.check_status();
                                                    if allow_direct && st.permission == crate::os_input::PermissionState::Granted {
                                                        match os_input.send_mouse_report(btn, dx, dy, wheel, pan) {
                                                            Ok(()) => (ACK_OK, "ok".into()),
                                                            Err(e) => (ACK_ERROR, e.to_string()),
                                                        }
                                                    } else if dongle_present {
                                                        let (rtx, rrx) = oneshot::channel();
                                                        let _ = event_tx.send(LinkEvent::IncomingDongleFallbackMouse {
                                                            buttons: btn,
                                                            dx,
                                                            dy,
                                                            wheel,
                                                            pan,
                                                            reply: rtx,
                                                        });
                                                        rrx.await.unwrap_or((ACK_ERROR, "Dongle unavailable".into()))
                                                    } else {
                                                        (ACK_PERMISSION_REQUIRED, st.detail)
                                                    }
                                                }
                                                Err(e) => (ACK_ERROR, e.to_string()),
                                            }
                                        }
                                        MSG_PING => (ACK_OK, "pong".into()),
                                        MSG_ABORT_TYPING => (ACK_OK, "Aborted".into()),
                                        MSG_CLOSE => break,
                                        _ => (ACK_DENIED, "Unsupported command".into()),
                                    };
                                    if ack_status == ACK_OK {
                                        packets_handled += 1;
                                        let _ = sess_sig_tx.send(SessionSignal::PacketsHandled(packets_handled));
                                    }
                                    let ack_payload = encode_ack(counter, ack_status, &ack_detail);
                                    if let Ok((_, env)) = e2ee.lock().await.encrypt_envelope(MSG_ACK, &ack_payload) {
                                        let _ = ws_tx_loop.send(env.to_string());
                                    }
                                }
                                payload.zeroize();
                            }
                            "peer_left" | "session_revoked" => break,
                            _ => {}
                        }
                    }
                }
            }
            if let Some(tx) = ready_sender.take() {
                let _ = tx.send(Err(anyhow!("Session closed")));
            }
            let _ = sess_sig_tx.send(SessionSignal::Closed);
        });
        self.session_task = Some(task);
        Ok(())
    }

    pub async fn send_remote_text(
        &mut self,
        text: &str,
        press_enter: bool,
        delay_ms: u8,
    ) -> Result<(u8, String)> {
        let mut payload = encode_type_text(text, press_enter, delay_ms)?;
        let res = self.send_and_wait_ack(MSG_TYPE_TEXT, &payload).await;
        payload.zeroize();
        res
    }

    pub async fn send_remote_keystrokes(
        &mut self,
        keystrokes: &[(u8, u8)],
        delay_ms: u8,
    ) -> Result<(u8, String)> {
        let mut payload = encode_type_keystrokes(keystrokes, delay_ms)?;
        let res = self.send_and_wait_ack(MSG_TYPE_KEYSTROKES, &payload).await;
        payload.zeroize();
        res
    }

    pub async fn send_remote_consumer_key(&mut self, usage_id: u16) -> Result<(u8, String)> {
        let payload = encode_consumer_key(usage_id);
        self.send_and_wait_ack(MSG_CONSUMER_KEY, &payload).await
    }

    async fn send_and_wait_ack(&mut self, msg_type: u8, payload: &[u8]) -> Result<(u8, String)> {
        let active = self
            .active_session
            .as_ref()
            .ok_or_else(|| anyhow!("No active GHOST Link session"))?;
        let (counter, env) = active.e2ee.lock().await.encrypt_envelope(msg_type, payload)?;
        let (tx, rx) = oneshot::channel();
        active.pending_acks.lock().await.insert(counter, tx);
        active
            .ws_tx
            .send(env.to_string())
            .map_err(|_| anyhow!("Session WebSocket closed"))?;
        tokio::time::timeout(Duration::from_secs(12), rx)
            .await
            .map_err(|_| anyhow!("Timed out waiting for remote ACK"))?
            .map_err(|_| anyhow!("Session closed waiting for ACK"))
    }

    pub async fn disconnect_session(&mut self) {
        if let Some(active) = self.active_session.take() {
            if let Ok((_, env)) = active.e2ee.lock().await.encrypt_envelope(MSG_CLOSE, &[]) {
                let _ = active.ws_tx.send(env.to_string());
            }
            if let Some(tok) = self.auth_token.as_deref() {
                self.api.revoke_session(&self.server_url, tok, &active.session_id).await;
            }
        }
        if let Some(h) = self.session_task.take() {
            h.abort();
        }
        self.session_signal_rx = None;
        self.state.active_session = None;
        self.emit_state();
    }

    pub fn active_capabilities(&self) -> Option<&LinkCapabilitiesModel> {
        self.active_session.as_ref().and_then(|s| s.capabilities.as_ref())
    }

    pub async fn process_inbox_signal(&mut self, sig: InboxSignal) {
        match sig {
            InboxSignal::Connected => {
                self.state.inbox_connected = true;
                self.send_presence();
                self.emit_state();
            }
            InboxSignal::Disconnected => {
                self.state.inbox_connected = false;
                self.emit_state();
            }
            InboxSignal::Text(raw) => {
                let Ok(v) = serde_json::from_str::<Value>(&raw) else {
                    return;
                };
                match v.get("t").and_then(Value::as_str).unwrap_or("") {
                    "devices_changed" => {
                        let _ = self.refresh_devices().await;
                    }
                    "device_presence_update" => {
                        let dev_id = v.get("deviceId").and_then(Value::as_str).unwrap_or("");
                        let online = v.get("online").and_then(Value::as_bool).unwrap_or(false);
                        let hosting = v.get("hosting").and_then(Value::as_bool).unwrap_or(false);
                        let dongle_name = v.get("dongleName").and_then(Value::as_str).map(str::to_string);
                        let direct_ready = v.get("directInputReady").and_then(Value::as_bool).unwrap_or(false);
                        let mut changed = false;
                        for d in &mut self.state.my_devices {
                            if d.id == dev_id {
                                d.online = online;
                                d.hosting = hosting;
                                d.dongle_name = if hosting { dongle_name.clone() } else { None };
                                d.direct_input_ready = direct_ready;
                                changed = true;
                            }
                        }
                        if changed {
                            self.emit_state();
                        }
                    }
                    "device_session_incoming" => {
                        let sid = v.get("sessionId").and_then(Value::as_str).unwrap_or("").to_string();
                        let htok = v.get("hostToken").and_then(Value::as_str).unwrap_or("").to_string();
                        let target_id = v.get("targetDeviceId").and_then(Value::as_str).unwrap_or("");
                        if !target_id.is_empty() && target_id != self.device_id {
                            return;
                        }
                        let src_id = v.get("sourceDeviceId").and_then(Value::as_str).map(str::to_string);
                        let src_name = v.get("sourceName").and_then(Value::as_str).unwrap_or("My Device").to_string();
                        let src_pk = v.get("sourcePublicKey").and_then(Value::as_str).unwrap_or("").to_string();
                        if !sid.is_empty() && !htok.is_empty() && !src_pk.is_empty() {
                            if let Err(e) = self.accept_incoming_device_session(sid, htok, src_id, src_name, src_pk).await {
                                self.state.last_error = Some(e.to_string());
                                self.emit_state();
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
    }

    pub fn process_session_signal(&mut self, sig: SessionSignal) {
        match sig {
            SessionSignal::Connected { sas } => {
                if let Some(s) = &mut self.state.active_session {
                    s.connected = true;
                    s.sas = Some(sas);
                }
                self.emit_state();
            }
            SessionSignal::Capabilities(caps) => {
                if let Some(h) = &mut self.active_session {
                    h.capabilities = Some(caps.clone());
                }
                if let Some(s) = &mut self.state.active_session {
                    s.capabilities = Some(caps);
                }
                self.emit_state();
            }
            SessionSignal::PacketsHandled(count) => {
                if let Some(s) = &mut self.state.active_session {
                    s.packets_handled = count;
                }
                self.emit_state();
            }
            SessionSignal::Closed => {
                self.active_session = None;
                self.session_task = None;
                self.session_signal_rx = None;
                self.state.active_session = None;
                self.emit_state();
            }
        }
    }
}

pub enum InboxSignal {
    Connected,
    Disconnected,
    Text(String),
}

pub enum SessionSignal {
    Connected { sas: String },
    Capabilities(LinkCapabilitiesModel),
    PacketsHandled(u64),
    Closed,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn e2ee_handshake_sas_and_bidirectional_frames() {
        let host_id = LinkIdentity::from_seed([1u8; 32]);
        let client_id = LinkIdentity::from_seed([2u8; 32]);

        let mut host = LinkE2eeSession::create("sess-123".into(), LinkRole::Host, host_id.clone());
        let mut client = LinkE2eeSession::create("sess-123".into(), LinkRole::Client, client_id.clone());

        let h_hello = host.build_hello_envelope();
        let c_hello = client.build_hello_envelope();

        let h_sas = host.process_peer_hello(&c_hello, Some(&client_id.public_key_b64())).unwrap();
        let c_sas = client.process_peer_hello(&h_hello, Some(&host_id.public_key_b64())).unwrap();
        assert_eq!(h_sas, c_sas);
        assert_eq!(h_sas.len(), 6);

        let payload = encode_type_text("Ahoj světe!", true, 12).unwrap();
        let (_, env) = client.encrypt_envelope(MSG_TYPE_TEXT, &payload).unwrap();
        let (mt, cnt, dec) = host.decrypt_envelope(&env).unwrap();
        assert_eq!(mt, MSG_TYPE_TEXT);
        assert_eq!(cnt, 1);
        assert_eq!(decode_type_text(&dec).unwrap(), ("Ahoj světe!".into(), true, 12));

        // Replay must fail
        assert!(host.decrypt_envelope(&env).is_err());

        // Host -> Client ACK
        let ack = encode_ack(cnt, ACK_OK, "Typed on PC");
        let (_, ack_env) = host.encrypt_envelope(MSG_ACK, &ack).unwrap();
        let (mt2, _, dec2) = client.decrypt_envelope(&ack_env).unwrap();
        assert_eq!(mt2, MSG_ACK);
        assert_eq!(decode_ack(&dec2).unwrap(), (1, ACK_OK, "Typed on PC".into()));
    }

    #[test]
    fn binary_payload_roundtrips() {
        let ks = vec![(0x02, 0x04), (0x00, 0x28)];
        let enc_ks = encode_type_keystrokes(&ks, 15).unwrap();
        assert_eq!(decode_type_keystrokes(&enc_ks).unwrap(), (15, ks));

        let ck = encode_consumer_key(0x00CD);
        assert_eq!(decode_consumer_key(&ck).unwrap(), 0x00CD);

        let mr = encode_mouse_report(0x03, -12, 42, -3, 7);
        assert_eq!(decode_mouse_report(&mr).unwrap(), (0x03, -12, 42, -3, 7));

        let key = decode_built_in_access_key();
        assert!(!key.is_empty());
    }
}
