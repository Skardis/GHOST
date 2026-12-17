# GHOST Link v1 Protocol Specification (E2EE Remote Access)

**GHOST Link** extends GHOST over the Internet using an **untrusted relay server** (either self-hosted Rust or Cloudflare Workers). The owner's phone acts as a temporary BLE-to-USB-HID bridge, allowing a verified friend, IT teammate, or one-time guest to type passwords or text onto the remote PC without seeing or storing credentials in transit or in host UI.

---

## 1. Security Model & Hard Boundaries

1. **Zero-Knowledge Relay:** All typing payloads, acknowledgments, and capability announcements are encrypted end-to-end with **ChaCha20-Poly1305** using keys derived from a signed ephemeral **X25519** exchange. The relay server only sees opaque ciphertexts, room/session IDs, and presence metadata.
2. **Pre-Encoded Blind-Type (RAM Minimization):**
   - The **sender** encodes text/passwords into binary USB HID `(modifier, keycode)` pairs (`Uint8List`) **before** encrypting.
   - The **host bridge phone** never parses or allocates a UTF-8 `String` of the secret, never renders it in UI, never copies it to the clipboard, and never writes it to disk.
   - Upon decrypting `TYPE_KEYSTROKES`, the host verifies the active session approval and `type` scope, forwards the binary HID keycodes directly over GHOST BLE E2EE to the ESP32-S3, and immediately zeroizes (`fillRange(0, len, 0)`) all temporary byte buffers in a `finally` block.
   - **Honest Threat Limit:** Any device whose OS kernel/root is actively compromised *at the exact millisecond of typing* can inspect process memory or USB HID traffic; GHOST Link eliminates disk/flash persistence, clipboard leaks, relay eavesdropping, host UI leaks, and post-session RAM forensics.
3. **Hard Capability Exclusion:**
   - **v1 Allowed Scopes:** `["type"]` (Blind-Type & Abort Typing).
   - **Never Exposed Remotely:** FIDO2 / Passkeys, BLE OTA Firmware Updates, Dongle Factory Reset, and USB Mass Storage Drive are strictly restricted to the local physically paired phone.

---

## 2. Cryptographic Handshake & Framing

### 2.1 Persistent Device Identity
- Each GHOST app generates an **Ed25519** identity keypair on first launch (32-byte seed stored in `FlutterSecureStorage` under `ghost_link_ed25519_seed`).
- `publicKey` is encoded as **32-byte unpadded Base64URL** (`base64url_nopad`).
- **Deterministic Friend Safety Number:**
  - Order the two 32-byte identity public keys lexicographically: `minPk`, `maxPk`.
  - `h = SHA-256("GHOST-LINK-ID-v1" || minPk || maxPk)`.
  - 6-digit SAS code: `u32_be(h[0..4]) % 1_000_000` (zero-padded).
  - 8-char hex fingerprint suffix: lowercase hex of `h[4..8]`.

### 2.2 Ephemeral Session Key Exchange (`e2ee_hello`)
Over `/ws/session/:sessionId`, both `host` and `client` exchange a JSON `e2ee_hello` envelope:
```json
{
  "t": "e2ee_hello",
  "role": "host",
  "idPub": "<base64url Ed25519 32B>",
  "ephPub": "<base64url X25519 32B>",
  "nonce": "<base64url 16B>",
  "sig": "<base64url Ed25519 64B>"
}
```
The Ed25519 signature `sig` signs the canonical domain-separated message:
```
"GHOST-LINK-HELLO-v1" || utf8(sessionId) || utf8(role) || ephPub(32B) || nonce(16B)
```
Receiver verification rules:
1. Verify `sig` under `idPub` (reject immediately on failure).
2. If an `expectedPeerPubKey` is known (from the friend record or pinned `ghost://link` invite link), require constant-time equality with `idPub`.
3. Compute `ecdh = X25519(myEphSk, peerEphPub)` (reject all-zero shared secrets).
4. Compute transcript hash:
   ```
   transcript = SHA-256(
     "GHOST-LINK-v1" ||
     utf8(sessionId) ||
     hostIdPub(32B)  ||
     clientIdPub(32B)||
     hostEphPub(32B) ||
     hostNonce(16B)  ||
     clientEphPub(32B)||
     clientNonce(16B)
   )
   ```
5. Derive directional 256-bit keys via **HKDF-SHA256**:
   ```
   okm = HKDF-SHA256(ikm = ecdh, salt = transcript, info = "GHOST-LINK-KEYS-v1", len = 64)
   c2hKey = okm[0..32]   // Client -> Host
   h2cKey = okm[32..64]  // Host -> Client
   ```
6. Compute live 6-digit **Session SAS**:
   ```
   sasHash = SHA-256("GHOST-LINK-SAS-v1" || transcript)
   sessionSas = (u32_be(sasHash[0..4]) % 1_000_000).padLeft(6, '0')
   ```

