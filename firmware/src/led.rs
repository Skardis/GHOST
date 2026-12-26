use core::cell::RefCell;
use core::sync::atomic::{AtomicU8, Ordering};
use embassy_sync::blocking_mutex::{raw::CriticalSectionRawMutex, Mutex};
use embassy_time::{Duration, Timer};
#[cfg(not(feature = "board-t-dongle-s3"))]
use esp_hal::{
    gpio::interconnect::PeripheralOutput,
    rmt::TxChannelCreator,
    time::Rate,
    Blocking,
};
#[cfg(not(feature = "board-t-dongle-s3"))]
use esp_hal_smartled::{buffer_size, color_order, RmtSmartLeds, WS2812B_TIMING};
use ghost_proto::command::{LedConfig, LedMode};
#[cfg(not(feature = "board-t-dongle-s3"))]
use smart_leds::SmartLedsWrite;
use smart_leds::RGB8;

#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum LedState {
    Unpaired = 0,
    PairingWaitConfirm = 1,
    Idle = 2,
    Connected = 3,
    Typing = 4,
    AuthError = 5,
}

static LED_STATE: AtomicU8 = AtomicU8::new(LedState::Unpaired as u8);
static LED_CONFIG: Mutex<CriticalSectionRawMutex, RefCell<LedConfig>> =
    Mutex::new(RefCell::new(LedConfig {
        mode: LedMode::Normal,
        brightness: 40,
        colors: [
            [0x00, 0xD2, 0x6A],
            [0x00, 0xB4, 0xD8],
            [0x22, 0xC5, 0x5E],
            [0xF5, 0x9E, 0x0B],
            [0x3B, 0x82, 0xF6],
            [0xEF, 0x44, 0x44],
        ],
    }));

pub fn set_led_state(state: LedState) {
    LED_STATE.store(state as u8, Ordering::Relaxed);
}

pub fn set_led_config(cfg: LedConfig) {
    LED_CONFIG.lock(|cell| {
        *cell.borrow_mut() = cfg;
    });
}

pub fn get_led_config() -> LedConfig {
    LED_CONFIG.lock(|cell| *cell.borrow())
}

fn current_led_state() -> LedState {
    match LED_STATE.load(Ordering::Relaxed) {
        1 => LedState::PairingWaitConfirm,
        2 => LedState::Idle,
        3 => LedState::Connected,
        4 => LedState::Typing,
        5 => LedState::AuthError,
        _ => LedState::Unpaired,
    }
}

/// Scales a `[r, g, b]` color by user `brightness` (5..=100) and a relative `factor` (0..=100).
/// Caps max channel output to 128 so onboard WS2812B isn't blinding at 100%.
fn scale_rgb(rgb: [u8; 3], brightness: u8, factor: u8) -> RGB8 {
    if factor == 0 {
        return RGB8::new(0, 0, 0);
    }
    let scale = (brightness.clamp(5, 100) as u32) * (factor as u32);
    let ch = |v: u8| -> u8 {
        if v == 0 {
            return 0;
        }
        // 255 * 100 * 100 / 20_000 -> ~127 max
        let scaled = ((v as u32) * scale) / 20_000;
        scaled.clamp(1, 128) as u8
    };
    RGB8::new(ch(rgb[0]), ch(rgb[1]), ch(rgb[2]))
}

fn compute_led_color(cfg: LedConfig, state: LedState, usb_ready: bool, tick: u32) -> RGB8 {
    let b = cfg.brightness;
    let off = RGB8::new(0, 0, 0);

    match (cfg.mode, state) {
        // Off / Stealth mode: completely dark except physical BOOT pairing confirmation
        (LedMode::Off, LedState::PairingWaitConfirm) => {
            if tick % 4 < 2 {
                scale_rgb(cfg.colors[4], b, 60)
            } else {
                off
            }
        }
        (LedMode::Off, _) => off,

        // ActivityOnly mode: dark while idle or connected, visible during typing/pairing/errors
        (LedMode::ActivityOnly, LedState::Idle | LedState::Connected) => off,

        // Active states
        (_, LedState::Unpaired) => {
            // Slow breathing pairing color
            let phase = (tick % 40) as i32;
            let tri = if phase < 20 { phase } else { 40 - phase };
            let factor = (10 + tri * 4) as u8;
            scale_rgb(cfg.colors[4], b, factor)
        }
        (_, LedState::PairingWaitConfirm) => {
            if tick % 4 < 2 {
                scale_rgb(cfg.colors[4], b, 100)
            } else {
                off
            }
        }
        (_, LedState::Idle) => {
            if usb_ready {
                scale_rgb(cfg.colors[0], b, 35)
            } else {
                scale_rgb(cfg.colors[1], b, 35)
            }
        }
        (_, LedState::Connected) => scale_rgb(cfg.colors[2], b, 75),
        (_, LedState::Typing) => {
            let factor = if tick % 2 == 0 { 100 } else { 40 };
            scale_rgb(cfg.colors[3], b, factor)
        }
        (_, LedState::AuthError) => {
            if tick % 4 < 2 {
                scale_rgb(cfg.colors[5], b, 100)
            } else {
                off
            }
        }
    }
}

#[cfg(not(feature = "board-t-dongle-s3"))]
pub async fn run_led_loop<'d, Ch, P>(
    channel: Ch,
    pin: P,
    usb_ready: &'static core::sync::atomic::AtomicBool,
) where
    Ch: TxChannelCreator<'d, Blocking>,
    P: PeripheralOutput<'d>,
{
    let mut led = match RmtSmartLeds::<{ buffer_size::<RGB8>(1) }, Blocking, RGB8, color_order::Grb>::new(
        WS2812B_TIMING,
        channel,
        pin,
        Rate::from_mhz(80),
    ) {
        Ok(l) => l,
        Err(e) => {
            log::warn!("LED RMT init failed: {:?}", e);
            loop {
                Timer::after(Duration::from_secs(60)).await;
            }
        }
    };

    let mut tick: u32 = 0;
    loop {
        let color = compute_led_color(
            get_led_config(),
            current_led_state(),
            usb_ready.load(Ordering::Relaxed),
            tick,
        );
        let _ = led.write([color].into_iter());
        tick = tick.wrapping_add(1);
        Timer::after(Duration::from_millis(80)).await;
    }
}

#[cfg(feature = "board-t-dongle-s3")]
pub async fn run_apa102_led_loop<'d>(
    mut data: esp_hal::gpio::Output<'d>,
    mut clk: esp_hal::gpio::Output<'d>,
    usb_ready: &'static core::sync::atomic::AtomicBool,
) {
    let mut write_byte = |b: u8| {
        for bit in (0..8).rev() {
            if (b >> bit) & 1 != 0 {
                data.set_high();
            } else {
                data.set_low();
            }
            clk.set_high();
            clk.set_low();
        }
    };

    let mut tick: u32 = 0;
    loop {
        let color = compute_led_color(
            get_led_config(),
            current_led_state(),
            usb_ready.load(Ordering::Relaxed),
            tick,
        );
        // APA102 1-LED frame: start (4x 0x00), brightness+BGR (global max 0xFF), end (4x 0xFF)
        let frame = [0x00, 0x00, 0x00, 0x00, 0xFF, color.b, color.g, color.r, 0xFF, 0xFF, 0xFF, 0xFF];
        for byte in frame {
            write_byte(byte);
        }
        tick = tick.wrapping_add(1);
        Timer::after(Duration::from_millis(80)).await;
    }
}
