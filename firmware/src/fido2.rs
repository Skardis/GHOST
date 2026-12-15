use aes::{
    cipher::{BlockDecrypt, BlockEncrypt, KeyInit},
    Aes256,
};
use core::sync::atomic::{AtomicBool, Ordering};
use embassy_futures::select::{select3, Either3};
use embassy_sync::{blocking_mutex::raw::CriticalSectionRawMutex, signal::Signal};
use embassy_time::{Duration, Timer};
use embassy_usb::class::hid::{HidReader, HidWriter};
use esp_hal::{rng::Rng, usb::otg::embassy_usb_device::Driver};
use ghost_proto::{
    cbor::{CborReader, CborWriter},
    command::{FidoAction, FidoDecision, FidoPrompt},
    FW_VERSION_MAJOR, FW_VERSION_MINOR,
};
use heapless::{String as HeaplessString, Vec};
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use p256::{
    ecdh::diffie_hellman,
    ecdsa::{signature::Signer, Signature, SigningKey},
    elliptic_curve::sec1::ToEncodedPoint,
    PublicKey, SecretKey,
};
use sha2::{Digest, Sha256};
use zeroize::Zeroize;

use crate::{
    led::{set_led_state, LedState},
    storage::{ResidentCred, STORAGE},
    usb_hid::BLE_CONNECTED,
};

type HmacSha256 = Hmac<Sha256>;

/// Standard FIDO Alliance CTAPHID Report Descriptor (64-byte IN & OUT reports).
pub const FIDO_REPORT_DESC: &[u8] = &[
    0x06, 0xD0, 0xF1, // Usage Page (FIDO Alliance 0xF1D0)
    0x09, 0x01,       // Usage (U2F HID Authenticator Device)
    0xA1, 0x01,       // Collection (Application)
    0x09, 0x20,       //   Usage (Input Report Data)
    0x15, 0x00,       //   Logical Minimum (0)
    0x26, 0xFF, 0x00, //   Logical Maximum (255)
    0x75, 0x08,       //   Report Size (8)
    0x95, 0x40,       //   Report Count (64)
    0x81, 0x02,       //   Input (Data,Var,Abs)
    0x09, 0x21,       //   Usage (Output Report Data)
    0x15, 0x00,       //   Logical Minimum (0)
    0x26, 0xFF, 0x00, //   Logical Maximum (255)
    0x75, 0x08,       //   Report Size (8)
    0x95, 0x40,       //   Report Count (64)
    0x91, 0x02,       //   Output (Data,Var,Abs)
    0xC0,             // End Collection
];

pub static FIDO_UP_PENDING: AtomicBool = AtomicBool::new(false);
pub static FIDO_PIN_SET: AtomicBool = AtomicBool::new(false);
pub static FIDO_BIOMETRIC_UV_ENABLED: AtomicBool = AtomicBool::new(true);
pub static FIDO_PROMPT_SIGNAL: Signal<CriticalSectionRawMutex, FidoPrompt> = Signal::new();
pub static FIDO_UP_RESPONSE: Signal<CriticalSectionRawMutex, FidoDecision> = Signal::new();

pub fn sync_fido_runtime_flags(pin_set: bool, bio_uv_enabled: bool) {
    FIDO_PIN_SET.store(pin_set, Ordering::Release);
    FIDO_BIOMETRIC_UV_ENABLED.store(bio_uv_enabled, Ordering::Release);
}

const AAGUID: [u8; 16] = *b"GHOST-FIDO2-v001";
const BROADCAST_CID: u32 = 0xFFFF_FFFF;

const CTAPHID_PING: u8 = 0x01;
const CTAPHID_MSG: u8 = 0x03;
const CTAPHID_INIT: u8 = 0x06;
const CTAPHID_WINK: u8 = 0x08;
const CTAPHID_CBOR: u8 = 0x10;
const CTAPHID_CANCEL: u8 = 0x11;
const CTAPHID_ERROR: u8 = 0x3F;
const CTAPHID_KEEPALIVE: u8 = 0x3B;

const ERR_INVALID_CMD: u8 = 0x01;
const ERR_INVALID_PAR: u8 = 0x02;
const ERR_INVALID_LEN: u8 = 0x03;
const ERR_INVALID_SEQ: u8 = 0x04;
const ERR_MSG_TIMEOUT: u8 = 0x05;

const CTAP2_OK: u8 = 0x00;
const CTAP2_ERR_INVALID_CBOR: u8 = 0x12;
const CTAP2_ERR_MISSING_PARAMETER: u8 = 0x14;
const CTAP2_ERR_CREDENTIAL_EXCLUDED: u8 = 0x19;
const CTAP2_ERR_UNSUPPORTED_ALGORITHM: u8 = 0x26;
const CTAP2_ERR_OPERATION_DENIED: u8 = 0x27;
const CTAP2_ERR_KEY_STORE_FULL: u8 = 0x28;
const CTAP2_ERR_UNSUPPORTED_OPTION: u8 = 0x2B;
const CTAP2_ERR_KEEPALIVE_CANCEL: u8 = 0x2D;
const CTAP2_ERR_NO_CREDENTIALS: u8 = 0x2E;
const CTAP2_ERR_USER_ACTION_TIMEOUT: u8 = 0x2F;
const CTAP2_ERR_PIN_INVALID: u8 = 0x31;
const CTAP2_ERR_PIN_BLOCKED: u8 = 0x32;
const CTAP2_ERR_PIN_AUTH_INVALID: u8 = 0x33;
const CTAP2_ERR_PIN_AUTH_BLOCKED: u8 = 0x34;
const CTAP2_ERR_PIN_NOT_SET: u8 = 0x35;
const CTAP2_ERR_PIN_REQUIRED: u8 = 0x36;
const CTAP2_ERR_PIN_POLICY_VIOLATION: u8 = 0x37;
const CTAP2_ERR_INVALID_COMMAND: u8 = 0x01;
const CTAP2_ERR_INVALID_PARAMETER: u8 = 0x02;

struct ClientPinRuntime {
    key_secret: Option<SecretKey>,
    pin_token: [u8; 32],
    boot_bad_attempts: u8,
}

impl ClientPinRuntime {
    fn new(rng: &Rng) -> Self {
        let mut pin_token = [0u8; 32];
        rng.read(&mut pin_token);
        Self {
            key_secret: None,
            pin_token,
            boot_bad_attempts: 0,
        }
    }

    fn ensure_key<'a>(&'a mut self, rng: &Rng) -> &'a SecretKey {
        if self.key_secret.is_none() {
            self.rotate_key(rng);
        }
        self.key_secret.as_ref().unwrap()
    }

    fn rotate_key(&mut self, rng: &Rng) {
        let mut raw = [0u8; 32];
        loop {
            rng.read(&mut raw);
            if let Ok(sk) = SecretKey::from_slice(&raw) {
                raw.zeroize();
                self.key_secret = Some(sk);
                return;
            }
        }
    }

    fn rotate_pin_token(&mut self, rng: &Rng) {
        rng.read(&mut self.pin_token);
    }
}

