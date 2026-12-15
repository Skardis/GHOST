use std::collections::HashSet;
use std::sync::{mpsc, Arc, Mutex};
use std::time::Duration;

use ghost_proto::command::{
    FidoDecision, RESET_FLAG_FIDO, RESET_FLAG_LED, RESET_FLAG_PAIRING, RESET_FLAG_STORAGE,
};
use gpui::{
    div, prelude::*, px, rgb, Context, Entity, InteractiveElement, IntoElement, ParentElement,
    Render, SharedString, StatefulInteractiveElement, Styled, Subscription, Window,
};
use gpui_component::{
    button::{Button, ButtonVariants as _},
    input::{Input, InputEvent, InputState},
    switch::Switch,
    Disableable as _, Sizable, Size,
};

use crate::backend::{BackendCmd, BackendHandle};
use crate::keymap::built_in_layouts;
use crate::models::{
    DesktopSnapshot, LedConfigModel, MacroPreset, PresetStep, PresetStepKind, VaultLoginItem,
};
use crate::ota;
use crate::tray::DesktopShellEvent;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NavTab {
    Type,
    Vault,
    Devices,
    Passkeys,
    Settings,
}

fn c_bg() -> gpui::Rgba {
    rgb(0x0A0A0A)
}
fn c_surface() -> gpui::Rgba {
    rgb(0x141414)
}
fn c_surface_hi() -> gpui::Rgba {
    rgb(0x1E1E1E)
}
fn c_border() -> gpui::Rgba {
    rgb(0x2A2A2A)
}
fn c_text() -> gpui::Rgba {
    rgb(0xF5F5F5)
}
fn c_muted() -> gpui::Rgba {
    rgb(0x9CA3AF)
}
fn c_ready() -> gpui::Rgba {
    rgb(0x22C55E)
}
fn c_warn() -> gpui::Rgba {
    rgb(0xF59E0B)
}
fn c_danger() -> gpui::Rgba {
    rgb(0xEF4444)
}

pub struct GhostDesktopApp {
    backend: BackendHandle,
    snap: DesktopSnapshot,
    tab: NavTab,

    // Type & Presets inputs
    type_input: Entity<InputState>,
    preset_editor_open: bool,
    preset_edit_id: Option<String>,
    preset_name_input: Entity<InputState>,
    preset_user_input: Entity<InputState>,
    preset_secret_input: Entity<InputState>,
    preset_add_tab: bool,
    preset_add_enter: bool,

    // Vault inputs
    bw_url_input: Entity<InputState>,
    bw_email_input: Entity<InputState>,
    bw_pass_input: Entity<InputState>,
    bw_2fa_input: Entity<InputState>,
    bw_search_input: Entity<InputState>,

    // Devices rename state
    renaming_device_id: Option<String>,
    rename_input: Entity<InputState>,

    // FIDO2 inputs
    fido_pin_input: Entity<InputState>,
    fido_backup_pass_input: Entity<InputState>,
    fido_import_clear: bool,

    // LED local draft
    led_draft: LedConfigModel,

    // GitHub OTA source editor
    gh_editor_open: bool,
    gh_repo_input: Entity<InputState>,
    gh_token_input: Entity<InputState>,
    gh_is_private: bool,
    gh_clear_token: bool,
    gh_error: Option<String>,

    // Danger zone flags
    reset_pairing: bool,
    reset_led: bool,
    reset_fido: bool,
    reset_storage: bool,

    // Quick Palette overlay
    quick_palette_open: bool,
    quick_search_input: Entity<InputState>,

    _subs: Vec<Subscription>,
}

