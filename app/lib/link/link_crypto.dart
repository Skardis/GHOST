import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../hid/keymap.dart';
import '../protocol/crypto.dart';
import 'link_models.dart';

class LinkMsgType {
  static const int typeKeystrokes = 0x01;
  static const int abortTyping = 0x02;
  static const int ack = 0x03;
  static const int capabilities = 0x04;
  static const int ping = 0x05;
  static const int close = 0x06;
  static const int typeText = 0x07;
  static const int consumerKey = 0x08;
  static const int mouseReport = 0x09;
}

class LinkAckStatus {
  static const int ok = 0;
  static const int noDongle = 1;
  static const int usbNotReady = 2;
  static const int busy = 3;
  static const int denied = 4;
  static const int error = 5;
  static const int directInputDisabled = 6;
  static const int permissionRequired = 7;

  static String label(int code) => switch (code) {
        ok => 'Sent to remote device',
        noDongle => 'Host has no GHOST Dongle connected',
        usbNotReady => 'Remote dongle USB HID is not connected to PC',
        busy => 'Remote device is busy',
        denied => 'Permission denied by host',
        directInputDisabled => 'Direct input is disabled on target device',
        permissionRequired => 'Target device requires OS Accessibility permission',
        _ => 'Remote command error',
      };
}

enum LinkRole { host, client }

String b64UrlNoPad(List<int> bytes) =>
    base64UrlEncode(bytes).replaceAll('=', '');

Uint8List b64UrlDecode(String raw) =>
    Uint8List.fromList(base64Url.decode(base64Url.normalize(raw.trim())));

void zeroizeBytes(Uint8List bytes) {
  bytes.fillRange(0, bytes.length, 0);
}

class LinkIdentity {
  LinkIdentity._({
    required this.keyPair,
    required this.publicKeyBytes,
  });

  static const _storageKeySeed = 'ghost_link_ed25519_seed_v1';
  static final Ed25519 _ed25519 = Ed25519();
  static final Sha256 _sha256 = Sha256();

  final SimpleKeyPair keyPair;
  final Uint8List publicKeyBytes;

  String get publicKeyBase64 => b64UrlNoPad(publicKeyBytes);

  String get shortFingerprint {
    final hex = publicKeyBytes
        .take(6)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join(':');
    return hex.toUpperCase();
  }

  static Future<LinkIdentity> fromSeed(List<int> seed32) async {
    if (seed32.length != 32) {
      throw ArgumentError('Ed25519 seed must be 32 bytes');
    }
    final kp = await _ed25519.newKeyPairFromSeed(seed32);
    final pub = await kp.extractPublicKey();
    return LinkIdentity._(
      keyPair: kp,
      publicKeyBytes: Uint8List.fromList(pub.bytes),
    );
  }

  static Future<LinkIdentity> loadOrCreate({
    FlutterSecureStorage? secureStorage,
  }) async {
    final storage = secureStorage ?? const FlutterSecureStorage();
    try {
      final existing = await storage.read(key: _storageKeySeed);
      if (existing != null && existing.trim().isNotEmpty) {
        final seed = b64UrlDecode(existing);
        if (seed.length == 32) {
          final id = await fromSeed(seed);
          zeroizeBytes(seed);
          return id;
        }
        zeroizeBytes(seed);
      }
    } catch (_) {
      // Headless unit tests or missing platform channel
    }

    final seed = GhostCrypto.randomBytes(32);
    final identity = await fromSeed(seed);
    try {
      await storage.write(key: _storageKeySeed, value: b64UrlNoPad(seed));
    } catch (_) {
      // Ignore if secure storage unavailable in test environment
    } finally {
      zeroizeBytes(seed);
    }
    return identity;
  }

  Future<Uint8List> sign(List<int> message) async {
    final sig = await _ed25519.sign(message, keyPair: keyPair);
    return Uint8List.fromList(sig.bytes);
  }