### 2.3 Encrypted Relay Frame (`e2ee_frame`)
```json
{
  "t": "e2ee_frame",
  "dir": 1,
  "counter": 1,
  "msgType": 1,
  "ct": "<base64url ciphertext + 16B Poly1305 tag>"
}
```
- **Direction byte:** `0x01` = Client → Host (`c2hKey`), `0x02` = Host → Client (`h2cKey`).
- **12-byte ChaCha20-Poly1305 Nonce:** `[dir, 0x00, 0x00, 0x00, counter_u64_le(8B)]`.
- **AAD:** `utf8(sessionId) || [msgType] || counter_u64_le(8B)`.
- **Anti-replay:** Receiver strictly enforces `counter > lastRxCounter`.

### 2.4 Decrypted Inner Opcodes (`msgType`)
| Opcode | Name | Direction | Payload |
| --- | --- | --- | --- |
| `0x01` | `TYPE_KEYSTROKES` | C → H | `[delayMs: u8] [count: u16le] [(modifier: u8, keycode: u8) * count]` (`count <= 512`) |
| `0x02` | `ABORT_TYPING` | C → H | Empty |
| `0x03` | `ACK` | H → C | `[reqCounter: u64le] [status: u8] [detailUtf8...]` (`0=ok, 1=no_dongle, 2=usb_not_ready, 3=busy, 4=denied, 5=error`) |
| `0x04` | `CAPABILITIES` | H → C | UTF-8 JSON `{ "v": 1, "scopes": ["type"], "dongleName": "...", "usbReady": true, "defaultLayout": "us" }` |
| `0x05` | `PING` | Either | Empty |
| `0x06` | `CLOSE` | Either | Optional UTF-8 reason |

Future extensions (Touchpad/Mouse, Special Keys) add new opcodes (`0x10+`) and capability flags without changing the server or E2EE framing layer.

---

## 3. Unified HTTP + WebSocket Relay API v1

Both `crates/ghost-relay` (Rust + SQLite) and `server/cloudflare-worker` (TypeScript + D1 + Durable Objects) implement the exact same API:

### HTTP Endpoints (`/api/v1/...`)
- `GET /api/v1/health` → `{ ok, server, version, p2pSignaling }`
- `POST /api/v1/auth/register` `{ name, email, password, publicKey }` → `201` `{ token, user }`
- `POST /api/v1/auth/login` `{ email, password, publicKey? }` → `200` `{ token, user }`
- `GET /api/v1/auth/me` (Bearer) → `{ user }`
- `POST /api/v1/auth/logout` (Bearer) → `{ ok: true }`
- `GET /api/v1/friends` (Bearer) → `{ friends: [...], incomingRequests: [...], outgoingRequests: [...] }`
- `POST /api/v1/friends/request` (Bearer) `{ email }` → `201` `{ friendshipId, status }`
- `POST /api/v1/friends/:id/accept` (Bearer) → `{ ok: true }`
- `DELETE /api/v1/friends/:id` (Bearer) → `{ ok: true }`
- `PATCH /api/v1/friends/:id/permissions` (Bearer) `{ alwaysAllow, scopes }` → `{ ok: true, alwaysAllow, scopes }`
- `POST /api/v1/sessions/friend` (Bearer) `{ hostUserId, scopes }` → `201` `{ sessionId, status, autoApproved, clientToken?, hostToken?, hostName, hostPublicKey, scopes, expiresAt }`
- `POST /api/v1/sessions/:id/respond` (Bearer) `{ approve }` → `{ ok: true, status }`
- `POST /api/v1/sessions/:id/revoke` (Bearer OR `X-Session-Token`) → `{ ok: true }`
- `POST /api/v1/rooms` (no auth) `{ hostName, hostPublicKey, scopes?, ttlSeconds? }` → `201` `{ roomCode, sessionId, hostToken, expiresAt, scopes }`
- `POST /api/v1/rooms/:code/join` (no auth) `{ guestName, guestPublicKey }` → `200` `{ sessionId, guestToken, hostName, hostPublicKey, scopes, expiresAt }` (`409` if already claimed, `410` if expired/revoked)

### WebSocket Endpoints
- `GET /ws/inbox?token=<authToken>`:
  - Client → Server: `{ "t": "presence", "hosting": true, "dongleName": "GHOST-Zero" }`, `{ "t": "ping" }`
  - Server → Client: `{ "t": "pong" }`, `{ "t": "friend_update" }`, `{ "t": "session_request", "sessionId", "clientUserId", "clientName", "clientEmail", "clientPublicKey", "scopes" }`, `{ "t": "session_auto_approved", "sessionId", "clientUserId", "clientName", "clientPublicKey", "scopes" }`, `{ "t": "session_approved", "sessionId", "hostUserId", "hostName", "hostPublicKey", "scopes" }`, `{ "t": "session_denied", "sessionId" }`, `{ "t": "session_revoked", "sessionId" }`
- `GET /ws/session/:sessionId?token=<sessionToken>&role=host|client`:
  - Relays opaque JSON frames (`e2ee_hello`, `e2ee_frame`, `rtc_signal`) between `host` and `client`, buffering the latest `e2ee_hello` per role until the opposite peer connects, and emitting `{ "t": "peer_joined", "role": ... }` / `{ "t": "peer_left", "role": ... }` / `{ "t": "session_revoked" }`.

### Invite Deep Link URI
```
ghost://link?s=<urlEncodedBaseRelayUrl>&c=<ABCD-EFGH>&k=<hostEd25519PubKeyBase64Url>
```
