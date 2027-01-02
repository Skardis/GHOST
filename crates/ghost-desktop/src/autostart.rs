use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct BackgroundServiceStatus {
    pub autostart_installed: bool,
    pub daemon_running: bool,
    pub boot_linger_enabled: bool,
    pub boot_unlock_supported: bool,
    pub detail: String,
}

#[cfg(unix)]
mod ipc {
    use std::fs;
    use std::os::unix::fs::PermissionsExt;
    use std::os::unix::net::{UnixListener, UnixStream};
    use std::path::{Path, PathBuf};

    pub struct SocketGuard {
        path: PathBuf,
        _listener: UnixListener,
    }

    impl SocketGuard {
        pub fn acquire(data_dir: &Path, name: &str) -> Option<Self> {
            let _ = fs::create_dir_all(data_dir);
            let path = data_dir.join(format!("{name}.sock"));
            if path.exists() {
                if UnixStream::connect(&path).is_ok() {
                    return None;
                }
                let _ = fs::remove_file(&path);
            }
            let listener = UnixListener::bind(&path).ok()?;
            let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
            Some(Self {
                path,
                _listener: listener,
            })
        }
    }

    impl Drop for SocketGuard {
        fn drop(&mut self) {
            let _ = fs::remove_file(&self.path);
        }
    }

    pub fn is_alive(data_dir: &Path, name: &str) -> bool {
        let path = data_dir.join(format!("{name}.sock"));
        path.exists() && UnixStream::connect(&path).is_ok()
    }
}

#[cfg(not(unix))]
mod ipc {
    use std::fs;
    use std::net::{SocketAddr, TcpListener, TcpStream};
    use std::path::{Path, PathBuf};
    use std::time::Duration;

    pub struct SocketGuard {
        path: PathBuf,
        _listener: TcpListener,
    }

    impl SocketGuard {
        pub fn acquire(data_dir: &Path, name: &str) -> Option<Self> {
            let _ = fs::create_dir_all(data_dir);
            if is_alive(data_dir, name) {
                return None;
            }
            let path = data_dir.join(format!("{name}.port"));
            let listener = TcpListener::bind("127.0.0.1:0").ok()?;
            let port = listener.local_addr().ok()?.port();
            fs::write(&path, port.to_string()).ok()?;
            Some(Self {
                path,
                _listener: listener,
            })
        }
    }

    impl Drop for SocketGuard {
        fn drop(&mut self) {
            let _ = fs::remove_file(&self.path);
        }
    }

    pub fn is_alive(data_dir: &Path, name: &str) -> bool {
        let path = data_dir.join(format!("{name}.port"));
        let Ok(raw) = fs::read_to_string(&path) else {
            return false;
        };
        let Ok(port) = raw.trim().parse::<u16>() else {
            return false;
        };
        let addr = SocketAddr::from(([127, 0, 0, 1], port));
        TcpStream::connect_timeout(&addr, Duration::from_millis(120)).is_ok()
    }
}

