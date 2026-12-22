use core::fmt::Write as _;
use core::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use embassy_time::Instant;
use esp_hal::rtc_cntl::{reset_reason, SocResetReason};
use esp_hal::system::Cpu;
use ghost_proto::{
    command::CMD_MOUSE_REPORT, FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH,
};

use crate::storage::KeyStore;
use crate::usb_hid::{BLE_CONNECTED, USB_READY};

const RTC_MAGIC: u32 = 0x4748_4447; // "GHDG"
const OFF_MAGIC: usize = 0; // u32 LE
const OFF_CRASH_KIND: usize = 4; // u8: 0 = none, 1 = panic, 2 = stall/wdt
const OFF_LAST_CMD: usize = 5; // u8: last command opcode
const OFF_RING_HEAD: usize = 6; // u16 LE
const OFF_RING_LEN: usize = 8; // u16 LE
const OFF_PANIC_LEN: usize = 10; // u16 LE
const OFF_BOOT_COUNT: usize = 12; // u32 LE
const OFF_PANIC_MSG: usize = 16; // 304 bytes
const PANIC_MSG_CAP: usize = 304;
const OFF_RING_BUF: usize = 320; // 1728 bytes
const RING_BUF_CAP: usize = 1728;
const TOTAL_RTC_LEN: usize = OFF_RING_BUF + RING_BUF_CAP; // 2048

const MAX_REPORT_LEN: usize = 3072;

#[esp_hal::ram(unstable(rtc_fast, persistent))]
static mut DIAG_RTC_RAW: [u8; TOTAL_RTC_LEN] = [0u8; TOTAL_RTC_LEN];

/// Monotonic heartbeat incremented by the main BLE loop so the watchdog detects stalls.
pub static BLE_HEARTBEAT: AtomicU32 = AtomicU32::new(0);
/// Suppresses BLE stall detection while OTA flashing is actively writing flash pages.
pub static OTA_ACTIVE: AtomicBool = AtomicBool::new(false);

struct FixedBuf<const N: usize> {
    buf: [u8; N],
    len: usize,
}

impl<const N: usize> FixedBuf<N> {
    const fn new() -> Self {
        Self {
            buf: [0u8; N],
            len: 0,
        }
    }

    fn as_bytes(&self) -> &[u8] {
        &self.buf[..self.len]
    }
}

impl<const N: usize> core::fmt::Write for FixedBuf<N> {
    fn write_str(&mut self, s: &str) -> core::fmt::Result {
        let rem = N.saturating_sub(self.len);
        if rem == 0 {
            return Ok(());
        }
        let bytes = s.as_bytes();
        let copy_len = bytes.len().min(rem);
        self.buf[self.len..self.len + copy_len].copy_from_slice(&bytes[..copy_len]);
        self.len += copy_len;
        Ok(())
    }
}

#[inline]
unsafe fn read_u16(raw: &[u8; TOTAL_RTC_LEN], off: usize) -> u16 {
    u16::from_le_bytes([raw[off], raw[off + 1]])
}

#[inline]
unsafe fn write_u16(raw: &mut [u8; TOTAL_RTC_LEN], off: usize, v: u16) {
    let b = v.to_le_bytes();
    raw[off] = b[0];
    raw[off + 1] = b[1];
}

#[inline]
unsafe fn read_u32(raw: &[u8; TOTAL_RTC_LEN], off: usize) -> u32 {
    u32::from_le_bytes([raw[off], raw[off + 1], raw[off + 2], raw[off + 3]])
}

#[inline]
unsafe fn write_u32(raw: &mut [u8; TOTAL_RTC_LEN], off: usize, v: u32) {
    let b = v.to_le_bytes();
    raw[off..off + 4].copy_from_slice(&b);
}

fn push_ring_bytes(raw: &mut [u8; TOTAL_RTC_LEN], bytes: &[u8]) {
    unsafe {
        if read_u32(raw, OFF_MAGIC) != RTC_MAGIC {
            return;
        }
        let mut head = (read_u16(raw, OFF_RING_HEAD) as usize) % RING_BUF_CAP;
        let mut len = (read_u16(raw, OFF_RING_LEN) as usize).min(RING_BUF_CAP);
        for &b in bytes {
            let safe = if b.is_ascii() { b } else { b'?' };
            raw[OFF_RING_BUF + head] = safe;
            head = (head + 1) % RING_BUF_CAP;
            if len < RING_BUF_CAP {
                len += 1;
            }
        }
        write_u16(raw, OFF_RING_HEAD, head as u16);
        write_u16(raw, OFF_RING_LEN, len as u16);
    }
}

