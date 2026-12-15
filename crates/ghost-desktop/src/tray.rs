use std::sync::mpsc;

use global_hotkey::{
    hotkey::{Code, HotKey, Modifiers},
    GlobalHotKeyEvent, GlobalHotKeyManager,
};
use tray_icon::{
    menu::{Menu, MenuEvent, MenuItem, PredefinedMenuItem},
    Icon, TrayIcon, TrayIconBuilder, TrayIconEvent,
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DesktopShellEvent {
    ShowWindow,
    ToggleQuickPalette,
    Quit,
}

pub struct DesktopShellHandles {
    _tray: Option<TrayIcon>,
    _hotkey_manager: Option<GlobalHotKeyManager>,
    pub hotkey_registered: bool,
    pub hotkey_note: Option<String>,
    rx: Option<mpsc::Receiver<DesktopShellEvent>>,
}

impl DesktopShellHandles {
    pub fn take_receiver(&mut self) -> Option<mpsc::Receiver<DesktopShellEvent>> {
        self.rx.take()
    }
}

fn generate_ghost_icon_rgba() -> (Vec<u8>, u32, u32) {
    let w = 32usize;
    let h = 32usize;
    let mut rgba = vec![0u8; w * h * 4];

    for y in 0..h {
        for x in 0..w {
            let fx = x as f32 + 0.5;
            let fy = y as f32 + 0.5;
            let idx = (y * w + x) * 4;

            // Dark rounded square background
            let dx = (fx - 16.0).abs() - 10.0;
            let dy = (fy - 16.0).abs() - 10.0;
            let dist = dx.max(0.0).hypot(dy.max(0.0)) + dx.max(dy).min(0.0) - 5.0;
            if dist <= 0.0 {
                rgba[idx] = 18;
                rgba[idx + 1] = 18;
                rgba[idx + 2] = 18;
                rgba[idx + 3] = 255;

                // White minimalist ghost silhouette inside
                let head = ((fx - 16.0) / 7.2).powi(2) + ((fy - 13.5) / 7.2).powi(2) <= 1.0;
                let body = (9.0..=23.0).contains(&fx) && (13.5..=24.0).contains(&fy);
                let wave = fy <= 23.0 + 1.5 * ((fx - 9.0) * 0.9).sin();
                let in_ghost = (head || body) && wave;

                let left_eye = ((fx - 13.2).powi(2) + (fy - 14.0).powi(2)) <= 1.8;
                let right_eye = ((fx - 18.8).powi(2) + (fy - 14.0).powi(2)) <= 1.8;

                if in_ghost && !left_eye && !right_eye {
                    rgba[idx] = 245;
                    rgba[idx + 1] = 245;
                    rgba[idx + 2] = 245;
                    rgba[idx + 3] = 255;
                }
            }
        }
    }

    (rgba, w as u32, h as u32)
}

pub fn init_tray_and_hotkey() -> DesktopShellHandles {
    let (tx, rx) = mpsc::channel();

    // 1. System tray icon
    let menu = Menu::new();
    let item_open = MenuItem::new("Open GHOST", true, None);
    let item_quick = MenuItem::new("Quick Type Palette", true, None);
    let item_quit = MenuItem::new("Quit", true, None);
    let _ = menu.append(&item_open);
    let _ = menu.append(&item_quick);
    let _ = menu.append(&PredefinedMenuItem::separator());
    let _ = menu.append(&item_quit);

    let open_id = item_open.id().clone();
    let quick_id = item_quick.id().clone();
    let quit_id = item_quit.id().clone();

    let (rgba, w, h) = generate_ghost_icon_rgba();
    let tray = Icon::from_rgba(rgba, w, h).ok().and_then(|icon| {
        TrayIconBuilder::new()
            .with_menu(Box::new(menu))
            .with_tooltip("GHOST Security Suite")
            .with_icon(icon)
            .build()
            .ok()
    });

    // 2. Global hotkey (Ctrl+Alt+G on Linux/Windows, Cmd+Option+G on macOS)
    let mods = if cfg!(target_os = "macos") {
        Modifiers::META | Modifiers::ALT
    } else {
        Modifiers::CONTROL | Modifiers::ALT
    };
    let hotkey = HotKey::new(Some(mods), Code::KeyG);
    let hotkey_id = hotkey.id();

    let (hotkey_manager, hotkey_registered, hotkey_note) = match GlobalHotKeyManager::new() {
        Ok(mgr) => match mgr.register(hotkey) {
            Ok(()) => (Some(mgr), true, None),
            Err(e) => {
                let note = if cfg!(target_os = "linux")
                    && std::env::var_os("WAYLAND_DISPLAY").is_some()
                {
                    "Wayland blocks app-level global hotkeys — bind your DE shortcut or use Tray → Quick Type".to_string()
                } else {
                    format!("Global hotkey unavailable: {e}")
                };
                (Some(mgr), false, Some(note))
            }
        },
        Err(e) => {
            let note = if cfg!(target_os = "linux")
                && std::env::var_os("WAYLAND_DISPLAY").is_some()
            {
                "Wayland blocks app-level global hotkeys — use Tray → Quick Type".to_string()
            } else {
                format!("Global hotkey unavailable: {e}")
            };
            (None, false, Some(note))
        }
    };

    // 3. Dispatch tray/hotkey events on a small watcher thread
    let menu_rx = MenuEvent::receiver().clone();
    let tray_rx = TrayIconEvent::receiver().clone();
    let hk_rx = GlobalHotKeyEvent::receiver().clone();

    std::thread::spawn(move || {
        loop {
            while let Ok(ev) = menu_rx.try_recv() {
                if ev.id == open_id {
                    let _ = tx.send(DesktopShellEvent::ShowWindow);
                } else if ev.id == quick_id {
                    let _ = tx.send(DesktopShellEvent::ToggleQuickPalette);
                } else if ev.id == quit_id {
                    let _ = tx.send(DesktopShellEvent::Quit);
                }
            }
            while let Ok(ev) = tray_rx.try_recv() {
                if matches!(ev, TrayIconEvent::Click { .. } | TrayIconEvent::DoubleClick { .. }) {
                    let _ = tx.send(DesktopShellEvent::ShowWindow);
                }
            }
            while let Ok(ev) = hk_rx.try_recv() {
                if ev.id == hotkey_id && ev.state == global_hotkey::HotKeyState::Pressed {
                    let _ = tx.send(DesktopShellEvent::ToggleQuickPalette);
                }
            }
            std::thread::sleep(std::time::Duration::from_millis(40));
        }
    });

    DesktopShellHandles {
        _tray: tray,
        _hotkey_manager: hotkey_manager,
        hotkey_registered,
        hotkey_note,
        rx: Some(rx),
    }
}
