use std::collections::HashMap;
use std::time::Duration;

use anyhow::{bail, Context, Result};
use futures::StreamExt;
use reqwest::header::{ACCEPT, AUTHORIZATION, LOCATION, USER_AGENT};
use reqwest::redirect::Policy;
use serde::Deserialize;
use sha2::{Digest, Sha256};

use crate::models::{DesktopReleaseSummary, OtaReleaseSummary, ReleaseAsset};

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

pub fn parse_semver(tag: &str) -> Option<(u16, u16, u16)> {
    let s = tag.trim();
    let idx = s.find(|c: char| c.is_ascii_digit())?;
    let ver = &s[idx..];
    let mut parts = ver.split('.');
    let major: u16 = parts.next()?.parse().ok()?;
    let minor: u16 = parts.next()?.parse().ok()?;
    let patch: u16 = parts
        .next()
        .map(|p| {
            let digits: String = p.chars().take_while(|c| c.is_ascii_digit()).collect();
            digits.parse::<u16>().unwrap_or(0)
        })
        .unwrap_or(0);
    Some((major, minor, patch))
}

pub fn current_desktop_asset_name() -> &'static str {
    if cfg!(target_os = "windows") {
        "ghost-desktop-windows-x86_64.zip"
    } else if cfg!(target_os = "macos") {
        if cfg!(target_arch = "aarch64") {
            "ghost-desktop-macos-arm64.tar.gz"
        } else {
            "ghost-desktop-macos-x86_64.tar.gz"
        }
    } else {
        "ghost-desktop-linux-x86_64.tar.gz"
    }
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
    draft: bool,
    #[serde(default)]
    prerelease: bool,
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

async fn fetch_releases_list(repo: &str, auth_token: Option<&str>) -> Result<Vec<GhReleasePayload>> {
    let repo = normalize_repo(repo);
    let url = format!("https://api.github.com/repos/{repo}/releases?per_page=25");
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
        return Ok(Vec::new());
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

    let payloads: Vec<GhReleasePayload> = resp
        .json()
        .await
        .context("Failed to parse GitHub releases JSON")?;
    Ok(payloads
        .into_iter()
        .filter(|r| !r.draft && !r.prerelease)
        .collect())
}

pub async fn fetch_latest_release(
    repo: &str,
    auth_token: Option<&str>,
) -> Result<Option<OtaReleaseSummary>> {
    let releases = fetch_releases_list(repo, auth_token).await?;
    let mut best: Option<OtaReleaseSummary> = None;

    for payload in releases {
        let Some((major, minor)) = parse_tag_version(&payload.tag_name) else {
            continue;
        };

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

        if devkit_asset.is_none() && s3_zero_asset.is_none() {
            continue;
        }

        let title = if payload.name.trim().is_empty() {
            payload.tag_name.trim().to_string()
        } else {
            payload.name.trim().to_string()
        };

        let candidate = OtaReleaseSummary {
            tag_name: payload.tag_name.trim().to_string(),
            major,
            minor,
            name: title,
            body: payload.body.trim().to_string(),
            html_url: payload.html_url.trim().to_string(),
            devkit_asset,
            s3_zero_asset,
            checksums_asset,
        };
        if best
            .as_ref()
            .map(|b| (candidate.major, candidate.minor) > (b.major, b.minor))
            .unwrap_or(true)
        {
            best = Some(candidate);
        }
    }

    Ok(best)
}

pub async fn fetch_latest_desktop_release(
    repo: &str,
    auth_token: Option<&str>,
) -> Result<Option<DesktopReleaseSummary>> {
    let expected_name = current_desktop_asset_name().to_ascii_lowercase();
    let releases = fetch_releases_list(repo, auth_token).await?;
    let mut best: Option<DesktopReleaseSummary> = None;

    for payload in releases {
        let Some((major, minor, patch)) = parse_semver(&payload.tag_name) else {
            continue;
        };

        let mut target_asset = None;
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
            let lower = name.to_ascii_lowercase();
            if lower == expected_name {
                target_asset = Some(parsed);
            } else if lower == "sha256sums-desktop.txt"
                || (checksums_asset.is_none() && lower == "sha256sums.txt")
            {
                checksums_asset = Some(parsed);
            }
        }

        let Some(asset) = target_asset else {
            continue;
        };

        let title = if payload.name.trim().is_empty() {
            payload.tag_name.trim().to_string()
        } else {
            payload.name.trim().to_string()
        };

        let candidate = DesktopReleaseSummary {
            tag_name: payload.tag_name.trim().to_string(),
            major,
            minor,
            patch,
            name: title,
            body: payload.body.trim().to_string(),
            html_url: payload.html_url.trim().to_string(),
            asset,
            checksums_asset,
        };
        if best
            .as_ref()
            .map(|b| (candidate.major, candidate.minor, candidate.patch) > (b.major, b.minor, b.patch))
            .unwrap_or(true)
        {
            best = Some(candidate);
        }
    }

    Ok(best)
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

