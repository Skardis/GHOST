use core::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use embassy_futures::select::{select3, Either3};
use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, channel::Channel, signal::Signal};
use embassy_time::{Duration, Timer};
use embassy_usb::{
    class::hid::{
        Config as HidConfig, HidBootProtocol, HidReaderWriter, HidSubclass, HidWriter,
        State as HidState,
    },
    control::{InResponse, Recipient, Request, RequestType},
    Builder, Config as UsbConfig, Handler, UsbDevice,
};
use esp_hal::usb::otg::embassy_usb_device::Driver;
use ghost_proto::command::{MouseReport, MAX_KEYSTROKES, PAUSE_MODIFIER};
use static_cell::StaticCell;
use zeroize::Zeroize;

use crate::{
    fido2::FIDO_REPORT_DESC,
    led::{set_led_state, LedState},
    usb_msc::{register_usb_msc, MscControlHandler, MscEndpoints},
};

/// Standard 63-byte USB HID Boot Keyboard Report Descriptor.
const KEYBOARD_REPORT_DESC: &[u8] = &[
    0x05, 0x01, // Usage Page (Generic Desktop Ctrls)
    0x09, 0x06, // Usage (Keyboard)
    0xA1, 0x01, // Collection (Application)
    0x05, 0x07, //   Usage Page (Kbrd/Keypad)
    0x19, 0xE0, //   Usage Minimum (0xE0)
    0x29, 0xE7, //   Usage Maximum (0xE7)
    0x15, 0x00, //   Logical Minimum (0)
    0x25, 0x01, //   Logical Maximum (1)
    0x75, 0x01, //   Report Size (1)
    0x95, 0x08, //   Report Count (8)
    0x81, 0x02, //   Input (Data,Var,Abs) - Modifier byte
    0x95, 0x01, //   Report Count (1)
    0x75, 0x08, //   Report Size (8)
    0x81, 0x03, //   Input (Const,Var,Abs) - Reserved byte
    0x95, 0x05, //   Report Count (5)
    0x75, 0x01, //   Report Size (1)
    0x05, 0x08, //   Usage Page (LEDs)
    0x19, 0x01, //   Usage Minimum (Num Lock)
    0x29, 0x05, //   Usage Maximum (Kana)
    0x91, 0x02, //   Output (Data,Var,Abs) - LED report
    0x95, 0x01, //   Report Count (1)
    0x75, 0x03, //   Report Size (3)
    0x91, 0x03, //   Output (Const,Var,Abs) - LED padding
    0x95, 0x06, //   Report Count (6)
    0x75, 0x08, //   Report Size (8)
    0x15, 0x00, //   Logical Minimum (0)
    0x25, 0x65, //   Logical Maximum (101)
    0x05, 0x07, //   Usage Page (Kbrd/Keypad)
    0x19, 0x00, //   Usage Minimum (0x00)
    0x29, 0x65, //   Usage Maximum (0x65)
    0x81, 0x00, //   Input (Data,Array,Abs) - Keycodes
    0xC0,       // End Collection
];

