use std::collections::HashMap;

use crate::models::{MacroPreset, PresetStepKind};

#[allow(dead_code)]
pub const MOD_LCTRL: u8 = 0x01;
pub const MOD_LSHIFT: u8 = 0x02;
#[allow(dead_code)]
pub const MOD_LALT: u8 = 0x04;
#[allow(dead_code)]
pub const MOD_LGUI: u8 = 0x08;
pub const MOD_RALT: u8 = 0x40;

pub const KEY_ENTER: u8 = 0x28;
#[allow(dead_code)]
pub const KEY_ESCAPE: u8 = 0x29;
#[allow(dead_code)]
pub const KEY_BACKSPACE: u8 = 0x2A;
pub const KEY_TAB: u8 = 0x2B;
pub const KEY_SPACE: u8 = 0x2C;

#[derive(Debug, Clone, Copy)]
pub struct HidKey {
    pub modifier: u8,
    pub keycode: u8,
}

impl HidKey {
    pub const fn new(modifier: u8, keycode: u8) -> Self {
        Self { modifier, keycode }
    }
}

#[derive(Debug, Clone)]
pub struct KeyboardLayout {
    pub id: &'static str,
    pub name: &'static str,
    #[allow(dead_code)]
    pub short_name: &'static str,
    pub map: HashMap<char, HidKey>,
}

#[derive(Debug, Clone)]
pub struct EncodedKeystrokes {
    pub keystrokes: Vec<(u8, u8)>,
    pub unmappable: Vec<char>,
}

fn base_us_map() -> HashMap<char, HidKey> {
    let mut m = HashMap::new();
    for (i, ch) in ('a'..='z').enumerate() {
        let code = 0x04 + i as u8;
        m.insert(ch, HidKey::new(0, code));
        m.insert(ch.to_ascii_uppercase(), HidKey::new(MOD_LSHIFT, code));
    }

    let digits = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'];
    let shifted = ['!', '@', '#', '$', '%', '^', '&', '*', '(', ')'];
    for idx in 0..10 {
        let code = 0x1E + idx as u8;
        m.insert(digits[idx], HidKey::new(0, code));
        m.insert(shifted[idx], HidKey::new(MOD_LSHIFT, code));
    }

    m.insert('\n', HidKey::new(0, KEY_ENTER));
    m.insert('\r', HidKey::new(0, KEY_ENTER));
    m.insert('\t', HidKey::new(0, KEY_TAB));
    m.insert(' ', HidKey::new(0, KEY_SPACE));
    m.insert('-', HidKey::new(0, 0x2D));
    m.insert('_', HidKey::new(MOD_LSHIFT, 0x2D));
    m.insert('=', HidKey::new(0, 0x2E));
    m.insert('+', HidKey::new(MOD_LSHIFT, 0x2E));
    m.insert('[', HidKey::new(0, 0x2F));
    m.insert('{', HidKey::new(MOD_LSHIFT, 0x2F));
    m.insert(']', HidKey::new(0, 0x30));
    m.insert('}', HidKey::new(MOD_LSHIFT, 0x30));
    m.insert('\\', HidKey::new(0, 0x31));
    m.insert('|', HidKey::new(MOD_LSHIFT, 0x31));
    m.insert(';', HidKey::new(0, 0x33));
    m.insert(':', HidKey::new(MOD_LSHIFT, 0x33));
    m.insert('\'', HidKey::new(0, 0x34));
    m.insert('"', HidKey::new(MOD_LSHIFT, 0x34));
    m.insert('`', HidKey::new(0, 0x35));
    m.insert('~', HidKey::new(MOD_LSHIFT, 0x35));
    m.insert(',', HidKey::new(0, 0x36));
    m.insert('<', HidKey::new(MOD_LSHIFT, 0x36));
    m.insert('.', HidKey::new(0, 0x37));
    m.insert('>', HidKey::new(MOD_LSHIFT, 0x37));
    m.insert('/', HidKey::new(0, 0x38));
    m.insert('?', HidKey::new(MOD_LSHIFT, 0x38));
    m
}

