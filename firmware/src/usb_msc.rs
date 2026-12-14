use core::sync::atomic::{AtomicBool, Ordering};
use embassy_time::{with_timeout, Duration, Timer};
use embassy_usb::{
    control::{InResponse, OutResponse, Recipient, Request, RequestType},
    driver::{Driver as UsbDriverTrait, Endpoint, EndpointIn, EndpointOut},
    types::InterfaceNumber,
    Builder, Handler,
};
use esp_hal::usb::otg::embassy_usb_device::Driver;
use ghost_proto::command::DriveMode;

use crate::{
    storage::{INTERNAL_DISK_SECTORS, STORAGE},
    wifi_bridge::{
        BridgeSectorReq, BRIDGE_REQ_CH, BRIDGE_RSP_SIG, BRIDGE_SECTOR_BUF, DIRECT_DISK_SECTORS,
        DRIVE_MEDIA_CHANGED, DRIVE_MODE, WIFI_CLIENT_CONNECTED,
    },
};

pub static MSC_BOT_RESET: AtomicBool = AtomicBool::new(false);

pub struct MscControlHandler {
    iface: InterfaceNumber,
}

impl MscControlHandler {
    pub const fn new(iface: InterfaceNumber) -> Self {
        Self { iface }
    }
}

impl Handler for MscControlHandler {
    fn control_out(&mut self, req: Request, _data: &[u8]) -> Option<OutResponse> {
        if req.request_type == RequestType::Class
            && req.recipient == Recipient::Interface
            && req.index == self.iface.0 as u16
            && req.request == 0xFF
        {
            // Bulk-Only Mass Storage Reset
            MSC_BOT_RESET.store(true, Ordering::Release);
            return Some(OutResponse::Accepted);
        }
        None
    }

    fn control_in<'a>(&'a mut self, req: Request, buf: &'a mut [u8]) -> Option<InResponse<'a>> {
        if req.request_type == RequestType::Class
            && req.recipient == Recipient::Interface
            && req.index == self.iface.0 as u16
            && req.request == 0xFE
        {
            // Get Max LUN -> single LUN (0)
            buf[0] = 0;
            return Some(InResponse::Accepted(&buf[..1]));
        }
        None
    }
}

pub struct MscEndpoints {
    ep_in: <Driver<'static> as UsbDriverTrait<'static>>::EndpointIn,
    ep_out: <Driver<'static> as UsbDriverTrait<'static>>::EndpointOut,
}

pub fn register_usb_msc(
    builder: &mut Builder<'static, Driver<'static>>,
) -> (InterfaceNumber, MscEndpoints) {
    let mut func = builder.function(0x08, 0x06, 0x50);
    let mut iface = func.interface();
    let iface_num = iface.interface_number();
    let mut alt = iface.alt_setting(0x08, 0x06, 0x50, None);
    let ep_in = alt.endpoint_bulk_in(None, 64);
    let ep_out = alt.endpoint_bulk_out(None, 64);
    drop(func);
    (iface_num, MscEndpoints { ep_in, ep_out })
}

