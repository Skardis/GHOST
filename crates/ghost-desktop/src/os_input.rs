use std::sync::Mutex;

use serde::{Deserialize, Serialize};

use crate::keymap::{encode_text, layout_by_id};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PermissionState {
    Granted,
    Locked,
    Unsupported,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalInputStatus {
    pub platform: String,
    pub permission: PermissionState,
    pub title: String,
    pub detail: String,
    pub settings_url: Option<String>,
    pub setup_command: Option<String>,
    pub supports_text: bool,
    pub supports_media: bool,
    pub supports_mouse: bool,
}

impl Default for LocalInputStatus {
    fn default() -> Self {
        Self {
            platform: LocalInputEngine::current_platform().to_string(),
            permission: PermissionState::Locked,
            title: "Checking local input...".to_string(),
            detail: String::new(),
            settings_url: None,
            setup_command: None,
            supports_text: false,
            supports_media: false,
            supports_mouse: false,
        }
    }
}

#[derive(Debug, Clone)]
pub enum LocalInputError {
    PermissionRequired(String),
    Failed(String),
}

impl std::fmt::Display for LocalInputError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::PermissionRequired(msg) | Self::Failed(msg) => f.write_str(msg),
        }
    }
}

impl std::error::Error for LocalInputError {}

pub struct LocalInputEngine {
    inner: Mutex<PlatformInner>,
}

impl Default for LocalInputEngine {
    fn default() -> Self {
        Self::new()
    }
}

impl LocalInputEngine {
    pub fn new() -> Self {
        Self {
            inner: Mutex::new(PlatformInner::new()),
        }
    }

    pub fn current_platform() -> &'static str {
        if cfg!(target_os = "linux") {
            "linux"
        } else if cfg!(target_os = "windows") {
            "windows"
        } else if cfg!(target_os = "macos") {
            "macos"
        } else {
            "unknown"
        }
    }

    pub fn check_status(&self) -> LocalInputStatus {
        platform_check_status()
    }

    pub fn open_permission_settings() -> anyhow::Result<String> {
        #[cfg(target_os = "macos")]
        {
            let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";
            let status = std::process::Command::new("open").arg(url).status()?;
            if status.success() {
                Ok("Opened macOS Accessibility settings".to_string())
            } else {
                anyhow::bail!("Failed to open System Settings (exit {status})")
            }
        }
        #[cfg(target_os = "linux")]
        {
            Ok("Run the udev command shown above in a terminal, then log out/in (or reboot) and click Re-check Permission.".to_string())
        }
        #[cfg(target_os = "windows")]
        {
            Ok("No extra OS permission is required on Windows.".to_string())
        }
        #[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
        {
            Ok("Platform does not expose automated permission settings.".to_string())
        }
    }

    pub fn type_text(
        &self,
        text: &str,
        layout_id: &str,
        press_enter: bool,
        delay_ms: u8,
    ) -> Result<(), LocalInputError> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| LocalInputError::Failed("Input lock poisoned".into()))?;
        inner.type_text(text, layout_id, press_enter, delay_ms)
    }

    pub fn type_keystrokes(
        &self,
        keystrokes: &[(u8, u8)],
        delay_ms: u8,
    ) -> Result<(), LocalInputError> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| LocalInputError::Failed("Input lock poisoned".into()))?;
        inner.type_keystrokes(keystrokes, delay_ms)
    }

    pub fn send_consumer_key(&self, usage_id: u16) -> Result<(), LocalInputError> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| LocalInputError::Failed("Input lock poisoned".into()))?;
        inner.send_consumer_key(usage_id)
    }

    pub fn send_mouse_report(
        &self,
        buttons: u8,
        dx: i8,
        dy: i8,
        wheel: i8,
        pan: i8,
    ) -> Result<(), LocalInputError> {
        let mut inner = self
            .inner
            .lock()
            .map_err(|_| LocalInputError::Failed("Input lock poisoned".into()))?;
        inner.send_mouse_report(buttons, dx, dy, wheel, pan)
    }
}

/// Maps a USB HID keyboard usage code (Boot protocol page 0x07) to Linux evdev `KEY_*` code.
#[allow(dead_code)]
pub fn hid_to_evdev(hid: u8) -> Option<u16> {
    match hid {
        // Letters a..=z
        0x04 => Some(30), // A
        0x05 => Some(48), // B
        0x06 => Some(46), // C
        0x07 => Some(32), // D
        0x08 => Some(18), // E
        0x09 => Some(33), // F
        0x0A => Some(34), // G
        0x0B => Some(35), // H
        0x0C => Some(23), // I
        0x0D => Some(36), // J
        0x0E => Some(37), // K
        0x0F => Some(38), // L
        0x10 => Some(50), // M
        0x11 => Some(49), // N
        0x12 => Some(24), // O
        0x13 => Some(25), // P
        0x14 => Some(16), // Q
        0x15 => Some(19), // R
        0x16 => Some(31), // S
        0x17 => Some(20), // T
        0x18 => Some(22), // U
        0x19 => Some(47), // V
        0x1A => Some(17), // W
        0x1B => Some(45), // X
        0x1C => Some(21), // Y
        0x1D => Some(44), // Z
        // Digits 1..=0
        0x1E => Some(2),  // 1
        0x1F => Some(3),  // 2
        0x20 => Some(4),  // 3
        0x21 => Some(5),  // 4
        0x22 => Some(6),  // 5
        0x23 => Some(7),  // 6
        0x24 => Some(8),  // 7
        0x25 => Some(9),  // 8
        0x26 => Some(10), // 9
        0x27 => Some(11), // 0
        // Whitespace / editing
        0x28 => Some(28), // Enter
        0x29 => Some(1),  // Esc
        0x2A => Some(14), // Backspace
        0x2B => Some(15), // Tab
        0x2C => Some(57), // Space
        // Punctuation
        0x2D => Some(12), // -
        0x2E => Some(13), // =
        0x2F => Some(26), // [
        0x30 => Some(27), // ]
        0x31 => Some(43), // \
        0x32 => Some(43), // Non-US #
        0x33 => Some(39), // ;
        0x34 => Some(40), // '
        0x35 => Some(41), // `
        0x36 => Some(51), // ,
        0x37 => Some(52), // .
        0x38 => Some(53), // /
        0x39 => Some(58), // Caps Lock
        // F1..=F12
        0x3A => Some(59),
        0x3B => Some(60),
        0x3C => Some(61),
        0x3D => Some(62),
        0x3E => Some(63),
        0x3F => Some(64),
        0x40 => Some(65),
        0x41 => Some(66),
        0x42 => Some(67),
        0x43 => Some(68),
        0x44 => Some(87),
        0x45 => Some(88),
        // Navigation
        0x46 => Some(99),  // PrintScreen
        0x47 => Some(70),  // ScrollLock
        0x48 => Some(119), // Pause
        0x49 => Some(110), // Insert
        0x4A => Some(102), // Home
        0x4B => Some(104), // PageUp
        0x4C => Some(111), // Delete
        0x4D => Some(107), // End
        0x4E => Some(109), // PageDown
        0x4F => Some(106), // Right
        0x50 => Some(105), // Left
        0x51 => Some(108), // Down
        0x52 => Some(103), // Up
        // ISO 102nd key (<>)
        0x64 => Some(86),
        0x65 => Some(127), // Menu / Compose
        _ => None,
    }
}

