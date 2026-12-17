use axum::extract::ws::{Message, WebSocket};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use tokio::sync::mpsc;

use crate::db::Database;
use crate::models::MAX_WS_TEXT_BYTES;

#[derive(Debug, Clone, Default)]
pub struct PresenceInfo {
    pub online: bool,
    pub hosting: bool,
    pub hosting_dongle_name: Option<String>,
}

struct InboxPeer {
    conn_id: u64,
    tx: mpsc::UnboundedSender<Message>,
    hosting: bool,
    dongle_name: Option<String>,
}

#[derive(Default)]
struct RoomState {
    host: Option<(u64, mpsc::UnboundedSender<Message>)>,
    client: Option<(u64, mpsc::UnboundedSender<Message>)>,
    buffered_host_hello: Option<String>,
    buffered_client_hello: Option<String>,
}

#[derive(Clone, Default)]
pub struct HubState {
    inner: Arc<Mutex<HubInner>>,
}

#[derive(Default)]
struct HubInner {
    next_conn_id: u64,
    inboxes: HashMap<String, InboxPeer>,
    rooms: HashMap<String, RoomState>,
}

impl HubState {
    pub fn presence_for(&self, user_id: &str) -> PresenceInfo {
        let Ok(guard) = self.inner.lock() else {
            return PresenceInfo::default();
        };
        if let Some(peer) = guard.inboxes.get(user_id) {
            PresenceInfo {
                online: true,
                hosting: peer.hosting,
                hosting_dongle_name: peer.dongle_name.clone(),
            }
        } else {
            PresenceInfo::default()
        }
    }

    pub fn notify_user(&self, user_id: &str, payload: Value) {
        let Ok(guard) = self.inner.lock() else {
            return;
        };
        if let Some(peer) = guard.inboxes.get(user_id) {
            let _ = peer.tx.send(Message::Text(payload.to_string().into()));
        }
    }

    pub fn notify_session_peer(&self, session_id: &str, role: &str, payload: Value) {
        let Ok(guard) = self.inner.lock() else {
            return;
        };
        if let Some(room) = guard.rooms.get(session_id) {
            let target = if role == "host" {
                &room.host
            } else {
                &room.client
            };
            if let Some((_, tx)) = target {
                let _ = tx.send(Message::Text(payload.to_string().into()));
            }
        }
    }

    pub fn close_room(&self, session_id: &str, reason: Value) {
        let room = {
            let Ok(mut guard) = self.inner.lock() else {
                return;
            };
            guard.rooms.remove(session_id)
        };
        if let Some(room) = room {
            let txt = reason.to_string();
            if let Some((_, tx)) = room.host {
                let _ = tx.send(Message::Text(txt.clone().into()));
                let _ = tx.send(Message::Close(None));
            }
            if let Some((_, tx)) = room.client {
                let _ = tx.send(Message::Text(txt.into()));
                let _ = tx.send(Message::Close(None));
            }
        }
    }

    pub fn broadcast_presence(&self, db: &Database, user_id: &str, online: bool, hosting: bool, dongle_name: Option<&str>) {
        let Ok(friend_ids) = db.list_accepted_friend_ids(user_id) else {
            return;
        };
        let payload = json!({
            "t": "presence_update",
            "userId": user_id,
            "online": online,
            "hosting": online && hosting,
            "hostingDongleName": if online && hosting { dongle_name } else { None },
        });
        for fid in friend_ids {
            self.notify_user(&fid, payload.clone());
        }
    }

    pub async fn handle_inbox_ws(&self, db: Database, user_id: String, socket: WebSocket) {
        let (mut ws_tx, mut ws_rx) = socket.split();
        let (tx, mut rx) = mpsc::unbounded_channel::<Message>();
        let conn_id = {
            let mut guard = self.inner.lock().expect("hub lock");
            guard.next_conn_id += 1;
            let id = guard.next_conn_id;
            guard.inboxes.insert(
                user_id.clone(),
                InboxPeer {
                    conn_id: id,
                    tx: tx.clone(),
                    hosting: false,
                    dongle_name: None,
                },
            );
            id
        };
        self.broadcast_presence(&db, &user_id, true, false, None);

        let writer = tokio::spawn(async move {
            while let Some(msg) = rx.recv().await {
                if ws_tx.send(msg).await.is_err() {
                    break;
                }
            }
        });

        while let Some(Ok(msg)) = ws_rx.next().await {
            match msg {
                Message::Text(txt) => {
                    if txt.len() > MAX_WS_TEXT_BYTES {
                        continue;
                    }
                    let Ok(val) = serde_json::from_str::<Value>(&txt) else {
                        continue;
                    };
                    match val.get("t").and_then(|v| v.as_str()) {
                        Some("ping") => {
                            let _ = tx.send(Message::Text(json!({ "t": "pong" }).to_string().into()));
                        }
                        Some("presence") => {
                            let hosting = val
                                .get("hosting")
                                .and_then(|v| v.as_bool())
                                .unwrap_or(false);
                            let dongle = val
                                .get("dongleName")
                                .and_then(|v| v.as_str())
                                .map(|s| s.trim().to_string())
                                .filter(|s| !s.is_empty());
                            if let Ok(mut guard) = self.inner.lock() {
                                if let Some(peer) = guard.inboxes.get_mut(&user_id) {
                                    if peer.conn_id == conn_id {
                                        peer.hosting = hosting;
                                        peer.dongle_name = if hosting { dongle.clone() } else { None };
                                    }
                                }
                            }
                            self.broadcast_presence(&db, &user_id, true, hosting, dongle.as_deref());
                        }
                        _ => {}
                    }
                }
                Message::Close(_) => break,
                _ => {}
            }
        }

        let removed = if let Ok(mut guard) = self.inner.lock() {
            if guard.inboxes.get(&user_id).map(|p| p.conn_id) == Some(conn_id) {
                guard.inboxes.remove(&user_id);
                true
            } else {
                false
            }
        } else {
            false
        };
        if removed {
            self.broadcast_presence(&db, &user_id, false, false, None);
        }
        drop(tx);
        let _ = writer.await;
    }

