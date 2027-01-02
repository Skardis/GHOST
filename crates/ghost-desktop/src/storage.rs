use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use anyhow::{Context, Result};
use base64::Engine as _;
use directories::ProjectDirs;
use serde::{de::DeserializeOwned, Serialize};
use zeroize::Zeroize;

use crate::models::{DesktopSettings, MacroPreset, PairedDevice};

const SERVICE_NAME: &str = "dev.ghost.desktop";
const FALLBACK_SECRETS_FILE: &str = "secrets.json";
pub const BOOT_LINK_SECRET_KEYS: &[&str] = &["link_auth_token_v1", "link_ed25519_seed_v1"];
const BOOT_LINK_SECRETS_FILE: &str = "boot_link_secrets.json";

#[derive(Debug, Clone)]
pub struct AppStorage {
    data_dir: PathBuf,
    prefer_boot_file: bool,
    use_keyring: bool,
    boot_mirror_enabled: Arc<AtomicBool>,
}

impl AppStorage {
    pub fn open() -> Result<Self> {
        let dirs = ProjectDirs::from("dev", "ghost", "GHOST")
            .context("Unable to resolve user data directory")?;
        let data_dir = dirs.data_local_dir().to_path_buf();
        Self::from_dir(data_dir, false, true)
    }

    pub fn open_headless() -> Result<Self> {
        let dirs = ProjectDirs::from("dev", "ghost", "GHOST")
            .context("Unable to resolve user data directory")?;
        let data_dir = dirs.data_local_dir().to_path_buf();
        Self::from_dir(data_dir, true, true)
    }

    fn from_dir(data_dir: PathBuf, prefer_boot_file: bool, use_keyring: bool) -> Result<Self> {
        fs::create_dir_all(&data_dir)?;
        let temp = Self {
            data_dir,
            prefer_boot_file,
            use_keyring,
            boot_mirror_enabled: Arc::new(AtomicBool::new(false)),
        };
        let mirror = temp.load_settings().boot_unlock_enabled;
        temp.boot_mirror_enabled.store(mirror, Ordering::Relaxed);
        Ok(temp)
    }

    pub fn data_dir(&self) -> &PathBuf {
        &self.data_dir
    }

    fn read_json<T: DeserializeOwned + Default>(&self, filename: &str) -> T {
        let path = self.data_dir.join(filename);
        let Ok(raw) = fs::read_to_string(path) else {
            return T::default();
        };
        serde_json::from_str(&raw).unwrap_or_default()
    }

    fn write_json<T: Serialize>(&self, filename: &str, value: &T) -> Result<()> {
        let path = self.data_dir.join(filename);
        let json = serde_json::to_string_pretty(value)?;
        fs::write(path, json)?;
        Ok(())
    }

    pub fn load_settings(&self) -> DesktopSettings {
        self.read_json("settings.json")
    }

    pub fn save_settings(&self, settings: &DesktopSettings) -> Result<()> {
        self.write_json("settings.json", settings)
    }

    pub fn load_paired_devices(&self) -> Vec<PairedDevice> {
        self.read_json("devices.json")
    }

    pub fn save_paired_devices(&self, devices: &[PairedDevice]) -> Result<()> {
        self.write_json("devices.json", &devices)
    }

    pub fn load_presets(&self) -> Vec<MacroPreset> {
        self.read_json("presets.json")
    }

    pub fn save_presets(&self, presets: &[MacroPreset]) -> Result<()> {
        self.write_json("presets.json", &presets)
    }

    fn fallback_secrets_path(&self) -> PathBuf {
        self.data_dir.join(FALLBACK_SECRETS_FILE)
    }

    fn read_fallback_map(&self) -> HashMap<String, String> {
        let path = self.fallback_secrets_path();
        let Ok(raw) = fs::read_to_string(path) else {
            return HashMap::new();
        };
        serde_json::from_str(&raw).unwrap_or_default()
    }

