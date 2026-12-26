use ghost_proto::cbor::{CborReader, CborWriter};
use ghost_proto::command::{
    decode_command, decode_response, encode_ack, encode_consumer_key, encode_drive_state,
    encode_fido_cred_empty, encode_fido_cred_response, encode_fido_info_response,
    encode_fido_prompt, encode_fido_slots_response, encode_fido_state_response,
    encode_jiggler_state_response, encode_led_config_response, encode_mouse_report,
    encode_ota_info_response, encode_sector_data_response, encode_set_jiggler,
    encode_set_led_config, encode_set_mouse_enabled, encode_type_keystrokes, AckResponse,
    AckStatus, Command, DriveMode, DriveState, FidoAction, FidoDecision, FidoInfo, FidoPrompt,
    JigglerConfig, Keystroke, LedConfig, LedMode, MouseReport, OtaInfo, Response,
    CMD_FIDO_DELETE_CRED, CMD_FIDO_EXPORT_STATE, CMD_FIDO_IMPORT_CRED, CMD_FIDO_IMPORT_STATE,
    CMD_FIDO_LIST_SLOTS, CMD_FIDO_READ_CRED, CMD_FIDO_SET_PIN, CMD_FIDO_SET_UV_CONFIG,
    CMD_OTA_ABORT, CMD_OTA_BEGIN, CMD_OTA_CHUNK, CMD_OTA_FINISH, CMD_OTA_INFO, CMD_RESET_DONGLE,
    CMD_TYPE_KEYSTROKES, RESET_FLAG_FIDO, RESET_FLAG_PAIRING, RSP_FIDO_CRED, RSP_FIDO_SLOTS,
    RSP_FIDO_STATE, SECTOR_SIZE,
};
use ghost_proto::crypto::{
    compute_transcript, derive_pairing_material, derive_session_material, encrypt_frame,
    x25519_dh, x25519_public_key, CryptoError, DIR_CLIENT_TO_SERVER, MSG_CLIENT_DATA,
};
use ghost_proto::framing::{encode_chunks, ChunkReassembler, FramingError, MAX_MSG_LEN};
use ghost_proto::session::{ClientSession, ServerSession, SessionError};
use heapless::{String as HeaplessString, Vec};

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
    println!("KEY_ID={}", hex(&ghost_proto::crypto::compute_key_id(&psk.0)));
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

#[test]
fn mouse_consumer_and_jiggler_roundtrip() {
    let report = MouseReport {
        buttons: 0x05,
        dx: -18,
        dy: 42,
        wheel: -3,
        pan: 2,
    };
    let mouse_cmd = encode_mouse_report(&report);
    assert_eq!(decode_command(&mouse_cmd).unwrap(), Command::MouseReport(report));

    let media_cmd = encode_consumer_key(0x00CD);
    assert_eq!(decode_command(&media_cmd).unwrap(), Command::ConsumerKey(0x00CD));

    let jiggler = JigglerConfig {
        enabled: true,
        interval_secs: 45,
    };
    let set_jig = encode_set_jiggler(&jiggler);
    assert_eq!(decode_command(&set_jig).unwrap(), Command::SetJiggler(jiggler));
    assert_eq!(decode_command(&[0x09]).unwrap(), Command::GetJiggler);

    let rsp_jig = encode_jiggler_state_response(&jiggler);
    assert_eq!(
        decode_response(&rsp_jig).unwrap(),
        Response::JigglerState(jiggler)
    );
}

