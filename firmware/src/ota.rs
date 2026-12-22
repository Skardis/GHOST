use alloc::boxed::Box;
use alloc::vec::Vec;
use esp_bootloader_esp_idf::{
    ota::OtaImageState,
    ota_updater::OtaUpdater,
    partitions::{
        read_partition_table, AppPartitionSubType, PartitionType, PARTITION_TABLE_MAX_LEN,
    },
};
use ghost_proto::{
    command::OtaInfo, FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH,
};
use sha2::{Digest, Sha256};

use crate::storage::KeyStore;

const OTA_SECTOR_SIZE: usize = 4096;

fn current_board_id() -> u8 {
    #[cfg(feature = "board-devkit")]
    {
        0
    }
    #[cfg(feature = "board-s3-zero")]
    {
        1
    }
}

fn slot_to_u8(slot: AppPartitionSubType) -> u8 {
    match slot {
        AppPartitionSubType::Ota0 => 0,
        AppPartitionSubType::Ota1 => 1,
        _ => 0xFF,
    }
}

/// Confirm the newly booted OTA slot as valid so the bootloader does not roll back.
pub fn mark_boot_valid(ks: &mut KeyStore<'_>) {
    let mut pt_buf = Box::new([0u8; PARTITION_TABLE_MAX_LEN]);
    let Ok(mut ota) = OtaUpdater::new(ks.flash_mut(), &mut pt_buf) else {
        return;
    };
    if let Ok(state) = ota.current_ota_state() {
        if state == OtaImageState::PendingVerify || state == OtaImageState::New {
            if ota.set_current_ota_state(OtaImageState::Valid).is_ok() {
                log::info!("OTA image confirmed Valid");
            }
        }
    }
}

pub fn query_ota_info(ks: &mut KeyStore<'_>) -> OtaInfo {
    let mut pt_buf = Box::new([0u8; PARTITION_TABLE_MAX_LEN]);
    let fallback = OtaInfo {
        ota_supported: false,
        active_slot: 0xFF,
        board_id: current_board_id(),
        max_slot_size: 0,
        fw_major: FW_VERSION_MAJOR,
        fw_minor: FW_VERSION_MINOR,
        fw_patch: FW_VERSION_PATCH,
        min_app_major: ghost_proto::MIN_APP_VERSION_MAJOR,
        min_app_minor: ghost_proto::MIN_APP_VERSION_MINOR,
        min_app_patch: ghost_proto::MIN_APP_VERSION_PATCH,
    };

    let Ok(mut ota) = OtaUpdater::new(ks.flash_mut(), &mut pt_buf) else {
        return fallback;
    };
    let active_slot = ota
        .selected_partition()
        .map(slot_to_u8)
        .unwrap_or(0xFF);
    let max_slot_size = ota
        .next_partition()
        .map(|(region, _)| region.partition_size() as u32)
        .unwrap_or(0);

    OtaInfo {
        ota_supported: max_slot_size > 0,
        active_slot,
        board_id: current_board_id(),
        max_slot_size,
        fw_major: FW_VERSION_MAJOR,
        fw_minor: FW_VERSION_MINOR,
        fw_patch: FW_VERSION_PATCH,
        min_app_major: ghost_proto::MIN_APP_VERSION_MAJOR,
        min_app_minor: ghost_proto::MIN_APP_VERSION_MINOR,
        min_app_patch: ghost_proto::MIN_APP_VERSION_PATCH,
    }
}

pub struct OtaSession {
    target_offset: u32,
    total_size: u32,
    expected_sha256: [u8; 32],
    received: u32,
    page_buf: Vec<u8>,
    page_len: usize,
    page_base: u32,
}

