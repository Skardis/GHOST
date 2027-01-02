use core::sync::atomic::Ordering;
use embassy_futures::select::{select, select4, Either, Either4};
use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, signal::Signal};
use embassy_time::{Duration, Instant, Timer};
use esp_hal::{peripherals::BT, rng::Rng};
use esp_radio::ble::controller::BleConnector;
use ghost_proto::{
    command::{
        decode_command, encode_ack, encode_diag_log_response, encode_drive_state, encode_error,
        encode_fido_cred_empty, encode_fido_cred_response, encode_fido_info_response,
        encode_fido_prompt, encode_fido_slots_response, encode_fido_state_response,
        encode_jiggler_state_response, encode_led_config_response, encode_ota_info_response,
        encode_paired_devices_response, encode_usb_identity_response,
        AckResponse, AckStatus, Command, DriveMode, DriveState, FidoInfo, JigglerConfig, LedConfig,
        PairedDeviceSummary, UsbIdentityConfig,
        CMD_ABORT, CMD_CLEAR_DIAG_LOG, CMD_CONSUMER_KEY, CMD_DELETE_PAIRED_DEVICE,
        CMD_FIDO_DELETE_CRED, CMD_FIDO_RESPONSE, CMD_FIDO_SET_PIN, CMD_FIDO_SET_UV_CONFIG,
        CMD_OTA_ABORT, CMD_OTA_BEGIN, CMD_OTA_CHUNK, CMD_OTA_FINISH, CMD_PING,
        CMD_RENAME_PAIRED_DEVICE, CMD_RESET_DONGLE, CMD_SET_CLIENT_VERSION, CMD_SET_JIGGLER,
        CMD_SET_LED_CONFIG, CMD_SET_MOUSE_CONFIG, CMD_SET_MOUSE_ENABLED, CMD_SET_USB_IDENTITY,
        CMD_STORAGE_FORMAT, CMD_STORAGE_WRITE_SECTOR, CMD_TYPE_KEYSTROKES, MAX_KEYSTROKES,
        MAX_PAIRED_DEVICES, PAIRED_NAME_MAX_LEN, RESET_FLAG_FIDO, RESET_FLAG_LED,
        RESET_FLAG_PAIRING, RESET_FLAG_STORAGE, SECTOR_SIZE,
    },
    crypto::{compute_key_id, MSG_CLIENT_AUTH, MSG_CLIENT_DATA, MSG_CLIENT_HELLO, MSG_PAIR_HELLO},
    framing::{ChunkReassembler, FLAG_END, FLAG_START, MAX_MSG_LEN},
    session::{ServerSession, SessionError, AUTH_STATUS_FAILED, AUTH_STATUS_NOT_PAIRED},
    FW_VERSION_MAJOR, FW_VERSION_MINOR, FW_VERSION_PATCH, MIN_APP_VERSION_MAJOR,
    MIN_APP_VERSION_MINOR, MIN_APP_VERSION_PATCH,
};
use heapless::{String as HeaplessString, Vec};
use sha2::{Digest, Sha256};
use trouble_host::prelude::*;
use zeroize::Zeroize;

use crate::{
    board::BOARD_NAME,
    diag,
    fido2::{sync_fido_runtime_flags, FIDO_PROMPT_SIGNAL, FIDO_UP_RESPONSE},
    led::{get_led_config, set_led_config, set_led_state, LedState},
    ota::{query_ota_info, OtaSession},
    storage::{
        FidoState, PairedPhoneRecord, ResidentCred, INTERNAL_DISK_SECTORS, MAX_RESIDENT_CREDS,
        STORAGE,
    },
    usb_hid::{
        get_usb_identity_runtime, request_usb_wakeup, set_usb_identity_runtime,
        set_usb_mouse_enabled, usb_can_wake, AuxHidCommand, KeystrokeJob, ABORT_TYPING,
        AUX_HID_QUEUE, BLE_CONNECTED, JIGGLER_ENABLED, JIGGLER_INTERVAL_SECS, JIGGLER_WAKE,
        KEYSTROKE_QUEUE, MOUSE_SMOOTHING_ENABLED, TYPING_ACTIVE, USB_READY,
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

fn find_psk_for_client_hello<'a>(
    phones: &'a [PairedPhoneRecord],
    msg: &[u8],
) -> Option<&'a [u8; 32]> {
    if let Some(kid) = ServerSession::extract_client_hello_key_id(msg) {
        phones
            .iter()
            .find(|p| p.key_id == kid)
            .map(|p| &p.pairing_key)
    } else {
        phones.first().map(|p| &p.pairing_key)
    }
}

