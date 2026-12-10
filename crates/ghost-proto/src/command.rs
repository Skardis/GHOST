use heapless::Vec;
use zeroize::Zeroize;

pub const MAX_KEYSTROKES: usize = 512;
pub const PAUSE_MODIFIER: u8 = 0xFF;

pub const CMD_TYPE_KEYSTROKES: u8 = 0x01;
pub const CMD_PING: u8 = 0x02;
pub const CMD_ABORT: u8 = 0x03;
pub const CMD_SET_LED_CONFIG: u8 = 0x04;
pub const CMD_GET_LED_CONFIG: u8 = 0x05;

pub const RSP_ACK: u8 = 0x81;
pub const RSP_LED_CONFIG: u8 = 0x82;
pub const RSP_ERROR: u8 = 0x8F;

pub const LED_CONFIG_LEN: usize = 20;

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
}

impl AckStatus {
    pub fn from_u8(v: u8) -> Option<Self> {
        match v {
            0x00 => Some(Self::Ok),
            0x01 => Some(Self::Busy),
            0x02 => Some(Self::UsbNotReady),
            0x03 => Some(Self::Aborted),
            0x04 => Some(Self::InvalidCommand),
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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AckResponse {
    pub cmd_type: u8,
    pub status: AckStatus,
    pub usb_ready: bool,
    pub fw_major: u8,
    pub fw_minor: u8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Response {
    Ack(AckResponse),
    LedConfig(LedConfig),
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
        _ => Err(CodecError::UnknownTag),
    }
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

pub fn decode_response(data: &[u8]) -> Result<Response, CodecError> {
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
        RSP_ERROR => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::Error(data[1]))
        }
        _ => Err(CodecError::UnknownTag),
    }
}
