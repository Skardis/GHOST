use alloc::boxed::Box;
use core::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use embassy_futures::{
    join::join5,
    select::select,
};
use embassy_sync::{
    blocking_mutex::raw::CriticalSectionRawMutex, channel::Channel, signal::Signal,
};
use embassy_time::{with_timeout, Duration, Timer};
use embassy_usb::{
    class::hid::{
        Config as HidConfig, HidBootProtocol, HidReaderWriter, HidSubclass, HidWriter,
        State as HidState,
    },
    Builder, Config as UsbConfig, Handler,
};
use esp_hal::usb::otg::{embassy_usb_device::Driver as UsbDriver, Usb};
use ghost_proto::command::{DriveMode, MouseReport, MAX_KEYSTROKES, PAUSE_MODIFIER};
use zeroize::Zeroize;

use crate::{
    fido2::{run_fido, FIDO_REPORT_DESC},
    led::{set_led_state, LedState},
    usb_msc::{register_usb_msc, run_usb_msc, MscControlHandler, MscEndpoints},
    wifi_bridge::DRIVE_MODE,
};

/// Single official VID/PID pair.
/// 0x1209:0x0001 is a pid.codes test VID/PID for development; replace `USB_PID`
/// with a dedicated registered pid.codes PID for public releases.
pub const USB_VID: u16 = 0x1209;
pub const USB_PID: u16 = 0x0001;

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

/// Composite Aux HID Report Descriptor (Mouse + Consumer Control):
/// - Report ID 1 (6 bytes): Relative Mouse (3 buttons + X/Y/Wheel/AC Pan)
/// - Report ID 2 (3 bytes): Consumer Control (Media & volume keys)
const AUX_HID_MOUSE_AND_MEDIA_DESC: &[u8] = &[
    // Report ID 1: Mouse + Horizontal Pan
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
    // Report ID 2: Consumer Control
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

/// Aux HID Report Descriptor without Mouse (Consumer Control only):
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
];

pub static USB_READY: AtomicBool = AtomicBool::new(false);
pub static USB_MOUSE_ENABLED: AtomicBool = AtomicBool::new(false);
pub static MOUSE_SMOOTHING_ENABLED: AtomicBool = AtomicBool::new(true);
pub static USB_REENUM_SIG: Signal<CriticalSectionRawMutex, ()> = Signal::new();
pub static TYPING_ACTIVE: AtomicBool = AtomicBool::new(false);
pub static ABORT_TYPING: AtomicBool = AtomicBool::new(false);
pub static BLE_CONNECTED: AtomicBool = AtomicBool::new(false);
pub static JIGGLER_ENABLED: AtomicBool = AtomicBool::new(false);
pub static JIGGLER_INTERVAL_SECS: AtomicU8 = AtomicU8::new(30);
pub static JIGGLER_WAKE: Signal<CriticalSectionRawMutex, ()> = Signal::new();

pub fn signal_usb_reenumerate() {
    USB_REENUM_SIG.signal(());
}

pub fn set_usb_mouse_enabled(enabled: bool) {
    if USB_MOUSE_ENABLED.swap(enabled, Ordering::AcqRel) != enabled {
        log::info!("USB Mouse HID -> {} (re-enumerate)", enabled);
        signal_usb_reenumerate();
    }
}

const USB_FS_DCTL: *mut u32 = 0x6008_0804 as *mut u32;
const DCTL_SFTDISCON: u32 = 1 << 1;

#[derive(Debug, Clone, Copy)]
pub enum AuxHidCommand {
    Mouse(MouseReport),
    ConsumerKey(u16),
}

pub static AUX_HID_QUEUE: Channel<CriticalSectionRawMutex, AuxHidCommand, 32> = Channel::new();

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

fn select_profile_identity(mouse_on: bool, msc_on: bool) -> (&'static str, u16) {
    match (mouse_on, msc_on) {
        (false, false) => ("GHOST-v1", 0x0100),
        (true, false) => ("GHOST-v1M", 0x0101),
        (false, true) => ("GHOST-v1S", 0x0102),
        (true, true) => ("GHOST-v1MS", 0x0103),
    }
}

