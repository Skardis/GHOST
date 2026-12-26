use heapless::{String as HeaplessString, Vec};
use zeroize::Zeroize;

pub const MAX_KEYSTROKES: usize = 512;
pub const PAUSE_MODIFIER: u8 = 0xFF;
pub const SECTOR_SIZE: usize = 512;

pub const CMD_TYPE_KEYSTROKES: u8 = 0x01;
pub const CMD_PING: u8 = 0x02;
pub const CMD_ABORT: u8 = 0x03;
pub const CMD_SET_LED_CONFIG: u8 = 0x04;
pub const CMD_GET_LED_CONFIG: u8 = 0x05;
pub const CMD_MOUSE_REPORT: u8 = 0x06;
pub const CMD_CONSUMER_KEY: u8 = 0x07;
pub const CMD_SET_JIGGLER: u8 = 0x08;
pub const CMD_GET_JIGGLER: u8 = 0x09;
pub const CMD_FIDO_RESPONSE: u8 = 0x0A;
pub const CMD_SET_DRIVE_MODE: u8 = 0x0B;
pub const CMD_GET_DRIVE_STATE: u8 = 0x0C;
pub const CMD_STORAGE_READ_SECTOR: u8 = 0x0D;
pub const CMD_STORAGE_WRITE_SECTOR: u8 = 0x0E;
pub const CMD_STORAGE_FORMAT: u8 = 0x0F;
pub const CMD_FIDO_LIST_INFO: u8 = 0x10;
pub const CMD_SET_MOUSE_ENABLED: u8 = 0x11;
pub const CMD_FIDO_READ_CRED: u8 = 0x12;
pub const CMD_FIDO_LIST_SLOTS: u8 = 0x13;
pub const CMD_FIDO_DELETE_CRED: u8 = 0x14;
pub const CMD_FIDO_EXPORT_STATE: u8 = 0x15;
pub const CMD_FIDO_IMPORT_STATE: u8 = 0x16;
pub const CMD_FIDO_IMPORT_CRED: u8 = 0x17;
pub const CMD_RESET_DONGLE: u8 = 0x18;
pub const CMD_FIDO_SET_PIN: u8 = 0x19;
pub const CMD_FIDO_SET_UV_CONFIG: u8 = 0x1A;
pub const CMD_OTA_INFO: u8 = 0x1B;
pub const CMD_OTA_BEGIN: u8 = 0x1C;
pub const CMD_OTA_CHUNK: u8 = 0x1D;
pub const CMD_OTA_FINISH: u8 = 0x1E;
pub const CMD_OTA_ABORT: u8 = 0x1F;
pub const CMD_SET_CLIENT_VERSION: u8 = 0x20;
pub const CMD_SET_MOUSE_CONFIG: u8 = 0x21;
pub const CMD_GET_DIAG_LOG: u8 = 0x22;
pub const CMD_CLEAR_DIAG_LOG: u8 = 0x23;
pub const CMD_LIST_PAIRED_DEVICES: u8 = 0x24;
pub const CMD_RENAME_PAIRED_DEVICE: u8 = 0x25;
pub const CMD_DELETE_PAIRED_DEVICE: u8 = 0x26;
pub const CMD_GET_USB_IDENTITY: u8 = 0x27;
pub const CMD_SET_USB_IDENTITY: u8 = 0x28;

pub const MAX_PAIRED_DEVICES: usize = 60;
pub const PAIRED_NAME_MAX_LEN: usize = 20;

pub const RESET_FLAG_PAIRING: u8 = 0x01;
pub const RESET_FLAG_LED: u8 = 0x02;
pub const RESET_FLAG_FIDO: u8 = 0x04;
pub const RESET_FLAG_STORAGE: u8 = 0x08;

pub const RSP_ACK: u8 = 0x81;
pub const RSP_LED_CONFIG: u8 = 0x82;
pub const RSP_JIGGLER_STATE: u8 = 0x83;
pub const EVT_FIDO_PROMPT: u8 = 0x84;
pub const RSP_DRIVE_STATE: u8 = 0x85;
pub const RSP_SECTOR_DATA: u8 = 0x86;
pub const RSP_FIDO_INFO: u8 = 0x87;
pub const RSP_FIDO_CRED: u8 = 0x88;
pub const RSP_FIDO_SLOTS: u8 = 0x89;
pub const RSP_FIDO_STATE: u8 = 0x8A;
pub const RSP_OTA_INFO: u8 = 0x8B;
pub const RSP_DIAG_LOG: u8 = 0x8C;
pub const RSP_PAIRED_DEVICES: u8 = 0x8D;
pub const RSP_USB_IDENTITY: u8 = 0x8E;
pub const RSP_ERROR: u8 = 0x8F;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum UsbProfile {
    #[default]
    Normal = 0,
    StealthKeyboard = 1,
}