pub async fn run_fido<'d>(
    mut reader: HidReader<'d, Driver<'d>, 64>,
    mut writer: HidWriter<'d, Driver<'d>, 64>,
) -> ! {
    let rng = Rng::new();
    let mut pin_rt = ClientPinRuntime::new(&rng);
    let mut next_cid: u32 = 1;
    let mut pkt = [0u8; 64];

    // Reassembly buffer for single active transaction
    let mut rx_active = false;
    let mut rx_cid: u32 = 0;
    let mut rx_cmd: u8 = 0;
    let mut rx_total: usize = 0;
    let mut rx_next_seq: u8 = 0;
    let mut rx_buf = alloc::vec![0u8; 1536];
    let mut rx_pos: usize = 0;

    loop {
        let n = match reader.read(&mut pkt).await {
            Ok(n) if n >= 5 => n,
            Ok(_) => continue,
            Err(_) => {
                rx_active = false;
                Timer::after(Duration::from_millis(20)).await;
                continue;
            }
        };

        let cid = u32::from_be_bytes([pkt[0], pkt[1], pkt[2], pkt[3]]);
        if cid == 0 {
            send_ctaphid_error(&mut writer, cid, ERR_INVALID_PAR).await;
            continue;
        }

        if (pkt[4] & 0x80) != 0 {
            let cmd = pkt[4] & 0x7F;
            if n < 7 {
                send_ctaphid_error(&mut writer, cid, ERR_INVALID_LEN).await;
                continue;
            }
            let bcnt = u16::from_be_bytes([pkt[5], pkt[6]]) as usize;

            if cmd == CTAPHID_INIT {
                if cid != BROADCAST_CID || bcnt != 8 || n < 15 {
                    send_ctaphid_error(&mut writer, cid, ERR_INVALID_PAR).await;
                    continue;
                }
                rx_active = false;
                let allocated = next_cid;
                next_cid = next_cid.wrapping_add(1).max(1);
                let mut rsp = [0u8; 17];
                rsp[0..8].copy_from_slice(&pkt[7..15]);
                rsp[8..12].copy_from_slice(&allocated.to_be_bytes());
                rsp[12] = 2; // CTAPHID protocol version
                rsp[13] = FW_VERSION_MAJOR;
                rsp[14] = FW_VERSION_MINOR;
                rsp[15] = 0;
                rsp[16] = 0x05; // CAPABILITY_WINK (0x01) | CAPABILITY_CBOR (0x04)
                send_ctaphid_msg(&mut writer, BROADCAST_CID, CTAPHID_INIT, &rsp).await;
                continue;
            }

            if cid == BROADCAST_CID || bcnt > rx_buf.len() {
                send_ctaphid_error(&mut writer, cid, ERR_INVALID_LEN).await;
                continue;
            }

            if cmd == CTAPHID_CANCEL {
                rx_active = false;
                continue;
            }

            let take = bcnt.min(57).min(n.saturating_sub(7));
            rx_buf[..take].copy_from_slice(&pkt[7..7 + take]);
            rx_pos = take;
            rx_cid = cid;
            rx_cmd = cmd;
            rx_total = bcnt;
            rx_next_seq = 0;
            rx_active = rx_pos < rx_total;

            if !rx_active {
                handle_ctaphid_frame(
                    &mut reader,
                    &mut writer,
                    &rng,
                    &mut pin_rt,
                    rx_cid,
                    rx_cmd,
                    &rx_buf[..rx_total],
                )
                .await;
            }
        } else {
            // Continuation packet
            if !rx_active || cid != rx_cid {
                continue;
            }
            let seq = pkt[4];
            if seq != rx_next_seq {
                rx_active = false;
                send_ctaphid_error(&mut writer, cid, ERR_INVALID_SEQ).await;
                continue;
            }
            rx_next_seq = rx_next_seq.wrapping_add(1);
            let remaining = rx_total - rx_pos;
            let take = remaining.min(59).min(n.saturating_sub(5));
            rx_buf[rx_pos..rx_pos + take].copy_from_slice(&pkt[5..5 + take]);
            rx_pos += take;
            if rx_pos >= rx_total {
                rx_active = false;
                handle_ctaphid_frame(
                    &mut reader,
                    &mut writer,
                    &rng,
                    &mut pin_rt,
                    rx_cid,
                    rx_cmd,
                    &rx_buf[..rx_total],
                )
                .await;
            }
        }
    }
}

async fn handle_ctaphid_frame<'d>(
    reader: &mut HidReader<'d, Driver<'d>, 64>,
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    rng: &Rng,
    pin_rt: &mut ClientPinRuntime,
    cid: u32,
    cmd: u8,
    payload: &[u8],
) {
    match cmd {
        CTAPHID_PING => {
            send_ctaphid_msg(writer, cid, CTAPHID_PING, payload).await;
        }
        CTAPHID_WINK => {
            send_ctaphid_msg(writer, cid, CTAPHID_WINK, &[]).await;
        }
        CTAPHID_CBOR => {
            if payload.is_empty() {
                send_ctaphid_msg(writer, cid, CTAPHID_CBOR, &[CTAP2_ERR_INVALID_COMMAND]).await;
                return;
            }
            let mut out = alloc::vec![0u8; 1024];
            let len = handle_ctap2(
                reader,
                writer,
                rng,
                pin_rt,
                cid,
                payload[0],
                &payload[1..],
                &mut out,
            )
            .await;
            send_ctaphid_msg(writer, cid, CTAPHID_CBOR, &out[..len]).await;
        }
        CTAPHID_MSG => {
            let mut out = alloc::vec![0u8; 512];
            let len = handle_u2f_apdu(reader, writer, rng, cid, payload, &mut out).await;
            send_ctaphid_msg(writer, cid, CTAPHID_MSG, &out[..len]).await;
        }
        _ => {
            send_ctaphid_error(writer, cid, ERR_INVALID_CMD).await;
        }
    }
}

async fn wait_for_up<'d>(
    reader: &mut HidReader<'d, Driver<'d>, 64>,
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    cid: u32,
    action: FidoAction,
    rp: &str,
    user: &str,
    uv_required: bool,
) -> Result<bool, u8> {
    while FIDO_UP_RESPONSE.signaled() {
        let _ = FIDO_UP_RESPONSE.try_take();
    }

    let mut rp_id = HeaplessString::new();
    let _ = rp_id.push_str(truncate_utf8(rp, 64));
    let mut user_name = HeaplessString::new();
    let _ = user_name.push_str(truncate_utf8(user, 64));

    FIDO_UP_PENDING.store(true, Ordering::Release);
    FIDO_PROMPT_SIGNAL.signal(FidoPrompt {
        action,
        rp_id,
        user_name,
        uv_required,
    });
    set_led_state(LedState::PairingWaitConfirm);

    let mut pkt = [0u8; 64];
    let mut res = Err(CTAP2_ERR_USER_ACTION_TIMEOUT);

    for _ in 0..300 {
        match select3(
            FIDO_UP_RESPONSE.wait(),
            reader.read(&mut pkt),
            Timer::after(Duration::from_millis(100)),
        )
        .await
        {
            Either3::First(decision) => match decision {
                FidoDecision::ApprovedUv => {
                    res = Ok(true);
                    break;
                }
                FidoDecision::ApprovedUp => {
                    if uv_required {
                        // BOOT button alone cannot satisfy User Verification (UV).
                        continue;
                    }
                    res = Ok(false);
                    break;
                }
                FidoDecision::Denied => {
                    res = Err(CTAP2_ERR_OPERATION_DENIED);
                    break;
                }
            },
            Either3::Second(Ok(n)) => {
                if n >= 5 {
                    let pkt_cid = u32::from_be_bytes([pkt[0], pkt[1], pkt[2], pkt[3]]);
                    if pkt_cid == cid && pkt[4] == (0x80 | CTAPHID_CANCEL) {
                        res = Err(CTAP2_ERR_KEEPALIVE_CANCEL);
                        break;
                    }
                }
            }
            Either3::Second(Err(_)) | Either3::Third(()) => {
                send_keepalive(writer, cid, 0x02).await; // Status 2 = UP_NEEDED
            }
        }
    }

    FIDO_UP_PENDING.store(false, Ordering::Release);
    FIDO_PROMPT_SIGNAL.signal(FidoPrompt {
        action: FidoAction::Dismiss,
        rp_id: HeaplessString::new(),
        user_name: HeaplessString::new(),
        uv_required: false,
    });
    set_led_state(if BLE_CONNECTED.load(Ordering::Acquire) {
        LedState::Connected
    } else {
        LedState::Idle
    });
    res
}

