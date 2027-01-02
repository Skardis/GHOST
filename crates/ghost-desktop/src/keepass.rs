use std::fs::File;
use std::path::Path;

use anyhow::{Context, Result};
use keepass::db::Group;
use keepass::{Database, DatabaseKey};

use crate::models::VaultLoginItem;

pub fn load_keepass_vault(
    path: &Path,
    password: &str,
    keyfile_path: Option<&Path>,
) -> Result<Vec<VaultLoginItem>> {
    let mut file = File::open(path).with_context(|| format!("Failed to open {}", path.display()))?;
    let mut key = DatabaseKey::new();
    if !password.is_empty() {
        key = key.with_password(password);
    }
    if let Some(kf_path) = keyfile_path {
        let mut kf =
            File::open(kf_path).with_context(|| format!("Failed to open keyfile {}", kf_path.display()))?;
        key = key.with_keyfile(&mut kf).context("Failed to read KeePass keyfile")?;
    }

    let db = Database::open(&mut file, key).context("Failed to unlock KeePass database")?;
    let mut items = Vec::new();
    collect_group(&db.root, &mut items);
    items.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
    Ok(items)
}

fn collect_group(group: &Group, out: &mut Vec<VaultLoginItem>) {
    let name_lower = group.name.to_lowercase();
    if name_lower == "recycle bin" || name_lower == "trash" {
        return;
    }
    for entry in &group.entries {
        let title = entry
            .get_title()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("Untitled")
            .to_string();
        let username = entry.get_username().unwrap_or_default().to_string();
        let password = entry.get_password().unwrap_or_default().to_string();
        let url = entry.get_url().unwrap_or_default().to_string();
        let uris = if url.is_empty() { Vec::new() } else { vec![url] };
        let totp = entry
            .get("otp")
            .or_else(|| entry.get("TOTP Seed"))
            .or_else(|| entry.get("totp"))
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);
        if username.is_empty() && password.is_empty() && totp.is_none() {
            continue;
        }
        out.push(VaultLoginItem {
            id: entry.uuid.to_string(),
            name: title,
            username,
            password,
            uris,
            totp,
        });
    }
    for child in &group.groups {
        collect_group(child, out);
    }
}