/// Composite Aux HID Report Descriptor (Mouse + Consumer Control, 92 bytes):
/// - Report ID 1 (6 bytes): Relative Mouse (3 buttons + X/Y/Wheel/AC Pan)
/// - Report ID 2 (3 bytes): Consumer Control (Media & volume keys)
const AUX_HID_MOUSE_AND_MEDIA_DESC: &[u8] = &[
    // Report ID 1: Mouse + Horizontal Pan (67 bytes)
    0x05, 0x01,       // Usage Page (Generic Desktop Ctrls)
    0x09, 0x02,       // Usage (Mouse)
    0xA1, 0x01,       // Collection (Application)
    0x85, 0x01,       //   Report ID (1)
    0x09, 0x01,       //   Usage (Pointer)
    0xA1, 0x00,       //   Collection (Physical)
    0x05, 0x09,       //     Usage Page (Button)
    0x19, 0x01,       //     Usage Minimum (0x01)
    0x29, 0x03,       //     Usage Maximum (0x03)
    0x15, 0x00,       //     Logical Minimum (0)
    0x25, 0x01,       //     Logical Maximum (1)
    0x95, 0x03,       //     Report Count (3)
    0x75, 0x01,       //     Report Size (1)
    0x81, 0x02,       //     Input (Data,Var,Abs) - 3 buttons
    0x95, 0x01,       //     Report Count (1)
    0x75, 0x05,       //     Report Size (5)
    0x81, 0x03,       //     Input (Const,Var,Abs) - padding
    0x05, 0x01,       //     Usage Page (Generic Desktop Ctrls)
    0x09, 0x30,       //     Usage (X)
    0x09, 0x31,       //     Usage (Y)
    0x09, 0x38,       //     Usage (Wheel)
    0x15, 0x81,       //     Logical Minimum (-127)
    0x25, 0x7F,       //     Logical Maximum (127)
    0x75, 0x08,       //     Report Size (8)
    0x95, 0x03,       //     Report Count (3)
    0x81, 0x06,       //     Input (Data,Var,Rel) - X, Y, Wheel
    0x05, 0x0C,       //     Usage Page (Consumer)
    0x0A, 0x38, 0x02, //     Usage (AC Pan)
    0x15, 0x81,       //     Logical Minimum (-127)
    0x25, 0x7F,       //     Logical Maximum (127)
    0x75, 0x08,       //     Report Size (8)
    0x95, 0x01,       //     Report Count (1)
    0x81, 0x06,       //     Input (Data,Var,Rel) - Pan
    0xC0,             //   End Collection
    0xC0,             // End Collection
    // Report ID 2: Consumer Control (25 bytes)
    0x05, 0x0C,       // Usage Page (Consumer)
    0x09, 0x01,       // Usage (Consumer Control)
    0xA1, 0x01,       // Collection (Application)
    0x85, 0x02,       //   Report ID (2)
    0x15, 0x00,       //   Logical Minimum (0)
    0x26, 0xFF, 0x03, //   Logical Maximum (0x03FF)
    0x19, 0x00,       //   Usage Minimum (0)
    0x2A, 0xFF, 0x03, //   Usage Maximum (0x03FF)
    0x75, 0x10,       //   Report Size (16)
    0x95, 0x01,       //   Report Count (1)
    0x81, 0x00,       //   Input (Data,Array,Abs)
    0xC0,             // End Collection
];

/// Aux HID Report Descriptor without Mouse (Consumer Control + Vendor padding, 92 bytes):
/// Keeps laptop built-in touchpads active when the GHOST Touchpad tab is not in use.
const AUX_HID_MEDIA_ONLY_DESC: &[u8] = &[
    // Report ID 2: Consumer Control (25 bytes)
    0x05, 0x0C,       // Usage Page (Consumer)
    0x09, 0x01,       // Usage (Consumer Control)
    0xA1, 0x01,       // Collection (Application)
    0x85, 0x02,       //   Report ID (2)
    0x15, 0x00,       //   Logical Minimum (0)
    0x26, 0xFF, 0x03, //   Logical Maximum (0x03FF)
    0x19, 0x00,       //   Usage Minimum (0)
    0x2A, 0xFF, 0x03, //   Usage Maximum (0x03FF)
    0x75, 0x10,       //   Report Size (16)
    0x95, 0x01,       //   Report Count (1)
    0x81, 0x00,       //   Input (Data,Array,Abs)
    0xC0,             // End Collection
    // Report ID 3: Vendor-defined padding (69 bytes -> total 94 bytes)
    0x06, 0x00, 0xFF, // Usage Page (Vendor Defined 0xFF00)
    0x09, 0x01,       // Usage (0x01)
    0xA1, 0x01,       // Collection (Application)
    0x85, 0x03,       //   Report ID (3)
    0x15, 0x00,       //   Logical Minimum (0)
    0x26, 0xFF, 0x00, //   Logical Maximum (255)
    0x75, 0x01,       //   Report Size (1)
    0x95, 0x01,       //   Report Count (1)
    0x15, 0x00,       //   Logical Minimum (0) - 2B alignment for exact 94B length
    0x09, 0x02, 0xB1, 0x03, 0x09, 0x02, 0xB1, 0x03,
    0x09, 0x02, 0xB1, 0x03, 0x09, 0x02, 0xB1, 0x03,
    0x09, 0x02, 0xB1, 0x03, 0x09, 0x02, 0xB1, 0x03,
    0x09, 0x02, 0xB1, 0x03, 0x09, 0x02, 0xB1, 0x03,
    0x09, 0x02, 0xB1, 0x03, 0x09, 0x02, 0xB1, 0x03,
    0x09, 0x02, 0xB1, 0x03, 0x09, 0x02, 0xB1, 0x03,
    0xC0,             // End Collection
];