pub struct GuiPresenceGuard(#[allow(dead_code)] ipc::SocketGuard);

impl GuiPresenceGuard {
    pub fn acquire(data_dir: &Path) -> Option<Self> {
        ipc::SocketGuard::acquire(data_dir, "gui").map(Self)
    }
}

pub fn is_gui_running(data_dir: &Path) -> bool {
    ipc::is_alive(data_dir, "gui")
}

pub struct HeadlessInstanceGuard(#[allow(dead_code)] ipc::SocketGuard);

impl HeadlessInstanceGuard {
    pub fn acquire(data_dir: &Path) -> Option<Self> {
        ipc::SocketGuard::acquire(data_dir, "headless").map(Self)
    }
}

pub fn is_headless_running(data_dir: &Path) -> bool {
    ipc::is_alive(data_dir, "headless")
}

#[cfg(target_os = "linux")]
const SYSTEMD_UNIT_NAME: &str = "ghost-desktop.service";

#[cfg(target_os = "linux")]
fn systemd_unit_path() -> Option<PathBuf> {
    let config_home = std::env::var("XDG_CONFIG_HOME")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .map(PathBuf::from)
        .or_else(|| std::env::var("HOME").ok().map(|h| PathBuf::from(h).join(".config")))?;
    Some(config_home.join("systemd/user").join(SYSTEMD_UNIT_NAME))
}

#[cfg(target_os = "linux")]
fn current_username() -> Option<String> {
    std::env::var("USER")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .or_else(|| {
            std::process::Command::new("whoami")
                .output()
                .ok()
                .filter(|o| o.status.success())
                .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
                .filter(|s| !s.is_empty())
        })
}

#[cfg(target_os = "linux")]
fn format_exec_path(exe: &Path) -> String {
    let s = exe.display().to_string();
    if s.contains(' ') {
        format!("\"{s}\"")
    } else {
        s
    }
}

#[cfg(target_os = "macos")]
fn launch_agent_path() -> Option<PathBuf> {
    let home = std::env::var("HOME").ok()?;
    Some(PathBuf::from(home).join("Library/LaunchAgents/dev.ghost.desktop.headless.plist"))
}

pub fn autostart_installed() -> bool {
    #[cfg(target_os = "linux")]
    {
        systemd_unit_path().map(|p| p.exists()).unwrap_or(false)
    }
    #[cfg(target_os = "macos")]
    {
        launch_agent_path().map(|p| p.exists()).unwrap_or(false)
    }
    #[cfg(target_os = "windows")]
    {
        std::process::Command::new("reg")
            .args([
                "query",
                r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                "/v",
                "GhostDesktopHeadless",
            ])
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    {
        false
    }
}

pub fn boot_linger_enabled() -> bool {
    #[cfg(target_os = "linux")]
    {
        let Some(user) = current_username() else {
            return false;
        };
        let Ok(out) = std::process::Command::new("loginctl")
            .args(["show-user", &user, "-p", "Linger"])
            .output()
        else {
            return false;
        };
        out.status.success() && String::from_utf8_lossy(&out.stdout).trim() == "Linger=yes"
    }
    #[cfg(not(target_os = "linux"))]
    {
        false
    }
}

pub fn set_autostart_enabled(enabled: bool) -> anyhow::Result<String> {
    #[cfg(target_os = "linux")]
    {
        let unit_path = systemd_unit_path()
            .ok_or_else(|| anyhow::anyhow!("Unable to resolve XDG_CONFIG_HOME / HOME"))?;
        if enabled {
            let exe = std::env::current_exe()?;
            let exec_start = format!("{} --headless", format_exec_path(&exe));
            let unit = format!(
                "[Unit]\n\
Description=GHOST Desktop Headless Background Service\n\
After=network-online.target bluetooth.target\n\
Wants=network-online.target\n\
\n\
[Service]\n\
Type=simple\n\
ExecStart={exec_start}\n\
Restart=on-failure\n\
RestartSec=5\n\
Environment=RUST_LOG=info\n\
\n\
[Install]\n\
WantedBy=default.target\n"
            );
            if let Some(parent) = unit_path.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::write(&unit_path, unit)?;
            let reload = std::process::Command::new("systemctl")
                .args(["--user", "daemon-reload"])
                .output()?;
            if !reload.status.success() {
                let err = String::from_utf8_lossy(&reload.stderr).trim().to_string();
                anyhow::bail!("systemctl --user daemon-reload failed: {err}");
            }
            let enable = std::process::Command::new("systemctl")
                .args(["--user", "enable", "--now", SYSTEMD_UNIT_NAME])
                .output()?;
            if !enable.status.success() {
                let err = String::from_utf8_lossy(&enable.stderr).trim().to_string();
                anyhow::bail!("systemctl --user enable --now failed: {err}");
            }
            Ok("Headless background service enabled and started".to_string())
        } else {
            let _ = std::process::Command::new("systemctl")
                .args(["--user", "disable", "--now", SYSTEMD_UNIT_NAME])
                .output();
            if unit_path.exists() {
                let _ = std::fs::remove_file(&unit_path);
            }
            let _ = std::process::Command::new("systemctl")
                .args(["--user", "daemon-reload"])
                .output();
            Ok("Headless background service disabled".to_string())
        }
    }
    #[cfg(target_os = "macos")]
    {
        let plist_path = launch_agent_path()
            .ok_or_else(|| anyhow::anyhow!("Unable to resolve HOME for LaunchAgent"))?;
        if enabled {
            let exe = std::env::current_exe()?;
            let plist = format!(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n\
<plist version=\"1.0\">\n\
<dict>\n\
  <key>Label</key><string>dev.ghost.desktop.headless</string>\n\
  <key>ProgramArguments</key>\n\
  <array>\n\
    <string>{}</string>\n\
    <string>--headless</string>\n\
  </array>\n\
  <key>RunAtLoad</key><true/>\n\
  <key>KeepAlive</key><true/>\n\
</dict>\n\
</plist>\n",
                exe.display()
            );
            if let Some(parent) = plist_path.parent() {
                std::fs::create_dir_all(parent)?;
            }
            std::fs::write(&plist_path, plist)?;
            let out = std::process::Command::new("launchctl")
                .args(["load", "-w", &plist_path.display().to_string()])
                .output()?;
            if !out.status.success() {
                let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
                anyhow::bail!("launchctl load failed: {err}");
            }
            Ok("Headless LaunchAgent enabled and started".to_string())
        } else {
            let _ = std::process::Command::new("launchctl")
                .args(["unload", "-w", &plist_path.display().to_string()])
                .output();
            if plist_path.exists() {
                let _ = std::fs::remove_file(&plist_path);
            }
            Ok("Headless LaunchAgent disabled".to_string())
        }
    }
    #[cfg(target_os = "windows")]
    {
        if enabled {
            let exe = std::env::current_exe()?;
            let value = format!("\"{}\" --headless", exe.display());
            let out = std::process::Command::new("reg")
                .args([
                    "add",
                    r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                    "/v",
                    "GhostDesktopHeadless",
                    "/t",
                    "REG_SZ",
                    "/d",
                    &value,
                    "/f",
                ])
                .output()?;
            if !out.status.success() {
                let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
                anyhow::bail!("Failed to register startup entry: {err}");
            }
            Ok("Headless startup entry registered".to_string())
        } else {
            let _ = std::process::Command::new("reg")
                .args([
                    "delete",
                    r"HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
                    "/v",
                    "GhostDesktopHeadless",
                    "/f",
                ])
                .output();
            Ok("Headless startup entry removed".to_string())
        }
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    {
        let _ = enabled;
        anyhow::bail!("Autostart is not supported on this OS")
    }
}

pub fn set_boot_linger_enabled(enabled: bool) -> anyhow::Result<String> {
    #[cfg(target_os = "linux")]
    {
        let user = current_username()
            .ok_or_else(|| anyhow::anyhow!("Unable to determine current Linux username"))?;
        let action = if enabled {
            "enable-linger"
        } else {
            "disable-linger"
        };
        let out = std::process::Command::new("loginctl")
            .args([action, &user])
            .output()?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr).trim().to_string();
            anyhow::bail!(
                "loginctl {action} failed ({err}). Try running: sudo loginctl {action} {user}"
            );
        }
        if enabled {
            Ok("Pre-login boot unlock enabled (systemd user linger active)".to_string())
        } else {
            Ok("Pre-login boot unlock disabled (linger turned off)".to_string())
        }
    }
    #[cfg(not(target_os = "linux"))]
    {
        let _ = enabled;
        anyhow::bail!("Pre-login boot unlock is only supported on Linux (systemd + /dev/uinput).")
    }
}

pub fn query_status(data_dir: &Path) -> BackgroundServiceStatus {
    let installed = autostart_installed();
    let running = is_headless_running(data_dir);
    let linger = boot_linger_enabled();
    let supported = cfg!(target_os = "linux");

    let detail = if running && linger {
        "Headless daemon active · Boot unlock (linger) enabled".to_string()
    } else if running {
        "Headless daemon active (pauses while GUI is open)".to_string()
    } else if installed && linger {
        "Service installed · Boot unlock (linger) enabled".to_string()
    } else if installed {
        "Service installed (starts on login)".to_string()
    } else {
        "Not enabled".to_string()
    };

    BackgroundServiceStatus {
        autostart_installed: installed,
        daemon_running: running,
        boot_linger_enabled: linger,
        boot_unlock_supported: supported,
        detail,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ghost-autostart-test-{tag}-{}",
            uuid::Uuid::new_v4()
        ));
        let _ = std::fs::create_dir_all(&dir);
        dir
    }

    #[test]
    fn gui_presence_guard_tracks_lifetime() {
        let dir = temp_dir("gui");
        assert!(!is_gui_running(&dir));
        {
            let guard = GuiPresenceGuard::acquire(&dir);
            assert!(guard.is_some());
            assert!(is_gui_running(&dir));
        }
        assert!(!is_gui_running(&dir));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn headless_guard_prevents_double_instance() {
        let dir = temp_dir("headless");
        assert!(!is_headless_running(&dir));
        {
            let g1 = HeadlessInstanceGuard::acquire(&dir);
            assert!(g1.is_some());
            assert!(is_headless_running(&dir));
            let g2 = HeadlessInstanceGuard::acquire(&dir);
            assert!(g2.is_none());
        }
        assert!(!is_headless_running(&dir));
        let g3 = HeadlessInstanceGuard::acquire(&dir);
        assert!(g3.is_some());
        drop(g3);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
