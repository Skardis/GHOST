pub mod auth;
pub mod db;
pub mod handlers;
pub mod models;
pub mod ws;

use axum::{
    routing::{delete, get, patch, post},
    Router,
};
use tower_http::cors::{Any, CorsLayer};

use crate::db::Database;
use crate::handlers::{
    accept_friend_request, create_friend_session, create_room, delete_friend, health, join_room,
    list_friends, login, logout, me, register, respond_session, revoke_session,
    send_friend_request, update_friend_permissions, ws_inbox, ws_session, AppState,
};
use crate::ws::HubState;

pub fn build_router(state: AppState) -> Router {
    let cors = CorsLayer::new()
        .allow_origin(Any)
        .allow_methods(Any)
        .allow_headers(Any);

    Router::new()
        .route("/api/v1/health", get(health))
        .route("/api/v1/auth/register", post(register))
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
        .route("/api/v1/sessions/{id}/respond", post(respond_session))
        .route("/api/v1/sessions/{id}/revoke", post(revoke_session))
        .route("/api/v1/rooms", post(create_room))
        .route("/api/v1/rooms/{code}/join", post(join_room))
        .route("/ws/inbox", get(ws_inbox))
        .route("/ws/session/{id}", get(ws_session))
        .with_state(state)
        .layer(cors)
}

pub fn init_state(db_path: &str) -> Result<AppState, rusqlite::Error> {
    let db = Database::open(db_path)?;
    let hub = HubState::default();
    Ok(AppState { db, hub })
}