impl UsbProfile {
    pub fn from_u8(v: u8) -> Self {
        match v {
            1 => Self::StealthKeyboard,
            _ => Self::Normal,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct UsbIdentityConfig {
    pub profile: UsbProfile,
    pub hide_fido_in_stealth: bool,
}

impl UsbIdentityConfig {
    pub fn encode(&self) -> [u8; 2] {
        [
            self.profile as u8,
            if self.hide_fido_in_stealth { 1 } else { 0 },
        ]
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, CodecError> {
        if bytes.len() != 2 {
            return Err(CodecError::InvalidLength);
        }
        Ok(Self {
            profile: UsbProfile::from_u8(bytes[0]),
            hide_fido_in_stealth: bytes[1] != 0,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairedDeviceSummary {
    pub key_id: [u8; 8],
    pub name: HeaplessString<PAIRED_NAME_MAX_LEN>,
}

pub const LED_CONFIG_LEN: usize = 20;
pub const MOUSE_REPORT_LEN: usize = 5;
pub const JIGGLER_CONFIG_LEN: usize = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum FidoAction {
    MakeCredential = 1,
    GetAssertion = 2,
    Reset = 3,
    Dismiss = 4,
}

impl FidoAction {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            1 => Some(Self::MakeCredential),
            2 => Some(Self::GetAssertion),
            3 => Some(Self::Reset),
            4 => Some(Self::Dismiss),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum FidoDecision {
    Denied = 0,
    ApprovedUp = 1,
    ApprovedUv = 2,
}

impl FidoDecision {
    pub fn from_u8(v: u8) -> Self {
        match v {
            0 => Self::Denied,
            2 => Self::ApprovedUv,
            _ => Self::ApprovedUp,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FidoPrompt {
    pub action: FidoAction,
    pub rp_id: HeaplessString<64>,
    pub user_name: HeaplessString<64>,
    pub uv_required: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FidoInfo {
    pub resident_count: u8,
    pub max_resident: u8,
    pub sign_counter: u32,
    pub pin_set: bool,
    pub pin_retries: u8,
    pub biometric_uv_enabled: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OtaInfo {
    pub ota_supported: bool,
    pub active_slot: u8,
    pub board_id: u8,
    pub max_slot_size: u32,
    pub fw_major: u8,
    pub fw_minor: u8,
    pub fw_patch: u8,
    pub min_app_major: u8,
    pub min_app_minor: u8,
    pub min_app_patch: u8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(u8)]
pub enum DriveMode {
    #[default]
    Off = 0,
    InternalFlash = 1,
    DirectWifi = 2,
}

impl DriveMode {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0 => Some(Self::Off),
            1 => Some(Self::InternalFlash),
            2 => Some(Self::DirectWifi),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DriveState {
    pub mode: DriveMode,
    pub mounted: bool,
    pub wifi_ready: bool,
    pub disk_sectors: u32,
    pub ssid: HeaplessString<32>,
    pub pass: HeaplessString<32>,
    pub token: [u8; 16],
}

/// Relative USB HID mouse report + vertical wheel & horizontal AC pan.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct MouseReport {
    pub buttons: u8,
    pub dx: i8,
    pub dy: i8,
    pub wheel: i8,
    pub pan: i8,
}

impl MouseReport {
    pub fn encode(&self) -> [u8; MOUSE_REPORT_LEN] {
        [
            self.buttons,
            self.dx as u8,
            self.dy as u8,
            self.wheel as u8,
            self.pan as u8,
        ]
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, CodecError> {
        if bytes.len() != MOUSE_REPORT_LEN {
            return Err(CodecError::InvalidLength);
        }
        Ok(Self {
            buttons: bytes[0] & 0x07,
            dx: bytes[1] as i8,
            dy: bytes[2] as i8,
            wheel: bytes[3] as i8,
            pan: bytes[4] as i8,
        })
    }
}

/// Hardware mouse jiggler runtime configuration.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct JigglerConfig {
    pub enabled: bool,
    pub interval_secs: u8,
}

impl Default for JigglerConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            interval_secs: 30,
        }
    }
}

impl JigglerConfig {
    pub fn encode(&self) -> [u8; JIGGLER_CONFIG_LEN] {
        [
            if self.enabled { 1 } else { 0 },
            self.interval_secs.clamp(5, 255),
        ]
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, CodecError> {
        if bytes.len() != JIGGLER_CONFIG_LEN {
            return Err(CodecError::InvalidLength);
        }
        Ok(Self {
            enabled: bytes[0] != 0,
            interval_secs: bytes[1].clamp(5, 255),
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum LedMode {
    Normal = 0,
    ActivityOnly = 1,
    Off = 2,
}

impl LedMode {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0 => Some(Self::Normal),
            1 => Some(Self::ActivityOnly),
            2 => Some(Self::Off),
            _ => None,
        }
    }
}

/// Persistent WS2812B RGB LED configuration stored in ESP32-S3 flash.
/// Color slots:
/// - `[0]`: Idle (USB ready)
/// - `[1]`: Idle (No USB)
/// - `[2]`: BLE Connected
/// - `[3]`: Typing
/// - `[4]`: Pairing / Unpaired
/// - `[5]`: Auth Error
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LedConfig {
    pub mode: LedMode,
    pub brightness: u8,
    pub colors: [[u8; 3]; 6],
}

impl Default for LedConfig {
    fn default() -> Self {
        Self {
            mode: LedMode::Normal,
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

impl LedConfig {
    pub fn encode(&self) -> [u8; LED_CONFIG_LEN] {
        let mut out = [0u8; LED_CONFIG_LEN];
        out[0] = self.mode as u8;
        out[1] = self.brightness.clamp(5, 100);
        for (i, rgb) in self.colors.iter().enumerate() {
            let base = 2 + i * 3;
            out[base] = rgb[0];
            out[base + 1] = rgb[1];
            out[base + 2] = rgb[2];
        }
        out
    }

    pub fn decode(bytes: &[u8]) -> Result<Self, CodecError> {
        if bytes.len() != LED_CONFIG_LEN {
            return Err(CodecError::InvalidLength);
        }
        let mode = LedMode::from_u8(bytes[0]).ok_or(CodecError::UnknownTag)?;
        let brightness = bytes[1].clamp(5, 100);
        let mut colors = [[0u8; 3]; 6];
        for (i, rgb) in colors.iter_mut().enumerate() {
            let base = 2 + i * 3;
            rgb[0] = bytes[base];
            rgb[1] = bytes[base + 1];
            rgb[2] = bytes[base + 2];
        }
        Ok(Self {
            mode,
            brightness,
            colors,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Keystroke {
    pub modifier: u8,
    pub keycode: u8,
}

impl Zeroize for Keystroke {
    fn zeroize(&mut self) {
        self.modifier.zeroize();
        self.keycode.zeroize();
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum AckStatus {
    Ok = 0x00,
    Busy = 0x01,
    UsbNotReady = 0x02,
    Aborted = 0x03,
    InvalidCommand = 0x04,
    IncompatibleVersion = 0x05,
}

impl AckStatus {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0x00 => Some(Self::Ok),
            0x01 => Some(Self::Busy),
            0x02 => Some(Self::UsbNotReady),
            0x03 => Some(Self::Aborted),
            0x04 => Some(Self::InvalidCommand),
            0x05 => Some(Self::IncompatibleVersion),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Command<'a> {
    TypeKeystrokes {
        delay_ms: u8,
        /// Raw pairs `[modifier, keycode, ...]` of length `count * 2`.
        raw_pairs: &'a [u8],
        count: u16,
    },
    Ping,
    Abort,
    SetLedConfig(LedConfig),
    GetLedConfig,
    MouseReport(MouseReport),
    ConsumerKey(u16),
    SetJiggler(JigglerConfig),
    GetJiggler,
    FidoResponse(FidoDecision),
    SetDriveMode {
        mode: DriveMode,
        disk_size_mb: u16,
    },
    GetDriveState,
    StorageReadSector(u32),
    StorageWriteSector {
        lba: u32,
        data: &'a [u8],
    },
    StorageFormat,
    FidoListInfo,
    SetMouseEnabled(bool),
    FidoReadCred(u8),
    FidoListSlots,
    FidoDeleteCred(u8),
    FidoExportState,
    FidoImportState {
        master_secret: [u8; 32],
        sign_counter: u32,
        clear_creds: bool,
    },
    FidoImportCred {
        rp_id_hash: [u8; 32],
        cred_nonce: [u8; 16],
        user_id: &'a [u8],
        rp_id: &'a [u8],
        user_name: &'a [u8],
    },
    ResetDongle(u8),
    FidoSetPin(&'a [u8]),
    FidoSetUvConfig(bool),
    OtaInfo,
    OtaBegin {
        total_size: u32,
        sha256: [u8; 32],
    },
    OtaChunk {
        offset: u32,
        data: &'a [u8],
    },
    OtaFinish,
    OtaAbort,
    SetClientVersion {
        app_major: u8,
        app_minor: u8,
        app_patch: u8,
    },
    SetMouseConfig {
        smoothing: bool,
        low_latency: bool,
    },
    GetDiagLog {
        offset: u16,
    },
    ClearDiagLog,
    ListPairedDevices {
        offset: u8,
    },
    RenamePairedDevice {
        key_id: [u8; 8],
        name: HeaplessString<PAIRED_NAME_MAX_LEN>,
    },
    DeletePairedDevice {
        key_id: [u8; 8],
    },
    GetUsbIdentity,
    SetUsbIdentity(UsbIdentityConfig),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AckResponse {
    pub cmd_type: u8,
    pub status: AckStatus,
    pub usb_ready: bool,
    pub fw_major: u8,
    pub fw_minor: u8,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Response<'a> {
    Ack(AckResponse),
    LedConfig(LedConfig),
    JigglerState(JigglerConfig),
    FidoPrompt(FidoPrompt),
    DriveState(DriveState),
    SectorData { lba: u32, data: &'a [u8] },
    FidoInfo(FidoInfo),
    OtaInfo(OtaInfo),
    DiagLog {
        has_crash: bool,
        total_len: u16,
        offset: u16,
        data: &'a [u8],
    },
    UsbIdentity(UsbIdentityConfig),
    Error(u8),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CodecError {
    Empty,
    TooManyKeystrokes,
    Truncated,
    UnknownTag,
    InvalidLength,
    BufferFull,
}

pub fn encode_type_keystrokes<const N: usize>(
    delay_ms: u8,
    keystrokes: &[Keystroke],
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    if keystrokes.len() > MAX_KEYSTROKES {
        return Err(CodecError::TooManyKeystrokes);
    }
    let needed = 4 + keystrokes.len() * 2;
    if needed > N {
        return Err(CodecError::BufferFull);
    }
    out.clear();
    out.push(CMD_TYPE_KEYSTROKES).map_err(|_| CodecError::BufferFull)?;
    out.push(delay_ms).map_err(|_| CodecError::BufferFull)?;
    let count_le = (keystrokes.len() as u16).to_le_bytes();
    out.extend_from_slice(&count_le)
        .map_err(|_| CodecError::BufferFull)?;
    for ks in keystrokes {
        out.push(ks.modifier).map_err(|_| CodecError::BufferFull)?;
        out.push(ks.keycode).map_err(|_| CodecError::BufferFull)?;
    }
    Ok(())
}

pub fn decode_command(data: &[u8]) -> Result<Command<'_>, CodecError> {
    if data.is_empty() {
        return Err(CodecError::Empty);
    }
    match data[0] {
        CMD_TYPE_KEYSTROKES => {
            if data.len() < 4 {
                return Err(CodecError::Truncated);
            }
            let delay_ms = data[1];
            let count = u16::from_le_bytes([data[2], data[3]]);
            if (count as usize) > MAX_KEYSTROKES {
                return Err(CodecError::TooManyKeystrokes);
            }
            let expected_len = 4 + (count as usize) * 2;
            if data.len() != expected_len {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::TypeKeystrokes {
                delay_ms,
                raw_pairs: &data[4..],
                count,
            })
        }
        CMD_PING => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::Ping)
        }
        CMD_ABORT => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::Abort)
        }
        CMD_SET_LED_CONFIG => {
            if data.len() != 1 + LED_CONFIG_LEN {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::SetLedConfig(LedConfig::decode(&data[1..])?))
        }
        CMD_GET_LED_CONFIG => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::GetLedConfig)
        }
        CMD_MOUSE_REPORT => {
            if data.len() != 1 + MOUSE_REPORT_LEN {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::MouseReport(MouseReport::decode(&data[1..])?))
        }
        CMD_CONSUMER_KEY => {
            if data.len() != 3 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::ConsumerKey(u16::from_le_bytes([data[1], data[2]])))
        }
        CMD_SET_JIGGLER => {
            if data.len() != 1 + JIGGLER_CONFIG_LEN {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::SetJiggler(JigglerConfig::decode(&data[1..])?))
        }
        CMD_GET_JIGGLER => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::GetJiggler)
        }
        CMD_FIDO_RESPONSE => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoResponse(FidoDecision::from_u8(data[1])))
        }
        CMD_SET_DRIVE_MODE => {
            if data.len() != 4 {
                return Err(CodecError::InvalidLength);
            }
            let mode = DriveMode::from_u8(data[1]).ok_or(CodecError::UnknownTag)?;
            let disk_size_mb = u16::from_le_bytes([data[2], data[3]]);
            Ok(Command::SetDriveMode { mode, disk_size_mb })
        }
        CMD_GET_DRIVE_STATE => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::GetDriveState)
        }
        CMD_STORAGE_READ_SECTOR => {
            if data.len() != 5 {
                return Err(CodecError::InvalidLength);
            }
            let lba = u32::from_le_bytes([data[1], data[2], data[3], data[4]]);
            Ok(Command::StorageReadSector(lba))
        }
        CMD_STORAGE_WRITE_SECTOR => {
            if data.len() != 5 + SECTOR_SIZE {
                return Err(CodecError::InvalidLength);
            }
            let lba = u32::from_le_bytes([data[1], data[2], data[3], data[4]]);
            Ok(Command::StorageWriteSector {
                lba,
                data: &data[5..],
            })
        }
        CMD_STORAGE_FORMAT => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::StorageFormat)
        }
        CMD_FIDO_LIST_INFO => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoListInfo)
        }
        CMD_SET_MOUSE_ENABLED => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::SetMouseEnabled(data[1] != 0))
        }
        CMD_FIDO_READ_CRED => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoReadCred(data[1]))
        }
        CMD_FIDO_LIST_SLOTS => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoListSlots)
        }
        CMD_FIDO_DELETE_CRED => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoDeleteCred(data[1]))
        }
        CMD_FIDO_EXPORT_STATE => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoExportState)
        }
        CMD_FIDO_IMPORT_STATE => {
            if data.len() != 38 {
                return Err(CodecError::InvalidLength);
            }
            let mut master_secret = [0u8; 32];
            master_secret.copy_from_slice(&data[1..33]);
            let sign_counter = u32::from_le_bytes([data[33], data[34], data[35], data[36]]);
            let clear_creds = data[37] != 0;
            Ok(Command::FidoImportState {
                master_secret,
                sign_counter,
                clear_creds,
            })
        }
        CMD_FIDO_IMPORT_CRED => {
            if data.len() < 52 {
                return Err(CodecError::Truncated);
            }
            let mut rp_id_hash = [0u8; 32];
            let mut cred_nonce = [0u8; 16];
            rp_id_hash.copy_from_slice(&data[1..33]);
            cred_nonce.copy_from_slice(&data[33..49]);
            let mut pos = 49;
            let u_len = data[pos] as usize;
            pos += 1;
            if u_len > 32 || pos + u_len + 2 > data.len() {
                return Err(CodecError::InvalidLength);
            }
            let user_id = &data[pos..pos + u_len];
            pos += u_len;
            let r_len = data[pos] as usize;
            pos += 1;
            if r_len > 48 || pos + r_len + 1 > data.len() {
                return Err(CodecError::InvalidLength);
            }
            let rp_id = &data[pos..pos + r_len];
            pos += r_len;
            let n_len = data[pos] as usize;
            pos += 1;
            if n_len > 48 || pos + n_len != data.len() {
                return Err(CodecError::InvalidLength);
            }
            let user_name = &data[pos..pos + n_len];
            Ok(Command::FidoImportCred {
                rp_id_hash,
                cred_nonce,
                user_id,
                rp_id,
                user_name,
            })
        }
        CMD_RESET_DONGLE => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::ResetDongle(data[1]))
        }
        CMD_FIDO_SET_PIN => {
            if data.len() < 2 {
                return Err(CodecError::Truncated);
            }
            let pin_len = data[1] as usize;
            if data.len() != 2 + pin_len || (pin_len != 0 && !(4..=63).contains(&pin_len)) {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoSetPin(&data[2..]))
        }
        CMD_FIDO_SET_UV_CONFIG => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::FidoSetUvConfig(data[1] != 0))
        }
        CMD_OTA_INFO => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::OtaInfo)
        }
        CMD_OTA_BEGIN => {
            if data.len() != 37 {
                return Err(CodecError::InvalidLength);
            }
            let total_size = u32::from_le_bytes([data[1], data[2], data[3], data[4]]);
            let mut sha256 = [0u8; 32];
            sha256.copy_from_slice(&data[5..37]);
            Ok(Command::OtaBegin { total_size, sha256 })
        }
        CMD_OTA_CHUNK => {
            if data.len() < 6 || data.len() > 5 + SECTOR_SIZE {
                return Err(CodecError::InvalidLength);
            }
            let offset = u32::from_le_bytes([data[1], data[2], data[3], data[4]]);
            Ok(Command::OtaChunk {
                offset,
                data: &data[5..],
            })
        }
        CMD_OTA_FINISH => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::OtaFinish)
        }
        CMD_OTA_ABORT => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::OtaAbort)
        }
        CMD_SET_CLIENT_VERSION => {
            if data.len() != 3 && data.len() != 4 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::SetClientVersion {
                app_major: data[1],
                app_minor: data[2],
                app_patch: if data.len() == 4 { data[3] } else { 0 },
            })
        }
        CMD_SET_MOUSE_CONFIG => {
            if data.len() != 3 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::SetMouseConfig {
                smoothing: data[1] != 0,
                low_latency: data[2] != 0,
            })
        }
        CMD_GET_DIAG_LOG => {
            if data.len() != 3 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::GetDiagLog {
                offset: u16::from_le_bytes([data[1], data[2]]),
            })
        }
        CMD_CLEAR_DIAG_LOG => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::ClearDiagLog)
        }
        CMD_LIST_PAIRED_DEVICES => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::ListPairedDevices { offset: data[1] })
        }
        CMD_RENAME_PAIRED_DEVICE => {
            if data.len() < 10 {
                return Err(CodecError::InvalidLength);
            }
            let mut key_id = [0u8; 8];
            key_id.copy_from_slice(&data[1..9]);
            let name_len = (data[9] as usize).min(PAIRED_NAME_MAX_LEN);
            if data.len() != 10 + name_len {
                return Err(CodecError::InvalidLength);
            }
            let mut name: HeaplessString<PAIRED_NAME_MAX_LEN> = HeaplessString::new();
            if let Ok(s) = core::str::from_utf8(&data[10..10 + name_len]) {
                let _ = name.push_str(s);
            } else {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::RenamePairedDevice { key_id, name })
        }
        CMD_DELETE_PAIRED_DEVICE => {
            if data.len() != 9 {
                return Err(CodecError::InvalidLength);
            }
            let mut key_id = [0u8; 8];
            key_id.copy_from_slice(&data[1..9]);
            Ok(Command::DeletePairedDevice { key_id })
        }
        CMD_GET_USB_IDENTITY => {
            if data.len() != 1 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::GetUsbIdentity)
        }
        CMD_SET_USB_IDENTITY => {
            if data.len() != 3 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Command::SetUsbIdentity(UsbIdentityConfig::decode(&data[1..3])?))
        }
        _ => Err(CodecError::UnknownTag),
    }
}

