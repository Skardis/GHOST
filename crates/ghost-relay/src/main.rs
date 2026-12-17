use ghost_relay::{build_router, init_state};
use tokio::net::TcpListener;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")),
        )
        .init();

    let bind = std::env::var("GHOST_RELAY_BIND").unwrap_or_else(|_| "0.0.0.0:8080".to_string());
    let db_path =
        std::env::var("GHOST_RELAY_DB").unwrap_or_else(|_| "./ghost-relay.db".to_string());

    let state = init_state(&db_path).expect("Failed to open SQLite database");
    let app = build_router(state);

    let listener = TcpListener::bind(&bind)
        .await
        .expect("Failed to bind relay TCP listener");
    tracing::info!("GHOST Relay listening on http://{bind} (db: {db_path})");

    axum::serve(listener, app)
        .await
        .expect("Relay HTTP server exited");
}
