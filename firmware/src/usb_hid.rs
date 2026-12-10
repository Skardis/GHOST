use core::sync::atomic::{AtomicBool, Ordering};
use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, channel::Channel};
use embassy_time::{Duration, Timer};
use embassy_usb::{
    class::hid::{Config as HidConfig, HidBootProtocol, HidSubclass, HidWriter, State as HidState},
    Builder, Config as UsbConfig, Handler, UsbDevice,
};
use esp_hal::usb::otg::embassy_usb_device::Driver;
use ghost_proto::command::{MAX_KEYSTROKES, PAUSE_MODIFIER};
use static_cell::StaticCell;
use zeroize::Zeroize;

use crate::led::{set_led_state, LedState};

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

pub static USB_READY: AtomicBool = AtomicBool::new(false);
pub static TYPING_ACTIVE: AtomicBool = AtomicBool::new(false);
pub static ABORT_TYPING: AtomicBool = AtomicBool::new(false);
pub static BLE_CONNECTED: AtomicBool = AtomicBool::new(false);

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
}

pub fn init_usb_hid(
    driver: Driver<'static>,
) -> (
    UsbDevice<'static, Driver<'static>>,
    HidWriter<'static, Driver<'static>, 8>,
) {
    // 0x1209:0x0001 is an official pid.codes test VID/PID for development.
    // Replace with a dedicated registered pid.codes PID for public releases.
    let mut config = UsbConfig::new(0x1209, 0x0001);
    config.manufacturer = Some("GHOST");
    config.product = Some("GHOST Secure Keyboard");
    config.serial_number = Some("GHOST-v1");
    config.max_power = 150;
    config.max_packet_size_0 = 64;

    static CONFIG_DESC: StaticCell<[u8; 256]> = StaticCell::new();
    static BOS_DESC: StaticCell<[u8; 256]> = StaticCell::new();
    static MSOS_DESC: StaticCell<[u8; 128]> = StaticCell::new();
    static CONTROL_BUF: StaticCell<[u8; 64]> = StaticCell::new();
    static HID_STATE: StaticCell<HidState<'static>> = StaticCell::new();
    static HANDLER: StaticCell<UsbStatusHandler> = StaticCell::new();

    let mut builder = Builder::new(
        driver,
        config,
        CONFIG_DESC.init([0; 256]),
        BOS_DESC.init([0; 256]),
        MSOS_DESC.init([0; 128]),
        CONTROL_BUF.init([0; 64]),
    );

    builder.handler(HANDLER.init(UsbStatusHandler::new()));

    let hid_config = HidConfig {
        report_descriptor: KEYBOARD_REPORT_DESC,
        request_handler: None,
        poll_ms: 10,
        max_packet_size: 8,
        hid_subclass: HidSubclass::Boot,
        hid_boot_protocol: HidBootProtocol::Keyboard,
    };

    let hid_state = HID_STATE.init(HidState::new());
    let writer = HidWriter::<_, 8>::new(&mut builder, hid_state, hid_config);
    let usb = builder.build();
    (usb, writer)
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