pub fn encode_set_client_version(app_major: u8, app_minor: u8) -> [u8; 3] {
    [CMD_SET_CLIENT_VERSION, app_major, app_minor]
}

pub fn encode_set_mouse_config(smoothing: bool, low_latency: bool) -> [u8; 3] {
    [CMD_SET_MOUSE_CONFIG, smoothing as u8, low_latency as u8]
}

pub fn encode_get_diag_log(offset: u16) -> [u8; 3] {
    let le = offset.to_le_bytes();
    [CMD_GET_DIAG_LOG, le[0], le[1]]
}

pub fn encode_diag_log_response<const N: usize>(
    has_crash: bool,
    total_len: u16,
    offset: u16,
    chunk: &[u8],
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    out.clear();
    out.push(RSP_DIAG_LOG).map_err(|_| CodecError::BufferFull)?;
    out.push(if has_crash { 1 } else { 0 })
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&total_len.to_le_bytes())
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&offset.to_le_bytes())
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(chunk)
        .map_err(|_| CodecError::BufferFull)?;
    Ok(())
}

pub fn encode_list_paired_devices(offset: u8) -> [u8; 2] {
    [CMD_LIST_PAIRED_DEVICES, offset]
}

pub fn encode_rename_paired_device<const N: usize>(
    key_id: &[u8; 8],
    name: &str,
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    let mut trunc = name.as_bytes();
    if trunc.len() > PAIRED_NAME_MAX_LEN {
        let mut end = PAIRED_NAME_MAX_LEN;
        while end > 0 && (trunc[end] & 0xC0) == 0x80 {
            end -= 1;
        }
        trunc = &trunc[..end];
    }
    out.clear();
    out.push(CMD_RENAME_PAIRED_DEVICE)
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(key_id)
        .map_err(|_| CodecError::BufferFull)?;
    out.push(trunc.len() as u8)
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(trunc)
        .map_err(|_| CodecError::BufferFull)?;
    Ok(())
}