fn czech_digits_map(swap_yz: bool) -> HashMap<char, HidKey> {
    let mut m = base_us_map();
    if swap_yz {
        m.insert('y', HidKey::new(0, 0x1D));
        m.insert('Y', HidKey::new(MOD_LSHIFT, 0x1D));
        m.insert('z', HidKey::new(0, 0x1C));
        m.insert('Z', HidKey::new(MOD_LSHIFT, 0x1C));
    }

    let unshifted = ['+', 'ě', 'š', 'č', 'ř', 'ž', 'ý', 'á', 'í', 'é'];
    let shifted = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'];
    for idx in 0..10 {
        let code = 0x1E + idx as u8;
        m.insert(unshifted[idx], HidKey::new(0, code));
        m.insert(shifted[idx], HidKey::new(MOD_LSHIFT, code));
    }

    m.insert('Ě', HidKey::new(MOD_LSHIFT, 0x1F));
    m.insert('Š', HidKey::new(MOD_LSHIFT, 0x20));
    m.insert('Č', HidKey::new(MOD_LSHIFT, 0x21));
    m.insert('Ř', HidKey::new(MOD_LSHIFT, 0x22));
    m.insert('Ž', HidKey::new(MOD_LSHIFT, 0x23));
    m.insert('Ý', HidKey::new(MOD_LSHIFT, 0x24));
    m.insert('Á', HidKey::new(MOD_LSHIFT, 0x25));
    m.insert('Í', HidKey::new(MOD_LSHIFT, 0x26));
    m.insert('É', HidKey::new(MOD_LSHIFT, 0x27));

    m.insert('=', HidKey::new(0, 0x2D));
    m.insert('%', HidKey::new(MOD_LSHIFT, 0x2D));
    m.insert('ú', HidKey::new(0, 0x2F));
    m.insert('/', HidKey::new(MOD_LSHIFT, 0x2F));
    m.insert(')', HidKey::new(0, 0x30));
    m.insert('(', HidKey::new(MOD_LSHIFT, 0x30));
    m.insert('ů', HidKey::new(0, 0x33));
    m.insert('"', HidKey::new(MOD_LSHIFT, 0x33));
    m.insert('§', HidKey::new(0, 0x34));
    m.insert('!', HidKey::new(MOD_LSHIFT, 0x34));
    m.insert(';', HidKey::new(0, 0x35));
    m.insert(',', HidKey::new(0, 0x36));
    m.insert('?', HidKey::new(MOD_LSHIFT, 0x36));
    m.insert('.', HidKey::new(0, 0x37));
    m.insert(':', HidKey::new(MOD_LSHIFT, 0x37));
    m.insert('-', HidKey::new(0, 0x38));
    m.insert('_', HidKey::new(MOD_LSHIFT, 0x38));

    // AltGr combinations
    m.insert('~', HidKey::new(MOD_RALT, 0x1E));
    m.insert('^', HidKey::new(MOD_RALT, 0x20));
    m.insert('`', HidKey::new(MOD_RALT, 0x24));
    m.insert('°', HidKey::new(MOD_RALT, 0x22));
    m.insert('\\', HidKey::new(MOD_RALT, 0x14));
    m.insert('|', HidKey::new(MOD_RALT, 0x1A));
    m.insert('€', HidKey::new(MOD_RALT, 0x08));
    m.insert('[', HidKey::new(MOD_RALT, 0x09));
    m.insert(']', HidKey::new(MOD_RALT, 0x0A));
    m.insert('{', HidKey::new(MOD_RALT, 0x05));
    m.insert('}', HidKey::new(MOD_RALT, 0x11));
    m.insert('@', HidKey::new(MOD_RALT, 0x19));
    m.insert('#', HidKey::new(MOD_RALT, 0x1B));
    m.insert('$', HidKey::new(MOD_RALT, 0x33));
    m.insert('&', HidKey::new(MOD_RALT, 0x06));
    m.insert('*', HidKey::new(MOD_RALT, 0x38));
    m.insert('<', HidKey::new(MOD_RALT, 0x36));
    m.insert('>', HidKey::new(MOD_RALT, 0x37));
    m.insert('\'', HidKey::new(MOD_RALT, 0x2F));
    m.insert('+', HidKey::new(0, 0x1E));
    m
}

