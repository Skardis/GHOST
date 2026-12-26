use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, mutex::Mutex};
use esp_hal::rng::Rng;
use esp_storage::{FlashStorage, FlashStorageError};
use ghost_proto::{
    command::{
        LedConfig, UsbIdentityConfig, UsbProfile, LED_CONFIG_LEN, MAX_PAIRED_DEVICES,
        PAIRED_NAME_MAX_LEN,
    },
    crypto::compute_key_id,
};
use zeroize::Zeroize;

/// Shared flash controller accessible across BLE, FIDO2, and USB MSC tasks.
pub static STORAGE: Mutex<CriticalSectionRawMutex, Option<KeyStore<'static>>> = Mutex::new(None);

/// 1.25 MB internal flash vault partition (0x0029_0000 .. 0x003D_0000), safe alongside dual OTA slots.
pub const INTERNAL_DISK_OFFSET: u32 = 0x0029_0000;
pub const INTERNAL_DISK_SECTORS: u32 = 2560; // 2560 * 512 = 1.25 MiB

/// Dedicated 4 KB sector near end of 4 MB SPI flash (offset 0x3F0000).
/// Only stores the 32-byte pairwise `pairing_key` — NEVER passwords.
const PAIRING_FLASH_OFFSET: u32 = 0x003F_0000;
const RECORD_MAGIC: [u8; 4] = *b"GHST";
const RECORD_VERSION: u8 = 1;
const RECORD_FLAG_VALID: u8 = 0x01;
const RECORD_LEN: usize = 48;

/// 0x3F1000: Persistent RGB LED preferences.
const LED_CONFIG_FLASH_OFFSET: u32 = 0x003F_1000;
const LED_MAGIC: [u8; 4] = *b"GHLD";
const LED_RECORD_LEN: usize = 32;

/// 0x3F2000: FIDO2 master secret + monotonic sign counter + Client PIN + UV config.
const FIDO_STATE_OFFSET: u32 = 0x003F_2000;
const FIDO_MAGIC: [u8; 4] = *b"GHFD";
const FIDO_RECORD_VERSION_V2: u8 = 2;
const FIDO_RECORD_LEN_V2: usize = 72;

/// 0x3F3000..0x3F6000: Up to 50 resident (discoverable) FIDO2 passkeys across 3× 4KB sectors.
const FIDO_CREDS_OFFSET: u32 = 0x003F_3000;
const FIDO_CREDS_LEGACY_MAGIC: [u8; 4] = *b"GHRK";
const FIDO_CREDS_PAGE_MAGIC: [u8; 4] = *b"GHR2";
pub const MAX_RESIDENT_CREDS: usize = 50;
const RESIDENT_SLOTS_PER_PAGE: usize = 20;
const RESIDENT_PAGE_COUNT: usize = 3; // 20 + 20 + 10 = 50 slots across 0x3F3000..0x3F5FFF
const RESIDENT_SLOT_LEN: usize = 180;
const FIDO_CREDS_PAGE_LEN: usize = 12 + RESIDENT_SLOTS_PER_PAGE * RESIDENT_SLOT_LEN; // 3612 B < 4096 B
const LEGACY_FIDO_CREDS_TOTAL_LEN: usize = 12 + 16 * RESIDENT_SLOT_LEN; // 2892 B

/// 0x3F6000: Privacy-safe diagnostic crash report (never contains user text or secrets).
const DIAG_LOG_OFFSET: u32 = 0x003F_6000;
const DIAG_MAGIC: [u8; 4] = *b"GHBG";
const DIAG_VERSION: u8 = 1;
const DIAG_HEADER_LEN: usize = 12;
const DIAG_MAX_PAYLOAD: usize = 3584;

/// 0x3F0000 (shared sector replacing legacy single-key GHST record): Multi-Phone table (60 slots).
const PAIRED_TABLE_MAGIC: [u8; 4] = *b"GHM2";
const PAIRED_TABLE_VERSION: u8 = 2;
const PAIRED_SLOT_LEN: usize = 64; // valid(1) | name_len(1) | reserved(2) | key_id(8) | psk(32) | name(20)
const PAIRED_TABLE_LEN: usize = 8 + MAX_PAIRED_DEVICES * PAIRED_SLOT_LEN + 4; // 3852 B < 4096 B

/// 0x3F7000: Stealth USB identity profile.
const USB_IDENTITY_FLASH_OFFSET: u32 = 0x003F_7000;
const USB_ID_MAGIC: [u8; 4] = *b"GHID";
const USB_ID_RECORD_LEN: usize = 16;

