use ghost_proto::command::{
    decode_command, decode_response, encode_ack, encode_led_config_response,
    encode_set_led_config, encode_type_keystrokes, AckResponse, AckStatus, Command, Keystroke,
    LedConfig, LedMode, Response, CMD_TYPE_KEYSTROKES,
};
use ghost_proto::crypto::{
    compute_transcript, derive_pairing_material, derive_session_material, encrypt_frame,
    x25519_dh, x25519_public_key, CryptoError, DIR_CLIENT_TO_SERVER, MSG_CLIENT_DATA,
};
use ghost_proto::framing::{encode_chunks, ChunkReassembler, FramingError, MAX_MSG_LEN};
use ghost_proto::session::{ClientSession, ServerSession, SessionError};
use heapless::Vec;

#[test]
fn chunk_framing_roundtrip_multiple_mtus() {
    let mut payload = [0u8; 413];
    for (i, b) in payload.iter_mut().enumerate() {
        *b = (i * 37 + 13) as u8;
    }

    for mtu in [20usize, 23, 64, 244] {
        let mut chunks: std::vec::Vec<std::vec::Vec<u8>> = std::vec::Vec::new();
        encode_chunks::<(), _>(&payload, mtu, |chunk| {
            assert!(chunk.len() <= mtu);
            chunks.push(chunk.to_vec());
            Ok(())
        })
        .expect("encode chunks");

        let mut reassembler = ChunkReassembler::new();
        let mut done_len = None;
        for c in &chunks {
            if let Some(len) = reassembler.feed(c).expect("feed chunk") {
                done_len = Some(len);
            }
        }
        let len = done_len.expect("completed");
        assert_eq!(len, payload.len());
        assert_eq!(reassembler.message(len), &payload);
    }
}

#[test]
fn chunk_framing_rejects_bad_seq_and_overflow() {
    let payload = [0xAAu8; 60];
    let mut chunks: std::vec::Vec<std::vec::Vec<u8>> = std::vec::Vec::new();
    encode_chunks::<(), _>(&payload, 20, |c| {
        chunks.push(c.to_vec());
        Ok(())
    })
    .unwrap();
    assert!(chunks.len() >= 3);

    // Swap seq on 2nd chunk
    let mut r = ChunkReassembler::new();
    assert_eq!(r.feed(&chunks[0]).unwrap(), None);
    let mut bad = chunks[1].clone();
    bad[1] = 99;
    assert_eq!(r.feed(&bad), Err(FramingError::BadSequenceNumber));

    // Continuation without START
    let mut r2 = ChunkReassembler::new();
    assert_eq!(r2.feed(&chunks[1]), Err(FramingError::UnexpectedContinuation));
}

#[test]
fn full_pairing_handshake_and_encrypted_command_roundtrip() {
    let phone_pair_sk = [0x11u8; 32];
    let esp_pair_sk = [0x22u8; 32];

    let mut server = ServerSession::new();

    // Pairing rejected when not in pairing mode
    let pair_hello = ClientSession::build_pair_hello(&phone_pair_sk);
    assert_eq!(
        server.on_pair_hello(&pair_hello, false, esp_pair_sk),
        Err(SessionError::PairingNotActive)
    );

    // Pairing succeeds when in pairing mode
    let (esp_sas, pair_reply) = server
        .on_pair_hello(&pair_hello, true, esp_pair_sk)
        .expect("pair hello");
    let (phone_sas, phone_psk) =
        ClientSession::process_pair_reply(&phone_pair_sk, &pair_reply).expect("pair reply");
    assert_eq!(esp_sas, phone_sas);

    let (esp_psk, pair_complete) = server.confirm_pairing().expect("confirm pairing");
    assert_eq!(pair_complete, [0x22, 0x00]);
    assert_eq!(esp_psk, phone_psk.0);

    // Now perform authenticated session handshake
    let c_sk = [0x33u8; 32];
    let c_nonce = [0x44u8; 16];
    let s_sk = [0x55u8; 32];
    let s_nonce = [0x66u8; 16];

    let mut client = ClientSession::new();
    let client_hello = ClientSession::build_client_hello(&c_sk, &c_nonce);
    let server_hello = server
        .on_client_hello(&client_hello, Some(&esp_psk), s_sk, s_nonce)
        .expect("server hello");
    let client_auth = client
        .process_server_hello(&c_sk, &c_nonce, &phone_psk.0, &server_hello)
        .expect("client verify server hello");
    let auth_res = server.on_client_auth(&client_auth).expect("auth result");
    assert_eq!(auth_res, [0x04, 0x00]);
    assert!(server.is_authenticated());

    // Encrypt TYPE_KEYSTROKES command
    let keystrokes = [
        Keystroke { modifier: 0x02, keycode: 0x04 }, // 'A'
        Keystroke { modifier: 0xFF, keycode: 20 },   // pause 200ms
        Keystroke { modifier: 0x00, keycode: 0x28 }, // Enter
    ];
    let mut cmd_buf: Vec<u8, MAX_MSG_LEN> = Vec::new();
    encode_type_keystrokes(12, &keystrokes, &mut cmd_buf).unwrap();

    let mut frame = [0u8; MAX_MSG_LEN];
    let frame_len = client.encrypt_client_data(&cmd_buf, &mut frame).unwrap();

    // Replay check: server decrypts once, rejects second identical frame
    let mut plain = [0u8; MAX_MSG_LEN];
    let plain_len = server
        .decrypt_client_data(&frame[..frame_len], &mut plain)
        .unwrap();
    assert_eq!(
        server.decrypt_client_data(&frame[..frame_len], &mut plain),
        Err(SessionError::Crypto(CryptoError::ReplayDetected))
    );

    // Tamper check on next frame
    let frame2_len = client.encrypt_client_data(&cmd_buf, &mut frame).unwrap();
    frame[frame2_len - 1] ^= 0x01;
    let mut tamper_plain = [0u8; MAX_MSG_LEN];
    assert_eq!(
        server.decrypt_client_data(&frame[..frame2_len], &mut tamper_plain),
        Err(SessionError::Crypto(CryptoError::DecryptionFailed))
    );

    match decode_command(&plain[..plain_len]).unwrap() {
        Command::TypeKeystrokes {
            delay_ms,
            raw_pairs,
            count,
        } => {
            assert_eq!(delay_ms, 12);
            assert_eq!(count, 3);
            assert_eq!(raw_pairs, &[0x02, 0x04, 0xFF, 20, 0x00, 0x28]);
        }
        _ => panic!("expected TypeKeystrokes"),
    }

    // Server sends ACK back
    let ack_bytes = encode_ack(AckResponse {
        cmd_type: CMD_TYPE_KEYSTROKES,
        status: AckStatus::Ok,
        usb_ready: true,
        fw_major: 1,
        fw_minor: 0,
    });
    let mut rsp_frame = [0u8; 128];
    let rsp_len = server.encrypt_server_data(&ack_bytes, &mut rsp_frame).unwrap();
    let mut rsp_plain = [0u8; 128];
    let rsp_plain_len = client
        .decrypt_server_data(&rsp_frame[..rsp_len], &mut rsp_plain)
        .unwrap();
    assert_eq!(
        decode_response(&rsp_plain[..rsp_plain_len]).unwrap(),
        Response::Ack(AckResponse {
            cmd_type: CMD_TYPE_KEYSTROKES,
            status: AckStatus::Ok,
            usb_ready: true,
            fw_major: 1,
            fw_minor: 0,
        })
    );
}