async fn handle_ctap2<'d>(
    reader: &mut HidReader<'d, Driver<'d>, 64>,
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    rng: &Rng,
    pin_rt: &mut ClientPinRuntime,
    cid: u32,
    subcmd: u8,
    cbor_params: &[u8],
    out: &mut [u8],
) -> usize {
    match subcmd {
        0x04 => encode_get_info(out),
        0x01 => handle_make_credential(reader, writer, rng, pin_rt, cid, cbor_params, out).await,
        0x02 => handle_get_assertion(reader, writer, rng, pin_rt, cid, cbor_params, out).await,
        0x06 => handle_client_pin(rng, pin_rt, cbor_params, out).await,
        0x07 => {
            if let Err(err) =
                wait_for_up(reader, writer, cid, FidoAction::Reset, "GHOST Reset", "", false).await
            {
                out[0] = err;
                return 1;
            }
            let mut guard = STORAGE.lock().await;
            if let Some(ref mut ks) = *guard {
                ks.erase_fido_all();
                let mut st = ks.load_or_init_fido_state(rng);
                sync_fido_runtime_flags(st.pin_set, st.biometric_uv_enabled);
                st.zeroize();
            }
            pin_rt.rotate_pin_token(rng);
            pin_rt.boot_bad_attempts = 0;
            out[0] = CTAP2_OK;
            1
        }
        _ => {
            out[0] = CTAP2_ERR_INVALID_COMMAND;
            1
        }
    }
}

fn encode_get_info(out: &mut [u8]) -> usize {
    out[0] = CTAP2_OK;
    let pin_set = FIDO_PIN_SET.load(Ordering::Acquire);
    let phone_uv_avail =
        BLE_CONNECTED.load(Ordering::Acquire) && FIDO_BIOMETRIC_UV_ENABLED.load(Ordering::Acquire);
    let mut w = CborWriter::new(&mut out[1..]);
    let ok = (|| -> Result<(), ghost_proto::cbor::CborError> {
        w.write_map_header(5)?;

        // 0x01: versions
        w.write_uint(1)?;
        w.write_array_header(2)?;
        w.write_text("FIDO_2_0")?;
        w.write_text("U2F_V2")?;

        // 0x03: aaguid (16 bytes)
        w.write_uint(3)?;
        w.write_bytes(&AAGUID)?;

        // 0x04: options
        w.write_uint(4)?;
        w.write_map_header(if phone_uv_avail { 4 } else { 3 })?;
        w.write_text("rk")?;
        w.write_bool(true)?;
        w.write_text("up")?;
        w.write_bool(true)?;
        if phone_uv_avail {
            w.write_text("uv")?;
            w.write_bool(true)?;
        }
        w.write_text("clientPin")?;
        w.write_bool(pin_set)?;

        // 0x05: maxMsgSize
        w.write_uint(5)?;
        w.write_uint(1200)?;

        // 0x06: pinProtocols
        w.write_uint(6)?;
        w.write_array_header(1)?;
        w.write_uint(1)?;

        Ok(())
    })();
    if ok.is_err() {
        out[0] = ERR_MSG_TIMEOUT;
        return 1;
    }
    1 + w.len()
}

