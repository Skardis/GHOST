/// Minimal canonical `no_std` CBOR encoder & decoder tailored for CTAP2 / WebAuthn.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CborError {
    BufferTooSmall,
    UnexpectedEof,
    InvalidType,
    InvalidUtf8,
    IndefiniteLengthUnsupported,
    NestingTooDeep,
}

pub struct CborWriter<'a> {
    buf: &'a mut [u8],
    pos: usize,
}

impl<'a> CborWriter<'a> {
    pub fn new(buf: &'a mut [u8]) -> Self {
        Self { buf, pos: 0 }
    }

    pub fn len(&self) -> usize {
        self.pos
    }

    pub fn is_empty(&self) -> bool {
        self.pos == 0
    }

    pub fn as_bytes(&self) -> &[u8] {
        &self.buf[..self.pos]
    }

    fn push_byte(&mut self, b: u8) -> Result<(), CborError> {
        if self.pos >= self.buf.len() {
            return Err(CborError::BufferTooSmall);
        }
        self.buf[self.pos] = b;
        self.pos += 1;
        Ok(())
    }

    fn push_slice(&mut self, s: &[u8]) -> Result<(), CborError> {
        if self.pos + s.len() > self.buf.len() {
            return Err(CborError::BufferTooSmall);
        }
        self.buf[self.pos..self.pos + s.len()].copy_from_slice(s);
        self.pos += s.len();
        Ok(())
    }

    fn write_type_and_val(&mut self, major: u8, val: u64) -> Result<(), CborError> {
        let prefix = (major & 0x07) << 5;
        if val < 24 {
            self.push_byte(prefix | (val as u8))
        } else if val <= u8::MAX as u64 {
            self.push_byte(prefix | 24)?;
            self.push_byte(val as u8)
        } else if val <= u16::MAX as u64 {
            self.push_byte(prefix | 25)?;
            self.push_slice(&(val as u16).to_be_bytes())
        } else if val <= u32::MAX as u64 {
            self.push_byte(prefix | 26)?;
            self.push_slice(&(val as u32).to_be_bytes())
        } else {
            self.push_byte(prefix | 27)?;
            self.push_slice(&val.to_be_bytes())
        }
    }

    pub fn write_uint(&mut self, val: u64) -> Result<(), CborError> {
        self.write_type_and_val(0, val)
    }

    pub fn write_int(&mut self, val: i64) -> Result<(), CborError> {
        if val >= 0 {
            self.write_type_and_val(0, val as u64)
        } else {
            let enc = (-1i128 - val as i128) as u64;
            self.write_type_and_val(1, enc)
        }
    }

    pub fn write_bool(&mut self, b: bool) -> Result<(), CborError> {
        self.push_byte(if b { 0xF5 } else { 0xF4 })
    }

    pub fn write_bytes(&mut self, bytes: &[u8]) -> Result<(), CborError> {
        self.write_type_and_val(2, bytes.len() as u64)?;
        self.push_slice(bytes)
    }

    pub fn write_text(&mut self, s: &str) -> Result<(), CborError> {
        self.write_type_and_val(3, s.len() as u64)?;
        self.push_slice(s.as_bytes())
    }

    pub fn write_array_header(&mut self, len: usize) -> Result<(), CborError> {
        self.write_type_and_val(4, len as u64)
    }

    pub fn write_map_header(&mut self, len: usize) -> Result<(), CborError> {
        self.write_type_and_val(5, len as u64)
    }
}

