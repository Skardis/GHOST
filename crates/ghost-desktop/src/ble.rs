use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{bail, Context, Result};
use btleplug::api::{
    Central, CentralEvent, CharPropFlags, Characteristic, Manager as _, Peripheral as _,
    ScanFilter, WriteType,
};
use btleplug::platform::{Adapter, Manager, Peripheral};
use futures::StreamExt;
use ghost_proto::{
    command::{
        decode_response, encode_consumer_key, encode_delete_paired_device,
        encode_list_paired_devices, encode_mouse_report, encode_set_led_config,
        encode_set_usb_identity, encode_type_keystrokes, AckResponse, AckStatus, FidoDecision,
        Keystroke, LedConfig, LedMode, MouseReport, Response, UsbIdentityConfig, UsbProfile,
        CMD_ABORT, CMD_FIDO_DELETE_CRED, CMD_FIDO_EXPORT_STATE, CMD_FIDO_IMPORT_CRED,
        CMD_FIDO_IMPORT_STATE, CMD_FIDO_LIST_INFO, CMD_FIDO_LIST_SLOTS, CMD_FIDO_READ_CRED,
        CMD_FIDO_RESPONSE, CMD_FIDO_SET_PIN, CMD_FIDO_SET_UV_CONFIG, CMD_GET_LED_CONFIG,
        CMD_GET_USB_IDENTITY, CMD_OTA_ABORT, CMD_OTA_BEGIN, CMD_OTA_CHUNK, CMD_OTA_FINISH,
        CMD_OTA_INFO, CMD_PING, CMD_RESET_DONGLE, MAX_KEYSTROKES, RSP_FIDO_CRED, RSP_FIDO_SLOTS,
        RSP_FIDO_STATE, RSP_PAIRED_DEVICES,
    },
    crypto::{
        MSG_AUTH_RESULT, MSG_PAIR_COMPLETE, MSG_PAIR_REPLY, MSG_SERVER_DATA, MSG_SERVER_HELLO,
    },
    framing::{encode_chunks, ChunkReassembler, FLAG_START, MAX_MSG_LEN},
    session::{ClientSession, AUTH_STATUS_OK, PAIR_STATUS_OK},
    RX_CHAR_UUID_STR, SERVICE_UUID_STR, TX_CHAR_UUID_STR,
};
use rand::RngCore;
use tokio::sync::{mpsc, Mutex};
use uuid::Uuid;
use zeroize::Zeroize;

use crate::models::{
    DiscoveredDevice, DonglePairedSlot, FidoBackupStateModel, FidoInfoModel, FidoPromptEvent,
    FidoResidentCredModel, LedConfigModel, OtaInfoModel, UsbIdentityModel,
};

#[derive(Debug, Clone)]
pub enum BleEvent {
    Disconnected(String),
    FidoPrompt(FidoPromptEvent),
    Discovered(Vec<DiscoveredDevice>),
    KnownSeen(String),
}

struct ConnectedSession {
    device_id: String,
    device_name: String,
    peripheral: Peripheral,
    rx_char: Characteristic,
    session: Mutex<ClientSession>,
    cmd_lock: Mutex<()>,
    handshake_rx: Mutex<mpsc::UnboundedReceiver<Vec<u8>>>,
    data_rx: Mutex<mpsc::UnboundedReceiver<Vec<u8>>>,
    notif_task: tokio::task::JoinHandle<()>,
}

impl Drop for ConnectedSession {
    fn drop(&mut self) {
        self.notif_task.abort();
    }
}

pub struct BleManager {
    adapter: Option<Adapter>,
    connections: Mutex<HashMap<String, Arc<ConnectedSession>>>,
    events_tx: mpsc::UnboundedSender<BleEvent>,
    scan_lock: Mutex<()>,
}

impl BleManager {
    pub async fn new(events_tx: mpsc::UnboundedSender<BleEvent>) -> Self {
        let adapter = match Manager::new().await {
            Ok(mgr) => mgr.adapters().await.ok().and_then(|mut v| v.drain(..).next()),
            Err(_) => None,
        };
        Self {
            adapter,
            connections: Mutex::new(HashMap::new()),
            events_tx,
            scan_lock: Mutex::new(()),
        }
    }

    pub fn has_adapter(&self) -> bool {
        self.adapter.is_some()
    }

    async fn require_adapter(&self) -> Result<&Adapter> {
        self.adapter
            .as_ref()
            .context("No Bluetooth Low Energy adapter found on this PC")
    }