#[test]
fn wrong_pairing_key_is_rejected() {
    let mut server = ServerSession::new();
    let mut client = ClientSession::new();
    let psk_server = [0xAAu8; 32];
    let psk_wrong = [0xBBu8; 32];
    let c_sk = [0x01u8; 32];
    let s_sk = [0x02u8; 32];
    let c_nonce = [0x03u8; 16];
    let s_nonce = [0x04u8; 16];

    let ch = ClientSession::build_client_hello(&c_sk, &c_nonce);
    let sh = server
        .on_client_hello(&ch, Some(&psk_server), s_sk, s_nonce)
        .unwrap();
    assert_eq!(
        client.process_server_hello(&c_sk, &c_nonce, &psk_wrong, &sh),
        Err(SessionError::AuthFailed)
    );
}

#[test]
fn deterministic_test_vector_for_dart_cross_check() {
    // Fixed private keys & nonces used in app/test/protocol_test.dart
    let phone_pair_sk = [
        0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
        0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1e,
        0x1f, 0x20,
    ];
    let esp_pair_sk = [
        0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x2b, 0x2c, 0x2d, 0x2e, 0x2f,
        0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e,
        0x3f, 0x40,
    ];

    let phone_pk = x25519_public_key(&phone_pair_sk);
    let esp_pk = x25519_public_key(&esp_pair_sk);
    let ecdh = x25519_dh(&phone_pair_sk, &esp_pk).unwrap();
    let (sas, psk) = derive_pairing_material(&ecdh, &phone_pk, &esp_pk);

    let c_sk = [0x41u8; 32];
    let s_sk = [0x51u8; 32];
    let c_nonce = [0x71u8; 16];
    let s_nonce = [0x81u8; 16];
    let c_pk = x25519_public_key(&c_sk);
    let s_pk = x25519_public_key(&s_sk);
    let sess_ecdh = x25519_dh(&c_sk, &s_pk).unwrap();
    let transcript = compute_transcript(&c_pk, &c_nonce, &s_pk, &s_nonce);
    let (keys, server_auth, client_auth) =
        derive_session_material(&sess_ecdh, &psk.0, &transcript);

    let mut frame = [0u8; 64];
    let frame_len = encrypt_frame(
        &keys.c2s_key,
        DIR_CLIENT_TO_SERVER,
        MSG_CLIENT_DATA,
        1,
        &[0x02],
        &mut frame,
    )
    .unwrap();

    println!("SAS={:06}", sas);
    println!("PSK={}", hex(&psk.0));
    println!("C2S={}", hex(&keys.c2s_key));
    println!("S2C={}", hex(&keys.s2c_key));
    println!("SERVER_AUTH={}", hex(&server_auth));
    println!("CLIENT_AUTH={}", hex(&client_auth));
    println!("FRAME1={}", hex(&frame[..frame_len]));
}

#[test]
fn led_config_command_and_response_roundtrip() {
    let mut cfg = LedConfig::default();
    cfg.mode = LedMode::ActivityOnly;
    cfg.brightness = 75;
    cfg.colors[3] = [0x11, 0x22, 0x33];

    let cmd_bytes = encode_set_led_config(&cfg);
    assert_eq!(decode_command(&cmd_bytes).unwrap(), Command::SetLedConfig(cfg));
    assert_eq!(decode_command(&[0x05]).unwrap(), Command::GetLedConfig);

    let rsp_bytes = encode_led_config_response(&cfg);
    assert_eq!(decode_response(&rsp_bytes).unwrap(), Response::LedConfig(cfg));
}

fn hex(bytes: &[u8]) -> std::string::String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
