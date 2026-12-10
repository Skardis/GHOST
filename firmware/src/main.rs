#![no_std]
#![no_main]

mod ble;
mod board;
mod led;
mod storage;
mod usb_hid;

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
    led::run_led_loop,
    storage::KeyStore,
    usb_hid::{hid_player_task, init_usb_hid, usb_device_task, USB_READY},
};

esp_bootloader_esp_idf::esp_app_desc!();

#[esp_rtos::main]
async fn main(spawner: Spawner) {
    esp_println::logger::init_logger_from_env();
    let peripherals = esp_hal::init(esp_hal::Config::default().with_cpu_clock(CpuClock::max()));

    // 96 KB heap for esp-radio BLE controller + trouble-host
    esp_alloc::heap_allocator!(size: 96 * 1024);

    let timg0 = TimerGroup::new(peripherals.TIMG0);
    esp_rtos::start(timg0.timer0, peripherals.FROM_CPU_INTR0);

    log::info!("GHOST v1 booting on {}", BOARD_NAME);

    // 1. Native USB OTG FS HID Keyboard (GPIO20 = D+, GPIO19 = D-)
    static EP_OUT_BUF: StaticCell<[u8; 256]> = StaticCell::new();
    let usb = Usb::new_fs(peripherals.USB_FS, peripherals.GPIO20, peripherals.GPIO19);
    let usb_driver = UsbDriver::new(usb, EP_OUT_BUF.init([0; 256]), Default::default());
    let (usb_dev, hid_writer) = init_usb_hid(usb_driver);
    spawner.spawn(usb_device_task(usb_dev).unwrap());
    spawner.spawn(hid_player_task(hid_writer).unwrap());

    // 2. BOOT button (GPIO0, active-low) monitor
    let boot_btn = Input::new(peripherals.GPIO0, InputConfig::default().with_pull(Pull::Up));
    spawner.spawn(boot_button_task(boot_btn).unwrap());

    // 3. WS2812B Status LED (board-specific pin)
    let rmt = Rmt::new(peripherals.RMT, esp_hal::time::Rate::from_mhz(80)).unwrap();
    #[cfg(feature = "board-devkit")]
    let led_pin = peripherals.GPIO48;
    #[cfg(feature = "board-s3-zero")]
    let led_pin = peripherals.GPIO21;

    spawner.spawn(led_task(rmt.channel0, led_pin).unwrap());

    // 4. Flash storage + BLE GATT server
    let keystore = KeyStore::new(peripherals.FLASH);
    let mac = efuse::base_mac_address();
    let mac_bytes = mac.as_bytes();
    let mut mac_arr = [0u8; 6];
    mac_arr.copy_from_slice(&mac_bytes[..6]);

    run_ble_loop(peripherals.BT, keystore, mac_arr).await;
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
            BOOT_EVENT.signal(BootEvent::ShortPress);
        }
        Timer::after(Duration::from_millis(100)).await;
    }
}
