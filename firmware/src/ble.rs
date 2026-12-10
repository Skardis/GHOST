use core::sync::atomic::Ordering;
use embassy_futures::select::{select, select3, Either, Either3};
use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, signal::Signal};
use embassy_time::{Duration, Instant, Timer};
use esp_hal::{peripherals::BT, rng::Rng};
use esp_radio::ble::controller::BleConnector;
use ghost_proto::{
    command::{
        decode_command, encode_ack, encode_error, encode_led_config_response, AckResponse,
        AckStatus, Command, LedConfig, CMD_ABORT, CMD_PING, CMD_SET_LED_CONFIG,
        CMD_TYPE_KEYSTROKES, LED_CONFIG_LEN, MAX_KEYSTROKES,
    },
    crypto::{MSG_CLIENT_AUTH, MSG_CLIENT_DATA, MSG_CLIENT_HELLO, MSG_PAIR_HELLO},
    framing::{encode_chunks, ChunkReassembler, MAX_MSG_LEN},
    session::{ServerSession, SessionError, AUTH_STATUS_FAILED, AUTH_STATUS_NOT_PAIRED},
    FW_VERSION_MAJOR, FW_VERSION_MINOR,
};
use heapless::String as HeaplessString;
use trouble_host::prelude::*;
use zeroize::Zeroize;

use crate::{
    led::{get_led_config, set_led_config, set_led_state, LedState},
    storage::KeyStore,
    usb_hid::{
        KeystrokeJob, ABORT_TYPING, BLE_CONNECTED, KEYSTROKE_QUEUE, TYPING_ACTIVE, USB_READY,
    },
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BootEvent {
    ShortPress,
    LongPress3s,
    FactoryReset10s,
}

pub static BOOT_EVENT: Signal<CriticalSectionRawMutex, BootEvent> = Signal::new();

/// GHOST Service UUID in little-endian wire format for BLE advertising AD type 0x07:
/// `67686f73-7401-4000-8000-000000000001`
const GHOST_SVC_UUID128_LE: [u8; 16] = [
    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x40, 0x01, 0x74, 0x73, 0x6f, 0x68, 0x67,
];

const CONNECTIONS_MAX: usize = 1;
const L2CAP_CHANNELS_MAX: usize = 2;

#[gatt_server]
struct GhostGattServer {
    ghost: GhostService,
}

#[gatt_service(uuid = "67686f73-7401-4000-8000-000000000001")]
struct GhostService {
    #[characteristic(
        uuid = "67686f73-7401-4000-8000-000000000002",
        write,
        write_without_response
    )]
    rx: heapless::Vec<u8, 244>,

    #[characteristic(
        uuid = "67686f73-7401-4000-8000-000000000003",
        notify
    )]
    tx: heapless::Vec<u8, 244>,
}

fn format_device_name(mac: [u8; 6]) -> HeaplessString<12> {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut name: HeaplessString<12> = HeaplessString::new();
    let _ = name.push_str("GHOST-");
    for &b in &[mac[4], mac[5]] {
        let _ = name.push(HEX[(b >> 4) as usize] as char);
        let _ = name.push(HEX[(b & 0x0F) as usize] as char);
    }
    name
}

async fn send_chunked<P: PacketPool>(
    tx: &Characteristic<heapless::Vec<u8, 244>>,
    conn: &GattConnection<'_, '_, P>,
    msg: &[u8],
) {
    let att_payload = (conn.raw().att_mtu() as usize)
        .saturating_sub(3)
        .clamp(20, 244);

    let mut chunks: heapless::Vec<heapless::Vec<u8, 244>, 80> = heapless::Vec::new();
    let _ = encode_chunks::<(), _>(msg, att_payload, |chunk| {
        let mut v = heapless::Vec::new();
        let _ = v.extend_from_slice(chunk);
        let _ = chunks.push(v);
        Ok(())
    });

    for mut c in chunks {
        let _ = tx.notify_raw(conn, &c, false).await;
        c.as_mut_slice().zeroize();
    }
}