#[derive(Clone)]
pub struct PairedPhoneRecord {
    pub key_id: [u8; 8],
    pub pairing_key: [u8; 32],
    pub name_len: u8,
    pub name: [u8; PAIRED_NAME_MAX_LEN],
}

impl Zeroize for PairedPhoneRecord {
    fn zeroize(&mut self) {
        self.key_id.zeroize();
        self.pairing_key.zeroize();
        self.name_len.zeroize();
        self.name.zeroize();
    }
}

impl PairedPhoneRecord {
    pub fn new(pairing_key: [u8; 32], name: &str) -> Self {
        let mut rec = Self {
            key_id: compute_key_id(&pairing_key),
            pairing_key,
            name_len: 0,
            name: [0u8; PAIRED_NAME_MAX_LEN],
        };
        rec.set_name(name);
        rec
    }

    pub fn name_str(&self) -> &str {
        let len = (self.name_len as usize).min(PAIRED_NAME_MAX_LEN);
        core::str::from_utf8(&self.name[..len]).unwrap_or("Phone")
    }

    pub fn set_name(&mut self, s: &str) {
        let mut bytes = s.as_bytes();
        if bytes.len() > PAIRED_NAME_MAX_LEN {
            let mut end = PAIRED_NAME_MAX_LEN;
            while end > 0 && (bytes[end] & 0xC0) == 0x80 {
                end -= 1;
            }
            bytes = &bytes[..end];
        }
        self.name.fill(0);
        self.name[..bytes.len()].copy_from_slice(bytes);
        self.name_len = bytes.len() as u8;
    }
}

#[derive(Clone, Copy)]
pub struct FidoState {
    pub master_secret: [u8; 32],
    pub sign_counter: u32,
    pub pin_set: bool,
    pub pin_hash: [u8; 16],
    pub pin_retries: u8,
    pub biometric_uv_enabled: bool,
}

impl Zeroize for FidoState {
    fn zeroize(&mut self) {
        self.master_secret.zeroize();
        self.sign_counter.zeroize();
        self.pin_set.zeroize();
        self.pin_hash.zeroize();
        self.pin_retries.zeroize();
        self.biometric_uv_enabled.zeroize();
    }
}

#[derive(Clone)]
pub struct ResidentCred {
    pub valid: bool,
    pub rp_id_hash: [u8; 32],
    pub cred_nonce: [u8; 16],
    pub user_id_len: u8,
    pub user_id: [u8; 32],
    pub rp_id_len: u8,
    pub rp_id: [u8; 48],
    pub user_name_len: u8,
    pub user_name: [u8; 48],
}

impl Default for ResidentCred {
    fn default() -> Self {
        Self {
            valid: false,
            rp_id_hash: [0u8; 32],
            cred_nonce: [0u8; 16],
            user_id_len: 0,
            user_id: [0u8; 32],
            rp_id_len: 0,
            rp_id: [0u8; 48],
            user_name_len: 0,
            user_name: [0u8; 48],
        }
    }
}

impl ResidentCred {
    fn encode_into(&self, dst: &mut [u8]) {
        dst[0] = if self.valid { 1 } else { 0 };
        dst[1..33].copy_from_slice(&self.rp_id_hash);
        dst[33..49].copy_from_slice(&self.cred_nonce);
        dst[49] = self.user_id_len;
        dst[50..82].copy_from_slice(&self.user_id);
        dst[82] = self.rp_id_len;
        dst[83..131].copy_from_slice(&self.rp_id);
        dst[131] = self.user_name_len;
        dst[132..180].copy_from_slice(&self.user_name);
    }

    fn decode_from(src: &[u8]) -> Self {
        let mut c = Self::default();
        c.valid = src[0] == 1;
        c.rp_id_hash.copy_from_slice(&src[1..33]);
        c.cred_nonce.copy_from_slice(&src[33..49]);
        c.user_id_len = src[49].min(32);
        c.user_id.copy_from_slice(&src[50..82]);
        c.rp_id_len = src[82].min(48);
        c.rp_id.copy_from_slice(&src[83..131]);
        c.user_name_len = src[131].min(48);
        c.user_name.copy_from_slice(&src[132..180]);
        c
    }
}

pub struct KeyStore<'d> {
    flash: FlashStorage<'d>,
}

impl<'d> KeyStore<'d> {
    pub fn new(flash: esp_storage::Flash<'d>) -> Self {
        Self {
            flash: FlashStorage::new(flash),
        }
    }

