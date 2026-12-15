use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, mutex::Mutex};
use esp_hal::rng::Rng;
use esp_storage::{FlashStorage, FlashStorageError};
use ghost_proto::command::{LedConfig, LED_CONFIG_LEN};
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
