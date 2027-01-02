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
    input::{Input, InputEvent, InputState},
    switch::Switch,
    Disableable as _, Sizable, Size, TitleBar,
};

use crate::backend::{BackendCmd, BackendHandle};
use crate::keymap::built_in_layouts;
use crate::models::{
    DesktopSnapshot, LedConfigModel, MacroPreset, PresetStep, PresetStepKind, PresetTargetType,
    VaultLoginItem,
};
use crate::os_input::PermissionState;
use crate::ota;
use crate::tray::DesktopShellEvent;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NavTab {
    Type,
    Deck,
    Vault,
    Link,
    Devices,
    Passkeys,
    Settings,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SettingsSubTab {
    General,
    Dongle,
    Updates,
    Danger,
}

fn c_bg() -> gpui::Rgba {
    rgb(0x09090B)
}
fn c_rail() -> gpui::Rgba {
    rgb(0x0D0D11)
}
fn c_surface() -> gpui::Rgba {
    rgb(0x121217)
}
fn c_surface_hi() -> gpui::Rgba {
    rgb(0x1A1A22)
}
fn c_border() -> gpui::Rgba {
    rgb(0x22222B)
}
fn c_text() -> gpui::Rgba {
    rgb(0xF4F4F6)
}
fn c_muted() -> gpui::Rgba {
    rgb(0x8E8E9B)
}

fn svg_icon(path: &'static str, size_px: f32, color: gpui::Rgba) -> gpui::Svg {
    gpui::svg()
        .path(path)
        .flex_shrink_0()
        .size(px(size_px))
        .text_color(color)
}

fn window_radii(window: &Window) -> gpui::Corners<gpui::Pixels> {
    match window.window_decorations() {
        gpui::Decorations::Client { tiling } => {
            let r = |rounded: bool| if rounded { px(14.) } else { px(0.) };
            gpui::Corners {
                top_left: r(!tiling.top && !tiling.left),
                top_right: r(!tiling.top && !tiling.right),
                bottom_left: r(!tiling.bottom && !tiling.left),
                bottom_right: r(!tiling.bottom && !tiling.right),
            }
        }
        gpui::Decorations::Server => gpui::Corners::default(),
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
#[allow(dead_code)]
enum BtnStyle {
    Primary,
    Secondary,
    Ghost,
    Danger,
}

fn btn_colors(
    style: BtnStyle,
) -> (
    gpui::Rgba,
    gpui::Rgba,
    gpui::Rgba,
    gpui::Rgba,
    gpui::Rgba,
) {
    // (bg, border, fg, hover_bg, hover_border)
    match style {
        BtnStyle::Primary => (
            rgb(0xF4F4F6),
            rgb(0xF4F4F6),
            rgb(0x09090B),
            rgb(0xE2E2E8),
            rgb(0xE2E2E8),
        ),
        BtnStyle::Secondary => (
            rgb(0x181820),
            rgb(0x2A2A37),
            rgb(0xEAEAF0),
            rgb(0x22222E),
            rgb(0x3A3A4B),
        ),
        BtnStyle::Ghost => (
            rgb(0x121218),
            rgb(0x22222D),
            rgb(0xA4A4B2),
            rgb(0x1B1B24),
            rgb(0x30303E),
        ),
        BtnStyle::Danger => (
            rgb(0x281316),
            rgb(0x4D1E24),
            rgb(0xF87171),
            rgb(0x38191D),
            rgb(0x6B2730),
        ),
    }
}

fn styled_input(state: &Entity<InputState>) -> Input {
    Input::new(state)
        .with_size(Size::Large)
        .text_size(px(13.))
        .rounded(px(9.))
        .bg(rgb(0x0D0D12))
}

fn field_group(label: &'static str, control: impl IntoElement) -> gpui::Div {
    div()
        .flex()
        .flex_col()
        .gap_1p5()
        .child(
            div()
                .text_size(px(11.5))
                .font_weight(gpui::FontWeight::MEDIUM)
                .text_color(c_muted())
                .child(label),
        )
        .child(control)
}

fn ui_btn_sized(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
    icon_path: Option<&'static str>,
    style: BtnStyle,
    disabled: bool,
    height_px: f32,
    icon_px: f32,
    font_px: f32,
    weight: gpui::FontWeight,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    let (bg, border, fg, hover_bg, hover_border) = btn_colors(style);
    div()
        .id(id)
        .h(px(height_px))
        .px(px(if height_px <= 30. {
            10.
        } else if height_px >= 40. {
            16.
        } else {
            14.
        }))
        .rounded(px(if height_px <= 30. {
            8.
        } else if height_px >= 40. {
            10.
        } else {
            9.
        }))
        .bg(bg)
        .border_1()
        .border_color(border)
        .flex()
        .items_center()
        .justify_center()
        .gap_1p5()
        .flex_shrink_0()
        .when(disabled, |d| d.opacity(0.42))
        .when(!disabled, |d| {
            d.cursor_pointer()
                .hover(move |s| s.bg(hover_bg).border_color(hover_border))
                .on_click(on_click)
        })
        .when_some(icon_path, |d, p| d.child(svg_icon(p, icon_px, fg)))
        .child(
            div()
                .text_size(px(font_px))
                .font_weight(weight)
                .text_color(fg)
                .child(label.into()),
        )
}

fn ui_btn(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
    icon_path: Option<&'static str>,
    style: BtnStyle,
    disabled: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    ui_btn_sized(
        id,
        label,
        icon_path,
        style,
        disabled,
        36.,
        14.,
        12.5,
        gpui::FontWeight::MEDIUM,
        on_click,
    )
}

fn ui_btn_sm(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
    icon_path: Option<&'static str>,
    style: BtnStyle,
    disabled: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    ui_btn_sized(
        id,
        label,
        icon_path,
        style,
        disabled,
        30.,
        13.,
        12.,
        gpui::FontWeight::MEDIUM,
        on_click,
    )
}

fn ui_btn_input_h(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
    icon_path: Option<&'static str>,
    style: BtnStyle,
    disabled: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    ui_btn_sized(
        id,
        label,
        icon_path,
        style,
        disabled,
        40.,
        14.,
        12.5,
        gpui::FontWeight::MEDIUM,
        on_click,
    )
}

fn ui_btn_full(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
    icon_path: Option<&'static str>,
    style: BtnStyle,
    disabled: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    ui_btn_sized(
        id,
        label,
        icon_path,
        style,
        disabled,
        40.,
        15.,
        13.,
        gpui::FontWeight::SEMIBOLD,
        on_click,
    )
    .w_full()
}

fn seg_bar() -> gpui::Div {
    div()
        .p_1()
        .rounded(px(10.))
        .bg(rgb(0x0B0B0F))
        .border_1()
        .border_color(c_border())
        .flex()
        .items_center()
        .gap_1()
}

fn seg_item(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
    icon_path: Option<&'static str>,
    active: bool,
    grow: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    let fg = if active { c_text() } else { c_muted() };
    div()
        .id(id)
        .h(px(30.))
        .px_3()
        .rounded(px(7.))
        .when(grow, |d| d.flex_1())
        .border_1()
        .bg(if active {
            rgb(0x23232F)
        } else {
            rgb(0x0B0B0F)
        })
        .border_color(if active {
            rgb(0x363648)
        } else {
            rgb(0x0B0B0F)
        })
        .flex()
        .items_center()
        .justify_center()
        .gap_1p5()
        .cursor_pointer()
        .when(!active, |d| d.hover(|s| s.bg(rgb(0x16161F)).text_color(c_text())))
        .on_click(on_click)
        .when_some(icon_path, |d, p| d.child(svg_icon(p, 13., fg)))
        .child(
            div()
                .text_size(px(12.))
                .font_weight(if active {
                    gpui::FontWeight::MEDIUM
                } else {
                    gpui::FontWeight::NORMAL
                })
                .text_color(fg)
                .child(label.into()),
        )
}

fn chip_btn(
    id: impl Into<gpui::ElementId>,
    label: impl Into<SharedString>,
    active: bool,
    disabled: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    let (bg, border, fg) = if active {
        (rgb(0x242432), rgb(0x52526A), c_text())
    } else {
        (rgb(0x14141B), rgb(0x242430), c_muted())
    };
    div()
        .id(id)
        .h(px(30.))
        .px_3()
        .rounded(px(8.))
        .bg(bg)
        .border_1()
        .border_color(border)
        .flex()
        .items_center()
        .justify_center()
        .flex_shrink_0()
        .when(disabled, |d| d.opacity(0.42))
        .when(!disabled, |d| {
            d.cursor_pointer()
                .hover(move |s| {
                    s.bg(if active {
                        rgb(0x2B2B3B)
                    } else {
                        rgb(0x1D1D27)
                    })
                    .border_color(if active {
                        rgb(0x636380)
                    } else {
                        rgb(0x343446)
                    })
                })
                .on_click(on_click)
        })
        .child(
            div()
                .text_size(px(12.))
                .font_weight(if active {
                    gpui::FontWeight::MEDIUM
                } else {
                    gpui::FontWeight::NORMAL
                })
                .text_color(fg)
                .child(label.into()),
        )
}

fn card_header(
    icon_path: &'static str,
    title: impl Into<SharedString>,
    subtitle: Option<SharedString>,
) -> gpui::Div {
    div()
        .flex()
        .items_center()
        .gap_2p5()
        .min_w_0()
        .child(
            div()
                .size(px(28.))
                .rounded(px(8.))
                .bg(rgb(0x181821))
                .border_1()
                .border_color(rgb(0x262634))
                .flex_shrink_0()
                .flex()
                .items_center()
                .justify_center()
                .child(svg_icon(icon_path, 14., c_muted())),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap_0p5()
                .min_w_0()
                .child(
                    div()
                        .text_size(px(13.5))
                        .font_weight(gpui::FontWeight::SEMIBOLD)
                        .text_color(c_text())
                        .child(title.into()),
                )
                .when_some(subtitle, |d, sub| {
                    d.child(
                        div()
                            .text_size(px(11.5))
                            .text_color(c_muted())
                            .child(sub),
                    )
                }),
        )
}

fn empty_state(
    icon_path: &'static str,
    title: &'static str,
    subtitle: &'static str,
) -> gpui::Div {
    div()
        .py_5()
        .px_4()
        .rounded(px(10.))
        .bg(rgb(0x0E0E13))
        .border_1()
        .border_color(rgb(0x1D1D26))
        .flex()
        .flex_col()
        .items_center()
        .justify_center()
        .gap_1p5()
        .child(
            div()
                .size(px(34.))
                .rounded(px(10.))
                .bg(rgb(0x171720))
                .border_1()
                .border_color(rgb(0x252533))
                .flex()
                .items_center()
                .justify_center()
                .child(svg_icon(icon_path, 16., rgb(0x6E6E80))),
        )
        .child(
            div()
                .text_size(px(12.5))
                .font_weight(gpui::FontWeight::MEDIUM)
                .text_color(c_text())
                .child(title),
        )
        .child(
            div()
                .text_size(px(11.5))
                .text_color(c_muted())
                .child(subtitle),
        )
}

fn icon_btn(
    id: impl Into<gpui::ElementId>,
    icon_path: &'static str,
    size_px: f32,
    style: BtnStyle,
    disabled: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    let (bg, border, fg, hover_bg, hover_border) = btn_colors(style);
    div()
        .id(id)
        .size(px(size_px))
        .rounded(px(10.))
        .bg(bg)
        .border_1()
        .border_color(border)
        .flex()
        .items_center()
        .justify_center()
        .flex_shrink_0()
        .when(disabled, |d| d.opacity(0.42))
        .when(!disabled, |d| {
            d.cursor_pointer()
                .hover(move |s| s.bg(hover_bg).border_color(hover_border))
                .on_click(on_click)
        })
        .child(svg_icon(icon_path, (size_px * 0.44).round(), fg))
}

fn action_tile(
    id: impl Into<gpui::ElementId>,
    icon_path: &'static str,
    title: impl Into<SharedString>,
    subtitle: Option<String>,
    primary: bool,
    disabled: bool,
    on_click: impl Fn(&gpui::ClickEvent, &mut Window, &mut gpui::App) + 'static,
) -> gpui::Stateful<gpui::Div> {
    let (bg, border, fg, hover_bg, hover_border) = if primary {
        btn_colors(BtnStyle::Primary)
    } else {
        (
            rgb(0x16161D),
            rgb(0x252531),
            rgb(0xF0F0F4),
            rgb(0x20202B),
            rgb(0x363648),
        )
    };
    let sub_color = if primary { rgb(0x3F3F46) } else { c_muted() };
    div()
        .id(id)
        .h(px(74.))
        .p_3()
        .rounded(px(12.))
        .bg(bg)
        .border_1()
        .border_color(border)
        .flex()
        .flex_col()
        .items_center()
        .justify_center()
        .gap_1p5()
        .when(disabled, |d| d.opacity(0.42))
        .when(!disabled, |d| {
            d.cursor_pointer()
                .hover(move |s| s.bg(hover_bg).border_color(hover_border))
                .on_click(on_click)
        })
        .child(svg_icon(icon_path, 19., fg))
        .child(
            div()
                .text_size(px(12.))
                .font_weight(gpui::FontWeight::MEDIUM)
                .text_color(fg)
                .child(title.into()),
        )
        .when_some(subtitle, |d, s| {
            d.child(
                div()
                    .text_size(px(10.5))
                    .text_color(sub_color)
                    .child(s),
            )
        })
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
    sidebar_expanded: bool,
    settings_subtab: SettingsSubTab,

    // Type & Presets inputs
    type_input: Entity<InputState>,
    preset_editor_open: bool,
    preset_edit_id: Option<String>,
    preset_name_input: Entity<InputState>,
    preset_user_input: Entity<InputState>,
    preset_secret_input: Entity<InputState>,
    preset_add_tab: bool,
    preset_add_enter: bool,
    preset_target_type: PresetTargetType,
    preset_target_id: Option<String>,
    preset_target_label: Option<String>,

    // GHOST Link inputs
    link_register_mode: bool,
    link_server_input: Entity<InputState>,
    link_access_key_input: Entity<InputState>,
    link_name_input: Entity<InputState>,
    link_email_input: Entity<InputState>,
    link_pass_input: Entity<InputState>,
    link_otp_input: Entity<InputState>,
    link_remote_text_input: Entity<InputState>,
    link_remote_enter: bool,
    link_device_rename_input: Entity<InputState>,

    // Vault inputs
    vault_keepass_mode: bool,
    kp_path: Option<std::path::PathBuf>,
    kp_keyfile_path: Option<std::path::PathBuf>,
    kp_pass_input: Entity<InputState>,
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
        let kp_pass_input = cx.new(|cx| InputState::new(window, cx).placeholder("KeePass master password").masked(true));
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

        let link_srv = snap.settings.link_server_url.clone();
        let link_dev_name = snap.settings.link_device_name.clone();
        let link_server_input = cx.new(|cx| InputState::new(window, cx).default_value(link_srv).placeholder("https://ghost.martinskarda.cz"));
        let link_access_key_input = cx.new(|cx| InputState::new(window, cx).placeholder("Access key (optional on default server)").masked(true));
        let link_name_input = cx.new(|cx| InputState::new(window, cx).placeholder("Display name"));
        let link_email_input = cx.new(|cx| InputState::new(window, cx).placeholder("Email"));
        let link_pass_input = cx.new(|cx| InputState::new(window, cx).placeholder("Password").masked(true));
        let link_otp_input = cx.new(|cx| InputState::new(window, cx).placeholder("6-digit verification code"));
        let link_remote_text_input = cx.new(|cx| InputState::new(window, cx).placeholder("Password or text to send E2EE...").masked(true));
        let link_device_rename_input = cx.new(|cx| InputState::new(window, cx).default_value(link_dev_name).placeholder("This PC name"));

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
        let mut last_totp_sec = 0u64;
        cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor().timer(Duration::from_millis(75)).await;
                let cur_ver = backend_watch.version();
                let now_sec = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_secs())
                    .unwrap_or(0);
                let tick_totp = now_sec != last_totp_sec;
                let mut shell_events = Vec::new();
                if let Ok(guard) = shell_rx.try_lock() {
                    while let Ok(ev) = guard.try_recv() {
                        shell_events.push(ev);
                    }
                }
                if cur_ver == last_version && shell_events.is_empty() && !tick_totp {
                    continue;
                }
                if cur_ver == last_version && shell_events.is_empty() && tick_totp {
                    last_totp_sec = now_sec;
                    let ok = this.update(cx, |view, cx| {
                        if view.tab == NavTab::Vault && view.snap.vault_unlocked {
                            cx.notify();
                        }
                    });
                    if ok.is_err() {
                        break;
                    }
                    continue;
                }
                last_totp_sec = now_sec;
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
            sidebar_expanded: false,
            settings_subtab: SettingsSubTab::General,
            type_input,
            preset_editor_open: false,
            preset_edit_id: None,
            preset_name_input,
            preset_user_input,
            preset_secret_input,
            preset_add_tab: true,
            preset_add_enter: true,
            preset_target_type: PresetTargetType::Active,
            preset_target_id: None,
            preset_target_label: None,
            link_register_mode: false,
            link_server_input,
            link_access_key_input,
            link_name_input,
            link_email_input,
            link_pass_input,
            link_otp_input,
            link_remote_text_input,
            link_remote_enter: true,
            link_device_rename_input,
            vault_keepass_mode: false,
            kp_path: None,
            kp_keyfile_path: None,
            kp_pass_input,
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
            target_type: PresetTargetType::Active,
            target_id: None,
            target_label: None,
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
            .rounded(px(16.))
            .bg(c_surface())
            .border_1()
            .border_color(c_border())
    }

    fn render_title_bar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let connected = self.snap.connected_devices();
        let link_live = self.snap.link_state.active_session.is_some();
        let link_on = self.snap.link_state.inbox_connected;
        let (dot_color, status_text) = if !connected.is_empty() {
            (c_ready(), format!("{} dongle(s)", connected.len()))
        } else if link_live {
            (c_ready(), "Link live".to_string())
        } else if link_on {
            (c_ready(), "Link online".to_string())
        } else {
            (c_muted(), "No dongle".to_string())
        };

        TitleBar::new()
            .child(
                div()
                    .w_full()
                    .pr_2()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2p5()
                            .child(svg_icon("icons/ghost.svg", 15., c_text()))
                            .child(
                                div()
                                    .text_xs()
                                    .font_weight(gpui::FontWeight::SEMIBOLD)
                                    .text_color(c_text())
                                    .child("GHOST"),
                            )
                            .child(
                                div()
                                    .px_2()
                                    .py_0p5()
                                    .rounded(px(999.))
                                    .bg(c_surface_hi())
                                    .border_1()
                                    .border_color(c_border())
                                    .flex()
                                    .items_center()
                                    .gap_1p5()
                                    .child(
                                        div()
                                            .size(px(6.))
                                            .rounded(px(999.))
                                            .bg(dot_color),
                                    )
                                    .child(
                                        div()
                                            .text_xs()
                                            .text_color(c_muted())
                                            .child(status_text),
                                    ),
                            ),
                    )
                    .child(
                        div()
                            .id("titlebar-quick-search")
                            .px_2p5()
                            .py_1()
                            .rounded(px(8.))
                            .bg(c_surface())
                            .border_1()
                            .border_color(c_border())
                            .cursor_pointer()
                            .flex()
                            .items_center()
                            .gap_2()
                            .hover(|s| s.bg(c_surface_hi()))
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.quick_palette_open = true;
                                cx.notify();
                            }))
                            .child(svg_icon("icons/search.svg", 12., c_muted()))
                            .child(
                                div()
                                    .text_xs()
                                    .text_color(c_muted())
                                    .child(format!("Quick Type · {}", self.snap.settings.global_hotkey)),
                            ),
                    ),
            )
    }

    fn render_sidebar(&self, bottom_left: gpui::Pixels, cx: &mut Context<Self>) -> impl IntoElement {
        let expanded = self.sidebar_expanded;
        let has_update = self.snap.has_any_update();
        let link_dot = if self.snap.link_state.active_session.is_some()
            || self.snap.link_state.inbox_connected
        {
            Some(c_ready())
        } else if self.snap.local_input_status.permission == PermissionState::Locked {
            Some(c_warn())
        } else {
            None
        };

        let nav_item = |id: &'static str,
                        icon_path: &'static str,
                        label: &'static str,
                        tab: NavTab,
                        dot: Option<gpui::Rgba>| {
            let active = self.tab == tab;
            let fg = if active { c_text() } else { c_muted() };
            div()
                .id(id)
                .relative()
                .h(px(38.))
                .when(expanded, |d| d.px_3().justify_start().gap_2p5())
                .when(!expanded, |d| d.justify_center())
                .rounded(px(12.))
                .cursor_pointer()
                .flex()
                .items_center()
                .when(active, |d| {
                    d.bg(c_surface_hi())
                        .border_1()
                        .border_color(rgb(0x2B2B38))
                        .child(
                            div()
                                .absolute()
                                .left(px(0.))
                                .top(px(10.))
                                .w(px(3.))
                                .h(px(18.))
                                .rounded(px(999.))
                                .bg(c_text()),
                        )
                })
                .hover(|s| s.bg(c_surface_hi()))
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.tab = tab;
                    if tab == NavTab::Passkeys {
                        this.backend.send(BackendCmd::RefreshFido(None));
                    } else if tab == NavTab::Devices {
                        this.backend.send(BackendCmd::RefreshDongleSlots(None));
                        this.backend.send(BackendCmd::RefreshUsbIdentity(None));
                    } else if tab == NavTab::Link {
                        this.backend.send(BackendCmd::RecheckLocalInputPermission);
                        if this.snap.link_state.signed_in {
                            this.backend.send(BackendCmd::LinkRefreshDevices);
                        }
                    } else if tab == NavTab::Settings {
                        this.backend.send(BackendCmd::RefreshOtaInfo(None));
                        this.backend.send(BackendCmd::RefreshLed(None));
                        this.backend.send(BackendCmd::RefreshBackgroundStatus);
                    }
                    cx.notify();
                }))
                .child(svg_icon(icon_path, 17., fg))
                .when(expanded, |d| {
                    d.child(
                        div()
                            .flex_1()
                            .text_xs()
                            .font_weight(if active {
                                gpui::FontWeight::MEDIUM
                            } else {
                                gpui::FontWeight::NORMAL
                            })
                            .text_color(fg)
                            .child(label),
                    )
                })
                .when_some(dot, |d, color| {
                    if expanded {
                        d.child(div().size(px(7.)).rounded(px(999.)).bg(color))
                    } else {
                        d.child(
                            div()
                                .absolute()
                                .top(px(7.))
                                .right(px(7.))
                                .size(px(6.))
                                .rounded(px(999.))
                                .bg(color),
                        )
                    }
                })
        };

        div()
            .w(px(if expanded { 206. } else { 60. }))
            .h_full()
            .p_2()
            .bg(c_rail())
            .rounded_bl(bottom_left)
            .border_r_1()
            .border_color(c_border())
            .flex()
            .flex_col()
            .justify_between()
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_1()
                    .child(
                        div()
                            .id("rail-toggle")
                            .h(px(34.))
                            .when(expanded, |d| d.px_3().justify_between())
                            .when(!expanded, |d| d.justify_center())
                            .rounded(px(10.))
                            .cursor_pointer()
                            .flex()
                            .items_center()
                            .hover(|s| s.bg(c_surface_hi()))
                            .on_click(cx.listener(|this, _, _, cx| {
                                this.sidebar_expanded = !this.sidebar_expanded;
                                cx.notify();
                            }))
                            .when(expanded, |d| {
                                d.child(
                                    div()
                                        .text_xs()
                                        .font_weight(gpui::FontWeight::MEDIUM)
                                        .text_color(c_muted())
                                        .child("Collapse"),
                                )
                            })
                            .child(svg_icon(
                                if expanded {
                                    "icons/chevron-left.svg"
                                } else {
                                    "icons/chevron-right.svg"
                                },
                                15.,
                                c_muted(),
                            )),
                    )
                    .child(div().h(px(1.)).bg(c_border()).my_1p5())
                    .child(nav_item(
                        "nav-type",
                        "icons/keyboard.svg",
                        "Type & Presets",
                        NavTab::Type,
                        None,
                    ))
                    .child(nav_item(
                        "nav-deck",
                        "icons/layout-grid.svg",
                        "Deck & Media",
                        NavTab::Deck,
                        None,
                    ))
                    .child(nav_item(
                        "nav-vault",
                        "icons/shield.svg",
                        "Vault & 2FA",
                        NavTab::Vault,
                        None,
                    ))
                    .child(nav_item(
                        "nav-link",
                        "icons/link-2.svg",
                        "GHOST Link",
                        NavTab::Link,
                        link_dot,
                    ))
                    .child(nav_item(
                        "nav-devices",
                        "icons/bluetooth.svg",
                        "Devices",
                        NavTab::Devices,
                        None,
                    ))
                    .child(nav_item(
                        "nav-fido",
                        "icons/key-round.svg",
                        "Passkeys",
                        NavTab::Passkeys,
                        None,
                    )),
            )
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_1()
                    .child(div().h(px(1.)).bg(c_border()).my_1())
                    .child(nav_item(
                        "nav-settings",
                        "icons/settings.svg",
                        "Settings",
                        NavTab::Settings,
                        if has_update { Some(c_ready()) } else { None },
                    )),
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
                    .rounded(px(14.))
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
                            .child(ui_btn_sm(
                                "fido-deny",
                                "Deny",
                                Some("icons/x.svg"),
                                BtnStyle::Danger,
                                false,
                                cx.listener(move |this, _, _, _| {
                                    this.backend.send(BackendCmd::RespondFidoPrompt {
                                        device_id: dev_id.clone(),
                                        decision: FidoDecision::Denied,
                                    });
                                }),
                            ))
                            .child(ui_btn_sm(
                                "fido-approve",
                                "Approve",
                                Some("icons/check.svg"),
                                BtnStyle::Primary,
                                false,
                                cx.listener(move |this, _, _, _| {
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
                                }),
                            )),
                    ),
            );
        }

        if let Some(pair) = &self.snap.active_pairing {
            col = col.child(
                div()
                    .p_3()
                    .rounded(px(14.))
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
                    .rounded(px(14.))
                    .bg(rgb(0x3F1215))
                    .border_1()
                    .border_color(c_danger())
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(div().text_xs().text_color(c_text()).child(err.clone()))
                    .child(ui_btn_sm(
                        "dismiss-err",
                        "Dismiss",
                        Some("icons/x.svg"),
                        BtnStyle::Ghost,
                        false,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::ClearError);
                        }),
                    )),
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
                    .gap_3()
                    .child(card_header(
                        "icons/usb.svg",
                        "No GHOST Dongle connected",
                        Some(
                            if self.snap.paired_devices.is_empty() {
                                "Open Devices tab to pair your ESP32-S3 dongle".to_string()
                            } else {
                                format!(
                                    "Plug dongle into target PC to auto-connect · {} paired",
                                    self.snap.paired_devices.len()
                                )
                            }
                            .into(),
                        ),
                    ))
                    .child(ui_btn_sm(
                        "goto-devices",
                        if self.snap.paired_devices.is_empty() {
                            "Pair Dongle"
                        } else {
                            "Reconnect"
                        },
                        Some(if self.snap.paired_devices.is_empty() {
                            "icons/bluetooth.svg"
                        } else {
                            "icons/refresh-cw.svg"
                        }),
                        BtnStyle::Secondary,
                        false,
                        cx.listener(|this, _, _, cx| {
                            if this.snap.paired_devices.is_empty() {
                                this.tab = NavTab::Devices;
                                this.backend.send(BackendCmd::ScanBle);
                            } else {
                                this.backend.send(BackendCmd::TriggerAutoConnect);
                            }
                            cx.notify();
                        }),
                    )),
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
                        .h(px(32.))
                        .px_3()
                        .rounded(px(9.))
                        .cursor_pointer()
                        .bg(if selected {
                            rgb(0x242432)
                        } else {
                            rgb(0x14141B)
                        })
                        .border_1()
                        .border_color(if selected {
                            rgb(0x52526A)
                        } else {
                            c_border()
                        })
                        .flex()
                        .items_center()
                        .gap_2()
                        .on_click(cx.listener(move |this, _, _, _| {
                            this.backend.send(BackendCmd::ToggleTarget(id.clone()));
                        }))
                        .child(div().w(px(7.)).h(px(7.)).rounded_full().bg(dot))
                        .child(
                            div()
                                .text_size(px(12.))
                                .font_weight(gpui::FontWeight::MEDIUM)
                                .text_color(if selected { c_text() } else { c_muted() })
                                .child(format!(
                                    "{} · {}",
                                    dev.display_name(),
                                    if st.usb_ready { "USB Ready" } else { "USB Wait" }
                                )),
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
                        .child(card_header(
                            "icons/usb.svg",
                            format!("Connected Dongles ({}/{})", active_ids.len(), connected.len()),
                            None,
                        ))
                        .when(connected.len() > 1, |d| {
                            d.child(ui_btn_sm(
                                "sel-all",
                                "Toggle All",
                                None,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::SelectAllTargets);
                                }),
                            ))
                        }),
                )
                .child(pills)
        };

        let mut layout_row = div().flex().flex_wrap().gap_1p5();
        for lay in layouts {
            let selected = self.snap.settings.default_layout_id == lay.id;
            let lid = lay.id.to_string();
            layout_row = layout_row.child(chip_btn(
                SharedString::from(format!("lay-{}", lay.id)),
                lay.name,
                selected,
                false,
                cx.listener(move |this, _, _, _| {
                    let mut next = this.snap.settings.clone();
                    next.default_layout_id = lid.clone();
                    this.backend.send(BackendCmd::UpdateSettings(next));
                }),
            ));
        }

        let typing_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(card_header(
                "icons/keyboard.svg",
                "Type Secret or Text",
                Some("Sent directly to the selected target PC as USB HID keystrokes.".into()),
            ))
            .child(
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .child(styled_input(&self.type_input).mask_toggle().cleanable(true)),
                    )
                    .child(ui_btn_input_h(
                        "btn-type-now",
                        if self.snap.busy_typing {
                            "Typing..."
                        } else {
                            "Send"
                        },
                        Some("icons/send.svg"),
                        BtnStyle::Primary,
                        active_ids.is_empty() || self.snap.busy_typing,
                        cx.listener(|this, _, window, cx| {
                            this.submit_manual_type(window, cx);
                        }),
                    ))
                    .when(self.snap.busy_typing, |d| {
                        d.child(ui_btn_input_h(
                            "btn-abort",
                            "Abort",
                            Some("icons/x.svg"),
                            BtnStyle::Danger,
                            false,
                            cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::AbortTyping);
                            }),
                        ))
                    }),
            )
            .child(field_group("Keyboard Layout", layout_row));

        let mut presets_grid = div().flex().flex_col().gap_2();
        for p in &self.snap.presets {
            let pid_run = p.id.clone();
            let pid_del = p.id.clone();
            let can_run = match p.target_type {
                PresetTargetType::LinkDevice => self.snap.link_state.signed_in,
                PresetTargetType::Dongle => p
                    .target_id
                    .as_ref()
                    .and_then(|id| self.snap.runtime_states.get(id))
                    .map(|st| st.authenticated)
                    .unwrap_or(false),
                PresetTargetType::Active => !active_ids.is_empty(),
            };
            let target_badge = match p.target_type {
                PresetTargetType::Active => None,
                PresetTargetType::Dongle => Some(format!(
                    "Dongle: {}",
                    p.target_label.as_deref().unwrap_or("Paired")
                )),
                PresetTargetType::LinkDevice => Some(format!(
                    "Link: {}",
                    p.target_label.as_deref().unwrap_or("Device")
                )),
            };
            presets_grid = presets_grid.child(
                div()
                    .p_3()
                    .rounded(px(11.))
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2p5()
                    .child(
                        div()
                            .flex()
                            .items_start()
                            .justify_between()
                            .gap_2()
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_0p5()
                                    .min_w_0()
                                    .child(
                                        div()
                                            .text_size(px(13.))
                                            .font_weight(gpui::FontWeight::SEMIBOLD)
                                            .text_color(c_text())
                                            .child(p.name.clone()),
                                    )
                                    .child(
                                        div()
                                            .text_size(px(11.5))
                                            .text_color(c_muted())
                                            .child(p.summary()),
                                    ),
                            )
                            .child(icon_btn(
                                SharedString::from(format!("del-p-{}", p.id)),
                                "icons/trash.svg",
                                28.,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(move |this, _, _, _| {
                                    this.backend.send(BackendCmd::DeletePreset(pid_del.clone()));
                                }),
                            )),
                    )
                    .when_some(target_badge, |d, badge| {
                        d.child(
                            div()
                                .text_size(px(11.))
                                .text_color(c_ready())
                                .child(badge),
                        )
                    })
                    .child(ui_btn_sm(
                        SharedString::from(format!("run-p-{}", p.id)),
                        "Run Preset",
                        Some("icons/play.svg"),
                        BtnStyle::Secondary,
                        !can_run || self.snap.busy_typing,
                        cx.listener(move |this, _, _, _| {
                            this.backend.send(BackendCmd::RunPreset(pid_run.clone()));
                        }),
                    )),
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
                    .gap_2()
                    .child(card_header("icons/terminal.svg", "Quick Presets", None))
                    .child(ui_btn_sm(
                        "toggle-preset-editor",
                        if self.preset_editor_open {
                            "Cancel"
                        } else {
                            "New Preset"
                        },
                        Some(if self.preset_editor_open {
                            "icons/x.svg"
                        } else {
                            "icons/plus.svg"
                        }),
                        if self.preset_editor_open {
                            BtnStyle::Ghost
                        } else {
                            BtnStyle::Secondary
                        },
                        false,
                        cx.listener(|this, _, _, cx| {
                            this.preset_editor_open = !this.preset_editor_open;
                            this.preset_edit_id = None;
                            cx.notify();
                        }),
                    )),
            );

        if self.preset_editor_open {
            let mut target_chips = div().flex().flex_wrap().gap_1p5();
            let active_selected = self.preset_target_type == PresetTargetType::Active;
            target_chips = target_chips.child(chip_btn(
                "pt-active",
                "Active Dongle",
                active_selected,
                false,
                cx.listener(|this, _, _, cx| {
                    this.preset_target_type = PresetTargetType::Active;
                    this.preset_target_id = None;
                    this.preset_target_label = None;
                    cx.notify();
                }),
            ));
            for d in &self.snap.paired_devices {
                let did = d.id.clone();
                let dlabel = d.display_name().to_string();
                let dlabel_btn = format!("Dongle: {dlabel}");
                let sel = self.preset_target_type == PresetTargetType::Dongle
                    && self.preset_target_id.as_deref() == Some(did.as_str());
                target_chips = target_chips.child(chip_btn(
                    SharedString::from(format!("pt-d-{did}")),
                    dlabel_btn,
                    sel,
                    false,
                    cx.listener(move |this, _, _, cx| {
                        this.preset_target_type = PresetTargetType::Dongle;
                        this.preset_target_id = Some(did.clone());
                        this.preset_target_label = Some(dlabel.clone());
                        cx.notify();
                    }),
                ));
            }
            for dev in self
                .snap
                .link_state
                .my_devices
                .iter()
                .filter(|d| d.id != self.snap.settings.link_device_id)
            {
                let did = dev.id.clone();
                let dlabel = dev.name.clone();
                let dlabel_btn = format!("Link: {dlabel}");
                let sel = self.preset_target_type == PresetTargetType::LinkDevice
                    && self.preset_target_id.as_deref() == Some(did.as_str());
                target_chips = target_chips.child(chip_btn(
                    SharedString::from(format!("pt-l-{did}")),
                    dlabel_btn,
                    sel,
                    false,
                    cx.listener(move |this, _, _, cx| {
                        this.preset_target_type = PresetTargetType::LinkDevice;
                        this.preset_target_id = Some(did.clone());
                        this.preset_target_label = Some(dlabel.clone());
                        cx.notify();
                    }),
                ));
            }

            presets_card = presets_card.child(
                div()
                    .p_3()
                    .rounded(px(12.))
                    .bg(c_bg())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2p5()
                    .child(field_group(
                        "Preset Name",
                        styled_input(&self.preset_name_input).cleanable(true),
                    ))
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .child(div().flex_1().min_w_0().child(field_group(
                                "Username / Prefix",
                                styled_input(&self.preset_user_input).cleanable(true),
                            )))
                            .child(div().flex_1().min_w_0().child(field_group(
                                "Password / Secret",
                                styled_input(&self.preset_secret_input)
                                    .mask_toggle()
                                    .cleanable(true),
                            ))),
                    )
                    .child(field_group("Target Device", target_chips))
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_2()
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
                    .child(ui_btn_full(
                        "save-preset",
                        "Save Preset",
                        Some("icons/save.svg"),
                        BtnStyle::Primary,
                        false,
                        cx.listener(|this, _, window, cx| {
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
                                target_type: this.preset_target_type,
                                target_id: this.preset_target_id.clone(),
                                target_label: this.preset_target_label.clone(),
                                steps,
                            }));
                            this.preset_editor_open = false;
                            this.preset_target_type = PresetTargetType::Active;
                            this.preset_target_id = None;
                            this.preset_target_label = None;
                            this.preset_name_input.update(cx, |s, cx| s.set_value("", window, cx));
                            this.preset_user_input.update(cx, |s, cx| s.set_value("", window, cx));
                            this.preset_secret_input.update(cx, |s, cx| s.set_value("", window, cx));
                            cx.notify();
                        }),
                    )),
            );
        }

        if self.snap.presets.is_empty() {
            presets_card = presets_card.child(empty_state(
                "icons/keyboard.svg",
                "No presets yet",
                "Create one for 1-click username & password logins.",
            ));
        } else {
            presets_card = presets_card.child(presets_grid);
        }

        div()
            .flex()
            .items_start()
            .gap_4()
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(target_card)
                    .child(typing_card),
            )
            .child(
                div()
                    .w(px(420.))
                    .flex_shrink_0()
                    .child(presets_card),
            )
    }

    fn render_vault_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        if !self.snap.vault_unlocked {
            let mode_bar = seg_bar()
                .w_full()
                .child(seg_item(
                    "vs-bw",
                    "Bitwarden / Vaultwarden",
                    Some("icons/cloud.svg"),
                    !self.vault_keepass_mode,
                    true,
                    cx.listener(|this, _, _, cx| {
                        this.vault_keepass_mode = false;
                        cx.notify();
                    }),
                ))
                .child(seg_item(
                    "vs-kp",
                    "KeePass (.kdbx)",
                    Some("icons/database.svg"),
                    self.vault_keepass_mode,
                    true,
                    cx.listener(|this, _, _, cx| {
                        this.vault_keepass_mode = true;
                        cx.notify();
                    }),
                ));

            if self.vault_keepass_mode {
                let db_label = self
                    .kp_path
                    .as_ref()
                    .and_then(|p| p.file_name())
                    .map(|s| s.to_string_lossy().to_string())
                    .unwrap_or_else(|| "Choose .kdbx file...".to_string());
                let kf_label = self
                    .kp_keyfile_path
                    .as_ref()
                    .and_then(|p| p.file_name())
                    .map(|s| s.to_string_lossy().to_string())
                    .unwrap_or_else(|| "Optional keyfile".to_string());
                return div().max_w(px(560.)).w_full().mx_auto().child(
                    self.card()
                        .p_5()
                        .flex()
                        .flex_col()
                        .gap_3()
                        .child(mode_bar)
                        .child(card_header(
                            "icons/database.svg",
                            "Offline KeePass Vault (.kdbx)",
                            Some("Decrypted locally in memory. Supports KDBX 3.1/4, keyfiles, and TOTP.".into()),
                        ))
                        .child(
                            div()
                                .flex()
                                .flex_wrap()
                                .gap_2()
                                .child(ui_btn(
                                    "kp-pick-db",
                                    db_label,
                                    Some("icons/folder-open.svg"),
                                    BtnStyle::Secondary,
                                    false,
                                    cx.listener(|this, _, _, cx| {
                                        if let Some(path) = rfd::FileDialog::new()
                                            .add_filter("KeePass", &["kdbx"])
                                            .pick_file()
                                        {
                                            this.kp_path = Some(path);
                                            cx.notify();
                                        }
                                    }),
                                ))
                                .child(ui_btn(
                                    "kp-pick-kf",
                                    kf_label,
                                    Some("icons/key.svg"),
                                    BtnStyle::Ghost,
                                    false,
                                    cx.listener(|this, _, _, cx| {
                                        if let Some(path) = rfd::FileDialog::new().pick_file() {
                                            this.kp_keyfile_path = Some(path);
                                            cx.notify();
                                        }
                                    }),
                                )),
                        )
                        .child(field_group(
                            "Master Password",
                            styled_input(&self.kp_pass_input)
                                .mask_toggle()
                                .cleanable(true),
                        ))
                        .child(ui_btn_full(
                            "kp-unlock",
                            if self.snap.vault_busy {
                                "Unlocking..."
                            } else {
                                "Unlock KeePass"
                            },
                            Some("icons/lock-open.svg"),
                            BtnStyle::Primary,
                            self.snap.vault_busy || self.kp_path.is_none(),
                            cx.listener(|this, _, window, cx| {
                                let Some(path) = this.kp_path.clone() else { return };
                                let password = this.kp_pass_input.read(cx).value().to_string();
                                let keyfile = this.kp_keyfile_path.clone();
                                this.backend.send(BackendCmd::KeepassUnlock {
                                    path,
                                    password,
                                    keyfile,
                                });
                                this.kp_pass_input.update(cx, |s, cx| s.set_value("", window, cx));
                            }),
                        )),
                );
            }

            return div().max_w(px(560.)).w_full().mx_auto().child(
                self.card()
                    .p_5()
                    .flex()
                    .flex_col()
                    .gap_3()
                    .child(mode_bar)
                    .child(card_header(
                        "icons/shield.svg",
                        "Bitwarden / Vaultwarden",
                        Some("Logins stay in memory only while unlocked.".into()),
                    ))
                    .child(field_group(
                        "Server URL",
                        styled_input(&self.bw_url_input),
                    ))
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
                    .child(field_group(
                        "Email",
                        styled_input(&self.bw_email_input).cleanable(true),
                    ))
                    .child(
                        div()
                            .flex()
                            .items_end()
                            .gap_2p5()
                            .child(div().flex_1().min_w_0().child(field_group(
                                "Master Password",
                                styled_input(&self.bw_pass_input)
                                    .mask_toggle()
                                    .cleanable(true),
                            )))
                            .child(div().w(px(175.)).flex_shrink_0().child(field_group(
                                "2FA TOTP (optional)",
                                styled_input(&self.bw_2fa_input).cleanable(true),
                            ))),
                    )
                    .child(ui_btn_full(
                        "bw-unlock",
                        if self.snap.vault_busy {
                            "Unlocking..."
                        } else {
                            "Unlock & Sync Vault"
                        },
                        Some("icons/lock-open.svg"),
                        BtnStyle::Primary,
                        self.snap.vault_busy,
                        cx.listener(|this, _, window, cx| {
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
                        }),
                    )),
            );
        }

        let query = self.bw_search_input.read(cx).value().to_string();
        let items = self.filtered_vault_items(&query);
        let has_target = !self.snap.active_target_ids().is_empty();

        let mut list = div().flex().flex_wrap().gap_2p5();
        for (idx, it) in items.iter().take(60).enumerate() {
            let user_val = it.username.clone();
            let pass_val = it.password.clone();
            let totp_code = it.totp.as_deref().and_then(crate::totp::generate_totp_now);
            let full_item = it.clone();
            list = list.child(
                div()
                    .w(px(410.))
                    .p_3()
                    .rounded(px(12.))
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2p5()
                    .child(
                        div()
                            .flex()
                            .items_start()
                            .justify_between()
                            .gap_2()
                            .child(
                                div()
                                    .flex()
                                    .flex_col()
                                    .gap_0p5()
                                    .min_w_0()
                                    .child(div().text_size(px(13.)).font_weight(gpui::FontWeight::MEDIUM).text_color(c_text()).child(it.name.clone()))
                                    .child(div().text_size(px(11.5)).text_color(c_muted()).child(if it.username.is_empty() { "(no username)" } else { it.username.as_str() }.to_string())),
                            )
                            .when_some(totp_code.clone(), |d, tc| {
                                d.child(
                                    div()
                                        .px_2()
                                        .py_0p5()
                                        .rounded(px(7.))
                                        .bg(rgb(0x11241A))
                                        .border_1()
                                        .border_color(rgb(0x1E4630))
                                        .text_size(px(11.))
                                        .font_weight(gpui::FontWeight::MEDIUM)
                                        .text_color(c_ready())
                                        .child(format!("{} · {}s", tc.code, tc.remaining_secs)),
                                )
                            }),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_1p5()
                            .when(!user_val.is_empty(), |d| {
                                let u = user_val.clone();
                                d.child(ui_btn_sm(
                                    SharedString::from(format!("bw-u-{idx}")),
                                    "User",
                                    None,
                                    BtnStyle::Secondary,
                                    !has_target,
                                    cx.listener(move |this, _, _, _| {
                                        this.backend.send(BackendCmd::TypeText {
                                            text: u.clone(),
                                            layout_id: this.snap.settings.default_layout_id.clone(),
                                            press_enter: false,
                                        });
                                    }),
                                ))
                            })
                            .when(!pass_val.is_empty(), |d| {
                                let p = pass_val.clone();
                                d.child(ui_btn_sm(
                                    SharedString::from(format!("bw-p-{idx}")),
                                    "Pass",
                                    None,
                                    BtnStyle::Secondary,
                                    !has_target,
                                    cx.listener(move |this, _, _, _| {
                                        this.backend.send(BackendCmd::TypeText {
                                            text: p.clone(),
                                            layout_id: this.snap.settings.default_layout_id.clone(),
                                            press_enter: this.snap.settings.press_enter_after_typing,
                                        });
                                    }),
                                ))
                            })
                            .when_some(totp_code, |d, tc| {
                                let code = tc.code;
                                d.child(ui_btn_sm(
                                    SharedString::from(format!("bw-2fa-{idx}")),
                                    "2FA",
                                    None,
                                    BtnStyle::Secondary,
                                    !has_target,
                                    cx.listener(move |this, _, _, _| {
                                        this.backend.send(BackendCmd::TypeText {
                                            text: code.clone(),
                                            layout_id: this.snap.settings.default_layout_id.clone(),
                                            press_enter: this.snap.settings.press_enter_after_typing,
                                        });
                                    }),
                                ))
                            })
                            .child(div().flex_1())
                            .child(ui_btn_sm(
                                SharedString::from(format!("bw-all-{idx}")),
                                "Login",
                                Some("icons/send.svg"),
                                BtnStyle::Primary,
                                !has_target,
                                cx.listener(move |this, _, _, _| {
                                    this.type_vault_login_sequence(&full_item);
                                }),
                            )),
                    ),
            );
        }

        div()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                self.card()
                    .p_3()
                    .flex()
                    .items_center()
                    .gap_3()
                    .child(div().flex_1().child(styled_input(&self.bw_search_input).cleanable(true)))
                    .child(
                        div()
                            .px_2p5()
                            .py_1p5()
                            .rounded(px(8.))
                            .bg(c_surface_hi())
                            .border_1()
                            .border_color(c_border())
                            .text_size(px(11.5))
                            .text_color(c_muted())
                            .child(format!("{} logins", self.snap.vault_items.len())),
                    )
                    .child(icon_btn(
                        "bw-sync",
                        "icons/refresh-cw.svg",
                        38.,
                        BtnStyle::Secondary,
                        self.snap.vault_busy,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::VaultSync);
                        }),
                    ))
                    .child(icon_btn(
                        "bw-lock",
                        "icons/lock.svg",
                        38.,
                        BtnStyle::Danger,
                        false,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::VaultLock);
                        }),
                    )),
            )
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
                    .gap_2()
                    .child(card_header("icons/usb.svg", "Paired GHOST Dongles", None))
                    .child(ui_btn_sm(
                        "dev-autoconnect",
                        "Reconnect All",
                        Some("icons/refresh-cw.svg"),
                        BtnStyle::Secondary,
                        false,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::TriggerAutoConnect);
                        }),
                    )),
            );

        if self.snap.paired_devices.is_empty() {
            paired_card = paired_card.child(empty_state(
                "icons/usb.svg",
                "No paired dongles",
                "Hold BOOT for 3s on a dongle, then scan below to pair.",
            ));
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
                    .rounded(px(12.))
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_2p5()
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
                                    .gap_0p5()
                                    .child(
                                        div()
                                            .text_size(px(13.))
                                            .font_weight(gpui::FontWeight::SEMIBOLD)
                                            .text_color(c_text())
                                            .child(cur_name.clone()),
                                    )
                                    .child(
                                        div()
                                            .text_size(px(11.5))
                                            .text_color(if st.authenticated && st.usb_ready {
                                                c_ready()
                                            } else {
                                                c_muted()
                                            })
                                            .child(status_str),
                                    ),
                            )
                            .child(
                                div()
                                    .flex()
                                    .items_center()
                                    .gap_1p5()
                                    .child(icon_btn(
                                        SharedString::from(format!("ren-{}", dev.id)),
                                        "icons/pencil.svg",
                                        30.,
                                        BtnStyle::Ghost,
                                        false,
                                        cx.listener(move |this, _, window, cx| {
                                            this.renaming_device_id = Some(id_ren.clone());
                                            this.rename_input.update(cx, |s, cx| {
                                                s.set_value(&cur_name, window, cx);
                                            });
                                            cx.notify();
                                        }),
                                    ))
                                    .child(if st.authenticated {
                                        ui_btn_sm(
                                            SharedString::from(format!("disc-{}", dev.id)),
                                            "Disconnect",
                                            Some("icons/unlink.svg"),
                                            BtnStyle::Secondary,
                                            false,
                                            cx.listener(move |this, _, _, _| {
                                                this.backend.send(BackendCmd::DisconnectDevice(id_conn.clone()));
                                            }),
                                        )
                                    } else {
                                        ui_btn_sm(
                                            SharedString::from(format!("conn-{}", dev.id)),
                                            "Connect",
                                            Some("icons/plug.svg"),
                                            BtnStyle::Primary,
                                            st.connecting,
                                            cx.listener(move |this, _, _, _| {
                                                this.backend.send(BackendCmd::ConnectDevice(id_conn.clone()));
                                            }),
                                        )
                                    })
                                    .child(icon_btn(
                                        SharedString::from(format!("fgt-{}", dev.id)),
                                        "icons/trash.svg",
                                        30.,
                                        BtnStyle::Danger,
                                        false,
                                        cx.listener(move |this, _, _, _| {
                                            this.backend.send(BackendCmd::ForgetDevice(id_fgt.clone()));
                                        }),
                                    )),
                            ),
                    );

                if is_renaming {
                    let id_save = dev.id.clone();
                    row = row.child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(div().flex_1().child(styled_input(&self.rename_input).cleanable(true)))
                            .child(ui_btn_input_h(
                                SharedString::from(format!("ren-save-{}", dev.id)),
                                "Save",
                                Some("icons/save.svg"),
                                BtnStyle::Primary,
                                false,
                                cx.listener(move |this, _, _, cx| {
                                    let val = this.rename_input.read(cx).value().trim().to_string();
                                    this.backend.send(BackendCmd::RenameDevice {
                                        device_id: id_save.clone(),
                                        alias: if val.is_empty() { None } else { Some(val) },
                                    });
                                    this.renaming_device_id = None;
                                    cx.notify();
                                }),
                            )),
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
                    .gap_2()
                    .child(card_header(
                        "icons/bluetooth.svg",
                        "Discover & Pair Nearby",
                        Some("Hold BOOT for 3s on a new dongle to enter Pairing Mode.".into()),
                    ))
                    .child(ui_btn_sm(
                        "scan-ble",
                        if self.snap.scanning {
                            "Scanning..."
                        } else {
                            "Scan BLE"
                        },
                        Some("icons/radio.svg"),
                        BtnStyle::Primary,
                        self.snap.scanning,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::ScanBle);
                        }),
                    )),
            );

        for d in &self.snap.discovered_devices {
            let id_pair = d.id.clone();
            let name_pair = d.name.clone();
            let rssi_label = d.rssi.map(|r| format!("{r} dBm")).unwrap_or_default();
            scan_card = scan_card.child(
                div()
                    .p_3()
                    .rounded(px(12.))
                    .bg(c_surface_hi())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        div()
                            .flex()
                            .flex_col()
                            .gap_0p5()
                            .child(div().text_size(px(13.)).font_weight(gpui::FontWeight::MEDIUM).text_color(c_text()).child(d.name.clone()))
                            .child(div().text_size(px(11.5)).text_color(c_muted()).child(format!("{} {rssi_label}", d.id))),
                    )
                    .child(ui_btn_sm(
                        SharedString::from(format!("pair-{}", d.id)),
                        "Pair",
                        Some("icons/plus.svg"),
                        BtnStyle::Primary,
                        false,
                        cx.listener(move |this, _, _, _| {
                            this.backend.send(BackendCmd::PairDevice {
                                device_id: id_pair.clone(),
                                device_name: name_pair.clone(),
                            });
                        }),
                    )),
            );
        }

        let primary_id = self.snap.primary_target_id();
        let has_conn = !self.snap.connected_devices().is_empty();
        let usb_id = self.snap.usb_identity;

        let mut slots_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header(
                        "icons/smartphone.svg",
                        format!(
                            "Multi-Phone Slots ({} / {})",
                            self.snap.dongle_slots.len(),
                            self.snap.dongle_slots_max
                        ),
                        None,
                    ))
                    .child(ui_btn_sm(
                        "refresh-slots",
                        "Refresh",
                        Some("icons/refresh-cw.svg"),
                        BtnStyle::Secondary,
                        !has_conn,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::RefreshDongleSlots(None));
                        }),
                    )),
            );
        if self.snap.dongle_slots.is_empty() {
            slots_card = slots_card.child(empty_state(
                "icons/smartphone.svg",
                "No slots loaded",
                "Connect a dongle and refresh to inspect up to 60 paired devices.",
            ));
        } else {
            for slot in &self.snap.dongle_slots {
                let is_self = self.snap.dongle_current_key_id == Some(slot.key_id);
                let kid = slot.key_id;
                let dev_id = primary_id.clone();
                let label = if is_self {
                    format!("{} (This PC)", slot.name)
                } else {
                    slot.name.clone()
                };
                slots_card = slots_card.child(
                    div()
                        .p_2p5()
                        .rounded(px(10.))
                        .bg(c_surface_hi())
                        .border_1()
                        .border_color(c_border())
                        .flex()
                        .items_center()
                        .justify_between()
                        .child(
                            div()
                                .text_size(px(12.5))
                                .text_color(if is_self { c_ready() } else { c_text() })
                                .child(label),
                        )
                        .when(!is_self && dev_id.is_some(), |d| {
                            let did = dev_id.clone().unwrap();
                            d.child(ui_btn_sm(
                                SharedString::from(format!("rev-slot-{}", hex::encode(kid))),
                                "Revoke",
                                Some("icons/trash.svg"),
                                BtnStyle::Danger,
                                false,
                                cx.listener(move |this, _, _, _| {
                                    this.backend.send(BackendCmd::DeleteDongleSlot {
                                        device_id: did.clone(),
                                        key_id: kid,
                                    });
                                }),
                            ))
                        }),
                );
            }
        }

        let stealth_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header("icons/shield.svg", "Stealth USB Profile", None))
                    .child(ui_btn_sm(
                        "refresh-usb-id",
                        "Refresh",
                        Some("icons/refresh-cw.svg"),
                        BtnStyle::Ghost,
                        !has_conn,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::RefreshUsbIdentity(None));
                        }),
                    )),
            )
            .child(
                Switch::new("usb-stealth-mode")
                    .checked(usb_id.stealth)
                    .disabled(!has_conn)
                    .label("Stealth Keyboard Profile (replug dongle to apply)")
                    .on_click(cx.listener(move |this, val, _, _| {
                        if let Some(id) = this.snap.primary_target_id() {
                            this.backend.send(BackendCmd::SetUsbIdentity {
                                device_id: id,
                                stealth: *val,
                                hide_fido: usb_id.hide_fido_in_stealth,
                            });
                        }
                    })),
            )
            .child(
                Switch::new("usb-hide-fido")
                    .checked(usb_id.hide_fido_in_stealth)
                    .disabled(!has_conn || !usb_id.stealth)
                    .label("Hide FIDO2 interface in Stealth mode")
                    .on_click(cx.listener(move |this, val, _, _| {
                        if let Some(id) = this.snap.primary_target_id() {
                            this.backend.send(BackendCmd::SetUsbIdentity {
                                device_id: id,
                                stealth: usb_id.stealth,
                                hide_fido: *val,
                            });
                        }
                    })),
            );

        div()
            .flex()
            .items_start()
            .gap_4()
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(paired_card)
                    .child(scan_card),
            )
            .child(
                div()
                    .w(px(360.))
                    .flex_shrink_0()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(slots_card)
                    .child(stealth_card),
            )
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
                    .gap_2()
                    .child(card_header(
                        "icons/key-round.svg",
                        "FIDO2 Security Key & Resident Passkeys",
                        Some(
                            match info {
                                Some(i) => format!(
                                    "{}/{} resident · {} signatures · PIN: {} ({} retries) · UV: {}",
                                    i.resident_count,
                                    i.max_resident,
                                    i.sign_counter,
                                    if i.pin_set { "Set" } else { "Not set" },
                                    i.pin_retries,
                                    if i.biometric_uv_enabled { "On" } else { "Off" }
                                ),
                                None => "Connect a dongle to inspect FIDO2 passkeys.".to_string(),
                            }
                            .into(),
                        ),
                    ))
                    .child(ui_btn_sm(
                        "fido-refresh",
                        "Refresh",
                        Some("icons/refresh-cw.svg"),
                        BtnStyle::Secondary,
                        !connected,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::RefreshFido(None));
                        }),
                    )),
            );

        let mut creds_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(card_header("icons/key.svg", "Stored Passkeys", None));

        if self.snap.fido_creds.is_empty() {
            creds_card = creds_card.child(empty_state(
                "icons/key.svg",
                "No stored passkeys",
                "Connect a GHOST dongle or register a passkey on any WebAuthn site.",
            ));
        } else {
            for cred in &self.snap.fido_creds {
                let slot = cred.slot;
                let dev_opt = primary_id.clone();
                creds_card = creds_card.child(
                    div()
                        .p_3()
                        .rounded(px(12.))
                        .bg(c_surface_hi())
                        .border_1()
                        .border_color(c_border())
                        .flex()
                        .items_center()
                        .justify_between()
                        .gap_2()
                        .child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_0p5()
                                .child(
                                    div()
                                        .text_size(px(13.))
                                        .font_weight(gpui::FontWeight::MEDIUM)
                                        .text_color(c_text())
                                        .child(cred.rp_id.clone()),
                                )
                                .child(
                                    div()
                                        .text_size(px(11.5))
                                        .text_color(c_muted())
                                        .child(format!("Slot {slot} · {}", cred.user_name)),
                                ),
                        )
                        .child(ui_btn_sm(
                            SharedString::from(format!("del-cred-{slot}")),
                            "Delete",
                            Some("icons/trash.svg"),
                            BtnStyle::Danger,
                            !connected,
                            cx.listener(move |this, _, _, _| {
                                if let Some(id) = &dev_opt {
                                    this.backend.send(BackendCmd::DeleteFidoCred {
                                        device_id: id.clone(),
                                        slot,
                                    });
                                }
                            }),
                        )),
                );
            }
        }

        let pin_uv_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(card_header(
                "icons/shield-check.svg",
                "FIDO2 PIN & User Verification",
                None,
            ))
            .child(field_group(
                "FIDO2 PIN",
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(
                        div().flex_1().min_w_0().child(
                            styled_input(&self.fido_pin_input)
                                .mask_toggle()
                                .cleanable(true),
                        ),
                    )
                    .child(ui_btn_input_h(
                        "set-pin",
                        "Set / Clear",
                        None,
                        BtnStyle::Secondary,
                        !connected,
                        cx.listener(|this, _, window, cx| {
                            let Some(id) = this.snap.primary_target_id() else { return };
                            let pin = this.fido_pin_input.read(cx).value().to_string();
                            this.backend.send(BackendCmd::SetFidoPin { device_id: id, pin });
                            this.fido_pin_input.update(cx, |s, cx| s.set_value("", window, cx));
                        }),
                    )),
            ))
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
            .gap_3p5()
            .child(card_header(
                "icons/file-key.svg",
                "Encrypted FIDO2 Backup",
                Some("Compatible with GHOST mobile backups (AES-256-GCM + PBKDF2-SHA256).".into()),
            ))
            .child(field_group(
                "Backup Passphrase",
                styled_input(&self.fido_backup_pass_input)
                    .mask_toggle()
                    .cleanable(true),
            ))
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
                    .child(div().flex_1().child(
                        ui_btn(
                            "fido-export",
                            "Export...",
                            Some("icons/upload.svg"),
                            BtnStyle::Secondary,
                            !connected,
                            cx.listener(|this, _, window, cx| {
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
                            }),
                        )
                        .w_full(),
                    ))
                    .child(div().flex_1().child(
                        ui_btn(
                            "fido-import",
                            "Import...",
                            Some("icons/download.svg"),
                            BtnStyle::Primary,
                            !connected,
                            cx.listener(|this, _, window, cx| {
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
                            }),
                        )
                        .w_full(),
                    )),
            );

        div()
            .flex()
            .items_start()
            .gap_4()
            .child(
                div()
                    .flex_1()
                    .min_w_0()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(summary_card)
                    .child(creds_card),
            )
            .child(
                div()
                    .w(px(360.))
                    .flex_shrink_0()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(pin_uv_card)
                    .child(backup_card),
            )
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
            .gap_3p5()
            .child(card_header(
                "icons/sliders-horizontal.svg",
                "Typing & Desktop Behavior",
                None,
            ))
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .text_size(px(13.))
                            .text_color(c_text())
                            .child(format!(
                                "Keystroke delay: {} ms",
                                self.snap.settings.keystroke_delay_ms
                            )),
                    )
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .child(ui_btn_sm(
                                "delay-minus",
                                "-1 ms",
                                None,
                                BtnStyle::Secondary,
                                false,
                                cx.listener(|this, _, _, _| {
                                    let mut next = this.snap.settings.clone();
                                    next.keystroke_delay_ms = next.keystroke_delay_ms.saturating_sub(1).max(2);
                                    this.backend.send(BackendCmd::UpdateSettings(next));
                                }),
                            ))
                            .child(ui_btn_sm(
                                "delay-plus",
                                "+1 ms",
                                None,
                                BtnStyle::Secondary,
                                false,
                                cx.listener(|this, _, _, _| {
                                    let mut next = this.snap.settings.clone();
                                    next.keystroke_delay_ms = (next.keystroke_delay_ms + 1).min(50);
                                    this.backend.send(BackendCmd::UpdateSettings(next));
                                }),
                            )),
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
                    .text_size(px(11.5))
                    .text_color(if self.snap.hotkey_registered {
                        c_ready()
                    } else {
                        c_muted()
                    })
                    .child(if self.snap.hotkey_registered {
                        format!("Global shortcut active: {}", self.snap.settings.global_hotkey)
                    } else {
                        self.snap
                            .hotkey_note
                            .clone()
                            .unwrap_or_else(|| "Global shortcut unavailable".into())
                    }),
            );

        let led_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(card_header("icons/palette.svg", "Dongle Status LED", None))
            .child(
                seg_bar().children(
                    [
                        (0u8, "Normal"),
                        (1u8, "Activity Only"),
                        (2u8, "Off (Stealth)"),
                    ]
                    .into_iter()
                    .map(|(m, lbl)| {
                        let active = self.led_draft.mode == m;
                        seg_item(
                            SharedString::from(format!("led-m-{m}")),
                            lbl,
                            None,
                            active,
                            true,
                            cx.listener(move |this, _, _, cx| {
                                this.led_draft.mode = m;
                                if let Some(id) = this.snap.primary_target_id() {
                                    this.backend.send(BackendCmd::SaveLedConfig {
                                        device_id: id,
                                        config: this.led_draft,
                                    });
                                }
                                cx.notify();
                            }),
                        )
                    }),
                ),
            );

        // GitHub Releases OTA Card (with top-right gear button!)
        let mut ota_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header(
                        "icons/cpu.svg",
                        "Firmware Update OTA",
                        Some(
                            format!(
                                "{}{}",
                                self.snap.settings.github_repo,
                                if self.snap.settings.github_repo_private {
                                    if self.snap.has_github_token {
                                        " · Private (PAT saved)"
                                    } else {
                                        " · Private (no PAT)"
                                    }
                                } else {
                                    ""
                                }
                            )
                            .into(),
                        ),
                    ))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_1p5()
                            .child(ui_btn_sm(
                                "gh-refresh",
                                "Check",
                                Some("icons/refresh-cw.svg"),
                                BtnStyle::Secondary,
                                self.snap.checking_release,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::CheckLatestRelease { force: true });
                                    this.backend.send(BackendCmd::RefreshOtaInfo(None));
                                }),
                            ))
                            .child(icon_btn(
                                "gh-src-gear",
                                "icons/settings.svg",
                                30.,
                                if self.gh_editor_open {
                                    BtnStyle::Secondary
                                } else {
                                    BtnStyle::Ghost
                                },
                                false,
                                cx.listener(|this, _, window, cx| {
                                    this.gh_editor_open = !this.gh_editor_open;
                                    if this.gh_editor_open {
                                        this.gh_is_private = this.snap.settings.github_repo_private;
                                        this.gh_clear_token = false;
                                        this.gh_error = None;
                                        let r = this.snap.settings.github_repo.clone();
                                        this.gh_repo_input.update(cx, |s, cx| s.set_value(&r, window, cx));
                                    }
                                    cx.notify();
                                }),
                            )),
                    ),
            );

        if self.gh_editor_open {
            ota_card = ota_card.child(
                div()
                    .p_3p5()
                    .rounded(px(12.))
                    .bg(c_bg())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .flex_col()
                    .gap_3()
                    .child(
                        div()
                            .text_size(px(12.5))
                            .font_weight(gpui::FontWeight::SEMIBOLD)
                            .text_color(c_text())
                            .child("GitHub Release Source"),
                    )
                    .child(field_group(
                        "Repository (owner/repo)",
                        styled_input(&self.gh_repo_input).cleanable(true),
                    ))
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
                        d.child(field_group(
                            "Personal Access Token",
                            styled_input(&self.gh_token_input)
                                .mask_toggle()
                                .cleanable(true),
                        ))
                        .when(self.snap.has_github_token && !self.gh_clear_token, |d2| {
                            d2.child(ui_btn_sm(
                                "gh-clear-tok",
                                "Clear saved token",
                                Some("icons/trash.svg"),
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, window, cx| {
                                    this.gh_clear_token = true;
                                    this.gh_token_input.update(cx, |s, cx| s.set_value("", window, cx));
                                    cx.notify();
                                }),
                            ))
                        })
                    })
                    .when_some(self.gh_error.clone(), |d, e| {
                        d.child(div().text_size(px(11.5)).text_color(c_danger()).child(e))
                    })
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .child(ui_btn_sm(
                                "gh-reset-repo",
                                "Reset Default",
                                None,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, window, cx| {
                                    this.gh_repo_input.update(cx, |s, cx| {
                                        s.set_value(ota::DEFAULT_GITHUB_REPO, window, cx);
                                    });
                                    this.gh_error = None;
                                    cx.notify();
                                }),
                            ))
                            .child(ui_btn_sm(
                                "gh-save-src",
                                "Save Source",
                                Some("icons/save.svg"),
                                BtnStyle::Primary,
                                false,
                                cx.listener(|this, _, window, cx| {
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
                                }),
                            )),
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

        ota_card = ota_card.child(div().text_size(px(12.)).text_color(c_muted()).child(ota_status_text));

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
                    .gap_2()
                    .child(
                        div()
                            .text_size(px(12.))
                            .text_color(if is_newer { c_ready() } else { c_muted() })
                            .child(format!(
                                "Latest release: {} ({})",
                                rel.tag_name,
                                if is_newer { "Update available" } else { "Up to date" }
                            )),
                    )
                    .child(ui_btn_sm(
                        "ota-install-gh",
                        if is_newer {
                            format!("Install v{}.{}", rel.major, rel.minor)
                        } else {
                            format!("Reinstall v{}.{}", rel.major, rel.minor)
                        },
                        Some("icons/download.svg"),
                        if is_newer {
                            BtnStyle::Primary
                        } else {
                            BtnStyle::Secondary
                        },
                        !can_install,
                        cx.listener(move |this, _, _, _| {
                            if let Some(id) = &dev_opt {
                                this.backend.send(BackendCmd::DownloadAndInstallOta(id.clone()));
                            }
                        }),
                    )),
            );
        } else if self.snap.no_release_published {
            ota_card = ota_card.child(div().text_size(px(11.5)).text_color(c_muted()).child("No accessible release found on GitHub (if private, configure source settings)."));
        } else if let Some(err) = &self.snap.release_error {
            ota_card = ota_card.child(div().text_size(px(11.5)).text_color(c_warn()).child(err.clone()));
        }

        if self.snap.ota_progress.active {
            let pct = if self.snap.ota_progress.total > 0 {
                (self.snap.ota_progress.transferred as f64 / self.snap.ota_progress.total as f64) * 100.0
            } else {
                0.0
            };
            ota_card = ota_card.child(
                div()
                    .text_size(px(12.))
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

        ota_card = ota_card.child(ui_btn(
            "ota-local-bin",
            "Flash Local .bin File...",
            Some("icons/upload.svg"),
            BtnStyle::Secondary,
            !connected || self.snap.ota_progress.active,
            cx.listener(|this, _, _, _| {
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
            }),
        ));

        let mut desktop_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header(
                        "icons/laptop.svg",
                        "Desktop App Update",
                        Some(format!("Current version: v{}", env!("CARGO_PKG_VERSION")).into()),
                    ))
                    .child(ui_btn_sm(
                        "desktop-upd-check",
                        "Check",
                        Some("icons/refresh-cw.svg"),
                        BtnStyle::Secondary,
                        self.snap.checking_desktop_release || self.snap.desktop_update_progress.active,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::CheckDesktopUpdate { force: true });
                        }),
                    )),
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
                .text_size(px(12.))
                .text_color(if self.snap.desktop_update_restart_required || self.snap.latest_desktop_release.as_ref().map(|r| r.is_newer_than_current()).unwrap_or(false) {
                    c_ready()
                } else {
                    c_muted()
                })
                .child(desktop_status),
        );
        if let Some(err) = &self.snap.desktop_release_error {
            desktop_card = desktop_card.child(div().text_size(px(11.5)).text_color(c_danger()).child(err.clone()));
        }
        if let Some(rel) = &self.snap.latest_desktop_release {
            if rel.is_newer_than_current() && !self.snap.desktop_update_restart_required {
                desktop_card = desktop_card.child(ui_btn_full(
                    "desktop-upd-apply",
                    format!("Download & Install v{}", rel.version_string()),
                    Some("icons/download.svg"),
                    BtnStyle::Primary,
                    self.snap.desktop_update_progress.active,
                    cx.listener(|this, _, _, _| {
                        this.backend.send(BackendCmd::ApplyDesktopUpdate);
                    }),
                ));
            }
        }

        let danger_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(card_header(
                "icons/triangle-alert.svg",
                "Danger Zone",
                Some("Select which dongle areas to erase and reset.".into()),
            ))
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
            .child(ui_btn_full(
                "rst-exec",
                "Reset Selected Areas",
                Some("icons/triangle-alert.svg"),
                BtnStyle::Danger,
                !connected || !(self.reset_pairing || self.reset_led || self.reset_fido || self.reset_storage),
                cx.listener(|this, _, _, cx| {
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
                }),
            ));

        let tabs_bar = seg_bar()
            .child(seg_item(
                "st-general",
                "General",
                Some("icons/sliders-horizontal.svg"),
                self.settings_subtab == SettingsSubTab::General,
                false,
                cx.listener(|this, _, _, cx| {
                    this.settings_subtab = SettingsSubTab::General;
                    cx.notify();
                }),
            ))
            .child(seg_item(
                "st-dongle",
                "Dongle & LED",
                Some("icons/palette.svg"),
                self.settings_subtab == SettingsSubTab::Dongle,
                false,
                cx.listener(|this, _, _, cx| {
                    this.settings_subtab = SettingsSubTab::Dongle;
                    cx.notify();
                }),
            ))
            .child(seg_item(
                "st-updates",
                "Updates",
                Some("icons/download.svg"),
                self.settings_subtab == SettingsSubTab::Updates,
                false,
                cx.listener(|this, _, _, cx| {
                    this.settings_subtab = SettingsSubTab::Updates;
                    cx.notify();
                }),
            ))
            .child(seg_item(
                "st-danger",
                "Danger Zone",
                Some("icons/triangle-alert.svg"),
                self.settings_subtab == SettingsSubTab::Danger,
                false,
                cx.listener(|this, _, _, cx| {
                    this.settings_subtab = SettingsSubTab::Danger;
                    cx.notify();
                }),
            ));

        let bg = &self.snap.background_status;
        let bg_dot = if bg.daemon_running || bg.autostart_installed {
            c_ready()
        } else {
            c_muted()
        };
        let background_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header(
                        "icons/power.svg",
                        "Background & Boot Unlock",
                        Some(bg.detail.clone().into()),
                    ))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(
                                div()
                                    .size(px(8.))
                                    .rounded(px(999.))
                                    .bg(bg_dot),
                            )
                            .child(icon_btn(
                                "bg-refresh-status",
                                "icons/refresh-cw.svg",
                                30.,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::RefreshBackgroundStatus);
                                }),
                            )),
                    ),
            )
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_1()
                    .child(
                        Switch::new("set-headless-autostart")
                            .checked(self.snap.settings.headless_autostart)
                            .label("Run headless in background on login")
                            .on_click(cx.listener(|this, val, _, _| {
                                this.backend.send(BackendCmd::SetBackgroundService { enabled: *val });
                            })),
                    )
                    .child(
                        div()
                            .text_size(px(11.5))
                            .text_color(c_muted())
                            .child("Keeps GHOST Link & Direct Input active with no window so you can unlock from your phone after lock or sleep. Automatically pauses while this GUI is open."),
                    ),
            )
            .child(div().h(px(1.)).bg(c_border()))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap_1()
                    .when(!bg.boot_unlock_supported, |d| d.opacity(0.55))
                    .child(
                        Switch::new("set-boot-unlock")
                            .checked(self.snap.settings.boot_unlock_enabled && bg.boot_unlock_supported)
                            .disabled(!bg.boot_unlock_supported)
                            .label(if bg.boot_unlock_supported {
                                "Enable unlock on boot / login screen (GDM)"
                            } else {
                                "Enable unlock on boot (Linux only)"
                            })
                            .on_click(cx.listener(|this, val, _, _| {
                                this.backend.send(BackendCmd::SetBootUnlock { enabled: *val });
                            })),
                    )
                    .child(
                        div()
                            .text_size(px(11.5))
                            .text_color(c_muted())
                            .child(if bg.boot_unlock_supported {
                                "Enables systemd user linger and mirrors only your GHOST Link session key to a 0600 file (GNOME Keyring is locked on GDM). Set Wi-Fi to 'All users' in NetworkManager; does not unlock LUKS disk encryption."
                            } else {
                                "OS lock/login screens restrict synthetic input before first login. Use a physical GHOST Dongle for pre-login unlock."
                            }),
                    ),
            );

        let body = match self.settings_subtab {
            SettingsSubTab::General => div()
                .flex()
                .items_start()
                .gap_4()
                .child(div().flex_1().min_w_0().child(typing_settings))
                .child(div().flex_1().min_w_0().child(background_card)),
            SettingsSubTab::Dongle => div().flex().flex_col().gap_4().child(led_card),
            SettingsSubTab::Updates => div()
                .flex()
                .items_start()
                .gap_4()
                .child(div().flex_1().min_w_0().child(ota_card))
                .child(div().flex_1().min_w_0().child(desktop_card)),
            SettingsSubTab::Danger => div().flex().flex_col().gap_4().child(danger_card),
        };

        div()
            .flex()
            .flex_col()
            .gap_4()
            .child(tabs_bar)
            .child(body)
    }

    fn render_deck_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let active_ids = self.snap.active_target_ids();
        let has_dongle = !active_ids.is_empty();
        let link_client = self
            .snap
            .link_state
            .active_session
            .as_ref()
            .map(|s| s.role == "client" && s.connected)
            .unwrap_or(false);
        let local_granted = self.snap.local_input_status.permission == PermissionState::Granted;
        let media_enabled = has_dongle || link_client || local_granted;
        let target_note = if has_dongle {
            format!("{} dongle(s) ready", active_ids.len())
        } else if link_client {
            format!(
                "Link · {}",
                self.snap
                    .link_state
                    .active_session
                    .as_ref()
                    .map(|s| s.peer_name.as_str())
                    .unwrap_or("Remote")
            )
        } else if local_granted {
            "This PC · Direct Input".to_string()
        } else {
            "Locked · grant OS permission".to_string()
        };

        let mut grid = div().flex().flex_wrap().gap_2p5();
        for p in &self.snap.presets {
            let pid = p.id.clone();
            let can_run = match p.target_type {
                PresetTargetType::LinkDevice => self.snap.link_state.signed_in,
                PresetTargetType::Dongle => p
                    .target_id
                    .as_ref()
                    .and_then(|id| self.snap.runtime_states.get(id))
                    .map(|st| st.authenticated)
                    .unwrap_or(false),
                PresetTargetType::Active => has_dongle,
            };
            let badge = match p.target_type {
                PresetTargetType::Active => "Dongle".to_string(),
                PresetTargetType::Dongle => p.target_label.clone().unwrap_or_else(|| "Dongle".into()),
                PresetTargetType::LinkDevice => p.target_label.clone().unwrap_or_else(|| "Link".into()),
            };
            let tile_icon = match p.target_type {
                PresetTargetType::LinkDevice => "icons/link-2.svg",
                _ => "icons/keyboard.svg",
            };
            grid = grid.child(
                div().w(px(142.)).child(action_tile(
                    SharedString::from(format!("deck-{}", p.id)),
                    tile_icon,
                    p.name.clone(),
                    Some(badge),
                    false,
                    !can_run || self.snap.busy_typing,
                    cx.listener(move |this, _, _, _| {
                        this.backend.send(BackendCmd::RunPreset(pid.clone()));
                    }),
                )),
            );
        }

        let deck_card = self
            .card()
            .flex_1()
            .min_w_0()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(card_header("icons/layout-grid.svg", "Macro Deck", None))
                    .child(ui_btn_sm(
                        "deck-add-preset",
                        "New Preset",
                        Some("icons/plus.svg"),
                        BtnStyle::Secondary,
                        false,
                        cx.listener(|this, _, _, cx| {
                            this.tab = NavTab::Type;
                            this.preset_editor_open = true;
                            this.preset_edit_id = None;
                            cx.notify();
                        }),
                    )),
            )
            .child(if self.snap.presets.is_empty() {
                empty_state(
                    "icons/layout-grid.svg",
                    "No macro tiles yet",
                    "Create login macros or shortcuts to launch with one click.",
                )
                .into_any_element()
            } else {
                grid.into_any_element()
            });

        let media_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header("icons/square-play.svg", "Media Remote", None))
                    .child(
                        div()
                            .px_2()
                            .py_0p5()
                            .rounded(px(999.))
                            .bg(c_surface_hi())
                            .border_1()
                            .border_color(c_border())
                            .flex()
                            .items_center()
                            .gap_1p5()
                            .child(
                                div()
                                    .size(px(6.))
                                    .rounded(px(999.))
                                    .bg(if media_enabled { c_ready() } else { c_warn() }),
                            )
                            .child(
                                div()
                                    .text_size(px(10.5))
                                    .text_color(c_muted())
                                    .child(target_note),
                            ),
                    ),
            )
            // Iconic Transport Row
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_center()
                    .gap_3()
                    .py_1()
                    .child(icon_btn(
                        "md-prev",
                        "icons/skip-back.svg",
                        44.,
                        BtnStyle::Secondary,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendConsumerKey(0x00B6));
                        }),
                    ))
                    .child(icon_btn(
                        "md-play",
                        "icons/play.svg",
                        54.,
                        BtnStyle::Primary,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendConsumerKey(0x00CD));
                        }),
                    ))
                    .child(icon_btn(
                        "md-next",
                        "icons/skip-forward.svg",
                        44.,
                        BtnStyle::Secondary,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendConsumerKey(0x00B5));
                        }),
                    )),
            )
            // Iconic Volume Row
            .child(
                div()
                    .p_1p5()
                    .rounded(px(12.))
                    .bg(c_bg())
                    .border_1()
                    .border_color(c_border())
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(
                        div().flex_1().flex().justify_center().child(icon_btn(
                            "md-vd",
                            "icons/volume-1.svg",
                            36.,
                            BtnStyle::Ghost,
                            !media_enabled,
                            cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::SendConsumerKey(0x00EA));
                            }),
                        )),
                    )
                    .child(
                        div().flex_1().flex().justify_center().child(icon_btn(
                            "md-mute",
                            "icons/volume-x.svg",
                            36.,
                            BtnStyle::Ghost,
                            !media_enabled,
                            cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::SendConsumerKey(0x00E2));
                            }),
                        )),
                    )
                    .child(
                        div().flex_1().flex().justify_center().child(icon_btn(
                            "md-vu",
                            "icons/volume-2.svg",
                            36.,
                            BtnStyle::Ghost,
                            !media_enabled,
                            cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::SendConsumerKey(0x00E9));
                            }),
                        )),
                    ),
            );

        let presenter_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(
                div()
                    .text_size(px(13.))
                    .font_weight(gpui::FontWeight::SEMIBOLD)
                    .text_color(c_text())
                    .child("Presenter & Player"),
            )
            .child(
                div()
                    .flex()
                    .gap_2()
                    .child(div().flex_1().child(action_tile(
                        "pr-left",
                        "icons/rewind.svg",
                        "Back",
                        Some("Left Arrow".into()),
                        false,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendMediaKeystroke { modifier: 0, keycode: 0x50 });
                        }),
                    )))
                    .child(div().flex_1().child(action_tile(
                        "pr-right",
                        "icons/fast-forward.svg",
                        "Forward",
                        Some("Right Arrow".into()),
                        false,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendMediaKeystroke { modifier: 0, keycode: 0x4F });
                        }),
                    ))),
            )
            .child(
                div()
                    .flex()
                    .gap_2()
                    .child(div().flex_1().child(action_tile(
                        "pr-f5",
                        "icons/presentation.svg",
                        "Slideshow",
                        Some("F5".into()),
                        false,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendMediaKeystroke { modifier: 0, keycode: 0x3E });
                        }),
                    )))
                    .child(div().flex_1().child(action_tile(
                        "pr-blk",
                        "icons/monitor-off.svg",
                        "Black Screen",
                        Some("B".into()),
                        false,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendMediaKeystroke { modifier: 0, keycode: 0x05 });
                        }),
                    ))),
            )
            .child(
                div()
                    .flex()
                    .gap_2()
                    .child(div().flex_1().child(ui_btn(
                        "pr-pvd",
                        "Player -",
                        Some("icons/arrow-down.svg"),
                        BtnStyle::Secondary,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendMediaKeystroke { modifier: 0, keycode: 0x51 });
                        }),
                    )))
                    .child(div().flex_1().child(ui_btn(
                        "pr-pvu",
                        "Player +",
                        Some("icons/arrow-up.svg"),
                        BtnStyle::Secondary,
                        !media_enabled,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::SendMediaKeystroke { modifier: 0, keycode: 0x52 });
                        }),
                    ))),
            );

        div()
            .flex()
            .items_start()
            .gap_4()
            .child(deck_card)
            .child(
                div()
                    .w(px(340.))
                    .flex_shrink_0()
                    .flex()
                    .flex_col()
                    .gap_4()
                    .child(media_card)
                    .child(presenter_card),
            )
    }

    fn render_link_tab(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let local = &self.snap.local_input_status;
        let ls = &self.snap.link_state;
        let is_locked = local.permission == PermissionState::Locked;
        let is_granted = local.permission == PermissionState::Granted;

        let mut this_pc_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3p5()
            .child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header(
                        "icons/laptop.svg",
                        format!("This PC ({})", local.platform.to_uppercase()),
                        Some(local.title.clone().into()),
                    ))
                    .child(icon_btn(
                        "link-recheck-perm",
                        "icons/refresh-cw.svg",
                        30.,
                        BtnStyle::Secondary,
                        false,
                        cx.listener(|this, _, _, _| {
                            this.backend.send(BackendCmd::RecheckLocalInputPermission);
                        }),
                    )),
            )
            .child(field_group(
                "Device Name",
                div()
                    .flex()
                    .items_center()
                    .gap_2()
                    .child(div().flex_1().min_w_0().child(styled_input(&self.link_device_rename_input)))
                    .child(ui_btn_input_h(
                        "link-save-self-name",
                        "Save",
                        Some("icons/save.svg"),
                        BtnStyle::Secondary,
                        false,
                        cx.listener(|this, _, _, cx| {
                            let name = this
                                .link_device_rename_input
                                .read(cx)
                                .value()
                                .trim()
                                .to_string();
                            if !name.is_empty() {
                                this.backend.send(BackendCmd::LinkRenameDevice {
                                    device_id: this.snap.settings.link_device_id.clone(),
                                    name,
                                });
                            }
                        }),
                    )),
            ))
            .child(
                div()
                    .when(is_locked, |d| d.opacity(0.5))
                    .child(
                        Switch::new("link-allow-direct")
                            .checked(self.snap.settings.link_allow_direct_input && is_granted)
                            .disabled(!is_granted)
                            .label(if is_locked {
                                "Allow Direct Input (Locked — grant OS permission below)"
                            } else {
                                "Allow Direct Input from My Other Devices"
                            })
                            .on_click(cx.listener(|this, val, _, _| {
                                this.backend.send(BackendCmd::LinkSetAllowDirectInput(*val));
                            })),
                    ),
            );

        if is_locked {
            let mut lock_box = div()
                .p_3()
                .rounded(px(12.))
                .bg(c_surface_hi())
                .border_1()
                .border_color(c_warn())
                .flex()
                .flex_col()
                .gap_2()
                .child(div().text_size(px(12.)).text_color(c_warn()).child(local.detail.clone()));

            if let Some(cmd) = &local.setup_command {
                lock_box = lock_box.child(
                    div()
                        .p_2()
                        .rounded(px(8.))
                        .bg(c_bg())
                        .border_1()
                        .border_color(c_border())
                        .text_size(px(11.5))
                        .text_color(c_muted())
                        .child(cmd.clone()),
                );
            }

            if local.settings_url.is_some() {
                lock_box = lock_box.child(ui_btn_sm(
                    "link-open-os-settings",
                    "Open Accessibility Settings",
                    Some("icons/settings.svg"),
                    BtnStyle::Primary,
                    false,
                    cx.listener(|this, _, _, _| {
                        this.backend.send(BackendCmd::OpenLocalInputSettings);
                    }),
                ));
            }
            this_pc_card = this_pc_card.child(lock_box);
        }

        let mut active_session_card = None;
        if let Some(sess) = &ls.active_session {
            let mut card = self
                .card()
                .border_color(if sess.connected { c_ready() } else { c_warn() })
                .flex()
                .flex_col()
                .gap_3p5()
                .child(
                    div()
                        .flex()
                        .items_center()
                        .justify_between()
                        .gap_2()
                        .child(card_header(
                            "icons/link-2.svg",
                            format!("E2EE Session ({}) · {}", sess.role.to_uppercase(), sess.peer_name),
                            Some(
                                match &sess.sas {
                                    Some(sas) if sas.len() == 6 => format!(
                                        "SAS: {} {} · {} cmd(s)",
                                        &sas[..3],
                                        &sas[3..],
                                        sess.packets_handled
                                    ),
                                    _ => "Establishing E2EE keys...".to_string(),
                                }
                                .into(),
                            ),
                        ))
                        .child(ui_btn_sm(
                            "link-disc-sess",
                            "Disconnect",
                            Some("icons/unlink.svg"),
                            BtnStyle::Danger,
                            false,
                            cx.listener(|this, _, _, _| {
                                this.backend.send(BackendCmd::LinkDisconnectSession);
                            }),
                        )),
                );

            if let Some(caps) = &sess.capabilities {
                if let Some(note) = &caps.permission_note {
                    card = card.child(
                        div()
                            .p_2p5()
                            .rounded(px(8.))
                            .bg(c_surface_hi())
                            .border_1()
                            .border_color(c_warn())
                            .text_size(px(11.5))
                            .text_color(c_warn())
                            .child(note.clone()),
                    );
                }
            }

            if sess.role == "client" && sess.connected {
                let can_media = sess
                    .capabilities
                    .as_ref()
                    .map(|c| c.supports_media)
                    .unwrap_or(false);
                card = card
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_2()
                            .child(
                                div().flex_1().min_w_0().child(
                                    styled_input(&self.link_remote_text_input)
                                        .mask_toggle()
                                        .cleanable(true),
                                ),
                            )
                            .child(ui_btn_input_h(
                                "link-send-remote",
                                "Send",
                                Some("icons/send.svg"),
                                BtnStyle::Primary,
                                false,
                                cx.listener(|this, _, window, cx| {
                                    let text = this
                                        .link_remote_text_input
                                        .read(cx)
                                        .value()
                                        .to_string();
                                    if text.is_empty() {
                                        return;
                                    }
                                    this.backend.send(BackendCmd::LinkSendRemoteText {
                                        text,
                                        press_enter: this.link_remote_enter,
                                    });
                                    this.link_remote_text_input
                                        .update(cx, |s, cx| s.set_value("", window, cx));
                                }),
                            )),
                    )
                    .child(
                        Switch::new("link-remote-enter")
                            .checked(self.link_remote_enter)
                            .label("Press Enter after typing")
                            .on_click(cx.listener(|this, val, _, cx| {
                                this.link_remote_enter = *val;
                                cx.notify();
                            })),
                    );
                if can_media {
                    card = card.child(
                        div()
                            .p_2()
                            .rounded(px(10.))
                            .bg(c_bg())
                            .border_1()
                            .border_color(c_border())
                            .flex()
                            .items_center()
                            .justify_center()
                            .gap_2()
                            .child(icon_btn(
                                "lm-prev",
                                "icons/skip-back.svg",
                                38.,
                                BtnStyle::Secondary,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkSendRemoteConsumerKey(0x00B6));
                                }),
                            ))
                            .child(icon_btn(
                                "lm-play",
                                "icons/play.svg",
                                40.,
                                BtnStyle::Primary,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkSendRemoteConsumerKey(0x00CD));
                                }),
                            ))
                            .child(icon_btn(
                                "lm-next",
                                "icons/skip-forward.svg",
                                38.,
                                BtnStyle::Secondary,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkSendRemoteConsumerKey(0x00B5));
                                }),
                            ))
                            .child(div().w(px(1.)).h(px(24.)).bg(c_border()).mx_1())
                            .child(icon_btn(
                                "lm-vd",
                                "icons/volume-1.svg",
                                38.,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkSendRemoteConsumerKey(0x00EA));
                                }),
                            ))
                            .child(icon_btn(
                                "lm-mute",
                                "icons/volume-x.svg",
                                38.,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkSendRemoteConsumerKey(0x00E2));
                                }),
                            ))
                            .child(icon_btn(
                                "lm-vu",
                                "icons/volume-2.svg",
                                38.,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkSendRemoteConsumerKey(0x00E9));
                                }),
                            )),
                    );
                }
            }
            active_session_card = Some(card);
        }

        let mut account_card = self.card().flex().flex_col().gap_3();
        if !ls.signed_in {
            if let Some(pending_email) = &ls.pending_verification_email {
                account_card = account_card
                    .child(card_header(
                        "icons/shield-check.svg",
                        "Verify Your Email",
                        Some(format!("Enter the 6-digit code sent to {pending_email}").into()),
                    ))
                    .child(field_group(
                        "Verification Code",
                        styled_input(&self.link_otp_input),
                    ))
                    .child(ui_btn_full(
                        "link-verify-btn",
                        "Verify & Sign In",
                        Some("icons/check.svg"),
                        BtnStyle::Primary,
                        false,
                        cx.listener(|this, _, _, cx| {
                            let code = this.link_otp_input.read(cx).value().trim().to_string();
                            if !code.is_empty() {
                                this.backend.send(BackendCmd::LinkVerifyEmail { code });
                            }
                        }),
                    ));
            } else {
                account_card = account_card
                    .child(
                        seg_bar()
                            .w_full()
                            .child(seg_item(
                                "link-mode-login",
                                "Sign In",
                                Some("icons/log-in.svg"),
                                !self.link_register_mode,
                                true,
                                cx.listener(|this, _, _, cx| {
                                    this.link_register_mode = false;
                                    cx.notify();
                                }),
                            ))
                            .child(seg_item(
                                "link-mode-reg",
                                "Register",
                                Some("icons/user.svg"),
                                self.link_register_mode,
                                true,
                                cx.listener(|this, _, _, cx| {
                                    this.link_register_mode = true;
                                    cx.notify();
                                }),
                            )),
                    )
                    .child(field_group(
                        "Link Server URL",
                        styled_input(&self.link_server_input),
                    ))
                    .when(self.link_register_mode, |d| {
                        d.child(
                            div()
                                .flex()
                                .gap_2p5()
                                .child(div().flex_1().min_w_0().child(field_group(
                                    "Display Name",
                                    styled_input(&self.link_name_input),
                                )))
                                .child(div().flex_1().min_w_0().child(field_group(
                                    "Access Key",
                                    styled_input(&self.link_access_key_input).mask_toggle(),
                                ))),
                        )
                        .child(
                            div()
                                .flex()
                                .gap_2p5()
                                .child(div().flex_1().min_w_0().child(field_group(
                                    "Email",
                                    styled_input(&self.link_email_input),
                                )))
                                .child(div().flex_1().min_w_0().child(field_group(
                                    "Password",
                                    styled_input(&self.link_pass_input).mask_toggle(),
                                ))),
                        )
                    })
                    .when(!self.link_register_mode, |d| {
                        d.child(field_group(
                            "Email",
                            styled_input(&self.link_email_input),
                        ))
                        .child(field_group(
                            "Password",
                            styled_input(&self.link_pass_input).mask_toggle(),
                        ))
                    })
                    .when_some(ls.last_error.clone(), |d, err| {
                        d.child(div().text_size(px(11.5)).text_color(c_danger()).child(err))
                    })
                    .child(ui_btn_full(
                        "link-auth-submit",
                        if self.link_register_mode {
                            "Create Account"
                        } else {
                            "Sign In"
                        },
                        Some("icons/log-in.svg"),
                        BtnStyle::Primary,
                        ls.busy,
                        cx.listener(|this, _, window, cx| {
                            let server_url = this.link_server_input.read(cx).value().trim().to_string();
                            let email = this.link_email_input.read(cx).value().trim().to_string();
                            let password = this.link_pass_input.read(cx).value().to_string();
                            if this.link_register_mode {
                                let name = this.link_name_input.read(cx).value().trim().to_string();
                                let access_key = this.link_access_key_input.read(cx).value().trim().to_string();
                                this.backend.send(BackendCmd::LinkRegister {
                                    server_url,
                                    access_key,
                                    name,
                                    email,
                                    password,
                                });
                            } else {
                                this.backend.send(BackendCmd::LinkLogin {
                                    server_url,
                                    email,
                                    password,
                                });
                            }
                            this.link_pass_input.update(cx, |s, cx| s.set_value("", window, cx));
                        }),
                    ));
            }
        } else {
            let user_label = ls
                .user
                .as_ref()
                .map(|u| format!("{} ({})", u.name, u.email))
                .unwrap_or_else(|| "Signed in".to_string());
            account_card = account_card.child(
                div()
                    .flex()
                    .items_center()
                    .justify_between()
                    .gap_2()
                    .child(card_header(
                        "icons/user.svg",
                        user_label,
                        Some(
                            if ls.inbox_connected {
                                format!("Live sync active · Key {}", ls.identity_fingerprint)
                            } else {
                                "Reconnecting live sync...".to_string()
                            }
                            .into(),
                        ),
                    ))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap_1p5()
                            .child(icon_btn(
                                "link-refresh-devs",
                                "icons/refresh-cw.svg",
                                30.,
                                BtnStyle::Secondary,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkRefreshDevices);
                                }),
                            ))
                            .child(ui_btn_sm(
                                "link-logout-btn",
                                "Sign Out",
                                Some("icons/log-out.svg"),
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, _, _| {
                                    this.backend.send(BackendCmd::LinkLogout);
                                }),
                            )),
                    ),
            );
        }

        let mut devices_card = self
            .card()
            .flex()
            .flex_col()
            .gap_3()
            .child(card_header(
                "icons/users.svg",
                "My Devices (Direct & Dongle)",
                None,
            ));

        let others: Vec<_> = ls
            .my_devices
            .iter()
            .filter(|d| d.id != self.snap.settings.link_device_id)
            .collect();
        if !ls.signed_in {
            devices_card = devices_card.child(empty_state(
                "icons/smartphone.svg",
                "Sign in to link devices",
                "Control your other PCs and Android phones directly with E2EE.",
            ));
        } else if others.is_empty() {
            devices_card = devices_card.child(empty_state(
                "icons/smartphone.svg",
                "No other devices linked",
                "Sign in to this account on your phone or another PC.",
            ));
        } else {
            for dev in others {
                let id_conn = dev.id.clone();
                let id_del = dev.id.clone();
                let mut status_parts = Vec::new();
                if dev.direct_input_ready {
                    status_parts.push("Direct Input".to_string());
                }
                if dev.hosting {
                    status_parts.push(format!("Dongle: {}", dev.dongle_name.as_deref().unwrap_or("Ready")));
                }
                let status_str = if dev.online {
                    if status_parts.is_empty() { "Online".into() } else { status_parts.join(" · ") }
                } else {
                    "Offline".into()
                };
                devices_card = devices_card.child(
                    div()
                        .p_3()
                        .rounded(px(12.))
                        .bg(c_surface_hi())
                        .border_1()
                        .border_color(c_border())
                        .flex()
                        .items_center()
                        .justify_between()
                        .gap_2()
                        .child(
                            div()
                                .flex()
                                .flex_col()
                                .gap_0p5()
                                .child(
                                    div()
                                        .text_size(px(13.))
                                        .font_weight(gpui::FontWeight::MEDIUM)
                                        .text_color(c_text())
                                        .child(format!("{} [{}]", dev.name, dev.platform.to_uppercase())),
                                )
                                .child(
                                    div()
                                        .text_size(px(11.5))
                                        .text_color(if dev.can_receive_commands() {
                                            c_ready()
                                        } else {
                                            c_muted()
                                        })
                                        .child(status_str),
                                ),
                        )
                        .child(
                            div()
                                .flex()
                                .items_center()
                                .gap_1p5()
                                .child(ui_btn_sm(
                                    SharedString::from(format!("lc-{}", dev.id)),
                                    "Connect",
                                    Some("icons/plug.svg"),
                                    BtnStyle::Primary,
                                    !dev.online,
                                    cx.listener(move |this, _, _, _| {
                                        this.backend.send(BackendCmd::LinkConnectOwnDevice(id_conn.clone()));
                                    }),
                                ))
                                .child(icon_btn(
                                    SharedString::from(format!("ld-{}", dev.id)),
                                    "icons/trash.svg",
                                    30.,
                                    BtnStyle::Ghost,
                                    false,
                                    cx.listener(move |this, _, _, _| {
                                        this.backend.send(BackendCmd::LinkDeleteDevice(id_del.clone()));
                                    }),
                                )),
                        ),
                );
            }
        }

        if !ls.signed_in {
            div()
                .flex()
                .items_start()
                .gap_4()
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .child(account_card),
                )
                .child(
                    div()
                        .w(px(400.))
                        .flex_shrink_0()
                        .flex()
                        .flex_col()
                        .gap_4()
                        .child(this_pc_card)
                        .child(devices_card),
                )
        } else {
            div()
                .flex()
                .items_start()
                .gap_4()
                .child(
                    div()
                        .w(px(390.))
                        .flex_shrink_0()
                        .flex()
                        .flex_col()
                        .gap_4()
                        .child(account_card)
                        .child(this_pc_card),
                )
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap_4()
                        .when_some(active_session_card, |d, c| d.child(c))
                        .child(devices_card),
                )
        }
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
                    .rounded(px(12.))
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
                    .rounded(px(12.))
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
                            .child(div().text_size(px(13.5)).font_weight(gpui::FontWeight::SEMIBOLD).text_color(c_text()).child("Quick Type Palette"))
                            .child(icon_btn(
                                "close-qp",
                                "icons/x.svg",
                                30.,
                                BtnStyle::Ghost,
                                false,
                                cx.listener(|this, _, _, cx| {
                                    this.quick_palette_open = false;
                                    cx.notify();
                                }),
                            )),
                    )
                    .child(styled_input(&self.quick_search_input).cleanable(true))
                    .child(results),
            )
    }
}

