use axum::{
    extract::{Path, Query, State, WebSocketUpgrade},
    http::{HeaderMap, StatusCode},
    response::IntoResponse,
    Json,
};
use serde::Deserialize;
use serde_json::json;
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use crate::auth::{
    constant_time_equal_str, generate_otp6, hash_email_otp, hash_password, normalize_email,
    normalize_room_code, now_unix, sanitize_scopes, send_verification_email_resend,
    validate_ed25519_pub, verify_password,
};
use crate::db::Database;
use crate::models::{
    AuthResp, CreateFriendSessionReq, CreateFriendSessionResp, CreateRoomReq, CreateRoomResp,
    FriendDto, FriendRequestReq, FriendRequestResp, FriendsListResp, HealthResp,
    InviteFriendSessionReq, InviteFriendSessionResp, JoinRoomReq, JoinRoomResp, LoginReq, MeResp,
    PendingInviteDto, RegisterReq, ResendCodeReq, RespondSessionReq, RespondSessionResp,
    UpdatePermissionsReq, UpdatePermissionsResp, UserDto, VerifyEmailReq,
};
use crate::version::VersionPolicyService;
use crate::ws::HubState;

#[derive(Clone, Default)]
pub struct RateLimiter {
    buckets: Arc<Mutex<HashMap<String, (u32, i64)>>>,
}

impl RateLimiter {
    pub fn check(&self, bucket: &str, ip: &str, max_hits: u32, window_secs: i64) -> Option<i64> {
        let now = now_unix();
        let key = format!("{bucket}:{ip}");
        let mut guard = self.buckets.lock().ok()?;
        let entry = guard.entry(key).or_insert((0, now + window_secs));
        if entry.1 <= now {
            *entry = (1, now + window_secs);
            return None;
        }
        if entry.0 >= max_hits {
            return Some((entry.1 - now).max(1));
        }
        entry.0 += 1;
        None
    }
}

#[derive(Clone)]
pub struct AppState {
    pub db: Database,
    pub hub: HubState,
    pub access_key: Option<String>,
    pub allow_registration: bool,
    pub rate_limiter: RateLimiter,
    pub resend_api_key: Option<String>,
    pub email_from: String,
    pub version_policy: VersionPolicyService,
}

pub type ApiError = (StatusCode, Json<serde_json::Value>);

fn err(status: StatusCode, code: &str, message: &str) -> ApiError {
    (
        status,
        Json(json!({
            "error": code,
            "message": message,
        })),
    )
}

fn client_ip(headers: &HeaderMap) -> String {
    if let Some(ip) = headers.get("cf-connecting-ip").and_then(|v| v.to_str().ok()) {
        let t = ip.trim();
        if !t.is_empty() {
            return t.to_string();
        }
    }
    if let Some(xff) = headers.get("x-forwarded-for").and_then(|v| v.to_str().ok()) {
        if let Some(first) = xff.split(',').next().map(str::trim) {
            if !first.is_empty() {
                return first.to_string();
            }
        }
    }
    "local".to_string()
}

fn require_access_key(state: &AppState, headers: &HeaderMap) -> Result<(), ApiError> {
    let Some(expected) = state.access_key.as_deref() else {
        return Ok(());
    };
    let supplied = headers
        .get("x-ghost-key")
        .and_then(|v| v.to_str().ok())
        .map(str::trim)
        .unwrap_or("");
    if supplied.is_empty() || !constant_time_equal_str(supplied, expected) {
        return Err(err(
            StatusCode::FORBIDDEN,
            "ACCESS_KEY_REQUIRED",
            "Valid X-Ghost-Key server access key required",
        ));
    }
    Ok(())
}

fn enforce_rate_limit(
    state: &AppState,
    headers: &HeaderMap,
    bucket: &str,
    max_hits: u32,
    window_secs: i64,
) -> Result<(), ApiError> {
    let ip = client_ip(headers);
    if let Some(_retry_after) = state.rate_limiter.check(bucket, &ip, max_hits, window_secs) {
        return Err(err(
            StatusCode::TOO_MANY_REQUESTS,
            "RATE_LIMITED",
            "Too many requests, try again shortly",
        ));
    }
    Ok(())
}

