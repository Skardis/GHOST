use std::collections::HashMap;
use std::time::Duration;

use anyhow::{bail, Context, Result};
use futures::StreamExt;
use reqwest::header::{ACCEPT, AUTHORIZATION, LOCATION, USER_AGENT};
use reqwest::redirect::Policy;
use serde::Deserialize;
use sha2::{Digest, Sha256};

use crate::models::{OtaReleaseSummary, ReleaseAsset};

pub const DEFAULT_GITHUB_REPO: &str = "Skardis/GHOST";

pub fn is_valid_repo(raw: &str) -> bool {
    let trimmed = raw.trim();
    let Some((owner, repo)) = trimmed.split_once('/') else {
        return false;
    };
    if owner.is_empty() || repo.is_empty() || repo.contains('/') {
        return false;
    }
    let valid_part = |s: &str| {
        s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-' || b == b'.')
    };
    valid_part(owner) && valid_part(repo)
}

pub fn normalize_repo(raw: &str) -> String {
    let trimmed = raw.trim();
    if is_valid_repo(trimmed) {
        trimmed.to_string()
    } else {
        DEFAULT_GITHUB_REPO.to_string()
    }
}

pub fn parse_tag_version(tag: &str) -> Option<(u8, u8)> {
    let s = tag.trim();
    let idx = s.find(|c: char| c.is_ascii_digit())?;
    let ver = &s[idx..];
    let mut parts = ver.split('.');
    let major: u8 = parts.next()?.parse().ok()?;
    let minor_str: String = parts
        .next()?
        .chars()
        .take_while(|c| c.is_ascii_digit())
        .collect();
    let minor: u8 = minor_str.parse().ok()?;
    Some((major, minor))
}

#[derive(Deserialize)]
struct GhReleasePayload {
    tag_name: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    body: String,
    #[serde(default)]
    html_url: String,
    #[serde(default)]
    assets: Vec<GhAssetPayload>,
}

#[derive(Deserialize)]
struct GhAssetPayload {
    #[serde(default)]
    name: String,
    #[serde(default)]
    browser_download_url: String,
    #[serde(default)]
    url: String,
    #[serde(default)]
    size: u64,
}

fn build_client(follow_redirects: bool) -> Result<reqwest::Client> {
    let mut b = reqwest::Client::builder().timeout(Duration::from_secs(20));
    if !follow_redirects {
        b = b.redirect(Policy::none());
    }
    Ok(b.build()?)
}

pub async fn fetch_latest_release(
    repo: &str,
    auth_token: Option<&str>,
) -> Result<Option<OtaReleaseSummary>> {
    let repo = normalize_repo(repo);
    let url = format!("https://api.github.com/repos/{repo}/releases/latest");
    let client = build_client(true)?;
    let mut req = client
        .get(url)
        .header(ACCEPT, "application/vnd.github+json")
        .header(USER_AGENT, "GHOST-Desktop");

    if let Some(tok) = auth_token.map(str::trim).filter(|s| !s.is_empty()) {
        req = req.header(AUTHORIZATION, format!("Bearer {tok}"));
    }

    let resp = req.send().await.context("Unable to reach GitHub")?;
    let status = resp.status();
    if status.as_u16() == 404 {
        return Ok(None);
    }
    if status.as_u16() == 401 || status.as_u16() == 403 {
        bail!(
            "GitHub token rejected or missing Contents: Read permission (HTTP {})",
            status.as_u16()
        );
    }
    if !status.is_success() {
        bail!("GitHub API returned HTTP {}", status.as_u16());
    }

    let payload: GhReleasePayload = resp
        .json()
        .await
        .context("Failed to parse GitHub release JSON")?;
    let (major, minor) = parse_tag_version(&payload.tag_name)
        .context("Latest GitHub release has an unrecognized version tag")?;

    let mut devkit_asset = None;
    let mut s3_zero_asset = None;
    let mut checksums_asset = None;

    for item in payload.assets {
        let name = item.name.trim().to_string();
        if name.is_empty() || (item.browser_download_url.is_empty() && item.url.is_empty()) {
            continue;
        }
        let parsed = ReleaseAsset {
            name: name.clone(),
            download_url: item.browser_download_url.trim().to_string(),
            api_url: item.url.trim().to_string(),
            size: item.size,
        };
        match name.to_ascii_lowercase().as_str() {
            "ghost-devkit.bin" => devkit_asset = Some(parsed),
            "ghost-s3-zero.bin" => s3_zero_asset = Some(parsed),
            "sha256sums.txt" => checksums_asset = Some(parsed),
            _ => {}
        }
    }

    let title = if payload.name.trim().is_empty() {
        payload.tag_name.trim().to_string()
    } else {
        payload.name.trim().to_string()
    };

    Ok(Some(OtaReleaseSummary {
        tag_name: payload.tag_name.trim().to_string(),
        major,
        minor,
        name: title,
        body: payload.body.trim().to_string(),
        html_url: payload.html_url.trim().to_string(),
        devkit_asset,
        s3_zero_asset,
        checksums_asset,
    }))
}