    pub async fn handle_session_ws(&self, session_id: String, role: String, socket: WebSocket) {
        let (mut ws_tx, mut ws_rx) = socket.split();
        let (tx, mut rx) = mpsc::unbounded_channel::<Message>();
        let is_host = role == "host";

        let (conn_id, buffered_from_peer, opposite_tx_on_join) = {
            let mut guard = self.inner.lock().expect("hub lock");
            guard.next_conn_id += 1;
            let id = guard.next_conn_id;
            let room = guard.rooms.entry(session_id.clone()).or_default();
            let buffered = if is_host {
                room.host = Some((id, tx.clone()));
                room.buffered_client_hello.clone()
            } else {
                room.client = Some((id, tx.clone()));
                room.buffered_host_hello.clone()
            };
            let opp = if is_host {
                room.client.as_ref().map(|(_, s)| s.clone())
            } else {
                room.host.as_ref().map(|(_, s)| s.clone())
            };
            (id, buffered, opp)
        };

        if let Some(opp_tx) = opposite_tx_on_join {
            let _ = opp_tx.send(Message::Text(
                json!({ "t": "peer_joined", "role": role }).to_string().into(),
            ));
            let _ = tx.send(Message::Text(
                json!({
                    "t": "peer_joined",
                    "role": if is_host { "client" } else { "host" }
                })
                .to_string()
                .into(),
            ));
        }

        if let Some(hello_txt) = buffered_from_peer {
            let _ = tx.send(Message::Text(hello_txt.into()));
        }

        let writer = tokio::spawn(async move {
            while let Some(msg) = rx.recv().await {
                if ws_tx.send(msg).await.is_err() {
                    break;
                }
            }
        });

        while let Some(Ok(msg)) = ws_rx.next().await {
            match msg {
                Message::Text(txt) => {
                    if txt.len() > MAX_WS_TEXT_BYTES {
                        continue;
                    }
                    let Ok(val) = serde_json::from_str::<Value>(&txt) else {
                        continue;
                    };
                    let t = val.get("t").and_then(|v| v.as_str()).unwrap_or("");
                    if t == "ping" {
                        let _ = tx.send(Message::Text(json!({ "t": "pong" }).to_string().into()));
                        continue;
                    }
                    if t != "e2ee_hello" && t != "e2ee_frame" && t != "rtc_signal" {
                        continue;
                    }
                    let peer_tx = {
                        let mut guard = self.inner.lock().expect("hub lock");
                        let Some(room) = guard.rooms.get_mut(&session_id) else {
                            break;
                        };
                        if t == "e2ee_hello" {
                            if is_host {
                                room.buffered_host_hello = Some(txt.to_string());
                            } else {
                                room.buffered_client_hello = Some(txt.to_string());
                            }
                        }
                        if is_host {
                            room.client.as_ref().map(|(_, s)| s.clone())
                        } else {
                            room.host.as_ref().map(|(_, s)| s.clone())
                        }
                    };
                    if let Some(p) = peer_tx {
                        let _ = p.send(Message::Text(txt));
                    }
                }
                Message::Close(_) => break,
                _ => {}
            }
        }

        let notify_opp = {
            let mut guard = self.inner.lock().expect("hub lock");
            let mut opp = None;
            let mut remove_room = false;
            if let Some(room) = guard.rooms.get_mut(&session_id) {
                if is_host {
                    if room.host.as_ref().map(|(cid, _)| *cid) == Some(conn_id) {
                        room.host = None;
                        opp = room.client.as_ref().map(|(_, s)| s.clone());
                    }
                } else if room.client.as_ref().map(|(cid, _)| *cid) == Some(conn_id) {
                    room.client = None;
                    opp = room.host.as_ref().map(|(_, s)| s.clone());
                }
                if room.host.is_none() && room.client.is_none() {
                    remove_room = true;
                }
            }
            if remove_room {
                guard.rooms.remove(&session_id);
            }
            opp
        };

        if let Some(opp_tx) = notify_opp {
            let _ = opp_tx.send(Message::Text(
                json!({ "t": "peer_left", "role": role }).to_string().into(),
            ));
        }
        drop(tx);
        let _ = writer.await;
    }
}