pub async fn run_ble_loop<'d>(bt: BT<'d>, mut keystore: KeyStore<'d>, mac: [u8; 6]) {
    let connector = BleConnector::new(bt, Default::default()).expect("BLE controller init failed");
    let controller: ExternalController<_, 10> = ExternalController::new(connector);

    // Random static BLE address derived from chip MAC (MSB two bits = 0b11)
    let ble_addr = Address::random([mac[5], mac[4], mac[3], mac[2], mac[1], mac[0] | 0xC0]);
    let dev_name = format_device_name(mac);
    log::info!("GHOST BLE starting as {}", dev_name.as_str());

    let mut resources: HostResources<_, DefaultPacketPool, CONNECTIONS_MAX, L2CAP_CHANNELS_MAX> =
        HostResources::new();
    let stack = trouble_host::new(controller, &mut resources)
        .set_random_address(ble_addr)
        .build();

    let mut runner = stack.runner();
    let mut peripheral = stack.peripheral();

    let server = GhostGattServer::new_with_config(GapConfig::Peripheral(PeripheralConfig {
        name: dev_name.as_str(),
        appearance: &appearance::human_interface_device::KEYBOARD,
    }))
    .expect("GATT server init failed");

    let rng = Rng::new();

    set_led_config(keystore.load_led_config());
    let mut stored_psk: Option<[u8; 32]> = keystore.load_pairing_key();
    let mut pairing_until: Option<Instant> = if stored_psk.is_none() {
        set_led_state(LedState::Unpaired);
        Some(Instant::now() + Duration::from_secs(3600))
    } else {
        set_led_state(LedState::Idle);
        None
    };

    let ble_task = async {
        let mut adv_buf = [0u8; 31];
        let mut scan_buf = [0u8; 31];
        let mfg_payload = [b'G', b'H', mac[4], mac[5]];
        let adv_len = AdStructure::encode_slice(
            &[
                // Omit LE_GENERAL_DISCOVERABLE so standard OS Bluetooth Settings ignores GHOST,
                // while the GHOST app still finds it via its 128-bit Service UUID.
                AdStructure::Flags(BR_EDR_NOT_SUPPORTED),
                AdStructure::CompleteServiceUuids128(&[GHOST_SVC_UUID128_LE]),
            ],
            &mut adv_buf,
        )
        .unwrap_or(0);
        let scan_len = AdStructure::encode_slice(
            &[AdStructure::ManufacturerSpecificData {
                company_identifier: 0xFFFF,
                payload: &mfg_payload,
            }],
            &mut scan_buf,
        )
        .unwrap_or(0);

        loop {
            if let Some(deadline) = pairing_until {
                if Instant::now() >= deadline && stored_psk.is_some() {
                    pairing_until = None;
                    set_led_state(LedState::Idle);
                }
            }

            let adv_data = Advertisement::ConnectableScannableUndirected {
                adv_data: &adv_buf[..adv_len],
                scan_data: &scan_buf[..scan_len],
            };

            let advertiser = match peripheral
                .advertise(&AdvertisementParameters::default(), adv_data)
                .await
            {
                Ok(a) => a,
                Err(e) => {
                    log::warn!("BLE advertise error: {:?}", e);
                    Timer::after(Duration::from_millis(500)).await;
                    continue;
                }
            };

            let raw_conn = match select(advertiser.accept(), BOOT_EVENT.wait()).await {
                Either::First(Ok(c)) => c,
                Either::First(Err(e)) => {
                    log::warn!("BLE accept error: {:?}", e);
                    continue;
                }
                Either::Second(boot_evt) => {
                    handle_idle_boot_event(boot_evt, &mut keystore, &mut stored_psk, &mut pairing_until);
                    continue;
                }
            };

            let conn = match raw_conn.with_attribute_server(&server) {
                Ok(c) => c,
                Err(e) => {
                    log::warn!("GATT attach error: {:?}", e);
                    continue;
                }
            };

            BLE_CONNECTED.store(true, Ordering::Release);
            set_led_state(LedState::Connected);
            log::info!("BLE client connected");

            handle_connection(
                &conn,
                &server,
                &rng,
                &mut keystore,
                &mut stored_psk,
                &mut pairing_until,
            )
            .await;

            BLE_CONNECTED.store(false, Ordering::Release);
            if stored_psk.is_none() {
                pairing_until = Some(Instant::now() + Duration::from_secs(3600));
                set_led_state(LedState::Unpaired);
            } else if pairing_until.is_some() {
                set_led_state(LedState::PairingWaitConfirm);
            } else {
                set_led_state(LedState::Idle);
            }
            log::info!("BLE client disconnected");
        }
    };

    let _ = select(runner.run(), ble_task).await;
}