pub struct CborReader<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> CborReader<'a> {
    pub fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }

    pub fn remaining(&self) -> usize {
        self.data.len().saturating_sub(self.pos)
    }

    fn read_byte(&mut self) -> Result<u8, CborError> {
        if self.pos >= self.data.len() {
            return Err(CborError::UnexpectedEof);
        }
        let b = self.data[self.pos];
        self.pos += 1;
        Ok(b)
    }

    fn read_slice(&mut self, len: usize) -> Result<&'a [u8], CborError> {
        if self.pos.checked_add(len).map_or(true, |end| end > self.data.len()) {
            return Err(CborError::UnexpectedEof);
        }
        let s = &self.data[self.pos..self.pos + len];
        self.pos += len;
        Ok(s)
    }

    pub fn peek_major(&self) -> Result<u8, CborError> {
        if self.pos >= self.data.len() {
            return Err(CborError::UnexpectedEof);
        }
        Ok(self.data[self.pos] >> 5)
    }

    fn read_type_and_arg(&mut self) -> Result<(u8, u8, u64), CborError> {
        let initial = self.read_byte()?;
        let major = initial >> 5;
        let info = initial & 0x1F;
        let val = match info {
            0..=23 => info as u64,
            24 => self.read_byte()? as u64,
            25 => {
                let s = self.read_slice(2)?;
                u16::from_be_bytes([s[0], s[1]]) as u64
            }
            26 => {
                let s = self.read_slice(4)?;
                u32::from_be_bytes([s[0], s[1], s[2], s[3]]) as u64
            }
            27 => {
                let s = self.read_slice(8)?;
                u64::from_be_bytes([s[0], s[1], s[2], s[3], s[4], s[5], s[6], s[7]])
            }
            31 => return Err(CborError::IndefiniteLengthUnsupported),
            _ => return Err(CborError::InvalidType),
        };
        Ok((major, info, val))
    }

    pub fn read_uint(&mut self) -> Result<u64, CborError> {
        let (major, _, val) = self.read_type_and_arg()?;
        if major != 0 {
            return Err(CborError::InvalidType);
        }
        Ok(val)
    }

    pub fn read_int(&mut self) -> Result<i64, CborError> {
        let (major, _, val) = self.read_type_and_arg()?;
        match major {
            0 => i64::try_from(val).map_err(|_| CborError::InvalidType),
            1 => {
                let neg = -1i128 - (val as i128);
                i64::try_from(neg).map_err(|_| CborError::InvalidType)
            }
            _ => Err(CborError::InvalidType),
        }
    }

    pub fn read_bool(&mut self) -> Result<bool, CborError> {
        let b = self.read_byte()?;
        match b {
            0xF4 => Ok(false),
            0xF5 => Ok(true),
            _ => Err(CborError::InvalidType),
        }
    }

    pub fn read_bytes(&mut self) -> Result<&'a [u8], CborError> {
        let (major, _, val) = self.read_type_and_arg()?;
        if major != 2 {
            return Err(CborError::InvalidType);
        }
        let len = usize::try_from(val).map_err(|_| CborError::UnexpectedEof)?;
        self.read_slice(len)
    }

    pub fn read_text(&mut self) -> Result<&'a str, CborError> {
        let (major, _, val) = self.read_type_and_arg()?;
        if major != 3 {
            return Err(CborError::InvalidType);
        }
        let len = usize::try_from(val).map_err(|_| CborError::UnexpectedEof)?;
        let bytes = self.read_slice(len)?;
        core::str::from_utf8(bytes).map_err(|_| CborError::InvalidUtf8)
    }

    pub fn read_array_header(&mut self) -> Result<usize, CborError> {
        let (major, _, val) = self.read_type_and_arg()?;
        if major != 4 {
            return Err(CborError::InvalidType);
        }
        usize::try_from(val).map_err(|_| CborError::UnexpectedEof)
    }

    pub fn read_map_header(&mut self) -> Result<usize, CborError> {
        let (major, _, val) = self.read_type_and_arg()?;
        if major != 5 {
            return Err(CborError::InvalidType);
        }
        usize::try_from(val).map_err(|_| CborError::UnexpectedEof)
    }

    pub fn skip_value(&mut self) -> Result<(), CborError> {
        self.skip_depth(0)
    }

    fn skip_depth(&mut self, depth: u8) -> Result<(), CborError> {
        if depth > 16 {
            return Err(CborError::NestingTooDeep);
        }
        let (major, _info, val) = self.read_type_and_arg()?;
        match major {
            0 | 1 | 7 => Ok(()),
            2 | 3 => {
                let len = usize::try_from(val).map_err(|_| CborError::UnexpectedEof)?;
                self.read_slice(len).map(|_| ())
            }
            4 => {
                let count = usize::try_from(val).map_err(|_| CborError::UnexpectedEof)?;
                for _ in 0..count {
                    self.skip_depth(depth + 1)?;
                }
                Ok(())
            }
            5 => {
                let pairs = usize::try_from(val).map_err(|_| CborError::UnexpectedEof)?;
                for _ in 0..pairs {
                    self.skip_depth(depth + 1)?;
                    self.skip_depth(depth + 1)?;
                }
                Ok(())
            }
            6 => self.skip_depth(depth + 1),
            _ => Err(CborError::InvalidType),
        }
    }
}