#[embassy_executor::task]
pub async fn usb_supervisor_task(
    mut usb_periph: esp_hal::peripherals::USB_FS<'static>,
    mut dp: esp_hal::peripherals::GPIO20<'static>,
    mut dm: esp_hal::peripherals::GPIO19<'static>,
) -> ! {
    // Allocate reusable USB descriptor/EP buffers once on the heap to keep task stack minimal.
    let mut ep_out_buf = Box::new([0u8; 512]);
    let mut config_desc = Box::new([0u8; 512]);
    let mut bos_desc = Box::new([0u8; 256]);
    let mut msos_desc = Box::new([0u8; 128]);
    let mut control_buf = Box::new([0u8; 64]);

    loop {
        while USB_REENUM_SIG.signaled() {
            let _ = USB_REENUM_SIG.try_take();
        }

        let mouse_on = USB_MOUSE_ENABLED.load(Ordering::Acquire);
        let msc_on = DRIVE_MODE.load(Ordering::Acquire) != DriveMode::Off as u8;
        let (serial_number, device_release) = select_profile_identity(mouse_on, msc_on);

        log::info!(
            "USB profile starting: serial={}, mouse={}, drive={}",
            serial_number,
            mouse_on,
            msc_on
        );

        config_desc.fill(0);
        bos_desc.fill(0);
        msos_desc.fill(0);
        control_buf.fill(0);
        ep_out_buf.fill(0);

        {
            let usb = Usb::new_fs(usb_periph.reborrow(), dp.reborrow(), dm.reborrow());
            let usb_driver = UsbDriver::new(usb, ep_out_buf.as_mut(), Default::default());

            let mut config = UsbConfig::new(USB_VID, USB_PID);
            config.manufacturer = Some("GHOST");
            config.product = Some("GHOST Security Suite");
            config.serial_number = Some(serial_number);
            config.device_release = device_release;
            config.max_power = 250;
            config.max_packet_size_0 = 64;

            let mut status_handler = UsbStatusHandler::new();
            let mut msc_handler: Option<MscControlHandler> = None;
            let mut kbd_state = HidState::new();
            let mut aux_state = HidState::new();
            let mut fido_state = HidState::new();

            let mut builder = Builder::new(
                usb_driver,
                config,
                config_desc.as_mut(),
                bos_desc.as_mut(),
                msos_desc.as_mut(),
                control_buf.as_mut(),
            );

            builder.handler(&mut status_handler);

            // Interface 0: Boot-compatible USB HID Keyboard (8-byte report, no Report ID)
            let kbd_config = HidConfig {
                report_descriptor: KEYBOARD_REPORT_DESC,
                request_handler: None,
                poll_ms: 10,
                max_packet_size: 8,
                hid_subclass: HidSubclass::Boot,
                hid_boot_protocol: HidBootProtocol::Keyboard,
            };
            let kbd_writer = HidWriter::<_, 8>::new(&mut builder, &mut kbd_state, kbd_config);

            // Interface 1: Aux HID (Mouse+Consumer when active, Consumer-only otherwise)
            let aux_config = HidConfig {
                report_descriptor: if mouse_on {
                    AUX_HID_MOUSE_AND_MEDIA_DESC
                } else {
                    AUX_HID_MEDIA_ONLY_DESC
                },
                request_handler: None,
                poll_ms: 2,
                max_packet_size: 8,
                hid_subclass: HidSubclass::No,
                hid_boot_protocol: HidBootProtocol::None,
            };
            let aux_writer = HidWriter::<_, 8>::new(&mut builder, &mut aux_state, aux_config);

            // Interface 2: FIDO2 / U2F Security Key (CTAPHID 64-byte IN + OUT)
            let fido_config = HidConfig {
                report_descriptor: FIDO_REPORT_DESC,
                request_handler: None,
                poll_ms: 5,
                max_packet_size: 64,
                hid_subclass: HidSubclass::No,
                hid_boot_protocol: HidBootProtocol::None,
            };
            let fido_rw =
                HidReaderWriter::<_, 64, 64>::new(&mut builder, &mut fido_state, fido_config);

            // Interface 3: USB Mass Storage BOT (only advertised when DriveMode != Off)
            let msc_eps_opt = if msc_on {
                let (msc_iface, msc_eps) = register_usb_msc(&mut builder);
                let handler_ref = msc_handler.insert(MscControlHandler::new(msc_iface));
                builder.handler(handler_ref);
                Some(msc_eps)
            } else {
                None
            };

            let mut usb_dev = builder.build();
            let (fido_reader, fido_writer) = fido_rw.split();

            let _ = select(
                USB_REENUM_SIG.wait(),
                join5(
                    usb_dev.run(),
                    run_hid_player(kbd_writer),
                    run_aux_hid(aux_writer),
                    run_fido(fido_reader, fido_writer),
                    run_msc_opt(msc_eps_opt),
                ),
            )
            .await;

            USB_READY.store(false, Ordering::Release);
            TYPING_ACTIVE.store(false, Ordering::Release);

            // Assert soft disconnect while the OTG peripheral clock is still ungated.
            unsafe {
                let v = core::ptr::read_volatile(USB_FS_DCTL);
                core::ptr::write_volatile(USB_FS_DCTL, v | DCTL_SFTDISCON);
            }
        }

        // Wait for the host OS to tear down the previous USB instance cleanly.
        Timer::after(Duration::from_millis(400)).await;
    }
}