async fn handle_make_credential<'d>(
    reader: &mut HidReader<'d, Driver<'d>, 64>,
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    rng: &Rng,
    pin_rt: &mut ClientPinRuntime,
    cid: u32,
    params: &[u8],
    out: &mut [u8],
) -> usize {
    let mut client_data_hash = [0u8; 32];
    let mut has_cdh = false;
    let mut rp_id = HeaplessString::<64>::new();
    let mut user_name = HeaplessString::<64>::new();
    let mut user_id: Vec<u8, 64> = Vec::new();
    let mut es256_ok = false;
    let mut rk = false;
    let mut uv_requested = false;
    let mut pin_auth: Option<[u8; 16]> = None;
    let mut pin_protocol: Option<u64> = None;
    let mut exclude_ids: Vec<[u8; 48], 8> = Vec::new();

    let mut r = CborReader::new(params);
    let pairs = match r.read_map_header() {
        Ok(n) => n,
        Err(_) => {
            out[0] = CTAP2_ERR_INVALID_CBOR;
            return 1;
        }
    };

    for _ in 0..pairs {
        let key = match r.read_uint() {
            Ok(k) => k,
            Err(_) => {
                out[0] = CTAP2_ERR_INVALID_CBOR;
                return 1;
            }
        };
        match key {
            1 => match r.read_bytes() {
                Ok(b) if b.len() == 32 => {
                    client_data_hash.copy_from_slice(b);
                    has_cdh = true;
                }
                _ => {
                    out[0] = CTAP2_ERR_INVALID_CBOR;
                    return 1;
                }
            },
            2 => {
                // rp map: id, name
                let m = match r.read_map_header() {
                    Ok(m) => m,
                    Err(_) => {
                        out[0] = CTAP2_ERR_INVALID_CBOR;
                        return 1;
                    }
                };
                for _ in 0..m {
                    let k = match r.read_text() {
                        Ok(k) => k,
                        Err(_) => {
                            out[0] = CTAP2_ERR_INVALID_CBOR;
                            return 1;
                        }
                    };
                    if k == "id" {
                        if let Ok(v) = r.read_text() {
                            let _ = rp_id.push_str(truncate_utf8(v, 64));
                        }
                    } else {
                        let _ = r.skip_value();
                    }
                }
            }
            3 => {
                // user map: id, name, displayName
                let m = match r.read_map_header() {
                    Ok(m) => m,
                    Err(_) => {
                        out[0] = CTAP2_ERR_INVALID_CBOR;
                        return 1;
                    }
                };
                for _ in 0..m {
                    let k = match r.read_text() {
                        Ok(k) => k,
                        Err(_) => {
                            out[0] = CTAP2_ERR_INVALID_CBOR;
                            return 1;
                        }
                    };
                    match k {
                        "id" => {
                            if let Ok(b) = r.read_bytes() {
                                let take = b.len().min(32);
                                let _ = user_id.extend_from_slice(&b[..take]);
                            }
                        }
                        "name" | "displayName" => {
                            if let Ok(v) = r.read_text() {
                                if k == "name" || user_name.is_empty() {
                                    user_name.clear();
                                    let _ = user_name.push_str(truncate_utf8(v, 64));
                                }
                            }
                        }
                        _ => {
                            let _ = r.skip_value();
                        }
                    }
                }
            }
            4 => {
                // pubKeyCredParams: [{ "alg": -7, "type": "public-key" }, ...]
                let len = match r.read_array_header() {
                    Ok(l) => l,
                    Err(_) => {
                        out[0] = CTAP2_ERR_INVALID_CBOR;
                        return 1;
                    }
                };
                for _ in 0..len {
                    let m = match r.read_map_header() {
                        Ok(m) => m,
                        Err(_) => {
                            out[0] = CTAP2_ERR_INVALID_CBOR;
                            return 1;
                        }
                    };
                    for _ in 0..m {
                        if let Ok(k) = r.read_text() {
                            if k == "alg" {
                                if let Ok(alg) = r.read_int() {
                                    if alg == -7 {
                                        es256_ok = true;
                                    }
                                }
                            } else {
                                let _ = r.skip_value();
                            }
                        } else {
                            let _ = r.skip_value();
                        }
                    }
                }
            }
            5 => {
                // excludeList
                if let Ok(len) = r.read_array_header() {
                    for _ in 0..len {
                        if let Ok(id_bytes) = read_cred_descriptor_id(&mut r) {
                            if id_bytes.len() == 48 {
                                let mut arr = [0u8; 48];
                                arr.copy_from_slice(id_bytes);
                                let _ = exclude_ids.push(arr);
                            }
                        }
                    }
                } else {
                    let _ = r.skip_value();
                }
            }
            7 => {
                // options map
                if let Ok(m) = r.read_map_header() {
                    for _ in 0..m {
                        if let Ok(k) = r.read_text() {
                            match k {
                                "rk" => rk = r.read_bool().unwrap_or(false),
                                "uv" => uv_requested = r.read_bool().unwrap_or(false),
                                _ => {
                                    let _ = r.skip_value();
                                }
                            }
                        } else {
                            let _ = r.skip_value();
                        }
                    }
                } else {
                    let _ = r.skip_value();
                }
            }
            8 => match r.read_bytes() {
                Ok(b) if b.len() == 16 => {
                    let mut arr = [0u8; 16];
                    arr.copy_from_slice(b);
                    pin_auth = Some(arr);
                }
                _ => {
                    out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                    return 1;
                }
            },
            9 => {
                pin_protocol = r.read_uint().ok();
            }
            _ => {
                if r.skip_value().is_err() {
                    out[0] = CTAP2_ERR_INVALID_CBOR;
                    return 1;
                }
            }
        }
    }

    if !has_cdh || rp_id.is_empty() {
        out[0] = CTAP2_ERR_MISSING_PARAMETER;
        return 1;
    }
    if !es256_ok {
        out[0] = CTAP2_ERR_UNSUPPORTED_ALGORITHM;
        return 1;
    }

    let pin_set = FIDO_PIN_SET.load(Ordering::Acquire);
    let phone_uv_avail =
        BLE_CONNECTED.load(Ordering::Acquire) && FIDO_BIOMETRIC_UV_ENABLED.load(Ordering::Acquire);
    let pin_uv_ok = if let Some(ref pa) = pin_auth {
        if pin_protocol != Some(1) || !pin_set || !verify_hmac_left16(&pin_rt.pin_token, &client_data_hash, pa) {
            out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
            return 1;
        }
        true
    } else {
        false
    };

    if !pin_uv_ok {
        if uv_requested {
            if !phone_uv_avail {
                out[0] = if pin_set {
                    CTAP2_ERR_PIN_REQUIRED
                } else {
                    CTAP2_ERR_UNSUPPORTED_OPTION
                };
                return 1;
            }
        } else if pin_set && !phone_uv_avail {
            out[0] = CTAP2_ERR_PIN_REQUIRED;
            return 1;
        }
    }

    let rp_id_hash: [u8; 32] = Sha256::digest(rp_id.as_bytes()).into();

    let master_secret = {
        let mut guard = STORAGE.lock().await;
        let Some(ref mut ks) = *guard else {
            out[0] = CTAP2_ERR_INVALID_COMMAND;
            return 1;
        };
        let st = ks.load_or_init_fido_state(rng);
        st.master_secret
    };

    // Check excludeList before prompting
    for ex in &exclude_ids {
        if verify_cred_id(&master_secret, &rp_id_hash, ex) {
            if wait_for_up(
                reader,
                writer,
                cid,
                FidoAction::MakeCredential,
                rp_id.as_str(),
                user_name.as_str(),
                uv_requested && !pin_uv_ok,
            )
            .await
            .is_ok()
            {
                out[0] = CTAP2_ERR_CREDENTIAL_EXCLUDED;
                return 1;
            }
        }
    }

    let prompt_uv = match wait_for_up(
        reader,
        writer,
        cid,
        FidoAction::MakeCredential,
        rp_id.as_str(),
        user_name.as_str(),
        uv_requested && !pin_uv_ok,
    )
    .await
    {
        Ok(uv) => uv,
        Err(err) => {
            out[0] = err;
            return 1;
        }
    };
    let uv_verified = pin_uv_ok || prompt_uv;

    send_keepalive(writer, cid, 0x01).await; // Status 1 = PROCESSING

    let mut nonce = [0u8; 16];
    let signing_key = loop {
        rng.read(&mut nonce);
        if let Some(sk) = derive_p256_key(&master_secret, &rp_id_hash, &nonce) {
            break sk;
        }
    };

    let cred_id = make_cred_id(&master_secret, &rp_id_hash, &nonce);

    let sign_counter = {
        let mut guard = STORAGE.lock().await;
        let Some(ref mut ks) = *guard else {
            out[0] = CTAP2_ERR_INVALID_COMMAND;
            return 1;
        };
        if rk {
            let mut rec = ResidentCred {
                valid: true,
                rp_id_hash,
                cred_nonce: nonce,
                user_id_len: user_id.len().min(32) as u8,
                rp_id_len: rp_id.len().min(48) as u8,
                user_name_len: user_name.len().min(48) as u8,
                ..Default::default()
            };
            rec.user_id[..rec.user_id_len as usize]
                .copy_from_slice(&user_id[..rec.user_id_len as usize]);
            rec.rp_id[..rec.rp_id_len as usize]
                .copy_from_slice(&rp_id.as_bytes()[..rec.rp_id_len as usize]);
            rec.user_name[..rec.user_name_len as usize]
                .copy_from_slice(&user_name.as_bytes()[..rec.user_name_len as usize]);
            if !ks.upsert_resident_cred(&rec) {
                out[0] = CTAP2_ERR_KEY_STORE_FULL;
                return 1;
            }
        }
        ks.increment_fido_counter(rng)
    };

    // COSE P-256 public key
    let point = signing_key.verifying_key().to_encoded_point(false);
    let point_bytes = point.as_bytes(); // 0x04 || X(32) || Y(32)
    let mut cose_buf = [0u8; 80];
    let mut cw = CborWriter::new(&mut cose_buf);
    if (|| -> Result<(), ghost_proto::cbor::CborError> {
        cw.write_map_header(5)?;
        cw.write_int(1)?; // kty = EC2
        cw.write_int(2)?;
        cw.write_int(3)?; // alg = ES256 (-7)
        cw.write_int(-7)?;
        cw.write_int(-1)?; // crv = P-256 (1)
        cw.write_int(1)?;
        cw.write_int(-2)?; // x
        cw.write_bytes(&point_bytes[1..33])?;
        cw.write_int(-3)?; // y
        cw.write_bytes(&point_bytes[33..65])?;
        Ok(())
    })()
    .is_err()
    {
        out[0] = CTAP2_ERR_INVALID_CBOR;
        return 1;
    }
    let cose_len = cw.len();

    // authData = rpIdHash(32) | flags(0x41) | signCount(4 BE) | AAGUID(16) | credIdLen(2 BE) | credId(48) | cosePubKey
    let mut auth_data = [0u8; 256];
    let mut ad_len = 0usize;
    auth_data[ad_len..ad_len + 32].copy_from_slice(&rp_id_hash);
    ad_len += 32;
    auth_data[ad_len] = 0x41 | (if uv_verified { 0x04 } else { 0x00 }); // UP (0x01) | UV (0x04) | AT (0x40)
    ad_len += 1;
    auth_data[ad_len..ad_len + 4].copy_from_slice(&sign_counter.to_be_bytes());
    ad_len += 4;
    auth_data[ad_len..ad_len + 16].copy_from_slice(&AAGUID);
    ad_len += 16;
    auth_data[ad_len..ad_len + 2].copy_from_slice(&(cred_id.len() as u16).to_be_bytes());
    ad_len += 2;
    auth_data[ad_len..ad_len + cred_id.len()].copy_from_slice(&cred_id);
    ad_len += cred_id.len();
    auth_data[ad_len..ad_len + cose_len].copy_from_slice(&cose_buf[..cose_len]);
    ad_len += cose_len;

    // Sign authData || clientDataHash
    let mut to_sign = alloc::vec![0u8; ad_len + 32];
    to_sign[..ad_len].copy_from_slice(&auth_data[..ad_len]);
    to_sign[ad_len..].copy_from_slice(&client_data_hash);
    let sig: Signature = signing_key.sign(&to_sign);
    let der_sig = sig.to_der();

    out[0] = CTAP2_OK;
    let mut w = CborWriter::new(&mut out[1..]);
    if (|| -> Result<(), ghost_proto::cbor::CborError> {
        w.write_map_header(3)?;
        w.write_uint(1)?;
        w.write_text("packed")?;
        w.write_uint(2)?;
        w.write_bytes(&auth_data[..ad_len])?;
        w.write_uint(3)?;
        w.write_map_header(2)?;
        w.write_text("alg")?;
        w.write_int(-7)?;
        w.write_text("sig")?;
        w.write_bytes(der_sig.as_bytes())?;
        Ok(())
    })()
    .is_err()
    {
        out[0] = CTAP2_ERR_INVALID_CBOR;
        return 1;
    }

    1 + w.len()
}

