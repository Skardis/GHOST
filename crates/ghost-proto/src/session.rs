use zeroize::{Zeroize, ZeroizeOnDrop};

use crate::{
    crypto::{
        compute_key_id, compute_transcript, constant_time_eq_32, decrypt_frame,
        derive_pairing_material, derive_session_material, encrypt_frame, x25519_dh,
        x25519_public_key, CryptoError, SecretKey32, SessionKeys, DIR_CLIENT_TO_SERVER,
        DIR_SERVER_TO_CLIENT, MSG_AUTH_RESULT, MSG_CLIENT_AUTH, MSG_CLIENT_DATA, MSG_CLIENT_HELLO,
        MSG_PAIR_COMPLETE, MSG_PAIR_HELLO, MSG_PAIR_REPLY, MSG_SERVER_DATA, MSG_SERVER_HELLO,
    },
    MIN_APP_VERSION_MAJOR, MIN_APP_VERSION_MINOR, MIN_APP_VERSION_PATCH,
};

pub const AUTH_STATUS_OK: u8 = 0x00;
pub const AUTH_STATUS_FAILED: u8 = 0x01;
pub const AUTH_STATUS_NOT_PAIRED: u8 = 0x02;

pub const PAIR_STATUS_OK: u8 = 0x00;
pub const PAIR_STATUS_CANCELLED: u8 = 0x01;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionError {
    InvalidState,
    InvalidLength,
    UnexpectedMessageType,
    PairingNotActive,
    NotPaired,
    AuthFailed,
    Crypto(CryptoError),
}

impl From<CryptoError> for SessionError {
    fn from(e: CryptoError) -> Self {
        Self::Crypto(e)
    }
}

#[derive(Zeroize, ZeroizeOnDrop)]
enum ServerState {
    Idle,
    PairingPending {
        sas_code: u32,
        pending_psk: SecretKey32,
    },
    AwaitingClientAuth {
        expected_client_auth: [u8; 32],
        pending_keys: SessionKeys,
        pending_key_id: [u8; 8],
    },
    Authenticated {
        keys: SessionKeys,
        tx_counter: u64,
        rx_counter: u64,
    },
}

/// Server-side (ESP32-S3) GHOST v1 session state machine.
pub struct ServerSession {
    state: ServerState,
    client_app_version: Option<(u8, u8, u8)>,
    active_key_id: Option<[u8; 8]>,
}

impl Default for ServerSession {
    fn default() -> Self {
        Self::new()
    }
}

impl ServerSession {
    pub const fn new() -> Self {
        Self {
            state: ServerState::Idle,
            client_app_version: None,
            active_key_id: None,
        }
    }

    pub fn active_key_id(&self) -> Option<[u8; 8]> {
        self.active_key_id
    }

    pub fn extract_client_hello_key_id(msg: &[u8]) -> Option<[u8; 8]> {
        if msg.len() == 57 && msg[0] == MSG_CLIENT_HELLO {
            let mut id = [0u8; 8];
            id.copy_from_slice(&msg[49..57]);
            Some(id)
        } else {
            None
        }
    }

    pub fn is_authenticated(&self) -> bool {
        matches!(self.state, ServerState::Authenticated { .. })
    }

    pub fn is_pairing_pending(&self) -> bool {
        matches!(self.state, ServerState::PairingPending { .. })
    }

    pub fn pending_sas(&self) -> Option<u32> {
        match self.state {
            ServerState::PairingPending { sas_code, .. } => Some(sas_code),
            _ => None,
        }
    }

    pub fn set_client_app_version(&mut self, major: u8, minor: u8, patch: u8) {
        self.client_app_version = Some((major, minor, patch));
    }

    pub fn client_app_version(&self) -> Option<(u8, u8, u8)> {
        self.client_app_version
    }

    pub fn is_client_app_compatible(&self) -> bool {
        if MIN_APP_VERSION_MAJOR == 0
            && MIN_APP_VERSION_MINOR == 0
            && MIN_APP_VERSION_PATCH == 0
        {
            return true;
        }
        self.client_app_version
            .map(|v| {
                v >= (
                    MIN_APP_VERSION_MAJOR,
                    MIN_APP_VERSION_MINOR,
                    MIN_APP_VERSION_PATCH,
                )
            })
            .unwrap_or(false)
    }

