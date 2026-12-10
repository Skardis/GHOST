use core::cell::RefCell;
use core::sync::atomic::{AtomicU8, Ordering};
use embassy_sync::blocking_mutex::{raw::CriticalSectionRawMutex, Mutex};
use embassy_time::{Duration, Timer};
use esp_hal::{
    gpio::interconnect::PeripheralOutput,
    rmt::TxChannelCreator,
    time::Rate,
    Blocking,
};
use esp_hal_smartled::{buffer_size, color_order, RmtSmartLeds, WS2812B_TIMING};
use ghost_proto::command::{LedConfig, LedMode};
use smart_leds::{SmartLedsWrite, RGB8};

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
        let state = current_led_state();
        let cfg = get_led_config();
        let b = cfg.brightness;
        let off = RGB8::new(0, 0, 0);

        let color = match (cfg.mode, state) {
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
                if usb_ready.load(Ordering::Relaxed) {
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
        };

        let _ = led.write([color].into_iter());
        tick = tick.wrapping_add(1);
        Timer::after(Duration::from_millis(80)).await;
    }
}
