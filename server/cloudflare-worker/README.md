# GHOST Relay (Cloudflare Workers + Durable Objects + D1)

Free-tier Cloudflare deployment for **GHOST Link** implementing the exact same HTTP + WebSocket API v1 as `crates/ghost-relay`.

## Deploy in 3 Steps (Free Plan Compatible)

1. Install dependencies & log into Cloudflare:
   ```bash
   cd server/cloudflare-worker
   npm install
   npx wrangler login
   ```
2. Create the D1 database and apply `schema.sql`:
   ```bash
   npx wrangler d1 create ghost-relay-db
   # Copy the printed database_id into wrangler.toml, then run:
   npx wrangler d1 execute ghost-relay-db --remote --file=./schema.sql
   ```
3. Deploy the Worker + Durable Objects:
   ```bash
   npm run deploy
   ```

Copy the printed `https://ghost-relay.<your-subdomain>.workers.dev` URL into the GHOST mobile app under **GHOST Link → Server**.