pub fn encode_delete_paired_device(key_id: &[u8; 8]) -> [u8; 9] {
    let mut out = [0u8; 9];
    out[0] = CMD_DELETE_PAIRED_DEVICE;
    out[1..9].copy_from_slice(key_id);
    out
}

pub fn encode_set_usb_identity(cfg: &UsbIdentityConfig) -> [u8; 3] {
    let e = cfg.encode();
    [CMD_SET_USB_IDENTITY, e[0], e[1]]
}

pub fn encode_usb_identity_response(cfg: &UsbIdentityConfig) -> [u8; 3] {
    let e = cfg.encode();
    [RSP_USB_IDENTITY, e[0], e[1]]
}

/// Wire format:
/// `[0x8D | total_count(1) | max_slots(1) | offset(1) | current_key_id(8) | count(1) | entries...]`
/// where each entry is `[key_id(8) | name_len(1) | name_utf8(name_len)]`.
pub fn encode_paired_devices_response<const N: usize>(
    total_count: u8,
    max_slots: u8,
    offset: u8,
    current_key_id: &[u8; 8],
    items: &[PairedDeviceSummary],
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    out.clear();
    out.push(RSP_PAIRED_DEVICES)
        .map_err(|_| CodecError::BufferFull)?;
    out.push(total_count).map_err(|_| CodecError::BufferFull)?;
    out.push(max_slots).map_err(|_| CodecError::BufferFull)?;
    out.push(offset).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(current_key_id)
        .map_err(|_| CodecError::BufferFull)?;
    let count = items.len().min(u8::MAX as usize);
    out.push(count as u8).map_err(|_| CodecError::BufferFull)?;
    for item in items.iter().take(count) {
        let nb = item.name.as_bytes();
        let nlen = nb.len().min(PAIRED_NAME_MAX_LEN);
        out.extend_from_slice(&item.key_id)
            .map_err(|_| CodecError::BufferFull)?;
        out.push(nlen as u8).map_err(|_| CodecError::BufferFull)?;
        out.extend_from_slice(&nb[..nlen])
            .map_err(|_| CodecError::BufferFull)?;
    }
    Ok(())
}

