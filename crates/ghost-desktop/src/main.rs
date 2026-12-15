mod backend;
mod bitwarden;
mod ble;
mod fido_backup;
mod keymap;
mod models;
mod ota;
mod storage;
mod tray;
mod ui;

use std::sync::{Arc, Mutex};

use gpui::{
    px, size, App, AppContext, Bounds, QuitMode, WindowBounds, WindowOptions,
};
use gpui_component::{Root, Theme, ThemeMode};

use crate::backend::spawn_backend;
use crate::tray::init_tray_and_hotkey;
use crate::ui::GhostDesktopApp;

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
        .with_quit_mode(quit_mode)
        .run(move |cx: &mut App| {
            gpui_component::init(cx);
            Theme::change(ThemeMode::Dark, None, cx);

            #[cfg(target_os = "linux")]
            tracing::info!("GPUI compositor: {}", cx.compositor_name());

            let bounds = Bounds::centered(None, size(px(980.), px(680.)), cx);
            let backend_win = backend.clone();
            let shell_rx_win = Arc::clone(&shell_rx);

            let open_task = cx.open_window(
                WindowOptions {
                    window_bounds: Some(WindowBounds::Windowed(bounds)),
                    titlebar: Some(gpui::TitlebarOptions {
                        title: Some("GHOST".into()),
                        ..Default::default()
                    }),
                    app_id: Some("dev.ghost.desktop".to_string()),
                    ..Default::default()
                },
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