    /// Resets and zeroizes any active or pending session state.
    pub fn reset(&mut self) {
        self.state = ServerState::Idle;
        self.client_app_version = None;
        self.active_key_id = None;
    }

    /// Handles `0x20 PairHello` `[0x20 | phone_ephem_pk(32)]`.
    /// Returns `(sas_code, [0x21 | esp_ephem_pk(32)])`.
    pub fn on_pair_hello(
        &mut self,
        msg: &[u8],
        pairing_mode: bool,
        esp_ephem_sk: [u8; 32],
    ) -> Result<(u32, [u8; 33]), SessionError> {
        if !pairing_mode {
            return Err(SessionError::PairingNotActive);
        }
        if msg.len() != 33 || msg[0] != MSG_PAIR_HELLO {
            return Err(SessionError::InvalidLength);
        }
        let mut phone_pk = [0u8; 32];
        phone_pk.copy_from_slice(&msg[1..33]);

        let ecdh = x25519_dh(&esp_ephem_sk, &phone_pk)?;
        let esp_pk = x25519_public_key(&esp_ephem_sk);
        let (sas_code, pending_psk) = derive_pairing_material(&ecdh, &phone_pk, &esp_pk);

        self.client_app_version = None;
        self.state = ServerState::PairingPending {
            sas_code,
            pending_psk,
        };

        let mut reply = [0u8; 33];
        reply[0] = MSG_PAIR_REPLY;
        reply[1..33].copy_from_slice(&esp_pk);
        Ok((sas_code, reply))
    }

    /// Confirms pending pairing after physical BOOT button press.
    /// Returns `(pairing_key_32, PairComplete[0x22, 0x00])`.
    pub fn confirm_pairing(&mut self) -> Option<([u8; 32], [u8; 2])> {
        let key = match &self.state {
            ServerState::PairingPending { pending_psk, .. } => pending_psk.0,
            _ => return None,
        };
        self.state = ServerState::Idle;
        Some((key, [MSG_PAIR_COMPLETE, PAIR_STATUS_OK]))
    }

    /// Cancels pending pairing and wipes pending key.
    pub fn cancel_pairing(&mut self) -> [u8; 2] {
        self.state = ServerState::Idle;
        [MSG_PAIR_COMPLETE, PAIR_STATUS_CANCELLED]
    }

    /// Handles `0x01 ClientHello` (49-byte legacy or 57-byte v2 with trailing `key_id(8)`).
    /// On success returns `Ok([0x02 | s_pk(32) | s_nonce(16) | server_auth(32)])`.
    /// If not paired, returns `Err(SessionError::NotPaired)`.
    pub fn on_client_hello(
        &mut self,
        msg: &[u8],
        stored_psk: Option<&[u8; 32]>,
        s_ephem_sk: [u8; 32],
        s_nonce: [u8; 16],
    ) -> Result<[u8; 81], SessionError> {
        if (msg.len() != 49 && msg.len() != 57) || msg[0] != MSG_CLIENT_HELLO {
            return Err(SessionError::InvalidLength);
        }
        let psk = stored_psk.ok_or(SessionError::NotPaired)?;

        let mut c_pk = [0u8; 32];
        let mut c_nonce = [0u8; 16];
        c_pk.copy_from_slice(&msg[1..33]);
        c_nonce.copy_from_slice(&msg[33..49]);

        let ecdh = x25519_dh(&s_ephem_sk, &c_pk)?;
        let s_pk = x25519_public_key(&s_ephem_sk);
        let transcript = compute_transcript(&c_pk, &c_nonce, &s_pk, &s_nonce);
        let (keys, server_auth, client_auth) = derive_session_material(&ecdh, psk, &transcript);
        let key_id = compute_key_id(psk);

        self.client_app_version = None;
        self.active_key_id = None;
        self.state = ServerState::AwaitingClientAuth {
            expected_client_auth: client_auth,
            pending_keys: keys,
            pending_key_id: key_id,
        };

        let mut reply = [0u8; 81];
        reply[0] = MSG_SERVER_HELLO;
        reply[1..33].copy_from_slice(&s_pk);
        reply[33..49].copy_from_slice(&s_nonce);
        reply[49..81].copy_from_slice(&server_auth);
        Ok(reply)
    }