/// Maps a USB HID modifier bitmask into Linux evdev modifier `KEY_*` codes.
#[allow(dead_code)]
pub fn hid_modifiers_to_evdev(modifier: u8) -> Vec<u16> {
    let mut keys = Vec::new();
    if modifier & 0x01 != 0 {
        keys.push(29); // KEY_LEFTCTRL
    }
    if modifier & 0x02 != 0 {
        keys.push(42); // KEY_LEFTSHIFT
    }
    if modifier & 0x04 != 0 {
        keys.push(56); // KEY_LEFTALT
    }
    if modifier & 0x08 != 0 {
        keys.push(125); // KEY_LEFTMETA
    }
    if modifier & 0x10 != 0 {
        keys.push(97); // KEY_RIGHTCTRL
    }
    if modifier & 0x20 != 0 {
        keys.push(54); // KEY_RIGHTSHIFT
    }
    if modifier & 0x40 != 0 {
        keys.push(100); // KEY_RIGHTALT (AltGr)
    }
    if modifier & 0x80 != 0 {
        keys.push(126); // KEY_RIGHTMETA
    }
    keys
}

#[allow(dead_code)]
pub fn consumer_usage_to_evdev(usage_id: u16) -> Option<u16> {
    match usage_id {
        0x00CD => Some(164), // KEY_PLAYPAUSE
        0x00B5 => Some(163), // KEY_NEXTSONG
        0x00B6 => Some(165), // KEY_PREVIOUSSONG
        0x00B7 => Some(166), // KEY_STOPCD
        0x00E9 => Some(115), // KEY_VOLUMEUP
        0x00EA => Some(114), // KEY_VOLUMEDOWN
        0x00E2 => Some(113), // KEY_MUTE
        _ => None,
    }
}

// =============================================================================
// Linux (/dev/uinput — works on both Wayland and X11)
// =============================================================================
#[cfg(target_os = "linux")]
const LINUX_UDEV_CMD: &str = r#"echo 'KERNEL=="uinput", MODE="0660", GROUP="input"' | sudo tee /etc/udev/rules.d/99-ghost-uinput.rules && sudo udevadm control --reload-rules && sudo udevadm trigger && sudo usermod -aG input $USER"#;

#[cfg(target_os = "linux")]
fn platform_check_status() -> LocalInputStatus {
    match std::fs::OpenOptions::new().write(true).open("/dev/uinput") {
        Ok(_) => LocalInputStatus {
            platform: "linux".to_string(),
            permission: PermissionState::Granted,
            title: "Direct Input Ready (Wayland & X11)".to_string(),
            detail: "/dev/uinput is accessible. Other GHOST devices can type, press media keys, and move the pointer on this PC.".to_string(),
            settings_url: None,
            setup_command: None,
            supports_text: true,
            supports_media: true,
            supports_mouse: true,
        },
        Err(e) => LocalInputStatus {
            platform: "linux".to_string(),
            permission: PermissionState::Locked,
            title: "Linux /dev/uinput Permission Required".to_string(),
            detail: format!(
                "Cannot open /dev/uinput ({e}). Grant your user access to /dev/uinput to enable dongle-less Direct Input on Wayland and X11."
            ),
            settings_url: None,
            setup_command: Some(LINUX_UDEV_CMD.to_string()),
            supports_text: false,
            supports_media: false,
            supports_mouse: false,
        },
    }
}

#[cfg(target_os = "linux")]
mod linux_uinput {
    use std::fs::{File, OpenOptions};
    use std::io::Write;
    use std::os::unix::io::AsRawFd;
    use std::thread;
    use std::time::Duration;

    use super::{
        consumer_usage_to_evdev, encode_text, hid_modifiers_to_evdev, hid_to_evdev, layout_by_id,
        LocalInputError, LINUX_UDEV_CMD,
    };

    const EV_SYN: u16 = 0x00;
    const EV_KEY: u16 = 0x01;
    const EV_REL: u16 = 0x02;
    const SYN_REPORT: u16 = 0x00;

    const REL_X: u16 = 0x00;
    const REL_Y: u16 = 0x01;
    const REL_HWHEEL: u16 = 0x06;
    const REL_WHEEL: u16 = 0x08;