const _: () = assert!(AUX_HID_MOUSE_AND_MEDIA_DESC.len() == AUX_HID_MEDIA_ONLY_DESC.len());

pub static USB_READY: AtomicBool = AtomicBool::new(false);
pub static USB_MOUSE_ENABLED: AtomicBool = AtomicBool::new(false);
pub static USB_REENUM_SIG: Signal<CriticalSectionRawMutex, ()> = Signal::new();
pub static TYPING_ACTIVE: AtomicBool = AtomicBool::new(false);
pub static ABORT_TYPING: AtomicBool = AtomicBool::new(false);
pub static BLE_CONNECTED: AtomicBool = AtomicBool::new(false);
pub static JIGGLER_ENABLED: AtomicBool = AtomicBool::new(false);
pub static JIGGLER_INTERVAL_SECS: AtomicU8 = AtomicU8::new(30);
pub static JIGGLER_WAKE: Signal<CriticalSectionRawMutex, ()> = Signal::new();

pub fn set_usb_mouse_enabled(enabled: bool) {
    if USB_MOUSE_ENABLED.swap(enabled, Ordering::AcqRel) != enabled {
        log::info!("USB Mouse HID -> {} (soft re-enumerate)", enabled);
        USB_REENUM_SIG.signal(());
    }
}

const USB_FS_DCTL: *mut u32 = 0x6008_0804 as *mut u32;
const DCTL_SFTDISCON: u32 = 1 << 1;

async fn trigger_usb_reenumerate() {
    USB_READY.store(false, Ordering::Release);
    unsafe {
        let v = core::ptr::read_volatile(USB_FS_DCTL);
        core::ptr::write_volatile(USB_FS_DCTL, v | DCTL_SFTDISCON);
    }
    Timer::after(Duration::from_millis(350)).await;
    unsafe {
        let v = core::ptr::read_volatile(USB_FS_DCTL);
        core::ptr::write_volatile(USB_FS_DCTL, v & !DCTL_SFTDISCON);
    }
}

#[derive(Debug, Clone, Copy)]
pub enum AuxHidCommand {
    Mouse(MouseReport),
    ConsumerKey(u16),
}

pub static AUX_HID_QUEUE: Channel<CriticalSectionRawMutex, AuxHidCommand, 16> = Channel::new();

pub struct KeystrokeJob {
    pub delay_ms: u8,
    pub count: u16,
    pub pairs: [u8; MAX_KEYSTROKES * 2],
}

impl Default for KeystrokeJob {
    fn default() -> Self {
        Self::new()
    }
}

impl KeystrokeJob {
    pub const fn new() -> Self {
        Self {
            delay_ms: 12,
            count: 0,
            pairs: [0u8; MAX_KEYSTROKES * 2],
        }
    }
}

impl Zeroize for KeystrokeJob {
    fn zeroize(&mut self) {
        self.delay_ms.zeroize();
        self.count.zeroize();
        self.pairs.zeroize();
    }
}

pub static KEYSTROKE_QUEUE: Channel<CriticalSectionRawMutex, KeystrokeJob, 1> = Channel::new();

struct UsbStatusHandler {
    configured: bool,
    suspended: bool,
}

impl UsbStatusHandler {
    const fn new() -> Self {
        Self {
            configured: false,
            suspended: false,
        }
    }

    fn update_ready(&self) {
        USB_READY.store(self.configured && !self.suspended, Ordering::Release);
    }
}

impl Handler for UsbStatusHandler {
    fn enabled(&mut self, enabled: bool) {
        if !enabled {
            self.configured = false;
            self.update_ready();
        }
    }

    fn reset(&mut self) {
        self.configured = false;
        self.suspended = false;
        self.update_ready();
    }

    fn configured(&mut self, configured: bool) {
        self.configured = configured;
        self.update_ready();
        log::info!("USB HID configured={}", configured);
    }

    fn suspended(&mut self, suspended: bool) {
        self.suspended = suspended;
        self.update_ready();
    }