async fn handle_get_assertion<'d>(
    reader: &mut HidReader<'d, Driver<'d>, 64>,
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    rng: &Rng,
    pin_rt: &mut ClientPinRuntime,
    cid: u32,
    params: &[u8],
    out: &mut [u8],
) -> usize {
    let mut rp_id = HeaplessString::<64>::new();
    let mut client_data_hash = [0u8; 32];
    let mut has_cdh = false;
    let mut up_required = true;
    let mut uv_requested = false;
    let mut pin_auth: Option<[u8; 16]> = None;
    let mut pin_protocol: Option<u64> = None;
    let mut allow_ids: Vec<[u8; 48], 8> = Vec::new();

    let mut r = CborReader::new(params);
    let pairs = match r.read_map_header() {
        Ok(n) => n,
        Err(_) => {
            out[0] = CTAP2_ERR_INVALID_CBOR;
            return 1;
        }
    };

    for _ in 0..pairs {
        let key = match r.read_uint() {
            Ok(k) => k,
            Err(_) => {
                out[0] = CTAP2_ERR_INVALID_CBOR;
                return 1;
            }
        };
        match key {
            1 => {
                if let Ok(v) = r.read_text() {
                    let _ = rp_id.push_str(truncate_utf8(v, 64));
                }
            }
            2 => match r.read_bytes() {
                Ok(b) if b.len() == 32 => {
                    client_data_hash.copy_from_slice(b);
                    has_cdh = true;
                }
                _ => {
                    out[0] = CTAP2_ERR_INVALID_CBOR;
                    return 1;
                }
            },
            3 => {
                // allowList
                if let Ok(len) = r.read_array_header() {
                    for _ in 0..len {
                        if let Ok(id_bytes) = read_cred_descriptor_id(&mut r) {
                            if id_bytes.len() == 48 {
                                let mut arr = [0u8; 48];
                                arr.copy_from_slice(id_bytes);
                                let _ = allow_ids.push(arr);
                            }
                        }
                    }
                } else {
                    let _ = r.skip_value();
                }
            }
            5 => {
                // options
                if let Ok(m) = r.read_map_header() {
                    for _ in 0..m {
                        if let Ok(k) = r.read_text() {
                            match k {
                                "up" => up_required = r.read_bool().unwrap_or(true),
                                "uv" => uv_requested = r.read_bool().unwrap_or(false),
                                _ => {
                                    let _ = r.skip_value();
                                }
                            }
                        } else {
                            let _ = r.skip_value();
                        }
                    }
                } else {
                    let _ = r.skip_value();
                }
            }
            6 => match r.read_bytes() {
                Ok(b) if b.len() == 16 => {
                    let mut arr = [0u8; 16];
                    arr.copy_from_slice(b);
                    pin_auth = Some(arr);
                }
                _ => {
                    out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                    return 1;
                }
            },
            7 => {
                pin_protocol = r.read_uint().ok();
            }
            _ => {
                if r.skip_value().is_err() {
                    out[0] = CTAP2_ERR_INVALID_CBOR;
                    return 1;
                }
            }
        }
    }

    if !has_cdh || rp_id.is_empty() {
        out[0] = CTAP2_ERR_MISSING_PARAMETER;
        return 1;
    }

    let pin_set = FIDO_PIN_SET.load(Ordering::Acquire);
    let phone_uv_avail =
        BLE_CONNECTED.load(Ordering::Acquire) && FIDO_BIOMETRIC_UV_ENABLED.load(Ordering::Acquire);
    let pin_uv_ok = if let Some(ref pa) = pin_auth {
        if pin_protocol != Some(1) || !pin_set || !verify_hmac_left16(&pin_rt.pin_token, &client_data_hash, pa) {
            out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
            return 1;
        }
        true
    } else {
        false
    };

    if uv_requested && !pin_uv_ok && !phone_uv_avail {
        out[0] = if pin_set {
            CTAP2_ERR_PIN_REQUIRED
        } else {
            CTAP2_ERR_UNSUPPORTED_OPTION
        };
        return 1;
    }

    let rp_id_hash: [u8; 32] = Sha256::digest(rp_id.as_bytes()).into();
    let (master_secret, resident_matches) = {
        let mut guard = STORAGE.lock().await;
        let Some(ref mut ks) = *guard else {
            out[0] = CTAP2_ERR_INVALID_COMMAND;
            return 1;
        };
        let st = ks.load_or_init_fido_state(rng);
        let res = ks.find_resident_creds_by_rp(&rp_id_hash);
        (st.master_secret, res)
    };

    let mut matched_cred_id: Option<[u8; 48]> = None;
    let mut matched_resident: Option<ResidentCred> = None;

    for candidate in &allow_ids {
        if verify_cred_id(&master_secret, &rp_id_hash, candidate) {
            matched_cred_id = Some(*candidate);
            break;
        }
    }
    if matched_cred_id.is_none() && allow_ids.is_empty() && !resident_matches.is_empty() {
        let res = resident_matches[0].clone();
        matched_cred_id = Some(make_cred_id(&master_secret, &rp_id_hash, &res.cred_nonce));
        matched_resident = Some(res);
    }

    let Some(cred_id) = matched_cred_id else {
        out[0] = CTAP2_ERR_NO_CREDENTIALS;
        return 1;
    };

    let mut prompt_uv = false;
    if up_required || (uv_requested && !pin_uv_ok) {
        let user_hint = matched_resident
            .as_ref()
            .and_then(|c| core::str::from_utf8(&c.user_name[..c.user_name_len as usize]).ok())
            .unwrap_or("");
        match wait_for_up(
            reader,
            writer,
            cid,
            FidoAction::GetAssertion,
            rp_id.as_str(),
            user_hint,
            uv_requested && !pin_uv_ok,
        )
        .await
        {
            Ok(uv) => prompt_uv = uv,
            Err(err) => {
                out[0] = err;
                return 1;
            }
        }
    }
    let uv_verified = pin_uv_ok || prompt_uv;
    let up_flag = up_required || (uv_requested && !pin_uv_ok);

    send_keepalive(writer, cid, 0x01).await;

    let mut nonce = [0u8; 16];
    nonce.copy_from_slice(&cred_id[..16]);
    let Some(signing_key) = derive_p256_key(&master_secret, &rp_id_hash, &nonce) else {
        out[0] = CTAP2_ERR_NO_CREDENTIALS;
        return 1;
    };

    let sign_counter = {
        let mut guard = STORAGE.lock().await;
        let Some(ref mut ks) = *guard else {
            out[0] = CTAP2_ERR_INVALID_COMMAND;
            return 1;
        };
        ks.increment_fido_counter(rng)
    };

    let mut auth_data = [0u8; 37];
    auth_data[0..32].copy_from_slice(&rp_id_hash);
    auth_data[32] = (if up_flag { 0x01 } else { 0x00 }) | (if uv_verified { 0x04 } else { 0x00 });
    auth_data[33..37].copy_from_slice(&sign_counter.to_be_bytes());

    let mut to_sign = [0u8; 69];
    to_sign[..37].copy_from_slice(&auth_data);
    to_sign[37..69].copy_from_slice(&client_data_hash);
    let sig: Signature = signing_key.sign(&to_sign);
    let der_sig = sig.to_der();

    out[0] = CTAP2_OK;
    let mut w = CborWriter::new(&mut out[1..]);
    let map_len = if matched_resident.is_some() { 4 } else { 3 };
    if (|| -> Result<(), ghost_proto::cbor::CborError> {
        w.write_map_header(map_len)?;
        w.write_uint(1)?;
        w.write_map_header(2)?;
        w.write_text("id")?;
        w.write_bytes(&cred_id)?;
        w.write_text("type")?;
        w.write_text("public-key")?;

        w.write_uint(2)?;
        w.write_bytes(&auth_data)?;

        w.write_uint(3)?;
        w.write_bytes(der_sig.as_bytes())?;

        if let Some(res) = &matched_resident {
            w.write_uint(4)?;
            let uname = core::str::from_utf8(&res.user_name[..res.user_name_len as usize])
                .unwrap_or("");
            if uname.is_empty() {
                w.write_map_header(1)?;
                w.write_text("id")?;
                w.write_bytes(&res.user_id[..res.user_id_len as usize])?;
            } else {
                w.write_map_header(2)?;
                w.write_text("id")?;
                w.write_bytes(&res.user_id[..res.user_id_len as usize])?;
                w.write_text("name")?;
                w.write_text(uname)?;
            }
        }
        Ok(())
    })()
    .is_err()
    {
        out[0] = CTAP2_ERR_INVALID_CBOR;
        return 1;
    }

    1 + w.len()
}