    const BTN_LEFT: u16 = 0x110;
    const BTN_RIGHT: u16 = 0x111;
    const BTN_MIDDLE: u16 = 0x112;

    const BUS_USB: u16 = 0x03;

    // Linux uinput ioctl numbers (direction/type/nr/size)
    const UI_DEV_CREATE: libc::Ioctl = 0x5501;
    const UI_DEV_DESTROY: libc::Ioctl = 0x5502;
    const UI_DEV_SETUP: libc::Ioctl = 0x405c5503; // _IOW('U', 3, struct uinput_setup) (92 bytes)
    const UI_SET_EVBIT: libc::Ioctl = 0x40045564; // _IOW('U', 100, int)
    const UI_SET_KEYBIT: libc::Ioctl = 0x40045565; // _IOW('U', 101, int)
    const UI_SET_RELBIT: libc::Ioctl = 0x40045566; // _IOW('U', 102, int)

    #[repr(C)]
    struct InputId {
        bustype: u16,
        vendor: u16,
        product: u16,
        version: u16,
    }

    #[repr(C)]
    struct UinputSetup {
        id: InputId,
        name: [u8; 80],
        ff_effects_max: u32,
    }

    #[repr(C)]
    struct InputEvent {
        tv_sec: libc::time_t,
        tv_usec: libc::suseconds_t,
        ev_type: u16,
        code: u16,
        value: i32,
    }

    pub struct PlatformInner {
        file: Option<File>,
        last_buttons: u8,
    }

    impl Drop for PlatformInner {
        fn drop(&mut self) {
            if let Some(f) = self.file.take() {
                unsafe {
                    libc::ioctl(f.as_raw_fd(), UI_DEV_DESTROY);
                }
            }
        }
    }

    impl PlatformInner {
        pub fn new() -> Self {
            Self {
                file: None,
                last_buttons: 0,
            }
        }

        fn ensure_device(&mut self) -> Result<&mut File, LocalInputError> {
            if self.file.is_some() {
                return Ok(self.file.as_mut().unwrap());
            }

            let file = OpenOptions::new().write(true).open("/dev/uinput").map_err(|e| {
                LocalInputError::PermissionRequired(format!(
                    "Cannot open /dev/uinput ({e}). Run: {LINUX_UDEV_CMD}"
                ))
            })?;
            let fd = file.as_raw_fd();

            unsafe {
                if libc::ioctl(fd, UI_SET_EVBIT, EV_KEY as libc::c_int) < 0
                    || libc::ioctl(fd, UI_SET_EVBIT, EV_REL as libc::c_int) < 0
                    || libc::ioctl(fd, UI_SET_EVBIT, EV_SYN as libc::c_int) < 0
                {
                    return Err(LocalInputError::Failed("Failed to enable uinput event bits".into()));
                }

                for key in 1..=255 {
                    let _ = libc::ioctl(fd, UI_SET_KEYBIT, key as libc::c_int);
                }
                for btn in [BTN_LEFT, BTN_RIGHT, BTN_MIDDLE] {
                    let _ = libc::ioctl(fd, UI_SET_KEYBIT, btn as libc::c_int);
                }
                for axis in [REL_X, REL_Y, REL_WHEEL, REL_HWHEEL] {
                    let _ = libc::ioctl(fd, UI_SET_RELBIT, axis as libc::c_int);
                }

                let mut setup = UinputSetup {
                    id: InputId {
                        bustype: BUS_USB,
                        vendor: 0x1D6B,
                        product: 0x4748,
                        version: 1,
                    },
                    name: [0u8; 80],
                    ff_effects_max: 0,
                };
                let label = b"GHOST Virtual Input";
                setup.name[..label.len()].copy_from_slice(label);

                if libc::ioctl(fd, UI_DEV_SETUP, &setup as *const UinputSetup) < 0 {
                    return Err(LocalInputError::Failed("UI_DEV_SETUP failed".into()));
                }
                if libc::ioctl(fd, UI_DEV_CREATE) < 0 {
                    return Err(LocalInputError::Failed("UI_DEV_CREATE failed".into()));
                }
            }

            // Brief delay so compositor / libinput binds the new virtual device.
            thread::sleep(Duration::from_millis(80));
            self.file = Some(file);
            Ok(self.file.as_mut().unwrap())
        }

        fn emit(&mut self, ev_type: u16, code: u16, value: i32) -> Result<(), LocalInputError> {
            let file = self.ensure_device()?;
            let ev = InputEvent {
                tv_sec: 0,
                tv_usec: 0,
                ev_type,
                code,
                value,
            };
            let bytes = unsafe {
                std::slice::from_raw_parts(
                    (&ev as *const InputEvent) as *const u8,
                    std::mem::size_of::<InputEvent>(),
                )
            };
            file.write_all(bytes)
                .map_err(|e| LocalInputError::Failed(format!("uinput write failed: {e}")))
        }

        fn sync(&mut self) -> Result<(), LocalInputError> {
            self.emit(EV_SYN, SYN_REPORT, 0)
        }

        pub fn type_text(
            &mut self,
            text: &str,
            layout_id: &str,
            press_enter: bool,
            delay_ms: u8,
        ) -> Result<(), LocalInputError> {
            let enc = encode_text(text, &layout_by_id(layout_id), press_enter);
            if enc.keystrokes.is_empty() {
                if !enc.unmappable.is_empty() {
                    return Err(LocalInputError::Failed(format!(
                        "Unsupported characters for layout {layout_id}: {}",
                        enc.unmappable.iter().collect::<String>()
                    )));
                }
                return Ok(());
            }
            self.type_keystrokes(&enc.keystrokes, delay_ms)
        }

