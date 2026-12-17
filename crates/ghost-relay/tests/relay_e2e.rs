use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use futures_util::{SinkExt, StreamExt};
use ghost_relay::{build_router, init_state_with_config};
use serde_json::{json, Value};
use tokio::net::TcpListener;
use tokio_tungstenite::{connect_async, tungstenite::Message};

async fn spawn_server() -> String {
    let state = init_state_with_config(":memory:", None, true).expect("in-memory sqlite");
    let app = build_router(state);
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    format!("http://127.0.0.1:{}", addr.port())
}

fn fake_pub_key(seed_byte: u8) -> String {
    URL_SAFE_NO_PAD.encode([seed_byte; 32])
}

#[tokio::test]
async fn full_relay_lifecycle() {
    let base = spawn_server().await;
    let client = reqwest::Client::new();

    // 1. Health check
    let health: Value = client
        .get(format!("{base}/api/v1/health"))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(health["ok"], true);
    assert_eq!(health["p2pSignaling"], true);

    // 2. Register Alice & Bob, verify duplicate email fails
    let alice_pk = fake_pub_key(0x11);
    let bob_pk = fake_pub_key(0x22);

    let r_alice = client
        .post(format!("{base}/api/v1/auth/register"))
        .json(&json!({
            "name": "Alice",
            "email": "alice@example.com",
            "password": "correcthorsebattery",
            "publicKey": alice_pk
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(r_alice.status(), 201);
    let alice_auth: Value = r_alice.json().await.unwrap();
    let alice_token = alice_auth["token"].as_str().unwrap().to_string();
    let alice_id = alice_auth["user"]["id"].as_str().unwrap().to_string();

    let dup = client
        .post(format!("{base}/api/v1/auth/register"))
        .json(&json!({
            "name": "Alice2",
            "email": "ALICE@example.com",
            "password": "correcthorsebattery",
            "publicKey": alice_pk
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(dup.status(), 409);

    let r_bob = client
        .post(format!("{base}/api/v1/auth/register"))
        .json(&json!({
            "name": "Bob",
            "email": "bob@example.com",
            "password": "anotherstrongpassword",
            "publicKey": bob_pk
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(r_bob.status(), 201);
    let bob_auth: Value = r_bob.json().await.unwrap();
    let bob_token = bob_auth["token"].as_str().unwrap().to_string();
    let bob_id = bob_auth["user"]["id"].as_str().unwrap().to_string();

    // 3. Friend request + accept + asymmetric permissions
    let freq: Value = client
        .post(format!("{base}/api/v1/friends/request"))
        .bearer_auth(&alice_token)
        .json(&json!({ "email": "bob@example.com" }))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let fid = freq["friendshipId"].as_str().unwrap().to_string();
    assert_eq!(freq["status"], "pending");

    let accept_res = client
        .post(format!("{base}/api/v1/friends/{fid}/accept"))
        .bearer_auth(&bob_token)
        .send()
        .await
        .unwrap();
    assert_eq!(accept_res.status(), 200);

    // Pending session when Bob has NOT enabled alwaysAllow yet
    let s_pending: Value = client
        .post(format!("{base}/api/v1/sessions/friend"))
        .bearer_auth(&alice_token)
        .json(&json!({ "hostUserId": bob_id, "scopes": ["type"] }))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(s_pending["status"], "pending");
    assert_eq!(s_pending["autoApproved"], false);

    // Bob enables alwaysAllow for Alice
    let perm_res = client
        .patch(format!("{base}/api/v1/friends/{fid}/permissions"))
        .bearer_auth(&bob_token)
        .json(&json!({ "alwaysAllow": true, "scopes": ["type"] }))
        .send()
        .await
        .unwrap();
    assert_eq!(perm_res.status(), 200);

    // Auto-approved session when Alice requests Bob's dongle
    let s_auto: Value = client
        .post(format!("{base}/api/v1/sessions/friend"))
        .bearer_auth(&alice_token)
        .json(&json!({ "hostUserId": bob_id, "scopes": ["type"] }))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(s_auto["status"], "approved");
    assert_eq!(s_auto["autoApproved"], true);

    // 4. Real-time presence_update + per-friend session_invite push via inbox WS
    let ws_base = base.replacen("http://", "ws://", 1);
    let (mut alice_inbox, _) = connect_async(format!("{ws_base}/ws/inbox?token={alice_token}"))
        .await
        .unwrap();
    let (mut bob_inbox, _) = connect_async(format!("{ws_base}/ws/inbox?token={bob_token}"))
        .await
        .unwrap();
    bob_inbox
        .send(Message::Text(
            json!({ "t": "presence", "hosting": true, "dongleName": "GHOST-Zero" })
                .to_string()
                .into(),
        ))
        .await
        .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(50)).await;

    // Alice should receive real-time presence_update without calling GET /friends
    let mut saw_presence_hosting = false;
    for _ in 0..4 {
        if let Some(Ok(Message::Text(txt))) = alice_inbox.next().await {
            let v: Value = serde_json::from_str(&txt).unwrap();
            if v["t"] == "presence_update"
                && v["userId"] == bob_id
                && v["hosting"] == true
                && v["hostingDongleName"] == "GHOST-Zero"
            {
                saw_presence_hosting = true;
                break;
            }
        }
    }
    assert!(saw_presence_hosting, "Alice did not receive real-time presence_update");

    // Bob invites Alice directly via POST /api/v1/sessions/invite
    let invite_res = client
        .post(format!("{base}/api/v1/sessions/invite"))
        .bearer_auth(&bob_token)
        .json(&json!({
            "clientUserId": alice_id,
            "dongleName": "GHOST-Zero",
            "scopes": ["type"]
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(invite_res.status(), 201);
    let invite_json: Value = invite_res.json().await.unwrap();
    let invite_sid = invite_json["sessionId"].as_str().unwrap().to_string();

    let mut saw_invite = false;
    for _ in 0..4 {
        if let Some(Ok(Message::Text(txt))) = alice_inbox.next().await {
            let v: Value = serde_json::from_str(&txt).unwrap();
            if v["t"] == "session_invite"
                && v["sessionId"] == invite_sid
                && v["hostUserId"] == bob_id
                && v["dongleName"] == "GHOST-Zero"
            {
                saw_invite = true;
                break;
            }
        }
    }
    assert!(saw_invite, "Alice did not receive real-time session_invite");

    let friends_resp: Value = client
        .get(format!("{base}/api/v1/friends"))
        .bearer_auth(&alice_token)
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(friends_resp["friends"][0]["userId"], bob_id);
    assert_eq!(friends_resp["friends"][0]["online"], true);
    assert_eq!(friends_resp["friends"][0]["hosting"], true);
    assert_eq!(
        friends_resp["friends"][0]["hostingDongleName"],
        "GHOST-Zero"
    );
    assert_eq!(friends_resp["friends"][0]["theyAllowMe"], true);
    assert_eq!(friends_resp["friends"][0]["iAllowThem"], false);
    let pending_invs = friends_resp["pendingInvites"].as_array().unwrap();
    assert_eq!(pending_invs.len(), 1);
    assert_eq!(pending_invs[0]["sessionId"], invite_sid);
    assert_eq!(pending_invs[0]["hostUserId"], bob_id);
    assert_eq!(pending_invs[0]["dongleName"], "GHOST-Zero");
    assert!(!alice_id.is_empty());

    // 5. One-time guest room without account + single-claim 409 check
    let room: Value = client
        .post(format!("{base}/api/v1/rooms"))
        .json(&json!({
            "hostName": "HostPhone",
            "hostPublicKey": bob_pk,
            "scopes": ["type"],
            "ttlSeconds": 600
        }))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    let code = room["roomCode"].as_str().unwrap().to_string();
    let guest_sess_id = room["sessionId"].as_str().unwrap().to_string();
    let host_token = room["hostToken"].as_str().unwrap().to_string();

    // Host connects first and sends e2ee_hello BEFORE guest connects (tests buffering!)
    let (mut host_ws, _) = connect_async(format!(
        "{ws_base}/ws/session/{guest_sess_id}?token={host_token}&role=host"
    ))
    .await
    .unwrap();
    host_ws
        .send(Message::Text(
            json!({ "t": "e2ee_hello", "role": "host", "ephPub": "AAA" })
                .to_string()
                .into(),
        ))
        .await
        .unwrap();

    // Guest joins (normalizing without hyphen/lowercase)
    let compact_code = code.replace('-', "").to_ascii_lowercase();
    let join_resp = client
        .post(format!("{base}/api/v1/rooms/{compact_code}/join"))
        .json(&json!({
            "guestName": "Technician",
            "guestPublicKey": alice_pk
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(join_resp.status(), 200);
    let join_json: Value = join_resp.json().await.unwrap();
    let guest_token = join_json["guestToken"].as_str().unwrap().to_string();

    // Second join MUST return 409 Conflict
    let join_again = client
        .post(format!("{base}/api/v1/rooms/{code}/join"))
        .json(&json!({
            "guestName": "Attacker",
            "guestPublicKey": alice_pk
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(join_again.status(), 409);

    // Guest connects to session WS and receives buffered host e2ee_hello
    let (mut guest_ws, _) = connect_async(format!(
        "{ws_base}/ws/session/{guest_sess_id}?token={guest_token}&role=client"
    ))
    .await
    .unwrap();

    let mut saw_host_hello = false;
    for _ in 0..4 {
        if let Some(Ok(Message::Text(txt))) = guest_ws.next().await {
            let v: Value = serde_json::from_str(&txt).unwrap();
            if v["t"] == "e2ee_hello" && v["role"] == "host" {
                saw_host_hello = true;
                break;
            }
        }
    }
    assert!(saw_host_hello, "guest did not receive buffered e2ee_hello");

    // Relay opaque e2ee_frame and rtc_signal
    guest_ws
        .send(Message::Text(
            json!({ "t": "e2ee_frame", "dir": 1, "counter": 1, "msgType": 1, "ct": "CIPHER" })
                .to_string()
                .into(),
        ))
        .await
        .unwrap();

    let mut saw_cipher = false;
    for _ in 0..5 {
        if let Some(Ok(Message::Text(txt))) = host_ws.next().await {
            let v: Value = serde_json::from_str(&txt).unwrap();
            if v["t"] == "e2ee_frame" && v["ct"] == "CIPHER" {
                saw_cipher = true;
                break;
            }
        }
    }
    assert!(saw_cipher, "host did not receive relayed e2ee_frame");

    // Revoke session via X-Session-Token
    let rev = client
        .post(format!("{base}/api/v1/sessions/{guest_sess_id}/revoke"))
        .header("X-Session-Token", &host_token)
        .send()
        .await
        .unwrap();
    assert_eq!(rev.status(), 200);
}

#[tokio::test]
async fn access_key_and_registration_gate() {
    let state = init_state_with_config(
        ":memory:",
        Some("super-secret-relay-key".to_string()),
        true,
    )
    .expect("in-memory sqlite");
    let app = build_router(state);
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    let base = format!("http://127.0.0.1:{}", addr.port());
    let client = reqwest::Client::new();
    let pk = fake_pub_key(0x55);

    let health: Value = client
        .get(format!("{base}/api/v1/health"))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(health["accessKeyRequired"], true);
    assert_eq!(health["registrationOpen"], true);

    // Register without X-Ghost-Key -> 403
    let r_no_key = client
        .post(format!("{base}/api/v1/auth/register"))
        .json(&json!({
            "name": "Intruder",
            "email": "intruder@example.com",
            "password": "password123",
            "publicKey": pk
        }))
        .send()
        .await
        .unwrap();
    assert_eq!(r_no_key.status(), 403);

    // Create room without X-Ghost-Key -> 403
    let room_no_key = client
        .post(format!("{base}/api/v1/rooms"))
        .json(&json!({ "hostName": "Host", "hostPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(room_no_key.status(), 403);

    // Create room WITH valid X-Ghost-Key -> 201
    let room_ok = client
        .post(format!("{base}/api/v1/rooms"))
        .header("X-Ghost-Key", "super-secret-relay-key")
        .json(&json!({ "hostName": "Host", "hostPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(room_ok.status(), 201);
    let room_json: Value = room_ok.json().await.unwrap();
    let code = room_json["roomCode"].as_str().unwrap();

    // Guest can join WITHOUT needing the master server key
    let join_ok = client
        .post(format!("{base}/api/v1/rooms/{code}/join"))
        .json(&json!({ "guestName": "Guest", "guestPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(join_ok.status(), 200);
}

#[tokio::test]
async fn email_otp_verification_flow() {
    use ghost_relay::auth::{hash_email_otp, hash_password};

    let state = init_state_with_config(":memory:", None, true).expect("in-memory sqlite");
    let email = "verify@example.com";
    let pw_hash = hash_password("password123").unwrap();
    let code_hash = hash_email_otp(email, "482910");
    state
        .db
        .upsert_unverified_user_and_otp(
            "VerifyUser",
            email,
            &pw_hash,
            &fake_pub_key(0x77),
            &code_hash,
            900,
        )
        .unwrap();

    let app = build_router(state);
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener, app).await;
    });
    let base = format!("http://127.0.0.1:{}", addr.port());
    let client = reqwest::Client::new();

    // Unverified user cannot log in -> 403 EMAIL_NOT_VERIFIED
    let login_before = client
        .post(format!("{base}/api/v1/auth/login"))
        .json(&json!({ "email": email, "password": "password123" }))
        .send()
        .await
        .unwrap();
    assert_eq!(login_before.status(), 403);

    // Wrong OTP -> 400
    let wrong_otp = client
        .post(format!("{base}/api/v1/auth/verify-email"))
        .json(&json!({ "email": email, "code": "000000" }))
        .send()
        .await
        .unwrap();
    assert_eq!(wrong_otp.status(), 400);

    // Valid OTP -> 200 with bearer token
    let ok_otp = client
        .post(format!("{base}/api/v1/auth/verify-email"))
        .json(&json!({ "email": email, "code": "482910" }))
        .send()
        .await
        .unwrap();
    assert_eq!(ok_otp.status(), 200);
    let ok_json: Value = ok_otp.json().await.unwrap();
    assert!(!ok_json["token"].as_str().unwrap().is_empty());

    // Verified user can now log in normally -> 200
    let login_after = client
        .post(format!("{base}/api/v1/auth/login"))
        .json(&json!({ "email": email, "password": "password123" }))
        .send()
        .await
        .unwrap();
    assert_eq!(login_after.status(), 200);
}

#[tokio::test]
async fn app_version_policy_enforcement() {
    use ghost_relay::init_state_with_version_config;
    use ghost_relay::version::{VersionConfig, VersionMatchMode};

    // 1. GTE + stable clients only: blocks 1.0.9 and 1.2.0-beta.1, allows 1.1.0 & 1.2.0
    let state_stable = init_state_with_version_config(
        ":memory:",
        None,
        true,
        VersionConfig {
            required_app_version: "1.1.0".into(),
            match_mode: VersionMatchMode::Gte,
            latest_include_prerelease: false,
            allow_prerelease_clients: false,
            repo: "Skardis/GHOST".into(),
            github_token: None,
        },
    )
    .expect("in-memory sqlite");
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener, build_router(state_stable)).await;
    });
    let base = format!("http://127.0.0.1:{}", addr.port());
    let client = reqwest::Client::new();

    // Health always returns 200 with versionPolicy
    let health: Value = client
        .get(format!("{base}/api/v1/health"))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(health["minAppVersion"], "1.1.0");
    assert_eq!(health["versionPolicy"]["status"], "enforcing");
    assert_eq!(health["versionPolicy"]["match"], "gte");
    assert_eq!(health["versionPolicy"]["allowPrereleaseClients"], false);

    let pk = fake_pub_key(0x55);
    let old_client = client
        .post(format!("{base}/api/v1/rooms"))
        .header("X-Ghost-App-Version", "1.0.9")
        .json(&json!({ "hostName": "Old", "hostPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(old_client.status(), 426);

    let beta_client = client
        .post(format!("{base}/api/v1/rooms"))
        .header("X-Ghost-App-Version", "1.2.0-beta.1")
        .json(&json!({ "hostName": "Beta", "hostPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(beta_client.status(), 426);

    let ok_client = client
        .post(format!("{base}/api/v1/rooms"))
        .header("X-Ghost-App-Version", "1.1.0")
        .json(&json!({ "hostName": "Stable", "hostPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(ok_client.status(), 201);

    // 2. GTE + allow_prerelease_clients = true (required 1.1.0-beta.5)
    let state_beta = init_state_with_version_config(
        ":memory:",
        None,
        true,
        VersionConfig {
            required_app_version: "1.1.0-beta.5".into(),
            match_mode: VersionMatchMode::Gte,
            latest_include_prerelease: true,
            allow_prerelease_clients: true,
            repo: "Skardis/GHOST".into(),
            github_token: None,
        },
    )
    .expect("in-memory sqlite");
    let listener2 = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr2 = listener2.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener2, build_router(state_beta)).await;
    });
    let base2 = format!("http://127.0.0.1:{}", addr2.port());

    let older_beta = client
        .post(format!("{base2}/api/v1/rooms"))
        .header("X-Ghost-App-Version", "1.1.0-beta.4")
        .json(&json!({ "hostName": "OldBeta", "hostPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(older_beta.status(), 426);

    let newer_beta = client
        .post(format!("{base2}/api/v1/rooms"))
        .header("X-Ghost-App-Version", "1.1.0-beta.6")
        .json(&json!({ "hostName": "NewBeta", "hostPublicKey": pk }))
        .send()
        .await
        .unwrap();
    assert_eq!(newer_beta.status(), 201);

    // 3. EXACT mode: allows only 1.1.0, blocks 1.0.9 and 1.1.1
    let state_exact = init_state_with_version_config(
        ":memory:",
        None,
        true,
        VersionConfig {
            required_app_version: "1.1.0".into(),
            match_mode: VersionMatchMode::Exact,
            latest_include_prerelease: false,
            allow_prerelease_clients: false,
            repo: "Skardis/GHOST".into(),
            github_token: None,
        },
    )
    .expect("in-memory sqlite");
    let listener3 = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let addr3 = listener3.local_addr().unwrap();
    tokio::spawn(async move {
        let _ = axum::serve(listener3, build_router(state_exact)).await;
    });
    let base3 = format!("http://127.0.0.1:{}", addr3.port());

    assert_eq!(
        client
            .post(format!("{base3}/api/v1/rooms"))
            .header("X-Ghost-App-Version", "1.1.1")
            .json(&json!({ "hostName": "Newer", "hostPublicKey": pk }))
            .send()
            .await
            .unwrap()
            .status(),
        426
    );
    assert_eq!(
        client
            .post(format!("{base3}/api/v1/rooms"))
            .header("X-Ghost-App-Version", "1.1.0")
            .json(&json!({ "hostName": "Exact", "hostPublicKey": pk }))
            .send()
            .await
            .unwrap()
            .status(),
        201
    );
}