pub fn encode_set_mouse_enabled(enabled: bool) -> [u8; 2] {
    [CMD_SET_MOUSE_ENABLED, enabled as u8]
}

pub fn encode_fido_prompt<const N: usize>(
    prompt: &FidoPrompt,
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    out.clear();
    let rp_bytes = prompt.rp_id.as_bytes();
    let user_bytes = prompt.user_name.as_bytes();
    let rp_len = rp_bytes.len().min(64);
    let user_len = user_bytes.len().min(64);
    out.push(EVT_FIDO_PROMPT).map_err(|_| CodecError::BufferFull)?;
    out.push(prompt.action as u8).map_err(|_| CodecError::BufferFull)?;
    out.push(rp_len as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&rp_bytes[..rp_len])
        .map_err(|_| CodecError::BufferFull)?;
    out.push(user_len as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&user_bytes[..user_len])
        .map_err(|_| CodecError::BufferFull)?;
    out.push(if prompt.uv_required { 1 } else { 0 })
        .map_err(|_| CodecError::BufferFull)?;
    Ok(())
}

pub fn encode_drive_state<const N: usize>(
    state: &DriveState,
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    out.clear();
    let ssid = state.ssid.as_bytes();
    let pass = state.pass.as_bytes();
    let ssid_len = ssid.len().min(32);
    let pass_len = pass.len().min(32);
    out.push(RSP_DRIVE_STATE).map_err(|_| CodecError::BufferFull)?;
    out.push(state.mode as u8).map_err(|_| CodecError::BufferFull)?;
    out.push(if state.mounted { 1 } else { 0 })
        .map_err(|_| CodecError::BufferFull)?;
    out.push(if state.wifi_ready { 1 } else { 0 })
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&state.disk_sectors.to_le_bytes())
        .map_err(|_| CodecError::BufferFull)?;
    out.push(ssid_len as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&ssid[..ssid_len])
        .map_err(|_| CodecError::BufferFull)?;
    out.push(pass_len as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&pass[..pass_len])
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&state.token)
        .map_err(|_| CodecError::BufferFull)?;
    Ok(())
}