    fn write_fallback_map(&self, map: &HashMap<String, String>) -> Result<()> {
        let path = self.fallback_secrets_path();
        let json = serde_json::to_string(map)?;
        fs::write(&path, json)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
        }
        Ok(())
    }

    fn is_boot_link_key(key: &str) -> bool {
        BOOT_LINK_SECRET_KEYS.contains(&key)
    }

    fn boot_secrets_path(&self) -> PathBuf {
        self.data_dir.join(BOOT_LINK_SECRETS_FILE)
    }

    fn read_boot_map(&self) -> HashMap<String, String> {
        let path = self.boot_secrets_path();
        let Ok(raw) = fs::read_to_string(path) else {
            return HashMap::new();
        };
        serde_json::from_str(&raw).unwrap_or_default()
    }

    fn write_boot_map(&self, map: &HashMap<String, String>) -> Result<()> {
        let path = self.boot_secrets_path();
        if map.is_empty() {
            if path.exists() {
                let _ = fs::remove_file(&path);
            }
            return Ok(());
        }
        let json = serde_json::to_string(map)?;
        fs::write(&path, json)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
        }
        Ok(())
    }

    pub fn set_boot_link_mirror(&self, enabled: bool) -> Result<()> {
        self.boot_mirror_enabled.store(enabled, Ordering::Relaxed);
        if enabled {
            let mut map = self.read_boot_map();
            for key in BOOT_LINK_SECRET_KEYS {
                if let Some(val) = self.get_secret(key) {
                    if !val.is_empty() {
                        map.insert((*key).to_string(), val);
                    }
                }
            }
            self.write_boot_map(&map)?;
        } else {
            let path = self.boot_secrets_path();
            if path.exists() {
                fs::remove_file(&path)?;
            }
        }
        Ok(())
    }

    pub fn set_secret(&self, key: &str, val: &str) -> Result<()> {
        let mut stored = false;
        if self.use_keyring {
            if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, key) {
                if entry.set_password(val).is_ok() {
                    // Clean any stale fallback entry for the same key.
                    let mut map = self.read_fallback_map();
                    if map.remove(key).is_some() {
                        let _ = self.write_fallback_map(&map);
                    }
                    stored = true;
                }
            }
        }
        if !stored {
            let mut map = self.read_fallback_map();
            map.insert(key.to_string(), val.to_string());
            self.write_fallback_map(&map)?;
        }
        if Self::is_boot_link_key(key) && self.boot_mirror_enabled.load(Ordering::Relaxed) {
            let mut bmap = self.read_boot_map();
            bmap.insert(key.to_string(), val.to_string());
            let _ = self.write_boot_map(&bmap);
        }
        Ok(())
    }

    pub fn get_secret(&self, key: &str) -> Option<String> {
        if self.prefer_boot_file && Self::is_boot_link_key(key) {
            if let Some(val) = self.read_boot_map().get(key).cloned() {
                if !val.is_empty() {
                    return Some(val);
                }
            }
        }
        if self.use_keyring {
            if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, key) {
                if let Ok(secret) = entry.get_password() {
                    if !secret.is_empty() {
                        return Some(secret);
                    }
                }
            }
        }
        if let Some(val) = self.read_fallback_map().get(key).cloned() {
            if !val.is_empty() {
                return Some(val);
            }
        }
        if Self::is_boot_link_key(key) {
            return self.read_boot_map().get(key).cloned().filter(|v| !v.is_empty());
        }
        None
    }

    pub fn delete_secret(&self, key: &str) {
        if self.use_keyring {
            if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, key) {
                let _ = entry.delete_credential();
            }
        }
        let mut map = self.read_fallback_map();
        if map.remove(key).is_some() {
            let _ = self.write_fallback_map(&map);
        }
        if Self::is_boot_link_key(key) {
            let mut bmap = self.read_boot_map();
            if bmap.remove(key).is_some() {
                let _ = self.write_boot_map(&bmap);
            }
        }
    }

    pub fn save_psk(&self, device_id: &str, psk: &[u8; 32]) -> Result<()> {
        let mut b64 = base64::engine::general_purpose::STANDARD.encode(psk);
        let res = self.set_secret(&format!("psk:{device_id}"), &b64);
        b64.zeroize();
        res
    }

    pub fn load_psk(&self, device_id: &str) -> Option<[u8; 32]> {
        let mut b64 = self.get_secret(&format!("psk:{device_id}"))?;
        let raw = base64::engine::general_purpose::STANDARD.decode(&b64).ok();
        b64.zeroize();
        let bytes = raw?;
        if bytes.len() != 32 {
            return None;
        }
        let mut out = [0u8; 32];
        out.copy_from_slice(&bytes);
        Some(out)
    }

    pub fn delete_psk(&self, device_id: &str) {
        self.delete_secret(&format!("psk:{device_id}"));
    }

    pub fn save_github_token(&self, token: Option<&str>) -> Result<()> {
        match token.map(str::trim).filter(|s| !s.is_empty()) {
            Some(tok) => self.set_secret("github_pat", tok),
            None => {
                self.delete_secret("github_pat");
                Ok(())
            }
        }
    }

    pub fn load_github_token(&self) -> Option<String> {
        self.get_secret("github_pat")
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn boot_link_mirror_only_stores_link_keys_with_0600() {
        let dir = std::env::temp_dir().join(format!("ghost-storage-test-{}", uuid::Uuid::new_v4()));
        let storage = AppStorage::from_dir(dir.clone(), false, false).unwrap();

        storage.set_secret("link_auth_token_v1", "tok-123").unwrap();
        storage.set_secret("link_ed25519_seed_v1", "seed-xyz").unwrap();
        storage.set_secret("github_pat", "ghp-secret").unwrap();

        storage.set_boot_link_mirror(true).unwrap();
        let boot_path = storage.boot_secrets_path();
        assert!(boot_path.exists());
        let raw = fs::read_to_string(&boot_path).unwrap();
        let map: HashMap<String, String> = serde_json::from_str(&raw).unwrap();
        assert_eq!(map.get("link_auth_token_v1").map(String::as_str), Some("tok-123"));
        assert_eq!(map.get("link_ed25519_seed_v1").map(String::as_str), Some("seed-xyz"));
        assert!(!map.contains_key("github_pat"));

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = fs::metadata(&boot_path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode, 0o600);
        }

        // Headless reader prefers boot file directly.
        let headless = AppStorage::from_dir(dir.clone(), true, false).unwrap();
        assert_eq!(headless.get_secret("link_auth_token_v1").as_deref(), Some("tok-123"));

        storage.set_boot_link_mirror(false).unwrap();
        assert!(!boot_path.exists());
        let _ = fs::remove_dir_all(&dir);
    }
}