fn copy_ring_unwrapped(raw: &[u8; TOTAL_RTC_LEN], dst: &mut alloc::vec::Vec<u8>) {
    unsafe {
        let head = (read_u16(raw, OFF_RING_HEAD) as usize) % RING_BUF_CAP;
        let len = (read_u16(raw, OFF_RING_LEN) as usize).min(RING_BUF_CAP);
        if len == 0 {
            return;
        }
        let start = if len < RING_BUF_CAP { 0 } else { head };
        for i in 0..len {
            let idx = (start + i) % RING_BUF_CAP;
            dst.push(raw[OFF_RING_BUF + idx]);
        }
    }
}

fn is_abnormal_reset(reason: Option<SocResetReason>) -> bool {
    matches!(
        reason,
        Some(
            SocResetReason::CoreMwdt0
                | SocResetReason::CoreMwdt1
                | SocResetReason::CoreRtcWdt
                | SocResetReason::CpuMwdt0
                | SocResetReason::CpuMwdt1
                | SocResetReason::CpuRtcWdt
                | SocResetReason::SysRtcWdt
                | SocResetReason::SysSuperWdt
                | SocResetReason::SysBrownOut
                | SocResetReason::SysClkGlitch
                | SocResetReason::CorePwrGlitch
        )
    )
}

fn reset_reason_name(reason: Option<SocResetReason>) -> &'static str {
    match reason {
        Some(SocResetReason::ChipPowerOn) => "PowerOn",
        Some(SocResetReason::CoreSw) => "CoreSw",
        Some(SocResetReason::CoreDeepSleep) => "DeepSleep",
        Some(SocResetReason::CoreMwdt0) => "CoreMwdt0",
        Some(SocResetReason::CoreMwdt1) => "CoreMwdt1",
        Some(SocResetReason::CoreRtcWdt) => "CoreRtcWdt",
        Some(SocResetReason::CpuMwdt0) => "CpuMwdt0",
        Some(SocResetReason::CpuSw) => "CpuSw",
        Some(SocResetReason::CpuRtcWdt) => "CpuRtcWdt",
        Some(SocResetReason::SysBrownOut) => "BrownOut",
        Some(SocResetReason::SysRtcWdt) => "SysRtcWdt",
        Some(SocResetReason::CpuMwdt1) => "CpuMwdt1",
        Some(SocResetReason::SysSuperWdt) => "SuperWdt",
        Some(SocResetReason::SysClkGlitch) => "ClkGlitch",
        Some(SocResetReason::CoreEfuseCrc) => "EfuseCrc",
        Some(SocResetReason::CoreUsbUart) => "UsbUart",
        Some(SocResetReason::CoreUsbJtag) => "UsbJtag",
        Some(SocResetReason::CorePwrGlitch) => "PwrGlitch",
        None => "Unknown",
    }
}

/// Records a non-sensitive diagnostic event into the persistent RTC RAM ring buffer.
/// Never pass user text, keystrokes, secrets, FIDO data, or filenames here.
pub fn record_event(msg: &str) {
    let uptime_ms = Instant::now().as_millis();
    let mut line = FixedBuf::<128>::new();
    let _ = writeln!(line, "[{}] {}", uptime_ms, msg);
    critical_section::with(|_| unsafe {
        let raw = &mut *core::ptr::addr_of_mut!(DIAG_RTC_RAW);
        push_ring_bytes(raw, line.as_bytes());
    });
}

