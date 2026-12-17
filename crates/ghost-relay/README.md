# GHOST Relay (Self-Hosted Server)

Zero-knowledge E2EE WebSocket relay, account/friend directory, and one-time guest room coordinator for **GHOST Link**.

- Never sees plaintext passwords (all typing payloads use ChaCha20-Poly1305 E2EE + sender-side HID encoding).
- Exposes HTTP + WebSocket API v1 matching `server/cloudflare-worker/`.
- Supports `rtc_signal` pass-through for WebRTC P2P signaling alongside encrypted WebSocket relay.

## Quick Start with Docker

```bash
cd crates/ghost-relay
docker compose up -d
```

The server listens on `http://0.0.0.0:8080` and persists SQLite data in the `ghost_relay_data` volume (`/data/ghost-relay.db`).

Place it behind your reverse proxy (Caddy, Nginx, Traefik, or Cloudflare Tunnel) with TLS (`https://relay.your-company.com`) and enter that URL in the GHOST mobile app under **GHOST Link → Server**.

## Run Natively with Cargo

```bash
cd crates/ghost-relay
GHOST_RELAY_BIND=127.0.0.1:8080 GHOST_RELAY_DB=./ghost-relay.db cargo run --release
```
