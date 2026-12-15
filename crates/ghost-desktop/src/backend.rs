use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

use anyhow::Result;
use ghost_proto::command::{AckStatus, FidoDecision, RESET_FLAG_PAIRING};
use tokio::sync::{mpsc, Mutex};
use zeroize::Zeroize;

use crate::bitwarden::BitwardenClient;
use crate::ble::{BleEvent, BleManager};
use crate::fido_backup;
use crate::keymap::{encode_preset, encode_text, layout_by_id};
use crate::models::{
    DesktopSettings, DesktopSnapshot, DongleRuntimeState, LedConfigModel, MacroPreset,
    OtaProgress, PairedDevice, PairingPrompt,
};
use crate::ota;
use crate::storage::AppStorage;

#[derive(Debug, Clone)]
pub enum BackendCmd {
    ScanBle,
    PairDevice {
        device_id: String,
        device_name: String,
    },
    ConnectDevice(String),
    DisconnectDevice(String),
    RenameDevice {
        device_id: String,
        alias: Option<String>,
    },
    ForgetDevice(String),
    ToggleTarget(String),
    SelectAllTargets,
    TypeText {
        text: String,
        layout_id: String,
        press_enter: bool,
    },
    RunPreset(String),
    AbortTyping,
    SavePreset(MacroPreset),
    DeletePreset(String),
    UpdateSettings(DesktopSettings),
    VaultLogin {
        server_url: String,
        email: String,
        password: String,
        allow_self_signed: bool,
        two_factor: Option<String>,
    },
    VaultSync,
    VaultLock,
    RefreshFido(Option<String>),
    DeleteFidoCred {
        device_id: String,
        slot: u8,
    },
    SetFidoPin {
        device_id: String,
        pin: String,
    },
    SetFidoUv {
        device_id: String,
        enabled: bool,
    },
    RespondFidoPrompt {
        device_id: String,
        decision: FidoDecision,
    },
    ExportFidoBackup {
        device_id: String,
        passphrase: String,
        path: PathBuf,
    },
    ImportFidoBackup {
        device_id: String,
        passphrase: String,
        path: PathBuf,
        clear_existing: bool,
    },
    RefreshLed(Option<String>),
    SaveLedConfig {
        device_id: String,
        config: LedConfigModel,
    },
    CheckLatestRelease {
        force: bool,
    },
    CheckDesktopUpdate {
        force: bool,
    },
    ApplyDesktopUpdate,
    UpdateGithubSource {
        repo: String,
        is_private: bool,
        token: Option<String>,
        clear_token: bool,
    },
    RefreshOtaInfo(Option<String>),
    DownloadAndInstallOta(String),
    FlashLocalOta {
        device_id: String,
        path: PathBuf,
    },
    ResetDongle {
        device_id: String,
        flags: u8,
    },
    TriggerAutoConnect,
    ClearError,
}

#[derive(Clone)]
pub struct BackendHandle {
    pub snapshot: Arc<RwLock<DesktopSnapshot>>,
    tx: mpsc::UnboundedSender<BackendCmd>,
}

impl BackendHandle {
    pub fn send(&self, cmd: BackendCmd) {
        let _ = self.tx.send(cmd);
    }

    pub fn read(&self) -> DesktopSnapshot {
        self.snapshot.read().unwrap().clone()
    }

    pub fn version(&self) -> u64 {
        self.snapshot.read().unwrap().version
    }
}

pub fn spawn_backend(
    hotkey_registered: bool,
    hotkey_note: Option<String>,
) -> BackendHandle {
    let storage = AppStorage::open().expect("Failed to open GHOST data directory");
    let settings = storage.load_settings();
    let paired_devices = storage.load_paired_devices();
    let presets = storage.load_presets();
    let has_github_token = storage.load_github_token().is_some();

    let mut initial = DesktopSnapshot::default();
    initial.settings = settings;
    initial.has_github_token = has_github_token;
    initial.selected_target_ids = paired_devices.first().map(|d| vec![d.id.clone()]).unwrap_or_default();
    initial.paired_devices = paired_devices;
    initial.presets = presets;
    initial.hotkey_registered = hotkey_registered;
    initial.hotkey_note = hotkey_note;
    initial.version = 1;

    let snapshot = Arc::new(RwLock::new(initial));
    let (tx, rx) = mpsc::unbounded_channel();

    let snapshot_bg = Arc::clone(&snapshot);
    let tx_bg = tx.clone();

    std::thread::spawn(move || {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .build()
            .expect("Tokio runtime failed");
        rt.block_on(run_backend_loop(storage, snapshot_bg, tx_bg, rx));
    });

    BackendHandle { snapshot, tx }
}

