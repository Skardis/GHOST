use serde::{Deserialize, Serialize};
use zeroize::{Zeroize, ZeroizeOnDrop};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PairedDevice {
    pub id: String,
    pub ble_name: String,
    #[serde(default)]
    pub alias: Option<String>,
}

impl PairedDevice {
    pub fn display_name(&self) -> &str {
        self.alias
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(&self.ble_name)
    }
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DiscoveredDevice {
    pub id: String,
    pub name: String,
    pub rssi: Option<i16>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DongleRuntimeState {
    pub connected: bool,
    pub authenticated: bool,
    pub usb_ready: bool,
    pub connecting: bool,
    pub fw_major: u8,
    pub fw_minor: u8,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum PresetStepKind {
    Text,
    Secret,
    Tab,
    Enter,
    Delay,
    Shortcut,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PresetStep {
    pub kind: PresetStepKind,
    #[serde(default)]
    pub value: String,
    #[serde(default)]
    pub delay_ms: u16,
    #[serde(default)]
    pub modifier: u8,
    #[serde(default)]
    pub keycode: u8,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum PresetTargetType {
    #[default]
    Active,
    Dongle,
    LinkDevice,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct MacroPreset {
    pub id: String,
    pub name: String,
    #[serde(default)]
    pub layout_id: Option<String>,
    #[serde(default)]
    pub target_type: PresetTargetType,
    #[serde(default)]
    pub target_id: Option<String>,
    #[serde(default)]
    pub target_label: Option<String>,
    pub steps: Vec<PresetStep>,
}

impl MacroPreset {
    pub fn summary(&self) -> String {
        let parts: Vec<&str> = self
            .steps
            .iter()
            .take(5)
            .map(|s| match s.kind {
                PresetStepKind::Text => "Text",
                PresetStepKind::Secret => "Secret",
                PresetStepKind::Tab => "Tab",
                PresetStepKind::Enter => "Enter",
                PresetStepKind::Delay => "Wait",
                PresetStepKind::Shortcut => "Key",
            })
            .collect();
        if parts.is_empty() {
            "Empty".to_string()
        } else {
            parts.join(" -> ")
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct DesktopSettings {
    pub bitwarden_enabled: bool,
    pub bitwarden_server_url: String,
    pub allow_self_signed_certs: bool,
    pub default_layout_id: String,
    pub press_enter_after_typing: bool,
    pub keystroke_delay_ms: u8,
    pub auto_check_updates: bool,
    pub github_repo: String,
    pub github_repo_private: bool,
    pub minimize_to_tray: bool,
    pub global_hotkey: String,
    pub link_server_url: String,
    pub link_device_id: String,
    pub link_device_name: String,
    pub link_allow_direct_input: bool,
    pub headless_autostart: bool,
    pub boot_unlock_enabled: bool,
}

impl Default for DesktopSettings {
    fn default() -> Self {
        Self {
            bitwarden_enabled: false,
            bitwarden_server_url: "https://vault.bitwarden.com".to_string(),
            allow_self_signed_certs: false,
            default_layout_id: "us".to_string(),
            press_enter_after_typing: true,
            keystroke_delay_ms: 12,
            auto_check_updates: true,
            github_repo: "Skardis/GHOST".to_string(),
            github_repo_private: false,
            minimize_to_tray: true,
            global_hotkey: default_hotkey_label().to_string(),
            link_server_url: crate::link::DEFAULT_LINK_SERVER_URL.to_string(),
            link_device_id: String::new(),
            link_device_name: String::new(),
            link_allow_direct_input: true,
            headless_autostart: false,
            boot_unlock_enabled: false,
        }
    }
}

pub fn default_hotkey_label() -> &'static str {
    if cfg!(target_os = "macos") {
        "Cmd+Option+G"
    } else {
        "Ctrl+Alt+G"
    }
}

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum VaultSource {
    #[default]
    Bitwarden,
    KeePass,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DonglePairedSlot {
    pub key_id: [u8; 8],
    pub name: String,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct UsbIdentityModel {
    pub stealth: bool,
    pub hide_fido_in_stealth: bool,
}

#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct VaultLoginItem {
    pub id: String,
    pub name: String,
    pub username: String,
    pub password: String,
    pub uris: Vec<String>,
    pub totp: Option<String>,
}

impl std::fmt::Debug for VaultLoginItem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("VaultLoginItem")
            .field("id", &self.id)
            .field("name", &self.name)
            .field("username", &self.username)
            .field("password", &"[REDACTED]")
            .field("uris", &self.uris)
            .field("totp", &self.totp.as_ref().map(|_| "[REDACTED]"))
            .finish()
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct FidoInfoModel {
    pub resident_count: u8,
    pub max_resident: u8,
    pub sign_counter: u32,
    pub pin_set: bool,
    pub pin_retries: u8,
    pub biometric_uv_enabled: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct FidoResidentCredModel {
    pub slot: u8,
    pub rp_id_hash: [u8; 32],
    pub cred_nonce: [u8; 16],
    pub user_id: Vec<u8>,
    pub rp_id: String,
    pub user_name: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FidoBackupStateModel {
    pub master_secret: [u8; 32],
    pub sign_counter: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FidoPromptEvent {
    pub device_id: String,
    pub device_name: String,
    pub action: u8, // 1=Register, 2=SignIn, 3=Reset, 4=Dismiss
    pub rp_id: String,
    pub user_name: String,
    pub uv_required: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LedConfigModel {
    pub mode: u8, // 0=Normal, 1=ActivityOnly, 2=Off/Stealth
    pub brightness: u8,
    pub colors: [[u8; 3]; 6],
}

impl Default for LedConfigModel {
    fn default() -> Self {
        Self {
            mode: 0,
            brightness: 40,
            colors: [
                [0x00, 0xD2, 0x6A], // [0] Idle (USB Ready)
                [0x00, 0xB4, 0xD8], // [1] Idle (No USB)
                [0x22, 0xC5, 0x5E], // [2] Connected
                [0xF5, 0x9E, 0x0B], // [3] Typing
                [0x3B, 0x82, 0xF6], // [4] Pairing / Unpaired
                [0xEF, 0x44, 0x44], // [5] Auth Error
            ],
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OtaInfoModel {
    pub ota_supported: bool,
    pub active_slot: u8,
    pub board_id: u8,
    pub max_slot_size: u32,
    pub fw_major: u8,
    pub fw_minor: u8,
}

impl OtaInfoModel {
    pub fn board_name(&self) -> &'static str {
        if self.board_id == 1 {
            "ESP32-S3-Zero"
        } else {
            "ESP32-S3-DevKitC-1"
        }
    }

    pub fn slot_name(&self) -> &'static str {
        match self.active_slot {
            0 => "ota_0",
            1 => "ota_1",
            _ => "none",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReleaseAsset {
    pub name: String,
    pub download_url: String,
    pub api_url: String,
    pub size: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OtaReleaseSummary {
    pub tag_name: String,
    pub major: u8,
    pub minor: u8,
    pub name: String,
    pub body: String,
    pub html_url: String,
    pub devkit_asset: Option<ReleaseAsset>,
    pub s3_zero_asset: Option<ReleaseAsset>,
    pub checksums_asset: Option<ReleaseAsset>,
}

impl OtaReleaseSummary {
    pub fn asset_for_board(&self, board_id: u8) -> Option<&ReleaseAsset> {
        if board_id == 1 {
            self.s3_zero_asset.as_ref()
        } else {
            self.devkit_asset.as_ref()
        }
    }

    pub fn is_newer_than(&self, fw_major: u8, fw_minor: u8) -> bool {
        (self.major, self.minor) > (fw_major, fw_minor)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DesktopReleaseSummary {
    pub tag_name: String,
    pub major: u16,
    pub minor: u16,
    pub patch: u16,
    pub name: String,
    pub body: String,
    pub html_url: String,
    pub asset: ReleaseAsset,
    pub checksums_asset: Option<ReleaseAsset>,
}

impl DesktopReleaseSummary {
    pub fn version_string(&self) -> String {
        format!("{}.{}.{}", self.major, self.minor, self.patch)
    }

    pub fn is_newer_than_current(&self) -> bool {
        let mut parts = env!("CARGO_PKG_VERSION").split('.');
        let cur_maj: u16 = parts.next().and_then(|s| s.parse().ok()).unwrap_or(1);
        let cur_min: u16 = parts.next().and_then(|s| s.parse().ok()).unwrap_or(0);
        let cur_pat: u16 = parts.next().and_then(|s| s.parse().ok()).unwrap_or(0);
        (self.major, self.minor, self.patch) > (cur_maj, cur_min, cur_pat)
    }
}

#[derive(Debug, Clone, Default)]
pub struct OtaProgress {
    pub active: bool,
    pub phase: String,
    pub transferred: u64,
    pub total: u64,
}

#[derive(Debug, Clone, Default)]
pub struct PairingPrompt {
    #[allow(dead_code)]
    pub device_id: String,
    pub device_name: String,
    pub sas_code: String,
}

#[derive(Debug, Clone)]
pub struct DesktopSnapshot {
    pub settings: DesktopSettings,
    pub has_github_token: bool,
    pub paired_devices: Vec<PairedDevice>,
    pub discovered_devices: Vec<DiscoveredDevice>,
    pub scanning: bool,
    pub runtime_states: std::collections::HashMap<String, DongleRuntimeState>,
    pub selected_target_ids: Vec<String>,
    pub active_pairing: Option<PairingPrompt>,
    pub busy_typing: bool,
    pub presets: Vec<MacroPreset>,
    pub vault_unlocked: bool,
    pub vault_source: VaultSource,
    pub keepass_path: Option<String>,
    pub vault_email: Option<String>,
    pub vault_items: Vec<VaultLoginItem>,
    pub vault_busy: bool,
    pub dongle_slots: Vec<DonglePairedSlot>,
    pub dongle_slots_max: u8,
    pub dongle_current_key_id: Option<[u8; 8]>,
    pub usb_identity: UsbIdentityModel,
    pub fido_info: Option<FidoInfoModel>,
    pub fido_creds: Vec<FidoResidentCredModel>,
    pub fido_prompt: Option<FidoPromptEvent>,
    pub led_config: LedConfigModel,
    pub ota_info: std::collections::HashMap<String, OtaInfoModel>,
    pub latest_release: Option<OtaReleaseSummary>,
    pub no_release_published: bool,
    pub checking_release: bool,
    pub release_error: Option<String>,
    pub ota_progress: OtaProgress,
    pub latest_desktop_release: Option<DesktopReleaseSummary>,
    pub checking_desktop_release: bool,
    pub desktop_release_error: Option<String>,
    pub desktop_update_progress: OtaProgress,
    pub desktop_update_restart_required: bool,
    pub status_message: String,
    pub error_message: Option<String>,
    pub hotkey_registered: bool,
    pub hotkey_note: Option<String>,
    pub local_input_status: crate::os_input::LocalInputStatus,
    pub link_state: crate::link::LinkStateSnapshot,
    pub background_status: crate::autostart::BackgroundServiceStatus,
    pub version: u64,
}

impl Default for DesktopSnapshot {
    fn default() -> Self {
        Self {
            settings: DesktopSettings::default(),
            has_github_token: false,
            paired_devices: Vec::new(),
            discovered_devices: Vec::new(),
            scanning: false,
            runtime_states: std::collections::HashMap::new(),
            selected_target_ids: Vec::new(),
            active_pairing: None,
            busy_typing: false,
            presets: Vec::new(),
            vault_unlocked: false,
            vault_source: VaultSource::Bitwarden,
            keepass_path: None,
            vault_email: None,
            vault_items: Vec::new(),
            vault_busy: false,
            dongle_slots: Vec::new(),
            dongle_slots_max: 60,
            dongle_current_key_id: None,
            usb_identity: UsbIdentityModel::default(),
            fido_info: None,
            fido_creds: Vec::new(),
            fido_prompt: None,
            led_config: LedConfigModel::default(),
            ota_info: std::collections::HashMap::new(),
            latest_release: None,
            no_release_published: false,
            checking_release: false,
            release_error: None,
            ota_progress: OtaProgress::default(),
            latest_desktop_release: None,
            checking_desktop_release: false,
            desktop_release_error: None,
            desktop_update_progress: OtaProgress::default(),
            desktop_update_restart_required: false,
            status_message: "Ready".to_string(),
            error_message: None,
            hotkey_registered: false,
            hotkey_note: None,
            local_input_status: crate::os_input::LocalInputStatus::default(),
            link_state: crate::link::LinkStateSnapshot::default(),
            background_status: crate::autostart::BackgroundServiceStatus::default(),
            version: 0,
        }
    }
}

impl DesktopSnapshot {
    pub fn connected_devices(&self) -> Vec<&PairedDevice> {
        self.paired_devices
            .iter()
            .filter(|d| {
                self.runtime_states
                    .get(&d.id)
                    .map(|s| s.authenticated)
                    .unwrap_or(false)
            })
            .collect()
    }

    pub fn active_target_ids(&self) -> Vec<String> {
        let connected: Vec<String> = self
            .connected_devices()
            .into_iter()
            .map(|d| d.id.clone())
            .collect();
        if connected.is_empty() {
            return Vec::new();
        }
        let picked: Vec<String> = connected
            .iter()
            .filter(|id| self.selected_target_ids.contains(*id))
            .cloned()
            .collect();
        if picked.is_empty() {
            connected
        } else {
            picked
        }
    }

    pub fn primary_target_id(&self) -> Option<String> {
        self.active_target_ids()
            .into_iter()
            .next()
            .or_else(|| self.selected_target_ids.first().cloned())
            .or_else(|| self.paired_devices.first().map(|d| d.id.clone()))
    }

    pub fn has_any_update(&self) -> bool {
        let Some(rel) = &self.latest_release else {
            return false;
        };
        self.ota_info.values().any(|info| {
            rel.asset_for_board(info.board_id).is_some()
                && rel.is_newer_than(info.fw_major, info.fw_minor)
        })
    }
}