#[embassy_executor::task]
pub async fn usb_msc_task(mut eps: MscEndpoints) -> ! {
    // Ensure internal 1.5 MiB flash vault has a valid FAT12 volume ready.
    {
        let mut guard = STORAGE.lock().await;
        if let Some(ref mut ks) = *guard {
            let _ = ks.ensure_fat12_formatted(false);
        }
    }

    let mut sense_key: u8 = 0;
    let mut sense_asc: u8 = 0;
    let mut sense_ascq: u8 = 0;
    let mut pkt = [0u8; 64];

    loop {
        eps.ep_out.wait_enabled().await;
        eps.ep_in.wait_enabled().await;
        MSC_BOT_RESET.store(false, Ordering::Release);

        'session: loop {
            let n = match eps.ep_out.read(&mut pkt).await {
                Ok(n) => n,
                Err(_) => break 'session,
            };
            if n != 31 || &pkt[0..4] != b"USBC" {
                continue;
            }

            let tag: [u8; 4] = [pkt[4], pkt[5], pkt[6], pkt[7]];
            let data_len = u32::from_le_bytes([pkt[8], pkt[9], pkt[10], pkt[11]]);
            let flags = pkt[12];
            let cb = &pkt[15..31];
            let opcode = cb[0];

            let mut csw_status: u8 = 0x00;
            let mut residue: u32 = data_len;

            match opcode {
                0x12 => {
                    // INQUIRY
                    let alloc_len = (cb[4] as usize).min(36);
                    let mut inq = [0u8; 36];
                    inq[0] = 0x00; // Direct-access block device
                    inq[1] = 0x80; // Removable
                    inq[2] = 0x02; // SPC
                    inq[3] = 0x02;
                    inq[4] = 31;
                    inq[8..16].copy_from_slice(b"GHOST   ");
                    inq[16..32].copy_from_slice(b"Secure Drive    ");
                    inq[32..36].copy_from_slice(b"0001");
                    let send_len = alloc_len.min(data_len as usize);
                    if write_bulk(&mut eps.ep_in, &inq[..send_len]).await.is_err() {
                        break 'session;
                    }
                    residue = data_len.saturating_sub(send_len as u32);
                }
                0x00 => {
                    // TEST UNIT READY
                    if DRIVE_MEDIA_CHANGED.swap(false, Ordering::AcqRel) {
                        sense_key = 0x06; // UNIT ATTENTION
                        sense_asc = 0x28;
                        sense_ascq = 0x00;
                        csw_status = 0x01;
                    } else if active_sectors() == 0 {
                        sense_key = 0x02; // NOT READY
                        sense_asc = 0x3A; // MEDIUM NOT PRESENT
                        sense_ascq = 0x00;
                        csw_status = 0x01;
                    }
                }
                0x03 => {
                    // REQUEST SENSE
                    let alloc_len = (cb[4] as usize).min(18);
                    let mut sense = [0u8; 18];
                    sense[0] = 0x70;
                    sense[2] = sense_key;
                    sense[7] = 10;
                    sense[12] = sense_asc;
                    sense[13] = sense_ascq;
                    sense_key = 0;
                    sense_asc = 0;
                    sense_ascq = 0;
                    let send_len = alloc_len.min(data_len as usize);
                    if write_bulk(&mut eps.ep_in, &sense[..send_len]).await.is_err() {
                        break 'session;
                    }
                    residue = data_len.saturating_sub(send_len as u32);
                }
                0x25 => {
                    // READ CAPACITY (10)
                    let sectors = active_sectors();
                    if sectors == 0 {
                        sense_key = 0x02;
                        sense_asc = 0x3A;
                        sense_ascq = 0x00;
                        csw_status = 0x01;
                        if data_len > 0 {
                            let _ = write_bulk(&mut eps.ep_in, &[0u8; 8]).await;
                        }
                    } else {
                        let mut cap = [0u8; 8];
                        cap[0..4].copy_from_slice(&(sectors - 1).to_be_bytes());
                        cap[4..8].copy_from_slice(&512u32.to_be_bytes());
                        let send_len = (data_len as usize).min(8);
                        if write_bulk(&mut eps.ep_in, &cap[..send_len]).await.is_err() {
                            break 'session;
                        }
                        residue = data_len.saturating_sub(send_len as u32);
                    }
                }
                0x1A => {
                    // MODE SENSE (6)
                    let mut ms = [0u8; 4];
                    ms[0] = 0x03;
                    let send_len = (data_len as usize).min(4);
                    if write_bulk(&mut eps.ep_in, &ms[..send_len]).await.is_err() {
                        break 'session;
                    }
                    residue = data_len.saturating_sub(send_len as u32);
                }
                0x5A => {
                    // MODE SENSE (10)
                    let mut ms = [0u8; 8];
                    ms[1] = 0x06;
                    let send_len = (data_len as usize).min(8);
                    if write_bulk(&mut eps.ep_in, &ms[..send_len]).await.is_err() {
                        break 'session;
                    }
                    residue = data_len.saturating_sub(send_len as u32);
                }
                0x1E | 0x1B | 0x2F | 0x35 => {
                    // PREVENT/ALLOW REMOVAL, START STOP, VERIFY, SYNC CACHE -> OK
                    residue = 0;
                }
                0x28 => {
                    // READ (10)
                    let start_lba = u32::from_be_bytes([cb[2], cb[3], cb[4], cb[5]]);
                    let blocks = u16::from_be_bytes([cb[7], cb[8]]) as u32;
                    let total_sectors = active_sectors();

                    if total_sectors == 0 || start_lba.saturating_add(blocks) > total_sectors {
                        sense_key = if total_sectors == 0 { 0x02 } else { 0x05 };
                        sense_asc = if total_sectors == 0 { 0x3A } else { 0x21 };
                        sense_ascq = 0x00;
                        csw_status = 0x01;
                    } else {
                        let mut ok = true;
                        let mut done = 0u32;
                        while done < blocks {
                            let chunk = (blocks - done).min(8) as u16;
                            if !transfer_read_chunk(start_lba + done, chunk).await {
                                ok = false;
                                break;
                            }
                            let bytes = (chunk as usize) * 512;
                            let send_res = {
                                let buf = BRIDGE_SECTOR_BUF.lock().await;
                                write_bulk(&mut eps.ep_in, &buf[..bytes]).await
                            };
                            if send_res.is_err() {
                                break 'session;
                            }
                            done += chunk as u32;
                        }
                        if ok {
                            residue = data_len.saturating_sub(done * 512);
                        } else {
                            sense_key = 0x02;
                            sense_asc = 0x3A;
                            sense_ascq = 0x00;
                            csw_status = 0x01;
                        }
                    }
                }
                0x2A => {
                    // WRITE (10)
                    let start_lba = u32::from_be_bytes([cb[2], cb[3], cb[4], cb[5]]);
                    let blocks = u16::from_be_bytes([cb[7], cb[8]]) as u32;
                    let total_sectors = active_sectors();

                    if total_sectors == 0 || start_lba.saturating_add(blocks) > total_sectors {
                        if (flags & 0x80) == 0 && data_len > 0 {
                            let _ = drain_bulk(&mut eps.ep_out, data_len as usize).await;
                        }
                        sense_key = if total_sectors == 0 { 0x02 } else { 0x05 };
                        sense_asc = if total_sectors == 0 { 0x3A } else { 0x21 };
                        sense_ascq = 0x00;
                        csw_status = 0x01;
                    } else {
                        let mut ok = true;
                        let mut done = 0u32;
                        while done < blocks {
                            let chunk = (blocks - done).min(8) as u16;
                            let bytes = (chunk as usize) * 512;
                            let recv_ok = {
                                let mut buf = BRIDGE_SECTOR_BUF.lock().await;
                                read_bulk(&mut eps.ep_out, &mut buf[..bytes]).await.is_ok()
                            };
                            if !recv_ok {
                                break 'session;
                            }
                            if !transfer_write_chunk(start_lba + done, chunk).await {
                                ok = false;
                                break;
                            }
                            done += chunk as u32;
                        }
                        if ok {
                            residue = data_len.saturating_sub(done * 512);
                        } else {
                            sense_key = 0x02;
                            sense_asc = 0x3A;
                            sense_ascq = 0x00;
                            csw_status = 0x01;
                        }
                    }
                }
                _ => {
                    if data_len > 0 && (flags & 0x80) == 0 {
                        let _ = drain_bulk(&mut eps.ep_out, data_len as usize).await;
                    }
                    sense_key = 0x05; // ILLEGAL REQUEST
                    sense_asc = 0x20; // INVALID COMMAND OPERATION CODE
                    sense_ascq = 0x00;
                    csw_status = 0x01;
                }
            }

            let mut csw = [0u8; 13];
            csw[0..4].copy_from_slice(b"USBS");
            csw[4..8].copy_from_slice(&tag);
            csw[8..12].copy_from_slice(&residue.to_le_bytes());
            csw[12] = csw_status;
            if write_bulk(&mut eps.ep_in, &csw).await.is_err() {
                break 'session;
            }
            if MSC_BOT_RESET.load(Ordering::Acquire) {
                Timer::after(Duration::from_millis(5)).await;
                break 'session;
            }
        }
    }
}

