use reqwest::header::{ACCEPT, AUTHORIZATION, USER_AGENT};
use serde::{Deserialize, Serialize};
use std::cmp::Ordering;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::RwLock;

const DEFAULT_REPO: &str = "Skardis/GHOST";
const CACHE_TTL: Duration = Duration::from_secs(15 * 60);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedSemver {
    pub major: u64,
    pub minor: u64,
    pub patch: u64,
    pub pre_release: Option<String>,
    pub normalized: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum VersionMatchMode {
    Gte,
    Exact,
}

impl VersionMatchMode {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Gte => "gte",
            Self::Exact => "exact",
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VersionPolicyState {
    pub mode: &'static str,
    pub required_version: Option<String>,
    #[serde(rename = "match")]
    pub match_mode: VersionMatchMode,
    pub allow_prerelease_clients: bool,
    pub latest_include_prerelease: bool,
    pub repo: String,
    pub status: &'static str,
}

#[derive(Debug, Clone)]
pub struct ClientVersionFailure {
    pub message: String,
    pub required_version: String,
    pub match_mode: &'static str,
    pub allow_prerelease_clients: bool,
}

#[derive(Debug, Clone)]
pub struct VersionConfig {
    pub required_app_version: String,
    pub match_mode: VersionMatchMode,
    pub latest_include_prerelease: bool,
    pub allow_prerelease_clients: bool,
    pub repo: String,
    pub github_token: Option<String>,
}

impl Default for VersionConfig {
    fn default() -> Self {
        Self {
            required_app_version: String::new(),
            match_mode: VersionMatchMode::Gte,
            latest_include_prerelease: false,
            allow_prerelease_clients: false,
            repo: DEFAULT_REPO.to_string(),
            github_token: None,
        }
    }
}

fn parse_bool_env(name: &str, fallback: bool) -> bool {
    match std::env::var(name) {
        Ok(v) => match v.trim().to_ascii_lowercase().as_str() {
            "true" | "1" | "yes" => true,
            "false" | "0" | "no" => false,
            _ => fallback,
        },
        Err(_) => fallback,
    }
}

impl VersionConfig {
    pub fn from_env() -> Self {
        let required_app_version = std::env::var("GHOST_REQUIRED_APP_VERSION")
            .ok()
            .map(|s| s.trim().to_string())
            .unwrap_or_default();
        let match_mode = match std::env::var("GHOST_APP_VERSION_MATCH")
            .ok()
            .map(|s| s.trim().to_ascii_lowercase())
            .as_deref()
        {
            Some("exact") => VersionMatchMode::Exact,
            _ => VersionMatchMode::Gte,
        };
        let latest_include_prerelease = parse_bool_env("GHOST_LATEST_INCLUDE_PRERELEASE", false);
        let allow_prerelease_clients = parse_bool_env("GHOST_ALLOW_PRERELEASE_CLIENTS", false);
        let repo = std::env::var("GHOST_VERSION_CHECK_REPO")
            .ok()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| DEFAULT_REPO.to_string());
        let github_token = std::env::var("GHOST_GITHUB_TOKEN")
            .or_else(|_| std::env::var("GITHUB_TOKEN"))
            .ok()
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());

        Self {
            required_app_version,
            match_mode,
            latest_include_prerelease,
            allow_prerelease_clients,
            repo,
            github_token,
        }
    }
}

#[derive(Debug, Clone)]
struct CachedLatest {
    parsed: Option<ParsedSemver>,
    status: &'static str,
    fetched_at: Instant,
}

#[derive(Clone)]
pub struct VersionPolicyService {
    cfg: VersionConfig,
    http: reqwest::Client,
    cache: Arc<RwLock<Option<CachedLatest>>>,
}

#[derive(Deserialize)]
struct GitHubReleaseItem {
    #[serde(default)]
    tag_name: String,
    #[serde(default)]
    draft: bool,
    #[serde(default)]
    prerelease: bool,
}