fn extract_bearer(headers: &HeaderMap) -> Option<String> {
    let val = headers.get("authorization")?.to_str().ok()?;
    let token = val.strip_prefix("Bearer ").or_else(|| val.strip_prefix("bearer "))?;
    let trimmed = token.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_string())
    }
}

fn extract_session_or_bearer(headers: &HeaderMap) -> Option<String> {
    if let Some(val) = headers.get("x-session-token").and_then(|v| v.to_str().ok()) {
        let trimmed = val.trim();
        if !trimmed.is_empty() {
            return Some(trimmed.to_string());
        }
    }
    extract_bearer(headers)
}

fn require_user(state: &AppState, headers: &HeaderMap) -> Result<(UserDto, String), ApiError> {
    let Some(token) = extract_bearer(headers) else {
        return Err(err(
            StatusCode::UNAUTHORIZED,
            "UNAUTHORIZED",
            "Missing Bearer token",
        ));
    };
    let user = state
        .db
        .authenticate_token(&token)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?
        .ok_or_else(|| err(StatusCode::UNAUTHORIZED, "UNAUTHORIZED", "Invalid or expired token"))?;
    Ok((user, token))
}

pub async fn health(State(state): State<AppState>) -> Json<HealthResp> {
    let version_policy = state.version_policy.resolve().await;
    Json(HealthResp {
        ok: true,
        server: "ghost-relay-rust",
        version: env!("CARGO_PKG_VERSION"),
        p2p_signaling: true,
        access_key_required: state.access_key.is_some(),
        registration_open: state.allow_registration,
        email_verification_required: state.resend_api_key.is_some(),
        min_app_version: version_policy.required_version.clone(),
        version_policy,
    })
}

