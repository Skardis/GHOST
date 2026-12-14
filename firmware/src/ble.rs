use core::sync::atomic::Ordering;
use embassy_futures::select::{select, select4, Either, Either4};
use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, signal::Signal};
use embassy_time::{Duration, Instant, Timer};
use esp_hal::{peripherals::BT, rng::Rng};
use esp_radio::ble::controller::BleConnector;
use ghost_proto::{
    command::{
        decode_command, encode_ack, encode_drive_state, encode_error, encode_fido_cred_empty,
        encode_fido_cred_response, encode_fido_info_response, encode_fido_prompt,
        encode_fido_slots_response, encode_fido_state_response, encode_jiggler_state_response,
        encode_led_config_response, AckResponse, AckStatus, Command, DriveMode, DriveState,
        FidoInfo, JigglerConfig, LedConfig, CMD_ABORT, CMD_CONSUMER_KEY, CMD_FIDO_DELETE_CRED,
        CMD_FIDO_RESPONSE, CMD_PING, CMD_RESET_DONGLE, CMD_SET_JIGGLER, CMD_SET_LED_CONFIG,
        CMD_SET_MOUSE_ENABLED, CMD_STORAGE_FORMAT, CMD_STORAGE_WRITE_SECTOR, CMD_TYPE_KEYSTROKES,
        MAX_KEYSTROKES, RESET_FLAG_FIDO, RESET_FLAG_LED, RESET_FLAG_PAIRING, RESET_FLAG_STORAGE,
        SECTOR_SIZE,
    },
    crypto::{MSG_CLIENT_AUTH, MSG_CLIENT_DATA, MSG_CLIENT_HELLO, MSG_PAIR_HELLO},
    framing::{ChunkReassembler, FLAG_END, FLAG_START, MAX_MSG_LEN},
    session::{ServerSession, SessionError, AUTH_STATUS_FAILED, AUTH_STATUS_NOT_PAIRED},
    FW_VERSION_MAJOR, FW_VERSION_MINOR,
};
use heapless::{String as HeaplessString, Vec};
use trouble_host::prelude::*;
use zeroize::Zeroize;

use crate::{
    fido2::{FIDO_PROMPT_SIGNAL, FIDO_UP_RESPONSE},
    led::{get_led_config, set_led_config, set_led_state, LedState},
    storage::{FidoState, ResidentCred, INTERNAL_DISK_SECTORS, MAX_RESIDENT_CREDS, STORAGE},
    usb_hid::{
        set_usb_mouse_enabled, AuxHidCommand, KeystrokeJob, ABORT_TYPING, AUX_HID_QUEUE,
        BLE_CONNECTED, JIGGLER_ENABLED, JIGGLER_INTERVAL_SECS, JIGGLER_WAKE, KEYSTROKE_QUEUE,
        TYPING_ACTIVE, USB_READY,
    },
    wifi_bridge::{
        set_drive_mode_runtime, DIRECT_DISK_SECTORS, DRIVE_CREDS, DRIVE_MEDIA_CHANGED, DRIVE_MODE,
        WIFI_BRIDGE_READY, WIFI_CLIENT_CONNECTED,
    },
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BootEvent {
    ShortPress,
    LongPress3s,
    FactoryReset10s,
}

pub static BOOT_EVENT: Signal<CriticalSectionRawMutex, BootEvent> = Signal::new();

/// GHOST Service UUID in little-endian wire format: `67686f73-7401-4000-8000-000000000001`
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
    rx: Vec<u8, 244>,

    #[characteristic(
        uuid = "67686f73-7401-4000-8000-000000000003",
        notify
    )]
    tx: Vec<u8, 244>,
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
    tx: &Characteristic<Vec<u8, 244>>,
    conn: &GattConnection<'_, '_, P>,
    msg: &[u8],
) {
    if msg.is_empty() || msg.len() > MAX_MSG_LEN {
        return;
    }

    let att_payload = (conn.raw().att_mtu() as usize)
        .saturating_sub(3)
        .clamp(20, 244);
    let total_len = msg.len() as u16;
    let first_cap = att_payload - 4;
    let cont_cap = att_payload - 2;
    let mut scratch = [0u8; 244];

    let first_take = msg.len().min(first_cap);
    let is_last = first_take == msg.len();
    let total_bytes = total_len.to_le_bytes();
    scratch[0] = FLAG_START | if is_last { FLAG_END } else { 0 };
    scratch[1] = 0;
    scratch[2] = total_bytes[0];
    scratch[3] = total_bytes[1];
    scratch[4..4 + first_take].copy_from_slice(&msg[..first_take]);

    let _ = tx.notify_raw(conn, &scratch[..4 + first_take], false).await;
    scratch[..4 + first_take].zeroize();

    let mut offset = first_take;
    let mut seq = 1u8;
    while offset < msg.len() {
        let take = (msg.len() - offset).min(cont_cap);
        let end = offset + take == msg.len();
        scratch[0] = if end { FLAG_END } else { 0 };
        scratch[1] = seq;
        scratch[2..2 + take].copy_from_slice(&msg[offset..offset + take]);

        let _ = tx.notify_raw(conn, &scratch[..2 + take], false).await;
        scratch[..2 + take].zeroize();

        offset += take;
        seq = seq.wrapping_add(1);
    }
}