pub async fn download_and_apply_desktop_update<F>(
    release: &DesktopReleaseSummary,
    auth_token: Option<&str>,
    mut on_progress: F,
) -> Result<()>
where
    F: FnMut(u64, u64),
{
    let expected_sha = if let Some(cs_asset) = &release.checksums_asset {
        let sums = fetch_checksums(cs_asset, auth_token).await?;
        let lower = release.asset.name.to_ascii_lowercase();
        let sha = sums
            .get(&lower)
            .cloned()
            .with_context(|| format!("Checksums file does not list {}", release.asset.name))?;
        Some(sha)
    } else {
        None
    };

    let resp = send_asset_get(&release.asset, auth_token).await?;
    let status = resp.status();
    if status.as_u16() == 401 || status.as_u16() == 403 {
        bail!("GitHub token rejected (HTTP {})", status.as_u16());
    }
    if !status.is_success() {
        bail!("Desktop update download returned HTTP {}", status.as_u16());
    }

    let total = resp.content_length().filter(|&n| n > 0).unwrap_or(release.asset.size);
    let mut archive = Vec::with_capacity(total.min(64 * 1024 * 1024) as usize);
    let mut stream = resp.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk?;
        archive.extend_from_slice(&chunk);
        let denom = if total > 0 { total } else { archive.len() as u64 };
        on_progress(archive.len() as u64, denom);
    }

    if let Some(expected) = expected_sha {
        let actual = hex::encode(Sha256::digest(&archive));
        if actual != expected.to_ascii_lowercase() {
            bail!("SHA-256 checksum mismatch for {}", release.asset.name);
        }
    }

    let tmp_bin = std::env::temp_dir().join(format!(
        "ghost-desktop-update-{}.tmp",
        std::process::id()
    ));

    #[cfg(not(target_os = "windows"))]
    {
        use std::io::Read;
        use std::os::unix::fs::PermissionsExt;

        let gz = flate2::read::GzDecoder::new(std::io::Cursor::new(&archive));
        let mut tar = tar::Archive::new(gz);
        let mut extracted = false;
        for entry in tar.entries()? {
            let mut entry = entry?;
            let path = entry.path()?;
            if path.file_name().and_then(|n| n.to_str()) == Some("ghost-desktop") {
                let mut bin_bytes = Vec::new();
                entry.read_to_end(&mut bin_bytes)?;
                std::fs::write(&tmp_bin, &bin_bytes)?;
                let mut perms = std::fs::metadata(&tmp_bin)?.permissions();
                perms.set_mode(0o755);
                std::fs::set_permissions(&tmp_bin, perms)?;
                extracted = true;
                break;
            }
        }
        if !extracted {
            let _ = std::fs::remove_file(&tmp_bin);
            bail!("Archive did not contain ghost-desktop binary");
        }
    }

    #[cfg(target_os = "windows")]
    {
        use std::io::Read;

        let mut zip = zip::ZipArchive::new(std::io::Cursor::new(&archive))?;
        let mut extracted = false;
        for idx in 0..zip.len() {
            let mut file = zip.by_index(idx)?;
            let name = file.name().replace('\\', "/");
            if name == "ghost-desktop.exe" || name.ends_with("/ghost-desktop.exe") {
                let mut bin_bytes = Vec::new();
                file.read_to_end(&mut bin_bytes)?;
                std::fs::write(&tmp_bin, &bin_bytes)?;
                extracted = true;
                break;
            }
        }
        if !extracted {
            let _ = std::fs::remove_file(&tmp_bin);
            bail!("Archive did not contain ghost-desktop.exe binary");
        }
    }

    let replace_res = self_replace::self_replace(&tmp_bin);
    let _ = std::fs::remove_file(&tmp_bin);
    replace_res.context("Failed to replace running executable")?;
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
        assert_eq!(parse_semver("v1.0"), Some((1, 0, 0)));
        assert_eq!(parse_semver("desktop-v1.2.3"), Some((1, 2, 3)));
        assert!(current_desktop_asset_name().starts_with("ghost-desktop-"));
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
