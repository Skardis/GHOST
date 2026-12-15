use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;

use anyhow::{Context, Result};
use base64::Engine as _;
use directories::ProjectDirs;
use serde::{de::DeserializeOwned, Serialize};
use zeroize::Zeroize;

use crate::models::{DesktopSettings, MacroPreset, PairedDevice};

const SERVICE_NAME: &str = "dev.ghost.desktop";
const FALLBACK_SECRETS_FILE: &str = "secrets.json";

#[derive(Debug, Clone)]
pub struct AppStorage {
    data_dir: PathBuf,
}

impl AppStorage {
    pub fn open() -> Result<Self> {
        let dirs = ProjectDirs::from("dev", "ghost", "GHOST")
            .context("Unable to resolve user data directory")?;
        let data_dir = dirs.data_local_dir().to_path_buf();
        fs::create_dir_all(&data_dir)?;
        Ok(Self { data_dir })
    }

    #[allow(dead_code)]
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

    pub fn set_secret(&self, key: &str, val: &str) -> Result<()> {
        if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, key) {
            if entry.set_password(val).is_ok() {
                // Clean any stale fallback entry for the same key.
                let mut map = self.read_fallback_map();
                if map.remove(key).is_some() {
                    let _ = self.write_fallback_map(&map);
                }
                return Ok(());
            }
        }
        let mut map = self.read_fallback_map();
        map.insert(key.to_string(), val.to_string());
        self.write_fallback_map(&map)
    }

    pub fn get_secret(&self, key: &str) -> Option<String> {
        if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, key) {
            if let Ok(secret) = entry.get_password() {
                if !secret.is_empty() {
                    return Some(secret);
                }
            }
        }
        self.read_fallback_map().get(key).cloned()
    }

    pub fn delete_secret(&self, key: &str) {
        if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, key) {
            let _ = entry.delete_credential();
        }
        let mut map = self.read_fallback_map();
        if map.remove(key).is_some() {
            let _ = self.write_fallback_map(&map);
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