fn mutate<F>(snapshot: &Arc<RwLock<DesktopSnapshot>>, f: F)
where
    F: FnOnce(&mut DesktopSnapshot),
{
    let mut guard = snapshot.write().unwrap();
    f(&mut guard);
    guard.version = guard.version.wrapping_add(1);
}

async fn run_backend_loop(
    storage: AppStorage,
    snapshot: Arc<RwLock<DesktopSnapshot>>,
    self_tx: mpsc::UnboundedSender<BackendCmd>,
    mut rx: mpsc::UnboundedReceiver<BackendCmd>,
) {
    let (ble_ev_tx, mut ble_ev_rx) = mpsc::unbounded_channel::<BleEvent>();
    let ble = Arc::new(BleManager::new(ble_ev_tx).await);
    let vault = Arc::new(Mutex::new(BitwardenClient::new()));
    let paired_ids_shared = Arc::new(Mutex::new(
        storage
            .load_paired_devices()
            .into_iter()
            .map(|d| d.id)
            .collect::<Vec<_>>(),
    ));
    ble.start_adapter_event_watcher(Arc::clone(&paired_ids_shared))
        .await;

    let manually_disconnected = Arc::new(Mutex::new(HashSet::<String>::new()));
    let retry_after = Arc::new(Mutex::new(HashMap::<String, Instant>::new()));

    if !ble.has_adapter() {
        mutate(&snapshot, |s| {
            s.error_message = Some("No Bluetooth LE adapter detected on this machine".into());
        });
    }

    // Startup: check GitHub releases if enabled and warm up auto-connect.
    {
        let auto_check = snapshot.read().unwrap().settings.auto_check_updates;
        if auto_check {
            let _ = self_tx.send(BackendCmd::CheckLatestRelease { force: false });
            let _ = self_tx.send(BackendCmd::CheckDesktopUpdate { force: false });
        }
        let _ = self_tx.send(BackendCmd::TriggerAutoConnect);
    }

    let mut prompt_poll = tokio::time::interval(Duration::from_millis(250));
    let mut autoconnect_tick = tokio::time::interval(Duration::from_secs(10));

    loop {
        tokio::select! {
            _ = prompt_poll.tick() => {
                ble.poll_unsolicited_prompts().await;
            }
            _ = autoconnect_tick.tick() => {
                // Fallback periodic check for OS adapters that don't emit DeviceDiscovered events reliably.
                let _ = self_tx.send(BackendCmd::TriggerAutoConnect);
            }
            Some(ev) = ble_ev_rx.recv() => {
                match ev {
                    BleEvent::Disconnected(id) => {
                        mutate(&snapshot, |s| {
                            s.runtime_states.insert(id.clone(), DongleRuntimeState::default());
                            s.status_message = "Dongle disconnected".into();
                        });
                    }
                    BleEvent::FidoPrompt(evt) => {
                        mutate(&snapshot, |s| {
                            if evt.action == 4 {
                                s.fido_prompt = None;
                            } else {
                                s.fido_prompt = Some(evt);
                            }
                        });
                    }
                    BleEvent::Discovered(list) => {
                        mutate(&snapshot, |s| {
                            s.discovered_devices = list;
                        });
                    }
                    BleEvent::KnownSeen(id) => {
                        let manual = manually_disconnected.lock().await.contains(&id);
                        let cooling = retry_after
                            .lock()
                            .await
                            .get(&id)
                            .map(|t| Instant::now() < *t)
                            .unwrap_or(false);
                        let is_ready = {
                            let s = snapshot.read().unwrap();
                            s.runtime_states
                                .get(&id)
                                .map(|st| st.authenticated || st.connecting)
                                .unwrap_or(false)
                        };
                        if !manual && !cooling && !is_ready {
                            let _ = self_tx.send(BackendCmd::ConnectDevice(id));
                        }
                    }
                }
            }
            Some(cmd) = rx.recv() => {
                handle_cmd(
                    cmd,
                    &storage,
                    &snapshot,
                    &ble,
                    &vault,
                    &paired_ids_shared,
                    &manually_disconnected,
                    &retry_after,
                    &self_tx,
                ).await;
            }
        }
    }
}