fn active_sectors() -> u32 {
    match DRIVE_MODE.load(Ordering::Acquire) {
        1 => INTERNAL_DISK_SECTORS,
        2 if WIFI_CLIENT_CONNECTED.load(Ordering::Acquire) => {
            DIRECT_DISK_SECTORS.load(Ordering::Acquire)
        }
        _ => 0,
    }
}

async fn transfer_read_chunk(start_lba: u32, count: u16) -> bool {
    let mode = DRIVE_MODE.load(Ordering::Acquire);
    if mode == DriveMode::InternalFlash as u8 {
        let mut buf = BRIDGE_SECTOR_BUF.lock().await;
        let mut guard = STORAGE.lock().await;
        let Some(ref mut ks) = *guard else {
            return false;
        };
        for i in 0..count as usize {
            let off = i * 512;
            let mut sec = [0u8; 512];
            if ks.read_disk_sector(start_lba + i as u32, &mut sec).is_err() {
                return false;
            }
            buf[off..off + 512].copy_from_slice(&sec);
        }
        true
    } else if mode == DriveMode::DirectWifi as u8 {
        while BRIDGE_RSP_SIG.signaled() {
            let _ = BRIDGE_RSP_SIG.try_take();
        }
        BRIDGE_REQ_CH
            .send(BridgeSectorReq {
                is_write: false,
                lba: start_lba,
                count,
            })
            .await;
        matches!(
            with_timeout(Duration::from_secs(7), BRIDGE_RSP_SIG.wait()).await,
            Ok(true)
        )
    } else {
        false
    }
}

