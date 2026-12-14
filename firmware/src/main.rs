#![no_std]
#![no_main]

extern crate alloc;

mod ble;
mod board;
mod fido2;
mod led;
mod storage;
mod usb_hid;
mod usb_msc;
mod wifi_bridge;

use core::sync::atomic::Ordering;
use embassy_executor::Spawner;
use embassy_time::{Duration, Instant, Timer};
use esp_backtrace as _;
use esp_hal::{
    clock::CpuClock,
    efuse,
    gpio::{Input, InputConfig, Pull},
    rmt::Rmt,
    timer::timg::TimerGroup,
    usb::otg::{embassy_usb_device::Driver as UsbDriver, Usb},
};
use static_cell::StaticCell;

use crate::{
    ble::{run_ble_loop, BootEvent, BOOT_EVENT},
    board::BOARD_NAME,
    fido2::{fido_task, FIDO_UP_PENDING, FIDO_UP_RESPONSE},
    led::run_led_loop,
    storage::{KeyStore, STORAGE},
    usb_hid::{aux_hid_task, hid_player_task, init_usb_hid, usb_device_task, USB_READY},
    usb_msc::usb_msc_task,
    wifi_bridge::wifi_bridge_task,
};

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

    // 1. Shared SPI flash storage (pairing key, LED config, FIDO2, 1.5MB vault disk)
    {
        let mut guard = STORAGE.lock().await;
        *guard = Some(KeyStore::new(peripherals.FLASH));
    }

    // 2. Native USB OTG FS Composite (Keyboard + Mouse/Consumer + FIDO2 + USB MSC)
    static EP_OUT_BUF: StaticCell<[u8; 512]> = StaticCell::new();
    let usb = Usb::new_fs(peripherals.USB_FS, peripherals.GPIO20, peripherals.GPIO19);
    let usb_driver = UsbDriver::new(usb, EP_OUT_BUF.init([0; 512]), Default::default());
    let (usb_dev, kbd_writer, aux_writer, fido_rw, msc_eps) = init_usb_hid(usb_driver);
    let (fido_reader, fido_writer) = fido_rw.split();
    spawner.spawn(usb_device_task(usb_dev).unwrap());
    spawner.spawn(hid_player_task(kbd_writer).unwrap());
    spawner.spawn(aux_hid_task(aux_writer).unwrap());
    spawner.spawn(fido_task(fido_reader, fido_writer).unwrap());
    spawner.spawn(usb_msc_task(msc_eps).unwrap());

    // 3. On-demand Wi-Fi SoftAP bridge for unlimited phone USB storage
    spawner.spawn(wifi_bridge_task(peripherals.WIFI).unwrap());

    // 4. BOOT button (GPIO0, active-low) monitor
    let boot_btn = Input::new(peripherals.GPIO0, InputConfig::default().with_pull(Pull::Up));
    spawner.spawn(boot_button_task(boot_btn).unwrap());

    // 5. WS2812B Status LED (board-specific pin)
    let rmt = Rmt::new(peripherals.RMT, esp_hal::time::Rate::from_mhz(80)).unwrap();
    #[cfg(feature = "board-devkit")]
    let led_pin = peripherals.GPIO48;
    #[cfg(feature = "board-s3-zero")]
    let led_pin = peripherals.GPIO21;

    spawner.spawn(led_task(rmt.channel0, led_pin).unwrap());

    // 6. BLE GATT server
    let mac = efuse::base_mac_address();
    let mac_bytes = mac.as_bytes();
    let mut mac_arr = [0u8; 6];
    mac_arr.copy_from_slice(&mac_bytes[..6]);

    run_ble_loop(peripherals.BT, mac_arr).await;
}

#[cfg(feature = "board-devkit")]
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
                FIDO_UP_RESPONSE.signal(true);
            } else {
                BOOT_EVENT.signal(BootEvent::ShortPress);
            }
        }
        Timer::after(Duration::from_millis(100)).await;
    }
}