impl GhostDesktopApp {
    pub fn new(
        backend: BackendHandle,
        shell_rx: Arc<Mutex<mpsc::Receiver<DesktopShellEvent>>>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let snap = backend.read();
        let led_draft = snap.led_config;
        let gh_is_private = snap.settings.github_repo_private;

        let type_input = cx.new(|cx| {
            InputState::new(window, cx)
                .placeholder("Type or paste password / text to send via USB HID...")
                .masked(true)
        });
        let preset_name_input = cx.new(|cx| InputState::new(window, cx).placeholder("Preset name (e.g. School Login)"));
        let preset_user_input = cx.new(|cx| InputState::new(window, cx).placeholder("Username / prefix text (optional)"));
        let preset_secret_input = cx.new(|cx| InputState::new(window, cx).placeholder("Password / secret (optional)").masked(true));

        let bw_url = snap.settings.bitwarden_server_url.clone();
        let bw_url_input = cx.new(|cx| InputState::new(window, cx).default_value(bw_url).placeholder("https://vault.bitwarden.com"));
        let bw_email_input = cx.new(|cx| InputState::new(window, cx).placeholder("Email"));
        let bw_pass_input = cx.new(|cx| InputState::new(window, cx).placeholder("Master password").masked(true));
        let bw_2fa_input = cx.new(|cx| InputState::new(window, cx).placeholder("2FA TOTP code (optional)"));
        let bw_search_input = cx.new(|cx| InputState::new(window, cx).placeholder("Search vault logins..."));

        let rename_input = cx.new(|cx| InputState::new(window, cx).placeholder("Custom nickname"));
        let fido_pin_input = cx.new(|cx| InputState::new(window, cx).placeholder("4-63 chars (empty clears PIN)").masked(true));
        let fido_backup_pass_input = cx.new(|cx| InputState::new(window, cx).placeholder("Backup passphrase").masked(true));

        let gh_repo = snap.settings.github_repo.clone();
        let gh_repo_input = cx.new(|cx| InputState::new(window, cx).default_value(gh_repo).placeholder("owner/repo"));
        let gh_token_input = cx.new(|cx| InputState::new(window, cx).placeholder("github_pat_...").masked(true));

        let quick_search_input = cx.new(|cx| InputState::new(window, cx).placeholder("Quick Type: search presets & vault logins..."));

        let sub_type_enter = cx.subscribe_in(&type_input, window, |this, _, ev, window, cx| {
            if matches!(ev, InputEvent::PressEnter { .. }) {
                this.submit_manual_type(window, cx);
            }
        });
        let sub_quick_enter = cx.subscribe_in(&quick_search_input, window, |this, _, ev, window, cx| {
            if matches!(ev, InputEvent::PressEnter { .. }) {
                this.trigger_top_quick_match(window, cx);
            }
        });

        let backend_watch = backend.clone();
        let mut last_version = snap.version;
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_millis(75)).await;
                let cur_ver = backend_watch.version();
                let mut shell_events = Vec::new();
                if let Ok(guard) = shell_rx.try_lock() {
                    while let Ok(ev) = guard.try_recv() {
                        shell_events.push(ev);
                    }
                }
                if cur_ver == last_version && shell_events.is_empty() {
                    continue;
                }
                last_version = cur_ver;
                let fresh = backend_watch.read();
                let ok = this.update(cx, |view, cx| {
                    let led_changed = view.snap.led_config != fresh.led_config;
                    view.snap = fresh;
                    if led_changed {
                        view.led_draft = view.snap.led_config;
                    }
                    for ev in shell_events {
                        match ev {
                            DesktopShellEvent::ShowWindow => {
                                cx.activate(true);
                            }
                            DesktopShellEvent::ToggleQuickPalette => {
                                view.quick_palette_open = !view.quick_palette_open;
                                cx.activate(true);
                            }
                            DesktopShellEvent::Quit => {
                                cx.quit();
                            }
                        }
                    }
                    cx.notify();
                });
                if ok.is_err() {
                    break;
                }
            }
        })
        .detach();

        Self {
            backend,
            snap,
            tab: NavTab::Type,
            type_input,
            preset_editor_open: false,
            preset_edit_id: None,
            preset_name_input,
            preset_user_input,
            preset_secret_input,
            preset_add_tab: true,
            preset_add_enter: true,
            bw_url_input,
            bw_email_input,
            bw_pass_input,
            bw_2fa_input,
            bw_search_input,
            renaming_device_id: None,
            rename_input,
            fido_pin_input,
            fido_backup_pass_input,
            fido_import_clear: false,
            led_draft,
            gh_editor_open: false,
            gh_repo_input,
            gh_token_input,
            gh_is_private,
            gh_clear_token: false,
            gh_error: None,
            reset_pairing: false,
            reset_led: false,
            reset_fido: false,
            reset_storage: false,
            quick_palette_open: false,
            quick_search_input,
            _subs: vec![sub_type_enter, sub_quick_enter],
        }
    }

    fn submit_manual_type(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let text = self.type_input.read(cx).value().to_string();
        if text.is_empty() {
            return;
        }
        self.backend.send(BackendCmd::TypeText {
            text,
            layout_id: self.snap.settings.default_layout_id.clone(),
            press_enter: self.snap.settings.press_enter_after_typing,
        });
        self.type_input.update(cx, |s, cx| s.set_value("", window, cx));
    }

    fn trigger_top_quick_match(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let q = self.quick_search_input.read(cx).value().trim().to_ascii_lowercase();
        if let Some(p) = self
            .snap
            .presets
            .iter()
            .find(|p| q.is_empty() || p.name.to_ascii_lowercase().contains(&q))
            .cloned()
        {
            self.backend.send(BackendCmd::RunPreset(p.id));
            self.quick_palette_open = false;
            self.quick_search_input.update(cx, |s, cx| s.set_value("", window, cx));
            cx.notify();
            return;
        }
        if let Some(item) = self.filtered_vault_items(&q).into_iter().next() {
            self.type_vault_login_sequence(&item);
            self.quick_palette_open = false;
            self.quick_search_input.update(cx, |s, cx| s.set_value("", window, cx));
            cx.notify();
        }
    }

    fn type_vault_login_sequence(&self, item: &VaultLoginItem) {
        let mut steps = Vec::new();
        if !item.username.is_empty() {
            steps.push(PresetStep {
                kind: PresetStepKind::Text,
                value: item.username.clone(),
                delay_ms: 0,
                modifier: 0,
                keycode: 0,
            });
        }
        if !item.username.is_empty() && !item.password.is_empty() {
            steps.push(PresetStep {
                kind: PresetStepKind::Tab,
                value: String::new(),
                delay_ms: 0,
                modifier: 0,
                keycode: 0,
            });
            steps.push(PresetStep {
                kind: PresetStepKind::Delay,
                value: String::new(),
                delay_ms: 150,
                modifier: 0,
                keycode: 0,
            });
        }
        if !item.password.is_empty() {
            steps.push(PresetStep {
                kind: PresetStepKind::Secret,
                value: item.password.clone(),
                delay_ms: 0,
                modifier: 0,
                keycode: 0,
            });
        }
        if self.snap.settings.press_enter_after_typing {
            steps.push(PresetStep {
                kind: PresetStepKind::Enter,
                value: String::new(),
                delay_ms: 0,
                modifier: 0,
                keycode: 0,
            });
        }
        let temp = MacroPreset {
            id: "tmp".into(),
            name: item.name.clone(),
            layout_id: None,
            steps,
        };
        let enc = crate::keymap::encode_preset(
            &temp,
            &crate::keymap::layout_by_id(&self.snap.settings.default_layout_id),
        );
        if !enc.keystrokes.is_empty() {
            // Execute immediately as text sequence using BackendCmd::RunPreset workaround?
            // Use temporary saved/unsaved keystroke call cleanly via backend TypeText? Better: if only password or username, TypeText works; for multi-step login we save a transient or send user/pass. Let's send TypeText when single or add full sequence:
            // Wait: we have BackendCmd::TypeText! Let's send username + \t + password cleanly via TypeText when press_enter matches!
            let combined = match (item.username.is_empty(), item.password.is_empty()) {
                (false, false) => format!("{}\t{}", item.username, item.password),
                (false, true) => item.username.clone(),
                (true, false) => item.password.clone(),
                (true, true) => String::new(),
            };
            if !combined.is_empty() {
                self.backend.send(BackendCmd::TypeText {
                    text: combined,
                    layout_id: self.snap.settings.default_layout_id.clone(),
                    press_enter: self.snap.settings.press_enter_after_typing,
                });
            }
        }
    }

    fn filtered_vault_items(&self, query: &str) -> Vec<VaultLoginItem> {
        let q = query.trim().to_ascii_lowercase();
        self.snap
            .vault_items
            .iter()
            .filter(|it| {
                q.is_empty()
                    || it.name.to_ascii_lowercase().contains(&q)
                    || it.username.to_ascii_lowercase().contains(&q)
                    || it.uris.iter().any(|u| u.to_ascii_lowercase().contains(&q))
            })
            .cloned()
            .collect()
    }

    fn card(&self) -> gpui::Div {
        div()
            .p_4()
            .rounded_lg()
            .bg(c_surface())
            .border_1()
            .border_color(c_border())
    }

    fn render_sidebar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let connected = self.snap.connected_devices();
        let has_update = self.snap.has_any_update();

        let nav_item = |id: &'static str, label: &'static str, tab: NavTab, badge: Option<&'static str>| {
            let active = self.tab == tab;
            div()
                .id(id)
                .px_3()
                .py_2()
                .rounded_md()
                .cursor_pointer()
                .flex()
                .items_center()
                .justify_between()
                .when(active, |d| d.bg(c_surface_hi()).border_1().border_color(c_border()))
                .hover(|s| s.bg(c_surface_hi()))
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.tab = tab;
                    if tab == NavTab::Passkeys {
                        this.backend.send(BackendCmd::RefreshFido(None));
                    } else if tab == NavTab::Settings {
                        this.backend.send(BackendCmd::RefreshOtaInfo(None));
                        this.backend.send(BackendCmd::RefreshLed(None));
                    }
                    cx.notify();
                }))
                .child(
                    div()
                        .text_sm()
                        .text_color(if active { c_text() } else { c_muted() })
                        .child(label),
                )
                .when_some(badge, |d, b| {
                    d.child(
                        div()
                            .px_1p5()
                            .py_0p5()
                            .rounded_sm()
                            .bg(rgb(0x14532D))
                            .text_xs()
                            .text_color(c_ready())
                            .child(b),
                    )
                })
        };

        div()
            .w(px(210.))
            .h_full()
            .p_3()
            .bg(rgb(0x0F0F0F))
            .border_r_1()
            .border_color(c_border())
            .flex()
            .flex_col()
            .justify_between()
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(
                        div()
                            .px_2()
                            .py_2()
                            .flex()
                            .flex_col()
                            .gap_1()
                            .child(
                                div()
                                    .text_base()
                                    .font_weight(gpui::FontWeight::BOLD)
                                    .text_color(c_text())
                                    .child("GHOST"),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(if connected.is_empty() { c_muted() } else { c_ready() })
                                    .child(if connected.is_empty() {
                                        "No dongle connected".to_string()
                                    } else {
                                        format!("{} dongle(s) ready", connected.len())
                                    }),
                            ),
                    )
                    .child(div().h(px(1.)).bg(c_border()).my_1())
                    .child(nav_item("nav-type", "Type & Presets", NavTab::Type, None))
                    .child(nav_item("nav-vault", "Bitwarden Vault", NavTab::Vault, None))
                    .child(nav_item("nav-devices", "Devices", NavTab::Devices, None))
                    .child(nav_item("nav-fido", "FIDO2 Passkeys", NavTab::Passkeys, None))
                    .child(nav_item(
                        "nav-settings",
                        "Settings & OTA",
                        NavTab::Settings,
                        if has_update { Some("OTA") } else { None },
                    )),
            )
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(
                        Button::new("open-palette")
                            .label(format!("Quick Type ({})", self.snap.settings.global_hotkey))
                            .secondary()
                            .with_size(Size::Small)
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.quick_palette_open = true;
                                cx.notify();
                            })),
                    )
                    .child(
                        Button::new("quit-app")
                            .label("Quit GHOST")
                            .ghost()
                            .with_size(Size::Small)
                            .on_click(cx.listener(|_, _, _, cx| {
                                cx.quit();
                            })),
                    ),
            )
    }

    fn render_banners(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let mut col = div().flex().flex_col().gap_2();

        if let Some(prompt) = &self.snap.fido_prompt {
            let dev_id = prompt.device_id.clone();
            let dev_id2 = prompt.device_id.clone();
            let title = match prompt.action {
                1 => "Register Passkey",
                3 => "Reset Security Key",
                _ => "Sign In (FIDO2 / Passkey)",
            };
            col = col.child(
                div()
                    .p_3()
                    .rounded_lg()
                    .bg(rgb(0x1E1B2E))
                    .border_1()
                    .border_color(rgb(0x7C3AED))
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_3()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_0p5()
                            .child(
                                div()
                                    .text_sm()
                                    .font_weight(gpui::FontWeight::SEMIBOLD)
                                    .text_color(c_text())
                                    .child(format!("{title} · {}", prompt.rp_id)),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(c_muted())
                                    .child(format!("{} · User: {}", prompt.device_name, prompt.user_name)),
                            ),
                    )
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .child(
                                Button::new("fido-deny")
                                    .label("Deny")
                                    .danger()
                                    .with_size(Size::Small)
                                    .on_click(cx.listener(move |this, _, _, _| {
                                        this.backend.send(BackendCmd::RespondFidoPrompt {
                                            device_id: dev_id.clone(),
                                            decision: FidoDecision::Denied,
                                        });
                                    })),
                            )
                            .child(
                                Button::new("fido-approve")
                                    .label("Approve")
                                    .success()
                                    .with_size(Size::Small)
                                    .on_click(cx.listener(move |this, _, _, _| {
                                        let decision = if this
                                            .snap
                                            .fido_prompt
                                            .as_ref()
                                            .map(|p| p.uv_required)
                                            .unwrap_or(false)
                                        {
                                            FidoDecision::ApprovedUv
                                        } else {
                                            FidoDecision::ApprovedUp
                                        };
                                        this.backend.send(BackendCmd::RespondFidoPrompt {
                                            device_id: dev_id2.clone(),
                                            decision,
                                        });
                                    })),
                            ),
                    ),
            );
        }

        if let Some(pair) = &self.snap.active_pairing {
            col = col.child(
                div()
                    .p_3()
                    .rounded_lg()
                    .bg(rgb(0x172554))
                    .border_1()
                    .border_color(rgb(0x3B82F6))
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .child(
                                div()
                                    .text_sm()
                                    .font_weight(gpui::FontWeight::SEMIBOLD)
                                    .text_color(c_text())
                                    .child(format!("Pairing with {} — Press BOOT on dongle", pair.device_name)),
                            )
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(c_muted())
                                    .child("Confirming X25519 key exchange..."),
                            ),
                    )
                    .child(
                        div()
                            .text_lg()
                            .font_weight(gpui::FontWeight::BOLD)
                            .text_color(c_text())
                            .child(format!("SAS: {}", pair.sas_code)),
                    ),
            );
        }

        if let Some(err) = &self.snap.error_message {
            col = col.child(
                div()
                    .p_3()
                    .rounded_lg()
                    .bg(rgb(0x3F1215))
                    .border_1()
                    .border_color(c_danger())
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_xs().text_color(c_text()).child(err.clone()))
                    .child(
                        Button::new("dismiss-err")
                            .label("Dismiss")
                            .ghost()
                            .with_size(Size::XSmall)
                            .on_click(cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::ClearError);
                            })),
                    ),
            );
        }

        col
    }

    fn render_type_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let connected = self.snap.connected_devices();
        let active_ids: HashSet<String> = self.snap.active_target_ids().into_iter().collect();
        let layouts = built_in_layouts();

        let target_card = if connected.is_empty() {
            self.card().child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_0p5()
                            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("No GHOST Dongle connected"))
                            .child(div().text_xs().text_color(c_muted()).child(if self.snap.paired_devices.is_empty() {
                                "Open Devices tab to pair your ESP32-S3 dongle".to_string()
                            } else {
                                format!("Plug dongle into target PC to auto-connect · {} paired", self.snap.paired_devices.len())
                            })),
                    )
                    .child(
                        Button::new("goto-devices")
                            .label(if self.snap.paired_devices.is_empty() { "Pair Dongle" } else { "Reconnect" })
                            .secondary()
                            .with_size(Size::Small)
                            .on_click(cx.listener(|this, _, _, cx| {
                                if this.snap.paired_devices.is_empty() {
                                    this.tab = NavTab::Devices;
                                    this.backend.send(BackendCmd::ScanBle);
                                } else {
                                    this.backend.send(BackendCmd::TriggerAutoConnect);
                                }
                                cx.notify();
                            })),
                    ),
            )
        } else {
            let mut pills = div().flex().flex_wrap().gap_2();
            for dev in &connected {
                let id = dev.id.clone();
                let st = self.snap.runtime_states.get(&dev.id).cloned().unwrap_or_default();
                let selected = active_ids.contains(&dev.id);
                let dot = if st.usb_ready { c_ready() } else { c_warn() };
                pills = pills.child(
                    div()
                        .id(SharedString::from(format!("pill-{}", dev.id)))
                        .px_3()
                        .py_1p5()
                        .rounded_md()
                        .cursor_pointer()
                        .bg(if selected { c_text() } else { c_surface_hi() })
                        .border_1()
                        .border_color(c_border())
                        .flex()
                        .items_center()
                        .gap_2()
                        .on_click(cx.listener(move |this, _, _, _| {
                            this.backend.send(BackendCmd::ToggleTarget(id.clone()));
                        }))
                        .child(div().w(px(8.)).h(px(8.)).rounded_full().bg(dot))
                        .child(
                            div()
                                .text_xs()
                                .font_weight(gpui::FontWeight::SEMIBOLD)
                                .text_color(if selected { c_bg() } else { c_text() })
                                .child(format!(
                                    "{} ({})",
                                    dev.display_name(),
                                    if st.usb_ready { "USB Ready" } else { "USB Wait" }
                                )),
                        ),
                );
            }
            self.card()
                .flex()
                .flex_col()
                .gap_2()
                .child(
                    div()
                        .flex()
                        .items_center()
                        .justify_between()
                        .child(div().text_xs().text_color(c_muted()).child(format!("Connected Dongles ({}/{})", active_ids.len(), connected.len())))
                        .when(connected.len() > 1, |d| {
                            d.child(
                                Button::new("sel-all")
                                    .label("Toggle All")
                                    .ghost()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(|this, _, _, _| {
                                        this.backend.send(BackendCmd::SelectAllTargets);
                                    })),
                            )
                        }),
                )
                .child(pills)
        };

        let mut layout_row = div().flex().flex_wrap().gap_1p5();
        for lay in layouts {
            let selected = self.snap.settings.default_layout_id == lay.id;
            let lid = lay.id.to_string();
            layout_row = layout_row.child(
                div()
                    .id(SharedString::from(format!("lay-{}", lay.id)))
                    .px_2p5()
                    .py_1()
                    .rounded_md()
                    .cursor_pointer()
                    .bg(if selected { c_text() } else { c_surface_hi() })
                    .border_1()
                    .border_color(c_border())
                    .on_click(cx.listener(move |this, _, _, _| {
                        let mut next = this.snap.settings.clone();
                        next.default_layout_id = lid.clone();
                        this.backend.send(BackendCmd::UpdateSettings(next));
                    }))
                    .child(
                        div()
                            .text_xs()
                            .font_weight(gpui::FontWeight::MEDIUM)
                            .text_color(if selected { c_bg() } else { c_text() })
                            .child(lay.name),
                    ),
            );
        }

        let typing_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Type Secret or Text to Target PC"))
            .child(Input::new(&self.type_input).mask_toggle().cleanable(true))
            .child(div().text_xs().text_color(c_muted()).child("Keyboard Layout"))
            .child(layout_row)
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(
                        Button::new("btn-type-now")
                            .label(if self.snap.busy_typing { "Typing..." } else { "Type ->" })
                            .primary()
                            .disabled(active_ids.is_empty() || self.snap.busy_typing)
                            .on_click(cx.listener(|this, _, window, cx| {
                                this.submit_manual_type(window, cx);
                            })),
                    )
                    .when(self.snap.busy_typing, |d| {
                        d.child(
                            Button::new("btn-abort")
                                .label("Abort")
                                .danger()
                                .on_click(cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::AbortTyping);
                                })),
                        )
                    }),
            );

        let mut presets_grid = div().flex().flex_wrap().gap_2();
        for p in &self.snap.presets {
            let pid_run = p.id.clone();
            let pid_del = p.id.clone();
            presets_grid = presets_grid.child(
                div()
                    .w(px(235.))
                    .p_3()
                    .rounded_md()
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .justify_between()
                            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child(p.name.clone()))
                            .child(
                                Button::new(SharedString::from(format!("del-p-{}", p.id)))
                                    .label("×")
                                    .ghost()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(move |this, _, _, _| {
                                        this.backend.send(BackendCmd::DeletePreset(pid_del.clone()));
                                    })),
                            ),
                    )
                    .child(div().text_xs().text_color(c_muted()).child(p.summary()))
                    .child(
                        Button::new(SharedString::from(format!("run-p-{}", p.id)))
                            .label("Run Preset")
                            .secondary()
                            .with_size(Size::Small)
                            .disabled(active_ids.is_empty() || self.snap.busy_typing)
                            .on_click(cx.listener(move |this, _, _, _| {
                                this.backend.send(BackendCmd::RunPreset(pid_run.clone()));
                            })),
                    ),
            );
        }

        let mut presets_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Quick Presets"))
                    .child(
                        Button::new("toggle-preset-editor")
                            .label(if self.preset_editor_open { "Cancel" } else { "+ New Preset" })
                            .secondary()
                            .with_size(Size::Small)
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.preset_editor_open = !this.preset_editor_open;
                                this.preset_edit_id = None;
                                cx.notify();
                            })),
                    ),
            );

        if self.preset_editor_open {
            presets_card = presets_card.child(
                div()
                    .p_3()
                    .rounded_md()
                    .bg(c_bg())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(Input::new(&self.preset_name_input).cleanable(true))
                    .child(Input::new(&self.preset_user_input).cleanable(true))
                    .child(Input::new(&self.preset_secret_input).mask_toggle().cleanable(true))
                    .child(
                        div()
                            .flex()
                            .gap_4()
                            .child(
                                Switch::new("preset-tab")
                                    .checked(self.preset_add_tab)
                                    .label("Insert Tab between user & pass")
                                    .on_click(cx.listener(|this, val, _, cx| {
                                        this.preset_add_tab = *val;
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Switch::new("preset-enter")
                                    .checked(self.preset_add_enter)
                                    .label("Press Enter at end")
                                    .on_click(cx.listener(|this, val, _, cx| {
                                        this.preset_add_enter = *val;
                                        cx.notify();
                                    })),
                            ),
                    )
                    .child(
                        Button::new("save-preset")
                            .label("Save Preset")
                            .primary()
                            .with_size(Size::Small)
                            .on_click(cx.listener(|this, _, window, cx| {
                                let name = this.preset_name_input.read(cx).value().trim().to_string();
                                let user = this.preset_user_input.read(cx).value().to_string();
                                let secret = this.preset_secret_input.read(cx).value().to_string();
                                if name.is_empty() || (user.is_empty() && secret.is_empty()) {
                                    return;
                                }
                                let mut steps = Vec::new();
                                if !user.is_empty() {
                                    steps.push(PresetStep {
                                        kind: PresetStepKind::Text,
                                        value: user,
                                        delay_ms: 0,
                                        modifier: 0,
                                        keycode: 0,
                                    });
                                }
                                if !this.preset_user_input.read(cx).value().is_empty()
                                    && !secret.is_empty()
                                    && this.preset_add_tab
                                {
                                    steps.push(PresetStep {
                                        kind: PresetStepKind::Tab,
                                        value: String::new(),
                                        delay_ms: 0,
                                        modifier: 0,
                                        keycode: 0,
                                    });
                                    steps.push(PresetStep {
                                        kind: PresetStepKind::Delay,
                                        value: String::new(),
                                        delay_ms: 150,
                                        modifier: 0,
                                        keycode: 0,
                                    });
                                }
                                if !secret.is_empty() {
                                    steps.push(PresetStep {
                                        kind: PresetStepKind::Secret,
                                        value: secret,
                                        delay_ms: 0,
                                        modifier: 0,
                                        keycode: 0,
                                    });
                                }
                                if this.preset_add_enter {
                                    steps.push(PresetStep {
                                        kind: PresetStepKind::Enter,
                                        value: String::new(),
                                        delay_ms: 0,
                                        modifier: 0,
                                        keycode: 0,
                                    });
                                }
                                let id = this
                                    .preset_edit_id
                                    .clone()
                                    .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                                this.backend.send(BackendCmd::SavePreset(MacroPreset {
                                    id,
                                    name,
                                    layout_id: None,
                                    steps,
                                }));
                                this.preset_editor_open = false;
                                this.preset_name_input.update(cx, |s, cx| s.set_value("", window, cx));
                                this.preset_user_input.update(cx, |s, cx| s.set_value("", window, cx));
                                this.preset_secret_input.update(cx, |s, cx| s.set_value("", window, cx));
                                cx.notify();
                            })),
                    ),
            );
        }

        if self.snap.presets.is_empty() {
            presets_card = presets_card.child(div().text_xs().text_color(c_muted()).child("No presets yet — create one for 1-click username/password logins."));
        } else {
            presets_card = presets_card.child(presets_grid);
        }

        div()
            .flex()
            .flex_col()
            .gap_4()
            .child(target_card)
            .child(typing_card)
            .child(presets_card)
    }

    fn render_vault_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        if !self.snap.vault_unlocked {
            return self
                .card()
                .flex()
                .flex_col()
                .gap_3()
                .child(div().text_base().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Bitwarden / Vaultwarden"))
                .child(div().text_xs().text_color(c_muted()).child("Logins stay in memory only while unlocked."))
                .child(Input::new(&self.bw_url_input))
                .child(
                    Switch::new("bw-self-signed")
                        .checked(self.snap.settings.allow_self_signed_certs)
                        .label("Allow self-signed HTTPS certificates")
                        .on_click(cx.listener(|this, val, _, _| {
                            let mut next = this.snap.settings.clone();
                            next.allow_self_signed_certs = *val;
                            this.backend.send(BackendCmd::UpdateSettings(next));
                        })),
                )
                .child(Input::new(&self.bw_email_input).cleanable(true))
                .child(Input::new(&self.bw_pass_input).mask_toggle().cleanable(true))
                .child(Input::new(&self.bw_2fa_input).cleanable(true))
                .child(
                    Button::new("bw-unlock")
                        .label(if self.snap.vault_busy { "Unlocking..." } else { "Unlock & Sync Vault" })
                        .primary()
                        .disabled(self.snap.vault_busy)
                        .on_click(cx.listener(|this, _, window, cx| {
                            let server_url = this.bw_url_input.read(cx).value().trim().to_string();
                            let email = this.bw_email_input.read(cx).value().trim().to_string();
                            let password = this.bw_pass_input.read(cx).value().to_string();
                            let tfa = this.bw_2fa_input.read(cx).value().trim().to_string();
                            let mut next = this.snap.settings.clone();
                            next.bitwarden_enabled = true;
                            next.bitwarden_server_url = server_url.clone();
                            this.backend.send(BackendCmd::UpdateSettings(next));
                            this.backend.send(BackendCmd::VaultLogin {
                                server_url,
                                email,
                                password,
                                allow_self_signed: this.snap.settings.allow_self_signed_certs,
                                two_factor: if tfa.is_empty() { None } else { Some(tfa) },
                            });
                            this.bw_pass_input.update(cx, |s, cx| s.set_value("", window, cx));
                        })),
                );
        }

        let query = self.bw_search_input.read(cx).value().to_string();
        let items = self.filtered_vault_items(&query);
        let has_target = !self.snap.active_target_ids().is_empty();

        let mut list = div().flex().flex_col().gap_2();
        for (idx, it) in items.iter().take(60).enumerate() {
            let user_val = it.username.clone();
            let pass_val = it.password.clone();
            let full_item = it.clone();
            list = list.child(
                div()
                    .p_3()
                    .rounded_md()
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_3()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child(it.name.clone()))
                            .child(div().text_xs().text_color(c_muted()).child(if it.username.is_empty() { "(no username)" } else { it.username.as_str() }.to_string())),
                    )
                    .child(
                        div()
                            .flex()
                            .gap_1p5()
                            .when(!user_val.is_empty(), |d| {
                                let u = user_val.clone();
                                d.child(
                                    Button::new(SharedString::from(format!("bw-u-{idx}")))
                                        .label("User")
                                        .secondary()
                                        .with_size(Size::XSmall)
                                        .disabled(!has_target)
                                        .on_click(cx.listener(move |this, _, _, _| {
                                            this.backend.send(BackendCmd::TypeText {
                                                text: u.clone(),
                                                layout_id: this.snap.settings.default_layout_id.clone(),
                                                press_enter: false,
                                            });
                                        })),
                                )
                            })
                            .when(!pass_val.is_empty(), |d| {
                                let p = pass_val.clone();
                                d.child(
                                    Button::new(SharedString::from(format!("bw-p-{idx}")))
                                        .label("Pass")
                                        .secondary()
                                        .with_size(Size::XSmall)
                                        .disabled(!has_target)
                                        .on_click(cx.listener(move |this, _, _, _| {
                                            this.backend.send(BackendCmd::TypeText {
                                                text: p.clone(),
                                                layout_id: this.snap.settings.default_layout_id.clone(),
                                                press_enter: this.snap.settings.press_enter_after_typing,
                                            });
                                        })),
                                )
                            })
                            .child(
                                Button::new(SharedString::from(format!("bw-all-{idx}")))
                                    .label("Login")
                                    .primary()
                                    .with_size(Size::XSmall)
                                    .disabled(!has_target)
                                    .on_click(cx.listener(move |this, _, _, _| {
                                        this.type_vault_login_sequence(&full_item);
                                    })),
                            ),
                    ),
            );
        }

        self.card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child(format!(
                        "Vault ({} logins)",
                        self.snap.vault_items.len()
                    )))
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .child(
                                Button::new("bw-sync")
                                    .label("Sync")
                                    .secondary()
                                    .with_size(Size::Small)
                                    .disabled(self.snap.vault_busy)
                                    .on_click(cx.listener(|this, _, _, _| {
                                        this.backend.send(BackendCmd::VaultSync);
                                    })),
                            )
                            .child(
                                Button::new("bw-lock")
                                    .label("Lock")
                                    .danger()
                                    .with_size(Size::Small)
                                    .on_click(cx.listener(|this, _, _, _| {
                                        this.backend.send(BackendCmd::VaultLock);
                                    })),
                            ),
                    ),
            )
            .child(Input::new(&self.bw_search_input).cleanable(true))
            .child(list)
    }

    fn render_devices_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let mut paired_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Paired GHOST Dongles"))
                    .child(
                        Button::new("dev-autoconnect")
                            .label("Reconnect All")
                            .secondary()
                            .with_size(Size::Small)
                            .on_click(cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::TriggerAutoConnect);
                            })),
                    ),
            );

        if self.snap.paired_devices.is_empty() {
            paired_card = paired_card.child(div().text_xs().text_color(c_muted()).child("No paired dongles yet. Scan below while your dongle is in pairing mode (hold BOOT 3s)."));
        } else {
            for dev in &self.snap.paired_devices {
                let st = self.snap.runtime_states.get(&dev.id).cloned().unwrap_or_default();
                let ota = self.snap.ota_info.get(&dev.id);
                let id_conn = dev.id.clone();
                let id_ren = dev.id.clone();
                let id_fgt = dev.id.clone();
                let cur_name = dev.display_name().to_string();
                let is_renaming = self.renaming_device_id.as_deref() == Some(dev.id.as_str());

                let status_str = if st.connecting {
                    "Connecting...".to_string()
                } else if st.authenticated {
                    let board = ota.map(|o| o.board_name()).unwrap_or("ESP32-S3");
                    format!(
                        "Connected · FW v{}.{} · {} · {}",
                        st.fw_major,
                        st.fw_minor,
                        board,
                        if st.usb_ready { "USB Ready" } else { "USB Not connected" }
                    )
                } else {
                    "Offline / Disconnected".to_string()
                };

                let mut row = div()
                    .p_3()
                    .rounded_md()
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .justify_between()
                            .gap_2()
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child(cur_name.clone()))
                                    .child(div().text_xs().text_color(if st.authenticated && st.usb_ready { c_ready() } else { c_muted() }).child(status_str)),
                            )
                            .child(
                                div()
                                    .flex()
                                    .gap_1p5()
                                    .child(
                                        Button::new(SharedString::from(format!("ren-{}", dev.id)))
                                            .label("Rename")
                                            .ghost()
                                            .with_size(Size::XSmall)
                                            .on_click(cx.listener(move |this, _, window, cx| {
                                                this.renaming_device_id = Some(id_ren.clone());
                                                this.rename_input.update(cx, |s, cx| {
                                                    s.set_value(&cur_name, window, cx);
                                                });
                                                cx.notify();
                                            })),
                                    )
                                    .child(if st.authenticated {
                                        Button::new(SharedString::from(format!("disc-{}", dev.id)))
                                            .label("Disconnect")
                                            .secondary()
                                            .with_size(Size::XSmall)
                                            .on_click(cx.listener(move |this, _, _, _| {
                                                this.backend.send(BackendCmd::DisconnectDevice(id_conn.clone()));
                                            }))
                                    } else {
                                        Button::new(SharedString::from(format!("conn-{}", dev.id)))
                                            .label("Connect")
                                            .primary()
                                            .with_size(Size::XSmall)
                                            .disabled(st.connecting)
                                            .on_click(cx.listener(move |this, _, _, _| {
                                                this.backend.send(BackendCmd::ConnectDevice(id_conn.clone()));
                                            }))
                                    })
                                    .child(
                                        Button::new(SharedString::from(format!("fgt-{}", dev.id)))
                                            .label("Forget")
                                            .danger()
                                            .with_size(Size::XSmall)
                                            .on_click(cx.listener(move |this, _, _, _| {
                                                this.backend.send(BackendCmd::ForgetDevice(id_fgt.clone()));
                                            })),
                                    ),
                            ),
                    );

                if is_renaming {
                    let id_save = dev.id.clone();
                    row = row.child(
                        div()
                            .flex()
                            .gap_2()
                            .child(Input::new(&self.rename_input).cleanable(true))
                            .child(
                                Button::new(SharedString::from(format!("ren-save-{}", dev.id)))
                                    .label("Save")
                                    .primary()
                                    .with_size(Size::Small)
                                    .on_click(cx.listener(move |this, _, _, cx| {
                                        let val = this.rename_input.read(cx).value().trim().to_string();
                                        this.backend.send(BackendCmd::RenameDevice {
                                            device_id: id_save.clone(),
                                            alias: if val.is_empty() { None } else { Some(val) },
                                        });
                                        this.renaming_device_id = None;
                                        cx.notify();
                                    })),
                            ),
                    );
                }

                paired_card = paired_card.child(row);
            }
        }

        let mut scan_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Discover & Pair Nearby Dongles"))
                    .child(
                        Button::new("scan-ble")
                            .label(if self.snap.scanning { "Scanning..." } else { "Scan BLE" })
                            .primary()
                            .with_size(Size::Small)
                            .disabled(self.snap.scanning)
                            .on_click(cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::ScanBle);
                            })),
                    ),
            )
            .child(div().text_xs().text_color(c_muted()).child("Hold BOOT button for 3s on a new dongle to put it in Pairing Mode, then tap Pair."));

        for d in &self.snap.discovered_devices {
            let id_pair = d.id.clone();
            let name_pair = d.name.clone();
            let rssi_label = d.rssi.map(|r| format!("{r} dBm")).unwrap_or_default();
            scan_card = scan_card.child(
                div()
                    .p_2p5()
                    .rounded_md()
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .child(div().text_sm().text_color(c_text()).child(d.name.clone()))
                            .child(div().text_xs().text_color(c_muted()).child(format!("{} {rssi_label}", d.id))),
                    )
                    .child(
                        Button::new(SharedString::from(format!("pair-{}", d.id)))
                            .label("Pair")
                            .primary()
                            .with_size(Size::Small)
                            .on_click(cx.listener(move |this, _, _, _| {
                                this.backend.send(BackendCmd::PairDevice {
                                    device_id: id_pair.clone(),
                                    device_name: name_pair.clone(),
                                });
                            })),
                    ),
            );
        }

        div().flex().flex_col().gap_4().child(paired_card).child(scan_card)
    }

    fn render_passkeys_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let primary_id = self.snap.primary_target_id();
        let connected = !self.snap.connected_devices().is_empty();
        let info = self.snap.fido_info;

        let summary_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("FIDO2 Security Key & Resident Passkeys"))
                    .child(
                        Button::new("fido-refresh")
                            .label("Refresh")
                            .secondary()
                            .with_size(Size::Small)
                            .disabled(!connected)
                            .on_click(cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::RefreshFido(None));
                            })),
                    ),
            )
            .child(div().text_xs().text_color(c_muted()).child(match info {
                Some(i) => format!(
                    "{}/{} resident passkeys · {} signatures · PIN: {} ({} retries) · UV: {}",
                    i.resident_count,
                    i.max_resident,
                    i.sign_counter,
                    if i.pin_set { "Set" } else { "Not set" },
                    i.pin_retries,
                    if i.biometric_uv_enabled { "On" } else { "Off" }
                ),
                None => "Connect a dongle to inspect FIDO2 passkeys.".to_string(),
            }));

        let mut creds_card = self
            .card()
            .flex()
            .flex_col()
            .gap_2()
            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Stored Passkeys"));

        if self.snap.fido_creds.is_empty() {
            creds_card = creds_card.child(div().text_xs().text_color(c_muted()).child("No resident passkeys stored on active dongle."));
        } else {
            for cred in &self.snap.fido_creds {
                let slot = cred.slot;
                let dev_opt = primary_id.clone();
                creds_card = creds_card.child(
                    div()
                        .p_2p5()
                        .rounded_md()
                        .bg(c_surface_hi())
                        .border_1()
                        .border_color(c_border())
                        .flex()
                        .items_center()
                        .justify_between()
                        .child(
                            div()
                                .flex()
                                .flex_col()
                                .child(div().text_sm().text_color(c_text()).child(cred.rp_id.clone()))
                                .child(div().text_xs().text_color(c_muted()).child(format!("Slot {slot} · {}", cred.user_name))),
                        )
                        .child(
                            Button::new(SharedString::from(format!("del-cred-{slot}")))
                                .label("Delete")
                                .danger()
                                .with_size(Size::XSmall)
                                .disabled(!connected)
                                .on_click(cx.listener(move |this, _, _, _| {
                                    if let Some(id) = &dev_opt {
                                        this.backend.send(BackendCmd::DeleteFidoCred {
                                            device_id: id.clone(),
                                            slot,
                                        });
                                    }
                                })),
                        ),
                );
            }
        }

        let pin_uv_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("FIDO2 PIN & User Verification"))
            .child(
                div()
                    .flex()
                    .gap_2()
                    .child(Input::new(&self.fido_pin_input).mask_toggle().cleanable(true))
                    .child(
                        Button::new("set-pin")
                            .label("Set / Clear PIN")
                            .primary()
                            .with_size(Size::Small)
                            .disabled(!connected)
                            .on_click(cx.listener(|this, _, window, cx| {
                                let Some(id) = this.snap.primary_target_id() else { return };
                                let pin = this.fido_pin_input.read(cx).value().to_string();
                                this.backend.send(BackendCmd::SetFidoPin { device_id: id, pin });
                                this.fido_pin_input.update(cx, |s, cx| s.set_value("", window, cx));
                            })),
                    ),
            )
            .child(
                Switch::new("fido-uv-switch")
                    .checked(info.map(|i| i.biometric_uv_enabled).unwrap_or(true))
                    .label("Enable Client-side User Verification (UV)")
                    .on_click(cx.listener(|this, val, _, _| {
                        if let Some(id) = this.snap.primary_target_id() {
                            this.backend.send(BackendCmd::SetFidoUv {
                                device_id: id,
                                enabled: *val,
                            });
                        }
                    })),
            );

        let backup_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Encrypted FIDO2 Backup (.ghostfido)"))
            .child(div().text_xs().text_color(c_muted()).child("Compatible with GHOST mobile app backups (AES-256-GCM + PBKDF2-SHA256)."))
            .child(Input::new(&self.fido_backup_pass_input).mask_toggle().cleanable(true))
            .child(
                Switch::new("fido-imp-clear")
                    .checked(self.fido_import_clear)
                    .label("Replace existing passkeys on import")
                    .on_click(cx.listener(|this, val, _, cx| {
                        this.fido_import_clear = *val;
                        cx.notify();
                    })),
            )
            .child(
                div()
                    .flex()
                    .gap_2()
                    .child(
                        Button::new("fido-export")
                            .label("Export Backup...")
                            .secondary()
                            .with_size(Size::Small)
                            .disabled(!connected)
                            .on_click(cx.listener(|this, _, window, cx| {
                                let Some(id) = this.snap.primary_target_id() else { return };
                                let pass = this.fido_backup_pass_input.read(cx).value().to_string();
                                if pass.is_empty() {
                                    return;
                                }
                                if let Some(path) = rfd::FileDialog::new()
                                    .set_file_name("ghost-fido-backup.ghostfido")
                                    .save_file()
                                {
                                    this.backend.send(BackendCmd::ExportFidoBackup {
                                        device_id: id,
                                        passphrase: pass,
                                        path,
                                    });
                                    this.fido_backup_pass_input.update(cx, |s, cx| s.set_value("", window, cx));
                                }
                            })),
                    )
                    .child(
                        Button::new("fido-import")
                            .label("Import Backup...")
                            .primary()
                            .with_size(Size::Small)
                            .disabled(!connected)
                            .on_click(cx.listener(|this, _, window, cx| {
                                let Some(id) = this.snap.primary_target_id() else { return };
                                let pass = this.fido_backup_pass_input.read(cx).value().to_string();
                                if pass.is_empty() {
                                    return;
                                }
                                if let Some(path) = rfd::FileDialog::new().pick_file() {
                                    this.backend.send(BackendCmd::ImportFidoBackup {
                                        device_id: id,
                                        passphrase: pass,
                                        path,
                                        clear_existing: this.fido_import_clear,
                                    });
                                    this.fido_backup_pass_input.update(cx, |s, cx| s.set_value("", window, cx));
                                }
                            })),
                    ),
            );

        div()
            .flex()
            .flex_col()
            .gap_4()
            .child(summary_card)
            .child(creds_card)
            .child(pin_uv_card)
            .child(backup_card)
    }

    fn render_settings_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let primary_id = self.snap.primary_target_id();
        let connected = !self.snap.connected_devices().is_empty();
        let ota_info = primary_id
            .as_ref()
            .and_then(|id| self.snap.ota_info.get(id))
            .cloned();

        let typing_settings = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Typing & Desktop Behavior"))
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_sm().text_color(c_text()).child(format!("Keystroke delay: {} ms", self.snap.settings.keystroke_delay_ms)))
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .child(
                                Button::new("delay-minus")
                                    .label("-1 ms")
                                    .secondary()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(|this, _, _, _| {
                                        let mut next = this.snap.settings.clone();
                                        next.keystroke_delay_ms = next.keystroke_delay_ms.saturating_sub(1).max(2);
                                        this.backend.send(BackendCmd::UpdateSettings(next));
                                    })),
                            )
                            .child(
                                Button::new("delay-plus")
                                    .label("+1 ms")
                                    .secondary()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(|this, _, _, _| {
                                        let mut next = this.snap.settings.clone();
                                        next.keystroke_delay_ms = (next.keystroke_delay_ms + 1).min(50);
                                        this.backend.send(BackendCmd::UpdateSettings(next));
                                    })),
                            ),
                    ),
            )
            .child(
                Switch::new("set-press-enter")
                    .checked(self.snap.settings.press_enter_after_typing)
                    .label("Press Enter after typing")
                    .on_click(cx.listener(|this, val, _, _| {
                        let mut next = this.snap.settings.clone();
                        next.press_enter_after_typing = *val;
                        this.backend.send(BackendCmd::UpdateSettings(next));
                    })),
            )
            .child(
                div()
                    .text_xs()
                    .text_color(if self.snap.hotkey_registered { c_ready() } else { c_muted() })
                    .child(if self.snap.hotkey_registered {
                        format!("Global shortcut active: {}", self.snap.settings.global_hotkey)
                    } else {
                        self.snap.hotkey_note.clone().unwrap_or_else(|| "Global shortcut unavailable".into())
                    }),
            );

        let led_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Dongle Status LED"))
            .child(
                div()
                    .flex()
                    .gap_2()
                    .children([
                        (0u8, "Normal"),
                        (1u8, "Activity Only"),
                        (2u8, "Off (Stealth)"),
                    ]
                    .into_iter()
                    .map(|(m, lbl)| {
                        let active = self.led_draft.mode == m;
                        Button::new(SharedString::from(format!("led-m-{m}")))
                            .label(lbl)
                            .with_variant(if active {
                                gpui_component::button::ButtonVariant::Primary
                            } else {
                                gpui_component::button::ButtonVariant::Secondary
                            })
                            .with_size(Size::Small)
                            .on_click(cx.listener(move |this, _, _, cx| {
                                this.led_draft.mode = m;
                                if let Some(id) = this.snap.primary_target_id() {
                                    this.backend.send(BackendCmd::SaveLedConfig {
                                        device_id: id,
                                        config: this.led_draft,
                                    });
                                }
                                cx.notify();
                            }))
                    })),
            );

        // GitHub Releases OTA Card (with top-right gear button!)
        let mut ota_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(
                                div()
                                    .text_sm()
                                    .font_weight(gpui::FontWeight::SEMIBOLD)
                                    .text_color(c_text())
                                    .child(format!(
                                        "Firmware Update OTA ({})",
                                        self.snap.settings.github_repo
                                    )),
                            )
                            .when(self.snap.settings.github_repo_private, |d| {
                                d.child(
                                    div()
                                        .text_xs()
                                        .text_color(if self.snap.has_github_token { c_ready() } else { c_warn() })
                                        .child("[Private]"),
                                )
                            }),
                    )
                    .child(
                        div()
                            .flex()
                            .gap_1p5()
                            .child(
                                Button::new("gh-refresh")
                                    .label("Check")
                                    .secondary()
                                    .with_size(Size::XSmall)
                                    .disabled(self.snap.checking_release)
                                    .on_click(cx.listener(|this, _, _, _| {
                                        this.backend.send(BackendCmd::CheckLatestRelease { force: true });
                                        this.backend.send(BackendCmd::RefreshOtaInfo(None));
                                    })),
                            )
                            .child(
                                Button::new("gh-src-gear")
                                    .label("Source ⚙")
                                    .ghost()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.gh_editor_open = !this.gh_editor_open;
                                        if this.gh_editor_open {
                                            this.gh_is_private = this.snap.settings.github_repo_private;
                                            this.gh_clear_token = false;
                                            this.gh_error = None;
                                            let r = this.snap.settings.github_repo.clone();
                                            this.gh_repo_input.update(cx, |s, cx| s.set_value(&r, window, cx));
                                        }
                                        cx.notify();
                                    })),
                            ),
                    ),
            );

        if self.gh_editor_open {
            ota_card = ota_card.child(
                div()
                    .p_3()
                    .rounded_md()
                    .bg(c_bg())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2()
                    .child(div().text_xs().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("GitHub Release Source"))
                    .child(Input::new(&self.gh_repo_input).cleanable(true))
                    .child(
                        Switch::new("gh-private-sw")
                            .checked(self.gh_is_private)
                            .label("Private repository (requires Contents: Read PAT)")
                            .on_click(cx.listener(|this, val, _, cx| {
                                this.gh_is_private = *val;
                                cx.notify();
                            })),
                    )
                    .when(self.gh_is_private, |d| {
                        d.child(Input::new(&self.gh_token_input).mask_toggle().cleanable(true))
                            .when(self.snap.has_github_token && !self.gh_clear_token, |d2| {
                                d2.child(
                                    Button::new("gh-clear-tok")
                                        .label("Clear saved token")
                                        .ghost()
                                        .with_size(Size::XSmall)
                                        .on_click(cx.listener(|this, _, window, cx| {
                                            this.gh_clear_token = true;
                                            this.gh_token_input.update(cx, |s, cx| s.set_value("", window, cx));
                                            cx.notify();
                                        })),
                                )
                            })
                    })
                    .when_some(self.gh_error.clone(), |d, e| {
                        d.child(div().text_xs().text_color(c_danger()).child(e))
                    })
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .child(
                                Button::new("gh-reset-repo")
                                    .label("Reset Default")
                                    .ghost()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        this.gh_repo_input.update(cx, |s, cx| {
                                            s.set_value(ota::DEFAULT_GITHUB_REPO, window, cx);
                                        });
                                        this.gh_error = None;
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("gh-save-src")
                                    .label("Save Source")
                                    .primary()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(|this, _, window, cx| {
                                        let repo = this.gh_repo_input.read(cx).value().trim().to_string();
                                        if !ota::is_valid_repo(&repo) {
                                            this.gh_error = Some("Enter repository as owner/repo".into());
                                            cx.notify();
                                            return;
                                        }
                                        let tok = this.gh_token_input.read(cx).value().trim().to_string();
                                        this.backend.send(BackendCmd::UpdateGithubSource {
                                            repo,
                                            is_private: this.gh_is_private,
                                            token: if tok.is_empty() { None } else { Some(tok) },
                                            clear_token: this.gh_clear_token,
                                        });
                                        this.gh_token_input.update(cx, |s, cx| s.set_value("", window, cx));
                                        this.gh_editor_open = false;
                                        cx.notify();
                                    })),
                            ),
                    ),
            );
        }

        let ota_status_text = if let Some(info) = &ota_info {
            format!(
                "Dongle: v{}.{} · {} · slot {} (OTA {})",
                info.fw_major,
                info.fw_minor,
                info.board_name(),
                info.slot_name(),
                if info.ota_supported { "ready" } else { "missing partitions" }
            )
        } else {
            "Connect a dongle to inspect its firmware version & board.".to_string()
        };

        ota_card = ota_card.child(div().text_xs().text_color(c_muted()).child(ota_status_text));

        if let Some(rel) = &self.snap.latest_release {
            let can_install = connected
                && !self.snap.ota_progress.active
                && ota_info.as_ref().map(|i| i.ota_supported && rel.asset_for_board(i.board_id).is_some()).unwrap_or(false);
            let is_newer = ota_info
                .as_ref()
                .map(|i| rel.is_newer_than(i.fw_major, i.fw_minor))
                .unwrap_or(false);
            let dev_opt = primary_id.clone();

            ota_card = ota_card.child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .text_xs()
                            .text_color(if is_newer { c_ready() } else { c_muted() })
                            .child(format!(
                                "Latest release: {} ({})",
                                rel.tag_name,
                                if is_newer { "Update available" } else { "Up to date" }
                            )),
                    )
                    .child(
                        Button::new("ota-install-gh")
                            .label(if is_newer {
                                format!("Download & Install v{}.{}", rel.major, rel.minor)
                            } else {
                                format!("Reinstall v{}.{}", rel.major, rel.minor)
                            })
                            .with_variant(if is_newer {
                                gpui_component::button::ButtonVariant::Primary
                            } else {
                                gpui_component::button::ButtonVariant::Secondary
                            })
                            .with_size(Size::Small)
                            .disabled(!can_install)
                            .on_click(cx.listener(move |this, _, _, _| {
                                if let Some(id) = &dev_opt {
                                    this.backend.send(BackendCmd::DownloadAndInstallOta(id.clone()));
                                }
                            })),
                    ),
            );
        } else if self.snap.no_release_published {
            ota_card = ota_card.child(div().text_xs().text_color(c_muted()).child("No accessible release found on GitHub (if repo is private, configure Source ⚙)."));
        } else if let Some(err) = &self.snap.release_error {
            ota_card = ota_card.child(div().text_xs().text_color(c_warn()).child(err.clone()));
        }

        if self.snap.ota_progress.active {
            let pct = if self.snap.ota_progress.total > 0 {
                (self.snap.ota_progress.transferred as f64 / self.snap.ota_progress.total as f64) * 100.0
            } else {
                0.0
            };
            ota_card = ota_card.child(
                div()
                    .text_xs()
                    .text_color(c_ready())
                    .child(format!(
                        "{}: {:.1}% ({} / {} bytes)",
                        self.snap.ota_progress.phase,
                        pct,
                        self.snap.ota_progress.transferred,
                        self.snap.ota_progress.total
                    )),
            );
        }

        ota_card = ota_card.child(
            Button::new("ota-local-bin")
                .label("Flash Local .bin File...")
                .secondary()
                .with_size(Size::Small)
                .disabled(!connected || self.snap.ota_progress.active)
                .on_click(cx.listener(|this, _, _, _| {
                    let Some(id) = this.snap.primary_target_id() else { return };
                    if let Some(path) = rfd::FileDialog::new()
                        .add_filter("Firmware binary", &["bin"])
                        .pick_file()
                    {
                        this.backend.send(BackendCmd::FlashLocalOta {
                            device_id: id,
                            path,
                        });
                    }
                })),
        );

        let mut desktop_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .text_sm()
                            .font_weight(gpui::FontWeight::SEMIBOLD)
                            .text_color(c_text())
                            .child(format!("Desktop App Update (v{})", env!("CARGO_PKG_VERSION"))),
                    )
                    .child(
                        Button::new("desktop-upd-check")
                            .label("Check")
                            .secondary()
                            .with_size(Size::XSmall)
                            .disabled(self.snap.checking_desktop_release || self.snap.desktop_update_progress.active)
                            .on_click(cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::CheckDesktopUpdate { force: true });
                            })),
                    ),
            );

        let desktop_status = if self.snap.desktop_update_restart_required {
            "Update applied to binary — restart ghost-desktop to run the new version.".to_string()
        } else if self.snap.desktop_update_progress.active {
            let p = &self.snap.desktop_update_progress;
            let pct = if p.total > 0 {
                (p.transferred * 100 / p.total).min(100)
            } else {
                0
            };
            format!("{} ({pct}%)", p.phase)
        } else if self.snap.checking_desktop_release {
            "Checking GitHub releases...".to_string()
        } else if let Some(rel) = &self.snap.latest_desktop_release {
            if rel.is_newer_than_current() {
                format!(
                    "Update available: v{} → v{} ({})",
                    env!("CARGO_PKG_VERSION"),
                    rel.version_string(),
                    rel.asset.name
                )
            } else {
                format!("Up to date (v{})", env!("CARGO_PKG_VERSION"))
            }
        } else {
            format!("No desktop binary release found for {}", crate::ota::current_desktop_asset_name())
        };
        desktop_card = desktop_card.child(
            div()
                .text_xs()
                .text_color(if self.snap.desktop_update_restart_required || self.snap.latest_desktop_release.as_ref().map(|r| r.is_newer_than_current()).unwrap_or(false) {
                    c_ready()
                } else {
                    c_muted()
                })
                .child(desktop_status),
        );
        if let Some(err) = &self.snap.desktop_release_error {
            desktop_card = desktop_card.child(div().text_xs().text_color(c_danger()).child(err.clone()));
        }
        if let Some(rel) = &self.snap.latest_desktop_release {
            if rel.is_newer_than_current() && !self.snap.desktop_update_restart_required {
                desktop_card = desktop_card.child(
                    Button::new("desktop-upd-apply")
                        .label(format!("Download & Install v{}", rel.version_string()))
                        .primary()
                        .with_size(Size::Small)
                        .disabled(self.snap.desktop_update_progress.active)
                        .on_click(cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::ApplyDesktopUpdate);
                        })),
                );
            }
        }

        let danger_card = self
            .card()
            .flex()
            .flex_col()
            .gap_2()
            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_danger()).child("Danger Zone — Dongle Reset"))
            .child(
                div()
                    .flex()
                    .flex_wrap()
                    .gap_4()
                    .child(Switch::new("rst-pair").checked(self.reset_pairing).label("Pairing Key").on_click(cx.listener(|t, v, _, cx| { t.reset_pairing = *v; cx.notify(); })))
                    .child(Switch::new("rst-led").checked(self.reset_led).label("LED Config").on_click(cx.listener(|t, v, _, cx| { t.reset_led = *v; cx.notify(); })))
                    .child(Switch::new("rst-fido").checked(self.reset_fido).label("FIDO2 Passkeys").on_click(cx.listener(|t, v, _, cx| { t.reset_fido = *v; cx.notify(); })))
                    .child(Switch::new("rst-stor").checked(self.reset_storage).label("Internal Storage").on_click(cx.listener(|t, v, _, cx| { t.reset_storage = *v; cx.notify(); }))),
            )
            .child(
                Button::new("rst-exec")
                    .label("Reset Selected Areas")
                    .danger()
                    .with_size(Size::Small)
                    .disabled(!connected || !(self.reset_pairing || self.reset_led || self.reset_fido || self.reset_storage))
                    .on_click(cx.listener(|this, _, _, cx| {
                        let Some(id) = this.snap.primary_target_id() else { return };
                        let mut flags = 0u8;
                        if this.reset_pairing { flags |= RESET_FLAG_PAIRING; }
                        if this.reset_led { flags |= RESET_FLAG_LED; }
                        if this.reset_fido { flags |= RESET_FLAG_FIDO; }
                        if this.reset_storage { flags |= RESET_FLAG_STORAGE; }
                        this.backend.send(BackendCmd::ResetDongle { device_id: id, flags });
                        this.reset_pairing = false;
                        this.reset_led = false;
                        this.reset_fido = false;
                        this.reset_storage = false;
                        cx.notify();
                    })),
            );

        div()
            .flex()
            .flex_col()
            .gap_4()
            .child(typing_settings)
            .child(led_card)
            .child(ota_card)
            .child(desktop_card)
            .child(danger_card)
    }

    fn render_quick_palette(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let q = self.quick_search_input.read(cx).value().trim().to_ascii_lowercase();
        let has_target = !self.snap.active_target_ids().is_empty();

        let mut results = div().flex().flex_col().gap_1p5();
        for p in self
            .snap
            .presets
            .iter()
            .filter(|p| q.is_empty() || p.name.to_ascii_lowercase().contains(&q))
            .take(6)
        {
            let pid = p.id.clone();
            results = results.child(
                div()
                    .id(SharedString::from(format!("qp-{}", p.id)))
                    .px_3()
                    .py_2()
                    .rounded_md()
                    .cursor_pointer()
                    .bg(c_surface_hi())
                    .hover(|s| s.bg(rgb(0x2A2A2A)))
                    .flex()
                    .items_center()
                    .justify_between()
                    .on_click(cx.listener(move |this, _, window, cx| {
                        if has_target {
                            this.backend.send(BackendCmd::RunPreset(pid.clone()));
                        }
                        this.quick_palette_open = false;
                        this.quick_search_input.update(cx, |s, cx| s.set_value("", window, cx));
                        cx.notify();
                    }))
                    .child(div().text_sm().text_color(c_text()).child(format!("[Preset] {}", p.name)))
                    .child(div().text_xs().text_color(c_muted()).child(p.summary())),
            );
        }

        for (idx, it) in self.filtered_vault_items(&q).into_iter().take(6).enumerate() {
            let item_clone = it.clone();
            results = results.child(
                div()
                    .id(SharedString::from(format!("qv-{idx}")))
                    .px_3()
                    .py_2()
                    .rounded_md()
                    .cursor_pointer()
                    .bg(c_surface_hi())
                    .hover(|s| s.bg(rgb(0x2A2A2A)))
                    .flex()
                    .items_center()
                    .justify_between()
                    .on_click(cx.listener(move |this, _, window, cx| {
                        if has_target {
                            this.type_vault_login_sequence(&item_clone);
                        }
                        this.quick_palette_open = false;
                        this.quick_search_input.update(cx, |s, cx| s.set_value("", window, cx));
                        cx.notify();
                    }))
                    .child(div().text_sm().text_color(c_text()).child(format!("[Vault] {}", it.name)))
                    .child(div().text_xs().text_color(c_muted()).child(it.username.clone())),
            );
        }

        div()
            .absolute()
            .inset_0()
            .bg(gpui::rgba(0x000000B0))
            .flex()
            .items_start()
            .justify_center()
            .pt(px(80.))
            .child(
                div()
                    .w(px(560.))
                    .p_4()
                    .rounded_xl()
                    .bg(c_surface())
                    .border_1()
                    .border_color(rgb(0x404040))
                    .flex()
                    .flex_col()
                    .gap_3()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .justify_between()
                            .child(div().text_sm().font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Quick Type Palette"))
                            .child(
                                Button::new("close-qp")
                                    .label("Close")
                                    .ghost()
                                    .with_size(Size::XSmall)
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.quick_palette_open = false;
                                        cx.notify();
                                    })),
                            ),
                    )
                    .child(Input::new(&self.quick_search_input).cleanable(true))
                    .child(results),
            )
    }
}

