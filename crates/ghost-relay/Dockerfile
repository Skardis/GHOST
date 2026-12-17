FROM rust:1.85-bookworm AS builder
WORKDIR /app

COPY Cargo.toml Cargo.lock* ./
COPY src ./src
RUN cargo build --release

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=builder /app/target/release/ghost-relay /usr/local/bin/ghost-relay

ENV GHOST_RELAY_BIND=0.0.0.0:8080
ENV GHOST_RELAY_DB=/data/ghost-relay.db
ENV RUST_LOG=info

VOLUME ["/data"]
EXPOSE 8080

CMD ["ghost-relay"]