    pub async fn start_adapter_event_watcher(self: &Arc<Self>, paired_ids: Arc<Mutex<Vec<String>>>) {
        let Some(adapter) = &self.adapter else {
            return;
        };
        let Ok(mut events) = adapter.events().await else {
            return;
        };
        let this = Arc::clone(self);
        tokio::spawn(async move {
            while let Some(ev) = events.next().await {
                match ev {
                    CentralEvent::DeviceDisconnected(pid) => {
                        let id = pid.to_string();
                        this.remove_connection(&id).await;
                        let _ = this.events_tx.send(BleEvent::Disconnected(id));
                    }
                    CentralEvent::DeviceDiscovered(pid)
                    | CentralEvent::DeviceUpdated(pid) => {
                        let id = pid.to_string();
                        let guard = paired_ids.lock().await;
                        if guard.iter().any(|x| x == &id) {
                            let _ = this.events_tx.send(BleEvent::KnownSeen(id));
                        }
                    }
                    _ => {}
                }
            }
        });
    }

    pub async fn scan(&self, duration: Duration) -> Result<Vec<DiscoveredDevice>> {
        let _guard = self.scan_lock.lock().await;
        let adapter = self.require_adapter().await?;
        let svc_uuid = Uuid::parse_str(SERVICE_UUID_STR)?;

        adapter
            .start_scan(ScanFilter {
                services: vec![svc_uuid],
            })
            .await
            .context("Failed to start BLE scan")?;

        tokio::time::sleep(duration).await;
        let _ = adapter.stop_scan().await;

        let list = self.collect_discovered(adapter, svc_uuid).await;
        let _ = self.events_tx.send(BleEvent::Discovered(list.clone()));
        Ok(list)
    }

    async fn collect_discovered(&self, adapter: &Adapter, svc_uuid: Uuid) -> Vec<DiscoveredDevice> {
        let Ok(peripherals) = adapter.peripherals().await else {
            return Vec::new();
        };
        let mut out = Vec::new();
        for p in peripherals {
            let Ok(Some(props)) = p.properties().await else {
                continue;
            };
            let has_svc = props.services.iter().any(|s| *s == svc_uuid);
            let mfg_name = props.manufacturer_data.get(&0xFFFF).and_then(|mfg| {
                if mfg.len() >= 4 && mfg[0] == 0x47 && mfg[1] == 0x48 {
                    Some(format!("GHOST-{:02X}{:02X}", mfg[2], mfg[3]))
                } else {
                    None
                }
            });
            if !has_svc && mfg_name.is_none() {
                continue;
            }
            let name = mfg_name
                .or(props.local_name)
                .unwrap_or_else(|| p.id().to_string());
            out.push(DiscoveredDevice {
                id: p.id().to_string(),
                name,
                rssi: props.rssi,
            });
        }
        out
    }

    async fn find_peripheral(&self, device_id: &str) -> Result<Peripheral> {
        let adapter = self.require_adapter().await?;
        let peripherals = adapter.peripherals().await?;
        for p in peripherals {
            if p.id().to_string() == device_id || p.address().to_string() == device_id {
                return Ok(p);
            }
        }
        // Brief targeted scan if peripheral isn't in OS cache yet (e.g. after app start).
        let svc_uuid = Uuid::parse_str(SERVICE_UUID_STR)?;
        if let Ok(_lock) = self.scan_lock.try_lock() {
            let _ = adapter
                .start_scan(ScanFilter {
                    services: vec![svc_uuid],
                })
                .await;
            tokio::time::sleep(Duration::from_millis(1800)).await;
            let _ = adapter.stop_scan().await;
        }
        let peripherals = adapter.peripherals().await?;
        for p in peripherals {
            if p.id().to_string() == device_id || p.address().to_string() == device_id {
                return Ok(p);
            }
        }
        bail!("GHOST Dongle ({device_id}) is not advertising nearby")
    }