    /// Handles `0x03 ClientAuth` `[0x03 | client_auth(32)]`.
    /// Returns `Ok([0x04, 0x00])` on success, or `Err(SessionError::AuthFailed)` on failure.
    pub fn on_client_auth(&mut self, msg: &[u8]) -> Result<[u8; 2], SessionError> {
        if msg.len() != 33 || msg[0] != MSG_CLIENT_AUTH {
            self.reset();
            return Err(SessionError::InvalidLength);
        }

        let mut received = [0u8; 32];
        received.copy_from_slice(&msg[1..33]);

        let old_state = core::mem::replace(&mut self.state, ServerState::Idle);
        match &old_state {
            ServerState::AwaitingClientAuth {
                expected_client_auth,
                pending_keys,
                pending_key_id,
            } => {
                if constant_time_eq_32(&received, expected_client_auth) {
                    self.active_key_id = Some(*pending_key_id);
                    self.state = ServerState::Authenticated {
                        keys: pending_keys.clone(),
                        tx_counter: 0,
                        rx_counter: 0,
                    };
                    Ok([MSG_AUTH_RESULT, AUTH_STATUS_OK])
                } else {
                    self.active_key_id = None;
                    Err(SessionError::AuthFailed)
                }
            }
            _ => {
                self.active_key_id = None;
                Err(SessionError::InvalidState)
            }
        }
    }

    pub fn decrypt_client_data(
        &mut self,
        frame: &[u8],
        out_plain: &mut [u8],
    ) -> Result<usize, SessionError> {
        match &mut self.state {
            ServerState::Authenticated {
                keys, rx_counter, ..
            } => Ok(decrypt_frame(
                &keys.c2s_key,
                DIR_CLIENT_TO_SERVER,
                MSG_CLIENT_DATA,
                rx_counter,
                frame,
                out_plain,
            )?),
            _ => Err(SessionError::InvalidState),
        }
    }

    pub fn encrypt_server_data(
        &mut self,
        plain: &[u8],
        out_frame: &mut [u8],
    ) -> Result<usize, SessionError> {
        match &mut self.state {
            ServerState::Authenticated {
                keys, tx_counter, ..
            } => {
                *tx_counter = tx_counter.checked_add(1).ok_or(SessionError::InvalidState)?;
                Ok(encrypt_frame(
                    &keys.s2c_key,
                    DIR_SERVER_TO_CLIENT,
                    MSG_SERVER_DATA,
                    *tx_counter,
                    plain,
                    out_frame,
                )?)
            }
            _ => Err(SessionError::InvalidState),
        }
    }
}

/// Client-side GHOST v1 session state machine (used in tests and vector verification).
#[derive(Zeroize, ZeroizeOnDrop)]
pub struct ClientSession {
    keys: Option<SessionKeys>,
    tx_counter: u64,
    rx_counter: u64,
}

impl Default for ClientSession {
    fn default() -> Self {
        Self::new()
    }
}

impl ClientSession {
    pub const fn new() -> Self {
        Self {
            keys: None,
            tx_counter: 0,
            rx_counter: 0,
        }
    }

    pub fn build_pair_hello(phone_ephem_sk: &[u8; 32]) -> [u8; 33] {
        let pk = x25519_public_key(phone_ephem_sk);
        let mut out = [0u8; 33];
        out[0] = MSG_PAIR_HELLO;
        out[1..33].copy_from_slice(&pk);
        out
    }