async fn handle_u2f_apdu<'d>(
    reader: &mut HidReader<'d, Driver<'d>, 64>,
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    rng: &Rng,
    cid: u32,
    apdu: &[u8],
    out: &mut [u8],
) -> usize {
    if apdu.len() < 4 {
        out[0..2].copy_from_slice(&[0x67, 0x00]); // SW_WRONG_LENGTH
        return 2;
    }
    let ins = apdu[1];
    match ins {
        0x03 => {
            // U2F_VERSION -> "U2F_V2" + 90 00
            out[0..6].copy_from_slice(b"U2F_V2");
            out[6..8].copy_from_slice(&[0x90, 0x00]);
            8
        }
        0x02 => {
            // U2F_AUTHENTICATE: Lc at offset 4.. (extended APDU: [00, 02, p1, 00, 00, Lc_hi, Lc_lo, ...])
            let (p1, body) = parse_apdu_body(apdu);
            if body.len() < 65 {
                out[0..2].copy_from_slice(&[0x67, 0x00]);
                return 2;
            }
            let challenge = &body[0..32];
            let app_param: [u8; 32] = body[32..64].try_into().unwrap_or([0u8; 32]);
            let kh_len = body[64] as usize;
            if kh_len != 48 || body.len() < 65 + kh_len {
                out[0..2].copy_from_slice(&[0x6A, 0x80]); // WRONG_DATA
                return 2;
            }
            let kh = &body[65..65 + 48];
            let master_secret = {
                let mut guard = STORAGE.lock().await;
                let Some(ref mut ks) = *guard else {
                    out[0..2].copy_from_slice(&[0x6F, 0x00]);
                    return 2;
                };
                ks.load_or_init_fido_state(rng).master_secret
            };
            if !verify_cred_id(&master_secret, &app_param, kh) {
                out[0..2].copy_from_slice(&[0x6A, 0x80]);
                return 2;
            }
            if p1 == 0x07 {
                // Check-only
                out[0..2].copy_from_slice(&[0x69, 0x85]); // CONDITIONS_NOT_SATISFIED = known key!
                return 2;
            }
            if wait_for_up(
                reader,
                writer,
                cid,
                FidoAction::GetAssertion,
                "U2F Login",
                "",
                false,
            )
            .await
            .is_err()
            {
                out[0..2].copy_from_slice(&[0x69, 0x85]);
                return 2;
            }
            let mut nonce = [0u8; 16];
            nonce.copy_from_slice(&kh[..16]);
            let Some(sk) = derive_p256_key(&master_secret, &app_param, &nonce) else {
                out[0..2].copy_from_slice(&[0x6F, 0x00]);
                return 2;
            };
            let cnt = {
                let mut guard = STORAGE.lock().await;
                let Some(ref mut ks) = *guard else {
                    out[0..2].copy_from_slice(&[0x6F, 0x00]);
                    return 2;
                };
                ks.increment_fido_counter(rng)
            };
            let mut msg = [0u8; 69];
            msg[0..32].copy_from_slice(&app_param);
            msg[32] = 0x01;
            msg[33..37].copy_from_slice(&cnt.to_be_bytes());
            msg[37..69].copy_from_slice(challenge);
            let sig: Signature = sk.sign(&msg);
            let der = sig.to_der();
            let der_b = der.as_bytes();
            out[0] = 0x01;
            out[1..5].copy_from_slice(&cnt.to_be_bytes());
            out[5..5 + der_b.len()].copy_from_slice(der_b);
            let end = 5 + der_b.len();
            out[end..end + 2].copy_from_slice(&[0x90, 0x00]);
            end + 2
        }
        _ => {
            out[0..2].copy_from_slice(&[0x6D, 0x00]); // INS_NOT_SUPPORTED
            2
        }
    }
}

fn parse_apdu_body(apdu: &[u8]) -> (u8, &[u8]) {
    let p1 = apdu[2];
    if apdu.len() >= 7 && apdu[4] == 0 {
        let len = u16::from_be_bytes([apdu[5], apdu[6]]) as usize;
        let end = (7 + len).min(apdu.len());
        (p1, &apdu[7..end])
    } else if apdu.len() >= 5 {
        let len = apdu[4] as usize;
        let end = (5 + len).min(apdu.len());
        (p1, &apdu[5..end])
    } else {
        (p1, &[])
    }
}

fn read_cred_descriptor_id<'a>(r: &mut CborReader<'a>) -> Result<&'a [u8], ()> {
    let m = r.read_map_header().map_err(|_| ())?;
    let mut found: Option<&'a [u8]> = None;
    for _ in 0..m {
        if let Ok(k) = r.read_text() {
            if k == "id" {
                found = r.read_bytes().ok();
            } else {
                let _ = r.skip_value();
            }
        } else {
            let _ = r.skip_value();
        }
    }
    found.ok_or(())
}

fn make_cred_id(master_secret: &[u8; 32], rp_id_hash: &[u8; 32], nonce: &[u8; 16]) -> [u8; 48] {
    let mut mac = <HmacSha256 as Mac>::new_from_slice(master_secret).expect("HMAC init");
    mac.update(b"GHOST-CRED-v1");
    mac.update(rp_id_hash);
    mac.update(nonce);
    let tag: [u8; 32] = mac.finalize().into_bytes().into();
    let mut out = [0u8; 48];
    out[..16].copy_from_slice(nonce);
    out[16..].copy_from_slice(&tag);
    out
}

fn verify_cred_id(master_secret: &[u8; 32], rp_id_hash: &[u8; 32], cred_id: &[u8]) -> bool {
    if cred_id.len() != 48 {
        return false;
    }
    let mut nonce = [0u8; 16];
    nonce.copy_from_slice(&cred_id[..16]);
    let expected = make_cred_id(master_secret, rp_id_hash, &nonce);
    let mut diff = 0u8;
    for i in 0..48 {
        diff |= expected[i] ^ cred_id[i];
    }
    diff == 0
}

fn derive_p256_key(
    master_secret: &[u8; 32],
    rp_id_hash: &[u8; 32],
    nonce: &[u8; 16],
) -> Option<SigningKey> {
    let hk = Hkdf::<Sha256>::new(Some(rp_id_hash), master_secret);
    let mut info = [0u8; 29];
    info[..13].copy_from_slice(b"GHOST-P256-v1");
    info[13..29].copy_from_slice(nonce);
    let mut okm = [0u8; 32];
    hk.expand(&info, &mut okm).ok()?;
    let res = SigningKey::from_bytes((&okm).into()).ok();
    okm.zeroize();
    res
}

async fn send_keepalive<'d>(
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    cid: u32,
    status: u8,
) {
    let mut pkt = [0u8; 64];
    pkt[0..4].copy_from_slice(&cid.to_be_bytes());
    pkt[4] = 0x80 | CTAPHID_KEEPALIVE;
    pkt[5] = 0x00;
    pkt[6] = 0x01;
    pkt[7] = status;
    let _ = writer.write(&pkt).await;
}

async fn send_ctaphid_error<'d>(
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    cid: u32,
    code: u8,
) {
    send_ctaphid_msg(writer, cid, CTAPHID_ERROR, &[code]).await;
}

async fn send_ctaphid_msg<'d>(
    writer: &mut HidWriter<'d, Driver<'d>, 64>,
    cid: u32,
    cmd: u8,
    data: &[u8],
) {
    let mut pkt = [0u8; 64];
    pkt[0..4].copy_from_slice(&cid.to_be_bytes());
    pkt[4] = 0x80 | (cmd & 0x7F);
    let total = data.len() as u16;
    pkt[5..7].copy_from_slice(&total.to_be_bytes());
    let first = data.len().min(57);
    pkt[7..7 + first].copy_from_slice(&data[..first]);
    if writer.write(&pkt).await.is_err() {
        return;
    }

    let mut offset = first;
    let mut seq = 0u8;
    while offset < data.len() {
        pkt.fill(0);
        pkt[0..4].copy_from_slice(&cid.to_be_bytes());
        pkt[4] = seq;
        seq = seq.wrapping_add(1);
        let chunk = (data.len() - offset).min(59);
        pkt[5..5 + chunk].copy_from_slice(&data[offset..offset + chunk]);
        offset += chunk;
        if writer.write(&pkt).await.is_err() {
            return;
        }
    }
}