    fn control_in<'a>(&'a mut self, req: Request, _buf: &'a mut [u8]) -> Option<InResponse<'a>> {
        if req.request_type == RequestType::Standard
            && req.recipient == Recipient::Interface
            && req.request == Request::GET_DESCRIPTOR
            && req.index == 1
            && ((req.value >> 8) as u8) == 0x22
        {
            let desc = if USB_MOUSE_ENABLED.load(Ordering::Acquire) {
                AUX_HID_MOUSE_AND_MEDIA_DESC
            } else {
                AUX_HID_MEDIA_ONLY_DESC
            };
            return Some(InResponse::Accepted(desc));
        }
        None
    }
}

pub fn init_usb_hid(
    driver: Driver<'static>,
) -> (
    UsbDevice<'static, Driver<'static>>,
    HidWriter<'static, Driver<'static>, 8>,
    HidWriter<'static, Driver<'static>, 8>,
    HidReaderWriter<'static, Driver<'static>, 64, 64>,
    MscEndpoints,
) {
    // 0x1209:0x0001 is an official pid.codes test VID/PID for development.
    // Replace with a dedicated registered pid.codes PID for public releases.
    let mut config = UsbConfig::new(0x1209, 0x0001);
    config.manufacturer = Some("GHOST");
    config.product = Some("GHOST Security Suite");
    config.serial_number = Some("GHOST-v1");
    config.max_power = 250;
    config.max_packet_size_0 = 64;

    static CONFIG_DESC: StaticCell<[u8; 512]> = StaticCell::new();
    static BOS_DESC: StaticCell<[u8; 256]> = StaticCell::new();
    static MSOS_DESC: StaticCell<[u8; 128]> = StaticCell::new();
    static CONTROL_BUF: StaticCell<[u8; 64]> = StaticCell::new();
    static HID_KBD_STATE: StaticCell<HidState<'static>> = StaticCell::new();
    static HID_AUX_STATE: StaticCell<HidState<'static>> = StaticCell::new();
    static HID_FIDO_STATE: StaticCell<HidState<'static>> = StaticCell::new();
    static HANDLER: StaticCell<UsbStatusHandler> = StaticCell::new();
    static MSC_HANDLER: StaticCell<MscControlHandler> = StaticCell::new();

    let mut builder = Builder::new(
        driver,
        config,
        CONFIG_DESC.init([0; 512]),
        BOS_DESC.init([0; 256]),
        MSOS_DESC.init([0; 128]),
        CONTROL_BUF.init([0; 64]),
    );

    builder.handler(HANDLER.init(UsbStatusHandler::new()));

    // Interface 0: Boot-compatible USB HID Keyboard (8-byte report, no Report ID)
    let kbd_config = HidConfig {
        report_descriptor: KEYBOARD_REPORT_DESC,
        request_handler: None,
        poll_ms: 10,
        max_packet_size: 8,
        hid_subclass: HidSubclass::Boot,
        hid_boot_protocol: HidBootProtocol::Keyboard,
    };
    let kbd_writer = HidWriter::<_, 8>::new(
        &mut builder,
        HID_KBD_STATE.init(HidState::new()),
        kbd_config,
    );

    // Interface 1: Aux Composite HID (Dynamic Mouse + Media Consumer Control)
    let aux_config = HidConfig {
        report_descriptor: AUX_HID_MEDIA_ONLY_DESC,
        request_handler: None,
        poll_ms: 8,
        max_packet_size: 8,
        hid_subclass: HidSubclass::No,
        hid_boot_protocol: HidBootProtocol::None,
    };
    let aux_writer = HidWriter::<_, 8>::new(
        &mut builder,
        HID_AUX_STATE.init(HidState::new()),
        aux_config,
    );

    // Interface 2: FIDO2 / U2F Security Key (CTAPHID 64-byte IN + OUT)
    let fido_config = HidConfig {
        report_descriptor: FIDO_REPORT_DESC,
        request_handler: None,
        poll_ms: 5,
        max_packet_size: 64,
        hid_subclass: HidSubclass::No,
        hid_boot_protocol: HidBootProtocol::None,
    };
    let fido_rw = HidReaderWriter::<_, 64, 64>::new(
        &mut builder,
        HID_FIDO_STATE.init(HidState::new()),
        fido_config,
    );

    // Interface 3: USB Mass Storage BOT (Off / 1.5MB Internal Flash / Wi-Fi Bridge)
    let (msc_iface, msc_eps) = register_usb_msc(&mut builder);
    builder.handler(MSC_HANDLER.init(MscControlHandler::new(msc_iface)));

    let usb = builder.build();
    (usb, kbd_writer, aux_writer, fido_rw, msc_eps)
}