fn czech_prog_map() -> HashMap<char, HidKey> {
    let mut m = base_us_map();
    m.insert('ě', HidKey::new(MOD_RALT, 0x1F));
    m.insert('š', HidKey::new(MOD_RALT, 0x20));
    m.insert('č', HidKey::new(MOD_RALT, 0x21));
    m.insert('ř', HidKey::new(MOD_RALT, 0x22));
    m.insert('ž', HidKey::new(MOD_RALT, 0x23));
    m.insert('ý', HidKey::new(MOD_RALT, 0x24));
    m.insert('á', HidKey::new(MOD_RALT, 0x25));
    m.insert('í', HidKey::new(MOD_RALT, 0x26));
    m.insert('é', HidKey::new(MOD_RALT, 0x27));
    m.insert('ú', HidKey::new(MOD_RALT, 0x2F));
    m.insert('ů', HidKey::new(MOD_RALT, 0x33));
    m
}

fn slovak_qwertz_map() -> HashMap<char, HidKey> {
    let mut m = czech_digits_map(true);
    m.insert('ľ', HidKey::new(0, 0x1F));
    m.insert('ť', HidKey::new(0, 0x22));
    m.insert('ô', HidKey::new(0, 0x33));
    m.insert('ä', HidKey::new(0, 0x34));
    m.insert('ň', HidKey::new(0, 0x31));
    m
}

fn german_qwertz_map() -> HashMap<char, HidKey> {
    let mut m = base_us_map();
    m.insert('y', HidKey::new(0, 0x1D));
    m.insert('Y', HidKey::new(MOD_LSHIFT, 0x1D));
    m.insert('z', HidKey::new(0, 0x1C));
    m.insert('Z', HidKey::new(MOD_LSHIFT, 0x1C));
    m.insert('"', HidKey::new(MOD_LSHIFT, 0x1F));
    m.insert('§', HidKey::new(MOD_LSHIFT, 0x20));
    m.insert('&', HidKey::new(MOD_LSHIFT, 0x23));
    m.insert('/', HidKey::new(MOD_LSHIFT, 0x24));
    m.insert('(', HidKey::new(MOD_LSHIFT, 0x25));
    m.insert(')', HidKey::new(MOD_LSHIFT, 0x26));
    m.insert('=', HidKey::new(MOD_LSHIFT, 0x27));
    m.insert('ß', HidKey::new(0, 0x2D));
    m.insert('?', HidKey::new(MOD_LSHIFT, 0x2D));
    m.insert('ü', HidKey::new(0, 0x2F));
    m.insert('ö', HidKey::new(0, 0x33));
    m.insert('ä', HidKey::new(0, 0x34));
    m.insert('-', HidKey::new(0, 0x38));
    m.insert('_', HidKey::new(MOD_LSHIFT, 0x38));
    m.insert('@', HidKey::new(MOD_RALT, 0x14));
    m
}

pub fn built_in_layouts() -> Vec<KeyboardLayout> {
    vec![
        KeyboardLayout {
            id: "us",
            name: "US QWERTY",
            short_name: "US",
            map: base_us_map(),
        },
        KeyboardLayout {
            id: "cz_qwertz",
            name: "Czech QWERTZ",
            short_name: "CZ",
            map: czech_digits_map(true),
        },
        KeyboardLayout {
            id: "cz_qwerty",
            name: "Czech QWERTY",
            short_name: "CZ-Q",
            map: czech_digits_map(false),
        },
        KeyboardLayout {
            id: "cz_prog",
            name: "Czech Programmers",
            short_name: "CZ-P",
            map: czech_prog_map(),
        },
        KeyboardLayout {
            id: "sk_qwertz",
            name: "Slovak QWERTZ",
            short_name: "SK",
            map: slovak_qwertz_map(),
        },
        KeyboardLayout {
            id: "de_qwertz",
            name: "German QWERTZ",
            short_name: "DE",
            map: german_qwertz_map(),
        },
    ]
}

pub fn layout_by_id(id: &str) -> KeyboardLayout {
    let all = built_in_layouts();
    all.iter()
        .find(|l| l.id == id)
        .cloned()
        .unwrap_or_else(|| all.into_iter().next().unwrap())
}