fn truncate_utf8(s: &str, max_bytes: usize) -> &str {
    if s.len() <= max_bytes {
        return s;
    }
    let mut end = max_bytes;
    while end > 0 && !s.is_char_boundary(end) {
        end -= 1;
    }
    &s[..end]
}

async fn handle_client_pin(
    rng: &Rng,
    pin_rt: &mut ClientPinRuntime,
    params: &[u8],
    out: &mut [u8],
) -> usize {
    let mut pin_protocol: Option<u64> = None;
    let mut sub_cmd: Option<u64> = None;
    let mut peer_pk: Option<PublicKey> = None;
    let mut pin_auth: Option<[u8; 16]> = None;
    let mut new_pin_enc: Option<Vec<u8, 64>> = None;
    let mut pin_hash_enc: Option<[u8; 16]> = None;

    let mut r = CborReader::new(params);
    let pairs = match r.read_map_header() {
        Ok(n) => n,
        Err(_) => {
            out[0] = CTAP2_ERR_INVALID_CBOR;
            return 1;
        }
    };

    for _ in 0..pairs {
        let key = match r.read_uint() {
            Ok(k) => k,
            Err(_) => {
                out[0] = CTAP2_ERR_INVALID_CBOR;
                return 1;
            }
        };
        match key {
            1 => {
                pin_protocol = r.read_uint().ok();
            }
            2 => {
                sub_cmd = r.read_uint().ok();
            }
            3 => {
                peer_pk = parse_cose_p256_pubkey(&mut r);
                if peer_pk.is_none() {
                    out[0] = CTAP2_ERR_INVALID_PARAMETER;
                    return 1;
                }
            }
            4 => match r.read_bytes() {
                Ok(b) if b.len() == 16 => {
                    let mut arr = [0u8; 16];
                    arr.copy_from_slice(b);
                    pin_auth = Some(arr);
                }
                _ => {
                    out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                    return 1;
                }
            },
            5 => match r.read_bytes() {
                Ok(b) if !b.is_empty() && b.len() <= 64 && b.len() % 16 == 0 => {
                    let mut v = Vec::new();
                    let _ = v.extend_from_slice(b);
                    new_pin_enc = Some(v);
                }
                _ => {
                    out[0] = CTAP2_ERR_INVALID_PARAMETER;
                    return 1;
                }
            },
            6 => match r.read_bytes() {
                Ok(b) if b.len() == 16 => {
                    let mut arr = [0u8; 16];
                    arr.copy_from_slice(b);
                    pin_hash_enc = Some(arr);
                }
                _ => {
                    out[0] = CTAP2_ERR_INVALID_PARAMETER;
                    return 1;
                }
            },
            _ => {
                if r.skip_value().is_err() {
                    out[0] = CTAP2_ERR_INVALID_CBOR;
                    return 1;
                }
            }
        }
    }

    let Some(cmd) = sub_cmd else {
        out[0] = CTAP2_ERR_MISSING_PARAMETER;
        return 1;
    };
    if let Some(proto) = pin_protocol {
        if proto != 1 {
            out[0] = CTAP2_ERR_INVALID_PARAMETER;
            return 1;
        }
    } else if cmd != 0x01 {
        out[0] = CTAP2_ERR_MISSING_PARAMETER;
        return 1;
    }

    match cmd {
        0x01 => {
            // getRetries
            let retries = {
                let mut guard = STORAGE.lock().await;
                if let Some(ref mut ks) = *guard {
                    let mut st = ks.load_or_init_fido_state(rng);
                    let ret = st.pin_retries;
                    st.zeroize();
                    ret
                } else {
                    0
                }
            };
            out[0] = CTAP2_OK;
            let mut w = CborWriter::new(&mut out[1..]);
            if w.write_map_header(1).is_err()
                || w.write_uint(3).is_err()
                || w.write_uint(retries as u64).is_err()
            {
                out[0] = CTAP2_ERR_INVALID_CBOR;
                return 1;
            }
            1 + w.len()
        }
        0x02 => {
            // getKeyAgreement
            let sk = pin_rt.ensure_key(rng);
            let point = sk.public_key().to_encoded_point(false);
            let pb = point.as_bytes();
            out[0] = CTAP2_OK;
            let mut w = CborWriter::new(&mut out[1..]);
            let ok = (|| -> Result<(), ghost_proto::cbor::CborError> {
                w.write_map_header(1)?;
                w.write_uint(1)?;
                w.write_map_header(5)?;
                w.write_int(1)?;
                w.write_int(2)?; // EC2
                w.write_int(3)?;
                w.write_int(-25)?; // ECDH-ES + HKDF-256
                w.write_int(-1)?;
                w.write_int(1)?; // P-256
                w.write_int(-2)?;
                w.write_bytes(&pb[1..33])?;
                w.write_int(-3)?;
                w.write_bytes(&pb[33..65])?;
                Ok(())
            })();
            if ok.is_err() {
                out[0] = CTAP2_ERR_INVALID_CBOR;
                return 1;
            }
            1 + w.len()
        }
        0x03 => {
            // setPIN
            let (Some(pk), Some(pa), Some(mut enc_pin)) = (peer_pk, pin_auth, new_pin_enc) else {
                out[0] = CTAP2_ERR_MISSING_PARAMETER;
                return 1;
            };
            let Some(ref sk) = pin_rt.key_secret else {
                out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                return 1;
            };
            let shared_secret = compute_pin_shared_secret(sk, &pk);
            if !verify_hmac_left16(&shared_secret, &enc_pin, &pa) {
                out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                return 1;
            }

            let mut guard = STORAGE.lock().await;
            let Some(ref mut ks) = *guard else {
                out[0] = CTAP2_ERR_INVALID_COMMAND;
                return 1;
            };
            let mut st = ks.load_or_init_fido_state(rng);
            if st.pin_set {
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                return 1;
            }

            aes256_cbc_decrypt_zero_iv(&shared_secret, &mut enc_pin);
            let Some(pin_bytes) = parse_padded_pin(&enc_pin) else {
                enc_pin.zeroize();
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_POLICY_VIOLATION;
                return 1;
            };
            let pin_digest: [u8; 32] = Sha256::digest(pin_bytes).into();
            st.pin_hash.copy_from_slice(&pin_digest[..16]);
            st.pin_set = true;
            st.pin_retries = 8;
            let save_ok = ks.save_fido_state(&st).is_ok();
            let bio_uv = st.biometric_uv_enabled;
            st.zeroize();
            enc_pin.zeroize();

            if !save_ok {
                out[0] = CTAP2_ERR_INVALID_COMMAND;
                return 1;
            }
            sync_fido_runtime_flags(true, bio_uv);
            pin_rt.boot_bad_attempts = 0;
            out[0] = CTAP2_OK;
            1
        }
        0x04 => {
            // changePIN
            let (Some(pk), Some(pa), Some(mut enc_pin), Some(mut hash_enc)) =
                (peer_pk, pin_auth, new_pin_enc, pin_hash_enc)
            else {
                out[0] = CTAP2_ERR_MISSING_PARAMETER;
                return 1;
            };
            let Some(ref sk) = pin_rt.key_secret else {
                out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                return 1;
            };
            let shared_secret = compute_pin_shared_secret(sk, &pk);

            let mut auth_msg = Vec::<u8, 80>::new();
            let _ = auth_msg.extend_from_slice(&enc_pin);
            let _ = auth_msg.extend_from_slice(&hash_enc);
            if !verify_hmac_left16(&shared_secret, &auth_msg, &pa) {
                out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                return 1;
            }

            let mut guard = STORAGE.lock().await;
            let Some(ref mut ks) = *guard else {
                out[0] = CTAP2_ERR_INVALID_COMMAND;
                return 1;
            };
            let mut st = ks.load_or_init_fido_state(rng);
            if !st.pin_set {
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_NOT_SET;
                return 1;
            }
            if st.pin_retries == 0 {
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_BLOCKED;
                return 1;
            }
            if pin_rt.boot_bad_attempts >= 3 {
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_AUTH_BLOCKED;
                return 1;
            }

            aes256_cbc_decrypt_zero_iv(&shared_secret, &mut hash_enc);
            let match_ok = constant_time_eq_16(&hash_enc, &st.pin_hash);
            hash_enc.zeroize();
            if !match_ok {
                st.pin_retries = st.pin_retries.saturating_sub(1);
                let retries = st.pin_retries;
                let _ = ks.save_fido_state(&st);
                st.zeroize();
                enc_pin.zeroize();
                pin_rt.boot_bad_attempts = pin_rt.boot_bad_attempts.saturating_add(1);
                pin_rt.rotate_key(rng);
                out[0] = if retries == 0 {
                    CTAP2_ERR_PIN_BLOCKED
                } else if pin_rt.boot_bad_attempts >= 3 {
                    CTAP2_ERR_PIN_AUTH_BLOCKED
                } else {
                    CTAP2_ERR_PIN_INVALID
                };
                return 1;
            }

            aes256_cbc_decrypt_zero_iv(&shared_secret, &mut enc_pin);
            let Some(pin_bytes) = parse_padded_pin(&enc_pin) else {
                enc_pin.zeroize();
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_POLICY_VIOLATION;
                return 1;
            };
            let pin_digest: [u8; 32] = Sha256::digest(pin_bytes).into();
            st.pin_hash.copy_from_slice(&pin_digest[..16]);
            st.pin_retries = 8;
            let save_ok = ks.save_fido_state(&st).is_ok();
            st.zeroize();
            enc_pin.zeroize();

            if !save_ok {
                out[0] = CTAP2_ERR_INVALID_COMMAND;
                return 1;
            }
            pin_rt.boot_bad_attempts = 0;
            pin_rt.rotate_pin_token(rng);
            out[0] = CTAP2_OK;
            1
        }
        0x05 => {
            // getPINToken
            let (Some(pk), Some(mut hash_enc)) = (peer_pk, pin_hash_enc) else {
                out[0] = CTAP2_ERR_MISSING_PARAMETER;
                return 1;
            };
            let Some(ref sk) = pin_rt.key_secret else {
                out[0] = CTAP2_ERR_PIN_AUTH_INVALID;
                return 1;
            };
            let shared_secret = compute_pin_shared_secret(sk, &pk);

            let mut guard = STORAGE.lock().await;
            let Some(ref mut ks) = *guard else {
                out[0] = CTAP2_ERR_INVALID_COMMAND;
                return 1;
            };
            let mut st = ks.load_or_init_fido_state(rng);
            if !st.pin_set {
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_NOT_SET;
                return 1;
            }
            if st.pin_retries == 0 {
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_BLOCKED;
                return 1;
            }
            if pin_rt.boot_bad_attempts >= 3 {
                st.zeroize();
                out[0] = CTAP2_ERR_PIN_AUTH_BLOCKED;
                return 1;
            }

            aes256_cbc_decrypt_zero_iv(&shared_secret, &mut hash_enc);
            let match_ok = constant_time_eq_16(&hash_enc, &st.pin_hash);
            hash_enc.zeroize();
            if !match_ok {
                st.pin_retries = st.pin_retries.saturating_sub(1);
                let retries = st.pin_retries;
                let _ = ks.save_fido_state(&st);
                st.zeroize();
                pin_rt.boot_bad_attempts = pin_rt.boot_bad_attempts.saturating_add(1);
                pin_rt.rotate_key(rng);
                out[0] = if retries == 0 {
                    CTAP2_ERR_PIN_BLOCKED
                } else if pin_rt.boot_bad_attempts >= 3 {
                    CTAP2_ERR_PIN_AUTH_BLOCKED
                } else {
                    CTAP2_ERR_PIN_INVALID
                };
                return 1;
            }

            if st.pin_retries != 8 {
                st.pin_retries = 8;
                let _ = ks.save_fido_state(&st);
            }
            st.zeroize();
            pin_rt.boot_bad_attempts = 0;

            let mut enc_token = pin_rt.pin_token;
            aes256_cbc_encrypt_zero_iv(&shared_secret, &mut enc_token);
            out[0] = CTAP2_OK;
            let mut w = CborWriter::new(&mut out[1..]);
            if w.write_map_header(1).is_err()
                || w.write_uint(2).is_err()
                || w.write_bytes(&enc_token).is_err()
            {
                out[0] = CTAP2_ERR_INVALID_CBOR;
                return 1;
            }
            1 + w.len()
        }
        _ => {
            out[0] = CTAP2_ERR_INVALID_PARAMETER;
            1
        }
    }
}