impl Render for GhostDesktopApp {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let content = match self.tab {
            NavTab::Type => self.render_type_tab(cx).into_any_element(),
            NavTab::Vault => self.render_vault_tab(cx).into_any_element(),
            NavTab::Devices => self.render_devices_tab(cx).into_any_element(),
            NavTab::Passkeys => self.render_passkeys_tab(cx).into_any_element(),
            NavTab::Settings => self.render_settings_tab(cx).into_any_element(),
        };

        div()
            .relative()
            .size_full()
            .bg(c_bg())
            .text_color(c_text())
            .flex()
            .child(self.render_sidebar(cx))
            .child(
                div()
                    .flex_1()
                    .h_full()
                    .flex()
                    .flex_col()
                    .justify_between()
                    .child(
                        div()
                            .id("main-scroll")
                            .flex_1()
                            .overflow_y_scroll()
                            .p_5()
                            .flex()
                            .flex_col()
                            .gap_4()
                            .child(self.render_banners(cx))
                            .child(content),
                    )
                    .child(
                        div()
                            .px_5()
                            .py_2()
                            .border_t_1()
                            .border_color(c_border())
                            .bg(rgb(0x0D0D0D))
                            .text_xs()
                            .text_color(c_muted())
                            .child(self.snap.status_message.clone()),
                    ),
            )
            .when(self.quick_palette_open, |d| {
                d.child(self.render_quick_palette(cx))
            })
    }
}