/// Records the numeric opcode of the last decrypted protocol command.
/// Mouse stream reports (0x06) update `last_cmd` without flooding the ring buffer.
pub fn record_cmd(opcode: u8) {
    critical_section::with(|_| unsafe {
        let raw = &mut *core::ptr::addr_of_mut!(DIAG_RTC_RAW);
        if read_u32(raw, OFF_MAGIC) != RTC_MAGIC {
            return;
        }
        raw[OFF_LAST_CMD] = opcode;
    });
    if opcode == CMD_MOUSE_REPORT {
        return;
    }
    let uptime_ms = Instant::now().as_millis();
    let mut line = FixedBuf::<48>::new();
    let _ = writeln!(line, "[{}] cmd=0x{:02x}", uptime_ms, opcode);
    critical_section::with(|_| unsafe {
        let raw = &mut *core::ptr::addr_of_mut!(DIAG_RTC_RAW);
        push_ring_bytes(raw, line.as_bytes());
    });
}

/// Marks a stall/watchdog event in persistent RTC RAM right before resetting.
pub fn mark_stall(reason: &str) {
    critical_section::with(|_| unsafe {
        let raw = &mut *core::ptr::addr_of_mut!(DIAG_RTC_RAW);
        write_u32(raw, OFF_MAGIC, RTC_MAGIC);
        raw[OFF_CRASH_KIND] = 2;
        let bytes = reason.as_bytes();
        let copy_len = bytes.len().min(PANIC_MSG_CAP);
        raw[OFF_PANIC_MSG..OFF_PANIC_MSG + copy_len].copy_from_slice(&bytes[..copy_len]);
        write_u16(raw, OFF_PANIC_LEN, copy_len as u16);
    });
}

/// Checks RTC RAM on boot; if the previous run ended in a panic, stall, or WDT reset,
/// persists a clean privacy-safe crash report to flash (0x3F6000) and `CRASH.TXT` on FAT12.
pub fn init_and_check_crash(ks: &mut KeyStore<'_>, board_name: &str) {
    let reason = reset_reason(Cpu::ProCpu);
    let reason_str = reset_reason_name(reason);

    let (crash_report, next_boot_count) = critical_section::with(|_| unsafe {
        let raw = &mut *core::ptr::addr_of_mut!(DIAG_RTC_RAW);
        let valid_magic = read_u32(raw, OFF_MAGIC) == RTC_MAGIC;
        let prev_boot_count = if valid_magic {
            read_u32(raw, OFF_BOOT_COUNT)
        } else {
            0
        };
        let crash_kind = if valid_magic { raw[OFF_CRASH_KIND] } else { 0 };
        let last_cmd = if valid_magic { raw[OFF_LAST_CMD] } else { 0 };
        let panic_len = if valid_magic {
            (read_u16(raw, OFF_PANIC_LEN) as usize).min(PANIC_MSG_CAP)
        } else {
            0
        };

        let crashed = valid_magic && (crash_kind != 0 || is_abnormal_reset(reason));
        let report_opt = if crashed {
            let mut hdr = FixedBuf::<512>::new();
            let kind_str = match crash_kind {
                1 => "panic",
                2 => "stall_watchdog",
                _ => "abnormal_reset",
            };
            let _ = writeln!(hdr, "=== GHOST Crash Report ===");
            let _ = writeln!(
                hdr,
                "fw: v{}.{}.{}",
                FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH
            );
            let _ = writeln!(hdr, "board: {}", board_name);
            let _ = writeln!(hdr, "reset_reason: {}", reason_str);
            let _ = writeln!(hdr, "crash_kind: {}", kind_str);
            let _ = writeln!(hdr, "prev_boot_count: {}", prev_boot_count);
            let _ = writeln!(hdr, "last_cmd: 0x{:02x}", last_cmd);
            if panic_len > 0 {
                let _ = writeln!(hdr, "details:");
            }

            let mut out = alloc::vec::Vec::with_capacity(MAX_REPORT_LEN);
            out.extend_from_slice(hdr.as_bytes());
            if panic_len > 0 {
                out.extend_from_slice(&raw[OFF_PANIC_MSG..OFF_PANIC_MSG + panic_len]);
                if !out.ends_with(b"\n") {
                    out.push(b'\n');
                }
            }
            out.extend_from_slice(b"--- recent_events ---\n");
            copy_ring_unwrapped(raw, &mut out);
            if out.len() > MAX_REPORT_LEN {
                out.truncate(MAX_REPORT_LEN);
            }
            Some(out)
        } else {
            None
        };

        let next_bc = prev_boot_count.wrapping_add(1).max(1);
        write_u32(raw, OFF_MAGIC, RTC_MAGIC);
        raw[OFF_CRASH_KIND] = 0;
        raw[OFF_LAST_CMD] = 0;
        write_u16(raw, OFF_RING_HEAD, 0);
        write_u16(raw, OFF_RING_LEN, 0);
        write_u16(raw, OFF_PANIC_LEN, 0);
        write_u32(raw, OFF_BOOT_COUNT, next_bc);
        (report_opt, next_bc)
    });

    if let Some(report) = crash_report {
        log::warn!("Previous crash detected ({} B); saving report", report.len());
        let _ = ks.save_diag_log(&report);
        let _ = ks.write_fat12_root_file(*b"CRASH   TXT", &report);
    }

    let mut boot_msg = FixedBuf::<96>::new();
    let _ = write!(
        boot_msg,
        "boot fw={}.{}.{} boot={} reset={}",
        FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH, next_boot_count, reason_str
    );
    if let Ok(s) = core::str::from_utf8(boot_msg.as_bytes()) {
        record_event(s);
    }
}