  static Future<bool> verify({
    required Uint8List publicKeyBytes,
    required List<int> message,
    required Uint8List signature,
  }) async {
    if (publicKeyBytes.length != 32 || signature.length != 64) return false;
    try {
      return await _ed25519.verify(
        message,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(publicKeyBytes, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }

  /// Deterministic mutual Safety Number for comparing with a friend out-of-band.
  static Future<({String sas6, String hex8})> computeSafetyNumber(
    String pubABase64,
    String pubBBase64,
  ) async {
    final a = b64UrlDecode(pubABase64);
    final b = b64UrlDecode(pubBBase64);
    if (a.length != 32 || b.length != 32) {
      throw const FormatException('Invalid Ed25519 public key length');
    }
    var aBeforeB = false;
    for (var i = 0; i < 32; i++) {
      if (a[i] != b[i]) {
        aBeforeB = a[i] < b[i];
        break;
      }
    }
    final first = aBeforeB ? a : b;
    final second = aBeforeB ? b : a;
    final input = Uint8List.fromList([
      ...utf8.encode('GHOST-LINK-ID-v1'),
      ...first,
      ...second,
    ]);
    final digest = Uint8List.fromList((await _sha256.hash(input)).bytes);
    final raw = (digest[0] << 24) |
        (digest[1] << 16) |
        (digest[2] << 8) |
        digest[3];
    final sas6 = (raw % 1000000).toString().padLeft(6, '0');
    final hex8 = digest
        .sublist(4, 8)
        .map((x) => x.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return (sas6: sas6, hex8: hex8);
  }
}

class LinkE2eeSession {
  LinkE2eeSession._({
    required this.sessionId,
    required this.role,
    required this.identity,
    required SimpleKeyPair ephKeyPair,
    required Uint8List localEphPub,
    required Uint8List localNonce,
  })  : _ephKeyPair = ephKeyPair,
        _localEphPub = localEphPub,
        _localNonce = localNonce;

  static const int _dirC2H = 0x01;
  static const int _dirH2C = 0x02;

  static final Sha256 _sha256 = Sha256();
  static final Hkdf _hkdf64 = Hkdf(hmac: Hmac.sha256(), outputLength: 64);
  static final Chacha20 _aead = Chacha20.poly1305Aead();

  final String sessionId;
  final LinkRole role;
  final LinkIdentity identity;
  final SimpleKeyPair _ephKeyPair;
  final Uint8List _localEphPub;
  final Uint8List _localNonce;

  Uint8List? _txKey;
  Uint8List? _rxKey;
  int _txCounter = 0;
  int _rxCounter = 0;
  String? _sessionSas;
  String? _peerIdPubBase64;
  bool _disposed = false;

  bool get isReady => !_disposed && _txKey != null && _rxKey != null;
  String? get sessionSas => _sessionSas;
  String? get peerIdentityPublicKey => _peerIdPubBase64;

  static Future<LinkE2eeSession> create({
    required String sessionId,
    required LinkRole role,
    required LinkIdentity identity,
  }) async {
    final eph = await GhostCrypto.generateX25519KeyPair();
    final ephPub = await GhostCrypto.x25519PublicBytes(eph);
    final nonce = GhostCrypto.randomBytes(16);
    return LinkE2eeSession._(
      sessionId: sessionId,
      role: role,
      identity: identity,
      ephKeyPair: eph,
      localEphPub: ephPub,
      localNonce: nonce,
    );
  }

  List<int> _helloSignInput(
    String roleStr,
    Uint8List ephPub,
    Uint8List nonce,
  ) {
    return [
      ...utf8.encode('GHOST-LINK-HELLO-v1'),
      ...utf8.encode(sessionId),
      ...utf8.encode(roleStr),
      ...ephPub,
      ...nonce,
    ];
  }

  Future<Map<String, dynamic>> buildHelloEnvelope() async {
    final roleStr = role == LinkRole.host ? 'host' : 'client';
    final sig = await identity.sign(
      _helloSignInput(roleStr, _localEphPub, _localNonce),
    );
    return {
      't': 'e2ee_hello',
      'role': roleStr,
      'idPub': identity.publicKeyBase64,
      'ephPub': b64UrlNoPad(_localEphPub),
      'nonce': b64UrlNoPad(_localNonce),
      'sig': b64UrlNoPad(sig),
    };
  }

  Future<String> processPeerHello(
    Map<String, dynamic> envelope, {
    String? expectedPeerPublicKey,
  }) async {
    if (_disposed) throw StateError('Session disposed');
    if (envelope['t'] != 'e2ee_hello') {
      throw const FormatException('Expected e2ee_hello envelope');
    }
    final expectedPeerRole = role == LinkRole.host ? 'client' : 'host';
    final peerRole = (envelope['role'] as String?) ?? '';
    if (peerRole != expectedPeerRole) {
      throw StateError('Unexpected peer role in e2ee_hello');
    }

    final peerIdPubStr = (envelope['idPub'] as String?) ?? '';
    final peerIdPub = b64UrlDecode(peerIdPubStr);
    final peerEphPub = b64UrlDecode((envelope['ephPub'] as String?) ?? '');
    final peerNonce = b64UrlDecode((envelope['nonce'] as String?) ?? '');
    final peerSig = b64UrlDecode((envelope['sig'] as String?) ?? '');

    if (peerIdPub.length != 32 ||
        peerEphPub.length != 32 ||
        peerNonce.length != 16 ||
        peerSig.length != 64) {
      throw const FormatException('Malformed e2ee_hello key sizes');
    }

    if (expectedPeerPublicKey != null && expectedPeerPublicKey.isNotEmpty) {
      final expectedBytes = b64UrlDecode(expectedPeerPublicKey);
      if (!GhostCrypto.constantTimeEquals(peerIdPub, expectedBytes)) {
        throw StateError('Peer identity key mismatch (MitM protection triggered)');
      }
    }

    final sigOk = await LinkIdentity.verify(
      publicKeyBytes: peerIdPub,
      message: _helloSignInput(peerRole, peerEphPub, peerNonce),
      signature: peerSig,
    );
    if (!sigOk) {
      throw StateError('Invalid Ed25519 signature on e2ee_hello');
    }

    final ecdh = await GhostCrypto.x25519Dh(_ephKeyPair, peerEphPub);
    try {
      final hostIdPub =
          role == LinkRole.host ? identity.publicKeyBytes : peerIdPub;
      final clientIdPub =
          role == LinkRole.client ? identity.publicKeyBytes : peerIdPub;
      final hostEphPub =
          role == LinkRole.host ? _localEphPub : peerEphPub;
      final clientEphPub =
          role == LinkRole.client ? _localEphPub : peerEphPub;
      final hostNonce =
          role == LinkRole.host ? _localNonce : peerNonce;
      final clientNonce =
          role == LinkRole.client ? _localNonce : peerNonce;

      final transcriptInput = Uint8List.fromList([
        ...utf8.encode('GHOST-LINK-v1'),
        ...utf8.encode(sessionId),
        ...hostIdPub,
        ...clientIdPub,
        ...hostEphPub,
        ...hostNonce,
        ...clientEphPub,
        ...clientNonce,
      ]);
      final transcript =
          Uint8List.fromList((await _sha256.hash(transcriptInput)).bytes);

      final okmKey = await _hkdf64.deriveKey(
        secretKey: SecretKey(ecdh),
        nonce: transcript,
        info: utf8.encode('GHOST-LINK-KEYS-v1'),
      );
      final okm = Uint8List.fromList(await okmKey.extractBytes());
      try {
        final c2hKey = Uint8List.fromList(okm.sublist(0, 32));
        final h2cKey = Uint8List.fromList(okm.sublist(32, 64));

        _txKey?.fillRange(0, _txKey!.length, 0);
        _rxKey?.fillRange(0, _rxKey!.length, 0);
        if (role == LinkRole.client) {
          _txKey = c2hKey;
          _rxKey = h2cKey;
        } else {
          _txKey = h2cKey;
          _rxKey = c2hKey;
        }

        final sasDigest = Uint8List.fromList(
          (await _sha256.hash([
            ...utf8.encode('GHOST-LINK-SAS-v1'),
            ...transcript,
          ]))
              .bytes,
        );
        final sasRaw = (sasDigest[0] << 24) |
            (sasDigest[1] << 16) |
            (sasDigest[2] << 8) |
            sasDigest[3];
        _sessionSas = (sasRaw % 1000000).toString().padLeft(6, '0');
        _peerIdPubBase64 = b64UrlNoPad(peerIdPub);
        return _sessionSas!;
      } finally {
        zeroizeBytes(okm);
      }
    } finally {
      zeroizeBytes(ecdh);
    }
  }

  static Uint8List _u64Le(int v) {
    final bd = ByteData(8)..setUint64(0, v, Endian.little);
    return bd.buffer.asUint8List();
  }

  static int _readU64Le(Uint8List bytes, int offset) {
    final bd = ByteData.sublistView(bytes, offset, offset + 8);
    return bd.getUint64(0, Endian.little);
  }

  Uint8List _nonce(int dirByte, int counter) {
    final out = Uint8List(12);
    out[0] = dirByte;
    out.setRange(4, 12, _u64Le(counter));
    return out;
  }

  Uint8List _aad(int msgType, Uint8List counterLe) {
    return Uint8List.fromList([
      ...utf8.encode(sessionId),
      msgType & 0xFF,
      ...counterLe,
    ]);
  }

  Future<Map<String, dynamic>> encryptEnvelope(
    int msgType,
    Uint8List plaintext,
  ) async {
    final key = _txKey;
    if (_disposed || key == null) {
      throw StateError('E2EE session keys not established');
    }
    _txCounter += 1;
    final counter = _txCounter;
    final dirByte = role == LinkRole.client ? _dirC2H : _dirH2C;
    final counterLe = _u64Le(counter);
    final box = await _aead.encrypt(
      plaintext,
      secretKey: SecretKey(key),
      nonce: _nonce(dirByte, counter),
      aad: _aad(msgType, counterLe),
    );
    final ctWithTag = Uint8List.fromList([...box.cipherText, ...box.mac.bytes]);
    return {
      't': 'e2ee_frame',
      'dir': dirByte,
      'counter': counter,
      'msgType': msgType,
      'ct': b64UrlNoPad(ctWithTag),
    };
  }

  Future<({int msgType, int counter, Uint8List payload})> decryptEnvelope(
    Map<String, dynamic> envelope,
  ) async {
    final key = _rxKey;
    if (_disposed || key == null) {
      throw StateError('E2EE session keys not established');
    }
    if (envelope['t'] != 'e2ee_frame') {
      throw const FormatException('Expected e2ee_frame envelope');
    }
    final expectedDir = role == LinkRole.client ? _dirH2C : _dirC2H;
    final dir = (envelope['dir'] as num?)?.toInt() ?? 0;
    if (dir != expectedDir) {
      throw StateError('Invalid frame direction');
    }
    final counter = (envelope['counter'] as num?)?.toInt() ?? 0;
    if (counter <= 0 || counter <= _rxCounter) {
      throw StateError('Replay or out-of-order frame counter');
    }
    final msgType = (envelope['msgType'] as num?)?.toInt() ?? -1;
    if (msgType < 0 || msgType > 255) {
      throw const FormatException('Invalid msgType');
    }

    final rawCt = b64UrlDecode((envelope['ct'] as String?) ?? '');
    if (rawCt.length < 16) {
      throw const FormatException('Ciphertext too short');
    }
    final ct = rawCt.sublist(0, rawCt.length - 16);
    final tag = rawCt.sublist(rawCt.length - 16);
    final counterLe = _u64Le(counter);
    final plain = await _aead.decrypt(
      SecretBox(ct, nonce: _nonce(dir, counter), mac: Mac(tag)),
      secretKey: SecretKey(key),
      aad: _aad(msgType, counterLe),
    );
    _rxCounter = counter;
    return (
      msgType: msgType,
      counter: counter,
      payload: Uint8List.fromList(plain),
    );
  }

  static Uint8List encodeTypeKeystrokes(
    List<HidKeystroke> keystrokes, {
    required int delayMs,
  }) {
    if (keystrokes.length > 512) {
      throw ArgumentError('Keystroke batch exceeds 512 limit');
    }
    final out = Uint8List(3 + keystrokes.length * 2);
    out[0] = delayMs.clamp(2, 100);
    out[1] = keystrokes.length & 0xFF;
    out[2] = (keystrokes.length >> 8) & 0xFF;
    for (var i = 0; i < keystrokes.length; i++) {
      out[3 + i * 2] = keystrokes[i].modifier & 0xFF;
      out[3 + i * 2 + 1] = keystrokes[i].keycode & 0xFF;
    }
    return out;
  }

  static ({int delayMs, List<HidKeystroke> keystrokes}) decodeTypeKeystrokes(
    Uint8List payload,
  ) {
    if (payload.length < 3) {
      throw const FormatException('TYPE_KEYSTROKES payload too short');
    }
    final delayMs = payload[0].clamp(2, 100);
    final count = payload[1] | (payload[2] << 8);
    if (count == 0 || count > 512) {
      throw FormatException('Invalid keystroke count: $count');
    }
    if (payload.length != 3 + count * 2) {
      throw const FormatException('Malformed TYPE_KEYSTROKES length');
    }
    final list = List<HidKeystroke>.generate(
      count,
      (i) => HidKeystroke(payload[3 + i * 2], payload[3 + i * 2 + 1]),
    );
    return (delayMs: delayMs, keystrokes: list);
  }

  static Uint8List encodeAck(int reqCounter, int status, [String detail = '']) {
    final detailBytes = utf8.encode(detail);
    final out = Uint8List(9 + detailBytes.length);
    out.setRange(0, 8, _u64Le(reqCounter));
    out[8] = status & 0xFF;
    out.setRange(9, out.length, detailBytes);
    return out;
  }

  static ({int reqCounter, int status, String detail}) decodeAck(
    Uint8List payload,
  ) {
    if (payload.length < 9) {
      throw const FormatException('ACK payload too short');
    }
    final reqCounter = _readU64Le(payload, 0);
    final status = payload[8];
    final detail = payload.length > 9 ? utf8.decode(payload.sublist(9)) : '';
    return (reqCounter: reqCounter, status: status, detail: detail);
  }

  static Uint8List encodeTypeText(
    String text, {
    bool pressEnter = false,
    int delayMs = 12,
  }) {
    final encoded = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'text': text,
          'pressEnter': pressEnter,
          'delayMs': delayMs.clamp(2, 100),
        }),
      ),
    );
    if (encoded.length > 4096) {
      throw ArgumentError('TYPE_TEXT payload exceeds 4096 byte limit');
    }
    return encoded;
  }