pub async fn register(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<RegisterReq>,
) -> Result<(StatusCode, Json<serde_json::Value>), ApiError> {
    if !state.allow_registration {
        return Err(err(
            StatusCode::FORBIDDEN,
            "REGISTRATION_DISABLED",
            "Public registration is disabled on this server",
        ));
    }
    require_access_key(&state, &headers)?;
    enforce_rate_limit(&state, &headers, "register", 5, 600)?;
    let name = req.name.trim().to_string();
    if name.is_empty() || name.len() > 64 {
        return Err(err(StatusCode::BAD_REQUEST, "INVALID_NAME", "Name must be 1..64 characters"));
    }
    let Some(email) = normalize_email(&req.email) else {
        return Err(err(StatusCode::BAD_REQUEST, "INVALID_EMAIL", "Invalid email address"));
    };
    if req.password.len() < 8 || req.password.len() > 256 {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_PASSWORD",
            "Password must be at least 8 characters",
        ));
    }
    let Some(pub_key) = validate_ed25519_pub(&req.public_key) else {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_PUBLIC_KEY",
            "Expected base64url 32-byte Ed25519 public key",
        ));
    };
    let pw_hash = hash_password(&req.password)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "HASH_ERROR", &e))?;

    if let Some(ref resend_key) = state.resend_api_key {
        let code = generate_otp6();
        let code_hash = hash_email_otp(&email, &code);
        match state.db.upsert_unverified_user_and_otp(
            &name,
            &email,
            &pw_hash,
            &pub_key,
            &code_hash,
            900,
        ) {
            Ok(()) => {}
            Err(c) if c == "EMAIL_EXISTS" => {
                return Err(err(
                    StatusCode::CONFLICT,
                    "EMAIL_EXISTS",
                    "An account with this email already exists",
                ))
            }
            Err(e) => return Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
        }
        send_verification_email_resend(resend_key, &state.email_from, &email, &name, &code)
            .await
            .map_err(|e| err(StatusCode::BAD_GATEWAY, "EMAIL_ERROR", &e))?;

        return Ok((
            StatusCode::ACCEPTED,
            Json(json!({
                "verificationRequired": true,
                "email": email,
                "expiresInSeconds": 900,
            })),
        ));
    }

    match state.db.create_user(&name, &email, &pw_hash, &pub_key) {
        Ok((user, token)) => Ok((
            StatusCode::CREATED,
            Json(json!({
                "verificationRequired": false,
                "token": token,
                "user": user,
            })),
        )),
        Err(code) if code == "EMAIL_EXISTS" => Err(err(
            StatusCode::CONFLICT,
            "EMAIL_EXISTS",
            "An account with this email already exists",
        )),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn verify_email(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<VerifyEmailReq>,
) -> Result<Json<AuthResp>, ApiError> {
    enforce_rate_limit(&state, &headers, "verify_email", 10, 300)?;
    let Some(email) = normalize_email(&req.email) else {
        return Err(err(StatusCode::BAD_REQUEST, "INVALID_EMAIL", "Invalid email address"));
    };
    let code = req.code.trim();
    if code.len() != 6 || !code.bytes().all(|b| b.is_ascii_digit()) {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_CODE",
            "Enter the 6-digit verification code",
        ));
    }
    let code_hash = hash_email_otp(&email, code);
    match state.db.verify_email_otp(&email, &code_hash) {
        Ok((user, token)) => Ok(Json(AuthResp { token, user })),
        Err(c) if c == "OTP_NOT_FOUND" => Err(err(
            StatusCode::NOT_FOUND,
            "OTP_NOT_FOUND",
            "No active verification code for this email",
        )),
        Err(c) if c == "OTP_EXPIRED" => Err(err(
            StatusCode::GONE,
            "OTP_EXPIRED",
            "Verification code expired — request a new one",
        )),
        Err(c) if c == "OTP_TOO_MANY_ATTEMPTS" => Err(err(
            StatusCode::TOO_MANY_REQUESTS,
            "OTP_TOO_MANY_ATTEMPTS",
            "Too many wrong attempts — request a new code",
        )),
        Err(c) if c == "INVALID_OTP" => Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_OTP",
            "Incorrect verification code",
        )),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn resend_code(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<ResendCodeReq>,
) -> Result<Json<serde_json::Value>, ApiError> {
    enforce_rate_limit(&state, &headers, "resend_code", 4, 600)?;
    let Some(email) = normalize_email(&req.email) else {
        return Err(err(StatusCode::BAD_REQUEST, "INVALID_EMAIL", "Invalid email address"));
    };
    let Some(ref resend_key) = state.resend_api_key else {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "VERIFICATION_NOT_ENABLED",
            "Email verification is not enabled",
        ));
    };
    let code = generate_otp6();
    let code_hash = hash_email_otp(&email, &code);
    let name = match state.db.prepare_otp_resend(&email, &code_hash, 900) {
        Ok(name) => name,
        Err(c) if c == "USER_NOT_FOUND" => {
            return Err(err(StatusCode::NOT_FOUND, "USER_NOT_FOUND", "Account not found"))
        }
        Err(c) if c == "ALREADY_VERIFIED" => {
            return Err(err(
                StatusCode::BAD_REQUEST,
                "ALREADY_VERIFIED",
                "Email is already verified",
            ))
        }
        Err(c) if c == "COOLDOWN" => {
            return Err(err(
                StatusCode::TOO_MANY_REQUESTS,
                "COOLDOWN",
                "Wait 45 seconds before requesting another code",
            ))
        }
        Err(e) => return Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    };

    send_verification_email_resend(resend_key, &state.email_from, &email, &name, &code)
        .await
        .map_err(|e| err(StatusCode::BAD_GATEWAY, "EMAIL_ERROR", &e))?;

    Ok(Json(json!({ "ok": true, "expiresInSeconds": 900 })))
}

pub async fn login(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<LoginReq>,
) -> Result<Json<AuthResp>, ApiError> {
    enforce_rate_limit(&state, &headers, "login", 12, 300)?;
    let Some(email) = normalize_email(&req.email) else {
        return Err(err(
            StatusCode::UNAUTHORIZED,
            "INVALID_CREDENTIALS",
            "Invalid email or password",
        ));
    };
    let found = state
        .db
        .find_user_by_email(&email)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?
        .ok_or_else(|| {
            err(
                StatusCode::UNAUTHORIZED,
                "INVALID_CREDENTIALS",
                "Invalid email or password",
            )
        })?;

    if !verify_password(&req.password, &found.password_hash) {
        return Err(err(
            StatusCode::UNAUTHORIZED,
            "INVALID_CREDENTIALS",
            "Invalid email or password",
        ));
    }
    if !found.email_verified {
        return Err(err(
            StatusCode::FORBIDDEN,
            "EMAIL_NOT_VERIFIED",
            "Please verify your email address with the 6-digit code first",
        ));
    }

    let updated_pk = match req.public_key {
        Some(ref pk) if !pk.trim().is_empty() => Some(
            validate_ed25519_pub(pk).ok_or_else(|| {
                err(
                    StatusCode::BAD_REQUEST,
                    "INVALID_PUBLIC_KEY",
                    "Invalid Ed25519 public key",
                )
            })?,
        ),
        _ => None,
    };

    let (user, token) = state
        .db
        .issue_auth_token(&found.user.id, updated_pk.as_deref())
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?;

    Ok(Json(AuthResp { token, user }))
}