#[allow(clippy::too_many_arguments)]
async fn handle_cmd(
    cmd: BackendCmd,
    storage: &AppStorage,
    snapshot: &Arc<RwLock<DesktopSnapshot>>,
    ble: &Arc<BleManager>,
    vault: &Arc<Mutex<BitwardenClient>>,
    paired_ids_shared: &Arc<Mutex<Vec<String>>>,
    manually_disconnected: &Arc<Mutex<HashSet<String>>>,
    retry_after: &Arc<Mutex<HashMap<String, Instant>>>,
    self_tx: &mpsc::UnboundedSender<BackendCmd>,
) {
    match cmd {
        BackendCmd::ClearError => {
            mutate(snapshot, |s| s.error_message = None);
        }
        BackendCmd::ScanBle => {
            mutate(snapshot, |s| {
                s.scanning = true;
                s.error_message = None;
            });
            match ble.scan(Duration::from_secs(5)).await {
                Ok(list) => mutate(snapshot, |s| {
                    s.discovered_devices = list;
                    s.scanning = false;
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.scanning = false;
                    s.error_message = Some(format!("BLE scan error: {e}"));
                }),
            }
        }
        BackendCmd::PairDevice {
            device_id,
            device_name,
        } => {
            manually_disconnected.lock().await.remove(&device_id);
            retry_after.lock().await.remove(&device_id);
            let snap_sas = Arc::clone(snapshot);
            let id_sas = device_id.clone();
            let name_sas = device_name.clone();
            let res = ble
                .pair_device(&device_id, &device_name, move |sas| {
                    mutate(&snap_sas, |s| {
                        s.active_pairing = Some(PairingPrompt {
                            device_id: id_sas,
                            device_name: name_sas,
                            sas_code: sas,
                        });
                    });
                })
                .await;

            mutate(snapshot, |s| s.active_pairing = None);
            match res {
                Ok(mut psk) => {
                    if let Err(e) = storage.save_psk(&device_id, &psk) {
                        psk.zeroize();
                        mutate(snapshot, |s| s.error_message = Some(e.to_string()));
                        return;
                    }
                    psk.zeroize();

                    let mut list = storage.load_paired_devices();
                    if let Some(existing) = list.iter_mut().find(|d| d.id == device_id) {
                        existing.ble_name = device_name.clone();
                    } else {
                        list.push(PairedDevice {
                            id: device_id.clone(),
                            ble_name: device_name.clone(),
                            alias: None,
                        });
                    }
                    let _ = storage.save_paired_devices(&list);
                    *paired_ids_shared.lock().await = list.iter().map(|d| d.id.clone()).collect();

                    let ack = ble.ping(&device_id).await.ok();
                    mutate(snapshot, |s| {
                        s.paired_devices = list;
                        if !s.selected_target_ids.contains(&device_id) {
                            s.selected_target_ids.push(device_id.clone());
                        }
                        s.runtime_states.insert(
                            device_id.clone(),
                            DongleRuntimeState {
                                connected: true,
                                authenticated: true,
                                usb_ready: ack.map(|a| a.usb_ready).unwrap_or(false),
                                connecting: false,
                                fw_major: ack.map(|a| a.fw_major).unwrap_or(1),
                                fw_minor: ack.map(|a| a.fw_minor).unwrap_or(8),
                            },
                        );
                        s.status_message = format!("Paired & connected to {device_name}");
                    });
                    let _ = self_tx.send(BackendCmd::RefreshOtaInfo(Some(device_id.clone())));
                    let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id.clone())));
                    let _ = self_tx.send(BackendCmd::RefreshLed(Some(device_id)));
                }
                Err(e) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("Pairing failed: {e}"));
                }),
            }
        }
        BackendCmd::ConnectDevice(device_id) => {
            manually_disconnected.lock().await.remove(&device_id);
            let already_connecting = snapshot
                .read()
                .unwrap()
                .runtime_states
                .get(&device_id)
                .map(|st| st.connecting || st.authenticated)
                .unwrap_or(false);
            if already_connecting {
                return;
            }
            let Some(mut psk) = storage.load_psk(&device_id) else {
                mutate(snapshot, |s| {
                    s.error_message = Some("No pairing key stored for this dongle".into());
                });
                return;
            };
            let disp = snapshot
                .read()
                .unwrap()
                .paired_devices
                .iter()
                .find(|d| d.id == device_id)
                .map(|d| d.display_name().to_string())
                .unwrap_or_else(|| device_id.clone());

            mutate(snapshot, |s| {
                s.runtime_states.insert(
                    device_id.clone(),
                    DongleRuntimeState {
                        connecting: true,
                        ..Default::default()
                    },
                );
            });

            let res = ble.connect_and_auth(&device_id, &disp, &psk).await;
            psk.zeroize();
            match res {
                Ok(ack) => {
                    retry_after.lock().await.remove(&device_id);
                    mutate(snapshot, |s| {
                        s.runtime_states.insert(
                            device_id.clone(),
                            DongleRuntimeState {
                                connected: true,
                                authenticated: true,
                                usb_ready: ack.usb_ready,
                                connecting: false,
                                fw_major: ack.fw_major,
                                fw_minor: ack.fw_minor,
                            },
                        );
                        if !s.selected_target_ids.contains(&device_id) {
                            s.selected_target_ids.push(device_id.clone());
                        }
                        s.status_message = format!(
                            "Connected to {disp} (FW v{}.{}, USB {})",
                            ack.fw_major,
                            ack.fw_minor,
                            if ack.usb_ready { "Ready" } else { "Not ready" }
                        );
                    });
                    let _ = self_tx.send(BackendCmd::RefreshOtaInfo(Some(device_id.clone())));
                    let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id.clone())));
                    let _ = self_tx.send(BackendCmd::RefreshLed(Some(device_id)));
                }
                Err(e) => {
                    retry_after
                        .lock()
                        .await
                        .insert(device_id.clone(), Instant::now() + Duration::from_secs(12));
                    mutate(snapshot, |s| {
                        s.runtime_states
                            .insert(device_id.clone(), DongleRuntimeState::default());
                        s.status_message = format!("Connect skipped/failed ({disp}): {e}");
                    });
                }
            }
        }
        BackendCmd::DisconnectDevice(device_id) => {
            manually_disconnected.lock().await.insert(device_id.clone());
            ble.disconnect(&device_id).await;
            mutate(snapshot, |s| {
                s.runtime_states
                    .insert(device_id.clone(), DongleRuntimeState::default());
                s.status_message = "Disconnected".into();
            });
        }
        BackendCmd::RenameDevice { device_id, alias } => {
            let mut list = storage.load_paired_devices();
            for d in &mut list {
                if d.id == device_id {
                    d.alias = alias.clone().filter(|a| !a.trim().is_empty());
                }
            }
            let _ = storage.save_paired_devices(&list);
            mutate(snapshot, |s| s.paired_devices = list);
        }
        BackendCmd::ForgetDevice(device_id) => {
            ble.disconnect(&device_id).await;
            storage.delete_psk(&device_id);
            let mut list = storage.load_paired_devices();
            list.retain(|d| d.id != device_id);
            let _ = storage.save_paired_devices(&list);
            *paired_ids_shared.lock().await = list.iter().map(|d| d.id.clone()).collect();
            mutate(snapshot, |s| {
                s.paired_devices = list;
                s.runtime_states.remove(&device_id);
                s.selected_target_ids.retain(|id| id != &device_id);
                s.ota_info.remove(&device_id);
                s.status_message = "Dongle removed".into();
            });
        }
        BackendCmd::TriggerAutoConnect => {
            let paired = snapshot.read().unwrap().paired_devices.clone();
            let manual = manually_disconnected.lock().await.clone();
            let retries = retry_after.lock().await.clone();
            for dev in paired {
                if manual.contains(&dev.id) {
                    continue;
                }
                if retries
                    .get(&dev.id)
                    .map(|t| Instant::now() < *t)
                    .unwrap_or(false)
                {
                    continue;
                }
                let already = snapshot
                    .read()
                    .unwrap()
                    .runtime_states
                    .get(&dev.id)
                    .map(|st| st.authenticated || st.connecting)
                    .unwrap_or(false);
                if !already {
                    let _ = self_tx.send(BackendCmd::ConnectDevice(dev.id));
                }
            }
        }
        BackendCmd::ToggleTarget(id) => {
            mutate(snapshot, |s| {
                let connected: HashSet<String> = s
                    .connected_devices()
                    .into_iter()
                    .map(|d| d.id.clone())
                    .collect();
                let mut active: Vec<String> = s
                    .selected_target_ids
                    .iter()
                    .filter(|x| connected.contains(*x))
                    .cloned()
                    .collect();
                if active.contains(&id) {
                    if active.len() > 1 {
                        active.retain(|x| x != &id);
                        s.selected_target_ids = active;
                    }
                } else {
                    if !s.selected_target_ids.contains(&id) {
                        s.selected_target_ids.push(id);
                    }
                }
            });
        }
        BackendCmd::SelectAllTargets => {
            mutate(snapshot, |s| {
                let connected: Vec<String> = s
                    .connected_devices()
                    .into_iter()
                    .map(|d| d.id.clone())
                    .collect();
                if connected.is_empty() {
                    return;
                }
                let all_sel = connected
                    .iter()
                    .all(|id| s.selected_target_ids.contains(id));
                if all_sel {
                    s.selected_target_ids = vec![connected[0].clone()];
                } else {
                    s.selected_target_ids = connected;
                }
            });
        }
        BackendCmd::TypeText {
            text,
            layout_id,
            press_enter,
        } => {
            let (targets, delay_ms) = {
                let s = snapshot.read().unwrap();
                (s.active_target_ids(), s.settings.keystroke_delay_ms)
            };
            if targets.is_empty() {
                mutate(snapshot, |s| {
                    s.error_message = Some("No connected GHOST Dongle selected".into());
                });
                return;
            }
            let layout = layout_by_id(&layout_id);
            let enc = encode_text(&text, &layout, press_enter);
            if !enc.unmappable.is_empty() {
                let chars: String = enc.unmappable.iter().collect();
                mutate(snapshot, |s| {
                    s.status_message = format!("Skipped unsupported chars on {}: {chars}", layout.name);
                });
            }
            if enc.keystrokes.is_empty() {
                return;
            }
            send_keystroke_batch(snapshot, ble, &targets, &enc.keystrokes, delay_ms).await;
        }
        BackendCmd::RunPreset(preset_id) => {
            let (preset, fallback_layout_id, targets, delay_ms) = {
                let s = snapshot.read().unwrap();
                (
                    s.presets.iter().find(|p| p.id == preset_id).cloned(),
                    s.settings.default_layout_id.clone(),
                    s.active_target_ids(),
                    s.settings.keystroke_delay_ms,
                )
            };
            let Some(preset) = preset else { return };
            if targets.is_empty() {
                mutate(snapshot, |s| {
                    s.error_message = Some("Connect a GHOST Dongle first to run preset".into());
                });
                return;
            }
            let enc = encode_preset(&preset, &layout_by_id(&fallback_layout_id));
            if enc.keystrokes.is_empty() {
                return;
            }
            send_keystroke_batch(snapshot, ble, &targets, &enc.keystrokes, delay_ms).await;
        }
        BackendCmd::AbortTyping => {
            let targets = snapshot.read().unwrap().active_target_ids();
            for id in targets {
                let _ = ble.abort_typing(&id).await;
            }
            mutate(snapshot, |s| {
                s.busy_typing = false;
                s.status_message = "Typing aborted".into();
            });
        }
        BackendCmd::SavePreset(preset) => {
            let mut presets = storage.load_presets();
            if let Some(slot) = presets.iter_mut().find(|p| p.id == preset.id) {
                *slot = preset;
            } else {
                presets.push(preset);
            }
            let _ = storage.save_presets(&presets);
            mutate(snapshot, |s| s.presets = presets);
        }
        BackendCmd::DeletePreset(id) => {
            let mut presets = storage.load_presets();
            presets.retain(|p| p.id != id);
            let _ = storage.save_presets(&presets);
            mutate(snapshot, |s| s.presets = presets);
        }
        BackendCmd::UpdateSettings(next) => {
            let _ = storage.save_settings(&next);
            mutate(snapshot, |s| s.settings = next);
        }
        BackendCmd::VaultLogin {
            server_url,
            email,
            password,
            allow_self_signed,
            two_factor,
        } => {
            mutate(snapshot, |s| {
                s.vault_busy = true;
                s.error_message = None;
            });
            let res = {
                let mut v = vault.lock().await;
                v.login_and_sync(
                    &server_url,
                    &email,
                    &password,
                    allow_self_signed,
                    two_factor.as_deref(),
                )
                .await
            };
            match res {
                Ok(items) => mutate(snapshot, |s| {
                    s.vault_busy = false;
                    s.vault_unlocked = true;
                    s.vault_email = Some(email);
                    s.vault_items = items;
                    s.status_message = "Bitwarden vault unlocked".into();
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.vault_busy = false;
                    s.error_message = Some(format!("Bitwarden login failed: {e}"));
                }),
            }
        }
        BackendCmd::VaultSync => {
            mutate(snapshot, |s| s.vault_busy = true);
            let res = vault.lock().await.sync().await;
            match res {
                Ok(items) => mutate(snapshot, |s| {
                    s.vault_busy = false;
                    s.vault_items = items;
                    s.status_message = "Bitwarden vault synced".into();
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.vault_busy = false;
                    s.error_message = Some(format!("Vault sync failed: {e}"));
                }),
            }
        }
        BackendCmd::VaultLock => {
            vault.lock().await.lock();
            mutate(snapshot, |s| {
                s.vault_unlocked = false;
                s.vault_items.clear();
                s.status_message = "Vault locked".into();
            });
        }
        BackendCmd::RefreshFido(maybe_id) => {
            let Some(id) = maybe_id.or_else(|| snapshot.read().unwrap().primary_target_id()) else {
                return;
            };
            if let Ok(info) = ble.get_fido_info(&id).await {
                let creds = ble.list_fido_creds(&id).await.unwrap_or_default();
                mutate(snapshot, |s| {
                    s.fido_info = Some(info);
                    s.fido_creds = creds;
                });
            }
        }
        BackendCmd::DeleteFidoCred { device_id, slot } => {
            match ble.delete_fido_cred(&device_id, slot).await {
                Ok(_) => {
                    let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id)));
                    mutate(snapshot, |s| s.status_message = "Passkey removed".into());
                }
                Err(e) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("Failed to delete passkey: {e}"));
                }),
            }
        }
        BackendCmd::SetFidoPin { device_id, pin } => {
            match ble.set_fido_pin(&device_id, &pin).await {
                Ok(ack) if ack.status == AckStatus::Ok => {
                    let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id)));
                    mutate(snapshot, |s| s.status_message = "FIDO2 PIN updated".into());
                }
                Ok(ack) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("FIDO2 PIN rejected ({:?})", ack.status));
                }),
                Err(e) => mutate(snapshot, |s| s.error_message = Some(e.to_string())),
            }
        }
        BackendCmd::SetFidoUv { device_id, enabled } => {
            match ble.set_fido_uv(&device_id, enabled).await {
                Ok(ack) if ack.status == AckStatus::Ok => {
                    let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id)));
                }
                Ok(ack) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("UV update rejected ({:?})", ack.status));
                }),
                Err(e) => mutate(snapshot, |s| s.error_message = Some(e.to_string())),
            }
        }
        BackendCmd::RespondFidoPrompt {
            device_id,
            decision,
        } => {
            let _ = ble.respond_fido_prompt(&device_id, decision).await;
            mutate(snapshot, |s| s.fido_prompt = None);
            let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id)));
        }
        BackendCmd::ExportFidoBackup {
            device_id,
            passphrase,
            path,
        } => {
            let res: Result<()> = async {
                let state = ble.export_fido_state(&device_id).await?;
                let creds = ble.list_fido_creds(&device_id).await?;
                let blob = fido_backup::encrypt_backup(
                    &state.master_secret,
                    state.sign_counter,
                    &creds,
                    &passphrase,
                )?;
                std::fs::write(&path, blob)?;
                Ok(())
            }
            .await;
            match res {
                Ok(()) => mutate(snapshot, |s| {
                    s.status_message = format!("Encrypted FIDO backup saved to {}", path.display());
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("Export failed: {e}"));
                }),
            }
        }
        BackendCmd::ImportFidoBackup {
            device_id,
            passphrase,
            path,
            clear_existing,
        } => {
            let res: Result<usize> = async {
                let bytes = std::fs::read(&path)?;
                let bundle = fido_backup::decrypt_backup(&bytes, &passphrase)?;
                ble.import_fido_backup(&device_id, &bundle.state, &bundle.creds, clear_existing)
                    .await?;
                Ok(bundle.creds.len())
            }
            .await;
            match res {
                Ok(cnt) => {
                    let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id)));
                    mutate(snapshot, |s| {
                        s.status_message = format!("Imported FIDO backup ({cnt} passkeys)");
                    });
                }
                Err(e) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("Import failed: {e}"));
                }),
            }
        }
        BackendCmd::RefreshLed(maybe_id) => {
            let Some(id) = maybe_id.or_else(|| snapshot.read().unwrap().primary_target_id()) else {
                return;
            };
            if let Ok(cfg) = ble.get_led_config(&id).await {
                mutate(snapshot, |s| s.led_config = cfg);
            }
        }
        BackendCmd::SaveLedConfig { device_id, config } => {
            match ble.set_led_config(&device_id, config).await {
                Ok(_) => mutate(snapshot, |s| {
                    s.led_config = config;
                    s.status_message = "LED configuration saved to dongle".into();
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("LED update failed: {e}"));
                }),
            }
        }
        BackendCmd::CheckLatestRelease { force } => {
            if !force && snapshot.read().unwrap().checking_release {
                return;
            }
            let (repo, is_private) = {
                let s = snapshot.read().unwrap();
                (s.settings.github_repo.clone(), s.settings.github_repo_private)
            };
            let token = if is_private {
                storage.load_github_token()
            } else {
                None
            };
            mutate(snapshot, |s| {
                s.checking_release = true;
                s.release_error = None;
            });
            match ota::fetch_latest_release(&repo, token.as_deref()).await {
                Ok(Some(rel)) => mutate(snapshot, |s| {
                    s.checking_release = false;
                    s.latest_release = Some(rel);
                    s.no_release_published = false;
                    s.release_error = None;
                }),
                Ok(None) => mutate(snapshot, |s| {
                    s.checking_release = false;
                    s.latest_release = None;
                    s.no_release_published = true;
                    s.release_error = None;
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.checking_release = false;
                    s.release_error = Some(e.to_string());
                }),
            }
        }
        BackendCmd::UpdateGithubSource {
            repo,
            is_private,
            token,
            clear_token,
        } => {
            let norm = ota::normalize_repo(&repo);
            if clear_token {
                let _ = storage.save_github_token(None);
            } else if let Some(tok) = token.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
                let _ = storage.save_github_token(Some(tok));
            }
            let has_tok = storage.load_github_token().is_some();
            let mut next = snapshot.read().unwrap().settings.clone();
            next.github_repo = norm;
            next.github_repo_private = is_private;
            let _ = storage.save_settings(&next);
            mutate(snapshot, |s| {
                s.settings = next;
                s.has_github_token = has_tok;
                s.latest_release = None;
                s.no_release_published = false;
                s.release_error = None;
                s.latest_desktop_release = None;
                s.desktop_release_error = None;
            });
            let _ = self_tx.send(BackendCmd::CheckLatestRelease { force: true });
            let _ = self_tx.send(BackendCmd::CheckDesktopUpdate { force: true });
        }
        BackendCmd::CheckDesktopUpdate { force } => {
            if !force && snapshot.read().unwrap().checking_desktop_release {
                return;
            }
            let (repo, is_private) = {
                let s = snapshot.read().unwrap();
                (s.settings.github_repo.clone(), s.settings.github_repo_private)
            };
            let token = if is_private {
                storage.load_github_token()
            } else {
                None
            };
            mutate(snapshot, |s| {
                s.checking_desktop_release = true;
                s.desktop_release_error = None;
            });
            match ota::fetch_latest_desktop_release(&repo, token.as_deref()).await {
                Ok(rel) => mutate(snapshot, |s| {
                    s.checking_desktop_release = false;
                    s.latest_desktop_release = rel;
                    s.desktop_release_error = None;
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.checking_desktop_release = false;
                    s.desktop_release_error = Some(e.to_string());
                }),
            }
        }
        BackendCmd::ApplyDesktopUpdate => {
            let (rel, is_private, busy) = {
                let s = snapshot.read().unwrap();
                (
                    s.latest_desktop_release.clone(),
                    s.settings.github_repo_private,
                    s.desktop_update_progress.active,
                )
            };
            if busy {
                return;
            }
            let Some(rel) = rel else {
                mutate(snapshot, |s| {
                    s.error_message = Some("No desktop update release available yet".into());
                });
                return;
            };
            let token = if is_private {
                storage.load_github_token()
            } else {
                None
            };
            mutate(snapshot, |s| {
                s.desktop_release_error = None;
                s.desktop_update_progress = OtaProgress {
                    active: true,
                    phase: format!("Downloading {}", rel.asset.name),
                    transferred: 0,
                    total: rel.asset.size,
                };
            });
            let snap_dl = Arc::clone(snapshot);
            let res = ota::download_and_apply_desktop_update(
                &rel,
                token.as_deref(),
                |done, total| {
                    mutate(&snap_dl, |s| {
                        s.desktop_update_progress.transferred = done;
                        s.desktop_update_progress.total = total;
                    });
                },
            )
            .await;
            match res {
                Ok(()) => mutate(snapshot, |s| {
                    s.desktop_update_progress = OtaProgress::default();
                    s.desktop_update_restart_required = true;
                    s.status_message = format!(
                        "Updated to v{} — restart ghost-desktop to launch the new version",
                        rel.version_string()
                    );
                }),
                Err(e) => mutate(snapshot, |s| {
                    s.desktop_update_progress = OtaProgress::default();
                    s.desktop_release_error = Some(e.to_string());
                }),
            }
        }
        BackendCmd::RefreshOtaInfo(maybe_id) => {
            let Some(id) = maybe_id.or_else(|| snapshot.read().unwrap().primary_target_id()) else {
                return;
            };
            if let Ok(info) = ble.get_ota_info(&id).await {
                mutate(snapshot, |s| {
                    s.ota_info.insert(id, info);
                });
            }
        }
        BackendCmd::DownloadAndInstallOta(device_id) => {
            let (rel, info, is_private) = {
                let s = snapshot.read().unwrap();
                (
                    s.latest_release.clone(),
                    s.ota_info.get(&device_id).cloned(),
                    s.settings.github_repo_private,
                )
            };
            let (Some(rel), Some(info)) = (rel, info) else {
                mutate(snapshot, |s| {
                    s.error_message = Some("Connect dongle and fetch release info first".into());
                });
                return;
            };
            let Some(asset) = rel.asset_for_board(info.board_id).cloned() else {
                mutate(snapshot, |s| {
                    s.error_message = Some("Release does not contain binary for this board".into());
                });
                return;
            };
            let token = if is_private {
                storage.load_github_token()
            } else {
                None
            };

            mutate(snapshot, |s| {
                s.ota_progress = OtaProgress {
                    active: true,
                    phase: format!("Downloading {}", asset.name),
                    transferred: 0,
                    total: asset.size,
                };
            });

            let expected_sha = if let Some(cs_asset) = &rel.checksums_asset {
                match ota::fetch_checksums(cs_asset, token.as_deref()).await {
                    Ok(map) => match map.get(&asset.name.to_ascii_lowercase()) {
                        Some(h) => Some(h.clone()),
                        None => {
                            mutate(snapshot, |s| {
                                s.ota_progress.active = false;
                                s.error_message =
                                    Some(format!("SHA256SUMS.txt missing {}", asset.name));
                            });
                            return;
                        }
                    },
                    Err(e) => {
                        mutate(snapshot, |s| {
                            s.ota_progress.active = false;
                            s.error_message = Some(e.to_string());
                        });
                        return;
                    }
                }
            } else {
                None
            };

            let snap_dl = Arc::clone(snapshot);
            let bytes = match ota::download_firmware_bytes(
                &asset,
                token.as_deref(),
                expected_sha.as_deref(),
                |rec, tot| {
                    mutate(&snap_dl, |s| {
                        s.ota_progress.transferred = rec;
                        s.ota_progress.total = tot;
                    });
                },
            )
            .await
            {
                Ok(b) => b,
                Err(e) => {
                    mutate(snapshot, |s| {
                        s.ota_progress.active = false;
                        s.error_message = Some(e.to_string());
                    });
                    return;
                }
            };

            flash_ota_bytes(snapshot, ble, &device_id, &bytes).await;
        }
        BackendCmd::FlashLocalOta { device_id, path } => {
            let bytes = match std::fs::read(&path) {
                Ok(b) => b,
                Err(e) => {
                    mutate(snapshot, |s| {
                        s.error_message = Some(format!("Failed to read firmware file: {e}"));
                    });
                    return;
                }
            };
            if let Err(e) = ota::validate_firmware_image(&bytes, None, "local .bin") {
                mutate(snapshot, |s| s.error_message = Some(e.to_string()));
                return;
            }
            flash_ota_bytes(snapshot, ble, &device_id, &bytes).await;
        }
        BackendCmd::ResetDongle { device_id, flags } => {
            match ble.reset_dongle(&device_id, flags).await {
                Ok(_) => {
                    if (flags & RESET_FLAG_PAIRING) != 0 {
                        let _ = self_tx.send(BackendCmd::ForgetDevice(device_id));
                    } else {
                        let _ = self_tx.send(BackendCmd::RefreshFido(Some(device_id)));
                    }
                    mutate(snapshot, |s| {
                        s.status_message = "Dongle reset executed".into();
                    });
                }
                Err(e) => mutate(snapshot, |s| {
                    s.error_message = Some(format!("Reset failed: {e}"));
                }),
            }
        }
    }
}