fn parse_cose_p256_pubkey(r: &mut CborReader<'_>) -> Option<PublicKey> {
    let pairs = r.read_map_header().ok()?;
    let mut kty: Option<i64> = None;
    let mut crv: Option<i64> = None;
    let mut x: Option<[u8; 32]> = None;
    let mut y: Option<[u8; 32]> = None;

    for _ in 0..pairs {
        let key = r.read_int().ok()?;
        match key {
            1 => kty = r.read_int().ok(),
            -1 => crv = r.read_int().ok(),
            -2 => {
                let b = r.read_bytes().ok()?;
                if b.len() != 32 {
                    return None;
                }
                let mut arr = [0u8; 32];
                arr.copy_from_slice(b);
                x = Some(arr);
            }
            -3 => {
                let b = r.read_bytes().ok()?;
                if b.len() != 32 {
                    return None;
                }
                let mut arr = [0u8; 32];
                arr.copy_from_slice(b);
                y = Some(arr);
            }
            _ => {
                r.skip_value().ok()?;
            }
        }
    }

    if kty != Some(2) || crv != Some(1) {
        return None;
    }
    let (Some(xb), Some(yb)) = (x, y) else {
        return None;
    };
    let mut sec1 = [0u8; 65];
    sec1[0] = 0x04;
    sec1[1..33].copy_from_slice(&xb);
    sec1[33..65].copy_from_slice(&yb);
    PublicKey::from_sec1_bytes(&sec1).ok()
}

fn compute_pin_shared_secret(sk: &SecretKey, peer_pk: &PublicKey) -> [u8; 32] {
    let shared = diffie_hellman(sk.to_nonzero_scalar(), peer_pk.as_affine());
    Sha256::digest(shared.raw_secret_bytes().as_slice()).into()
}

fn verify_hmac_left16(key: &[u8], msg: &[u8], expected_16: &[u8; 16]) -> bool {
    let Ok(mut mac) = <HmacSha256 as Mac>::new_from_slice(key) else {
        return false;
    };
    mac.update(msg);
    let tag: [u8; 32] = mac.finalize().into_bytes().into();
    let mut left = [0u8; 16];
    left.copy_from_slice(&tag[..16]);
    constant_time_eq_16(&left, expected_16)
}

fn constant_time_eq_16(a: &[u8; 16], b: &[u8; 16]) -> bool {
    let mut diff = 0u8;
    for i in 0..16 {
        diff |= a[i] ^ b[i];
    }
    diff == 0
}

fn aes256_cbc_encrypt_zero_iv(key: &[u8; 32], buf: &mut [u8]) {
    let cipher = Aes256::new(key.into());
    let mut prev = [0u8; 16];
    for chunk in buf.chunks_exact_mut(16) {
        let mut block = [0u8; 16];
        for i in 0..16 {
            block[i] = chunk[i] ^ prev[i];
        }
        cipher.encrypt_block((&mut block).into());
        chunk.copy_from_slice(&block);
        prev = block;
    }
}

fn aes256_cbc_decrypt_zero_iv(key: &[u8; 32], buf: &mut [u8]) {
    let cipher = Aes256::new(key.into());
    let mut prev = [0u8; 16];
    for chunk in buf.chunks_exact_mut(16) {
        let mut ct = [0u8; 16];
        ct.copy_from_slice(chunk);
        let mut block = ct;
        cipher.decrypt_block((&mut block).into());
        for i in 0..16 {
            chunk[i] = block[i] ^ prev[i];
        }
        prev = ct;
    }
}

fn parse_padded_pin(padded: &[u8]) -> Option<&[u8]> {
    let len = padded.iter().position(|&b| b == 0).unwrap_or(padded.len());
    if !(4..=63).contains(&len) {
        return None;
    }
    if padded[len..].iter().any(|&b| b != 0) {
        return None;
    }
    core::str::from_utf8(&padded[..len]).ok()?;
    Some(&padded[..len])
}