    async fn open_raw_session(
        &self,
        device_id: &str,
        fallback_name: &str,
    ) -> Result<Arc<ConnectedSession>> {
        let p = self.find_peripheral(device_id).await?;
        if !p.is_connected().await.unwrap_or(false) {
            p.connect_with_timeout(Duration::from_secs(12))
                .await
                .context("BLE connect failed")?;
        }
        p.discover_services_with_timeout(Duration::from_secs(10))
            .await
            .context("BLE service discovery failed")?;

        let svc_uuid = Uuid::parse_str(SERVICE_UUID_STR)?;
        let rx_uuid = Uuid::parse_str(RX_CHAR_UUID_STR)?;
        let tx_uuid = Uuid::parse_str(TX_CHAR_UUID_STR)?;

        let chars = p.characteristics();
        let rx_char = chars
            .iter()
            .find(|c| c.uuid == rx_uuid && c.service_uuid == svc_uuid)
            .cloned()
            .context("GHOST RX characteristic missing")?;
        let tx_char = chars
            .iter()
            .find(|c| c.uuid == tx_uuid && c.service_uuid == svc_uuid)
            .cloned()
            .context("GHOST TX characteristic missing")?;

        p.subscribe(&tx_char)
            .await
            .context("Failed to subscribe to GHOST notifications")?;
        let mut notif_stream = p.notifications().await?;

        let device_name = p
            .properties()
            .await
            .ok()
            .flatten()
            .and_then(|pr| pr.local_name)
            .unwrap_or_else(|| fallback_name.to_string());

        let (hs_tx, hs_rx) = mpsc::unbounded_channel();
        let (data_tx, data_rx) = mpsc::unbounded_channel();
        let events_tx = self.events_tx.clone();
        let dev_id = device_id.to_string();
        let dev_name = device_name.clone();

        let notif_task = tokio::spawn(async move {
            let mut reassembler = ChunkReassembler::new();
            while let Some(notif) = notif_stream.next().await {
                if notif.uuid != tx_uuid || notif.value.is_empty() {
                    continue;
                }
                if (notif.value[0] & FLAG_START) != 0 {
                    reassembler.reset();
                }
                match reassembler.feed(&notif.value) {
                    Ok(Some(len)) => {
                        let msg = reassembler.message(len).to_vec();
                        reassembler.reset();
                        if msg.is_empty() {
                            continue;
                        }
                        match msg[0] {
                            MSG_SERVER_DATA => {
                                let _ = data_tx.send(msg);
                            }
                            MSG_SERVER_HELLO | MSG_AUTH_RESULT | MSG_PAIR_REPLY
                            | MSG_PAIR_COMPLETE => {
                                let _ = hs_tx.send(msg);
                            }
                            _ => {}
                        }
                    }
                    Ok(None) => {}
                    Err(_) => reassembler.reset(),
                }
            }
            let _ = events_tx.send(BleEvent::Disconnected(dev_id));
            let _ = dev_name;
        });

        Ok(Arc::new(ConnectedSession {
            device_id: device_id.to_string(),
            device_name,
            peripheral: p,
            rx_char,
            session: Mutex::new(ClientSession::new()),
            cmd_lock: Mutex::new(()),
            handshake_rx: Mutex::new(hs_rx),
            data_rx: Mutex::new(data_rx),
            notif_task,
        }))
    }

    async fn send_framed(conn: &ConnectedSession, msg: &[u8]) -> Result<()> {
        let mtu = conn.peripheral.mtu();
        let max_chunk = if mtu > 23 {
            (mtu as usize - 3).clamp(20, 244)
        } else {
            20
        };
        let write_type = if conn
            .rx_char
            .properties
            .contains(CharPropFlags::WRITE_WITHOUT_RESPONSE)
        {
            WriteType::WithoutResponse
        } else {
            WriteType::WithResponse
        };

        let mut chunks: Vec<Vec<u8>> = Vec::new();
        encode_chunks::<(), _>(msg, max_chunk, |c| {
            chunks.push(c.to_vec());
            Ok(())
        })
        .map_err(|e| anyhow::anyhow!("BLE framing error: {e:?}"))?;

        for chunk in chunks {
            conn.peripheral
                .write(&conn.rx_char, &chunk, write_type)
                .await
                .context("BLE write failed")?;
        }
        Ok(())
    }

    async fn authenticate_session(conn: &ConnectedSession, psk: &[u8; 32]) -> Result<()> {
        let mut c_sk = [0u8; 32];
        let mut c_nonce = [0u8; 16];
        rand::rngs::OsRng.fill_bytes(&mut c_sk);
        rand::rngs::OsRng.fill_bytes(&mut c_nonce);

        let client_hello = ClientSession::build_client_hello_v2(&c_sk, &c_nonce, psk);
        {
            let mut hs = conn.handshake_rx.lock().await;
            while hs.try_recv().is_ok() {}
        }
        Self::send_framed(conn, &client_hello).await?;

        let server_hello = tokio::time::timeout(Duration::from_secs(10), async {
            let mut hs = conn.handshake_rx.lock().await;
            hs.recv().await
        })
        .await
        .context("Timed out waiting for ServerHello")?
        .context("BLE disconnected during authentication")?;

        let client_auth = {
            let mut sess = conn.session.lock().await;
            sess.process_server_hello(&c_sk, &c_nonce, psk, &server_hello)
                .map_err(|e| anyhow::anyhow!("Authentication error: {e:?}"))?
        };
        c_sk.zeroize();

        Self::send_framed(conn, &client_auth).await?;

        let auth_result = tokio::time::timeout(Duration::from_secs(10), async {
            let mut hs = conn.handshake_rx.lock().await;
            hs.recv().await
        })
        .await
        .context("Timed out waiting for AuthResult")?
        .context("BLE disconnected before AuthResult")?;

        if auth_result.len() != 2
            || auth_result[0] != MSG_AUTH_RESULT
            || auth_result[1] != AUTH_STATUS_OK
        {
            bail!("GHOST Dongle rejected authentication");
        }
        Ok(())
    }