pub fn encode_sector_data_response<const N: usize>(
    lba: u32,
    sector: &[u8; SECTOR_SIZE],
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    out.clear();
    out.push(RSP_SECTOR_DATA).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&lba.to_le_bytes())
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(sector)
        .map_err(|_| CodecError::BufferFull)?;
    Ok(())
}

pub fn encode_fido_info_response(info: &FidoInfo) -> [u8; 10] {
    let cnt = info.sign_counter.to_le_bytes();
    [
        RSP_FIDO_INFO,
        info.resident_count,
        info.max_resident,
        cnt[0],
        cnt[1],
        cnt[2],
        cnt[3],
        if info.pin_set { 1 } else { 0 },
        info.pin_retries,
        if info.biometric_uv_enabled { 1 } else { 0 },
    ]
}

pub fn encode_ota_info_response(info: &OtaInfo) -> [u8; 14] {
    let sz = info.max_slot_size.to_le_bytes();
    [
        RSP_OTA_INFO,
        if info.ota_supported { 1 } else { 0 },
        info.active_slot,
        info.board_id,
        sz[0],
        sz[1],
        sz[2],
        sz[3],
        info.fw_major,
        info.fw_minor,
        info.min_app_major,
        info.min_app_minor,
        info.fw_patch,
        info.min_app_patch,
    ]
}

