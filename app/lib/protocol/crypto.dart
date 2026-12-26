import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class GhostProtoConst {
  static const String serviceUuid = '67686f73-7401-4000-8000-000000000001';
  static const String rxCharUuid = '67686f73-7401-4000-8000-000000000002';
  static const String txCharUuid = '67686f73-7401-4000-8000-000000000003';

  static const int msgClientHello = 0x01;
  static const int msgServerHello = 0x02;
  static const int msgClientAuth = 0x03;
  static const int msgAuthResult = 0x04;

  static const int msgClientData = 0x10;
  static const int msgServerData = 0x11;

  static const int msgPairHello = 0x20;
  static const int msgPairReply = 0x21;
  static const int msgPairComplete = 0x22;

  static const int dirClientToServer = 0x01;
  static const int dirServerToClient = 0x02;

  static const int authStatusOk = 0x00;
  static const int authStatusFailed = 0x01;
  static const int authStatusNotPaired = 0x02;

  static const int pairStatusOk = 0x00;
  static const int pairStatusCancelled = 0x01;
}

class PairingDerived {
  const PairingDerived({required this.sasCode, required this.pairingKey});

  final String sasCode;
  final Uint8List pairingKey;
}

class SessionDerived {
  const SessionDerived({
    required this.c2sKey,
    required this.s2cKey,
    required this.serverAuth,
    required this.clientAuth,
  });

  final Uint8List c2sKey;
  final Uint8List s2cKey;
  final Uint8List serverAuth;
  final Uint8List clientAuth;
}

class GhostCrypto {
  static final X25519 _x25519 = X25519();
  static final Sha256 _sha256 = Sha256();
  static final Hmac _hmacSha256 = Hmac.sha256();
  static final Hkdf _hkdfSha256 = Hkdf(hmac: _hmacSha256, outputLength: 32);
  static final Hkdf _hkdfSha256_64 = Hkdf(hmac: _hmacSha256, outputLength: 64);
  static final Chacha20 _aead = Chacha20.poly1305Aead();
  static final Random _rng = Random.secure();