impl VersionPolicyService {
    pub fn new(cfg: VersionConfig) -> Self {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(6))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        Self {
            cfg,
            http,
            cache: Arc::new(RwLock::new(None)),
        }
    }

    pub async fn resolve(&self) -> VersionPolicyState {
        let raw_req = self.cfg.required_app_version.trim();
        let lower_req = raw_req.to_ascii_lowercase();
        if raw_req.is_empty() || lower_req == "off" || lower_req == "none" {
            return VersionPolicyState {
                mode: "disabled",
                required_version: None,
                match_mode: self.cfg.match_mode,
                allow_prerelease_clients: self.cfg.allow_prerelease_clients,
                latest_include_prerelease: self.cfg.latest_include_prerelease,
                repo: self.cfg.repo.clone(),
                status: "disabled",
            };
        }

        if lower_req == "latest" {
            let (parsed, status) = self.fetch_latest().await;
            return VersionPolicyState {
                mode: "latest",
                required_version: parsed.map(|p| p.normalized),
                match_mode: self.cfg.match_mode,
                allow_prerelease_clients: self.cfg.allow_prerelease_clients,
                latest_include_prerelease: self.cfg.latest_include_prerelease,
                repo: self.cfg.repo.clone(),
                status,
            };
        }

        match parse_semver(raw_req) {
            Some(parsed) => VersionPolicyState {
                mode: "fixed",
                required_version: Some(parsed.normalized),
                match_mode: self.cfg.match_mode,
                allow_prerelease_clients: self.cfg.allow_prerelease_clients,
                latest_include_prerelease: self.cfg.latest_include_prerelease,
                repo: self.cfg.repo.clone(),
                status: "enforcing",
            },
            None => VersionPolicyState {
                mode: "fixed",
                required_version: None,
                match_mode: self.cfg.match_mode,
                allow_prerelease_clients: self.cfg.allow_prerelease_clients,
                latest_include_prerelease: self.cfg.latest_include_prerelease,
                repo: self.cfg.repo.clone(),
                status: "invalid_config",
            },
        }
    }

    async fn fetch_latest(&self) -> (Option<ParsedSemver>, &'static str) {
        {
            let guard = self.cache.read().await;
            if let Some(ref c) = *guard {
                if c.fetched_at.elapsed() < CACHE_TTL {
                    return (c.parsed.clone(), c.status);
                }
            }
        }

        let url = format!(
            "https://api.github.com/repos/{}/releases?per_page=20",
            self.cfg.repo
        );
        let mut req = self
            .http
            .get(&url)
            .header(ACCEPT, "application/vnd.github+json")
            .header(USER_AGENT, "ghost-relay")
            .header("X-GitHub-Api-Version", "2022-11-28");
        if let Some(ref tok) = self.cfg.github_token {
            req = req.header(AUTHORIZATION, format!("Bearer {tok}"));
        }

        let resp = match req.send().await {
            Ok(r) => r,
            Err(_) => {
                return self.fallback_cached_or("github_unavailable").await;
            }
        };

        let code = resp.status().as_u16();
        if code == 401 || code == 403 || code == 404 {
            let status = if self.cfg.github_token.is_some() {
                "github_unavailable"
            } else {
                "github_auth_required"
            };
            let prev = self.fallback_cached_or(status).await;
            if prev.0.is_some() {
                return prev;
            }
            let mut guard = self.cache.write().await;
            *guard = Some(CachedLatest {
                parsed: None,
                status,
                fetched_at: Instant::now(),
            });
            return (None, status);
        }

        if !resp.status().is_success() {
            return self.fallback_cached_or("github_unavailable").await;
        }

        let Ok(releases) = resp.json::<Vec<GitHubReleaseItem>>().await else {
            return self.fallback_cached_or("github_unavailable").await;
        };

        let mut best: Option<ParsedSemver> = None;
        for rel in releases {
            if rel.draft {
                continue;
            }
            let tag = rel.tag_name.trim();
            if tag.is_empty() || tag.to_ascii_lowercase().starts_with("fw-") {
                continue;
            }
            let Some(parsed) = parse_semver(tag) else {
                continue;
            };
            let is_pre = rel.prerelease || parsed.pre_release.is_some();
            if !self.cfg.latest_include_prerelease && is_pre {
                continue;
            }
            if best
                .as_ref()
                .map(|b| compare_semver(&parsed, b) == Ordering::Greater)
                .unwrap_or(true)
            {
                best = Some(parsed);
            }
        }

        let status = if best.is_some() {
            "enforcing"
        } else {
            "github_unavailable"
        };
        let mut guard = self.cache.write().await;
        *guard = Some(CachedLatest {
            parsed: best.clone(),
            status,
            fetched_at: Instant::now(),
        });
        (best, status)
    }

    async fn fallback_cached_or(&self, fallback_status: &'static str) -> (Option<ParsedSemver>, &'static str) {
        let guard = self.cache.read().await;
        if let Some(ref c) = *guard {
            if c.parsed.is_some() {
                return (c.parsed.clone(), c.status);
            }
        }
        (None, fallback_status)
    }
}