pub async fn me(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<MeResp>, ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    Ok(Json(MeResp { user }))
}

pub async fn logout(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<serde_json::Value>, ApiError> {
    let (_, token) = require_user(&state, &headers)?;
    state
        .db
        .revoke_auth_token(&token)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?;
    Ok(Json(json!({ "ok": true })))
}

pub async fn list_friends(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Json<FriendsListResp>, ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    let (rows, incoming, outgoing) = state
        .db
        .list_friends(&user.id)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?;

    let friends = rows
        .into_iter()
        .map(|row| {
            let presence = state.hub.presence_for(&row.peer.id);
            FriendDto {
                friendship_id: row.friendship_id,
                user_id: row.peer.id,
                name: row.peer.name,
                email: row.peer.email,
                public_key: row.peer.public_key,
                i_allow_them: row.i_allow_them,
                my_scopes_for_them: row.my_scopes_for_them,
                they_allow_me: row.they_allow_me,
                their_scopes_for_me: row.their_scopes_for_me,
                online: presence.online,
                hosting: presence.hosting,
                hosting_dongle_name: presence.hosting_dongle_name,
            }
        })
        .collect();

    let invite_rows = state
        .db
        .list_pending_friend_invites(&user.id)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?;
    let pending_invites = invite_rows
        .into_iter()
        .map(
            |(
                session_id,
                host_user_id,
                host_name,
                host_email,
                host_public_key,
                scopes,
                expires_at,
            )| {
                let dongle_name = state
                    .hub
                    .presence_for(&host_user_id)
                    .hosting_dongle_name
                    .unwrap_or_else(|| "GHOST Dongle".to_string());
                PendingInviteDto {
                    session_id,
                    host_user_id,
                    host_name,
                    host_email,
                    host_public_key,
                    dongle_name,
                    scopes,
                    expires_at,
                }
            },
        )
        .collect();
    let pending_session_requests = state
        .db
        .list_pending_session_requests(&user.id)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?;

    Ok(Json(FriendsListResp {
        friends,
        incoming_requests: incoming,
        outgoing_requests: outgoing,
        pending_invites,
        pending_session_requests,
    }))
}

pub async fn send_friend_request(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<FriendRequestReq>,
) -> Result<(StatusCode, Json<FriendRequestResp>), ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    let Some(email) = normalize_email(&req.email) else {
        return Err(err(StatusCode::BAD_REQUEST, "INVALID_EMAIL", "Invalid email address"));
    };

    match state.db.send_friend_request(&user.id, &email) {
        Ok((fid, status, target_id)) => {
            state
                .hub
                .notify_user(&target_id, json!({ "t": "friend_update" }));
            Ok((
                StatusCode::CREATED,
                Json(FriendRequestResp {
                    friendship_id: fid,
                    status,
                }),
            ))
        }
        Err(c) if c == "USER_NOT_FOUND" => {
            Err(err(StatusCode::NOT_FOUND, "USER_NOT_FOUND", "No user found with that email"))
        }
        Err(c) if c == "SELF_FRIEND" => Err(err(
            StatusCode::BAD_REQUEST,
            "SELF_FRIEND",
            "Cannot add yourself as a friend",
        )),
        Err(c) if c == "ALREADY_FRIENDS" => Err(err(
            StatusCode::CONFLICT,
            "ALREADY_FRIENDS",
            "Already connected as friends",
        )),
        Err(c) if c == "REQUEST_EXISTS" => Err(err(
            StatusCode::CONFLICT,
            "REQUEST_EXISTS",
            "Friend request already pending",
        )),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn accept_friend_request(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<serde_json::Value>, ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    match state.db.accept_friend_request(&id, &user.id) {
        Ok(requester_id) => {
            state
                .hub
                .notify_user(&requester_id, json!({ "t": "friend_update" }));
            Ok(Json(json!({ "ok": true })))
        }
        Err(c) if c == "NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "NOT_FOUND", "Request not found")),
        Err(c) if c == "FORBIDDEN" => Err(err(
            StatusCode::FORBIDDEN,
            "FORBIDDEN",
            "Only the recipient can accept a friend request",
        )),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn delete_friend(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<serde_json::Value>, ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    match state.db.delete_friendship(&id, &user.id) {
        Ok(Some(other_id)) => {
            state
                .hub
                .notify_user(&other_id, json!({ "t": "friend_update" }));
            Ok(Json(json!({ "ok": true })))
        }
        Ok(None) => Ok(Json(json!({ "ok": true }))),
        Err(c) if c == "NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "NOT_FOUND", "Friendship not found")),
        Err(c) if c == "FORBIDDEN" => Err(err(StatusCode::FORBIDDEN, "FORBIDDEN", "Not allowed")),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn update_friend_permissions(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<UpdatePermissionsReq>,
) -> Result<Json<UpdatePermissionsResp>, ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    let scopes = sanitize_scopes(req.scopes);
    match state
        .db
        .update_friend_permissions(&id, &user.id, req.always_allow, &scopes)
    {
        Ok(other_id) => {
            state
                .hub
                .notify_user(&other_id, json!({ "t": "friend_update" }));
            Ok(Json(UpdatePermissionsResp {
                ok: true,
                always_allow: req.always_allow,
                scopes,
            }))
        }
        Err(c) if c == "NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "NOT_FOUND", "Friendship not found")),
        Err(c) if c == "NOT_ACCEPTED" => Err(err(
            StatusCode::BAD_REQUEST,
            "NOT_ACCEPTED",
            "Friend request has not been accepted yet",
        )),
        Err(c) if c == "FORBIDDEN" => Err(err(StatusCode::FORBIDDEN, "FORBIDDEN", "Not allowed")),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn create_friend_session(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<CreateFriendSessionReq>,
) -> Result<(StatusCode, Json<CreateFriendSessionResp>), ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    let scopes = sanitize_scopes(req.scopes);
    match state
        .db
        .create_friend_session(&user, &req.host_user_id, &scopes)
    {
        Ok((sess, client_token)) => {
            if sess.auto_approved {
                state.hub.notify_user(
                    &req.host_user_id,
                    json!({
                        "t": "session_auto_approved",
                        "sessionId": sess.id,
                        "clientUserId": user.id,
                        "clientName": user.name,
                        "clientEmail": user.email,
                        "clientPublicKey": user.public_key,
                        "scopes": sess.scopes,
                    }),
                );
            } else {
                state.hub.notify_user(
                    &req.host_user_id,
                    json!({
                        "t": "session_request",
                        "sessionId": sess.id,
                        "clientUserId": user.id,
                        "clientName": user.name,
                        "clientEmail": user.email,
                        "clientPublicKey": user.public_key,
                        "scopes": sess.scopes,
                    }),
                );
            }

            Ok((
                StatusCode::CREATED,
                Json(CreateFriendSessionResp {
                    session_id: sess.id,
                    status: sess.status,
                    auto_approved: sess.auto_approved,
                    client_token,
                    host_name: sess.host_name,
                    host_public_key: sess.host_public_key,
                    scopes: sess.scopes,
                    expires_at: sess.expires_at,
                }),
            ))
        }
        Err(c) if c == "HOST_NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "HOST_NOT_FOUND", "Target user not found")),
        Err(c) if c == "NOT_FRIENDS" => Err(err(
            StatusCode::FORBIDDEN,
            "NOT_FRIENDS",
            "You must be accepted friends to connect",
        )),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn invite_friend_session(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<InviteFriendSessionReq>,
) -> Result<(StatusCode, Json<InviteFriendSessionResp>), ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    let scopes = sanitize_scopes(req.scopes);
    let ttl = req.ttl_seconds.unwrap_or(900);
    let dongle_name = req
        .dongle_name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("GHOST Dongle")
        .to_string();

    match state
        .db
        .create_friend_invite_session(&user, req.client_user_id.trim(), &scopes, ttl)
    {
        Ok((sess, host_token)) => {
            if let Some(ref client_id) = sess.client_user_id {
                state.hub.notify_user(
                    client_id,
                    json!({
                        "t": "session_invite",
                        "sessionId": sess.id,
                        "hostUserId": user.id,
                        "hostName": user.name,
                        "hostEmail": user.email,
                        "hostPublicKey": user.public_key,
                        "dongleName": dongle_name,
                        "scopes": sess.scopes,
                        "expiresAt": sess.expires_at,
                    }),
                );
            }
            Ok((
                StatusCode::CREATED,
                Json(InviteFriendSessionResp {
                    session_id: sess.id,
                    status: sess.status,
                    host_token,
                    client_name: sess.client_name.unwrap_or_default(),
                    client_public_key: sess.client_public_key.unwrap_or_default(),
                    scopes: sess.scopes,
                    expires_at: sess.expires_at,
                }),
            ))
        }
        Err(c) if c == "CLIENT_NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "CLIENT_NOT_FOUND", "Friend not found")),
        Err(c) if c == "NOT_FRIENDS" => Err(err(
            StatusCode::FORBIDDEN,
            "NOT_FRIENDS",
            "You must be accepted friends to invite",
        )),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn respond_session(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(req): Json<RespondSessionReq>,
) -> Result<Json<RespondSessionResp>, ApiError> {
    let (user, _) = require_user(&state, &headers)?;
    match state.db.respond_friend_session(&id, &user.id, req.approve) {
        Ok(sess) => {
            if let Some(client_id) = sess.client_user_id.as_deref() {
                if req.approve {
                    state.hub.notify_user(
                        client_id,
                        json!({
                            "t": "session_approved",
                            "sessionId": sess.id,
                            "hostUserId": user.id,
                            "hostName": sess.host_name,
                            "hostPublicKey": sess.host_public_key,
                            "scopes": sess.scopes,
                        }),
                    );
                } else {
                    state.hub.notify_user(
                        client_id,
                        json!({
                            "t": "session_denied",
                            "sessionId": sess.id,
                        }),
                    );
                }
            }
            Ok(Json(RespondSessionResp {
                ok: true,
                status: sess.status,
            }))
        }
        Err(c) if c == "NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "NOT_FOUND", "Session not found")),
        Err(c) if c == "FORBIDDEN" => Err(err(StatusCode::FORBIDDEN, "FORBIDDEN", "Not the host")),
        Err(c) if c == "EXPIRED" => Err(err(StatusCode::GONE, "EXPIRED", "Session expired or revoked")),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn revoke_session(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> Result<Json<serde_json::Value>, ApiError> {
    let Some(token) = extract_session_or_bearer(&headers) else {
        return Err(err(
            StatusCode::UNAUTHORIZED,
            "UNAUTHORIZED",
            "Missing session or bearer token",
        ));
    };
    match state.db.revoke_session(&id, &token) {
        Ok(sess) => {
            let msg = json!({ "t": "session_revoked", "sessionId": sess.id });
            if let Some(uid) = sess.host_user_id.as_deref() {
                state.hub.notify_user(uid, msg.clone());
            }
            if let Some(uid) = sess.client_user_id.as_deref() {
                state.hub.notify_user(uid, msg.clone());
            }
            state.hub.close_room(&sess.id, msg);
            Ok(Json(json!({ "ok": true })))
        }
        Err(c) if c == "NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "NOT_FOUND", "Session not found")),
        Err(c) if c == "FORBIDDEN" => Err(err(StatusCode::FORBIDDEN, "FORBIDDEN", "Not allowed")),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

pub async fn create_room(
    State(state): State<AppState>,
    headers: HeaderMap,
    Json(req): Json<CreateRoomReq>,
) -> Result<(StatusCode, Json<CreateRoomResp>), ApiError> {
    require_access_key(&state, &headers)?;
    enforce_rate_limit(&state, &headers, "rooms_create", 10, 600)?;
    let host_name = req.host_name.trim();
    if host_name.is_empty() || host_name.len() > 64 {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_NAME",
            "hostName must be 1..64 characters",
        ));
    }
    let Some(pub_key) = validate_ed25519_pub(&req.host_public_key) else {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_PUBLIC_KEY",
            "Invalid Ed25519 hostPublicKey",
        ));
    };
    let scopes = sanitize_scopes(req.scopes);
    let ttl = req.ttl_seconds.unwrap_or(900);

    let (room_code, sess, host_token) = state
        .db
        .create_guest_room(host_name, &pub_key, &scopes, ttl)
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?;

    Ok((
        StatusCode::CREATED,
        Json(CreateRoomResp {
            room_code,
            session_id: sess.id,
            host_token,
            expires_at: sess.expires_at,
            scopes: sess.scopes,
        }),
    ))
}

pub async fn join_room(
    State(state): State<AppState>,
    headers: HeaderMap,
    Path(raw_code): Path<String>,
    Json(req): Json<JoinRoomReq>,
) -> Result<Json<JoinRoomResp>, ApiError> {
    enforce_rate_limit(&state, &headers, "rooms_join", 10, 300)?;
    let Some(code) = normalize_room_code(&raw_code) else {
        return Err(err(StatusCode::BAD_REQUEST, "INVALID_CODE", "Invalid 8-character room code"));
    };
    let guest_name = req.guest_name.trim();
    if guest_name.is_empty() || guest_name.len() > 64 {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_NAME",
            "guestName must be 1..64 characters",
        ));
    }
    let Some(guest_pk) = validate_ed25519_pub(&req.guest_public_key) else {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_PUBLIC_KEY",
            "Invalid Ed25519 guestPublicKey",
        ));
    };

    match state.db.join_guest_room(&code, guest_name, &guest_pk) {
        Ok((sess, guest_token)) => {
            state.hub.notify_session_peer(
                &sess.id,
                "host",
                json!({
                    "t": "guest_claimed",
                    "sessionId": sess.id,
                    "guestName": guest_name,
                    "guestPublicKey": guest_pk,
                }),
            );
            Ok(Json(JoinRoomResp {
                session_id: sess.id,
                guest_token,
                host_name: sess.host_name,
                host_public_key: sess.host_public_key,
                scopes: sess.scopes,
                expires_at: sess.expires_at,
            }))
        }
        Err(c) if c == "NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "ROOM_NOT_FOUND", "Room code not found")),
        Err(c) if c == "ALREADY_CLAIMED" => Err(err(
            StatusCode::CONFLICT,
            "ROOM_ALREADY_CLAIMED",
            "This one-time code has already been used",
        )),
        Err(c) if c == "EXPIRED" => Err(err(StatusCode::GONE, "ROOM_EXPIRED", "Room code has expired or was revoked")),
        Err(e) => Err(err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e)),
    }
}

#[derive(Deserialize)]
pub struct InboxWsQuery {
    pub token: String,
}

pub async fn ws_inbox(
    State(state): State<AppState>,
    Query(q): Query<InboxWsQuery>,
    ws: WebSocketUpgrade,
) -> Result<impl IntoResponse, ApiError> {
    let user = state
        .db
        .authenticate_token(q.token.trim())
        .map_err(|e| err(StatusCode::INTERNAL_SERVER_ERROR, "DB_ERROR", &e))?
        .ok_or_else(|| err(StatusCode::UNAUTHORIZED, "UNAUTHORIZED", "Invalid auth token"))?;

    let hub = state.hub.clone();
    let db = state.db.clone();
    Ok(ws.on_upgrade(move |socket| async move {
        hub.handle_inbox_ws(db, user.id, socket).await;
    }))
}

#[derive(Deserialize)]
pub struct SessionWsQuery {
    pub token: String,
    pub role: String,
}

pub async fn ws_session(
    State(state): State<AppState>,
    Path(session_id): Path<String>,
    Query(q): Query<SessionWsQuery>,
    ws: WebSocketUpgrade,
) -> Result<impl IntoResponse, ApiError> {
    let role = q.role.trim().to_ascii_lowercase();
    if role != "host" && role != "client" {
        return Err(err(
            StatusCode::BAD_REQUEST,
            "INVALID_ROLE",
            "role must be host or client",
        ));
    }
    match state
        .db
        .authorize_session_peer(&session_id, &role, q.token.trim())
    {
        Ok(_) => {
            let hub = state.hub.clone();
            Ok(ws.on_upgrade(move |socket| async move {
                hub.handle_session_ws(session_id, role, socket).await;
            }))
        }
        Err(c) if c == "NOT_FOUND" => Err(err(StatusCode::NOT_FOUND, "NOT_FOUND", "Session not found")),
        Err(c) if c == "EXPIRED" => Err(err(StatusCode::GONE, "EXPIRED", "Session expired or revoked")),
        Err(_) => Err(err(StatusCode::UNAUTHORIZED, "UNAUTHORIZED", "Invalid session token")),
    }
}