async fn run_msc_opt<'d>(eps: Option<MscEndpoints<'d>>) -> ! {
    match eps {
        Some(eps) => run_usb_msc(eps).await,
        None => core::future::pending().await,
    }
}

async fn run_hid_player<'d>(mut writer: HidWriter<'d, UsbDriver<'d>, 8>) -> ! {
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
                let _ = with_timeout(Duration::from_millis(500), writer.write(&release)).await;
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
            if !matches!(
                with_timeout(Duration::from_millis(2000), writer.write(&report)).await,
                Ok(Ok(()))
            ) {
                log::warn!("USB HID keyboard write timed out or failed");
                break;
            }
            Timer::after(Duration::from_millis(delay)).await;
            if !matches!(
                with_timeout(Duration::from_millis(2000), writer.write(&release)).await,
                Ok(Ok(()))
            ) {
                log::warn!("USB HID keyboard release timed out or failed");
                break;
            }
            Timer::after(Duration::from_millis(delay)).await;
        }

        // Always send a clean key-release and zeroize the keystroke buffer!
        let _ = with_timeout(Duration::from_millis(500), writer.write(&release)).await;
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

async fn run_aux_hid<'d>(mut writer: HidWriter<'d, UsbDriver<'d>, 8>) -> ! {
    let mut rem_dx: i16 = 0;
    let mut rem_dy: i16 = 0;
    let mut rem_steps: u8 = 0;
    let mut active_buttons: u8 = 0;

    loop {
        let cmd_opt = if rem_steps > 0 {
            match select(
                AUX_HID_QUEUE.receive(),
                Timer::after(Duration::from_millis(2)),
            )
            .await
            {
                embassy_futures::select::Either::First(cmd) => Some(cmd),
                embassy_futures::select::Either::Second(()) => {
                    if !USB_MOUSE_ENABLED.load(Ordering::Acquire)
                        || !USB_READY.load(Ordering::Acquire)
                    {
                        rem_dx = 0;
                        rem_dy = 0;
                        rem_steps = 0;
                    } else {
                        let sdx = (rem_dx / rem_steps as i16).clamp(-127, 127);
                        let sdy = (rem_dy / rem_steps as i16).clamp(-127, 127);
                        rem_dx -= sdx;
                        rem_dy -= sdy;
                        rem_steps -= 1;
                        if sdx != 0 || sdy != 0 {
                            let report = [
                                0x01,
                                active_buttons,
                                (sdx as i8) as u8,
                                (sdy as i8) as u8,
                                0,
                                0,
                            ];
                            let _ = with_timeout(
                                Duration::from_millis(100),
                                writer.write(&report),
                            )
                            .await;
                        }
                    }
                    None
                }
            }
        } else {
            let jiggler_wait = async {
                if JIGGLER_ENABLED.load(Ordering::Acquire) {
                    let secs = (JIGGLER_INTERVAL_SECS.load(Ordering::Acquire) as u64).clamp(5, 255);
                    Timer::after(Duration::from_secs(secs)).await;
                } else {
                    JIGGLER_WAKE.wait().await;
                }
            };

            match select(AUX_HID_QUEUE.receive(), jiggler_wait).await {
                embassy_futures::select::Either::First(cmd) => Some(cmd),
                embassy_futures::select::Either::Second(()) => {
                    if JIGGLER_ENABLED.load(Ordering::Acquire)
                        && USB_MOUSE_ENABLED.load(Ordering::Acquire)
                        && USB_READY.load(Ordering::Acquire)
                    {
                        let right = [0x01, 0x00, 1u8, 0, 0, 0];
                        if matches!(
                            with_timeout(Duration::from_millis(100), writer.write(&right)).await,
                            Ok(Ok(()))
                        ) {
                            Timer::after(Duration::from_millis(40)).await;
                            let left = [0x01, 0x00, (-1i8) as u8, 0, 0, 0];
                            let _ =
                                with_timeout(Duration::from_millis(100), writer.write(&left))
                                    .await;
                        }
                    }
                    None
                }
            }
        };

        if let Some(cmd) = cmd_opt {
            match cmd {
                AuxHidCommand::Mouse(r) => {
                    if !USB_MOUSE_ENABLED.load(Ordering::Acquire)
                        || !USB_READY.load(Ordering::Acquire)
                    {
                        rem_dx = 0;
                        rem_dy = 0;
                        rem_steps = 0;
                    } else {
                        let total_dx = (rem_dx + r.dx as i16).clamp(-254, 254);
                        let total_dy = (rem_dy + r.dy as i16).clamp(-254, 254);
                        active_buttons = r.buttons & 0x07;
                        let wheel = r.wheel.clamp(-127, 127) as u8;
                        let pan = r.pan.clamp(-127, 127) as u8;

                        if !MOUSE_SMOOTHING_ENABLED.load(Ordering::Acquire)
                            || (total_dx == 0 && total_dy == 0)
                        {
                            let sdx = total_dx.clamp(-127, 127);
                            let sdy = total_dy.clamp(-127, 127);
                            let report = [
                                0x01,
                                active_buttons,
                                (sdx as i8) as u8,
                                (sdy as i8) as u8,
                                wheel,
                                pan,
                            ];
                            let _ = with_timeout(
                                Duration::from_millis(100),
                                writer.write(&report),
                            )
                            .await;
                            rem_dx = total_dx - sdx;
                            rem_dy = total_dy - sdy;
                            rem_steps = if rem_dx != 0 || rem_dy != 0 { 1 } else { 0 };
                        } else {
                            let steps = (total_dx.abs().max(total_dy.abs()).min(4) as u8).max(1);
                            let sdx = (total_dx / steps as i16).clamp(-127, 127);
                            let sdy = (total_dy / steps as i16).clamp(-127, 127);
                            let report = [
                                0x01,
                                active_buttons,
                                (sdx as i8) as u8,
                                (sdy as i8) as u8,
                                wheel,
                                pan,
                            ];
                            let _ = with_timeout(
                                Duration::from_millis(100),
                                writer.write(&report),
                            )
                            .await;
                            rem_dx = total_dx - sdx;
                            rem_dy = total_dy - sdy;
                            rem_steps = steps - 1;
                        }
                    }
                }
                AuxHidCommand::ConsumerKey(usage) => {
                    if rem_steps > 0 {
                        if USB_MOUSE_ENABLED.load(Ordering::Acquire)
                            && USB_READY.load(Ordering::Acquire)
                        {
                            let sdx = rem_dx.clamp(-127, 127);
                            let sdy = rem_dy.clamp(-127, 127);
                            if sdx != 0 || sdy != 0 {
                                let report = [
                                    0x01,
                                    active_buttons,
                                    (sdx as i8) as u8,
                                    (sdy as i8) as u8,
                                    0,
                                    0,
                                ];
                                let _ = with_timeout(
                                    Duration::from_millis(100),
                                    writer.write(&report),
                                )
                                .await;
                            }
                        }
                        rem_dx = 0;
                        rem_dy = 0;
                        rem_steps = 0;
                    }
                    if USB_READY.load(Ordering::Acquire) {
                        let le = usage.to_le_bytes();
                        let press = [0x02, le[0], le[1]];
                        if matches!(
                            with_timeout(Duration::from_millis(100), writer.write(&press)).await,
                            Ok(Ok(()))
                        ) {
                            Timer::after(Duration::from_millis(25)).await;
                            let release = [0x02, 0x00, 0x00];
                            let _ =
                                with_timeout(Duration::from_millis(100), writer.write(&release))
                                    .await;
                        }
                    }
                }
            }
        }
    }
}
