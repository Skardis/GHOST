use esp_storage::{FlashStorage, FlashStorageError};
use ghost_proto::command::{LedConfig, LED_CONFIG_LEN};
use zeroize::Zeroize;

/// Dedicated 4KB sector near end of 4MB SPI flash (offset 0x3F0000).
/// Only stores the 32-byte pairwise `pairing_key` — NEVER passwords.
const PAIRING_FLASH_OFFSET: u32 = 0x003F_0000;
const RECORD_MAGIC: [u8; 4] = *b"GHST";
const RECORD_VERSION: u8 = 1;
const RECORD_FLAG_VALID: u8 = 0x01;
const RECORD_LEN: usize = 48;

/// Next 4KB sector (offset 0x3F1000) for persistent RGB LED preferences.
const LED_CONFIG_FLASH_OFFSET: u32 = 0x003F_1000;
const LED_MAGIC: [u8; 4] = *b"GHLD";
const LED_RECORD_LEN: usize = 32;

pub struct KeyStore<'d> {
    flash: FlashStorage<'d>,
}

impl<'d> KeyStore<'d> {
    pub fn new(flash: esp_storage::Flash<'d>) -> Self {
        Self {
            flash: FlashStorage::new(flash),
        }
    }

    pub fn load_pairing_key(&mut self) -> Option<[u8; 32]> {
        let mut buf = [0u8; RECORD_LEN];
        if self.flash.read(PAIRING_FLASH_OFFSET, &mut buf).is_err() {
            buf.zeroize();
            return None;
        }
        if buf[0..4] != RECORD_MAGIC || buf[4] != RECORD_VERSION || buf[5] != RECORD_FLAG_VALID {
            buf.zeroize();
            return None;
        }
        let stored_crc = u32::from_le_bytes([buf[40], buf[41], buf[42], buf[43]]);
        let computed_crc = crc32(&buf[0..40]);
        if stored_crc != computed_crc {
            buf.zeroize();
            return None;
        }
        let mut key = [0u8; 32];
        key.copy_from_slice(&buf[8..40]);
        buf.zeroize();
        Some(key)
    }

    pub fn save_pairing_key(&mut self, key: &[u8; 32]) -> Result<(), FlashStorageError> {
        let mut buf = [0u8; RECORD_LEN];
        buf[0..4].copy_from_slice(&RECORD_MAGIC);
        buf[4] = RECORD_VERSION;
        buf[5] = RECORD_FLAG_VALID;
        buf[8..40].copy_from_slice(key);
        let crc = crc32(&buf[0..40]);
        buf[40..44].copy_from_slice(&crc.to_le_bytes());

        let res = self.flash.write(PAIRING_FLASH_OFFSET, &buf);
        buf.zeroize();
        res
    }

    pub fn erase_pairing_key(&mut self) -> Result<(), FlashStorageError> {
        let zeros = [0xFFu8; RECORD_LEN];
        self.flash.write(PAIRING_FLASH_OFFSET, &zeros)
    }

    pub fn load_led_config(&mut self) -> LedConfig {
        let mut buf = [0u8; LED_RECORD_LEN];
        if self.flash.read(LED_CONFIG_FLASH_OFFSET, &mut buf).is_err() {
            return LedConfig::default();
        }
        if buf[0..4] != LED_MAGIC || buf[4] != RECORD_VERSION || buf[5] != RECORD_FLAG_VALID {
            return LedConfig::default();
        }
        let payload_end = 8 + LED_CONFIG_LEN;
        let stored_crc = u32::from_le_bytes([
            buf[payload_end],
            buf[payload_end + 1],
            buf[payload_end + 2],
            buf[payload_end + 3],
        ]);
        if stored_crc != crc32(&buf[0..payload_end]) {
            return LedConfig::default();
        }
        LedConfig::decode(&buf[8..payload_end]).unwrap_or_default()
    }

    pub fn save_led_config(&mut self, cfg: &LedConfig) -> Result<(), FlashStorageError> {
        let mut buf = [0u8; LED_RECORD_LEN];
        buf[0..4].copy_from_slice(&LED_MAGIC);
        buf[4] = RECORD_VERSION;
        buf[5] = RECORD_FLAG_VALID;
        let payload_end = 8 + LED_CONFIG_LEN;
        buf[8..payload_end].copy_from_slice(&cfg.encode());
        let crc = crc32(&buf[0..payload_end]);
        buf[payload_end..payload_end + 4].copy_from_slice(&crc.to_le_bytes());
        self.flash.write(LED_CONFIG_FLASH_OFFSET, &buf)
    }

    pub fn erase_led_config(&mut self) -> Result<(), FlashStorageError> {
        let zeros = [0xFFu8; LED_RECORD_LEN];
        self.flash.write(LED_CONFIG_FLASH_OFFSET, &zeros)
    }
}

fn crc32(data: &[u8]) -> u32 {
    let mut crc = 0xFFFF_FFFFu32;
    for &b in data {
        crc ^= b as u32;
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xEDB8_8320 & mask);
        }
    }
    !crc
}