  static ({String text, bool pressEnter, int delayMs}) decodeTypeText(
    Uint8List payload,
  ) {
    if (payload.isEmpty || payload.length > 4096) {
      throw const FormatException('Invalid TYPE_TEXT payload size');
    }
    final map = jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
    final text = map['text'];
    if (text is! String) {
      throw const FormatException('TYPE_TEXT missing string text');
    }
    return (
      text: text,
      pressEnter: (map['pressEnter'] as bool?) ?? false,
      delayMs: ((map['delayMs'] as num?)?.toInt() ?? 12).clamp(2, 100),
    );
  }

  static Uint8List encodeConsumerKey(int usageId) {
    final v = usageId & 0xFFFF;
    return Uint8List.fromList([v & 0xFF, (v >> 8) & 0xFF]);
  }

  static int decodeConsumerKey(Uint8List payload) {
    if (payload.length != 2) {
      throw const FormatException('CONSUMER_KEY payload must be 2 bytes');
    }
    return payload[0] | (payload[1] << 8);
  }

  static Uint8List encodeMouseReport({
    required int buttons,
    int dx = 0,
    int dy = 0,
    int wheel = 0,
    int pan = 0,
  }) {
    return Uint8List.fromList([
      buttons & 0x07,
      dx.clamp(-127, 127) & 0xFF,
      dy.clamp(-127, 127) & 0xFF,
      wheel.clamp(-127, 127) & 0xFF,
      pan.clamp(-127, 127) & 0xFF,
    ]);
  }

  static ({int buttons, int dx, int dy, int wheel, int pan}) decodeMouseReport(
    Uint8List payload,
  ) {
    if (payload.length != 5) {
      throw const FormatException('MOUSE_REPORT payload must be 5 bytes');
    }
    int toI8(int b) => b >= 128 ? b - 256 : b;
    return (
      buttons: payload[0] & 0x07,
      dx: toI8(payload[1]),
      dy: toI8(payload[2]),
      wheel: toI8(payload[3]),
      pan: toI8(payload[4]),
    );
  }

  static Uint8List encodeCapabilities(LinkCapabilities caps) {
    return Uint8List.fromList(utf8.encode(jsonEncode(caps.toJson())));
  }

  static LinkCapabilities decodeCapabilities(Uint8List payload) {
    final map = jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
    return LinkCapabilities.fromJson(map);
  }

  void dispose() {
    _disposed = true;
    zeroizeBytes(_localNonce);
    if (_txKey != null) zeroizeBytes(_txKey!);
    if (_rxKey != null) zeroizeBytes(_rxKey!);
    _txKey = null;
    _rxKey = null;
  }
}