    pub fn process_pair_reply(
        phone_ephem_sk: &[u8; 32],
        reply: &[u8],
    ) -> Result<(u32, SecretKey32), SessionError> {
        if reply.len() != 33 || reply[0] != MSG_PAIR_REPLY {
            return Err(SessionError::InvalidLength);
        }
        let phone_pk = x25519_public_key(phone_ephem_sk);
        let mut esp_pk = [0u8; 32];
        esp_pk.copy_from_slice(&reply[1..33]);

        let ecdh = x25519_dh(phone_ephem_sk, &esp_pk)?;
        Ok(derive_pairing_material(&ecdh, &phone_pk, &esp_pk))
    }

    pub fn build_client_hello(c_ephem_sk: &[u8; 32], c_nonce: &[u8; 16]) -> [u8; 49] {
        let c_pk = x25519_public_key(c_ephem_sk);
        let mut out = [0u8; 49];
        out[0] = MSG_CLIENT_HELLO;
        out[1..33].copy_from_slice(&c_pk);
        out[33..49].copy_from_slice(c_nonce);
        out
    }

    pub fn build_client_hello_v2(
        c_ephem_sk: &[u8; 32],
        c_nonce: &[u8; 16],
        psk: &[u8; 32],
    ) -> [u8; 57] {
        let c_pk = x25519_public_key(c_ephem_sk);
        let key_id = compute_key_id(psk);
        let mut out = [0u8; 57];
        out[0] = MSG_CLIENT_HELLO;
        out[1..33].copy_from_slice(&c_pk);
        out[33..49].copy_from_slice(c_nonce);
        out[49..57].copy_from_slice(&key_id);
        out
    }

    pub fn process_server_hello(
        &mut self,
        c_ephem_sk: &[u8; 32],
        c_nonce: &[u8; 16],
        psk: &[u8; 32],
        reply: &[u8],
    ) -> Result<[u8; 33], SessionError> {
        if reply.len() == 2 && reply[0] == MSG_AUTH_RESULT && reply[1] == AUTH_STATUS_NOT_PAIRED {
            return Err(SessionError::NotPaired);
        }
        if reply.len() != 81 || reply[0] != MSG_SERVER_HELLO {
            return Err(SessionError::InvalidLength);
        }

        let c_pk = x25519_public_key(c_ephem_sk);
        let mut s_pk = [0u8; 32];
        let mut s_nonce = [0u8; 16];
        let mut server_auth = [0u8; 32];
        s_pk.copy_from_slice(&reply[1..33]);
        s_nonce.copy_from_slice(&reply[33..49]);
        server_auth.copy_from_slice(&reply[49..81]);

        let ecdh = x25519_dh(c_ephem_sk, &s_pk)?;
        let transcript = compute_transcript(&c_pk, c_nonce, &s_pk, &s_nonce);
        let (keys, expected_server_auth, client_auth) =
            derive_session_material(&ecdh, psk, &transcript);

        if !constant_time_eq_32(&server_auth, &expected_server_auth) {
            return Err(SessionError::AuthFailed);
        }

        self.keys = Some(keys);
        self.tx_counter = 0;
        self.rx_counter = 0;

        let mut msg = [0u8; 33];
        msg[0] = MSG_CLIENT_AUTH;
        msg[1..33].copy_from_slice(&client_auth);
        Ok(msg)
    }

    pub fn encrypt_client_data(
        &mut self,
        plain: &[u8],
        out_frame: &mut [u8],
    ) -> Result<usize, SessionError> {
        let keys = self.keys.as_ref().ok_or(SessionError::InvalidState)?;
        self.tx_counter += 1;
        Ok(encrypt_frame(
            &keys.c2s_key,
            DIR_CLIENT_TO_SERVER,
            MSG_CLIENT_DATA,
            self.tx_counter,
            plain,
            out_frame,
        )?)
    }

    pub fn decrypt_server_data(
        &mut self,
        frame: &[u8],
        out_plain: &mut [u8],
    ) -> Result<usize, SessionError> {
        let keys = self.keys.as_ref().ok_or(SessionError::InvalidState)?;
        Ok(decrypt_frame(
            &keys.s2c_key,
            DIR_SERVER_TO_CLIENT,
            MSG_SERVER_DATA,
            &mut self.rx_counter,
            frame,
            out_plain,
        )?)
    }
}