        pub fn type_keystrokes(
            &mut self,
            keystrokes: &[(u8, u8)],
            delay_ms: u8,
        ) -> Result<(), LocalInputError> {
            self.ensure_device()?;
            let step_delay = Duration::from_millis(delay_ms.clamp(2, 100) as u64);

            for &(modifier, keycode) in keystrokes {
                if modifier == 0xFF {
                    thread::sleep(Duration::from_millis((keycode as u64) * 10));
                    continue;
                }
                let mods = hid_modifiers_to_evdev(modifier);
                let key = hid_to_evdev(keycode);

                for &m in &mods {
                    self.emit(EV_KEY, m, 1)?;
                }
                if !mods.is_empty() {
                    self.sync()?;
                    thread::sleep(Duration::from_millis(2));
                }

                if let Some(k) = key {
                    self.emit(EV_KEY, k, 1)?;
                    self.sync()?;
                    thread::sleep(step_delay);
                    self.emit(EV_KEY, k, 0)?;
                    self.sync()?;
                }

                for &m in mods.iter().rev() {
                    self.emit(EV_KEY, m, 0)?;
                }
                if !mods.is_empty() {
                    self.sync()?;
                }
                thread::sleep(step_delay);
            }
            Ok(())
        }

        pub fn send_consumer_key(&mut self, usage_id: u16) -> Result<(), LocalInputError> {
            let Some(code) = consumer_usage_to_evdev(usage_id) else {
                return Err(LocalInputError::Failed(format!(
                    "Unsupported media key 0x{usage_id:04X}"
                )));
            };
            self.emit(EV_KEY, code, 1)?;
            self.sync()?;
            thread::sleep(Duration::from_millis(20));
            self.emit(EV_KEY, code, 0)?;
            self.sync()
        }

        pub fn send_mouse_report(
            &mut self,
            buttons: u8,
            dx: i8,
            dy: i8,
            wheel: i8,
            pan: i8,
        ) -> Result<(), LocalInputError> {
            let diff = buttons ^ self.last_buttons;
            if diff & 0x01 != 0 {
                self.emit(EV_KEY, BTN_LEFT, if buttons & 0x01 != 0 { 1 } else { 0 })?;
            }
            if diff & 0x02 != 0 {
                self.emit(EV_KEY, BTN_RIGHT, if buttons & 0x02 != 0 { 1 } else { 0 })?;
            }
            if diff & 0x04 != 0 {
                self.emit(EV_KEY, BTN_MIDDLE, if buttons & 0x04 != 0 { 1 } else { 0 })?;
            }
            self.last_buttons = buttons & 0x07;

            if dx != 0 {
                self.emit(EV_REL, REL_X, dx as i32)?;
            }
            if dy != 0 {
                self.emit(EV_REL, REL_Y, dy as i32)?;
            }
            if wheel != 0 {
                self.emit(EV_REL, REL_WHEEL, wheel as i32)?;
            }
            if pan != 0 {
                self.emit(EV_REL, REL_HWHEEL, pan as i32)?;
            }
            self.sync()
        }
    }
}

#[cfg(target_os = "linux")]
use linux_uinput::PlatformInner;

// =============================================================================
// Windows (Win32 SendInput)
// =============================================================================
#[cfg(target_os = "windows")]
fn platform_check_status() -> LocalInputStatus {
    LocalInputStatus {
        platform: "windows".to_string(),
        permission: PermissionState::Granted,
        title: "Direct Input Ready (Win32 SendInput)".to_string(),
        detail: "Other GHOST devices can type Unicode text, press media keys, and move the pointer on this PC without a dongle.".to_string(),
        settings_url: None,
        setup_command: None,
        supports_text: true,
        supports_media: true,
        supports_mouse: true,
    }
}

#[cfg(target_os = "windows")]
mod win_input {
    use std::thread;
    use std::time::Duration;

