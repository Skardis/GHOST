use core::sync::atomic::{AtomicU8, Ordering};
use embassy_time::{Duration, Timer};
use esp_hal::{
    gpio::interconnect::PeripheralOutput,
    rmt::TxChannelCreator,
    time::Rate,
    Blocking,
};
use esp_hal_smartled::{buffer_size, color_order, RmtSmartLeds, WS2812B_TIMING};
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

pub fn set_led_state(state: LedState) {
    LED_STATE.store(state as u8, Ordering::Relaxed);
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

pub async fn run_led_loop<'d, Ch, P>(channel: Ch, pin: P, usb_ready: &'static core::sync::atomic::AtomicBool)
where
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
        let color = match state {
            LedState::Unpaired => {
                // Slow breathing purple
                let phase = (tick % 40) as i32;
                let level = if phase < 20 { phase } else { 40 - phase } as u8;
                RGB8::new(level, 0, level.saturating_mul(2))
            }
            LedState::PairingWaitConfirm => {
                // Fast blinking blue
                if tick % 4 < 2 {
                    RGB8::new(0, 8, 48)
                } else {
                    RGB8::new(0, 0, 0)
                }
            }
            LedState::Idle => {
                // Dim green if USB HID enumerated, dim cyan otherwise
                if usb_ready.load(Ordering::Relaxed) {
                    RGB8::new(0, 8, 0)
                } else {
                    RGB8::new(0, 6, 8)
                }
            }
            LedState::Connected => RGB8::new(0, 28, 4),
            LedState::Typing => {
                if tick % 2 == 0 {
                    RGB8::new(36, 20, 0)
                } else {
                    RGB8::new(16, 8, 0)
                }
            }
            LedState::AuthError => {
                if tick % 4 < 2 {
                    RGB8::new(48, 0, 0)
                } else {
                    RGB8::new(0, 0, 0)
                }
            }
        };

        let _ = led.write([color].into_iter());
        tick = tick.wrapping_add(1);
        Timer::after(Duration::from_millis(80)).await;
    }
}
