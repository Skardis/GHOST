use heapless::Vec;
use zeroize::Zeroize;

pub const MAX_KEYSTROKES: usize = 512;
pub const PAUSE_MODIFIER: u8 = 0xFF;

pub const CMD_TYPE_KEYSTROKES: u8 = 0x01;
pub const CMD_PING: u8 = 0x02;
pub const CMD_ABORT: u8 = 0x03;

pub const RSP_ACK: u8 = 0x81;
pub const RSP_ERROR: u8 = 0x8F;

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
        _ => Err(CodecError::UnknownTag),
    }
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
        RSP_ERROR => {
            if data.len() != 2 {
                return Err(CodecError::InvalidLength);
            }
            Ok(Response::Error(data[1]))
        }
        _ => Err(CodecError::UnknownTag),
    }
}