    use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
        SendInput, INPUT, INPUT_0, INPUT_KEYBOARD, INPUT_MOUSE, KEYBDINPUT, KEYEVENTF_KEYUP,
        KEYEVENTF_UNICODE, MOUSEEVENTF_HWHEEL, MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP,
        MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP, MOUSEEVENTF_MOVE, MOUSEEVENTF_RIGHTDOWN,
        MOUSEEVENTF_RIGHTUP, MOUSEEVENTF_WHEEL, MOUSEINPUT, VK_BACK, VK_CAPITAL, VK_CONTROL,
        VK_DELETE, VK_DOWN, VK_END, VK_ESCAPE, VK_F1, VK_F10, VK_F11, VK_F12, VK_F2, VK_F3,
        VK_F4, VK_F5, VK_F6, VK_F7, VK_F8, VK_F9, VK_HOME, VK_INSERT, VK_LCONTROL, VK_LEFT,
        VK_LMENU, VK_LSHIFT, VK_LWIN, VK_MEDIA_NEXT_TRACK, VK_MEDIA_PLAY_PAUSE,
        VK_MEDIA_PREV_TRACK, VK_MEDIA_STOP, VK_MENU, VK_NEXT, VK_PRIOR, VK_RCONTROL, VK_RETURN,
        VK_RIGHT, VK_RMENU, VK_RSHIFT, VK_RWIN, VK_SPACE, VK_TAB, VK_UP, VK_VOLUME_DOWN,
        VK_VOLUME_MUTE, VK_VOLUME_UP,
    };

    use super::LocalInputError;

    pub struct PlatformInner {
        last_buttons: u8,
    }

    impl PlatformInner {
        pub fn new() -> Self {
            Self { last_buttons: 0 }
        }

        fn send_inputs(inputs: &[INPUT]) -> Result<(), LocalInputError> {
            if inputs.is_empty() {
                return Ok(());
            }
            let sent = unsafe {
                SendInput(
                    inputs.len() as u32,
                    inputs.as_ptr(),
                    std::mem::size_of::<INPUT>() as i32,
                )
            };
            if sent == 0 {
                return Err(LocalInputError::Failed("Win32 SendInput failed".into()));
            }
            Ok(())
        }

        fn key_event(vk: u16, up: bool) -> INPUT {
            INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: vk,
                        wScan: 0,
                        dwFlags: if up { KEYEVENTF_KEYUP } else { 0 },
                        time: 0,
                        dwExtraInfo: 0,
                    },
                },
            }
        }

        fn unicode_event(unit: u16, up: bool) -> INPUT {
            INPUT {
                r#type: INPUT_KEYBOARD,
                Anonymous: INPUT_0 {
                    ki: KEYBDINPUT {
                        wVk: 0,
                        wScan: unit,
                        dwFlags: KEYEVENTF_UNICODE | if up { KEYEVENTF_KEYUP } else { 0 },
                        time: 0,
                        dwExtraInfo: 0,
                    },
                },
            }
        }

        pub fn type_text(
            &mut self,
            text: &str,
            _layout_id: &str,
            press_enter: bool,
            delay_ms: u8,
        ) -> Result<(), LocalInputError> {
            let delay = Duration::from_millis(delay_ms.clamp(2, 100) as u64);
            for unit in text.encode_utf16() {
                if unit == '\n' as u16 {
                    Self::send_inputs(&[Self::key_event(VK_RETURN, false), Self::key_event(VK_RETURN, true)])?;
                } else if unit == '\r' as u16 {
                    continue;
                } else {
                    Self::send_inputs(&[Self::unicode_event(unit, false), Self::unicode_event(unit, true)])?;
                }
                thread::sleep(delay);
            }
            if press_enter {
                Self::send_inputs(&[Self::key_event(VK_RETURN, false), Self::key_event(VK_RETURN, true)])?;
            }
            Ok(())
        }

        pub fn type_keystrokes(
            &mut self,
            keystrokes: &[(u8, u8)],
            delay_ms: u8,
        ) -> Result<(), LocalInputError> {
            let delay = Duration::from_millis(delay_ms.clamp(2, 100) as u64);
            for &(modifier, keycode) in keystrokes {
                if modifier == 0xFF {
                    thread::sleep(Duration::from_millis((keycode as u64) * 10));
                    continue;
                }
                let mut mods = Vec::new();
                if modifier & 0x01 != 0 { mods.push(VK_LCONTROL); }
                if modifier & 0x02 != 0 { mods.push(VK_LSHIFT); }
                if modifier & 0x04 != 0 { mods.push(VK_LMENU); }
                if modifier & 0x08 != 0 { mods.push(VK_LWIN); }
                if modifier & 0x10 != 0 { mods.push(VK_RCONTROL); }
                if modifier & 0x20 != 0 { mods.push(VK_RSHIFT); }
                if modifier & 0x40 != 0 { mods.push(VK_RMENU); }
                if modifier & 0x80 != 0 { mods.push(VK_RWIN); }

                let mut seq = Vec::new();
                for &m in &mods { seq.push(Self::key_event(m, false)); }
                if let Some(vk) = hid_to_vk(keycode) {
                    seq.push(Self::key_event(vk, false));
                    seq.push(Self::key_event(vk, true));
                }
                for &m in mods.iter().rev() { seq.push(Self::key_event(m, true)); }
                Self::send_inputs(&seq)?;
                thread::sleep(delay);
            }
            Ok(())
        }

        pub fn send_consumer_key(&mut self, usage_id: u16) -> Result<(), LocalInputError> {
            let vk = match usage_id {
                0x00CD => VK_MEDIA_PLAY_PAUSE,
                0x00B5 => VK_MEDIA_NEXT_TRACK,
                0x00B6 => VK_MEDIA_PREV_TRACK,
                0x00B7 => VK_MEDIA_STOP,
                0x00E9 => VK_VOLUME_UP,
                0x00EA => VK_VOLUME_DOWN,
                0x00E2 => VK_VOLUME_MUTE,
                _ => return Err(LocalInputError::Failed(format!("Unsupported media key 0x{usage_id:04X}"))),
            };
            Self::send_inputs(&[Self::key_event(vk, false), Self::key_event(vk, true)])
        }

        pub fn send_mouse_report(
            &mut self,
            buttons: u8,
            dx: i8,
            dy: i8,
            wheel: i8,
            pan: i8,
        ) -> Result<(), LocalInputError> {
            let mut flags = 0u32;
            let diff = buttons ^ self.last_buttons;
            if diff & 0x01 != 0 { flags |= if buttons & 0x01 != 0 { MOUSEEVENTF_LEFTDOWN } else { MOUSEEVENTF_LEFTUP }; }
            if diff & 0x02 != 0 { flags |= if buttons & 0x02 != 0 { MOUSEEVENTF_RIGHTDOWN } else { MOUSEEVENTF_RIGHTUP }; }
            if diff & 0x04 != 0 { flags |= if buttons & 0x04 != 0 { MOUSEEVENTF_MIDDLEDOWN } else { MOUSEEVENTF_MIDDLEUP }; }
            self.last_buttons = buttons & 0x07;

            if dx != 0 || dy != 0 { flags |= MOUSEEVENTF_MOVE; }
            if wheel != 0 { flags |= MOUSEEVENTF_WHEEL; }
            if pan != 0 { flags |= MOUSEEVENTF_HWHEEL; }

            if flags == 0 {
                return Ok(());
            }
            let mouse_data = if wheel != 0 { (wheel as i32 * 120) as u32 } else { (pan as i32 * 120) as u32 };
            let input = INPUT {
                r#type: INPUT_MOUSE,
                Anonymous: INPUT_0 {
                    mi: MOUSEINPUT {
                        dx: dx as i32,
                        dy: dy as i32,
                        mouseData: mouse_data,
                        dwFlags: flags,
                        time: 0,
                        dwExtraInfo: 0,
                    },
                },
            };
            Self::send_inputs(&[input])
        }
    }

    fn hid_to_vk(hid: u8) -> Option<u16> {
        match hid {
            0x04..=0x1D => Some(0x41 + (hid - 0x04) as u16),
            0x1E..=0x26 => Some(0x31 + (hid - 0x1E) as u16),
            0x27 => Some(0x30),
            0x28 => Some(VK_RETURN),
            0x29 => Some(VK_ESCAPE),
            0x2A => Some(VK_BACK),
            0x2B => Some(VK_TAB),
            0x2C => Some(VK_SPACE),
            0x39 => Some(VK_CAPITAL),
            0x3A => Some(VK_F1), 0x3B => Some(VK_F2), 0x3C => Some(VK_F3), 0x3D => Some(VK_F4),
            0x3E => Some(VK_F5), 0x3F => Some(VK_F6), 0x40 => Some(VK_F7), 0x41 => Some(VK_F8),
            0x42 => Some(VK_F9), 0x43 => Some(VK_F10), 0x44 => Some(VK_F11), 0x45 => Some(VK_F12),
            0x49 => Some(VK_INSERT), 0x4A => Some(VK_HOME), 0x4B => Some(VK_PRIOR),
            0x4C => Some(VK_DELETE), 0x4D => Some(VK_END), 0x4E => Some(VK_NEXT),
            0x4F => Some(VK_RIGHT), 0x50 => Some(VK_LEFT), 0x51 => Some(VK_DOWN), 0x52 => Some(VK_UP),
            _ => {
                let _ = (VK_CONTROL, VK_MENU);
                None
            }
        }
    }
}