    pub async fn pair_device<F>(
        &self,
        device_id: &str,
        device_name: &str,
        on_sas: F,
    ) -> Result<[u8; 32]>
    where
        F: FnOnce(String),
    {
        self.remove_connection(device_id).await;
        let conn = self.open_raw_session(device_id, device_name).await?;

        let mut phone_sk = [0u8; 32];
        rand::rngs::OsRng.fill_bytes(&mut phone_sk);
        let pair_hello = ClientSession::build_pair_hello(&phone_sk);
        Self::send_framed(&conn, &pair_hello).await?;

        let reply = tokio::time::timeout(Duration::from_secs(10), async {
            let mut hs = conn.handshake_rx.lock().await;
            hs.recv().await
        })
        .await
        .context("Timed out waiting for PairReply")?
        .context("BLE disconnected during pairing")?;

        if reply.len() == 2 && reply[0] == MSG_PAIR_COMPLETE && reply[1] != PAIR_STATUS_OK {
            phone_sk.zeroize();
            bail!("GHOST Dongle rejected pairing (hold BOOT for 3s to enter pairing mode)");
        }

        let (sas_code, psk) = ClientSession::process_pair_reply(&phone_sk, &reply)
            .map_err(|e| anyhow::anyhow!("Invalid PairReply: {e:?}"))?;
        phone_sk.zeroize();

        on_sas(format!("{sas_code:06}"));

        let complete = tokio::time::timeout(Duration::from_secs(65), async {
            let mut hs = conn.handshake_rx.lock().await;
            hs.recv().await
        })
        .await
        .context("Pairing timed out waiting for BOOT confirmation")?
        .context("BLE disconnected before PairComplete")?;

        if complete.len() != 2
            || complete[0] != MSG_PAIR_COMPLETE
            || complete[1] != PAIR_STATUS_OK
        {
            bail!("Pairing cancelled or rejected on GHOST Dongle");
        }

        let psk_bytes = psk.0;
        Self::authenticate_session(&conn, &psk_bytes).await?;
        self.connections
            .lock()
            .await
            .insert(device_id.to_string(), Arc::clone(&conn));
        Ok(psk_bytes)
    }

    pub async fn connect_and_auth(
        &self,
        device_id: &str,
        display_name: &str,
        psk: &[u8; 32],
    ) -> Result<AckResponse> {
        if let Some(existing) = self.connections.lock().await.get(device_id).cloned() {
            if let Ok(ack) = self.ping_conn(&existing).await {
                return Ok(ack);
            }
            self.remove_connection(device_id).await;
        }

        let conn = self.open_raw_session(device_id, display_name).await?;
        if let Err(e) = Self::authenticate_session(&conn, psk).await {
            let _ = conn.peripheral.disconnect().await;
            return Err(e);
        }
        self.connections
            .lock()
            .await
            .insert(device_id.to_string(), Arc::clone(&conn));
        self.ping_conn(&conn).await
    }

    pub async fn disconnect(&self, device_id: &str) {
        if let Some(conn) = self.connections.lock().await.remove(device_id) {
            let _ = conn.peripheral.disconnect().await;
        }
    }

    async fn remove_connection(&self, device_id: &str) {
        self.connections.lock().await.remove(device_id);
    }

    async fn get_conn(&self, device_id: &str) -> Result<Arc<ConnectedSession>> {
        self.connections
            .lock()
            .await
            .get(device_id)
            .cloned()
            .context("GHOST Dongle is not connected")
    }