pub fn encode_fido_slots_response<const N: usize>(
    max_slots: u8,
    occupied: &[u8],
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    out.clear();
    let count = occupied.len().min(255);
    out.push(RSP_FIDO_SLOTS).map_err(|_| CodecError::BufferFull)?;
    out.push(max_slots).map_err(|_| CodecError::BufferFull)?;
    out.push(count as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&occupied[..count])
        .map_err(|_| CodecError::BufferFull)?;
    Ok(())
}

pub fn encode_fido_cred_empty(slot: u8) -> [u8; 3] {
    [RSP_FIDO_CRED, slot, 0]
}

pub fn encode_fido_cred_response<const N: usize>(
    slot: u8,
    rp_id_hash: &[u8; 32],
    cred_nonce: &[u8; 16],
    user_id: &[u8],
    rp_id: &[u8],
    user_name: &[u8],
    out: &mut Vec<u8, N>,
) -> Result<(), CodecError> {
    let u_len = user_id.len().min(32);
    let r_len = rp_id.len().min(48);
    let n_len = user_name.len().min(48);
    out.clear();
    out.push(RSP_FIDO_CRED).map_err(|_| CodecError::BufferFull)?;
    out.push(slot).map_err(|_| CodecError::BufferFull)?;
    out.push(1).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(rp_id_hash)
        .map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(cred_nonce)
        .map_err(|_| CodecError::BufferFull)?;
    out.push(u_len as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&user_id[..u_len])
        .map_err(|_| CodecError::BufferFull)?;
    out.push(r_len as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&rp_id[..r_len])
        .map_err(|_| CodecError::BufferFull)?;
    out.push(n_len as u8).map_err(|_| CodecError::BufferFull)?;
    out.extend_from_slice(&user_name[..n_len])
        .map_err(|_| CodecError::BufferFull)?;
    Ok(())
}

pub fn encode_fido_state_response(master_secret: &[u8; 32], sign_counter: u32) -> [u8; 37] {
    let mut out = [0u8; 37];
    out[0] = RSP_FIDO_STATE;
    out[1..33].copy_from_slice(master_secret);
    out[33..37].copy_from_slice(&sign_counter.to_le_bytes());
    out
}

pub fn encode_set_led_config(cfg: &LedConfig) -> [u8; 1 + LED_CONFIG_LEN] {
    let mut out = [0u8; 1 + LED_CONFIG_LEN];
    out[0] = CMD_SET_LED_CONFIG;
    out[1..].copy_from_slice(&cfg.encode());
    out
}

pub fn encode_led_config_response(cfg: &LedConfig) -> [u8; 1 + LED_CONFIG_LEN] {
    let mut out = [0u8; 1 + LED_CONFIG_LEN];
    out[0] = RSP_LED_CONFIG;
    out[1..].copy_from_slice(&cfg.encode());
    out
}

pub fn encode_mouse_report(report: &MouseReport) -> [u8; 1 + MOUSE_REPORT_LEN] {
    let mut out = [0u8; 1 + MOUSE_REPORT_LEN];
    out[0] = CMD_MOUSE_REPORT;
    out[1..].copy_from_slice(&report.encode());
    out
}

pub fn encode_consumer_key(usage_id: u16) -> [u8; 3] {
    let le = usage_id.to_le_bytes();
    [CMD_CONSUMER_KEY, le[0], le[1]]
}

pub fn encode_set_jiggler(cfg: &JigglerConfig) -> [u8; 1 + JIGGLER_CONFIG_LEN] {
    let mut out = [0u8; 1 + JIGGLER_CONFIG_LEN];
    out[0] = CMD_SET_JIGGLER;
    out[1..].copy_from_slice(&cfg.encode());
    out
}

pub fn encode_jiggler_state_response(cfg: &JigglerConfig) -> [u8; 1 + JIGGLER_CONFIG_LEN] {
    let mut out = [0u8; 1 + JIGGLER_CONFIG_LEN];
    out[0] = RSP_JIGGLER_STATE;
    out[1..].copy_from_slice(&cfg.encode());
    out
}

pub fn encode_ack(ack: AckResponse) -> [u8; 6] {
    [
        RSP_ACK,
        ack.cmd_type,
        ack.status as u8,
        if ack.usb_ready { 1 } else { 0 },
        ack.fw_major,
        ack.fw_minor,
    ]
}

pub fn encode_error(code: u8) -> [u8; 2] {
    [RSP_ERROR, code]
}