#[cfg(target_os = "windows")]
use win_input::PlatformInner;

// =============================================================================
// macOS (CoreGraphics CGEvent + AXIsProcessTrusted gate)
// =============================================================================
#[cfg(target_os = "macos")]
const MACOS_ACCESSIBILITY_URL: &str =
    "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";

#[cfg(target_os = "macos")]
#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXIsProcessTrusted() -> bool;
}

#[cfg(target_os = "macos")]
fn platform_check_status() -> LocalInputStatus {
    let trusted = unsafe { AXIsProcessTrusted() };
    if trusted {
        LocalInputStatus {
            platform: "macos".to_string(),
            permission: PermissionState::Granted,
            title: "Direct Input Ready (macOS Accessibility Granted)".to_string(),
            detail: "Other GHOST devices can type Unicode text, control media, and move the pointer on this Mac.".to_string(),
            settings_url: Some(MACOS_ACCESSIBILITY_URL.to_string()),
            setup_command: None,
            supports_text: true,
            supports_media: true,
            supports_mouse: true,
        }
    } else {
        LocalInputStatus {
            platform: "macos".to_string(),
            permission: PermissionState::Locked,
            title: "macOS Accessibility Permission Required".to_string(),
            detail: "Direct Input is locked on macOS until GHOST is allowed in System Settings > Privacy & Security > Accessibility.".to_string(),
            settings_url: Some(MACOS_ACCESSIBILITY_URL.to_string()),
            setup_command: None,
            supports_text: false,
            supports_media: false,
            supports_mouse: false,
        }
    }
}

#[cfg(target_os = "macos")]
mod macos_input {
    use std::ffi::c_void;
    use std::thread;
    use std::time::Duration;

    use super::{AXIsProcessTrusted, LocalInputError};

    type CGEventRef = *mut c_void;
    type CGEventSourceRef = *mut c_void;
    type CGKeyCode = u16;
    type CGEventFlags = u64;
    type CGEventTapLocation = u32;
    type CGEventType = u32;
    type CGMouseButton = u32;
    type CGScrollEventUnit = u32;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct CGPoint {
        x: f64,
        y: f64,
    }

    const K_CG_HID_EVENT_TAP: CGEventTapLocation = 0;
    const K_CG_EVENT_FLAG_MASK_SHIFT: CGEventFlags = 0x00020000;
    const K_CG_EVENT_FLAG_MASK_CONTROL: CGEventFlags = 0x00040000;
    const K_CG_EVENT_FLAG_MASK_ALTERNATE: CGEventFlags = 0x00080000;
    const K_CG_EVENT_FLAG_MASK_COMMAND: CGEventFlags = 0x00100000;
    const K_CG_EVENT_MOUSE_MOVED: CGEventType = 5;
    const K_CG_EVENT_LEFT_MOUSE_DOWN: CGEventType = 1;
    const K_CG_EVENT_LEFT_MOUSE_UP: CGEventType = 2;
    const K_CG_EVENT_RIGHT_MOUSE_DOWN: CGEventType = 3;
    const K_CG_EVENT_RIGHT_MOUSE_UP: CGEventType = 4;
    const K_CG_SCROLL_EVENT_UNIT_PIXEL: CGScrollEventUnit = 0;

    #[link(name = "CoreGraphics", kind = "framework")]
    unsafe extern "C" {
        fn CGEventCreateKeyboardEvent(
            source: CGEventSourceRef,
            virtual_key: CGKeyCode,
            key_down: bool,
        ) -> CGEventRef;
        fn CGEventKeyboardSetUnicodeString(
            event: CGEventRef,
            string_length: usize,
            unicode_string: *const u16,
        );
        fn CGEventSetFlags(event: CGEventRef, flags: CGEventFlags);
        fn CGEventPost(tap: CGEventTapLocation, event: CGEventRef);
        fn CGEventCreate(source: CGEventSourceRef) -> CGEventRef;
        fn CGEventGetLocation(event: CGEventRef) -> CGPoint;
        fn CGEventCreateMouseEvent(
            source: CGEventSourceRef,
            mouse_type: CGEventType,
            mouse_cursor_position: CGPoint,
            mouse_button: CGMouseButton,
        ) -> CGEventRef;
        fn CGEventCreateScrollWheelEvent(
            source: CGEventSourceRef,
            units: CGScrollEventUnit,
            wheel_count: u32,
            wheel1: i32,
            wheel2: i32,
        ) -> CGEventRef;
        fn CFRelease(cf: *const c_void);
    }

