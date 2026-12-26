#![no_std]
#![no_main]

extern crate alloc;

mod ble;
mod board;
mod diag;
mod fido2;
mod led;
mod ota;
mod storage;
mod usb_hid;
mod usb_msc;
mod wifi_bridge;

use core::sync::atomic::Ordering;
use embassy_executor::Spawner;
use embassy_time::{Duration, Instant, Timer};
use esp_hal::{
    clock::CpuClock,
    efuse,
    gpio::{Input, InputConfig, Pull},
    peripherals::TIMG1,
    timer::timg::{MwdtStage, TimerGroup, Wdt},
};
#[cfg(not(feature = "board-t-dongle-s3"))]
use esp_hal::rmt::Rmt;
#[cfg(feature = "board-t-dongle-s3")]
use esp_hal::gpio::{Level, Output, OutputConfig};

use ghost_proto::command::FidoDecision;
use crate::{
    ble::{run_ble_loop, BootEvent, BOOT_EVENT},
    board::BOARD_NAME,
    fido2::{sync_fido_runtime_flags, FIDO_UP_PENDING, FIDO_UP_RESPONSE},
    storage::{KeyStore, STORAGE},
    usb_hid::{usb_supervisor_task, BLE_CONNECTED, USB_READY},
    wifi_bridge::wifi_bridge_task,
};
#[cfg(not(feature = "board-t-dongle-s3"))]
use crate::led::run_led_loop;
#[cfg(feature = "board-t-dongle-s3")]
use crate::led::run_apa102_led_loop;

esp_bootloader_esp_idf::esp_app_desc!();

#[esp_rtos::main]
async fn main(spawner: Spawner) {
    esp_println::logger::init_logger_from_env();
    let peripherals = esp_hal::init(esp_hal::Config::default().with_cpu_clock(CpuClock::max()));

    // 160 KB heap for esp-radio BLE + on-demand Wi-Fi SoftAP + FIDO2 ECDSA
    esp_alloc::heap_allocator!(size: 160 * 1024);

    let timg0 = TimerGroup::new(peripherals.TIMG0);
    esp_rtos::start(timg0.timer0, peripherals.FROM_CPU_INTR0);

    log::info!("GHOST v1 booting on {}", BOARD_NAME);

    // 1. Shared SPI flash storage (pairing key, LED config, FIDO2, 1.25MB vault disk) + OTA confirm + crash check
    {
        let mut ks = KeyStore::new(peripherals.FLASH);
        ota::mark_boot_valid(&mut ks);
        diag::init_and_check_crash(&mut ks, BOARD_NAME);
        if let Some(mut st) = ks.load_fido_state() {
            sync_fido_runtime_flags(st.pin_set, st.biometric_uv_enabled);
            zeroize::Zeroize::zeroize(&mut st);
        }
        let usb_id = ks.load_usb_identity();
        usb_hid::set_usb_identity_runtime(usb_id, false);
        let mut guard = STORAGE.lock().await;
        *guard = Some(ks);
    }

    // 1b. Hardware watchdog (12s) + BLE loop stall detector
    let timg1 = TimerGroup::new(peripherals.TIMG1);
    let mut wdt1 = timg1.wdt;
    wdt1.set_timeout(MwdtStage::Stage0, esp_hal::time::Duration::from_secs(12));
    wdt1.enable();
    spawner.spawn(watchdog_task(wdt1).unwrap());

    // 2. Native USB OTG FS Dynamic Supervisor (Stealth HID / +Mouse / +Storage profiles)
    spawner
        .spawn(usb_supervisor_task(peripherals.USB_FS, peripherals.GPIO20, peripherals.GPIO19).unwrap());

    // 3. On-demand Wi-Fi SoftAP bridge for unlimited phone USB storage
    spawner.spawn(wifi_bridge_task(peripherals.WIFI).unwrap());

    // 4. BOOT button (GPIO0, active-low) monitor
    let boot_btn = Input::new(peripherals.GPIO0, InputConfig::default().with_pull(Pull::Up));
    spawner.spawn(boot_button_task(boot_btn).unwrap());

    // 5. Status RGB LED (board-specific pin / driver)
    #[cfg(not(feature = "board-t-dongle-s3"))]
    {
        let rmt = Rmt::new(peripherals.RMT, esp_hal::time::Rate::from_mhz(80)).unwrap();
        #[cfg(any(feature = "board-devkit", feature = "board-supermini"))]
        let led_pin = peripherals.GPIO48;
        #[cfg(feature = "board-s3-zero")]
        let led_pin = peripherals.GPIO21;
        #[cfg(feature = "board-pendrive-s3")]
        let led_pin = peripherals.GPIO5;

        spawner.spawn(led_task(rmt.channel0, led_pin).unwrap());
    }
    #[cfg(feature = "board-t-dongle-s3")]
    {
        let data = Output::new(peripherals.GPIO40, Level::Low, OutputConfig::default());
        let clk = Output::new(peripherals.GPIO39, Level::Low, OutputConfig::default());
        spawner.spawn(led_task(data, clk).unwrap());
    }

    // 6. BLE GATT server
    let mac = efuse::base_mac_address();
    let mac_bytes = mac.as_bytes();
    let mut mac_arr = [0u8; 6];
    mac_arr.copy_from_slice(&mac_bytes[..6]);

    run_ble_loop(peripherals.BT, mac_arr).await;
}