pub fn decode_response(data: &[u8]) -> Result<Response<'_>, CodecError> {
    if data.is_empty() {
        return Err(CodecError::Empty);
    }
    match data[0] {
        RSP_ACK => {
            if data.len() != 6 {
                return Err(CodecError::InvalidLength);
            }
            let status = AckStatus::from_u8(data[2]).ok_or(CodecError::UnknownTag)?;
            Ok(Response::Ack(AckResponse {
                cmd_type: data[1],
                status,
                usb_ready: data[3] != 0,
                fw_major: data[4],
                fw_minor: data[5],
            }))
        }
        RSP_LED_CONFIG => {
            if data.len() != 1 + LED_CONFIG_LEN {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::LedConfig(LedConfig::decode(&data[1..])?))
        }
        RSP_JIGGLER_STATE => {
            if data.len() != 1 + JIGGLER_CONFIG_LEN {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::JigglerState(JigglerConfig::decode(&data[1..])?))
        }
        EVT_FIDO_PROMPT => {
            if data.len() < 4 {
                return Err(CodecError::Truncated);
            }
            let action = FidoAction::from_u8(data[1]).ok_or(CodecError::UnknownTag)?;
            let rp_len = data[2] as usize;
            let mut pos = 3;
            if rp_len > 64 || pos + rp_len + 1 > data.len() {
                return Err(CodecError::InvalidLength);
            }
            let rp_str = core::str::from_utf8(&data[pos..pos + rp_len])
                .map_err(|_| CodecError::UnknownTag)?;
            pos += rp_len;
            let user_len = data[pos] as usize;
            pos += 1;
            if user_len > 64 || (pos + user_len != data.len() && pos + user_len + 1 != data.len()) {
                return Err(CodecError::InvalidLength);
            }
            let user_str = core::str::from_utf8(&data[pos..pos + user_len])
                .map_err(|_| CodecError::UnknownTag)?;
            pos += user_len;
            let uv_required = if pos < data.len() { data[pos] != 0 } else { false };
            let mut rp_id = HeaplessString::new();
            let _ = rp_id.push_str(rp_str);
            let mut user_name = HeaplessString::new();
            let _ = user_name.push_str(user_str);
            Ok(Response::FidoPrompt(FidoPrompt {
                action,
                rp_id,
                user_name,
                uv_required,
            }))
        }
        RSP_DRIVE_STATE => {
            if data.len() < 10 + 16 {
                return Err(CodecError::Truncated);
            }
            let mode = DriveMode::from_u8(data[1]).ok_or(CodecError::UnknownTag)?;
            let mounted = data[2] != 0;
            let wifi_ready = data[3] != 0;
            let disk_sectors = u32::from_le_bytes([data[4], data[5], data[6], data[7]]);
            let ssid_len = data[8] as usize;
            let mut pos = 9;
            if ssid_len > 32 || pos + ssid_len + 1 + 16 > data.len() {
                return Err(CodecError::InvalidLength);
            }
            let ssid_str = core::str::from_utf8(&data[pos..pos + ssid_len])
                .map_err(|_| CodecError::UnknownTag)?;
            pos += ssid_len;
            let pass_len = data[pos] as usize;
            pos += 1;
            if pass_len > 32 || pos + pass_len + 16 != data.len() {
                return Err(CodecError::InvalidLength);
            }
            let pass_str = core::str::from_utf8(&data[pos..pos + pass_len])
                .map_err(|_| CodecError::UnknownTag)?;
            pos += pass_len;
            let mut token = [0u8; 16];
            token.copy_from_slice(&data[pos..pos + 16]);
            let mut ssid = HeaplessString::new();
            let _ = ssid.push_str(ssid_str);
            let mut pass = HeaplessString::new();
            let _ = pass.push_str(pass_str);
            Ok(Response::DriveState(DriveState {
                mode,
                mounted,
                wifi_ready,
                disk_sectors,
                ssid,
                pass,
                token,
            }))
        }
        RSP_SECTOR_DATA => {
            if data.len() != 5 + SECTOR_SIZE {
                return Err(CodecError::InvalidLength);
            }
            let lba = u32::from_le_bytes([data[1], data[2], data[3], data[4]]);
            Ok(Response::SectorData {
                lba,
                data: &data[5..],
            })
        }
        RSP_FIDO_INFO => {
            if data.len() != 7 && data.len() != 10 {
                return Err(CodecError::InvalidLength);
            }
            let (pin_set, pin_retries, biometric_uv_enabled) = if data.len() == 10 {
                (data[7] != 0, data[8], data[9] != 0)
            } else {
                (false, 8, true)
            };
            Ok(Response::FidoInfo(FidoInfo {
                resident_count: data[1],
                max_resident: data[2],
                sign_counter: u32::from_le_bytes([data[3], data[4], data[5], data[6]]),
                pin_set,
                pin_retries,
                biometric_uv_enabled,
            }))
        }
        RSP_OTA_INFO => {
            if data.len() != 10 && data.len() < 12 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::OtaInfo(OtaInfo {
                ota_supported: data[1] != 0,
                active_slot: data[2],
                board_id: data[3],
                max_slot_size: u32::from_le_bytes([data[4], data[5], data[6], data[7]]),
                fw_major: data[8],
                fw_minor: data[9],
                fw_patch: if data.len() >= 14 { data[12] } else { 0 },
                min_app_major: if data.len() >= 12 { data[10] } else { 0 },
                min_app_minor: if data.len() >= 12 { data[11] } else { 0 },
                min_app_patch: if data.len() >= 14 { data[13] } else { 0 },
            }))
        }
        RSP_DIAG_LOG => {
            if data.len() < 6 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::DiagLog {
                has_crash: data[1] != 0,
                total_len: u16::from_le_bytes([data[2], data[3]]),
                offset: u16::from_le_bytes([data[4], data[5]]),
                data: &data[6..],
            })
        }
        RSP_USB_IDENTITY => {
            if data.len() != 3 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::UsbIdentity(UsbIdentityConfig::decode(&data[1..3])?))
        }
        RSP_ERROR => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::Error(data[1]))
        }
        _ => Err(CodecError::UnknownTag),
    }
}