fn next_default_phone_name(phones: &[PairedPhoneRecord]) -> HeaplessString<PAIRED_NAME_MAX_LEN> {
    let mut name: HeaplessString<PAIRED_NAME_MAX_LEN> = HeaplessString::new();
    for num in 1..=(MAX_PAIRED_DEVICES + 1) {
        name.clear();
        let _ = core::fmt::write(&mut name, format_args!("Phone {}", num));
        if !phones.iter().any(|p| p.name_str() == name.as_str()) {
            return name;
        }
    }
    name.clear();
    let _ = name.push_str("Phone");
    name
}

fn clear_paired_phones_mem(phones: &mut alloc::vec::Vec<PairedPhoneRecord>) {
    for p in phones.iter_mut() {
        p.zeroize();
    }
    phones.clear();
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

    let (led_cfg, initial_phones) = {
        let mut guard = STORAGE.lock().await;
        let ks = guard.as_mut().expect("storage initialized");
        (ks.load_led_config(), ks.load_paired_phones())
    };
    set_led_config(led_cfg);
    let mut paired_phones: alloc::vec::Vec<PairedPhoneRecord> = initial_phones;
    let mut pairing_until: Option<Instant> = if paired_phones.is_empty() {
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
                if Instant::now() >= deadline && !paired_phones.is_empty() {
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
                    handle_idle_boot_event(boot_evt, &mut paired_phones, &mut pairing_until).await;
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
            diag::record_event("ble connected");
            log::info!("BLE client connected");

            handle_connection(&conn, &server, &rng, &mut paired_phones, &mut pairing_until).await;

            diag::OTA_ACTIVE.store(false, Ordering::Release);
            BLE_CONNECTED.store(false, Ordering::Release);
            diag::record_event("ble disconnected");
            if !JIGGLER_ENABLED.load(Ordering::Acquire) {
                set_usb_mouse_enabled(false);
            }
            if paired_phones.is_empty() {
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

    match select(runner.run(), ble_task).await {
        Either::First(Err(e)) => {
            diag::record_event("ble runner error");
            log::error!("BLE host runner exited with error: {:?}", e);
        }
        Either::First(Ok(())) => {
            diag::record_event("ble runner exited");
            log::error!("BLE host runner exited unexpectedly");
        }
        Either::Second(()) => {
            diag::record_event("ble task exited");
            log::error!("BLE GATT task exited unexpectedly");
        }
    }
}

async fn handle_idle_boot_event(
    evt: BootEvent,
    paired_phones: &mut alloc::vec::Vec<PairedPhoneRecord>,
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
            log::warn!("Factory reset: erasing keys, LED config, USB profile, and FIDO2 credentials");
            {
                let mut guard = STORAGE.lock().await;
                if let Some(ref mut ks) = *guard {
                    let _ = ks.erase_all_paired_phones();
                    let _ = ks.erase_led_config();
                    let _ = ks.erase_usb_identity();
                    ks.erase_fido_all();
                }
            }
            sync_fido_runtime_flags(false, true);
            set_led_config(LedConfig::default());
            set_usb_identity_runtime(UsbIdentityConfig::default(), true);
            clear_paired_phones_mem(paired_phones);
            *pairing_until = Some(Instant::now() + Duration::from_secs(3600));
            set_led_state(LedState::Unpaired);
        }
    }
}

async fn handle_connection<P: PacketPool>(
    conn: &GattConnection<'_, '_, P>,
    server: &GhostGattServer<'_>,
    rng: &Rng,
    paired_phones: &mut alloc::vec::Vec<PairedPhoneRecord>,
    pairing_until: &mut Option<Instant>,
) {
    let rx_handle = server.ghost.rx.handle;
    let tx_char = &server.ghost.tx;

    let mut session = ServerSession::new();
    let mut reassembler = alloc::boxed::Box::new(ChunkReassembler::new());
    let mut pair_confirm_deadline: Option<Instant> = None;
    let mut ota_session: Option<OtaSession> = None;

    loop {
        diag::BLE_HEARTBEAT.fetch_add(1, Ordering::Relaxed);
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
                            || paired_phones.is_empty();

                        process_protocol_message(
                            &msg_copy,
                            pairing_active,
                            rng,
                            paired_phones,
                            pairing_until,
                            &mut session,
                            &mut pair_confirm_deadline,
                            &mut ota_session,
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
                        let kid = compute_key_id(&new_psk);
                        let existing_idx = paired_phones.iter().position(|p| p.key_id == kid);
                        let mut candidate = paired_phones.clone();
                        let fits = if let Some(idx) = existing_idx {
                            candidate[idx].pairing_key = new_psk;
                            true
                        } else if candidate.len() < MAX_PAIRED_DEVICES {
                            let label = next_default_phone_name(&candidate);
                            candidate.push(PairedPhoneRecord::new(new_psk, label.as_str()));
                            true
                        } else {
                            log::warn!("Paired phone limit ({}) reached", MAX_PAIRED_DEVICES);
                            false
                        };
                        let saved = if fits {
                            let mut guard = STORAGE.lock().await;
                            guard
                                .as_mut()
                                .map(|ks| ks.save_paired_phones(&candidate).is_ok())
                                .unwrap_or(false)
                        } else {
                            false
                        };
                        if saved {
                            clear_paired_phones_mem(paired_phones);
                            *paired_phones = candidate;
                            *pairing_until = None;
                            set_led_state(LedState::Connected);
                            send_chunked(tx_char, conn, &complete_msg).await;
                            log::info!(
                                "Pairing confirmed ({}/{} phones)",
                                paired_phones.len(),
                                MAX_PAIRED_DEVICES
                            );
                        } else {
                            clear_paired_phones_mem(&mut candidate);
                            let cancel = [ghost_proto::crypto::MSG_PAIR_COMPLETE, 0x01];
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
                            let _ = ks.erase_all_paired_phones();
                            let _ = ks.erase_led_config();
                            let _ = ks.erase_usb_identity();
                            ks.erase_fido_all();
                        }
                    }
                    sync_fido_runtime_flags(false, true);
                    ota_session = None;
                    set_led_config(LedConfig::default());
                    set_usb_identity_runtime(UsbIdentityConfig::default(), true);
                    clear_paired_phones_mem(paired_phones);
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
                        set_led_state(if !paired_phones.is_empty() {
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

fn is_version_exempt(cmd: &Command<'_>) -> bool {
    matches!(
        cmd,
        Command::Ping
            | Command::Abort
            | Command::SetClientVersion { .. }
            | Command::OtaInfo
            | Command::OtaBegin { .. }
            | Command::OtaChunk { .. }
            | Command::OtaFinish
            | Command::OtaAbort
            | Command::ResetDongle(_)
            | Command::GetDiagLog { .. }
            | Command::ClearDiagLog
            | Command::ListPairedDevices { .. }
            | Command::RenamePairedDevice { .. }
            | Command::DeletePairedDevice { .. }
            | Command::GetUsbIdentity
            | Command::SetUsbIdentity(_)
    )
}

#[allow(clippy::too_many_arguments)]
async fn process_protocol_message<P: PacketPool>(
    msg: &[u8],
    pairing_active: bool,
    rng: &Rng,
    paired_phones: &mut alloc::vec::Vec<PairedPhoneRecord>,
    pairing_until: &mut Option<Instant>,
    session: &mut ServerSession,
    pair_confirm_deadline: &mut Option<Instant>,
    ota_session: &mut Option<OtaSession>,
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
            let psk_opt = if paired_phones.is_empty() {
                None
            } else {
                find_psk_for_client_hello(paired_phones, msg)
            };
            let res = if paired_phones.is_empty() {
                Err(SessionError::NotPaired)
            } else if psk_opt.is_none() {
                Err(SessionError::AuthFailed)
            } else {
                session.on_client_hello(msg, psk_opt, s_sk, s_nonce)
            };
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
                diag::record_event("auth ok");
                send_chunked(tx_char, conn, &auth_ok).await;
            }
            Err(_) => {
                set_led_state(LedState::AuthError);
                diag::record_event("auth failed");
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

            let usb_ready_now = USB_READY.load(Ordering::Acquire);
            let usb_wakeable = usb_can_wake();
            let usb_ready = usb_ready_now || usb_wakeable;
            let mut reset_pairing_after_ack = false;
            let mut disconnect_after_ack = false;
            let mut reboot_after_ack = false;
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

            let decoded_cmd = decode_command(&plain[..plain_len]);
            if decoded_cmd.is_ok() {
                diag::record_cmd(plain[0]);
            }
            match decoded_cmd {
                Ok(Command::SetClientVersion {
                    app_major,
                    app_minor,
                    app_patch,
                }) => {
                    session.set_client_app_version(app_major, app_minor, app_patch);
                    let st = if session.is_client_app_compatible() {
                        AckStatus::Ok
                    } else {
                        AckStatus::IncompatibleVersion
                    };
                    push_ack(&mut rsp_bytes, CMD_SET_CLIENT_VERSION, st);
                }
                Ok(ref cmd) if !is_version_exempt(cmd) && !session.is_client_app_compatible() => {
                    push_ack(&mut rsp_bytes, plain[0], AckStatus::IncompatibleVersion);
                }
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
                        if !usb_ready_now {
                            request_usb_wakeup();
                        }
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
                        if !usb_ready_now {
                            request_usb_wakeup();
                        }
                        let _ = AUX_HID_QUEUE.try_send(AuxHidCommand::Mouse(report));
                    }
                    plain[..plain_len].zeroize();
                    return;
                }
                Ok(Command::ConsumerKey(usage)) => {
                    let status = if !usb_ready {
                        AckStatus::UsbNotReady
                    } else {
                        if !usb_ready_now {
                            request_usb_wakeup();
                        }
                        if AUX_HID_QUEUE
                            .try_send(AuxHidCommand::ConsumerKey(usage))
                            .is_ok()
                        {
                            AckStatus::Ok
                        } else {
                            AckStatus::Busy
                        }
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
                    if enabled && !usb_ready_now && usb_wakeable {
                        request_usb_wakeup();
                        for _ in 0..5 {
                            if USB_READY.load(Ordering::Acquire) {
                                break;
                            }
                            Timer::after(Duration::from_millis(10)).await;
                        }
                    }
                    set_usb_mouse_enabled(enabled);
                    push_ack(&mut rsp_bytes, CMD_SET_MOUSE_ENABLED, AckStatus::Ok);
                }
                Ok(Command::SetMouseConfig {
                    smoothing,
                    low_latency: _,
                }) => {
                    MOUSE_SMOOTHING_ENABLED.store(smoothing, Ordering::Release);
                    push_ack(&mut rsp_bytes, CMD_SET_MOUSE_CONFIG, AckStatus::Ok);
                }
                Ok(Command::GetJiggler) => {
                    let cfg = JigglerConfig {
                        enabled: JIGGLER_ENABLED.load(Ordering::Acquire),
                        interval_secs: JIGGLER_INTERVAL_SECS.load(Ordering::Acquire),
                    };
                    rsp_bytes.extend_from_slice(&encode_jiggler_state_response(&cfg));
                }
                Ok(Command::FidoResponse(decision)) => {
                    FIDO_UP_RESPONSE.signal(decision);
                    push_ack(&mut rsp_bytes, CMD_FIDO_RESPONSE, AckStatus::Ok);
                }
                Ok(Command::FidoListInfo) => {
                    let (resident_count, sign_counter, pin_set, pin_retries, bio_uv) = {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            let mut st = ks.load_or_init_fido_state(rng);
                            let cnt = ks.count_resident_creds();
                            let tup = (
                                cnt,
                                st.sign_counter,
                                st.pin_set,
                                st.pin_retries,
                                st.biometric_uv_enabled,
                            );
                            st.zeroize();
                            tup
                        } else {
                            (0, 0, false, 8, true)
                        }
                    };
                    rsp_bytes.extend_from_slice(&encode_fido_info_response(&FidoInfo {
                        resident_count,
                        max_resident: MAX_RESIDENT_CREDS as u8,
                        sign_counter,
                        pin_set,
                        pin_retries,
                        biometric_uv_enabled: bio_uv,
                    }));
                }
                Ok(Command::FidoSetPin(pin_bytes)) => {
                    let mut ok = false;
                    {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            let mut st = ks.load_or_init_fido_state(rng);
                            if pin_bytes.is_empty() {
                                st.pin_set = false;
                                st.pin_hash.zeroize();
                                st.pin_retries = 8;
                            } else {
                                let digest: [u8; 32] = Sha256::digest(pin_bytes).into();
                                st.pin_hash.copy_from_slice(&digest[..16]);
                                st.pin_set = true;
                                st.pin_retries = 8;
                            }
                            ok = ks.save_fido_state(&st).is_ok();
                            if ok {
                                sync_fido_runtime_flags(st.pin_set, st.biometric_uv_enabled);
                            }
                            st.zeroize();
                        }
                    }
                    push_ack(
                        &mut rsp_bytes,
                        CMD_FIDO_SET_PIN,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::FidoSetUvConfig(bio_uv_enabled)) => {
                    let mut ok = false;
                    {
                        let mut guard = STORAGE.lock().await;
                        if let Some(ref mut ks) = *guard {
                            let mut st = ks.load_or_init_fido_state(rng);
                            st.biometric_uv_enabled = bio_uv_enabled;
                            ok = ks.save_fido_state(&st).is_ok();
                            if ok {
                                sync_fido_runtime_flags(st.pin_set, st.biometric_uv_enabled);
                            }
                            st.zeroize();
                        }
                    }
                    push_ack(
                        &mut rsp_bytes,
                        CMD_FIDO_SET_UV_CONFIG,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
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
                                pin_set: false,
                                pin_hash: [0u8; 16],
                                pin_retries: 8,
                                biometric_uv_enabled: true,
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
                            let prev = ks.load_fido_state();
                            let mut st = FidoState {
                                master_secret,
                                sign_counter,
                                pin_set: prev.map(|p| p.pin_set).unwrap_or(false),
                                pin_hash: prev.map(|p| p.pin_hash).unwrap_or([0u8; 16]),
                                pin_retries: prev.map(|p| p.pin_retries).unwrap_or(8),
                                biometric_uv_enabled: prev
                                    .map(|p| p.biometric_uv_enabled)
                                    .unwrap_or(true),
                            };
                            if let Some(mut p) = prev {
                                p.zeroize();
                            }
                            let res = ks.save_fido_state(&st).is_ok();
                            if res {
                                sync_fido_runtime_flags(st.pin_set, st.biometric_uv_enabled);
                            }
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
                                    sync_fido_runtime_flags(false, true);
                                }
                                if (clean_flags & RESET_FLAG_STORAGE) != 0 {
                                    let _ = ks.ensure_fat12_formatted(true);
                                    DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
                                }
                                if (clean_flags & RESET_FLAG_PAIRING) != 0 {
                                    let _ = ks.erase_all_paired_phones();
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
                Ok(Command::OtaInfo) => {
                    let info = {
                        let mut guard = STORAGE.lock().await;
                        guard.as_mut().map(query_ota_info).unwrap_or(ghost_proto::command::OtaInfo {
                            ota_supported: false,
                            active_slot: 0xFF,
                            board_id: 0,
                            max_slot_size: 0,
                            fw_major: FW_VERSION_MAJOR,
                            fw_minor: FW_VERSION_MINOR,
                            fw_patch: FW_VERSION_PATCH,
                            min_app_major: MIN_APP_VERSION_MAJOR,
                            min_app_minor: MIN_APP_VERSION_MINOR,
                            min_app_patch: MIN_APP_VERSION_PATCH,
                        })
                    };
                    rsp_bytes.extend_from_slice(&encode_ota_info_response(&info));
                }
                Ok(Command::OtaBegin { total_size, sha256 }) => {
                    *ota_session = None;
                    let begun = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .and_then(|ks| OtaSession::begin(ks, total_size, sha256).ok())
                    };
                    if let Some(sess) = begun {
                        *ota_session = Some(sess);
                        diag::OTA_ACTIVE.store(true, Ordering::Release);
                        diag::record_event("ota begin");
                        set_led_state(LedState::Typing);
                        push_ack(&mut rsp_bytes, CMD_OTA_BEGIN, AckStatus::Ok);
                    } else {
                        diag::record_event("ota begin failed");
                        push_ack(&mut rsp_bytes, CMD_OTA_BEGIN, AckStatus::InvalidCommand);
                    }
                }
                Ok(Command::OtaChunk { offset, data }) => {
                    let ok = if let Some(ref mut sess) = *ota_session {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| sess.write_chunk(ks, offset, data).is_ok())
                            .unwrap_or(false)
                    } else {
                        false
                    };
                    if !ok {
                        *ota_session = None;
                        diag::OTA_ACTIVE.store(false, Ordering::Release);
                        diag::record_event("ota chunk failed");
                        set_led_state(LedState::Connected);
                    }
                    push_ack(
                        &mut rsp_bytes,
                        CMD_OTA_CHUNK,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::OtaFinish) => {
                    let ok = if let Some(sess) = ota_session.take() {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| sess.finish(ks).is_ok())
                            .unwrap_or(false)
                    } else {
                        false
                    };
                    diag::OTA_ACTIVE.store(false, Ordering::Release);
                    set_led_state(LedState::Connected);
                    if ok {
                        diag::record_event("ota finish ok");
                        reboot_after_ack = true;
                    } else {
                        diag::record_event("ota finish failed");
                    }
                    push_ack(
                        &mut rsp_bytes,
                        CMD_OTA_FINISH,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::OtaAbort) => {
                    *ota_session = None;
                    diag::OTA_ACTIVE.store(false, Ordering::Release);
                    diag::record_event("ota abort");
                    set_led_state(LedState::Connected);
                    push_ack(&mut rsp_bytes, CMD_OTA_ABORT, AckStatus::Ok);
                }
                Ok(Command::GetDiagLog { offset }) => {
                    let saved = {
                        let mut guard = STORAGE.lock().await;
                        guard.as_mut().and_then(|ks| ks.load_diag_log())
                    };
                    let (has_crash, full) = match saved {
                        Some(bytes) => (true, bytes),
                        None => (false, diag::format_live_report(BOARD_NAME)),
                    };
                    let total_len = full.len().min(u16::MAX as usize) as u16;
                    let off = (offset as usize).min(full.len());
                    let end = (off + 512).min(full.len());
                    let mut tmp: Vec<u8, 540> = Vec::new();
                    let _ = encode_diag_log_response(
                        has_crash,
                        total_len,
                        off as u16,
                        &full[off..end],
                        &mut tmp,
                    );
                    rsp_bytes.extend_from_slice(&tmp);
                }
                Ok(Command::ClearDiagLog) => {
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| ks.erase_diag_log().is_ok())
                            .unwrap_or(false)
                    };
                    diag::record_event("diag cleared");
                    push_ack(
                        &mut rsp_bytes,
                        CMD_CLEAR_DIAG_LOG,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::ListPairedDevices { offset }) => {
                    let start = (offset as usize).min(paired_phones.len());
                    let mut summaries: Vec<PairedDeviceSummary, 16> = Vec::new();
                    for p in paired_phones.iter().skip(start).take(16) {
                        let mut nm: HeaplessString<PAIRED_NAME_MAX_LEN> = HeaplessString::new();
                        let _ = nm.push_str(p.name_str());
                        let _ = summaries.push(PairedDeviceSummary {
                            key_id: p.key_id,
                            name: nm,
                        });
                    }
                    let current_kid = session.active_key_id().unwrap_or([0u8; 8]);
                    let mut tmp: Vec<u8, 520> = Vec::new();
                    let _ = encode_paired_devices_response(
                        paired_phones.len().min(u8::MAX as usize) as u8,
                        MAX_PAIRED_DEVICES as u8,
                        start.min(u8::MAX as usize) as u8,
                        &current_kid,
                        &summaries,
                        &mut tmp,
                    );
                    rsp_bytes.extend_from_slice(&tmp);
                }
                Ok(Command::RenamePairedDevice { key_id, name }) => {
                    let ok = if let Some(idx) = paired_phones.iter().position(|p| p.key_id == key_id) {
                        let mut candidate = paired_phones.clone();
                        candidate[idx].set_name(name.as_str());
                        let saved = {
                            let mut guard = STORAGE.lock().await;
                            guard
                                .as_mut()
                                .map(|ks| ks.save_paired_phones(&candidate).is_ok())
                                .unwrap_or(false)
                        };
                        if saved {
                            clear_paired_phones_mem(paired_phones);
                            *paired_phones = candidate;
                        } else {
                            clear_paired_phones_mem(&mut candidate);
                        }
                        saved
                    } else {
                        false
                    };
                    push_ack(
                        &mut rsp_bytes,
                        CMD_RENAME_PAIRED_DEVICE,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::DeletePairedDevice { key_id }) => {
                    let ok = if let Some(idx) = paired_phones.iter().position(|p| p.key_id == key_id) {
                        let mut candidate = paired_phones.clone();
                        let mut removed = candidate.swap_remove(idx);
                        removed.zeroize();
                        let saved = if candidate.is_empty() {
                            let mut guard = STORAGE.lock().await;
                            guard
                                .as_mut()
                                .map(|ks| ks.erase_all_paired_phones().is_ok())
                                .unwrap_or(false)
                        } else {
                            let mut guard = STORAGE.lock().await;
                            guard
                                .as_mut()
                                .map(|ks| ks.save_paired_phones(&candidate).is_ok())
                                .unwrap_or(false)
                        };
                        if saved {
                            clear_paired_phones_mem(paired_phones);
                            *paired_phones = candidate;
                            if paired_phones.is_empty() {
                                reset_pairing_after_ack = true;
                            } else if session.active_key_id() == Some(key_id) {
                                disconnect_after_ack = true;
                            }
                        } else {
                            clear_paired_phones_mem(&mut candidate);
                        }
                        saved
                    } else {
                        false
                    };
                    push_ack(
                        &mut rsp_bytes,
                        CMD_DELETE_PAIRED_DEVICE,
                        if ok {
                            AckStatus::Ok
                        } else {
                            AckStatus::InvalidCommand
                        },
                    );
                }
                Ok(Command::GetUsbIdentity) => {
                    let cfg = get_usb_identity_runtime();
                    rsp_bytes.extend_from_slice(&encode_usb_identity_response(&cfg));
                }
                Ok(Command::SetUsbIdentity(cfg)) => {
                    let ok = {
                        let mut guard = STORAGE.lock().await;
                        guard
                            .as_mut()
                            .map(|ks| ks.save_usb_identity(cfg).is_ok())
                            .unwrap_or(false)
                    };
                    if ok {
                        set_usb_identity_runtime(cfg, true);
                        rsp_bytes.extend_from_slice(&encode_usb_identity_response(&cfg));
                    } else {
                        push_ack(&mut rsp_bytes, CMD_SET_USB_IDENTITY, AckStatus::InvalidCommand);
                    }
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
            if reboot_after_ack {
                log::info!("Rebooting into newly flashed OTA partition...");
                Timer::after(Duration::from_millis(350)).await;
                esp_hal::system::software_reset();
            }
            if reset_pairing_after_ack {
                clear_paired_phones_mem(paired_phones);
                session.reset();
                *pairing_until = Some(Instant::now() + Duration::from_secs(3600));
                set_led_state(LedState::Unpaired);
            } else if disconnect_after_ack {
                session.reset();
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