pub fn encode_text(text: &str, layout: &KeyboardLayout, press_enter: bool) -> EncodedKeystrokes {
    let mut keystrokes = Vec::with_capacity(text.len() + 1);
    let mut unmappable = Vec::new();

    for ch in text.chars() {
        if let Some(k) = layout.map.get(&ch) {
            keystrokes.push((k.modifier, k.keycode));
        } else if !unmappable.contains(&ch) {
            unmappable.push(ch);
        }
    }
    if press_enter {
        keystrokes.push((0, KEY_ENTER));
    }
    EncodedKeystrokes {
        keystrokes,
        unmappable,
    }
}

pub fn encode_preset(preset: &MacroPreset, fallback_layout: &KeyboardLayout) -> EncodedKeystrokes {
    let custom_layout = preset.layout_id.as_deref().map(layout_by_id);
    let layout = custom_layout.as_ref().unwrap_or(fallback_layout);

    let mut keystrokes = Vec::new();
    let mut unmappable = Vec::new();

    for step in &preset.steps {
        match step.kind {
            PresetStepKind::Text | PresetStepKind::Secret => {
                let enc = encode_text(&step.value, layout, false);
                keystrokes.extend(enc.keystrokes);
                for ch in enc.unmappable {
                    if !unmappable.contains(&ch) {
                        unmappable.push(ch);
                    }
                }
            }
            PresetStepKind::Tab => keystrokes.push((0, KEY_TAB)),
            PresetStepKind::Enter => keystrokes.push((0, KEY_ENTER)),
            PresetStepKind::Delay => {
                let units = ((step.delay_ms as usize) + 9) / 10;
                let mut rem = units.clamp(1, 2500);
                while rem > 0 {
                    let chunk = rem.min(255) as u8;
                    keystrokes.push((0xFF, chunk));
                    rem -= chunk as usize;
                }
            }
            PresetStepKind::Shortcut => {
                keystrokes.push((step.modifier, step.keycode));
            }
        }
    }

    EncodedKeystrokes {
        keystrokes,
        unmappable,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::PresetStep;

    #[test]
    fn encodes_us_and_cz_qwertz_correctly() {
        let us = layout_by_id("us");
        let enc_us = encode_text("aB1!", &us, true);
        assert!(enc_us.unmappable.is_empty());
        assert_eq!(
            enc_us.keystrokes,
            vec![
                (0, 0x04),
                (MOD_LSHIFT, 0x05),
                (0, 0x1E),
                (MOD_LSHIFT, 0x1E),
                (0, KEY_ENTER),
            ]
        );

        let cz = layout_by_id("cz_qwertz");
        let enc_cz = encode_text("yz@", &cz, false);
        assert!(enc_cz.unmappable.is_empty());
        assert_eq!(
            enc_cz.keystrokes,
            vec![(0, 0x1D), (0, 0x1C), (MOD_RALT, 0x19)]
        );
    }

    #[test]
    fn encodes_login_preset_with_delay_chunks() {
        let us = layout_by_id("us");
        let preset = MacroPreset {
            id: "1".into(),
            name: "Login".into(),
            layout_id: None,
            target_type: Default::default(),
            target_id: None,
            target_label: None,
            steps: vec![
                PresetStep {
                    kind: PresetStepKind::Text,
                    value: "u".into(),
                    delay_ms: 0,
                    modifier: 0,
                    keycode: 0,
                },
                PresetStep {
                    kind: PresetStepKind::Tab,
                    value: String::new(),
                    delay_ms: 0,
                    modifier: 0,
                    keycode: 0,
                },
                PresetStep {
                    kind: PresetStepKind::Delay,
                    value: String::new(),
                    delay_ms: 3000,
                    modifier: 0,
                    keycode: 0,
                },
                PresetStep {
                    kind: PresetStepKind::Enter,
                    value: String::new(),
                    delay_ms: 0,
                    modifier: 0,
                    keycode: 0,
                },
            ],
        };
        let enc = encode_preset(&preset, &us);
        assert_eq!(enc.keystrokes[0], (0, 0x18));
        assert_eq!(enc.keystrokes[1], (0, KEY_TAB));
        assert_eq!(enc.keystrokes[2], (0xFF, 255));
        assert_eq!(enc.keystrokes[3], (0xFF, 45));
        assert_eq!(enc.keystrokes[4], (0, KEY_ENTER));
    }
}