  static Uint8List randomBytes(int len) {
    final out = Uint8List(len);
    for (var i = 0; i < len; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }

  static Future<SimpleKeyPair> generateX25519KeyPair() async {
    return _x25519.newKeyPair();
  }

  static Future<SimpleKeyPair> x25519KeyPairFromSeed(List<int> seed32) async {
    return _x25519.newKeyPairFromSeed(seed32);
  }

  static Future<Uint8List> x25519PublicBytes(SimpleKeyPair kp) async {
    final pub = await kp.extractPublicKey();
    return Uint8List.fromList(pub.bytes);
  }

  static Future<Uint8List> x25519Dh(
    SimpleKeyPair localKeyPair,
    List<int> peerPublicBytes,
  ) async {
    final peerPub = SimplePublicKey(peerPublicBytes, type: KeyPairType.x25519);
    final secret = await _x25519.sharedSecretKey(
      keyPair: localKeyPair,
      remotePublicKey: peerPub,
    );
    final bytes = Uint8List.fromList(await secret.extractBytes());
    var allZero = true;
    for (final b in bytes) {
      if (b != 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) {
      throw StateError('Non-contributory X25519 shared secret');
    }
    return bytes;
  }

  static Future<PairingDerived> derivePairingMaterial({
    required Uint8List ecdh,
    required Uint8List phonePk,
    required Uint8List espPk,
  }) async {
    final hashInput = Uint8List.fromList([
      ...utf8.encode('GHOST-PAIR-v1'),
      ...phonePk,
      ...espPk,
    ]);
    final pairHash = Uint8List.fromList((await _sha256.hash(hashInput)).bytes);

    final sasRaw = (pairHash[0] << 24) |
        (pairHash[1] << 16) |
        (pairHash[2] << 8) |
        pairHash[3];
    final sasNum = sasRaw % 1000000;
    final sasCode = sasNum.toString().padLeft(6, '0');

    final pskSecret = await _hkdfSha256.deriveKey(
      secretKey: SecretKey(ecdh),
      nonce: pairHash,
      info: utf8.encode('GHOST-PSK-v1'),
    );
    final psk = Uint8List.fromList(await pskSecret.extractBytes());

    return PairingDerived(sasCode: sasCode, pairingKey: psk);
  }

  static Future<Uint8List> computeTranscript({
    required Uint8List cPk,
    required Uint8List cNonce,
    required Uint8List sPk,
    required Uint8List sNonce,
  }) async {
    final input = Uint8List.fromList([
      ...utf8.encode('GHOST-v1'),
      ...cPk,
      ...cNonce,
      ...sPk,
      ...sNonce,
    ]);
    return Uint8List.fromList((await _sha256.hash(input)).bytes);
  }

  static Future<SessionDerived> deriveSessionMaterial({
    required Uint8List ecdh,
    required Uint8List pairingKey,
    required Uint8List transcript,
  }) async {
    final ikm = Uint8List.fromList([...ecdh, ...pairingKey]);
    final okmSecret = await _hkdfSha256_64.deriveKey(
      secretKey: SecretKey(ikm),
      nonce: transcript,
      info: utf8.encode('GHOST-SESSION-v1'),
    );
    ikm.fillRange(0, ikm.length, 0);

    final okm = Uint8List.fromList(await okmSecret.extractBytes());
    final c2sKey = Uint8List.fromList(okm.sublist(0, 32));
    final s2cKey = Uint8List.fromList(okm.sublist(32, 64));
    okm.fillRange(0, okm.length, 0);

    final serverAuth = await _computeAuthMac(pairingKey, 0x53, transcript); // 'S'
    final clientAuth = await _computeAuthMac(pairingKey, 0x43, transcript); // 'C'

    return SessionDerived(
      c2sKey: c2sKey,
      s2cKey: s2cKey,
      serverAuth: serverAuth,
      clientAuth: clientAuth,
    );
  }

  static Future<Uint8List> _computeAuthMac(
    Uint8List pairingKey,
    int roleByte,
    Uint8List transcript,
  ) async {
    final mac = await _hmacSha256.calculateMac(
      [roleByte, ...transcript],
      secretKey: SecretKey(pairingKey),
    );
    return Uint8List.fromList(mac.bytes);
  }

  static Future<Uint8List> computeKeyId(Uint8List pairingKey) async {
    final input = Uint8List.fromList([
      ...utf8.encode('GHOST-KEYID-v1'),
      ...pairingKey,
    ]);
    final digest = await _sha256.hash(input);
    return Uint8List.fromList(digest.bytes.sublist(0, 8));
  }

  static bool constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static Uint8List _u64Le(int v) {
    final bd = ByteData(8)..setUint64(0, v, Endian.little);
    return bd.buffer.asUint8List();
  }

  static int _readU64Le(List<int> bytes, int offset) {
    final bd = ByteData.sublistView(Uint8List.fromList(bytes), offset, offset + 8);
    return bd.getUint64(0, Endian.little);
  }

  static Uint8List _makeNonce(int direction, int counter) {
    final nonce = Uint8List(12);
    nonce[0] = direction;
    nonce.setRange(4, 12, _u64Le(counter));
    return nonce;
  }

  static Future<Uint8List> encryptFrame({
    required Uint8List key,
    required int direction,
    required int msgType,
    required int counter,
    required Uint8List plaintext,
  }) async {
    final counterLe = _u64Le(counter);
    final aad = Uint8List.fromList([msgType, ...counterLe]);
    final nonce = _makeNonce(direction, counter);

    final box = await _aead.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: nonce,
      aad: aad,
    );

    return Uint8List.fromList([
      msgType,
      ...counterLe,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
  }

  static Future<(Uint8List plaintext, int counter)> decryptFrame({
    required Uint8List key,
    required int direction,
    required int expectedMsgType,
    required int lastRxCounter,
    required Uint8List frame,
  }) async {
    if (frame.length < 9 + 16 || frame[0] != expectedMsgType) {
      throw const FormatException('Invalid encrypted frame header');
    }
    final counter = _readU64Le(frame, 1);
    if (counter <= 0 || counter <= lastRxCounter) {
      throw StateError('Replay or invalid frame counter');
    }

    final aad = frame.sublist(0, 9);
    final cipherText = frame.sublist(9, frame.length - 16);
    final tagBytes = frame.sublist(frame.length - 16);
    final nonce = _makeNonce(direction, counter);

    final plain = await _aead.decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(tagBytes)),
      secretKey: SecretKey(key),
      aad: aad,
    );
    return (Uint8List.fromList(plain), counter);
  }
}