#[test]
fn cbor_and_fido_drive_roundtrip() {
    let mut cbor_buf = [0u8; 128];
    let mut w = CborWriter::new(&mut cbor_buf);
    w.write_map_header(3).unwrap();
    w.write_int(1).unwrap();
    w.write_text("github.com").unwrap();
    w.write_int(-7).unwrap();
    w.write_bool(true).unwrap();
    w.write_text("id").unwrap();
    w.write_bytes(&[0xAA, 0xBB, 0xCC]).unwrap();
    let written_len = w.len();

    let mut r = CborReader::new(&cbor_buf[..written_len]);
    assert_eq!(r.read_map_header().unwrap(), 3);
    assert_eq!(r.read_int().unwrap(), 1);
    assert_eq!(r.read_text().unwrap(), "github.com");
    assert_eq!(r.read_int().unwrap(), -7);
    assert!(r.read_bool().unwrap());
    assert_eq!(r.read_text().unwrap(), "id");
    assert_eq!(r.read_bytes().unwrap(), &[0xAA, 0xBB, 0xCC]);

    // FIDO & Drive command decoding
    assert_eq!(
        decode_command(&[0x0A, 0x00]).unwrap(),
        Command::FidoResponse(FidoDecision::Denied)
    );
    assert_eq!(
        decode_command(&[0x0A, 0x01]).unwrap(),
        Command::FidoResponse(FidoDecision::ApprovedUp)
    );
    assert_eq!(
        decode_command(&[0x0A, 0x02]).unwrap(),
        Command::FidoResponse(FidoDecision::ApprovedUv)
    );
    assert_eq!(
        decode_command(&[0x0B, 0x02, 0x80, 0x00]).unwrap(),
        Command::SetDriveMode {
            mode: DriveMode::DirectWifi,
            disk_size_mb: 128
        }
    );
    assert_eq!(
        decode_command(&[0x0D, 0x05, 0x00, 0x00, 0x00]).unwrap(),
        Command::StorageReadSector(5)
    );
    assert_eq!(
        decode_command(&encode_set_mouse_enabled(true)).unwrap(),
        Command::SetMouseEnabled(true)
    );
    assert_eq!(
        decode_command(&encode_set_mouse_enabled(false)).unwrap(),
        Command::SetMouseEnabled(false)
    );
    assert_eq!(
        decode_command(&[CMD_FIDO_READ_CRED, 7]).unwrap(),
        Command::FidoReadCred(7)
    );
    assert_eq!(
        decode_command(&[CMD_FIDO_LIST_SLOTS]).unwrap(),
        Command::FidoListSlots
    );
    assert_eq!(
        decode_command(&[CMD_FIDO_DELETE_CRED, 12]).unwrap(),
        Command::FidoDeleteCred(12)
    );
    assert_eq!(
        decode_command(&[CMD_FIDO_EXPORT_STATE]).unwrap(),
        Command::FidoExportState
    );
    let mut import_state = [0u8; 38];
    import_state[0] = CMD_FIDO_IMPORT_STATE;
    import_state[1..33].copy_from_slice(&[0xAAu8; 32]);
    import_state[33..37].copy_from_slice(&77u32.to_le_bytes());
    import_state[37] = 1;
    assert_eq!(
        decode_command(&import_state).unwrap(),
        Command::FidoImportState {
            master_secret: [0xAAu8; 32],
            sign_counter: 77,
            clear_creds: true,
        }
    );
    let mut import_cred = std::vec![CMD_FIDO_IMPORT_CRED];
    import_cred.extend_from_slice(&[0x11u8; 32]);
    import_cred.extend_from_slice(&[0x22u8; 16]);
    import_cred.push(2);
    import_cred.extend_from_slice(b"u1");
    import_cred.push(10);
    import_cred.extend_from_slice(b"github.com");
    import_cred.push(7);
    import_cred.extend_from_slice(b"skardis");
    assert_eq!(
        decode_command(&import_cred).unwrap(),
        Command::FidoImportCred {
            rp_id_hash: [0x11u8; 32],
            cred_nonce: [0x22u8; 16],
            user_id: b"u1",
            rp_id: b"github.com",
            user_name: b"skardis",
        }
    );
    assert_eq!(
        decode_command(&[CMD_RESET_DONGLE, RESET_FLAG_PAIRING | RESET_FLAG_FIDO]).unwrap(),
        Command::ResetDongle(RESET_FLAG_PAIRING | RESET_FLAG_FIDO)
    );

    // New FIDO response encoders
    let mut slots_buf: Vec<u8, 64> = Vec::new();
    encode_fido_slots_response(50, &[0, 3, 49], &mut slots_buf).unwrap();
    assert_eq!(slots_buf.as_slice(), &[RSP_FIDO_SLOTS, 50, 3, 0, 3, 49]);
    assert_eq!(encode_fido_cred_empty(4), [RSP_FIDO_CRED, 4, 0]);
    let mut cred_buf: Vec<u8, 256> = Vec::new();
    encode_fido_cred_response(
        2,
        &[0x33u8; 32],
        &[0x44u8; 16],
        b"uid",
        b"example.com",
        b"alice",
        &mut cred_buf,
    )
    .unwrap();
    assert_eq!(cred_buf[0], RSP_FIDO_CRED);
    assert_eq!(cred_buf[1], 2);
    assert_eq!(cred_buf[2], 1);
    let state_rsp = encode_fido_state_response(&[0x55u8; 32], 99);
    assert_eq!(state_rsp[0], RSP_FIDO_STATE);
    assert_eq!(&state_rsp[1..33], &[0x55u8; 32]);
    assert_eq!(
        u32::from_le_bytes([state_rsp[33], state_rsp[34], state_rsp[35], state_rsp[36]]),
        99
    );

    // Response roundtrips
    let mut rp_id = HeaplessString::new();
    let _ = rp_id.push_str("github.com");
    let mut user_name = HeaplessString::new();
    let _ = user_name.push_str("skardis");
    let prompt = FidoPrompt {
        action: FidoAction::MakeCredential,
        rp_id,
        user_name,
        uv_required: true,
    };
    let mut msg_buf: Vec<u8, 256> = Vec::new();
    encode_fido_prompt(&prompt, &mut msg_buf).unwrap();
    assert_eq!(
        decode_response(&msg_buf).unwrap(),
        Response::FidoPrompt(prompt)
    );
    let dismiss_prompt = FidoPrompt {
        action: FidoAction::Dismiss,
        rp_id: HeaplessString::new(),
        user_name: HeaplessString::new(),
        uv_required: false,
    };
    encode_fido_prompt(&dismiss_prompt, &mut msg_buf).unwrap();
    assert_eq!(
        decode_response(&msg_buf).unwrap(),
        Response::FidoPrompt(dismiss_prompt)
    );

    let mut ssid = HeaplessString::new();
    let _ = ssid.push_str("GHOST-CA78");
    let mut pass = HeaplessString::new();
    let _ = pass.push_str("secretpass123456");
    let dstate = DriveState {
        mode: DriveMode::DirectWifi,
        mounted: true,
        wifi_ready: true,
        disk_sectors: 131072,
        ssid,
        pass,
        token: [0x5Au8; 16],
    };
    encode_drive_state(&dstate, &mut msg_buf).unwrap();
    assert_eq!(
        decode_response(&msg_buf).unwrap(),
        Response::DriveState(dstate)
    );

    let info = FidoInfo {
        resident_count: 3,
        max_resident: 50,
        sign_counter: 42,
        pin_set: true,
        pin_retries: 7,
        biometric_uv_enabled: true,
    };
    let info_bytes = encode_fido_info_response(&info);
    assert_eq!(info_bytes.len(), 10);
    assert_eq!(decode_response(&info_bytes).unwrap(), Response::FidoInfo(info));

    // v1.6 FIDO PIN / UV config & OTA commands/responses
    assert_eq!(
        decode_command(&[CMD_FIDO_SET_PIN, 0]).unwrap(),
        Command::FidoSetPin(b"")
    );
    assert_eq!(
        decode_command(&[CMD_FIDO_SET_PIN, 4, b'1', b'2', b'3', b'4']).unwrap(),
        Command::FidoSetPin(b"1234")
    );
    assert!(decode_command(&[CMD_FIDO_SET_PIN, 2, b'1', b'2']).is_err());
    assert_eq!(
        decode_command(&[CMD_FIDO_SET_UV_CONFIG, 1]).unwrap(),
        Command::FidoSetUvConfig(true)
    );
    assert_eq!(decode_command(&[CMD_OTA_INFO]).unwrap(), Command::OtaInfo);
    let mut ota_begin = std::vec![CMD_OTA_BEGIN];
    ota_begin.extend_from_slice(&900_000u32.to_le_bytes());
    ota_begin.extend_from_slice(&[0x77u8; 32]);
    assert_eq!(
        decode_command(&ota_begin).unwrap(),
        Command::OtaBegin {
            total_size: 900_000,
            sha256: [0x77u8; 32],
        }
    );
    let mut ota_chunk = std::vec![CMD_OTA_CHUNK];
    ota_chunk.extend_from_slice(&512u32.to_le_bytes());
    ota_chunk.extend_from_slice(&[0xE9, 0x01, 0x02]);
    assert_eq!(
        decode_command(&ota_chunk).unwrap(),
        Command::OtaChunk {
            offset: 512,
            data: &[0xE9, 0x01, 0x02],
        }
    );
    assert_eq!(decode_command(&[CMD_OTA_FINISH]).unwrap(), Command::OtaFinish);
    assert_eq!(decode_command(&[CMD_OTA_ABORT]).unwrap(), Command::OtaAbort);

    let ota_info = OtaInfo {
        ota_supported: true,
        active_slot: 0,
        board_id: 1,
        max_slot_size: 0x14_0000,
        fw_major: 0,
        fw_minor: 4,
        fw_patch: 2,
        min_app_major: 0,
        min_app_minor: 4,
        min_app_patch: 1,
    };
    let ota_info_bytes = encode_ota_info_response(&ota_info);
    assert_eq!(ota_info_bytes.len(), 14);
    assert_eq!(
        decode_response(&ota_info_bytes).unwrap(),
        Response::OtaInfo(ota_info)
    );

    // Legacy 12-byte RSP_OTA_INFO still decodes with patches = 0
    assert_eq!(
        decode_response(&ota_info_bytes[..12]).unwrap(),
        Response::OtaInfo(OtaInfo {
            fw_patch: 0,
            min_app_patch: 0,
            ..ota_info
        })
    );

    // Legacy 10-byte RSP_OTA_INFO still decodes with min_app = 0.0.0 and patches = 0
    assert_eq!(
        decode_response(&ota_info_bytes[..10]).unwrap(),
        Response::OtaInfo(OtaInfo {
            fw_patch: 0,
            min_app_major: 0,
            min_app_minor: 0,
            min_app_patch: 0,
            ..ota_info
        })
    );

    // Client version negotiation & compatibility gate (legacy 3-byte and new 4-byte)
    let ver_cmd = ghost_proto::command::encode_set_client_version(0, 4);
    assert_eq!(
        decode_command(&ver_cmd).unwrap(),
        Command::SetClientVersion {
            app_major: 0,
            app_minor: 4,
            app_patch: 0,
        }
    );
    assert_eq!(
        decode_command(&[ghost_proto::command::CMD_SET_CLIENT_VERSION, 0, 4, 2]).unwrap(),
        Command::SetClientVersion {
            app_major: 0,
            app_minor: 4,
            app_patch: 2,
        }
    );
    assert_eq!(
        AckStatus::from_u8(0x05),
        Some(AckStatus::IncompatibleVersion)
    );

    let mut srv = ServerSession::new();
    assert!(!srv.is_client_app_compatible());
    srv.set_client_app_version(0, 3, 2);
    assert!(!srv.is_client_app_compatible());
    srv.set_client_app_version(0, 4, 0);
    assert!(srv.is_client_app_compatible());
    srv.set_client_app_version(0, 4, 1);
    assert!(srv.is_client_app_compatible());
    srv.set_client_app_version(1, 0, 0);
    assert!(srv.is_client_app_compatible());

    // Mouse config command roundtrip
    let mc1 = ghost_proto::command::encode_set_mouse_config(true, false);
    assert_eq!(
        decode_command(&mc1).unwrap(),
        Command::SetMouseConfig {
            smoothing: true,
            low_latency: false,
        }
    );
    let mc2 = ghost_proto::command::encode_set_mouse_config(false, true);
    assert_eq!(
        decode_command(&mc2).unwrap(),
        Command::SetMouseConfig {
            smoothing: false,
            low_latency: true,
        }
    );

    // Diagnostics log commands and response roundtrip
    let gd = ghost_proto::command::encode_get_diag_log(512);
    assert_eq!(
        decode_command(&gd).unwrap(),
        Command::GetDiagLog { offset: 512 }
    );
    assert_eq!(
        decode_command(&[ghost_proto::command::CMD_CLEAR_DIAG_LOG]).unwrap(),
        Command::ClearDiagLog
    );
    let mut diag_buf: Vec<u8, 64> = Vec::new();
    ghost_proto::command::encode_diag_log_response(true, 1000, 512, b"crash", &mut diag_buf)
        .unwrap();
    assert_eq!(
        decode_response(&diag_buf).unwrap(),
        Response::DiagLog {
            has_crash: true,
            total_len: 1000,
            offset: 512,
            data: b"crash",
        }
    );

    let sec = [0x42u8; SECTOR_SIZE];
    let mut sec_buf: Vec<u8, 600> = Vec::new();
    encode_sector_data_response(19, &sec, &mut sec_buf).unwrap();
    match decode_response(&sec_buf).unwrap() {
        Response::SectorData { lba, data } => {
            assert_eq!(lba, 19);
            assert_eq!(data, &sec[..]);
        }
        _ => panic!("expected SectorData"),
    }
}

