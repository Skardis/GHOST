use chacha20poly1305::{
    aead::{AeadInPlace, KeyInit},
    ChaCha20Poly1305, Key, Nonce, Tag,
};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use sha2::{Digest, Sha256};
use subtle::ConstantTimeEq;
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::{Zeroize, ZeroizeOnDrop};

type HmacSha256 = Hmac<Sha256>;

pub const MSG_CLIENT_HELLO: u8 = 0x01;
pub const MSG_SERVER_HELLO: u8 = 0x02;
pub const MSG_CLIENT_AUTH: u8 = 0x03;
pub const MSG_AUTH_RESULT: u8 = 0x04;

pub const MSG_CLIENT_DATA: u8 = 0x10;
pub const MSG_SERVER_DATA: u8 = 0x11;

pub const MSG_PAIR_HELLO: u8 = 0x20;
pub const MSG_PAIR_REPLY: u8 = 0x21;
pub const MSG_PAIR_COMPLETE: u8 = 0x22;

pub const DIR_CLIENT_TO_SERVER: u8 = 0x01;
pub const DIR_SERVER_TO_CLIENT: u8 = 0x02;

pub const TAG_LEN: usize = 16;
pub const DATA_HEADER_LEN: usize = 9; // 1B msg_type + 8B counter_le

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CryptoError {
    InvalidPublicKey,
    AuthenticationFailed,
    ReplayDetected,
    DecryptionFailed,
    EncryptionFailed,
    BufferTooSmall,
    InvalidMessageLength,
}

#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct SecretKey32(pub [u8; 32]);

#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct SessionKeys {
    pub c2s_key: [u8; 32],
    pub s2c_key: [u8; 32],
}

/// Computes X25519 ECDH and rejects non-contributory (all-zero) shared secrets.
pub fn x25519_dh(sk_bytes: &[u8; 32], peer_pk_bytes: &[u8; 32]) -> Result<SecretKey32, CryptoError> {
    let sk = StaticSecret::from(*sk_bytes);
    let pk = PublicKey::from(*peer_pk_bytes);
    let shared = sk.diffie_hellman(&pk);
    if !shared.was_contributory() {
        return Err(CryptoError::InvalidPublicKey);
    }
    Ok(SecretKey32(shared.to_bytes()))
}

pub fn x25519_public_key(sk_bytes: &[u8; 32]) -> [u8; 32] {
    let sk = StaticSecret::from(*sk_bytes);
    PublicKey::from(&sk).to_bytes()
}

/// Computes pairing hash, 6-digit SAS code (000000..999999), and 32-byte `pairing_key`.
pub fn derive_pairing_material(
    ecdh: &SecretKey32,
    phone_pk: &[u8; 32],
    esp_pk: &[u8; 32],
) -> (u32, SecretKey32) {
    let mut hasher = Sha256::new();
    hasher.update(b"GHOST-PAIR-v1");
    hasher.update(phone_pk);
    hasher.update(esp_pk);
    let pair_hash: [u8; 32] = hasher.finalize().into();

    let sas_raw = u32::from_be_bytes([pair_hash[0], pair_hash[1], pair_hash[2], pair_hash[3]]);
    let sas_code = sas_raw % 1_000_000;

    let hk = Hkdf::<Sha256>::new(Some(&pair_hash), &ecdh.0);
    let mut psk = [0u8; 32];
    hk.expand(b"GHOST-PSK-v1", &mut psk)
        .expect("32 bytes is valid HKDF length");

    (sas_code, SecretKey32(psk))
}

/// Computes a deterministic 8-byte key identifier for Multi-Phone slot lookup.
pub fn compute_key_id(pairing_key: &[u8; 32]) -> [u8; 8] {
    let mut hasher = Sha256::new();
    hasher.update(b"GHOST-KEYID-v1");
    hasher.update(pairing_key);
    let digest: [u8; 32] = hasher.finalize().into();
    let mut id = [0u8; 8];
    id.copy_from_slice(&digest[..8]);
    id
}

/// Computes handshake transcript hash:
/// SHA256("GHOST-v1" || c_pk || c_nonce || s_pk || s_nonce)
pub fn compute_transcript(
    c_pk: &[u8; 32],
    c_nonce: &[u8; 16],
    s_pk: &[u8; 32],
    s_nonce: &[u8; 16],
) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(b"GHOST-v1");
    hasher.update(c_pk);
    hasher.update(c_nonce);
    hasher.update(s_pk);
    hasher.update(s_nonce);
    hasher.finalize().into()
}

