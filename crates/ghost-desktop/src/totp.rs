use std::time::{SystemTime, UNIX_EPOCH};

use hmac::{Hmac, Mac};
use sha1::Sha1;
use sha2::{Sha256, Sha512};

const STEAM_ALPHABET: &[u8] = b"23456789BCDFGHJKMNPQRTVWXY";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TotpCode {
    pub code: String,
    pub remaining_secs: u64,
    pub period: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TotpAlgo {
    Sha1,
    Sha256,
    Sha512,
}

struct TotpSpec {
    secret: Vec<u8>,
    digits: usize,
    period: u64,
    algo: TotpAlgo,
    steam: bool,
}

pub fn generate_totp_now(raw_secret: &str) -> Option<TotpCode> {
    let now = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs();
    generate_totp_at(raw_secret, now)
}

pub fn generate_totp_at(raw_secret: &str, unix_secs: u64) -> Option<TotpCode> {
    let spec = parse_totp_spec(raw_secret)?;
    if spec.secret.is_empty() || spec.period == 0 {
        return None;
    }
    let counter = unix_secs / spec.period;
    let remaining_secs = spec.period - (unix_secs % spec.period);
    let msg = counter.to_be_bytes();

    let digest: Vec<u8> = match spec.algo {
        TotpAlgo::Sha1 => {
            let mut mac = Hmac::<Sha1>::new_from_slice(&spec.secret).ok()?;
            mac.update(&msg);
            mac.finalize().into_bytes().to_vec()
        }
        TotpAlgo::Sha256 => {
            let mut mac = Hmac::<Sha256>::new_from_slice(&spec.secret).ok()?;
            mac.update(&msg);
            mac.finalize().into_bytes().to_vec()
        }
        TotpAlgo::Sha512 => {
            let mut mac = Hmac::<Sha512>::new_from_slice(&spec.secret).ok()?;
            mac.update(&msg);
            mac.finalize().into_bytes().to_vec()
        }
    };

    if digest.len() < 20 {
        return None;
    }
    let offset = (digest[digest.len() - 1] & 0x0F) as usize;
    let bin = ((digest[offset] as u32 & 0x7F) << 24)
        | ((digest[offset + 1] as u32) << 16)
        | ((digest[offset + 2] as u32) << 8)
        | (digest[offset + 3] as u32);

    let code = if spec.steam {
        let mut n = bin;
        let mut chars = String::with_capacity(5);
        for _ in 0..5 {
            chars.push(STEAM_ALPHABET[(n as usize) % STEAM_ALPHABET.len()] as char);
            n /= STEAM_ALPHABET.len() as u32;
        }
        chars
    } else {
        let digits = spec.digits.clamp(6, 8);
        let modulo = 10u32.pow(digits as u32);
        format!("{:0width$}", bin % modulo, width = digits)
    };

    Some(TotpCode {
        code,
        remaining_secs,
        period: spec.period,
    })
}

fn parse_totp_spec(raw: &str) -> Option<TotpSpec> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let lower = trimmed.to_ascii_lowercase();
    if let Some(rest) = lower.strip_prefix("steam://") {
        let secret_part = &trimmed[trimmed.len() - rest.len()..];
        return Some(TotpSpec {
            secret: decode_base32(secret_part)?,
            digits: 5,
            period: 30,
            algo: TotpAlgo::Sha1,
            steam: true,
        });
    }
    if lower.starts_with("otpauth://") {
        let query = trimmed.split_once('?')?.1;
        let mut secret_str = None;
        let mut digits = 6usize;
        let mut period = 30u64;
        let mut algo = TotpAlgo::Sha1;
        let mut steam = lower.contains("steam");
        for pair in query.split('&') {
            let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
            let kl = k.to_ascii_lowercase();
            let vd = percent_decode(v);
            match kl.as_str() {
                "secret" => secret_str = Some(vd),
                "digits" => {
                    if let Ok(d) = vd.parse::<usize>() {
                        digits = d.clamp(6, 8);
                    }
                }
                "period" => {
                    if let Ok(p) = vd.parse::<u64>() {
                        if p > 0 {
                            period = p;
                        }
                    }
                }
                "algorithm" => {
                    algo = match vd.to_ascii_uppercase().as_str() {
                        "SHA256" => TotpAlgo::Sha256,
                        "SHA512" => TotpAlgo::Sha512,
                        _ => TotpAlgo::Sha1,
                    };
                }
                "encoder" => {
                    if vd.eq_ignore_ascii_case("steam") {
                        steam = true;
                    }
                }
                _ => {}
            }
        }
        return Some(TotpSpec {
            secret: decode_base32(&secret_str?)?,
            digits,
            period,
            algo,
            steam,
        });
    }
    Some(TotpSpec {
        secret: decode_base32(trimmed)?,
        digits: 6,
        period: 30,
        algo: TotpAlgo::Sha1,
        steam: false,
    })
}

fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex_str) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(val) = u8::from_str_radix(hex_str, 16) {
                    out.push(val);
                    i += 3;
                    continue;
                }
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn decode_base32(raw: &str) -> Option<Vec<u8>> {
    let mut bits = 0u32;
    let mut bit_count = 0u32;
    let mut out = Vec::new();
    for ch in raw.chars() {
        if ch.is_ascii_whitespace() || ch == '-' || ch == '=' {
            continue;
        }
        let val = match ch.to_ascii_uppercase() {
            'A'..='Z' => (ch.to_ascii_uppercase() as u8 - b'A') as u32,
            '2'..='7' => (ch as u8 - b'2' + 26) as u32,
            _ => return None,
        };
        bits = (bits << 5) | val;
        bit_count += 5;
        if bit_count >= 8 {
            bit_count -= 8;
            out.push(((bits >> bit_count) & 0xFF) as u8);
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_rfc6238_sha1_vector() {
        let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
        let code6 = generate_totp_at(secret, 59).unwrap();
        assert_eq!(code6.code, "287082");
        assert_eq!(code6.remaining_secs, 1);

        let uri8 = "otpauth://totp/Test:alice?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8&period=30&algorithm=SHA1";
        let code8 = generate_totp_at(uri8, 59).unwrap();
        assert_eq!(code8.code, "94287082");
    }

    #[test]
    fn handles_spaces_and_steam_prefix() {
        let spaced = "gezd gnbv-gy3t qojq gezd gnbv gy3t qojq";
        assert_eq!(generate_totp_at(spaced, 59).unwrap().code, "287082");

        let steam = generate_totp_at("steam://GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", 59).unwrap();
        assert_eq!(steam.code.len(), 5);
    }
}
