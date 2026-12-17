pub mod auth;
pub mod db;
pub mod handlers;
pub mod models;
pub mod version;
pub mod ws;

use axum::{
    extract::{DefaultBodyLimit, Request, State},
    http::{HeaderValue, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{delete, get, patch, post},
    Json, Router,
};
use serde_json::json;
use tower_http::cors::{Any, CorsLayer};

use crate::db::Database;
use crate::handlers::{
    accept_friend_request, create_friend_session, create_room, delete_friend, health,
    invite_friend_session, join_room, list_friends, login, logout, me, register, resend_code,
    respond_session, revoke_session, send_friend_request, update_friend_permissions, verify_email,
    ws_inbox, ws_session, AppState, RateLimiter,
};
use crate::version::{check_client_version, VersionConfig, VersionPolicyService};
use crate::ws::HubState;

async fn add_security_headers(req: Request, next: Next) -> Response {
    let mut resp = next.run(req).await;
    let headers = resp.headers_mut();
    headers.insert("x-content-type-options", HeaderValue::from_static("nosniff"));
    headers.insert("cache-control", HeaderValue::from_static("no-store"));
    headers.insert("x-robots-tag", HeaderValue::from_static("noindex, nofollow"));
    resp
}

fn extract_query_param(query: &str, key: &str) -> Option<String> {
    for pair in query.split('&') {
        if let Some((k, v)) = pair.split_once('=') {
            if k == key && !v.is_empty() {
                return Some(v.to_string());
            }
        }
    }
    None
}

async fn check_version_middleware(
    State(state): State<AppState>,
    req: Request,
    next: Next,
) -> Response {
    let path = req.uri().path();
    let enforce = (path.starts_with("/api/v1/") && path != "/api/v1/health")
        || path == "/ws/inbox";
    if !enforce {
        return next.run(req).await;
    }

    let client_ver = req
        .headers()
        .get("x-ghost-app-version")
        .and_then(|v| v.to_str().ok())
        .map(str::to_string)
        .or_else(|| req.uri().query().and_then(|q| extract_query_param(q, "v")));

    let policy = state.version_policy.resolve().await;
    if let Err(fail) = check_client_version(&policy, client_ver.as_deref()) {
        return (
            StatusCode::UPGRADE_REQUIRED,
            Json(json!({
                "error": "APP_UPDATE_REQUIRED",
                "message": fail.message,
                "requiredVersion": fail.required_version,
                "match": fail.match_mode,
                "allowPrereleaseClients": fail.allow_prerelease_clients,
            })),
        )
            .into_response();
    }

    next.run(req).await
}

pub fn build_router(state: AppState) -> Router {
    let cors = CorsLayer::new()
        .allow_origin(Any)
        .allow_methods(Any)
        .allow_headers(Any);

    let middleware_state = state.clone();
    Router::new()
        .route("/api/v1/health", get(health))
        .route("/api/v1/auth/register", post(register))
        .route("/api/v1/auth/verify-email", post(verify_email))
        .route("/api/v1/auth/resend-code", post(resend_code))
        .route("/api/v1/auth/login", post(login))
        .route("/api/v1/auth/me", get(me))
        .route("/api/v1/auth/logout", post(logout))
        .route("/api/v1/friends", get(list_friends))
        .route("/api/v1/friends/request", post(send_friend_request))
        .route("/api/v1/friends/{id}/accept", post(accept_friend_request))
        .route("/api/v1/friends/{id}", delete(delete_friend))
        .route(
            "/api/v1/friends/{id}/permissions",
            patch(update_friend_permissions),
        )
        .route("/api/v1/sessions/friend", post(create_friend_session))
        .route("/api/v1/sessions/invite", post(invite_friend_session))
        .route("/api/v1/sessions/{id}/respond", post(respond_session))
        .route("/api/v1/sessions/{id}/revoke", post(revoke_session))
        .route("/api/v1/rooms", post(create_room))
        .route("/api/v1/rooms/{code}/join", post(join_room))
        .route("/ws/inbox", get(ws_inbox))
        .route("/ws/session/{id}", get(ws_session))
        .with_state(state)
        .layer(middleware::from_fn_with_state(
            middleware_state,
            check_version_middleware,
        ))
        .layer(DefaultBodyLimit::max(16 * 1024))
        .layer(middleware::from_fn(add_security_headers))
        .layer(cors)
}

pub fn init_state(db_path: &str) -> Result<AppState, rusqlite::Error> {
    let access_key = std::env::var("GHOST_ACCESS_KEY")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let allow_registration = std::env::var("GHOST_ALLOW_REGISTRATION")
        .map(|s| s.trim().to_ascii_lowercase() != "false")
        .unwrap_or(true);
    init_state_with_version_config(
        db_path,
        access_key,
        allow_registration,
        VersionConfig::from_env(),
    )
}

pub fn init_state_with_config(
    db_path: &str,
    access_key: Option<String>,
    allow_registration: bool,
) -> Result<AppState, rusqlite::Error> {
    init_state_with_version_config(db_path, access_key, allow_registration, VersionConfig::default())
}

pub fn init_state_with_version_config(
    db_path: &str,
    access_key: Option<String>,
    allow_registration: bool,
    version_cfg: VersionConfig,
) -> Result<AppState, rusqlite::Error> {
    let db = Database::open(db_path)?;
    let hub = HubState::default();
    let resend_api_key = std::env::var("RESEND_API_KEY")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let email_from = std::env::var("GHOST_EMAIL_FROM")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "GHOST Link <noreply@martinskarda.cz>".to_string());
    Ok(AppState {
        db,
        hub,
        access_key,
        allow_registration,
        rate_limiter: RateLimiter::default(),
        resend_api_key,
        email_from,
        version_policy: VersionPolicyService::new(version_cfg),
    })
}