impl OtaSession {
    pub fn begin(
        ks: &mut KeyStore<'_>,
        total_size: u32,
        expected_sha256: [u8; 32],
    ) -> Result<Self, ()> {
        let mut pt_buf = Box::new([0u8; PARTITION_TABLE_MAX_LEN]);
        let (next_slot, max_size) = {
            let mut ota = OtaUpdater::new(ks.flash_mut(), &mut pt_buf).map_err(|_| ())?;
            let (region, next_slot) = ota.next_partition().map_err(|_| ())?;
            (next_slot, region.partition_size() as u32)
        };

        if total_size < 4096 || total_size > max_size {
            return Err(());
        }

        let target_offset = {
            let pt = read_partition_table(ks.flash_mut(), &mut *pt_buf).map_err(|_| ())?;
            let entry = pt
                .find_partition(PartitionType::App(next_slot))
                .map_err(|_| ())?
                .ok_or(())?;
            entry.offset()
        };

        log::info!(
            "OTA begin: {} bytes -> slot {:?} at 0x{:06X}",
            total_size,
            next_slot,
            target_offset
        );

        Ok(Self {
            target_offset,
            total_size,
            expected_sha256,
            received: 0,
            page_buf: alloc::vec![0xFFu8; OTA_SECTOR_SIZE],
            page_len: 0,
            page_base: 0,
        })
    }

    pub fn write_chunk(
        &mut self,
        ks: &mut KeyStore<'_>,
        offset: u32,
        data: &[u8],
    ) -> Result<(), ()> {
        if offset != self.received || data.is_empty() {
            return Err(());
        }
        let Some(end) = self.received.checked_add(data.len() as u32) else {
            return Err(());
        };
        if end > self.total_size {
            return Err(());
        }
        if offset == 0 && data[0] != 0xE9 {
            log::warn!("OTA rejected: invalid ESP32 magic byte 0x{:02X}", data[0]);
            return Err(());
        }

        let mut pos = 0usize;
        while pos < data.len() {
            let space = OTA_SECTOR_SIZE - self.page_len;
            let take = (data.len() - pos).min(space);
            self.page_buf[self.page_len..self.page_len + take]
                .copy_from_slice(&data[pos..pos + take]);
            self.page_len += take;
            pos += take;

            if self.page_len == OTA_SECTOR_SIZE {
                ks.flash_mut()
                    .write(self.target_offset + self.page_base, &self.page_buf)
                    .map_err(|_| ())?;
                self.page_buf.fill(0xFF);
                self.page_len = 0;
                self.page_base += OTA_SECTOR_SIZE as u32;
            }
        }

        self.received = end;
        Ok(())
    }

    pub fn finish(self, ks: &mut KeyStore<'_>) -> Result<(), ()> {
        if self.received != self.total_size {
            return Err(());
        }

        if self.page_len > 0 {
            ks.flash_mut()
                .write(self.target_offset + self.page_base, &self.page_buf)
                .map_err(|_| ())?;
        }

        // Verify SHA-256 directly from flash before switching boot slot
        let mut hasher = Sha256::new();
        let mut read_buf = alloc::vec![0u8; 1024];
        let mut off = 0u32;
        while off < self.total_size {
            let chunk = ((self.total_size - off) as usize).min(read_buf.len());
            ks.flash_mut()
                .read(self.target_offset + off, &mut read_buf[..chunk])
                .map_err(|_| ())?;
            hasher.update(&read_buf[..chunk]);
            off += chunk as u32;
        }
        let digest: [u8; 32] = hasher.finalize().into();
        if digest != self.expected_sha256 {
            log::warn!("OTA SHA-256 verification failed");
            return Err(());
        }

        let mut pt_buf = Box::new([0u8; PARTITION_TABLE_MAX_LEN]);
        let mut ota = OtaUpdater::new(ks.flash_mut(), &mut pt_buf).map_err(|_| ())?;
        ota.activate_next_partition().map_err(|_| ())?;
        ota.set_current_ota_state(OtaImageState::New).map_err(|_| ())?;
        log::info!("OTA verified & activated next slot");
        Ok(())
    }
}