async fn send_asset_get(asset: &ReleaseAsset, auth_token: Option<&str>) -> Result<reqwest::Response> {
    let tok = auth_token.map(str::trim).filter(|s| !s.is_empty());
    if let Some(tok) = tok {
        let initial_url = if !asset.api_url.is_empty() {
            &asset.api_url
        } else {
            &asset.download_url
        };
        let no_redir = build_client(false)?;
        let resp = no_redir
            .get(initial_url)
            .header(USER_AGENT, "GHOST-Desktop")
            .header(AUTHORIZATION, format!("Bearer {tok}"))
            .header(ACCEPT, "application/octet-stream")
            .send()
            .await
            .context("GitHub asset request failed")?;

        if resp.status().is_redirection() {
            let location = resp
                .headers()
                .get(LOCATION)
                .and_then(|v| v.to_str().ok())
                .context("GitHub asset redirect missing Location header")?
                .to_string();
            let redir_client = build_client(true)?;
            return Ok(redir_client
                .get(location)
                .header(USER_AGENT, "GHOST-Desktop")
                .send()
                .await
                .context("Firmware download redirect failed")?);
        }
        return Ok(resp);
    }

    let target = if !asset.download_url.is_empty() {
        &asset.download_url
    } else {
        &asset.api_url
    };
    let client = build_client(true)?;
    Ok(client
        .get(target)
        .header(USER_AGENT, "GHOST-Desktop")
        .send()
        .await
        .context("Firmware download failed")?)
}

pub fn parse_checksums_text(body: &str) -> HashMap<String, String> {
    let mut out = HashMap::new();
    for line in body.lines() {
        let trimmed = line.trim();
        if trimmed.len() < 66 {
            continue;
        }
        let mut parts = trimmed.splitn(2, char::is_whitespace);
        let Some(hash) = parts.next() else { continue };
        let Some(rest) = parts.next() else { continue };
        if hash.len() != 64 || !hash.bytes().all(|b| b.is_ascii_hexdigit()) {
            continue;
        }
        let filename = rest.trim().trim_start_matches('*').trim().to_ascii_lowercase();
        if !filename.is_empty() {
            out.insert(filename, hash.to_ascii_lowercase());
        }
    }
    out
}

pub async fn fetch_checksums(
    asset: &ReleaseAsset,
    auth_token: Option<&str>,
) -> Result<HashMap<String, String>> {
    let resp = send_asset_get(asset, auth_token).await?;
    let status = resp.status();
    if status.as_u16() == 401 || status.as_u16() == 403 {
        bail!("GitHub token rejected (HTTP {})", status.as_u16());
    }
    if !status.is_success() {
        bail!("Failed to fetch SHA256SUMS.txt (HTTP {})", status.as_u16());
    }
    let body = resp.text().await?;
    Ok(parse_checksums_text(&body))
}

pub async fn download_firmware_bytes<F>(
    asset: &ReleaseAsset,
    auth_token: Option<&str>,
    expected_sha256: Option<&str>,
    mut on_progress: F,
) -> Result<Vec<u8>>
where
    F: FnMut(u64, u64),
{
    let resp = send_asset_get(asset, auth_token).await?;
    let status = resp.status();
    if status.as_u16() == 401 || status.as_u16() == 403 {
        bail!("GitHub token rejected (HTTP {})", status.as_u16());
    }
    if !status.is_success() {
        bail!("Firmware download returned HTTP {}", status.as_u16());
    }

    let total = resp.content_length().filter(|&n| n > 0).unwrap_or(asset.size);
    let mut out = Vec::with_capacity(total.min(2 * 1024 * 1024) as usize);
    let mut stream = resp.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk?;
        out.extend_from_slice(&chunk);
        let denom = if total > 0 { total } else { out.len() as u64 };
        on_progress(out.len() as u64, denom);
    }

    validate_firmware_image(&out, expected_sha256, &asset.name)?;
    Ok(out)
}

pub fn validate_firmware_image(
    bytes: &[u8],
    expected_sha256: Option<&str>,
    label: &str,
) -> Result<()> {
    if bytes.len() < 4096 || bytes[0] != 0xE9 {
        bail!("Invalid ESP32-S3 firmware image (missing 0xE9 magic header)");
    }
    if let Some(expected) = expected_sha256.map(str::trim).filter(|s| !s.is_empty()) {
        let actual = hex::encode(Sha256::digest(bytes));
        if actual != expected.to_ascii_lowercase() {
            bail!("SHA-256 checksum mismatch for {label}");
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_versions_and_repos() {
        assert!(is_valid_repo("Skardis/GHOST"));
        assert!(!is_valid_repo("bad"));
        assert_eq!(parse_tag_version("v1.8.0"), Some((1, 8)));
        assert_eq!(parse_tag_version("fw-v2.1"), Some((2, 1)));
    }

    #[test]
    fn parses_sha256sums_lines() {
        let h1 = "a".repeat(64);
        let h2 = "B".repeat(64);
        let parsed = parse_checksums_text(&format!("{h1}  ghost-devkit.bin\n{h2} *ghost-s3-zero.bin\n"));
        assert_eq!(parsed.get("ghost-devkit.bin"), Some(&h1));
        assert_eq!(parsed.get("ghost-s3-zero.bin"), Some(&h2.to_ascii_lowercase()));
    }
}