    pub struct PlatformInner {
        last_buttons: u8,
    }

    impl PlatformInner {
        pub fn new() -> Self {
            Self { last_buttons: 0 }
        }

        fn ensure_trusted(&self) -> Result<(), LocalInputError> {
            if unsafe { AXIsProcessTrusted() } {
                Ok(())
            } else {
                Err(LocalInputError::PermissionRequired(
                    "Enable GHOST in macOS System Settings > Privacy & Security > Accessibility"
                        .to_string(),
                ))
            }
        }

        fn post_key(&self, keycode: CGKeyCode, flags: CGEventFlags) {
            unsafe {
                let down = CGEventCreateKeyboardEvent(std::ptr::null_mut(), keycode, true);
                if !down.is_null() {
                    if flags != 0 {
                        CGEventSetFlags(down, flags);
                    }
                    CGEventPost(K_CG_HID_EVENT_TAP, down);
                    CFRelease(down);
                }
                let up = CGEventCreateKeyboardEvent(std::ptr::null_mut(), keycode, false);
                if !up.is_null() {
                    if flags != 0 {
                        CGEventSetFlags(up, flags);
                    }
                    CGEventPost(K_CG_HID_EVENT_TAP, up);
                    CFRelease(up);
                }
            }
        }

        pub fn type_text(
            &mut self,
            text: &str,
            _layout_id: &str,
            press_enter: bool,
            delay_ms: u8,
        ) -> Result<(), LocalInputError> {
            self.ensure_trusted()?;
            let delay = Duration::from_millis(delay_ms.clamp(2, 100) as u64);
            for ch in text.chars() {
                if ch == '\n' {
                    self.post_key(36, 0);
                } else if ch == '\r' {
                    continue;
                } else {
                    let utf16: Vec<u16> = ch.encode_utf16(&mut [0u16; 2]).to_vec();
                    unsafe {
                        let down = CGEventCreateKeyboardEvent(std::ptr::null_mut(), 0, true);
                        if !down.is_null() {
                            CGEventKeyboardSetUnicodeString(down, utf16.len(), utf16.as_ptr());
                            CGEventPost(K_CG_HID_EVENT_TAP, down);
                            CFRelease(down);
                        }
                        let up = CGEventCreateKeyboardEvent(std::ptr::null_mut(), 0, false);
                        if !up.is_null() {
                            CGEventKeyboardSetUnicodeString(up, utf16.len(), utf16.as_ptr());
                            CGEventPost(K_CG_HID_EVENT_TAP, up);
                            CFRelease(up);
                        }
                    }
                }
                thread::sleep(delay);
            }
            if press_enter {
                self.post_key(36, 0);
            }
            Ok(())
        }

        pub fn type_keystrokes(
            &mut self,
            keystrokes: &[(u8, u8)],
            delay_ms: u8,
        ) -> Result<(), LocalInputError> {
            self.ensure_trusted()?;
            let delay = Duration::from_millis(delay_ms.clamp(2, 100) as u64);
            for &(modifier, keycode) in keystrokes {
                if modifier == 0xFF {
                    thread::sleep(Duration::from_millis((keycode as u64) * 10));
                    continue;
                }
                let mut flags: CGEventFlags = 0;
                if modifier & 0x11 != 0 { flags |= K_CG_EVENT_FLAG_MASK_CONTROL; }
                if modifier & 0x22 != 0 { flags |= K_CG_EVENT_FLAG_MASK_SHIFT; }
                if modifier & 0x44 != 0 { flags |= K_CG_EVENT_FLAG_MASK_ALTERNATE; }
                if modifier & 0x88 != 0 { flags |= K_CG_EVENT_FLAG_MASK_COMMAND; }
                if let Some(mac_key) = hid_to_mac_keycode(keycode) {
                    self.post_key(mac_key, flags);
                }
                thread::sleep(delay);
            }
            Ok(())
        }

        pub fn send_consumer_key(&mut self, usage_id: u16) -> Result<(), LocalInputError> {
            let script = match usage_id {
                0x00E9 => "set volume output volume (output volume of (get volume settings) + 6)",
                0x00EA => "set volume output volume (output volume of (get volume settings) - 6)",
                0x00E2 => "set volume output muted (not (output muted of (get volume settings)))",
                0x00CD => "tell application \"System Events\" to key code 16 using {command down, shift down}",
                _ => {
                    return Err(LocalInputError::Failed(
                        "This media key is unavailable on macOS without a GHOST Dongle".into(),
                    ))
                }
            };
            let status = std::process::Command::new("osascript")
                .args(["-e", script])
                .status()
                .map_err(|e| LocalInputError::Failed(e.to_string()))?;
            if status.success() {
                Ok(())
            } else {
                Err(LocalInputError::Failed(format!("osascript failed ({status})")))
            }
        }