async fn transfer_write_chunk(start_lba: u32, count: u16) -> bool {
    let mode = DRIVE_MODE.load(Ordering::Acquire);
    if mode == DriveMode::InternalFlash as u8 {
        let buf = BRIDGE_SECTOR_BUF.lock().await;
        let mut guard = STORAGE.lock().await;
        let Some(ref mut ks) = *guard else {
            return false;
        };
        for i in 0..count as usize {
            let off = i * 512;
            let mut sec = [0u8; 512];
            sec.copy_from_slice(&buf[off..off + 512]);
            if ks.write_disk_sector(start_lba + i as u32, &sec).is_err() {
                return false;
            }
        }
        true
    } else if mode == DriveMode::DirectWifi as u8 {
        while BRIDGE_RSP_SIG.signaled() {
            let _ = BRIDGE_RSP_SIG.try_take();
        }
        BRIDGE_REQ_CH
            .send(BridgeSectorReq {
                is_write: true,
                lba: start_lba,
                count,
            })
            .await;
        matches!(
            with_timeout(Duration::from_secs(7), BRIDGE_RSP_SIG.wait()).await,
            Ok(true)
        )
    } else {
        false
    }
}

async fn write_bulk(
    ep: &mut <Driver<'static> as UsbDriverTrait<'static>>::EndpointIn,
    mut data: &[u8],
) -> Result<(), ()> {
    while !data.is_empty() {
        let chunk = data.len().min(64);
        ep.write(&data[..chunk]).await.map_err(|_| ())?;
        data = &data[chunk..];
    }
    Ok(())
}

async fn read_bulk(
    ep: &mut <Driver<'static> as UsbDriverTrait<'static>>::EndpointOut,
    mut dst: &mut [u8],
) -> Result<(), ()> {
    let mut pkt = [0u8; 64];
    while !dst.is_empty() {
        let n = ep.read(&mut pkt).await.map_err(|_| ())?;
        let take = n.min(dst.len());
        dst[..take].copy_from_slice(&pkt[..take]);
        dst = &mut dst[take..];
    }
    Ok(())
}

async fn drain_bulk(
    ep: &mut <Driver<'static> as UsbDriverTrait<'static>>::EndpointOut,
    mut remaining: usize,
) -> Result<(), ()> {
    let mut pkt = [0u8; 64];
    while remaining > 0 {
        let n = ep.read(&mut pkt).await.map_err(|_| ())?;
        remaining = remaining.saturating_sub(n);
    }
    Ok(())
}