async fn flash_ota_bytes(
    snapshot: &Arc<RwLock<DesktopSnapshot>>,
    ble: &Arc<BleManager>,
    device_id: &str,
    bytes: &[u8],
) {
    mutate(snapshot, |s| {
        s.ota_progress = OtaProgress {
            active: true,
            phase: "Flashing via BLE".into(),
            transferred: 0,
            total: bytes.len() as u64,
        };
    });
    let snap_ul = Arc::clone(snapshot);
    let res = ble
        .upload_firmware_ota(device_id, bytes, |sent, tot| {
            mutate(&snap_ul, |s| {
                s.ota_progress.transferred = sent;
                s.ota_progress.total = tot;
            });
        })
        .await;
    match res {
        Ok(()) => mutate(snapshot, |s| {
            s.ota_progress = OtaProgress::default();
            s.ota_info.remove(device_id);
            s.status_message = "Firmware updated — GHOST Dongle rebooting".into();
        }),
        Err(e) => mutate(snapshot, |s| {
            s.ota_progress.active = false;
            s.error_message = Some(format!("OTA flash failed: {e}"));
        }),
    }
}

async fn send_keystroke_batch(
    snapshot: &Arc<RwLock<DesktopSnapshot>>,
    ble: &Arc<BleManager>,
    targets: &[String],
    keystrokes: &[(u8, u8)],
    delay_ms: u8,
) {
    mutate(snapshot, |s| {
        s.busy_typing = true;
        s.error_message = None;
    });
    let mut ok_count = 0usize;
    let mut last_err: Option<String> = None;

    for id in targets {
        match ble.send_keystrokes(id, keystrokes, delay_ms).await {
            Ok(ack) if ack.status == AckStatus::Ok => ok_count += 1,
            Ok(ack) => last_err = Some(format!("Dongle status: {:?}", ack.status)),
            Err(e) => last_err = Some(e.to_string()),
        }
    }

    mutate(snapshot, |s| {
        s.busy_typing = false;
        if let Some(err) = last_err {
            if ok_count == 0 {
                s.error_message = Some(err);
            } else {
                s.status_message = format!("Typed on {ok_count}/{} dongles ({err})", targets.len());
            }
        } else {
            s.status_message = format!("Typed on {ok_count}/{} dongle(s)", targets.len());
        }
    });
}
