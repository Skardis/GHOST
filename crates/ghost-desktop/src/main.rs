mod autostart;
mod backend;
mod bitwarden;
mod ble;
mod fido_backup;
mod keepass;
mod keymap;
mod link;
mod models;
mod os_input;
mod ota;
mod storage;
mod totp;
mod tray;
mod ui;

use std::sync::{Arc, Mutex};

use gpui::{
    px, rgb, size, App, AppContext, Bounds, QuitMode, WindowBounds,
};
use gpui_component::{Root, Theme, ThemeMode, TitleBar};

use crate::backend::spawn_backend;
use crate::tray::init_tray_and_hotkey;
use crate::ui::GhostDesktopApp;

#[cfg(target_os = "linux")]
fn ensure_linux_desktop_entry() {
    let Ok(home) = std::env::var("HOME") else {
        return;
    };
    let data_home = std::env::var("XDG_DATA_HOME")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|_| std::path::PathBuf::from(home).join(".local/share"));

    let icons_dir = data_home.join("icons/hicolor/scalable/apps");
    if std::fs::create_dir_all(&icons_dir).is_ok() {
        let icon_path = icons_dir.join("dev.ghost.desktop.svg");
        let _ = std::fs::write(&icon_path, include_str!("../assets/dev.ghost.desktop.svg"));
    }

    let apps_dir = data_home.join("applications");
    if std::fs::create_dir_all(&apps_dir).is_ok() {
        let exe = std::env::current_exe()
            .map(|p| p.display().to_string())
            .unwrap_or_else(|_| "ghost-desktop".to_string());
        let template = include_str!("../assets/dev.ghost.desktop.desktop");
        let content = template.replace("Exec=ghost-desktop", &format!("Exec={exe}"));
        let desktop_path = apps_dir.join("dev.ghost.desktop.desktop");
        let _ = std::fs::write(&desktop_path, content);
    }
}

fn main() {
    if std::env::args().any(|a| a == "--version" || a == "-V") {
        println!("ghost-desktop {}", env!("CARGO_PKG_VERSION"));
        return;
    }

    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new("info")),
        )
        .init();

    if std::env::args().any(|a| a == "--headless") {
        let storage = storage::AppStorage::open_headless()
            .expect("Failed to open GHOST data directory");
        let Some(_guard) = autostart::HeadlessInstanceGuard::acquire(storage.data_dir()) else {
            tracing::info!("ghost-desktop headless daemon is already running; exiting.");
            return;
        };
        tracing::info!("Starting ghost-desktop in headless background mode");
        backend::run_headless_blocking();
        return;
    }

    #[cfg(target_os = "linux")]
    ensure_linux_desktop_entry();

    let _gui_guard = storage::AppStorage::open()
        .ok()
        .and_then(|s| autostart::GuiPresenceGuard::acquire(s.data_dir()));

    let mut shell = init_tray_and_hotkey();
    let backend = spawn_backend(shell.hotkey_registered, shell.hotkey_note.clone());
    let shell_rx = Arc::new(Mutex::new(
        shell.take_receiver().expect("shell receiver missing"),
    ));
    let _tray_guard = shell;

    let quit_mode = if backend.read().settings.minimize_to_tray {
        QuitMode::Explicit
    } else {
        QuitMode::LastWindowClosed
    };

    gpui_platform::application()
        .with_assets(gpui_kit_assets::AllAssets)
        .with_quit_mode(quit_mode)
        .run(move |cx: &mut App| {
            gpui_component::init(cx);
            Theme::change(ThemeMode::Dark, None, cx);
            {
                let theme = Theme::global_mut(cx);
                theme.font_size = px(14.5);
                theme.mono_font_size = px(13.);
                theme.radius = px(9.);
                theme.radius_lg = px(14.);
                theme.window_radius = px(14.);
                theme.shadow = false;
                theme.colors.background = rgb(0x09090B).into();
                theme.colors.title_bar = rgb(0x0C0C0F).into();
                theme.colors.title_bar_border = rgb(0x1E1E26).into();
                theme.colors.border = rgb(0x23232C).into();
                theme.colors.input = rgb(0x2A2A36).into();
                theme.colors.ring = rgb(0x5A5A6E).into();
                theme.colors.secondary = rgb(0x1A1A22).into();
                theme.colors.secondary_hover = rgb(0x24242E).into();
                theme.colors.primary = rgb(0xF4F4F6).into();
                theme.colors.primary_foreground = rgb(0x09090B).into();
                theme.colors.primary_hover = rgb(0xE4E4EA).into();
            }

            #[cfg(target_os = "linux")]
            tracing::info!("GPUI compositor: {}", cx.compositor_name());

            let bounds = Bounds::centered(None, size(px(1100.), px(700.)), cx);
            let backend_win = backend.clone();
            let shell_rx_win = Arc::clone(&shell_rx);

            let mut opts = TitleBar::window_options();
            opts.window_bounds = Some(WindowBounds::Windowed(bounds));
            opts.window_min_size = Some(size(px(820.), px(540.)));
            opts.app_id = Some("dev.ghost.desktop".to_string());
            #[cfg(target_os = "linux")]
            {
                opts.window_background = gpui::WindowBackgroundAppearance::Transparent;
            }

            let open_task = cx.open_window(
                opts,
                |window, cx| {
                    let view = cx.new(|cx| {
                        GhostDesktopApp::new(backend_win, shell_rx_win, window, cx)
                    });
                    cx.new(|cx| Root::new(view, window, cx))
                },
            );
            cx.spawn(async move |cx| {
                if let Err(err) = open_task.await {
                    tracing::error!("Failed to open GHOST window: {err:#}");
                    let _ = cx.update(|cx| cx.quit());
                }
            })
            .detach();

            cx.activate(true);
        });
}