    pub fn flash_mut(&mut self) -> &mut FlashStorage<'d> {
        &mut self.flash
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
        if stored_crc != crc32(&buf[0..40]) {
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

    pub fn load_paired_phones(&mut self) -> alloc::vec::Vec<PairedPhoneRecord> {
        let mut buf = alloc::vec![0u8; PAIRED_TABLE_LEN];
        if self.flash.read(PAIRING_FLASH_OFFSET, &mut buf).is_ok()
            && buf[0..4] == PAIRED_TABLE_MAGIC
            && buf[4] == PAIRED_TABLE_VERSION
        {
            let payload_end = PAIRED_TABLE_LEN - 4;
            let stored_crc = u32::from_le_bytes([
                buf[payload_end],
                buf[payload_end + 1],
                buf[payload_end + 2],
                buf[payload_end + 3],
            ]);
            if stored_crc == crc32(&buf[0..payload_end]) {
                let mut phones = alloc::vec::Vec::new();
                for i in 0..MAX_PAIRED_DEVICES {
                    let off = 8 + i * PAIRED_SLOT_LEN;
                    if buf[off] != 1 {
                        continue;
                    }
                    let name_len = buf[off + 1].min(PAIRED_NAME_MAX_LEN as u8);
                    let mut key_id = [0u8; 8];
                    let mut psk = [0u8; 32];
                    let mut name = [0u8; PAIRED_NAME_MAX_LEN];
                    key_id.copy_from_slice(&buf[off + 4..off + 12]);
                    psk.copy_from_slice(&buf[off + 12..off + 44]);
                    name.copy_from_slice(&buf[off + 44..off + 44 + PAIRED_NAME_MAX_LEN]);
                    phones.push(PairedPhoneRecord {
                        key_id,
                        pairing_key: psk,
                        name_len,
                        name,
                    });
                }
                buf.zeroize();
                return phones;
            }
        }
        buf.zeroize();

        // Automatic migration fallback for legacy single-key GHST v1 record.
        let mut out = alloc::vec::Vec::new();
        if let Some(legacy_key) = self.load_pairing_key() {
            out.push(PairedPhoneRecord::new(legacy_key, "Phone 1"));
        }
        out
    }

    pub fn save_paired_phones(
        &mut self,
        phones: &[PairedPhoneRecord],
    ) -> Result<(), FlashStorageError> {
        let mut buf = alloc::vec![0u8; PAIRED_TABLE_LEN];
        buf[0..4].copy_from_slice(&PAIRED_TABLE_MAGIC);
        buf[4] = PAIRED_TABLE_VERSION;
        let count = phones.len().min(MAX_PAIRED_DEVICES);
        buf[5] = count as u8;
        for (i, phone) in phones.iter().take(count).enumerate() {
            let off = 8 + i * PAIRED_SLOT_LEN;
            buf[off] = 1;
            buf[off + 1] = phone.name_len.min(PAIRED_NAME_MAX_LEN as u8);
            buf[off + 4..off + 12].copy_from_slice(&phone.key_id);
            buf[off + 12..off + 44].copy_from_slice(&phone.pairing_key);
            buf[off + 44..off + 44 + PAIRED_NAME_MAX_LEN].copy_from_slice(&phone.name);
        }
        let payload_end = PAIRED_TABLE_LEN - 4;
        let crc = crc32(&buf[0..payload_end]);
        buf[payload_end..PAIRED_TABLE_LEN].copy_from_slice(&crc.to_le_bytes());

        let res = self.flash.write(PAIRING_FLASH_OFFSET, &buf);
        buf.zeroize();
        res
    }

    pub fn erase_all_paired_phones(&mut self) -> Result<(), FlashStorageError> {
        let erased = [0xFFu8; 64];
        self.flash.write(PAIRING_FLASH_OFFSET, &erased)
    }

    pub fn load_usb_identity(&mut self) -> UsbIdentityConfig {
        let mut buf = [0u8; USB_ID_RECORD_LEN];
        if self.flash.read(USB_IDENTITY_FLASH_OFFSET, &mut buf).is_err() {
            return UsbIdentityConfig::default();
        }
        if buf[0..4] != USB_ID_MAGIC || buf[4] != RECORD_VERSION || buf[5] != RECORD_FLAG_VALID {
            return UsbIdentityConfig::default();
        }
        let stored_crc = u32::from_le_bytes([buf[8], buf[9], buf[10], buf[11]]);
        if stored_crc != crc32(&buf[0..8]) {
            return UsbIdentityConfig::default();
        }
        UsbIdentityConfig {
            profile: UsbProfile::from_u8(buf[6]),
            hide_fido_in_stealth: buf[7] != 0,
        }
    }

    pub fn save_usb_identity(&mut self, cfg: UsbIdentityConfig) -> Result<(), FlashStorageError> {
        let mut buf = [0u8; USB_ID_RECORD_LEN];
        buf[0..4].copy_from_slice(&USB_ID_MAGIC);
        buf[4] = RECORD_VERSION;
        buf[5] = RECORD_FLAG_VALID;
        buf[6] = cfg.profile as u8;
        buf[7] = if cfg.hide_fido_in_stealth { 1 } else { 0 };
        let crc = crc32(&buf[0..8]);
        buf[8..12].copy_from_slice(&crc.to_le_bytes());
        self.flash.write(USB_IDENTITY_FLASH_OFFSET, &buf)
    }

    pub fn erase_usb_identity(&mut self) -> Result<(), FlashStorageError> {
        let erased = [0xFFu8; USB_ID_RECORD_LEN];
        self.flash.write(USB_IDENTITY_FLASH_OFFSET, &erased)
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

    // --- FIDO2 state & resident credentials ---

    pub fn load_fido_state(&mut self) -> Option<FidoState> {
        let mut buf = [0u8; FIDO_RECORD_LEN_V2];
        if self.flash.read(FIDO_STATE_OFFSET, &mut buf).is_err() {
            buf.zeroize();
            return None;
        }
        if buf[0..4] != FIDO_MAGIC || buf[5] != RECORD_FLAG_VALID {
            buf.zeroize();
            return None;
        }
        let res = if buf[4] == FIDO_RECORD_VERSION_V2 {
            let stored_crc = u32::from_le_bytes([buf[68], buf[69], buf[70], buf[71]]);
            if stored_crc != crc32(&buf[0..68]) {
                None
            } else {
                let flags = buf[6];
                let mut secret = [0u8; 32];
                secret.copy_from_slice(&buf[8..40]);
                let sign_counter = u32::from_le_bytes([buf[40], buf[41], buf[42], buf[43]]);
                let mut pin_hash = [0u8; 16];
                pin_hash.copy_from_slice(&buf[44..60]);
                Some(FidoState {
                    master_secret: secret,
                    sign_counter,
                    pin_set: (flags & 0x01) != 0,
                    pin_hash,
                    pin_retries: buf[7].min(8),
                    biometric_uv_enabled: (flags & 0x02) != 0,
                })
            }
        } else if buf[4] == RECORD_VERSION {
            let stored_crc = u32::from_le_bytes([buf[44], buf[45], buf[46], buf[47]]);
            if stored_crc != crc32(&buf[0..44]) {
                None
            } else {
                let mut secret = [0u8; 32];
                secret.copy_from_slice(&buf[8..40]);
                let sign_counter = u32::from_le_bytes([buf[40], buf[41], buf[42], buf[43]]);
                Some(FidoState {
                    master_secret: secret,
                    sign_counter,
                    pin_set: false,
                    pin_hash: [0u8; 16],
                    pin_retries: 8,
                    biometric_uv_enabled: true,
                })
            }
        } else {
            None
        };
        buf.zeroize();
        res
    }

    pub fn save_fido_state(&mut self, state: &FidoState) -> Result<(), FlashStorageError> {
        let mut buf = [0u8; FIDO_RECORD_LEN_V2];
        buf[0..4].copy_from_slice(&FIDO_MAGIC);
        buf[4] = FIDO_RECORD_VERSION_V2;
        buf[5] = RECORD_FLAG_VALID;
        buf[6] = (if state.pin_set { 0x01 } else { 0 })
            | (if state.biometric_uv_enabled { 0x02 } else { 0 });
        buf[7] = state.pin_retries;
        buf[8..40].copy_from_slice(&state.master_secret);
        buf[40..44].copy_from_slice(&state.sign_counter.to_le_bytes());
        buf[44..60].copy_from_slice(&state.pin_hash);
        let crc = crc32(&buf[0..68]);
        buf[68..72].copy_from_slice(&crc.to_le_bytes());
        let res = self.flash.write(FIDO_STATE_OFFSET, &buf);
        buf.zeroize();
        res
    }

    pub fn load_or_init_fido_state(&mut self, rng: &Rng) -> FidoState {
        if let Some(st) = self.load_fido_state() {
            return st;
        }
        let mut secret = [0u8; 32];
        rng.read(&mut secret);
        let st = FidoState {
            master_secret: secret,
            sign_counter: 1,
            pin_set: false,
            pin_hash: [0u8; 16],
            pin_retries: 8,
            biometric_uv_enabled: true,
        };
        let _ = self.save_fido_state(&st);
        st
    }

    pub fn increment_fido_counter(&mut self, rng: &Rng) -> u32 {
        let mut st = self.load_or_init_fido_state(rng);
        st.sign_counter = st.sign_counter.wrapping_add(1);
        let next = st.sign_counter;
        let _ = self.save_fido_state(&st);
        st.zeroize();
        next
    }

    pub fn erase_fido_resident_creds(&mut self) {
        for page in 0..RESIDENT_PAGE_COUNT {
            let offset = FIDO_CREDS_OFFSET + (page as u32) * 0x1000;
            let _ = self.flash.write(offset, &[0xFFu8; 64]);
        }
    }

    pub fn erase_fido_all(&mut self) {
        let _ = self.flash.write(FIDO_STATE_OFFSET, &[0xFFu8; FIDO_RECORD_LEN_V2]);
        self.erase_fido_resident_creds();
    }

    fn page_slot_count(page: usize) -> usize {
        let start = page * RESIDENT_SLOTS_PER_PAGE;
        MAX_RESIDENT_CREDS.saturating_sub(start).min(RESIDENT_SLOTS_PER_PAGE)
    }

    fn load_resident_page(&mut self, page: usize) -> alloc::vec::Vec<ResidentCred> {
        let count = Self::page_slot_count(page);
        let mut out = alloc::vec![ResidentCred::default(); count];
        if count == 0 {
            return out;
        }
        let offset = FIDO_CREDS_OFFSET + (page as u32) * 0x1000;
        let mut raw = alloc::vec![0u8; FIDO_CREDS_PAGE_LEN];
        if self.flash.read(offset, &mut raw).is_err() {
            raw.zeroize();
            return out;
        }
        if raw[0..4] == FIDO_CREDS_PAGE_MAGIC
            && raw[4] == RECORD_VERSION
            && raw[5] == RECORD_FLAG_VALID
        {
            let crc_pos = FIDO_CREDS_PAGE_LEN - 4;
            let stored_crc = u32::from_le_bytes([
                raw[crc_pos],
                raw[crc_pos + 1],
                raw[crc_pos + 2],
                raw[crc_pos + 3],
            ]);
            if stored_crc == crc32(&raw[0..crc_pos]) {
                for (i, slot) in out.iter_mut().enumerate() {
                    let off = 8 + i * RESIDENT_SLOT_LEN;
                    *slot = ResidentCred::decode_from(&raw[off..off + RESIDENT_SLOT_LEN]);
                }
            }
        } else if page == 0
            && raw[0..4] == FIDO_CREDS_LEGACY_MAGIC
            && raw[4] == RECORD_VERSION
            && raw[5] == RECORD_FLAG_VALID
        {
            let crc_pos = LEGACY_FIDO_CREDS_TOTAL_LEN - 4;
            let stored_crc = u32::from_le_bytes([
                raw[crc_pos],
                raw[crc_pos + 1],
                raw[crc_pos + 2],
                raw[crc_pos + 3],
            ]);
            if stored_crc == crc32(&raw[0..crc_pos]) {
                for i in 0..16.min(count) {
                    let off = 8 + i * RESIDENT_SLOT_LEN;
                    out[i] = ResidentCred::decode_from(&raw[off..off + RESIDENT_SLOT_LEN]);
                }
            }
        }
        raw.zeroize();
        out
    }

    fn save_resident_page(
        &mut self,
        page: usize,
        slots: &[ResidentCred],
    ) -> Result<(), FlashStorageError> {
        let mut raw = alloc::vec![0u8; FIDO_CREDS_PAGE_LEN];
        raw[0..4].copy_from_slice(&FIDO_CREDS_PAGE_MAGIC);
        raw[4] = RECORD_VERSION;
        raw[5] = RECORD_FLAG_VALID;
        for (i, cred) in slots.iter().take(RESIDENT_SLOTS_PER_PAGE).enumerate() {
            let off = 8 + i * RESIDENT_SLOT_LEN;
            cred.encode_into(&mut raw[off..off + RESIDENT_SLOT_LEN]);
        }
        let crc_pos = FIDO_CREDS_PAGE_LEN - 4;
        let crc = crc32(&raw[0..crc_pos]);
        raw[crc_pos..crc_pos + 4].copy_from_slice(&crc.to_le_bytes());
        let offset = FIDO_CREDS_OFFSET + (page as u32) * 0x1000;
        let res = self.flash.write(offset, &raw);
        raw.zeroize();
        res
    }

    pub fn list_occupied_resident_slots(&mut self) -> alloc::vec::Vec<u8> {
        let mut occupied = alloc::vec::Vec::new();
        for page in 0..RESIDENT_PAGE_COUNT {
            let slots = self.load_resident_page(page);
            for (i, cred) in slots.iter().enumerate() {
                if cred.valid {
                    occupied.push((page * RESIDENT_SLOTS_PER_PAGE + i) as u8);
                }
            }
        }
        occupied
    }

    pub fn count_resident_creds(&mut self) -> u8 {
        self.list_occupied_resident_slots().len() as u8
    }

    pub fn read_resident_cred(&mut self, slot_index: usize) -> Option<ResidentCred> {
        if slot_index >= MAX_RESIDENT_CREDS {
            return None;
        }
        let page = slot_index / RESIDENT_SLOTS_PER_PAGE;
        let local = slot_index % RESIDENT_SLOTS_PER_PAGE;
        let slots = self.load_resident_page(page);
        let cred = slots.get(local)?;
        if cred.valid {
            Some(cred.clone())
        } else {
            None
        }
    }

    pub fn delete_resident_cred(&mut self, slot_index: usize) -> bool {
        if slot_index >= MAX_RESIDENT_CREDS {
            return false;
        }
        let page = slot_index / RESIDENT_SLOTS_PER_PAGE;
        let local = slot_index % RESIDENT_SLOTS_PER_PAGE;
        let mut slots = self.load_resident_page(page);
        if local >= slots.len() || !slots[local].valid {
            return false;
        }
        slots[local] = ResidentCred::default();
        self.save_resident_page(page, &slots).is_ok()
    }

    pub fn upsert_resident_cred(&mut self, cred: &ResidentCred) -> bool {
        let mut first_free: Option<(usize, usize)> = None;
        for page in 0..RESIDENT_PAGE_COUNT {
            let mut slots = self.load_resident_page(page);
            for (local, slot) in slots.iter_mut().enumerate() {
                if slot.valid
                    && slot.rp_id_hash == cred.rp_id_hash
                    && slot.user_id_len == cred.user_id_len
                    && slot.user_id[..cred.user_id_len as usize]
                        == cred.user_id[..cred.user_id_len as usize]
                {
                    *slot = cred.clone();
                    return self.save_resident_page(page, &slots).is_ok();
                }
                if !slot.valid && first_free.is_none() {
                    first_free = Some((page, local));
                }
            }
        }
        if let Some((page, local)) = first_free {
            let mut slots = self.load_resident_page(page);
            slots[local] = cred.clone();
            return self.save_resident_page(page, &slots).is_ok();
        }
        false
    }

    pub fn find_resident_creds_by_rp(
        &mut self,
        rp_id_hash: &[u8; 32],
    ) -> alloc::vec::Vec<ResidentCred> {
        let mut out = alloc::vec::Vec::new();
        for page in 0..RESIDENT_PAGE_COUNT {
            for c in self.load_resident_page(page) {
                if c.valid && c.rp_id_hash == *rp_id_hash {
                    out.push(c);
                }
            }
        }
        out
    }

    // --- 1.5 MB Internal Flash Vault Disk (FAT12) ---

    pub fn read_disk_sector(
        &mut self,
        lba: u32,
        buf: &mut [u8; 512],
    ) -> Result<(), FlashStorageError> {
        if lba >= INTERNAL_DISK_SECTORS {
            return Err(FlashStorageError::OutOfBounds);
        }
        self.flash.read(INTERNAL_DISK_OFFSET + lba * 512, buf)
    }

    pub fn write_disk_sector(
        &mut self,
        lba: u32,
        data: &[u8; 512],
    ) -> Result<(), FlashStorageError> {
        if lba >= INTERNAL_DISK_SECTORS {
            return Err(FlashStorageError::OutOfBounds);
        }
        let mut existing = [0u8; 512];
        let offset = INTERNAL_DISK_OFFSET + lba * 512;
        if self.flash.read(offset, &mut existing).is_ok() && existing == *data {
            return Ok(());
        }
        self.flash.write(offset, data)
    }

    pub fn ensure_fat12_formatted(&mut self, force: bool) -> Result<(), FlashStorageError> {
        let mut sec = [0u8; 512];
        if !force
            && self.read_disk_sector(0, &mut sec).is_ok()
            && sec[510] == 0x55
            && sec[511] == 0xAA
            && &sec[54..59] == b"FAT12"
        {
            return Ok(());
        }

        // Clean Microsoft-compliant 1.5 MiB FAT12 volume (1 KB clusters)
        sec.fill(0);
        sec[0..3].copy_from_slice(&[0xEB, 0x3C, 0x90]);
        sec[3..11].copy_from_slice(b"GHOST   ");
        sec[11..13].copy_from_slice(&512u16.to_le_bytes()); // BytesPerSec
        sec[13] = 2; // SecPerClus (1 KB clusters -> 1523 clusters < 4085 -> strict FAT12)
        sec[14..16].copy_from_slice(&1u16.to_le_bytes()); // RsvdSecCnt
        sec[16] = 2; // NumFATs
        sec[17..19].copy_from_slice(&224u16.to_le_bytes()); // RootEntCnt (14 sectors)
        sec[19..21].copy_from_slice(&(INTERNAL_DISK_SECTORS as u16).to_le_bytes()); // TotSec16
        sec[21] = 0xF8; // Media
        sec[22..24].copy_from_slice(&5u16.to_le_bytes()); // FATSz16
        sec[24..26].copy_from_slice(&63u16.to_le_bytes()); // SecPerTrk
        sec[26..28].copy_from_slice(&16u16.to_le_bytes()); // NumHeads
        sec[36] = 0x80;
        sec[38] = 0x29;
        sec[39..43].copy_from_slice(&0x4748_5354u32.to_le_bytes());
        sec[43..54].copy_from_slice(b"GHOST VAULT");
        sec[54..62].copy_from_slice(b"FAT12   ");
        sec[510] = 0x55;
        sec[511] = 0xAA;
        self.write_disk_sector(0, &sec)?;

        let mut fat0 = [0u8; 512];
        fat0[0] = 0xF8;
        fat0[1] = 0xFF;
        fat0[2] = 0xFF;
        let zeros = [0u8; 512];

        for lba in 1..=10 {
            if lba == 1 || lba == 6 {
                self.write_disk_sector(lba, &fat0)?;
            } else {
                self.write_disk_sector(lba, &zeros)?;
            }
        }

        // Root directory: sectors 11..=24
        let mut root0 = [0u8; 512];
        root0[0..11].copy_from_slice(b"GHOST VAULT");
        root0[11] = 0x08; // ATTR_VOLUME_ID
        self.write_disk_sector(11, &root0)?;
        for lba in 12..=24 {
            self.write_disk_sector(lba, &zeros)?;
        }

        Ok(())
    }

    // --- Privacy-safe crash diagnostics flash sector (0x3F6000) ---

    pub fn save_diag_log(&mut self, data: &[u8]) -> Result<(), FlashStorageError> {
        let len = data.len().min(DIAG_MAX_PAYLOAD);
        let mut buf = alloc::vec![0u8; DIAG_HEADER_LEN + len];
        buf[0..4].copy_from_slice(&DIAG_MAGIC);
        buf[4] = DIAG_VERSION;
        buf[5] = 0;
        buf[6..8].copy_from_slice(&(len as u16).to_le_bytes());
        let crc = crc32(&data[..len]);
        buf[8..12].copy_from_slice(&crc.to_le_bytes());
        buf[DIAG_HEADER_LEN..DIAG_HEADER_LEN + len].copy_from_slice(&data[..len]);
        self.flash.write(DIAG_LOG_OFFSET, &buf)
    }

    pub fn load_diag_log(&mut self) -> Option<alloc::vec::Vec<u8>> {
        let mut hdr = [0u8; DIAG_HEADER_LEN];
        self.flash.read(DIAG_LOG_OFFSET, &mut hdr).ok()?;
        if hdr[0..4] != DIAG_MAGIC || hdr[4] != DIAG_VERSION {
            return None;
        }
        let len = u16::from_le_bytes([hdr[6], hdr[7]]) as usize;
        if len == 0 || len > DIAG_MAX_PAYLOAD {
            return None;
        }
        let stored_crc = u32::from_le_bytes([hdr[8], hdr[9], hdr[10], hdr[11]]);
        let mut payload = alloc::vec![0u8; len];
        self.flash
            .read(DIAG_LOG_OFFSET + DIAG_HEADER_LEN as u32, &mut payload)
            .ok()?;
        if crc32(&payload) != stored_crc {
            return None;
        }
        Some(payload)
    }

    pub fn erase_diag_log(&mut self) -> Result<(), FlashStorageError> {
        let zeros = [0u8; DIAG_HEADER_LEN];
        self.flash.write(DIAG_LOG_OFFSET, &zeros)
    }

    // --- Minimal FAT12 root file writer (for CRASH.TXT on boot after crash) ---

    pub fn write_fat12_root_file(
        &mut self,
        name_83: [u8; 11],
        data: &[u8],
    ) -> Result<(), FlashStorageError> {
        self.ensure_fat12_formatted(false)?;

        let mut fat = alloc::vec![0u8; 5 * 512];
        for i in 0..5u32 {
            let start = (i as usize) * 512;
            let buf: &mut [u8; 512] = (&mut fat[start..start + 512]).try_into().unwrap();
            self.read_disk_sector(1 + i, buf)?;
        }

        // Locate existing entry (to overwrite & free old chain) or first free slot.
        let mut target_slot: Option<(u32, usize, u16)> = None;
        let mut first_free: Option<(u32, usize)> = None;
        let mut sec = [0u8; 512];

        for lba in 11..=24u32 {
            self.read_disk_sector(lba, &mut sec)?;
            for idx in 0..16usize {
                let off = idx * 32;
                let entry = &sec[off..off + 32];
                if entry[0] == 0x00 || entry[0] == 0xE5 {
                    if first_free.is_none() {
                        first_free = Some((lba, off));
                    }
                } else if entry[11] != 0x0F && entry[11] & 0x08 == 0 && entry[0..11] == name_83 {
                    let old_clus = u16::from_le_bytes([entry[26], entry[27]]);
                    target_slot = Some((lba, off, old_clus));
                    break;
                }
            }
            if target_slot.is_some() {
                break;
            }
        }

        let (dir_lba, dir_off, old_first_clus) = match target_slot {
            Some(found) => found,
            None => match first_free {
                Some((lba, off)) => (lba, off, 0),
                None => return Err(FlashStorageError::OutOfBounds),
            },
        };

        // Free previous cluster chain if overwriting.
        let mut cur = old_first_clus;
        let mut guard_steps = 0usize;
        while cur >= 2 && cur <= 1266 && guard_steps < 1266 {
            let next = fat12_get(&fat, cur);
            fat12_set(&mut fat, cur, 0);
            if next >= 0xFF8 {
                break;
            }
            cur = next;
            guard_steps += 1;
        }

        // Allocate clusters (1 KB each = 2 sectors).
        let needed = data.len().max(1).div_ceil(1024);
        let mut chain: alloc::vec::Vec<u16> = alloc::vec::Vec::with_capacity(needed);
        for clus in 2..=1266u16 {
            if fat12_get(&fat, clus) == 0 {
                chain.push(clus);
                if chain.len() == needed {
                    break;
                }
            }
        }
        if chain.len() < needed {
            return Err(FlashStorageError::OutOfBounds);
        }

        for i in 0..chain.len() {
            let val = if i + 1 < chain.len() {
                chain[i + 1]
            } else {
                0xFFF
            };
            fat12_set(&mut fat, chain[i], val);
        }

        // Write file data across allocated clusters.
        for (i, &clus) in chain.iter().enumerate() {
            let base_lba = 25u32 + ((clus - 2) as u32) * 2;
            for sub in 0..2u32 {
                let data_off = i * 1024 + (sub as usize) * 512;
                sec.fill(0);
                if data_off < data.len() {
                    let copy_len = (data.len() - data_off).min(512);
                    sec[..copy_len].copy_from_slice(&data[data_off..data_off + copy_len]);
                }
                self.write_disk_sector(base_lba + sub, &sec)?;
            }
        }

        // Flush updated FAT to both FAT1 (1..=5) and FAT2 (6..=10).
        for i in 0..5u32 {
            let start = (i as usize) * 512;
            let buf: &[u8; 512] = (&fat[start..start + 512]).try_into().unwrap();
            self.write_disk_sector(1 + i, buf)?;
            self.write_disk_sector(6 + i, buf)?;
        }

        // Update root directory entry.
        self.read_disk_sector(dir_lba, &mut sec)?;
        let entry = &mut sec[dir_off..dir_off + 32];
        entry.fill(0);
        entry[0..11].copy_from_slice(&name_83);
        entry[11] = 0x20; // ATTR_ARCHIVE
        entry[26..28].copy_from_slice(&chain[0].to_le_bytes());
        entry[28..32].copy_from_slice(&(data.len() as u32).to_le_bytes());
        self.write_disk_sector(dir_lba, &sec)?;

        Ok(())
    }
}

fn fat12_get(fat: &[u8], clus: u16) -> u16 {
    let off = (clus as usize * 3) / 2;
    if off + 1 >= fat.len() {
        return 0xFFF;
    }
    let pair = u16::from_le_bytes([fat[off], fat[off + 1]]);
    if clus % 2 == 0 {
        pair & 0x0FFF
    } else {
        pair >> 4
    }
}

fn fat12_set(fat: &mut [u8], clus: u16, val: u16) {
    let off = (clus as usize * 3) / 2;
    if off + 1 >= fat.len() {
        return;
    }
    let mut pair = u16::from_le_bytes([fat[off], fat[off + 1]]);
    let v = val & 0x0FFF;
    if clus % 2 == 0 {
        pair = (pair & 0xF000) | v;
    } else {
        pair = (pair & 0x000F) | (v << 4);
    }
    let bytes = pair.to_le_bytes();
    fat[off] = bytes[0];
    fat[off + 1] = bytes[1];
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