/// Formats a live privacy-safe diagnostic snapshot when no crash report is stored.
pub fn format_live_report(board_name: &str) -> alloc::vec::Vec<u8> {
    let uptime_ms = Instant::now().as_millis();
    let usb_ready = USB_READY.load(Ordering::Acquire);
    let ble_conn = BLE_CONNECTED.load(Ordering::Acquire);

    critical_section::with(|_| unsafe {
        let raw = &*core::ptr::addr_of!(DIAG_RTC_RAW);
        let valid = read_u32(raw, OFF_MAGIC) == RTC_MAGIC;
        let boot_count = if valid { read_u32(raw, OFF_BOOT_COUNT) } else { 0 };
        let last_cmd = if valid { raw[OFF_LAST_CMD] } else { 0 };

        let mut hdr = FixedBuf::<512>::new();
        let _ = writeln!(hdr, "=== GHOST Live Diagnostics ===");
        let _ = writeln!(
            hdr,
            "fw: v{}.{}.{}",
            FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH
        );
        let _ = writeln!(hdr, "board: {}", board_name);
        let _ = writeln!(hdr, "boot_count: {}", boot_count);
        let _ = writeln!(hdr, "uptime_ms: {}", uptime_ms);
        let _ = writeln!(hdr, "usb_ready: {}", usb_ready);
        let _ = writeln!(hdr, "ble_connected: {}", ble_conn);
        let _ = writeln!(hdr, "last_cmd: 0x{:02x}", last_cmd);
        let _ = writeln!(hdr, "--- recent_events ---");

        let mut out = alloc::vec::Vec::with_capacity(MAX_REPORT_LEN);
        out.extend_from_slice(hdr.as_bytes());
        if valid {
            copy_ring_unwrapped(raw, &mut out);
        }
        if out.len() > MAX_REPORT_LEN {
            out.truncate(MAX_REPORT_LEN);
        }
        out
    })
}

#[panic_handler]
fn panic_handler(info: &core::panic::PanicInfo) -> ! {
    let mut msg = FixedBuf::<PANIC_MSG_CAP>::new();
    if let Some(loc) = info.location() {
        let _ = writeln!(msg, "{}:{}", loc.file(), loc.line());
    }
    let _ = writeln!(msg, "{}", info.message());

    let bt = esp_backtrace::Backtrace::capture();
    let _ = write!(msg, "bt:");
    for frame in bt.frames().iter().take(8) {
        let _ = write!(msg, " 0x{:x}", frame.program_counter());
    }
    let _ = writeln!(msg);

    unsafe {
        let raw = &mut *core::ptr::addr_of_mut!(DIAG_RTC_RAW);
        write_u32(raw, OFF_MAGIC, RTC_MAGIC);
        raw[OFF_CRASH_KIND] = 1;
        let bytes = msg.as_bytes();
        raw[OFF_PANIC_MSG..OFF_PANIC_MSG + bytes.len()].copy_from_slice(bytes);
        write_u16(raw, OFF_PANIC_LEN, bytes.len() as u16);
    }

    esp_println::println!("\n=== GHOST PANIC ===");
    if let Ok(s) = core::str::from_utf8(msg.as_bytes()) {
        esp_println::println!("{}", s);
    }
    esp_hal::system::software_reset();
}