    async fn send_encrypted_raw(
        &self,
        conn: &ConnectedSession,
        plain_cmd: &[u8],
        timeout: Duration,
    ) -> Result<Vec<u8>> {
        let _cmd_guard = conn.cmd_lock.lock().await;

        // Drain any stale frames before issuing request, routing unsolicited FidoPrompts.
        {
            let mut rx = conn.data_rx.lock().await;
            while let Ok(frame) = rx.try_recv() {
                let mut plain_buf = [0u8; MAX_MSG_LEN];
                let len = {
                    let mut sess = conn.session.lock().await;
                    sess.decrypt_server_data(&frame, &mut plain_buf).ok()
                };
                if let Some(n) = len {
                    let _ = self.maybe_forward_fido_prompt(conn, &plain_buf[..n]);
                }
            }
        }

        let mut frame_buf = [0u8; MAX_MSG_LEN];
        let frame_len = {
            let mut sess = conn.session.lock().await;
            sess.encrypt_client_data(plain_cmd, &mut frame_buf)
                .map_err(|e| anyhow::anyhow!("Encrypt failed: {e:?}"))?
        };
        Self::send_framed(conn, &frame_buf[..frame_len]).await?;
        frame_buf[..frame_len].zeroize();

        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            let rem = deadline.saturating_duration_since(tokio::time::Instant::now());
            if rem.is_zero() {
                bail!("GHOST command timed out");
            }
            let frame = tokio::time::timeout(rem, async {
                let mut rx = conn.data_rx.lock().await;
                rx.recv().await
            })
            .await
            .context("GHOST command timed out")?
            .context("BLE disconnected while awaiting response")?;

            let mut plain_buf = [0u8; MAX_MSG_LEN];
            let n = {
                let mut sess = conn.session.lock().await;
                sess.decrypt_server_data(&frame, &mut plain_buf)
                    .map_err(|e| anyhow::anyhow!("Decrypt failed: {e:?}"))?
            };
            let plain = plain_buf[..n].to_vec();
            if self.maybe_forward_fido_prompt(conn, &plain) {
                continue;
            }
            return Ok(plain);
        }
    }

    fn maybe_forward_fido_prompt(&self, conn: &ConnectedSession, plain: &[u8]) -> bool {
        if let Ok(Response::FidoPrompt(p)) = decode_response(plain) {
            let _ = self.events_tx.send(BleEvent::FidoPrompt(FidoPromptEvent {
                device_id: conn.device_id.clone(),
                device_name: conn.device_name.clone(),
                action: p.action as u8,
                rp_id: p.rp_id.to_string(),
                user_name: p.user_name.to_string(),
                uv_required: p.uv_required,
            }));
            true
        } else {
            false
        }
    }

    /// Background check for unsolicited FIDO2 prompts on idle connections.
    pub async fn poll_unsolicited_prompts(&self) {
        let conns: Vec<Arc<ConnectedSession>> =
            self.connections.lock().await.values().cloned().collect();
        for conn in conns {
            let Ok(_guard) = conn.cmd_lock.try_lock() else {
                continue;
            };
            let Ok(mut rx) = conn.data_rx.try_lock() else {
                continue;
            };
            while let Ok(frame) = rx.try_recv() {
                let mut plain_buf = [0u8; MAX_MSG_LEN];
                let len = {
                    let mut sess = conn.session.lock().await;
                    sess.decrypt_server_data(&frame, &mut plain_buf).ok()
                };
                if let Some(n) = len {
                    let _ = self.maybe_forward_fido_prompt(&conn, &plain_buf[..n]);
                }
            }
        }
    }

    async fn send_encrypted_ack(
        &self,
        conn: &ConnectedSession,
        plain_cmd: &[u8],
        timeout: Duration,
    ) -> Result<AckResponse> {
        let rsp = self.send_encrypted_raw(conn, plain_cmd, timeout).await?;
        match decode_response(&rsp) {
            Ok(Response::Ack(ack)) => Ok(ack),
            Ok(Response::Error(code)) => bail!("Dongle returned error 0x{code:02X}"),
            _ => bail!("Unexpected response from dongle"),
        }
    }

    async fn ping_conn(&self, conn: &ConnectedSession) -> Result<AckResponse> {
        self.send_encrypted_ack(conn, &[CMD_PING], Duration::from_secs(6))
            .await
    }

    pub async fn ping(&self, device_id: &str) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        self.ping_conn(&conn).await
    }

    pub async fn abort_typing(&self, device_id: &str) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        self.send_encrypted_ack(&conn, &[CMD_ABORT], Duration::from_secs(6))
            .await
    }

    pub async fn send_keystrokes(
        &self,
        device_id: &str,
        keystrokes: &[(u8, u8)],
        delay_ms: u8,
    ) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        if keystrokes.len() > MAX_KEYSTROKES {
            bail!("Text exceeds {MAX_KEYSTROKES} keystrokes");
        }
        let pairs: Vec<Keystroke> = keystrokes
            .iter()
            .map(|&(modifier, keycode)| Keystroke { modifier, keycode })
            .collect();
        let mut buf: heapless::Vec<u8, { 4 + MAX_KEYSTROKES * 2 }> = heapless::Vec::new();
        encode_type_keystrokes(delay_ms.clamp(2, 50), &pairs, &mut buf)
            .map_err(|e| anyhow::anyhow!("Encode keystrokes failed: {e:?}"))?;
        let res = self
            .send_encrypted_ack(&conn, &buf, Duration::from_secs(12))
            .await;
        buf.zeroize();
        res
    }

    pub async fn get_led_config(&self, device_id: &str) -> Result<LedConfigModel> {
        let conn = self.get_conn(device_id).await?;
        let rsp = self
            .send_encrypted_raw(&conn, &[CMD_GET_LED_CONFIG], Duration::from_secs(8))
            .await?;
        match decode_response(&rsp) {
            Ok(Response::LedConfig(cfg)) => Ok(LedConfigModel {
                mode: cfg.mode as u8,
                brightness: cfg.brightness,
                colors: cfg.colors,
            }),
            _ => bail!("Unexpected LED config response"),
        }
    }

    pub async fn set_led_config(&self, device_id: &str, cfg: LedConfigModel) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        let proto_cfg = LedConfig {
            mode: LedMode::from_u8(cfg.mode).unwrap_or(LedMode::Normal),
            brightness: cfg.brightness.clamp(5, 100),
            colors: cfg.colors,
        };
        let buf = encode_set_led_config(&proto_cfg);
        self.send_encrypted_ack(&conn, &buf, Duration::from_secs(8))
            .await
    }

    pub async fn get_fido_info(&self, device_id: &str) -> Result<FidoInfoModel> {
        let conn = self.get_conn(device_id).await?;
        let rsp = self
            .send_encrypted_raw(&conn, &[CMD_FIDO_LIST_INFO], Duration::from_secs(8))
            .await?;
        match decode_response(&rsp) {
            Ok(Response::FidoInfo(info)) => Ok(FidoInfoModel {
                resident_count: info.resident_count,
                max_resident: info.max_resident,
                sign_counter: info.sign_counter,
                pin_set: info.pin_set,
                pin_retries: info.pin_retries,
                biometric_uv_enabled: info.biometric_uv_enabled,
            }),
            _ => bail!("Unexpected FidoInfo response"),
        }
    }

    pub async fn list_fido_creds(&self, device_id: &str) -> Result<Vec<FidoResidentCredModel>> {
        let conn = self.get_conn(device_id).await?;
        let slots_rsp = self
            .send_encrypted_raw(&conn, &[CMD_FIDO_LIST_SLOTS], Duration::from_secs(8))
            .await?;
        if slots_rsp.len() < 3 || slots_rsp[0] != RSP_FIDO_SLOTS {
            bail!("Unexpected FIDO slots response");
        }
        let count = (slots_rsp[2] as usize).min(slots_rsp.len() - 3);
        let occupied = &slots_rsp[3..3 + count];

        let mut creds = Vec::with_capacity(occupied.len());
        for &slot in occupied {
            let rsp = self
                .send_encrypted_raw(&conn, &[CMD_FIDO_READ_CRED, slot], Duration::from_secs(8))
                .await?;
            if rsp.len() < 3 || rsp[0] != RSP_FIDO_CRED || rsp[2] == 0 {
                continue;
            }
            if rsp.len() < 54 {
                continue;
            }
            let mut rp_id_hash = [0u8; 32];
            rp_id_hash.copy_from_slice(&rsp[3..35]);
            let mut cred_nonce = [0u8; 16];
            cred_nonce.copy_from_slice(&rsp[35..51]);
            let mut pos = 51usize;
            let u_len = rsp[pos] as usize;
            pos += 1;
            if pos + u_len + 1 > rsp.len() {
                continue;
            }
            let user_id = rsp[pos..pos + u_len].to_vec();
            pos += u_len;
            let r_len = rsp[pos] as usize;
            pos += 1;
            if pos + r_len + 1 > rsp.len() {
                continue;
            }
            let rp_id = String::from_utf8_lossy(&rsp[pos..pos + r_len]).to_string();
            pos += r_len;
            let n_len = rsp[pos] as usize;
            pos += 1;
            if pos + n_len > rsp.len() {
                continue;
            }
            let user_name = String::from_utf8_lossy(&rsp[pos..pos + n_len]).to_string();

            creds.push(FidoResidentCredModel {
                slot: rsp[1],
                rp_id_hash,
                cred_nonce,
                user_id,
                rp_id,
                user_name,
            });
        }
        Ok(creds)
    }

    pub async fn delete_fido_cred(&self, device_id: &str, slot: u8) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        self.send_encrypted_ack(&conn, &[CMD_FIDO_DELETE_CRED, slot], Duration::from_secs(8))
            .await
    }

    pub async fn export_fido_state(&self, device_id: &str) -> Result<FidoBackupStateModel> {
        let conn = self.get_conn(device_id).await?;
        let rsp = self
            .send_encrypted_raw(&conn, &[CMD_FIDO_EXPORT_STATE], Duration::from_secs(8))
            .await?;
        if rsp.len() != 37 || rsp[0] != RSP_FIDO_STATE {
            bail!("Unexpected FIDO export state response");
        }
        let mut master_secret = [0u8; 32];
        master_secret.copy_from_slice(&rsp[1..33]);
        let sign_counter = u32::from_le_bytes([rsp[33], rsp[34], rsp[35], rsp[36]]);
        Ok(FidoBackupStateModel {
            master_secret,
            sign_counter,
        })
    }

    pub async fn import_fido_backup(
        &self,
        device_id: &str,
        state: &FidoBackupStateModel,
        creds: &[FidoResidentCredModel],
        clear_existing: bool,
    ) -> Result<()> {
        let conn = self.get_conn(device_id).await?;
        let mut plain = [0u8; 38];
        plain[0] = CMD_FIDO_IMPORT_STATE;
        plain[1..33].copy_from_slice(&state.master_secret);
        plain[33..37].copy_from_slice(&state.sign_counter.to_le_bytes());
        plain[37] = if clear_existing { 1 } else { 0 };
        let ack = self
            .send_encrypted_ack(&conn, &plain, Duration::from_secs(10))
            .await?;
        plain.zeroize();
        if ack.status != AckStatus::Ok {
            bail!("Failed to import FIDO state ({:?})", ack.status);
        }

        for cred in creds {
            let rp = truncate_utf8(&cred.rp_id, 48);
            let name = truncate_utf8(&cred.user_name, 48);
            let u_len = cred.user_id.len().min(32);
            let mut cmd = Vec::with_capacity(1 + 32 + 16 + 1 + u_len + 1 + rp.len() + 1 + name.len());
            cmd.push(CMD_FIDO_IMPORT_CRED);
            cmd.extend_from_slice(&cred.rp_id_hash);
            cmd.extend_from_slice(&cred.cred_nonce);
            cmd.push(u_len as u8);
            cmd.extend_from_slice(&cred.user_id[..u_len]);
            cmd.push(rp.len() as u8);
            cmd.extend_from_slice(rp);
            cmd.push(name.len() as u8);
            cmd.extend_from_slice(name);
            let c_ack = self
                .send_encrypted_ack(&conn, &cmd, Duration::from_secs(10))
                .await?;
            if c_ack.status != AckStatus::Ok {
                bail!("Failed to import passkey {} ({:?})", cred.rp_id, c_ack.status);
            }
        }
        Ok(())
    }

    pub async fn set_fido_pin(&self, device_id: &str, pin: &str) -> Result<AckResponse> {
        let pin_bytes = pin.as_bytes();
        if !pin_bytes.is_empty() && (pin_bytes.len() < 4 || pin_bytes.len() > 63) {
            bail!("PIN must be empty (to clear) or 4-63 characters");
        }
        let conn = self.get_conn(device_id).await?;
        let mut cmd = Vec::with_capacity(2 + pin_bytes.len());
        cmd.push(CMD_FIDO_SET_PIN);
        cmd.push(pin_bytes.len() as u8);
        cmd.extend_from_slice(pin_bytes);
        let res = self
            .send_encrypted_ack(&conn, &cmd, Duration::from_secs(8))
            .await;
        cmd.zeroize();
        res
    }

    pub async fn set_fido_uv(&self, device_id: &str, enabled: bool) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        self.send_encrypted_ack(
            &conn,
            &[CMD_FIDO_SET_UV_CONFIG, if enabled { 1 } else { 0 }],
            Duration::from_secs(8),
        )
        .await
    }

    pub async fn respond_fido_prompt(
        &self,
        device_id: &str,
        decision: FidoDecision,
    ) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        self.send_encrypted_ack(
            &conn,
            &[CMD_FIDO_RESPONSE, decision as u8],
            Duration::from_secs(8),
        )
        .await
    }

    pub async fn get_ota_info(&self, device_id: &str) -> Result<OtaInfoModel> {
        let conn = self.get_conn(device_id).await?;
        let rsp = self
            .send_encrypted_raw(&conn, &[CMD_OTA_INFO], Duration::from_secs(8))
            .await?;
        match decode_response(&rsp) {
            Ok(Response::OtaInfo(info)) => Ok(OtaInfoModel {
                ota_supported: info.ota_supported,
                active_slot: info.active_slot,
                board_id: info.board_id,
                max_slot_size: info.max_slot_size,
                fw_major: info.fw_major,
                fw_minor: info.fw_minor,
            }),
            _ => bail!("Unexpected OtaInfo response"),
        }
    }

    pub async fn upload_firmware_ota<F>(
        &self,
        device_id: &str,
        image_bytes: &[u8],
        mut on_progress: F,
    ) -> Result<()>
    where
        F: FnMut(u64, u64),
    {
        use sha2::{Digest, Sha256};
        if image_bytes.len() < 4096 || image_bytes[0] != 0xE9 {
            bail!("Invalid ESP32-S3 firmware binary (missing 0xE9 magic header)");
        }
        let conn = self.get_conn(device_id).await?;
        let digest: [u8; 32] = Sha256::digest(image_bytes).into();

        let mut begin = [0u8; 37];
        begin[0] = CMD_OTA_BEGIN;
        begin[1..5].copy_from_slice(&(image_bytes.len() as u32).to_le_bytes());
        begin[5..37].copy_from_slice(&digest);

        let b_ack = self
            .send_encrypted_ack(&conn, &begin, Duration::from_secs(20))
            .await?;
        if b_ack.status != AckStatus::Ok {
            bail!("Dongle rejected OTA start ({:?})", b_ack.status);
        }

        let mut offset = 0usize;
        while offset < image_bytes.len() {
            let end = (offset + 512).min(image_bytes.len());
            let mut cmd = Vec::with_capacity(5 + (end - offset));
            cmd.push(CMD_OTA_CHUNK);
            cmd.extend_from_slice(&(offset as u32).to_le_bytes());
            cmd.extend_from_slice(&image_bytes[offset..end]);
            match self
                .send_encrypted_ack(&conn, &cmd, Duration::from_secs(20))
                .await
            {
                Ok(ack) if ack.status == AckStatus::Ok => {
                    offset = end;
                    on_progress(offset as u64, image_bytes.len() as u64);
                }
                Ok(ack) => {
                    let _ = self
                        .send_encrypted_ack(&conn, &[CMD_OTA_ABORT], Duration::from_secs(5))
                        .await;
                    bail!("OTA chunk rejected at {offset} ({:?})", ack.status);
                }
                Err(e) => {
                    let _ = self
                        .send_encrypted_ack(&conn, &[CMD_OTA_ABORT], Duration::from_secs(5))
                        .await;
                    return Err(e);
                }
            }
        }

        let f_ack = self
            .send_encrypted_ack(&conn, &[CMD_OTA_FINISH], Duration::from_secs(30))
            .await?;
        if f_ack.status != AckStatus::Ok {
            bail!("OTA verification failed ({:?})", f_ack.status);
        }
        Ok(())
    }

    pub async fn reset_dongle(&self, device_id: &str, flags: u8) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        self.send_encrypted_ack(&conn, &[CMD_RESET_DONGLE, flags], Duration::from_secs(10))
            .await
    }

    pub async fn send_consumer_key(&self, device_id: &str, usage_id: u16) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        let payload = encode_consumer_key(usage_id);
        self.send_encrypted_ack(&conn, &payload, Duration::from_secs(5))
            .await
    }

    pub async fn send_mouse_report(&self, device_id: &str, report: MouseReport) -> Result<()> {
        let conn = self.get_conn(device_id).await?;
        let payload = encode_mouse_report(&report);
        let msg = {
            let mut sess = conn.session.lock().await;
            let mut buf = [0u8; MAX_MSG_LEN];
            let n = sess
                .encrypt_client_data(&payload, &mut buf)
                .map_err(|e| anyhow::anyhow!("Encrypt mouse report failed: {e:?}"))?;
            buf[..n].to_vec()
        };
        Self::send_framed(&conn, &msg).await
    }

    pub async fn list_paired_devices(
        &self,
        device_id: &str,
    ) -> Result<(u8, [u8; 8], Vec<DonglePairedSlot>)> {
        let conn = self.get_conn(device_id).await?;
        let mut offset = 0u8;
        let mut max_slots = 60u8;
        let mut current_key_id = [0u8; 8];
        let mut out = Vec::new();
        loop {
            let req = encode_list_paired_devices(offset);
            let raw = self
                .send_encrypted_raw(&conn, &req, Duration::from_secs(8))
                .await?;
            if raw.len() < 13 || raw[0] != RSP_PAIRED_DEVICES {
                bail!("Unexpected paired devices response");
            }
            let total = raw[1];
            max_slots = raw[2].max(max_slots);
            current_key_id.copy_from_slice(&raw[4..12]);
            let count = raw[12] as usize;
            let mut pos = 13usize;
            for _ in 0..count {
                if pos + 9 > raw.len() {
                    break;
                }
                let mut kid = [0u8; 8];
                kid.copy_from_slice(&raw[pos..pos + 8]);
                pos += 8;
                let nlen = raw[pos] as usize;
                pos += 1;
                if pos + nlen > raw.len() {
                    break;
                }
                let name = String::from_utf8_lossy(&raw[pos..pos + nlen]).to_string();
                pos += nlen;
                out.push(DonglePairedSlot { key_id: kid, name });
            }
            if count == 0 || out.len() >= total as usize {
                break;
            }
            offset = out.len().min(u8::MAX as usize) as u8;
        }
        Ok((max_slots, current_key_id, out))
    }

    pub async fn delete_paired_device(
        &self,
        device_id: &str,
        key_id: [u8; 8],
    ) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        let req = encode_delete_paired_device(&key_id);
        self.send_encrypted_ack(&conn, &req, Duration::from_secs(8))
            .await
    }

    pub async fn get_usb_identity(&self, device_id: &str) -> Result<UsbIdentityModel> {
        let conn = self.get_conn(device_id).await?;
        let raw = self
            .send_encrypted_raw(&conn, &[CMD_GET_USB_IDENTITY], Duration::from_secs(8))
            .await?;
        match decode_response(&raw) {
            Ok(Response::UsbIdentity(cfg)) => Ok(UsbIdentityModel {
                stealth: cfg.profile == UsbProfile::StealthKeyboard,
                hide_fido_in_stealth: cfg.hide_fido_in_stealth,
            }),
            _ => bail!("Unexpected USB identity response"),
        }
    }

    pub async fn set_usb_identity(
        &self,
        device_id: &str,
        cfg: UsbIdentityModel,
    ) -> Result<AckResponse> {
        let conn = self.get_conn(device_id).await?;
        let req = encode_set_usb_identity(&UsbIdentityConfig {
            profile: if cfg.stealth {
                UsbProfile::StealthKeyboard
            } else {
                UsbProfile::Normal
            },
            hide_fido_in_stealth: cfg.hide_fido_in_stealth,
        });
        self.send_encrypted_ack(&conn, &req, Duration::from_secs(8))
            .await
    }
}

fn truncate_utf8(s: &str, max_bytes: usize) -> &[u8] {
    let bytes = s.as_bytes();
    if bytes.len() <= max_bytes {
        return bytes;
    }
    let mut end = max_bytes;
    while !s.is_char_boundary(end) {
        end -= 1;
    }
    &bytes[..end]
}
