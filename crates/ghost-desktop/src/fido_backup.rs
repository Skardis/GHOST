use aes_gcm::{
    aead::{Aead, KeyInit, Payload},
    Aes256Gcm, Nonce,
};
use anyhow::{bail, Context, Result};
use base64::Engine as _;
use pbkdf2::pbkdf2_hmac;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use zeroize::Zeroize;

use crate::models::{FidoBackupStateModel, FidoResidentCredModel};

const FORMAT_TAG: &str = "ghost-fido-backup-v1";
const DEFAULT_ITERATIONS: u32 = 100_000;

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct OuterBackupJson {
    format: String,
    kdf: String,
    iterations: u32,
    salt: String,
    nonce: String,
    ciphertext: String,
    mac: String,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct InnerBackupJson {
    created_at: String,
    master_secret: String,
    sign_counter: u32,
    creds: Vec<BackupCredJson>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct BackupCredJson {
    slot: u8,
    rp_id_hash: String,
    cred_nonce: String,
    user_id: String,
    rp_id: String,
    user_name: String,
}

pub struct DecryptedFidoBackup {
    pub state: FidoBackupStateModel,
    pub creds: Vec<FidoResidentCredModel>,
}

pub fn encrypt_backup(
    master_secret: &[u8; 32],
    sign_counter: u32,
    creds: &[FidoResidentCredModel],
    passphrase: &str,
) -> Result<Vec<u8>> {
    if passphrase.is_empty() {
        bail!("Backup passphrase cannot be empty");
    }

    let b64 = base64::engine::general_purpose::STANDARD;
    let mut salt = [0u8; 16];
    let mut nonce_bytes = [0u8; 12];
    rand::rngs::OsRng.fill_bytes(&mut salt);
    rand::rngs::OsRng.fill_bytes(&mut nonce_bytes);

    let mut key = [0u8; 32];
    pbkdf2_hmac::<Sha256>(passphrase.as_bytes(), &salt, DEFAULT_ITERATIONS, &mut key);

    let inner = InnerBackupJson {
        created_at: format!("{:?}", std::time::SystemTime::now()),
        master_secret: b64.encode(master_secret),
        sign_counter,
        creds: creds
            .iter()
            .map(|c| BackupCredJson {
                slot: c.slot,
                rp_id_hash: b64.encode(c.rp_id_hash),
                cred_nonce: b64.encode(c.cred_nonce),
                user_id: b64.encode(&c.user_id),
                rp_id: c.rp_id.clone(),
                user_name: c.user_name.clone(),
            })
            .collect(),
    };
    let mut plain = serde_json::to_vec(&inner)?;

    let cipher = Aes256Gcm::new_from_slice(&key)
        .map_err(|_| anyhow::anyhow!("Invalid AES-GCM key"))?;
    let ct_and_tag = cipher
        .encrypt(
            Nonce::from_slice(&nonce_bytes),
            Payload {
                msg: &plain,
                aad: FORMAT_TAG.as_bytes(),
            },
        )
        .map_err(|_| anyhow::anyhow!("FIDO backup encryption failed"))?;

    key.zeroize();
    plain.zeroize();

    let tag_start = ct_and_tag.len().saturating_sub(16);
    let ciphertext = &ct_and_tag[..tag_start];
    let mac = &ct_and_tag[tag_start..];

    let outer = OuterBackupJson {
        format: FORMAT_TAG.to_string(),
        kdf: "pbkdf2-sha256".to_string(),
        iterations: DEFAULT_ITERATIONS,
        salt: b64.encode(salt),
        nonce: b64.encode(nonce_bytes),
        ciphertext: b64.encode(ciphertext),
        mac: b64.encode(mac),
    };
    Ok(serde_json::to_vec_pretty(&outer)?)
}

pub fn decrypt_backup(file_bytes: &[u8], passphrase: &str) -> Result<DecryptedFidoBackup> {
    if passphrase.is_empty() {
        bail!("Backup passphrase cannot be empty");
    }
    let outer: OuterBackupJson =
        serde_json::from_slice(file_bytes).context("Invalid FIDO backup file format")?;
    if outer.format != FORMAT_TAG {
        bail!("Unsupported GHOST FIDO backup format");
    }
    if outer.iterations < 10_000 || outer.iterations > 2_000_000 {
        bail!("Invalid backup KDF iterations");
    }

    let b64 = base64::engine::general_purpose::STANDARD;
    let salt = b64.decode(&outer.salt)?;
    let nonce_bytes = b64.decode(&outer.nonce)?;
    let mut combined = b64.decode(&outer.ciphertext)?;
    let mac = b64.decode(&outer.mac)?;
    if nonce_bytes.len() != 12 || mac.len() != 16 {
        bail!("Invalid nonce or MAC length in backup");
    }
    combined.extend_from_slice(&mac);

    let mut key = [0u8; 32];
    pbkdf2_hmac::<Sha256>(passphrase.as_bytes(), &salt, outer.iterations, &mut key);
    let cipher = Aes256Gcm::new_from_slice(&key)
        .map_err(|_| anyhow::anyhow!("Invalid AES-GCM key"))?;
    let mut plain = cipher
        .decrypt(
            Nonce::from_slice(&nonce_bytes),
            Payload {
                msg: &combined,
                aad: FORMAT_TAG.as_bytes(),
            },
        )
        .map_err(|_| anyhow::anyhow!("Wrong passphrase or corrupted backup file"))?;
    key.zeroize();

    let inner: InnerBackupJson = serde_json::from_slice(&plain)?;
    plain.zeroize();

    let ms_raw = b64.decode(&inner.master_secret)?;
    if ms_raw.len() != 32 {
        bail!("Corrupted FIDO master secret length");
    }
    let mut master_secret = [0u8; 32];
    master_secret.copy_from_slice(&ms_raw);

    let mut creds = Vec::with_capacity(inner.creds.len());
    for c in inner.creds {
        let rph = b64.decode(&c.rp_id_hash)?;
        let cn = b64.decode(&c.cred_nonce)?;
        let uid = b64.decode(&c.user_id)?;
        if rph.len() != 32 || cn.len() != 16 || uid.len() > 32 {
            bail!("Invalid resident credential entry in backup");
        }
        let mut rp_id_hash = [0u8; 32];
        let mut cred_nonce = [0u8; 16];
        rp_id_hash.copy_from_slice(&rph);
        cred_nonce.copy_from_slice(&cn);
        creds.push(FidoResidentCredModel {
            slot: c.slot,
            rp_id_hash,
            cred_nonce,
            user_id: uid,
            rp_id: c.rp_id,
            user_name: c.user_name,
        });
    }

    Ok(DecryptedFidoBackup {
        state: FidoBackupStateModel {
            master_secret,
            sign_counter: inner.sign_counter,
        },
        creds,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrips_encrypted_fido_backup() {
        let master = [0x42u8; 32];
        let cred = FidoResidentCredModel {
            slot: 0,
            rp_id_hash: [0xAA; 32],
            cred_nonce: [0xBB; 16],
            user_id: vec![1, 2, 3, 4],
            rp_id: "github.com".into(),
            user_name: "skardis".into(),
        };
        let blob = encrypt_backup(&master, 17, &[cred.clone()], "test-pass-123").unwrap();
        let dec = decrypt_backup(&blob, "test-pass-123").unwrap();
        assert_eq!(dec.state.master_secret, master);
        assert_eq!(dec.state.sign_counter, 17);
        assert_eq!(dec.creds, vec![cred]);
        assert!(decrypt_backup(&blob, "wrong-pass").is_err());
    }
}