pub fn parse_semver(raw: &str) -> Option<ParsedSemver> {
    let mut s = raw.trim();
    if s.is_empty() {
        return None;
    }
    let lower = s.to_ascii_lowercase();
    if lower.starts_with("app-v") {
        s = &s[5..];
    } else if lower.starts_with("app-") {
        s = &s[4..];
    } else if lower.starts_with('v') {
        s = &s[1..];
    }

    if let Some((before_plus, _)) = s.split_once('+') {
        s = before_plus;
    }

    let (num_part, pre_release) = if let Some((num, pre)) = s.split_once('-') {
        let trimmed = pre.trim();
        (
            num,
            if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            },
        )
    } else {
        (s, None)
    };

    let parts: Vec<&str> = num_part.split('.').collect();
    if parts.len() < 2 || parts.len() > 3 {
        return None;
    }
    let major: u64 = parts[0].parse().ok()?;
    let minor: u64 = parts[1].parse().ok()?;
    let patch: u64 = if parts.len() >= 3 {
        parts[2].parse().ok()?
    } else {
        0
    };

    let normalized = match &pre_release {
        Some(pre) => format!("{major}.{minor}.{patch}-{pre}"),
        None => format!("{major}.{minor}.{patch}"),
    };

    Some(ParsedSemver {
        major,
        minor,
        patch,
        pre_release,
        normalized,
    })
}

fn compare_pre_part(a: &str, b: &str) -> Ordering {
    let a_num = a.parse::<u64>();
    let b_num = b.parse::<u64>();
    match (a_num, b_num) {
        (Ok(x), Ok(y)) => x.cmp(&y),
        (Ok(_), Err(_)) => Ordering::Less,
        (Err(_), Ok(_)) => Ordering::Greater,
        (Err(_), Err(_)) => a.cmp(b),
    }
}

pub fn compare_semver(a: &ParsedSemver, b: &ParsedSemver) -> Ordering {
    match a.major.cmp(&b.major) {
        Ordering::Equal => {}
        ord => return ord,
    }
    match a.minor.cmp(&b.minor) {
        Ordering::Equal => {}
        ord => return ord,
    }
    match a.patch.cmp(&b.patch) {
        Ordering::Equal => {}
        ord => return ord,
    }
    match (&a.pre_release, &b.pre_release) {
        (None, None) => Ordering::Equal,
        (None, Some(_)) => Ordering::Greater,
        (Some(_), None) => Ordering::Less,
        (Some(ap), Some(bp)) => {
            let a_parts: Vec<&str> = ap.split('.').collect();
            let b_parts: Vec<&str> = bp.split('.').collect();
            let len = a_parts.len().max(b_parts.len());
            for i in 0..len {
                match (a_parts.get(i), b_parts.get(i)) {
                    (None, None) => return Ordering::Equal,
                    (None, Some(_)) => return Ordering::Less,
                    (Some(_), None) => return Ordering::Greater,
                    (Some(x), Some(y)) => {
                        let cmp = compare_pre_part(x, y);
                        if cmp != Ordering::Equal {
                            return cmp;
                        }
                    }
                }
            }
            Ordering::Equal
        }
    }
}

pub fn check_client_version(
    policy: &VersionPolicyState,
    client_raw: Option<&str>,
) -> Result<(), ClientVersionFailure> {
    if policy.status != "enforcing" {
        return Ok(());
    }
    let Some(req_str) = policy.required_version.as_deref() else {
        return Ok(());
    };
    let Some(required) = parse_semver(req_str) else {
        return Ok(());
    };

    let Some(client) = client_raw.and_then(parse_semver) else {
        let message = if policy.match_mode == VersionMatchMode::Exact {
            format!(
                "This server requires GHOST App v{}. Please update your app.",
                required.normalized
            )
        } else {
            format!(
                "This server requires GHOST App v{} or newer. Please update your app.",
                required.normalized
            )
        };
        return Err(ClientVersionFailure {
            message,
            required_version: required.normalized,
            match_mode: policy.match_mode.as_str(),
            allow_prerelease_clients: policy.allow_prerelease_clients,
        });
    };

    if policy.match_mode == VersionMatchMode::Exact {
        if compare_semver(&client, &required) != Ordering::Equal {
            return Err(ClientVersionFailure {
                message: format!(
                    "Server requires exact GHOST App v{} (you have v{}).",
                    required.normalized, client.normalized
                ),
                required_version: required.normalized,
                match_mode: policy.match_mode.as_str(),
                allow_prerelease_clients: policy.allow_prerelease_clients,
            });
        }
        return Ok(());
    }

    if !policy.allow_prerelease_clients && client.pre_release.is_some() {
        return Err(ClientVersionFailure {
            message: format!(
                "Beta/prerelease builds are disabled on this server. Install stable GHOST App v{} or newer.",
                required.normalized
            ),
            required_version: required.normalized,
            match_mode: policy.match_mode.as_str(),
            allow_prerelease_clients: policy.allow_prerelease_clients,
        });
    }

    if compare_semver(&client, &required) == Ordering::Less {
        return Err(ClientVersionFailure {
            message: format!(
                "GHOST App v{} is outdated. Update to v{} or newer.",
                client.normalized, required.normalized
            ),
            required_version: required.normalized,
            match_mode: policy.match_mode.as_str(),
            allow_prerelease_clients: policy.allow_prerelease_clients,
        });
    }

    Ok(())
}