#[cfg(any(feature = "board-devkit", feature = "board-supermini"))]
#[embassy_executor::task]
async fn led_task(
    channel: esp_hal::rmt::ChannelCreator<'static, esp_hal::Blocking, 0>,
    pin: esp_hal::peripherals::GPIO48<'static>,
) {
    run_led_loop(channel, pin, &USB_READY).await;
}

#[cfg(feature = "board-s3-zero")]
#[embassy_executor::task]
async fn led_task(
    channel: esp_hal::rmt::ChannelCreator<'static, esp_hal::Blocking, 0>,
    pin: esp_hal::peripherals::GPIO21<'static>,
) {
    run_led_loop(channel, pin, &USB_READY).await;
}

#[cfg(feature = "board-pendrive-s3")]
#[embassy_executor::task]
async fn led_task(
    channel: esp_hal::rmt::ChannelCreator<'static, esp_hal::Blocking, 0>,
    pin: esp_hal::peripherals::GPIO5<'static>,
) {
    run_led_loop(channel, pin, &USB_READY).await;
}

#[cfg(feature = "board-t-dongle-s3")]
#[embassy_executor::task]
async fn led_task(
    data: Output<'static>,
    clk: Output<'static>,
) {
    run_apa102_led_loop(data, clk, &USB_READY).await;
}

#[embassy_executor::task]
async fn watchdog_task(mut wdt: Wdt<TIMG1<'static>>) -> ! {
    let mut last_hb = diag::BLE_HEARTBEAT.load(Ordering::Acquire);
    let mut stalled_ticks: u8 = 0;

    loop {
        Timer::after(Duration::from_secs(2)).await;
        wdt.feed();

        if BLE_CONNECTED.load(Ordering::Acquire) && !diag::OTA_ACTIVE.load(Ordering::Acquire) {
            let hb = diag::BLE_HEARTBEAT.load(Ordering::Acquire);
            if hb == last_hb {
                stalled_ticks = stalled_ticks.saturating_add(1);
                if stalled_ticks >= 6 {
                    diag::mark_stall("ble_loop_stalled");
                    esp_hal::system::software_reset();
                }
            } else {
                last_hb = hb;
                stalled_ticks = 0;
            }
        } else {
            last_hb = diag::BLE_HEARTBEAT.load(Ordering::Acquire);
            stalled_ticks = 0;
        }
    }
}

#[embassy_executor::task]
async fn boot_button_task(btn: Input<'static>) -> ! {
    loop {
        while btn.is_high() {
            Timer::after(Duration::from_millis(25)).await;
        }
        let pressed_at = Instant::now();
        let mut emitted_3s = false;
        let mut emitted_10s = false;

        while btn.is_low() {
            let elapsed = Instant::now() - pressed_at;
            if !emitted_10s && elapsed >= Duration::from_secs(10) {
                BOOT_EVENT.signal(BootEvent::FactoryReset10s);
                emitted_10s = true;
                emitted_3s = true;
            } else if !emitted_3s && elapsed >= Duration::from_secs(3) {
                BOOT_EVENT.signal(BootEvent::LongPress3s);
                emitted_3s = true;
            }
            Timer::after(Duration::from_millis(30)).await;
        }

        let held = Instant::now() - pressed_at;
        if held >= Duration::from_millis(40) && !emitted_3s {
            if FIDO_UP_PENDING.load(Ordering::Acquire) {
                FIDO_UP_RESPONSE.signal(FidoDecision::ApprovedUp);
            } else {
                BOOT_EVENT.signal(BootEvent::ShortPress);
            }
        }
        Timer::after(Duration::from_millis(100)).await;
    }
}
