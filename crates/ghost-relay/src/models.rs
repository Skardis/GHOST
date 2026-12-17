use serde::{Deserialize, Serialize};

use crate::version::VersionPolicyState;

pub const ALLOWED_SCOPES: &[&str] = &["type"];
pub const MAX_WS_TEXT_BYTES: usize = 65536;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UserDto {
    pub id: String,
    pub name: String,
    pub email: String,
    pub public_key: String,
    pub created_at: i64,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RegisterReq {
    pub name: String,
    pub email: String,
    pub password: String,
    pub public_key: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LoginReq {
    pub email: String,
    pub password: String,
    #[serde(default)]
    pub public_key: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AuthResp {
    pub token: String,
    pub user: UserDto,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MeResp {
    pub user: UserDto,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FriendDto {
    pub friendship_id: String,
    pub user_id: String,
    pub name: String,
    pub email: String,
    pub public_key: String,
    pub i_allow_them: bool,
    pub my_scopes_for_them: Vec<String>,
    pub they_allow_me: bool,
    pub their_scopes_for_me: Vec<String>,
    pub online: bool,
    pub hosting: bool,
    pub hosting_dongle_name: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FriendRequestItemDto {
    pub friendship_id: String,
    pub user_id: String,
    pub name: String,
    pub email: String,
    pub public_key: String,
    pub created_at: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PendingInviteDto {
    pub session_id: String,
    pub host_user_id: String,
    pub host_name: String,
    pub host_email: String,
    pub host_public_key: String,
    pub dongle_name: String,
    pub scopes: Vec<String>,
    pub expires_at: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PendingSessionRequestDto {
    pub session_id: String,
    pub client_name: String,
    pub client_email: Option<String>,
    pub client_public_key: String,
    pub scopes: Vec<String>,
    pub expires_at: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FriendsListResp {
    pub friends: Vec<FriendDto>,
    pub incoming_requests: Vec<FriendRequestItemDto>,
    pub outgoing_requests: Vec<FriendRequestItemDto>,
    pub pending_invites: Vec<PendingInviteDto>,
    pub pending_session_requests: Vec<PendingSessionRequestDto>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FriendRequestReq {
    pub email: String,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FriendRequestResp {
    pub friendship_id: String,
    pub status: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdatePermissionsReq {
    pub always_allow: bool,
    #[serde(default)]
    pub scopes: Option<Vec<String>>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdatePermissionsResp {
    pub ok: bool,
    pub always_allow: bool,
    pub scopes: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateFriendSessionReq {
    pub host_user_id: String,
    #[serde(default)]
    pub scopes: Option<Vec<String>>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateFriendSessionResp {
    pub session_id: String,
    pub status: String,
    pub auto_approved: bool,
    pub client_token: String,
    pub host_name: String,
    pub host_public_key: String,
    pub scopes: Vec<String>,
    pub expires_at: i64,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RespondSessionReq {
    pub approve: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RespondSessionResp {
    pub ok: bool,
    pub status: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateRoomReq {
    pub host_name: String,
    pub host_public_key: String,
    #[serde(default)]
    pub scopes: Option<Vec<String>>,
    #[serde(default)]
    pub ttl_seconds: Option<i64>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateRoomResp {
    pub room_code: String,
    pub session_id: String,
    pub host_token: String,
    pub expires_at: i64,
    pub scopes: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JoinRoomReq {
    pub guest_name: String,
    pub guest_public_key: String,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct JoinRoomResp {
    pub session_id: String,
    pub guest_token: String,
    pub host_name: String,
    pub host_public_key: String,
    pub scopes: Vec<String>,
    pub expires_at: i64,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VerifyEmailReq {
    pub email: String,
    pub code: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ResendCodeReq {
    pub email: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct InviteFriendSessionReq {
    pub client_user_id: String,
    #[serde(default)]
    pub dongle_name: Option<String>,
    #[serde(default)]
    pub scopes: Option<Vec<String>>,
    #[serde(default)]
    pub ttl_seconds: Option<i64>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InviteFriendSessionResp {
    pub session_id: String,
    pub status: String,
    pub host_token: String,
    pub client_name: String,
    pub client_public_key: String,
    pub scopes: Vec<String>,
    pub expires_at: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HealthResp {
    pub ok: bool,
    pub server: &'static str,
    pub version: &'static str,
    pub p2p_signaling: bool,
    pub access_key_required: bool,
    pub registration_open: bool,
    pub email_verification_required: bool,
    pub min_app_version: Option<String>,
    pub version_policy: VersionPolicyState,
}