        pub fn send_mouse_report(
            &mut self,
            buttons: u8,
            dx: i8,
            dy: i8,
            wheel: i8,
            pan: i8,
        ) -> Result<(), LocalInputError> {
            self.ensure_trusted()?;
            unsafe {
                let ev_cur = CGEventCreate(std::ptr::null_mut());
                let mut pos = if !ev_cur.is_null() {
                    let p = CGEventGetLocation(ev_cur);
                    CFRelease(ev_cur);
                    p
                } else {
                    CGPoint { x: 0.0, y: 0.0 }
                };
                pos.x += dx as f64;
                pos.y += dy as f64;

                let diff = buttons ^ self.last_buttons;
                if diff & 0x01 != 0 {
                    let ty = if buttons & 0x01 != 0 { K_CG_EVENT_LEFT_MOUSE_DOWN } else { K_CG_EVENT_LEFT_MOUSE_UP };
                    let ev = CGEventCreateMouseEvent(std::ptr::null_mut(), ty, pos, 0);
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                if diff & 0x02 != 0 {
                    let ty = if buttons & 0x02 != 0 { K_CG_EVENT_RIGHT_MOUSE_DOWN } else { K_CG_EVENT_RIGHT_MOUSE_UP };
                    let ev = CGEventCreateMouseEvent(std::ptr::null_mut(), ty, pos, 1);
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                self.last_buttons = buttons & 0x07;

                if dx != 0 || dy != 0 {
                    let ev = CGEventCreateMouseEvent(std::ptr::null_mut(), K_CG_EVENT_MOUSE_MOVED, pos, 0);
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
                if wheel != 0 || pan != 0 {
                    let ev = CGEventCreateScrollWheelEvent(
                        std::ptr::null_mut(),
                        K_CG_SCROLL_EVENT_UNIT_PIXEL,
                        2,
                        (wheel as i32) * 12,
                        (pan as i32) * 12,
                    );
                    if !ev.is_null() {
                        CGEventPost(K_CG_HID_EVENT_TAP, ev);
                        CFRelease(ev);
                    }
                }
            }
            Ok(())
        }
    }

    fn hid_to_mac_keycode(hid: u8) -> Option<CGKeyCode> {
        match hid {
            0x04 => Some(0),  0x05 => Some(11), 0x06 => Some(8),  0x07 => Some(2),
            0x08 => Some(14), 0x09 => Some(3),  0x0A => Some(5),  0x0B => Some(4),
            0x0C => Some(34), 0x0D => Some(38), 0x0E => Some(40), 0x0F => Some(37),
            0x10 => Some(46), 0x11 => Some(45), 0x12 => Some(31), 0x13 => Some(35),
            0x14 => Some(12), 0x15 => Some(15), 0x16 => Some(1),  0x17 => Some(17),
            0x18 => Some(32), 0x19 => Some(9),  0x1A => Some(13), 0x1B => Some(7),
            0x1C => Some(16), 0x1D => Some(6),
            0x28 => Some(36), 0x29 => Some(53), 0x2A => Some(51), 0x2B => Some(48),
            0x2C => Some(49), 0x4F => Some(124), 0x50 => Some(123), 0x51 => Some(125),
            0x52 => Some(126),
            _ => None,
        }
    }
}

#[cfg(target_os = "macos")]
use macos_input::PlatformInner;

// =============================================================================
// Fallback (unsupported OS)
// =============================================================================
#[cfg(not(any(target_os = "linux", target_os = "windows", target_os = "macos")))]
fn platform_check_status() -> LocalInputStatus {
    LocalInputStatus {
        platform: "unknown".to_string(),
        permission: PermissionState::Unsupported,
        title: "Unsupported OS".to_string(),
        detail: "Direct Input is supported on Linux (Wayland/X11), Windows, and macOS.".to_string(),
        settings_url: None,
        setup_command: None,
        supports_text: false,
        supports_media: false,
        supports_mouse: false,
    }
}

#[cfg(not(any(target_os = "linux", target_os = "windows", target_os = "macos")))]
struct PlatformInner;

#[cfg(not(any(target_os = "linux", target_os = "windows", target_os = "macos")))]
impl PlatformInner {
    fn new() -> Self { Self }
    fn type_text(&mut self, _: &str, _: &str, _: bool, _: u8) -> Result<(), LocalInputError> {
        Err(LocalInputError::Failed("Unsupported OS".into()))
    }
    fn type_keystrokes(&mut self, _: &[(u8, u8)], _: u8) -> Result<(), LocalInputError> {
        Err(LocalInputError::Failed("Unsupported OS".into()))
    }
    fn send_consumer_key(&mut self, _: u16) -> Result<(), LocalInputError> {
        Err(LocalInputError::Failed("Unsupported OS".into()))
    }
    fn send_mouse_report(&mut self, _: u8, _: i8, _: i8, _: i8, _: i8) -> Result<(), LocalInputError> {
        Err(LocalInputError::Failed("Unsupported OS".into()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_common_hid_keycodes_to_evdev() {
        assert_eq!(hid_to_evdev(0x04), Some(30)); // A
        assert_eq!(hid_to_evdev(0x1D), Some(44)); // Z
        assert_eq!(hid_to_evdev(0x1E), Some(2));  // 1
        assert_eq!(hid_to_evdev(0x27), Some(11)); // 0
        assert_eq!(hid_to_evdev(0x28), Some(28)); // Enter
        assert_eq!(hid_to_evdev(0x29), Some(1));  // Escape
        assert_eq!(hid_to_evdev(0x2A), Some(14)); // Backspace
        assert_eq!(hid_to_evdev(0x2B), Some(15)); // Tab
        assert_eq!(hid_to_evdev(0x2C), Some(57)); // Space
        assert_eq!(hid_to_evdev(0x4F), Some(106)); // Right
        assert_eq!(hid_to_evdev(0x50), Some(105)); // Left
        assert_eq!(hid_to_evdev(0x51), Some(108)); // Down
        assert_eq!(hid_to_evdev(0x52), Some(103)); // Up
        assert_eq!(hid_modifiers_to_evdev(0x01 | 0x02 | 0x40), vec![29, 42, 100]);
        assert_eq!(consumer_usage_to_evdev(0x00CD), Some(164));
        assert_eq!(consumer_usage_to_evdev(0x00E9), Some(115));
    }
}