#[embassy_executor::task]
pub async fn usb_device_task(mut usb: UsbDevice<'static, Driver<'static>>) -> ! {
    usb.run().await
}

#[embassy_executor::task]
pub async fn hid_player_task(mut writer: HidWriter<'static, Driver<'static>, 8>) -> ! {
    let release = [0u8; 8];
    loop {
        let mut job = KEYSTROKE_QUEUE.receive().await;
        TYPING_ACTIVE.store(true, Ordering::Release);
        ABORT_TYPING.store(false, Ordering::Release);
        set_led_state(LedState::Typing);

        let delay = (job.delay_ms as u64).clamp(2, 100);
        let total = (job.count as usize).min(MAX_KEYSTROKES);

        for i in 0..total {
            if ABORT_TYPING.load(Ordering::Acquire) {
                log::warn!("Typing aborted by user");
                let _ = writer.write(&release).await;
                break;
            }
            let modifier = job.pairs[i * 2];
            let keycode = job.pairs[i * 2 + 1];

            if modifier == PAUSE_MODIFIER {
                let pause_ms = (keycode as u64) * 10;
                Timer::after(Duration::from_millis(pause_ms)).await;
                continue;
            }

            let report = [modifier, 0, keycode, 0, 0, 0, 0, 0];
            if writer.write(&report).await.is_err() {
                break;
            }
            Timer::after(Duration::from_millis(delay)).await;
            if writer.write(&release).await.is_err() {
                break;
            }
            Timer::after(Duration::from_millis(delay)).await;
        }

        // Always send a clean key-release and zeroize the keystroke buffer!
        let _ = writer.write(&release).await;
        job.zeroize();

        TYPING_ACTIVE.store(false, Ordering::Release);
        ABORT_TYPING.store(false, Ordering::Release);
        if BLE_CONNECTED.load(Ordering::Acquire) {
            set_led_state(LedState::Connected);
        } else {
            set_led_state(LedState::Idle);
        }
    }
}

#[embassy_executor::task]
pub async fn aux_hid_task(mut writer: HidWriter<'static, Driver<'static>, 8>) -> ! {
    loop {
        let jiggler_wait = async {
            if JIGGLER_ENABLED.load(Ordering::Acquire) {
                let secs = (JIGGLER_INTERVAL_SECS.load(Ordering::Acquire) as u64).clamp(5, 255);
                Timer::after(Duration::from_secs(secs)).await;
            } else {
                JIGGLER_WAKE.wait().await;
            }
        };

        match select3(AUX_HID_QUEUE.receive(), jiggler_wait, USB_REENUM_SIG.wait()).await {
            Either3::First(cmd) => match cmd {
                AuxHidCommand::Mouse(r) => {
                    if USB_MOUSE_ENABLED.load(Ordering::Acquire) {
                        let report = [
                            0x01,
                            r.buttons & 0x07,
                            r.dx.clamp(-127, 127) as u8,
                            r.dy.clamp(-127, 127) as u8,
                            r.wheel.clamp(-127, 127) as u8,
                            r.pan.clamp(-127, 127) as u8,
                        ];
                        let _ = writer.write(&report).await;
                    }
                }
                AuxHidCommand::ConsumerKey(usage) => {
                    let le = usage.to_le_bytes();
                    let press = [0x02, le[0], le[1]];
                    if writer.write(&press).await.is_ok() {
                        Timer::after(Duration::from_millis(25)).await;
                        let release = [0x02, 0x00, 0x00];
                        let _ = writer.write(&release).await;
                    }
                }
            },
            Either3::Second(()) => {
                if JIGGLER_ENABLED.load(Ordering::Acquire)
                    && USB_MOUSE_ENABLED.load(Ordering::Acquire)
                    && USB_READY.load(Ordering::Acquire)
                {
                    let right = [0x01, 0x00, 1u8, 0, 0, 0];
                    if writer.write(&right).await.is_ok() {
                        Timer::after(Duration::from_millis(40)).await;
                        let left = [0x01, 0x00, (-1i8) as u8, 0, 0, 0];
                        let _ = writer.write(&left).await;
                    }
                }
            }
            Either3::Third(()) => {
                trigger_usb_reenumerate().await;
            }
        }
    }
}