fn handle_idle_boot_event(
    evt: BootEvent,
    keystore: &mut KeyStore<'_>,
    stored_psk: &mut Option<[u8; 32]>,
    pairing_until: &mut Option<Instant>,
) {
    match evt {
        BootEvent::ShortPress => {}
        BootEvent::LongPress3s => {
            log::info!("Entering Pairing Mode for 60s");
            *pairing_until = Some(Instant::now() + Duration::from_secs(60));
            set_led_state(LedState::PairingWaitConfirm);
        }
        BootEvent::FactoryReset10s => {
            log::warn!("Factory reset: erasing pairing key and LED config");
            let _ = keystore.erase_pairing_key();
            let _ = keystore.erase_led_config();
            set_led_config(LedConfig::default());
            if let Some(ref mut k) = stored_psk {
                k.zeroize();
            }
            *stored_psk = None;
            *pairing_until = Some(Instant::now() + Duration::from_secs(3600));
            set_led_state(LedState::Unpaired);
        }
    }
}

async fn handle_connection<P: PacketPool>(
    conn: &GattConnection<'_, '_, P>,
    server: &GhostGattServer<'_>,
    rng: &Rng,
    keystore: &mut KeyStore<'_>,
    stored_psk: &mut Option<[u8; 32]>,
    pairing_until: &mut Option<Instant>,
) {
    let rx_handle = server.ghost.rx.handle;
    let tx_char = &server.ghost.tx;

    let mut session = ServerSession::new();
    let mut reassembler = ChunkReassembler::new();
    let mut pair_confirm_deadline: Option<Instant> = None;

    loop {
        let ticker = Timer::after(Duration::from_millis(500));
        match select3(conn.next(), BOOT_EVENT.wait(), ticker).await {
            Either3::First(event) => match event {
                GattConnectionEvent::Disconnected { .. } => break,
                GattConnectionEvent::Gatt { event } => match event {
                    GattEvent::Write(write_evt) => {
                        let handle = write_evt.handle();
                        if handle != rx_handle {
                            // Let trouble-host process CCCD writes (notifications) and other descriptors!
                            if let Ok(reply) = write_evt.accept() {
                                let _ = reply.send().await;
                            }
                            continue;
                        }

                        let mut chunk_buf = [0u8; 256];
                        let chunk_len = write_evt.with_data(|_offset, data| {
                            let n = data.len().min(chunk_buf.len());
                            chunk_buf[..n].copy_from_slice(&data[..n]);
                            n
                        });

                        if let Ok(reply) = write_evt.accept_unprocessed() {
                            let _ = reply.send().await;
                        }

                        let msg_len = match reassembler.feed(&chunk_buf[..chunk_len]) {
                            Ok(Some(len)) => len,
                            Ok(None) => {
                                chunk_buf[..chunk_len].zeroize();
                                continue;
                            }
                            Err(_) => {
                                chunk_buf[..chunk_len].zeroize();
                                reassembler.reset();
                                continue;
                            }
                        };
                        chunk_buf[..chunk_len].zeroize();

                        let mut msg_copy = [0u8; MAX_MSG_LEN];
                        msg_copy[..msg_len].copy_from_slice(reassembler.message(msg_len));
                        reassembler.reset();

                        let pairing_active = pairing_until
                            .map(|d| Instant::now() < d)
                            .unwrap_or(false)
                            || stored_psk.is_none();

                        process_protocol_message(
                            &msg_copy[..msg_len],
                            pairing_active,
                            rng,
                            keystore,
                            stored_psk.as_ref(),
                            &mut session,
                            &mut pair_confirm_deadline,
                            tx_char,
                            conn,
                        )
                        .await;
                        msg_copy[..msg_len].zeroize();
                    }
                    other => {
                        if let Ok(reply) = other.accept() {
                            let _ = reply.send().await;
                        }
                    }
                },
                _ => {}
            },
            Either3::Second(boot_evt) => match boot_evt {
                BootEvent::ShortPress => {
                    if let Some((new_psk, complete_msg)) = session.confirm_pairing() {
                        pair_confirm_deadline = None;
                        if keystore.save_pairing_key(&new_psk).is_ok() {
                            *stored_psk = Some(new_psk);
                            *pairing_until = None;
                            set_led_state(LedState::Connected);
                            send_chunked(tx_char, conn, &complete_msg).await;
                            log::info!("Pairing confirmed and saved to flash");
                        } else {
                            let cancel = session.cancel_pairing();
                            send_chunked(tx_char, conn, &cancel).await;
                        }
                    }
                }
                BootEvent::LongPress3s => {
                    *pairing_until = Some(Instant::now() + Duration::from_secs(60));
                    set_led_state(LedState::PairingWaitConfirm);
                }
                BootEvent::FactoryReset10s => {
                    let _ = keystore.erase_pairing_key();
                    let _ = keystore.erase_led_config();
                    set_led_config(LedConfig::default());
                    if let Some(ref mut k) = stored_psk {
                        k.zeroize();
                    }
                    *stored_psk = None;
                    session.reset();
                    *pairing_until = Some(Instant::now() + Duration::from_secs(3600));
                    set_led_state(LedState::Unpaired);
                }
            },
            Either3::Third(_) => {
                if let Some(deadline) = pair_confirm_deadline {
                    if Instant::now() >= deadline {
                        pair_confirm_deadline = None;
                        let cancel = session.cancel_pairing();
                        send_chunked(tx_char, conn, &cancel).await;
                        set_led_state(if stored_psk.is_some() {
                            LedState::Connected
                        } else {
                            LedState::Unpaired
                        });
                    }
                }
            }
        }
    }

    session.reset();
    reassembler.reset();
}

