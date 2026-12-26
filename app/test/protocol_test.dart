import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/protocol/crypto.dart';
import 'package:ghost_app/protocol/framing.dart';
import 'package:ghost_app/protocol/ghost_session.dart';

Uint8List _hexToBytes(String hex) {
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String _bytesToHex(List<int> bytes) {
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

void main() {
  test('Chunk framing roundtrip across MTU 20 and 244', () {
    final msg = Uint8List.fromList(List.generate(413, (i) => (i * 37 + 13) & 0xFF));
    for (final mtu in [20, 23, 64, 244]) {
      final chunks = GhostFraming.encodeChunks(msg, mtu);
      final reassembler = ChunkReassembler();
      Uint8List? done;
      for (final c in chunks) {
        expect(c.length <= mtu, isTrue);
        done = reassembler.feed(c);
      }
      expect(done, equals(msg));
    }
  });

  test('Matches deterministic Rust ghost-proto cryptographic test vectors', () async {
    final phonePairSk = _hexToBytes(
      '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20',
    );
    final espPairSk = _hexToBytes(
      '2122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f40',
    );

    final phoneKp = await GhostCrypto.x25519KeyPairFromSeed(phonePairSk);
    final espKp = await GhostCrypto.x25519KeyPairFromSeed(espPairSk);
    final phonePk = await GhostCrypto.x25519PublicBytes(phoneKp);
    final espPk = await GhostCrypto.x25519PublicBytes(espKp);

    final pairEcdh = await GhostCrypto.x25519Dh(phoneKp, espPk);
    final pairing = await GhostCrypto.derivePairingMaterial(
      ecdh: pairEcdh,
      phonePk: phonePk,
      espPk: espPk,
    );

    expect(pairing.sasCode, '017518');
    expect(
      _bytesToHex(pairing.pairingKey),
      '5b3f5a318693989137e2927a95943aa8c631272ddc7e013008edf30db0446800',
    );

    final cKp = await GhostCrypto.x25519KeyPairFromSeed(List.filled(32, 0x41));
    final sKp = await GhostCrypto.x25519KeyPairFromSeed(List.filled(32, 0x51));
    final cNonce = Uint8List.fromList(List.filled(16, 0x71));
    final sNonce = Uint8List.fromList(List.filled(16, 0x81));

    final cPk = await GhostCrypto.x25519PublicBytes(cKp);
    final sPk = await GhostCrypto.x25519PublicBytes(sKp);
    final sessEcdh = await GhostCrypto.x25519Dh(cKp, sPk);
    final transcript = await GhostCrypto.computeTranscript(
      cPk: cPk,
      cNonce: cNonce,
      sPk: sPk,
      sNonce: sNonce,
    );
    final session = await GhostCrypto.deriveSessionMaterial(
      ecdh: sessEcdh,
      pairingKey: pairing.pairingKey,
      transcript: transcript,
    );

    expect(
      _bytesToHex(session.c2sKey),
      'e044575f1dbf8fb2467fcd480191aeb935f47f427e3e22d6280bb72ea5c37f7d',
    );
    expect(
      _bytesToHex(session.s2cKey),
      '27945322a4a865fd2061c8af2c899cc0218030a3d679a03a7f839c9daa988320',
    );
    expect(
      _bytesToHex(session.serverAuth),
      '324f5db27b5fb015cf358410c3c3428f2c09723410b5ab4ce491c178d91a088b',
    );
    expect(
      _bytesToHex(session.clientAuth),
      'a34f018318ab0b414d30514f7cbf22d10b5db0a926d887635702ae24b43e9171',
    );

    final frame1 = await GhostCrypto.encryptFrame(
      key: session.c2sKey,
      direction: GhostProtoConst.dirClientToServer,
      msgType: GhostProtoConst.msgClientData,
      counter: 1,
      plaintext: Uint8List.fromList([0x02]),
    );
    expect(
      _bytesToHex(frame1),
      '1001000000000000008c8afffc2b214aeb44b6351d6009249337',
    );

    final (plain, rxCounter) = await GhostCrypto.decryptFrame(
      key: session.c2sKey,
      direction: GhostProtoConst.dirClientToServer,
      expectedMsgType: GhostProtoConst.msgClientData,
      lastRxCounter: 0,
      frame: frame1,
    );
    expect(rxCounter, 1);
    expect(plain, equals([0x02]));

    final keyId = await GhostCrypto.computeKeyId(pairing.pairingKey);
    expect(_bytesToHex(keyId), 'bba3d1667274d272');
  });

  test('Decodes paired devices page and USB identity responses', () {
    final usb = GhostSessionClient.decodeUsbIdentityResponse(
      Uint8List.fromList([0x8E, 1, 1]),
    );
    expect(usb.isStealth, isTrue);
    expect(usb.hideFidoInStealth, isTrue);

    final kid1 = [1, 2, 3, 4, 5, 6, 7, 8];
    final name1 = utf8.encode('Pixel 9');
    final rsp = Uint8List.fromList([
      0x8D, // RSP_PAIRED_DEVICES
      1, // total
      60, // max slots
      0, // offset
      ...kid1, // current key_id
      1, // count
      ...kid1,
      name1.length,
      ...name1,
    ]);
    final page = GhostSessionClient.decodePairedDevicesResponse(rsp);
    expect(page.totalCount, 1);
    expect(page.maxSlots, 60);
    expect(page.items.length, 1);
    expect(page.items.first.name, 'Pixel 9');
    expect(page.items.first.isCurrent, isTrue);
  });
}