#[test]
fn multi_phone_client_hello_v2_and_commands_roundtrip() {
    let psk1 = [0x11u8; 32];
    let psk2 = [0x22u8; 32];
    let kid1 = ghost_proto::crypto::compute_key_id(&psk1);
    let kid2 = ghost_proto::crypto::compute_key_id(&psk2);
    assert_ne!(kid1, kid2);

    let c_sk = [0x01u8; 32];
    let s_sk = [0x02u8; 32];
    let c_nonce = [0x03u8; 16];
    let s_nonce = [0x04u8; 16];

    // 57-byte v2 ClientHello carries key_id
    let ch2 = ClientSession::build_client_hello_v2(&c_sk, &c_nonce, &psk2);
    assert_eq!(ch2.len(), 57);
    assert_eq!(ServerSession::extract_client_hello_key_id(&ch2), Some(kid2));

    let mut server = ServerSession::new();
    let mut client = ClientSession::new();
    let sh = server.on_client_hello(&ch2, Some(&psk2), s_sk, s_nonce).unwrap();
    let ca = client.process_server_hello(&c_sk, &c_nonce, &psk2, &sh).unwrap();
    assert_eq!(server.on_client_auth(&ca).unwrap(), [0x04, 0x00]);
    assert_eq!(server.active_key_id(), Some(kid2));

    // Legacy 49-byte ClientHello still works
    let ch1 = ClientSession::build_client_hello(&c_sk, &c_nonce);
    assert_eq!(ServerSession::extract_client_hello_key_id(&ch1), None);
    server.reset();
    assert_eq!(server.active_key_id(), None);
    let sh1 = server.on_client_hello(&ch1, Some(&psk1), s_sk, s_nonce).unwrap();
    let ca1 = client.process_server_hello(&c_sk, &c_nonce, &psk1, &sh1).unwrap();
    assert_eq!(server.on_client_auth(&ca1).unwrap(), [0x04, 0x00]);
    assert_eq!(server.active_key_id(), Some(kid1));

    // Command roundtrips
    let list = ghost_proto::command::encode_list_paired_devices(12);
    assert_eq!(
        decode_command(&list).unwrap(),
        Command::ListPairedDevices { offset: 12 }
    );

    let mut ren_buf: Vec<u8, 64> = Vec::new();
    ghost_proto::command::encode_rename_paired_device(&kid2, "My Tablet", &mut ren_buf).unwrap();
    match decode_command(&ren_buf).unwrap() {
        Command::RenamePairedDevice { key_id, name } => {
            assert_eq!(key_id, kid2);
            assert_eq!(name.as_str(), "My Tablet");
        }
        _ => panic!("expected RenamePairedDevice"),
    }

    let del = ghost_proto::command::encode_delete_paired_device(&kid1);
    assert_eq!(
        decode_command(&del).unwrap(),
        Command::DeletePairedDevice { key_id: kid1 }
    );

    assert_eq!(
        decode_command(&[ghost_proto::command::CMD_GET_USB_IDENTITY]).unwrap(),
        Command::GetUsbIdentity
    );

    let usb_cfg = ghost_proto::command::UsbIdentityConfig {
        profile: ghost_proto::command::UsbProfile::StealthKeyboard,
        hide_fido_in_stealth: true,
    };
    let set_usb = ghost_proto::command::encode_set_usb_identity(&usb_cfg);
    assert_eq!(
        decode_command(&set_usb).unwrap(),
        Command::SetUsbIdentity(usb_cfg)
    );
    let rsp_usb = ghost_proto::command::encode_usb_identity_response(&usb_cfg);
    assert_eq!(
        decode_response(&rsp_usb).unwrap(),
        Response::UsbIdentity(usb_cfg)
    );
}

fn hex(bytes: &[u8]) -> std::string::String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