pub async fn run_ble_loop<'d>(bt: BT<'d>, mac: [u8; 6]) {
    let connector = BleConnector::new(bt, Default::default()).expect("BLE controller init failed");
    let controller: ExternalController<_, 10> = ExternalController::new(connector);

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

    let (led_cfg, initial_psk) = {
        let mut guard = STORAGE.lock().await;
        let ks = guard.as_mut().expect("storage initialized");
        (ks.load_led_config(), ks.load_pairing_key())
    };
    set_led_config(led_cfg);
    let mut stored_psk: Option<[u8; 32]> = initial_psk;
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
                    handle_idle_boot_event(boot_evt, &mut stored_psk, &mut pairing_until).await;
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

            handle_connection(&conn, &server, &rng, &mut stored_psk, &mut pairing_until).await;

            BLE_CONNECTED.store(false, Ordering::Release);
            if !JIGGLER_ENABLED.load(Ordering::Acquire) {
                set_usb_mouse_enabled(false);
            }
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

async fn handle_idle_boot_event(
    evt: BootEvent,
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
            log::warn!("Factory reset: erasing keys, LED config, and FIDO2 credentials");
            {
                let mut guard = STORAGE.lock().await;
                if let Some(ref mut ks) = *guard {
                    let _ = ks.erase_pairing_key();
                    let _ = ks.erase_led_config();
                    ks.erase_fido_all();
                }
            }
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
    stored_psk: &mut Option<[u8; 32]>,
    pairing_until: &mut Option<Instant>,
) {
    let rx_handle = server.ghost.rx.handle;
    let tx_char = &server.ghost.tx;

    let mut session = ServerSession::new();
    let mut reassembler = alloc::boxed::Box::new(ChunkReassembler::new());
    let mut pair_confirm_deadline: Option<Instant> = None;

    loop {
        let ticker = Timer::after(Duration::from_millis(500));
        match select4(
            conn.next(),
            BOOT_EVENT.wait(),
            FIDO_PROMPT_SIGNAL.wait(),
            ticker,
        )
        .await
        {
            Either4::First(event) => match event {
                GattConnectionEvent::Disconnected { .. } => break,
                GattConnectionEvent::Gatt { event } => match event {
                    GattEvent::Write(write_evt) => {
                        let handle = write_evt.handle();
                        if handle != rx_handle {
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

                        let mut msg_copy = alloc::vec![0u8; msg_len];
                        msg_copy.copy_from_slice(reassembler.message(msg_len));
                        reassembler.reset();

                        let pairing_active = pairing_until
                            .map(|d| Instant::now() < d)
                            .unwrap_or(false)
                            || stored_psk.is_none();

                        process_protocol_message(
                            &msg_copy,
                            pairing_active,
                            rng,
                            stored_psk,
                            pairing_until,
                            &mut session,
                            &mut pair_confirm_deadline,
                            tx_char,
                            conn,
                        )
                        .await;
                        msg_copy.zeroize();
                    }
                    other => {
                        if let Ok(reply) = other.accept() {
                            let _ = reply.send().await;
                        }
                    }
                },
                _ => {}
            },
            Either4::Second(boot_evt) => match boot_evt {
                BootEvent::ShortPress => {
                    if let Some((new_psk, complete_msg)) = session.confirm_pairing() {
                        pair_confirm_deadline = None;
                        let saved = {
                            let mut guard = STORAGE.lock().await;
                            guard
                                .as_mut()
                                .map(|ks| ks.save_pairing_key(&new_psk).is_ok())
                                .unwrap_or(false)
                        };
                        if saved {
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
                    {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            let _ = ks.erase_pairing_key();
                            let _ = ks.erase_led_config();
                            ks.erase_fido_all();
                        }
                    }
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
            Either4::Third(prompt) => {
                if session.is_authenticated() {
                    let pbuf_bytes = {
                        let mut pbuf: Vec<u8, 160> = Vec::new();
                        if encode_fido_prompt(&prompt, &mut pbuf).is_ok() {
                            Some(pbuf)
                        } else {
                            None
                        }
                    };
                    if let Some(pbuf) = pbuf_bytes {
                        let mut out = alloc::vec![0u8; 220];
                        let len_opt = session.encrypt_server_data(&pbuf, &mut out).ok();
                        if let Some(len) = len_opt {
                            send_chunked(tx_char, conn, &out[..len]).await;
                        }
                        out.zeroize();
                    }
                }
            }
            Either4::Fourth(_) => {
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

#[inline(never)]
fn enqueue_keystrokes(delay_ms: u8, count: u16, raw_pairs: &[u8]) -> AckStatus {
    if TYPING_ACTIVE.load(Ordering::Acquire) {
        return AckStatus::Busy;
    }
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
}

#[allow(clippy::too_many_arguments)]
async fn process_protocol_message<P: PacketPool>(
    msg: &[u8],
    pairing_active: bool,
    rng: &Rng,
    stored_psk: &mut Option<[u8; 32]>,
    pairing_until: &mut Option<Instant>,
    session: &mut ServerSession,
    pair_confirm_deadline: &mut Option<Instant>,
    tx_char: &Characteristic<Vec<u8, 244>>,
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
            let res = session.on_client_hello(msg, stored_psk.as_ref(), s_sk, s_nonce);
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
            let mut plain = alloc::vec![0u8; MAX_MSG_LEN];
            let plain_len = match session.decrypt_client_data(msg, &mut plain) {
                Ok(n) => n,
                Err(_) => {
                    plain.zeroize();
                    set_led_state(LedState::AuthError);
                    return;
                }
            };

            let usb_ready = USB_READY.load(Ordering::Acquire);
            let mut reset_pairing_after_ack = false;
            let mut rsp_bytes: alloc::vec::Vec<u8> = alloc::vec::Vec::new();
            let push_ack = |dst: &mut alloc::vec::Vec<u8>, cmd_type: u8, status: AckStatus| {
                dst.extend_from_slice(&encode_ack(AckResponse {
                    cmd_type,
                    status,
                    usb_ready,
                    fw_major: FW_VERSION_MAJOR,
                    fw_minor: FW_VERSION_MINOR,
                }));
            };

            match decode_command(&plain[..plain_len]) {
                Ok(Command::Ping) => {
                    push_ack(&mut rsp_bytes, CMD_PING, AckStatus::Ok);
                }
                Ok(Command::Abort) => {
                    ABORT_TYPING.store(true, Ordering::Release);
                    push_ack(&mut rsp_bytes, CMD_ABORT, AckStatus::Aborted);
                }
                Ok(Command::TypeKeystrokes {
                    delay_ms,
                    raw_pairs,
                    count,
                }) => {
                    let status = if !usb_ready {
                        AckStatus::UsbNotReady
                    } else {
                        enqueue_keystrokes(delay_ms, count, raw_pairs)
                    };
                    push_ack(&mut rsp_bytes, CMD_TYPE_KEYSTROKES, status);
                }
                Ok(Command::SetLedConfig(cfg)) => {
                    set_led_config(cfg);
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| ks.save_led_config(&cfg).is_ok())
                            .unwrap_or(false)
                    };
                    push_ack(
                        &mut rsp_bytes,
                        CMD_SET_LED_CONFIG,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::GetLedConfig) => {
                    rsp_bytes.extend_from_slice(&encode_led_config_response(&get_led_config()));
                }
                Ok(Command::MouseReport(report)) => {
                    if usb_ready {
                        let _ = AUX_HID_QUEUE.try_send(AuxHidCommand::Mouse(report));
                    }
                    plain[..plain_len].zeroize();
                    return;
                }
                Ok(Command::ConsumerKey(usage)) => {
                    let status = if !usb_ready {
                        AckStatus::UsbNotReady
                    } else if AUX_HID_QUEUE
                        .try_send(AuxHidCommand::ConsumerKey(usage))
                        .is_ok()
                    {
                        AckStatus::Ok
                    } else {
                        AckStatus::Busy
                    };
                    push_ack(&mut rsp_bytes, CMD_CONSUMER_KEY, status);
                }
                Ok(Command::SetJiggler(cfg)) => {
                    if cfg.enabled {
                        set_usb_mouse_enabled(true);
                    }
                    JIGGLER_INTERVAL_SECS
                        .store(cfg.interval_secs.clamp(5, 255), Ordering::Release);
                    JIGGLER_ENABLED.store(cfg.enabled, Ordering::Release);
                    JIGGLER_WAKE.signal(());
                    push_ack(&mut rsp_bytes, CMD_SET_JIGGLER, AckStatus::Ok);
                }
                Ok(Command::SetMouseEnabled(enabled)) => {
                    set_usb_mouse_enabled(enabled);
                    push_ack(&mut rsp_bytes, CMD_SET_MOUSE_ENABLED, AckStatus::Ok);
                }
                Ok(Command::GetJiggler) => {
                    let cfg = JigglerConfig {
                        enabled: JIGGLER_ENABLED.load(Ordering::Acquire),
                        interval_secs: JIGGLER_INTERVAL_SECS.load(Ordering::Acquire),
                    };
                    rsp_bytes.extend_from_slice(&encode_jiggler_state_response(&cfg));
                }
                Ok(Command::FidoResponse(approved)) => {
                    FIDO_UP_RESPONSE.signal(approved);
                    push_ack(&mut rsp_bytes, CMD_FIDO_RESPONSE, AckStatus::Ok);
                }
                Ok(Command::FidoListInfo) => {
                    let (resident_count, sign_counter) = {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            let st = ks.load_or_init_fido_state(rng);
                            (ks.count_resident_creds(), st.sign_counter)
                        } else {
                            (0, 0)
                        }
                    };
                    rsp_bytes.extend_from_slice(&encode_fido_info_response(&FidoInfo {
                        resident_count,
                        max_resident: MAX_RESIDENT_CREDS as u8,
                        sign_counter,
                    }));
                }
                Ok(Command::FidoListSlots) => {
                    let occupied = {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            ks.list_occupied_resident_slots()
                        } else {
                            alloc::vec::Vec::new()
                        }
                    };
                    let mut tmp: Vec<u8, 64> = Vec::new();
                    let _ = encode_fido_slots_response(
                        MAX_RESIDENT_CREDS as u8,
                        &occupied,
                        &mut tmp,
                    );
                    rsp_bytes.extend_from_slice(&tmp);
                }
                Ok(Command::FidoReadCred(slot)) => {
                    let cred_opt = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .and_then(|ks| ks.read_resident_cred(slot as usize))
                    };
                    if let Some(c) = cred_opt {
                        let mut tmp: Vec<u8, 220> = Vec::new();
                        let _ = encode_fido_cred_response(
                            slot,
                            &c.rp_id_hash,
                            &c.cred_nonce,
                            &c.user_id[..c.user_id_len as usize],
                            &c.rp_id[..c.rp_id_len as usize],
                            &c.user_name[..c.user_name_len as usize],
                            &mut tmp,
                        );
                        rsp_bytes.extend_from_slice(&tmp);
                    } else {
                        rsp_bytes.extend_from_slice(&encode_fido_cred_empty(slot));
                    }
                }
                Ok(Command::FidoDeleteCred(slot)) => {
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| ks.delete_resident_cred(slot as usize))
                            .unwrap_or(false)
                    };
                    push_ack(
                        &mut rsp_bytes,
                        CMD_FIDO_DELETE_CRED,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::FidoExportState) => {
                    let mut st = {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            ks.load_or_init_fido_state(rng)
                        } else {
                            FidoState {
                                master_secret: [0u8; 32],
                                sign_counter: 1,
                            }
                        }
                    };
                    rsp_bytes.extend_from_slice(&encode_fido_state_response(
                        &st.master_secret,
                        st.sign_counter,
                    ));
                    st.zeroize();
                }
                Ok(Command::FidoImportState {
                    mut master_secret,
                    sign_counter,
                    clear_creds,
                }) => {
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            if clear_creds {
                                ks.erase_fido_resident_creds();
                            }
                            let mut st = FidoState {
                                master_secret,
                                sign_counter,
                            };
                            let res = ks.save_fido_state(&st).is_ok();
                            st.zeroize();
                            res
                        } else {
                            false
                        }
                    };
                    master_secret.zeroize();
                    push_ack(
                        &mut rsp_bytes,
                        ghost_proto::command::CMD_FIDO_IMPORT_STATE,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::FidoImportCred {
                    rp_id_hash,
                    cred_nonce,
                    user_id,
                    rp_id,
                    user_name,
                }) => {
                    let mut cred = ResidentCred::default();
                    cred.valid = true;
                    cred.rp_id_hash = rp_id_hash;
                    cred.cred_nonce = cred_nonce;
                    cred.user_id_len = user_id.len().min(32) as u8;
                    cred.user_id[..cred.user_id_len as usize]
                        .copy_from_slice(&user_id[..cred.user_id_len as usize]);
                    cred.rp_id_len = rp_id.len().min(48) as u8;
                    cred.rp_id[..cred.rp_id_len as usize]
                        .copy_from_slice(&rp_id[..cred.rp_id_len as usize]);
                    cred.user_name_len = user_name.len().min(48) as u8;
                    cred.user_name[..cred.user_name_len as usize]
                        .copy_from_slice(&user_name[..cred.user_name_len as usize]);
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| ks.upsert_resident_cred(&cred))
                            .unwrap_or(false)
                    };
                    push_ack(
                        &mut rsp_bytes,
                        ghost_proto::command::CMD_FIDO_IMPORT_CRED,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::Busy
                        },
                    );
                }
                Ok(Command::ResetDongle(flags)) => {
                    let clean_flags = flags
                        & (RESET_FLAG_PAIRING
                            | RESET_FLAG_LED
                            | RESET_FLAG_FIDO
                            | RESET_FLAG_STORAGE);
                    if clean_flags == 0 {
                        push_ack(&mut rsp_bytes, CMD_RESET_DONGLE, AckStatus::InvalidCommand);
                    } else {
                        let ok = {
                            let mut guard = STORAGE.lock().await;
                            if let Some(ref mut ks) = *guard {
                                if (clean_flags & RESET_FLAG_LED) != 0 {
                                    let _ = ks.erase_led_config();
                                    set_led_config(LedConfig::default());
                                }
                                if (clean_flags & RESET_FLAG_FIDO) != 0 {
                                    ks.erase_fido_all();
                                }
                                if (clean_flags & RESET_FLAG_STORAGE) != 0 {
                                    let _ = ks.ensure_fat12_formatted(true);
                                    DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
                                }
                                if (clean_flags & RESET_FLAG_PAIRING) != 0 {
                                    let _ = ks.erase_pairing_key();
                                    reset_pairing_after_ack = true;
                                }
                                true
                            } else {
                                false
                            }
                        };
                        push_ack(
                            &mut rsp_bytes,
                            CMD_RESET_DONGLE,
                            if ok {
                                AckStatus::Ok
                            } else {
                                AckStatus::InvalidCommand
                            },
                        );
                    }
                }
                Ok(Command::SetDriveMode { mode, disk_size_mb }) => {
                    set_drive_mode_runtime(mode, disk_size_mb);
                    if mode == DriveMode::DirectWifi {
                        // Brief settle so SoftAP generates fresh credentials
                        for _ in 0..10 {
                            if WIFI_BRIDGE_READY.load(Ordering::Acquire) {
                                break;
                            }
                            Timer::after(Duration::from_millis(50)).await;
                        }
                    }
                    let dstate = current_drive_state().await;
                    let mut tmp: Vec<u8, 128> = Vec::new();
                    let _ = encode_drive_state(&dstate, &mut tmp);
                    rsp_bytes.extend_from_slice(&tmp);
                }
                Ok(Command::GetDriveState) => {
                    let dstate = current_drive_state().await;
                    let mut tmp: Vec<u8, 128> = Vec::new();
                    let _ = encode_drive_state(&dstate, &mut tmp);
                    rsp_bytes.extend_from_slice(&tmp);
                }
                Ok(Command::StorageReadSector(lba)) => {
                    let mut sec = alloc::vec![0u8; SECTOR_SIZE];
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| {
                                let buf: &mut [u8; SECTOR_SIZE] =
                                    (&mut sec[..SECTOR_SIZE]).try_into().unwrap();
                                ks.read_disk_sector(lba, buf).is_ok()
                            })
                            .unwrap_or(false)
                    };
                    if ok {
                        let mut tmp: Vec<u8, 540> = Vec::new();
                        let sec_arr: &[u8; SECTOR_SIZE] =
                            (&sec[..SECTOR_SIZE]).try_into().unwrap();
                        let _ = ghost_proto::command::encode_sector_data_response(
                            lba,
                            sec_arr,
                            &mut tmp,
                        );
                        rsp_bytes.extend_from_slice(&tmp);
                    } else {
                        push_ack(
                            &mut rsp_bytes,
                            ghost_proto::command::CMD_STORAGE_READ_SECTOR,
                            AckStatus::InvalidCommand,
                        );
                    }
                }
                Ok(Command::StorageWriteSector { lba, data }) => {
                    let mut sec = alloc::vec![0u8; SECTOR_SIZE];
                    sec.copy_from_slice(&data[..SECTOR_SIZE]);
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| {
                                let buf: &[u8; SECTOR_SIZE] =
                                    (&sec[..SECTOR_SIZE]).try_into().unwrap();
                                ks.write_disk_sector(lba, buf).is_ok()
                            })
                            .unwrap_or(false)
                    };
                    if ok {
                        DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
                    }
                    push_ack(
                        &mut rsp_bytes,
                        CMD_STORAGE_WRITE_SECTOR,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::StorageFormat) => {
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| ks.ensure_fat12_formatted(true).is_ok())
                            .unwrap_or(false)
                    };
                    if ok {
                        DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
                    }
                    push_ack(
                        &mut rsp_bytes,
                        CMD_STORAGE_FORMAT,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Err(_) => {
                    let err = encode_error(0x01);
                    let mut out = alloc::vec![0u8; 64];
                    let enc = session.encrypt_server_data(&err, &mut out);
                    plain[..plain_len].zeroize();
                    drop(plain);
                    drop(rsp_bytes);
                    if let Ok(len) = enc {
                        send_chunked(tx_char, conn, &out[..len]).await;
                    }
                    out.zeroize();
                    return;
                }
            }

            plain[..plain_len].zeroize();
            drop(plain);

            let mut out = alloc::vec![0u8; 600];
            let enc = session.encrypt_server_data(&rsp_bytes, &mut out);
            rsp_bytes.zeroize();
            drop(rsp_bytes);
            if let Ok(len) = enc {
                send_chunked(tx_char, conn, &out[..len]).await;
            }
            out.zeroize();
            if reset_pairing_after_ack {
                if let Some(ref mut k) = stored_psk {
                    k.zeroize();
                }
                *stored_psk = None;
                session.reset();
                *pairing_until = Some(Instant::now() + Duration::from_secs(3600));
                set_led_state(LedState::Unpaired);
            }
        }
        _ => {}
    }
}

async fn current_drive_state() -> DriveState {
    let mode = DriveMode::from_u8(DRIVE_MODE.load(Ordering::Acquire)).unwrap_or(DriveMode::Off);
    let wifi_ready = WIFI_BRIDGE_READY.load(Ordering::Acquire);
    let wifi_connected = WIFI_CLIENT_CONNECTED.load(Ordering::Acquire);
    let mounted = match mode {
        DriveMode::InternalFlash => true,
        DriveMode::DirectWifi => wifi_connected,
        DriveMode::Off => false,
    };
    let disk_sectors = match mode {
        DriveMode::InternalFlash => INTERNAL_DISK_SECTORS,
        DriveMode::DirectWifi => DIRECT_DISK_SECTORS.load(Ordering::Acquire),
        DriveMode::Off => 0,
    };
    let creds = DRIVE_CREDS.lock().await;
    DriveState {
        mode,
        mounted,
        wifi_ready,
        disk_sectors,
        ssid: creds.ssid.clone(),
        pass: creds.pass.clone(),
        token: creds.token,
    }
}
