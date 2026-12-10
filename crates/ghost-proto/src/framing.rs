use zeroize::Zeroize;

/// Maximum reassembled protocol message length (bytes).
/// Sized to fit 512 keystrokes (1028 bytes) + AEAD overhead (25 bytes) cleanly.
pub const MAX_MSG_LEN: usize = 1536;

pub const FLAG_START: u8 = 0x01;
pub const FLAG_END: u8 = 0x02;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FramingError {
    EmptyMessage,
    MessageTooLarge,
    MtuTooSmall,
    InvalidChunkHeader,
    UnexpectedContinuation,
    BadSequenceNumber,
    LengthMismatch,
    BufferOverflow,
}

/// Splits `msg` into BLE ATT notification/write chunks of at most `max_chunk_len` bytes.
pub fn encode_chunks<E, F>(msg: &[u8], max_chunk_len: usize, mut emit: F) -> Result<(), FramingError>
where
    F: FnMut(&[u8]) -> Result<(), E>,
{
    if msg.is_empty() {
        return Err(FramingError::EmptyMessage);
    }
    if msg.len() > MAX_MSG_LEN {
        return Err(FramingError::MessageTooLarge);
    }
    if max_chunk_len < 5 {
        return Err(FramingError::MtuTooSmall);
    }

    let total_len = msg.len() as u16;
    let first_cap = max_chunk_len - 4;
    let cont_cap = max_chunk_len - 2;

    let mut offset = 0usize;
    let mut seq = 0u8;
    let mut scratch = [0u8; 256];

    let chunk_buf_cap = max_chunk_len.min(scratch.len());
    let first_take = msg.len().min(first_cap).min(chunk_buf_cap.saturating_sub(4));
    if first_take == 0 {
        return Err(FramingError::MtuTooSmall);
    }

    let is_last = first_take == msg.len();
    let flags = FLAG_START | if is_last { FLAG_END } else { 0 };
    let total_bytes = total_len.to_le_bytes();
    scratch[0] = flags;
    scratch[1] = seq;
    scratch[2] = total_bytes[0];
    scratch[3] = total_bytes[1];
    scratch[4..4 + first_take].copy_from_slice(&msg[..first_take]);

    let emit_res = emit(&scratch[..4 + first_take]);
    scratch[..4 + first_take].zeroize();
    if emit_res.is_err() {
        return Err(FramingError::InvalidChunkHeader);
    }

    offset += first_take;
    seq = seq.wrapping_add(1);

    while offset < msg.len() {
        let take = (msg.len() - offset)
            .min(cont_cap)
            .min(chunk_buf_cap.saturating_sub(2));
        if take == 0 {
            return Err(FramingError::MtuTooSmall);
        }
        let end = offset + take == msg.len();
        scratch[0] = if end { FLAG_END } else { 0 };
        scratch[1] = seq;
        scratch[2..2 + take].copy_from_slice(&msg[offset..offset + take]);

        let emit_res = emit(&scratch[..2 + take]);
        scratch[..2 + take].zeroize();
        if emit_res.is_err() {
            return Err(FramingError::InvalidChunkHeader);
        }

        offset += take;
        seq = seq.wrapping_add(1);
    }

    Ok(())
}

/// Reassembles incoming BLE ATT chunks into a complete protocol message.
pub struct ChunkReassembler {
    buf: [u8; MAX_MSG_LEN],
    expected_total: usize,
    written: usize,
    next_seq: u8,
    active: bool,
}

impl Default for ChunkReassembler {
    fn default() -> Self {
        Self::new()
    }
}

impl ChunkReassembler {
    pub const fn new() -> Self {
        Self {
            buf: [0u8; MAX_MSG_LEN],
            expected_total: 0,
            written: 0,
            next_seq: 0,
            active: false,
        }
    }

    /// Wipes internal buffer and resets state.
    pub fn reset(&mut self) {
        self.buf[..self.written].zeroize();
        self.expected_total = 0;
        self.written = 0;
        self.next_seq = 0;
        self.active = false;
    }

    /// Feeds one BLE chunk. Returns `Ok(Some(len))` when a complete message is ready
    /// inside `self.message(len)`, `Ok(None)` when more chunks are needed.
    pub fn feed(&mut self, chunk: &[u8]) -> Result<Option<usize>, FramingError> {
        if chunk.len() < 2 {
            self.reset();
            return Err(FramingError::InvalidChunkHeader);
        }

        let flags = chunk[0];
        let seq = chunk[1];
        let is_start = (flags & FLAG_START) != 0;
        let is_end = (flags & FLAG_END) != 0;

        let payload = if is_start {
            if chunk.len() < 5 || seq != 0 {
                self.reset();
                return Err(FramingError::InvalidChunkHeader);
            }
            self.reset();
            let total_len = u16::from_le_bytes([chunk[2], chunk[3]]) as usize;
            if total_len == 0 || total_len > MAX_MSG_LEN {
                return Err(FramingError::MessageTooLarge);
            }
            self.expected_total = total_len;
            self.written = 0;
            self.next_seq = 1;
            self.active = true;
            &chunk[4..]
        } else {
            if !self.active {
                return Err(FramingError::UnexpectedContinuation);
            }
            if seq != self.next_seq {
                self.reset();
                return Err(FramingError::BadSequenceNumber);
            }
            self.next_seq = self.next_seq.wrapping_add(1);
            &chunk[2..]
        };

        if payload.is_empty() {
            self.reset();
            return Err(FramingError::InvalidChunkHeader);
        }

        let new_written = self.written.saturating_add(payload.len());
        if new_written > self.expected_total || new_written > MAX_MSG_LEN {
            self.reset();
            return Err(FramingError::BufferOverflow);
        }

        self.buf[self.written..new_written].copy_from_slice(payload);
        self.written = new_written;

        if is_end {
            if self.written != self.expected_total {
                self.reset();
                return Err(FramingError::LengthMismatch);
            }
            self.active = false;
            return Ok(Some(self.written));
        }

        Ok(None)
    }

    /// Returns slice of the last completed message (up to `len`).
    pub fn message(&self, len: usize) -> &[u8] {
        &self.buf[..len.min(MAX_MSG_LEN)]
    }
}

impl Drop for ChunkReassembler {
    fn drop(&mut self) {
        self.buf.zeroize();
    }
}