#[allow(clippy::too_many_arguments)]
async fn process_protocol_message<P: PacketPool>(
    msg: &[u8],
    pairing_active: bool,
    rng: &Rng,
    keystore: &mut KeyStore<'_>,
    stored_psk: Option<&[u8; 32]>,
    session: &mut ServerSession,
    pair_confirm_deadline: &mut Option<Instant>,
    tx_char: &Characteristic<heapless::Vec<u8, 244>>,
    conn: &GattConnection<'_, '_, P>,
) {
    if msg.is_empty() {
        return;
    }

    match msg[0] {
        MSG_PAIR_HELLO => {
            let mut ephem_sk = [0u8; 32];
            rng.read(&mut ephem_sk);
            let res = session.on_pair_hello(msg, pairing_active, ephem_sk);
            ephem_sk.zeroize();

            match res {
                Ok((sas, reply)) => {
                    log::info!("Pairing SAS={:06} (press BOOT to confirm)", sas);
                    *pair_confirm_deadline = Some(Instant::now() + Duration::from_secs(60));
                    set_led_state(LedState::PairingWaitConfirm);
                    send_chunked(tx_char, conn, &reply).await;
                }
                Err(_) => {
                    let cancel = [ghost_proto::crypto::MSG_PAIR_COMPLETE, 0x01];
                    send_chunked(tx_char, conn, &cancel).await;
                }
            }
        }
        MSG_CLIENT_HELLO => {
            let mut s_sk = [0u8; 32];
            let mut s_nonce = [0u8; 16];
            rng.read(&mut s_sk);
            rng.read(&mut s_nonce);
            let res = session.on_client_hello(msg, stored_psk, s_sk, s_nonce);
            s_sk.zeroize();

            match res {
                Ok(server_hello) => send_chunked(tx_char, conn, &server_hello).await,
                Err(SessionError::NotPaired) => {
                    send_chunked(
                        tx_char,
                        conn,
                        &[ghost_proto::crypto::MSG_AUTH_RESULT, AUTH_STATUS_NOT_PAIRED],
                    )
                    .await;
                }
                Err(_) => {
                    set_led_state(LedState::AuthError);
                    send_chunked(
                        tx_char,
                        conn,
                        &[ghost_proto::crypto::MSG_AUTH_RESULT, AUTH_STATUS_FAILED],
                    )
                    .await;
                }
            }
        }
        MSG_CLIENT_AUTH => match session.on_client_auth(msg) {
            Ok(auth_ok) => {
                set_led_state(LedState::Connected);
                send_chunked(tx_char, conn, &auth_ok).await;
            }
            Err(_) => {
                set_led_state(LedState::AuthError);
                send_chunked(
                    tx_char,
                    conn,
                    &[ghost_proto::crypto::MSG_AUTH_RESULT, AUTH_STATUS_FAILED],
                )
                .await;
            }
        },
        MSG_CLIENT_DATA => {
            let mut plain = [0u8; MAX_MSG_LEN];
            let plain_len = match session.decrypt_client_data(msg, &mut plain) {
                Ok(n) => n,
                Err(_) => {
                    plain.zeroize();
                    set_led_state(LedState::AuthError);
                    return;
                }
            };

            let usb_ready = USB_READY.load(Ordering::Acquire);
            let ack_buf: [u8; 6];
            let led_rsp_buf: [u8; 1 + LED_CONFIG_LEN];
            let rsp_slice: &[u8] = match decode_command(&plain[..plain_len]) {
                Ok(Command::Ping) => {
                    ack_buf = encode_ack(AckResponse {
                        cmd_type: CMD_PING,
                        status: AckStatus::Ok,
                        usb_ready,
                        fw_major: FW_VERSION_MAJOR,
                        fw_minor: FW_VERSION_MINOR,
                    });
                    &ack_buf
                }
                Ok(Command::Abort) => {
                    ABORT_TYPING.store(true, Ordering::Release);
                    ack_buf = encode_ack(AckResponse {
                        cmd_type: CMD_ABORT,
                        status: AckStatus::Aborted,
                        usb_ready,
                        fw_major: FW_VERSION_MAJOR,
                        fw_minor: FW_VERSION_MINOR,
                    });
                    &ack_buf
                }
                Ok(Command::TypeKeystrokes {
                    delay_ms,
                    raw_pairs,
                    count,
                }) => {
                    let status = if !usb_ready {
                        AckStatus::UsbNotReady
                    } else if TYPING_ACTIVE.load(Ordering::Acquire) {
                        AckStatus::Busy
                    } else {
                        let mut job = KeystrokeJob::new();
                        job.delay_ms = delay_ms;
                        job.count = count;
                        let copy_len = raw_pairs.len().min(MAX_KEYSTROKES * 2);
                        job.pairs[..copy_len].copy_from_slice(&raw_pairs[..copy_len]);
                        if KEYSTROKE_QUEUE.try_send(job).is_ok() {
                            AckStatus::Ok
                        } else {
                            AckStatus::Busy
                        }
                    };
                    ack_buf = encode_ack(AckResponse {
                        cmd_type: CMD_TYPE_KEYSTROKES,
                        status,
                        usb_ready,
                        fw_major: FW_VERSION_MAJOR,
                        fw_minor: FW_VERSION_MINOR,
                    });
                    &ack_buf
                }
                Ok(Command::SetLedConfig(cfg)) => {
                    set_led_config(cfg);
                    let status = if keystore.save_led_config(&cfg).is_ok() {
                        AckStatus::Ok
                    } else {
                        AckStatus::InvalidCommand
                    };
                    ack_buf = encode_ack(AckResponse {
                        cmd_type: CMD_SET_LED_CONFIG,
                        status,
                        usb_ready,
                        fw_major: FW_VERSION_MAJOR,
                        fw_minor: FW_VERSION_MINOR,
                    });
                    &ack_buf
                }
                Ok(Command::GetLedConfig) => {
                    led_rsp_buf = encode_led_config_response(&get_led_config());
                    &led_rsp_buf
                }
                Err(_) => {
                    let err = encode_error(0x01);
                    let mut out = [0u8; 64];
                    if let Ok(len) = session.encrypt_server_data(&err, &mut out) {
                        send_chunked(tx_char, conn, &out[..len]).await;
                    }
                    out.zeroize();
                    plain[..plain_len].zeroize();
                    return;
                }
            };

            plain[..plain_len].zeroize();

            let mut out = [0u8; 64];
            if let Ok(len) = session.encrypt_server_data(rsp_slice, &mut out) {
                send_chunked(tx_char, conn, &out[..len]).await;
            }
            out.zeroize();
        }
        _ => {}
    }
}