/// Derives `c2s_key`, `s2c_key`, `server_auth`, and `client_auth` from ECDH + pairing_key + transcript.
pub fn derive_session_material(
    ecdh: &SecretKey32,
    pairing_key: &[u8; 32],
    transcript: &[u8; 32],
) -> (SessionKeys, [u8; 32], [u8; 32]) {
    let mut ikm = [0u8; 64];
    ikm[..32].copy_from_slice(&ecdh.0);
    ikm[32..].copy_from_slice(pairing_key);

    let hk = Hkdf::<Sha256>::new(Some(transcript), &ikm);
    ikm.zeroize();

    let mut okm = [0u8; 64];
    hk.expand(b"GHOST-SESSION-v1", &mut okm)
        .expect("64 bytes is valid HKDF length");

    let mut c2s = [0u8; 32];
    let mut s2c = [0u8; 32];
    c2s.copy_from_slice(&okm[..32]);
    s2c.copy_from_slice(&okm[32..]);
    okm.zeroize();

    let server_auth = compute_auth_mac(pairing_key, b'S', transcript);
    let client_auth = compute_auth_mac(pairing_key, b'C', transcript);

    (
        SessionKeys {
            c2s_key: c2s,
            s2c_key: s2c,
        },
        server_auth,
        client_auth,
    )
}

fn compute_auth_mac(pairing_key: &[u8; 32], role: u8, transcript: &[u8; 32]) -> [u8; 32] {
    let mut mac = <HmacSha256 as hmac::Mac>::new_from_slice(pairing_key)
        .expect("HMAC accepts any key size");
    mac.update(&[role]);
    mac.update(transcript);
    mac.finalize().into_bytes().into()
}

pub fn constant_time_eq_32(a: &[u8; 32], b: &[u8; 32]) -> bool {
    bool::from(a.ct_eq(b))
}

fn make_nonce(direction: u8, counter: u64) -> [u8; 12] {
    let mut nonce = [0u8; 12];
    nonce[0] = direction;
    nonce[4..12].copy_from_slice(&counter.to_le_bytes());
    nonce
}

/// Encrypts `plaintext` into `out` as `[msg_type | counter_le(8) | ciphertext | tag(16)]`.
/// Returns total written length.
pub fn encrypt_frame(
    key_bytes: &[u8; 32],
    direction: u8,
    msg_type: u8,
    counter: u64,
    plaintext: &[u8],
    out: &mut [u8],
) -> Result<usize, CryptoError> {
    let total_len = DATA_HEADER_LEN + plaintext.len() + TAG_LEN;
    if out.len() < total_len {
        return Err(CryptoError::BufferTooSmall);
    }

    out[0] = msg_type;
    out[1..9].copy_from_slice(&counter.to_le_bytes());
    out[9..9 + plaintext.len()].copy_from_slice(plaintext);

    let mut aad = [0u8; DATA_HEADER_LEN];
    aad.copy_from_slice(&out[..DATA_HEADER_LEN]);

    let nonce_bytes = make_nonce(direction, counter);
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key_bytes));
    let tag: Tag = cipher
        .encrypt_in_place_detached(
            Nonce::from_slice(&nonce_bytes),
            &aad,
            &mut out[9..9 + plaintext.len()],
        )
        .map_err(|_| CryptoError::EncryptionFailed)?;

    out[9 + plaintext.len()..total_len].copy_from_slice(tag.as_slice());
    Ok(total_len)
}

/// Decrypts an encrypted transport frame in `frame` into `out_plain`.
/// Validates `counter > last_rx_counter` and updates `last_rx_counter` on success.
pub fn decrypt_frame(
    key_bytes: &[u8; 32],
    direction: u8,
    expected_msg_type: u8,
    last_rx_counter: &mut u64,
    frame: &[u8],
    out_plain: &mut [u8],
) -> Result<usize, CryptoError> {
    if frame.len() < DATA_HEADER_LEN + TAG_LEN {
        return Err(CryptoError::InvalidMessageLength);
    }
    if frame[0] != expected_msg_type {
        return Err(CryptoError::InvalidMessageLength);
    }

    let mut counter_bytes = [0u8; 8];
    counter_bytes.copy_from_slice(&frame[1..9]);
    let counter = u64::from_le_bytes(counter_bytes);
    if counter == 0 || counter <= *last_rx_counter {
        return Err(CryptoError::ReplayDetected);
    }

    let ct_len = frame.len() - DATA_HEADER_LEN - TAG_LEN;
    if out_plain.len() < ct_len {
        return Err(CryptoError::BufferTooSmall);
    }

    out_plain[..ct_len].copy_from_slice(&frame[9..9 + ct_len]);
    let tag = Tag::from_slice(&frame[9 + ct_len..]);
    let aad = &frame[..DATA_HEADER_LEN];
    let nonce_bytes = make_nonce(direction, counter);

    let cipher = ChaCha20Poly1305::new(Key::from_slice(key_bytes));
    if cipher
        .decrypt_in_place_detached(
            Nonce::from_slice(&nonce_bytes),
            aad,
            &mut out_plain[..ct_len],
            tag,
        )
        .is_err()
    {
        out_plain[..ct_len].zeroize();
        return Err(CryptoError::DecryptionFailed);
    }

    *last_rx_counter = counter;
    Ok(ct_len)
}