impl Render for GhostDesktopApp {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let radii = window_radii(window);
        let (page_title, content) = match self.tab {
            NavTab::Type => ("Type & Presets", self.render_type_tab(cx).into_any_element()),
            NavTab::Deck => ("Deck & Media", self.render_deck_tab(cx).into_any_element()),
            NavTab::Vault => ("Vault & 2FA", self.render_vault_tab(cx).into_any_element()),
            NavTab::Link => ("GHOST Link", self.render_link_tab(cx).into_any_element()),
            NavTab::Devices => ("Devices", self.render_devices_tab(cx).into_any_element()),
            NavTab::Passkeys => ("Passkeys", self.render_passkeys_tab(cx).into_any_element()),
            NavTab::Settings => ("Settings", self.render_settings_tab(cx).into_any_element()),
        };

        div()
            .relative()
            .size_full()
            .overflow_hidden()
            .rounded_tl(radii.top_left)
            .rounded_tr(radii.top_right)
            .rounded_bl(radii.bottom_left)
            .rounded_br(radii.bottom_right)
            .bg(c_bg())
            .text_color(c_text())
            .flex()
            .flex_col()
            .child(self.render_title_bar(cx))
            .child(
                div()
                    .flex_1()
                    .min_h_0()
                    .flex()
                    .child(self.render_sidebar(radii.bottom_left, cx))
                    .child(
                        div()
                            .flex_1()
                            .min_w_0()
                            .h_full()
                            .flex()
                            .flex_col()
                            .justify_between()
                            .child(
                                div()
                                    .id("main-scroll")
                                    .flex_1()
                                    .overflow_y_scroll()
                                    .px_6()
                                    .py_4()
                                    .child(
                                        div()
                                            .max_w(px(1220.))
                                            .w_full()
                                            .mx_auto()
                                            .flex()
                                            .flex_col()
                                            .gap_3()
                                            .child(
                                                div()
                                                    .pb_0p5()
                                                    .text_size(px(17.))
                                                    .font_weight(gpui::FontWeight::SEMIBOLD)
                                                    .text_color(c_text())
                                                    .child(page_title),
                                            )
                                            .child(self.render_banners(cx))
                                            .child(content),
                                    ),
                            )
                            .child(
                                div()
                                    .h(px(28.))
                                    .px_5()
                                    .rounded_br(radii.bottom_right)
                                    .border_t_1()
                                    .border_color(c_border())
                                    .bg(c_rail())
                                    .flex()
                                    .items_center()
                                    .text_size(px(11.))
                                    .text_color(c_muted())
                                    .child(self.snap.status_message.clone()),
                            ),
                    ),
            )
            .when(self.quick_palette_open, |d| {
                d.child(self.render_quick_palette(cx))
            })
    }
}
