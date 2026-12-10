import 'dart:async';
import 'dart:typed_data';

import '../hid/keymap.dart';
import '../models/led_config.dart';
import 'crypto.dart';
import 'framing.dart';

enum GhostAckStatus {
  ok(0x00),
  busy(0x01),
  usbNotReady(0x02),
  aborted(0x03),
  invalidCommand(0x04);

  const GhostAckStatus(this.code);
  final int code;

  static GhostAckStatus fromCode(int code) {
    return GhostAckStatus.values.firstWhere(
      (e) => e.code == code,
      orElse: () => GhostAckStatus.invalidCommand,
    );
  }
}

class GhostAck {
  const GhostAck({
    required this.cmdType,
    required this.status,
    required this.usbReady,
    required this.fwMajor,
    required this.fwMinor,
  });

  final int cmdType;
  final GhostAckStatus status;
  final bool usbReady;
  final int fwMajor;
  final int fwMinor;
}

class GhostNotPairedException implements Exception {
  @override
  String toString() => 'GHOST Dongle is not paired. Enter pairing mode first.';
}

class GhostAuthException implements Exception {
  GhostAuthException(this.message);
  final String message;

  @override
  String toString() => message;
}

class GhostSessionClient {
  GhostSessionClient({
    required Future<void> Function(Uint8List chunk) sendChunk,
    required Stream<List<int>> rxChunks,
    required int Function() getAttPayloadSize,
  })  : _sendChunk = sendChunk,
        _getAttPayloadSize = getAttPayloadSize {
    _sub = rxChunks.listen(_onIncomingChunk);
  }

  final Future<void> Function(Uint8List chunk) _sendChunk;
  final int Function() _getAttPayloadSize;

  late final StreamSubscription<List<int>> _sub;
  final ChunkReassembler _reassembler = ChunkReassembler();
  final StreamController<Uint8List> _messages =
      StreamController<Uint8List>.broadcast();

  Uint8List? _c2sKey;
  Uint8List? _s2cKey;
  int _txCounter = 0;
  int _rxCounter = 0;

  bool get isAuthenticated => _c2sKey != null && _s2cKey != null;

  void _onIncomingChunk(List<int> chunk) {
    try {
      final msg = _reassembler.feed(chunk);
      if (msg != null) {
        _messages.add(msg);
      }
    } catch (e) {
      _messages.addError(e);
    }
  }

  Future<void> _sendMessage(Uint8List msg) async {
    final mtuPayload = _getAttPayloadSize().clamp(20, 244);
    final chunks = GhostFraming.encodeChunks(msg, mtuPayload);
    for (final c in chunks) {
      await _sendChunk(c);
    }
  }

  Future<Uint8List> _waitForMessage(Duration timeout) {
    return _messages.stream.first.timeout(timeout);
  }

  /// Runs interactive pairing with physical BOOT confirmation on ESP32-S3.
  /// [onSasReady] is called with the 6-digit SAS code so UI can display it.
  Future<Uint8List> pair({
    required void Function(String sasCode) onSasReady,
    Duration confirmTimeout = const Duration(seconds: 65),
  }) async {
    final kp = await GhostCrypto.generateX25519KeyPair();
    final phonePk = await GhostCrypto.x25519PublicBytes(kp);

    final hello = Uint8List(33);
    hello[0] = GhostProtoConst.msgPairHello;
    hello.setRange(1, 33, phonePk);

    final replyFuture = _waitForMessage(const Duration(seconds: 10));
    await _sendMessage(hello);
    final reply = await replyFuture;

    if (reply.length == 2 &&
        reply[0] == GhostProtoConst.msgPairComplete &&
        reply[1] != GhostProtoConst.pairStatusOk) {
      throw GhostAuthException('GHOST Dongle rejected pairing (not in pairing mode).');
    }
    if (reply.length != 33 || reply[0] != GhostProtoConst.msgPairReply) {
      throw FormatException('Unexpected PairReply (${reply.length} bytes)');
    }

    final espPk = reply.sublist(1, 33);
    final ecdh = await GhostCrypto.x25519Dh(kp, espPk);
    final derived = await GhostCrypto.derivePairingMaterial(
      ecdh: ecdh,
      phonePk: phonePk,
      espPk: espPk,
    );
    ecdh.fillRange(0, ecdh.length, 0);

    onSasReady(derived.sasCode);

    // Wait for physical BOOT button press confirmation from ESP32-S3
    final complete = await _waitForMessage(confirmTimeout);
    if (complete.length != 2 || complete[0] != GhostProtoConst.msgPairComplete) {
      derived.pairingKey.fillRange(0, derived.pairingKey.length, 0);
      throw const FormatException('Invalid PairComplete response');
    }
    if (complete[1] != GhostProtoConst.pairStatusOk) {
      derived.pairingKey.fillRange(0, derived.pairingKey.length, 0);
      throw GhostAuthException('Pairing timed out or was cancelled on GHOST Dongle.');
    }

    return derived.pairingKey;
  }

  /// Authenticates this BLE connection using the stored 32-byte `pairingKey`.
  Future<void> authenticate(Uint8List pairingKey) async {
    final kp = await GhostCrypto.generateX25519KeyPair();
    final cPk = await GhostCrypto.x25519PublicBytes(kp);
    final cNonce = GhostCrypto.randomBytes(16);

    final clientHello = Uint8List(49);
    clientHello[0] = GhostProtoConst.msgClientHello;
    clientHello.setRange(1, 33, cPk);
    clientHello.setRange(33, 49, cNonce);

    final serverHelloFuture = _waitForMessage(const Duration(seconds: 10));
    await _sendMessage(clientHello);
    final serverHello = await serverHelloFuture;

    if (serverHello.length == 2 &&
        serverHello[0] == GhostProtoConst.msgAuthResult) {
      if (serverHello[1] == GhostProtoConst.authStatusNotPaired) {
        throw GhostNotPairedException();
      }
      throw GhostAuthException('Authentication rejected by GHOST Dongle.');
    }
    if (serverHello.length != 81 ||
        serverHello[0] != GhostProtoConst.msgServerHello) {
      throw const FormatException('Invalid ServerHello');
    }

    final sPk = serverHello.sublist(1, 33);
    final sNonce = serverHello.sublist(33, 49);
    final serverAuth = serverHello.sublist(49, 81);

    final ecdh = await GhostCrypto.x25519Dh(kp, sPk);
    final transcript = await GhostCrypto.computeTranscript(
      cPk: cPk,
      cNonce: cNonce,
      sPk: sPk,
      sNonce: sNonce,
    );
    final derived = await GhostCrypto.deriveSessionMaterial(
      ecdh: ecdh,
      pairingKey: pairingKey,
      transcript: transcript,
    );
    ecdh.fillRange(0, ecdh.length, 0);

    if (!GhostCrypto.constantTimeEquals(serverAuth, derived.serverAuth)) {
      derived.c2sKey.fillRange(0, derived.c2sKey.length, 0);
      derived.s2cKey.fillRange(0, derived.s2cKey.length, 0);
      throw GhostAuthException('Device authentication failed (wrong pairing key).');
    }

    final clientAuthMsg = Uint8List(33);
    clientAuthMsg[0] = GhostProtoConst.msgClientAuth;
    clientAuthMsg.setRange(1, 33, derived.clientAuth);

    final authResFuture = _waitForMessage(const Duration(seconds: 10));
    await _sendMessage(clientAuthMsg);
    final authRes = await authResFuture;

    if (authRes.length != 2 ||
        authRes[0] != GhostProtoConst.msgAuthResult ||
        authRes[1] != GhostProtoConst.authStatusOk) {
      derived.c2sKey.fillRange(0, derived.c2sKey.length, 0);
      derived.s2cKey.fillRange(0, derived.s2cKey.length, 0);
      throw GhostAuthException('Mutual authentication failed.');
    }

    _c2sKey = derived.c2sKey;
    _s2cKey = derived.s2cKey;
    _txCounter = 0;
    _rxCounter = 0;
  }

  Future<GhostAck> sendKeystrokes(
    List<HidKeystroke> keystrokes, {
    int delayMs = 12,
  }) async {
    if (keystrokes.length > 512) {
      throw ArgumentError('Maximum 512 keystrokes per command');
    }
    final plain = Uint8List(4 + keystrokes.length * 2);
    plain[0] = 0x01; // CMD_TYPE_KEYSTROKES
    plain[1] = delayMs.clamp(2, 100);
    plain[2] = keystrokes.length & 0xFF;
    plain[3] = (keystrokes.length >> 8) & 0xFF;
    for (var i = 0; i < keystrokes.length; i++) {
      plain[4 + i * 2] = keystrokes[i].modifier;
      plain[4 + i * 2 + 1] = keystrokes[i].keycode;
    }
    try {
      return await _sendEncryptedCommand(plain);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<GhostAck> ping() async {
    return _sendEncryptedCommand(Uint8List.fromList([0x02]));
  }

  Future<GhostAck> abort() async {
    return _sendEncryptedCommand(Uint8List.fromList([0x03]));
  }

  Future<GhostAck> setLedConfig(DongleLedConfig config) async {
    final plain = Uint8List.fromList([0x04, ...config.toBytes()]);
    return _sendEncryptedCommand(plain);
  }

  Future<DongleLedConfig> getLedConfig() async {
    final rspPlain = await _sendEncryptedRaw(Uint8List.fromList([0x05]));
    if (rspPlain.isEmpty) {
      throw const FormatException('Empty server response');
    }
    if (rspPlain[0] == 0x8F && rspPlain.length >= 2) {
      throw GhostAuthException('Device returned protocol error 0x${rspPlain[1].toRadixString(16)}');
    }
    if (rspPlain[0] != 0x82 || rspPlain.length != 1 + DongleLedConfig.byteLength) {
      throw const FormatException('Unexpected LED config response');
    }
    return DongleLedConfig.fromBytes(rspPlain.sublist(1));
  }

  Future<Uint8List> _sendEncryptedRaw(Uint8List plainCmd) async {
    final c2s = _c2sKey;
    final s2c = _s2cKey;
    if (c2s == null || s2c == null) {
      throw StateError('Session not authenticated');
    }

    _txCounter += 1;
    final frame = await GhostCrypto.encryptFrame(
      key: c2s,
      direction: GhostProtoConst.dirClientToServer,
      msgType: GhostProtoConst.msgClientData,
      counter: _txCounter,
      plaintext: plainCmd,
    );

    final rspFuture = _waitForMessage(const Duration(seconds: 10));
    await _sendMessage(frame);
    final rspFrame = await rspFuture;

    final (rspPlain, newRxCounter) = await GhostCrypto.decryptFrame(
      key: s2c,
      direction: GhostProtoConst.dirServerToClient,
      expectedMsgType: GhostProtoConst.msgServerData,
      lastRxCounter: _rxCounter,
      frame: rspFrame,
    );
    _rxCounter = newRxCounter;
    return rspPlain;
  }

  Future<GhostAck> _sendEncryptedCommand(Uint8List plainCmd) async {
    final rspPlain = await _sendEncryptedRaw(plainCmd);

    if (rspPlain.isEmpty) {
      throw const FormatException('Empty server response');
    }
    if (rspPlain[0] == 0x8F && rspPlain.length >= 2) {
      throw GhostAuthException('Device returned protocol error 0x${rspPlain[1].toRadixString(16)}');
    }
    if (rspPlain[0] != 0x81 || rspPlain.length != 6) {
      throw const FormatException('Unexpected ACK format');
    }

    return GhostAck(
      cmdType: rspPlain[1],
      status: GhostAckStatus.fromCode(rspPlain[2]),
      usbReady: rspPlain[3] != 0,
      fwMajor: rspPlain[4],
      fwMinor: rspPlain[5],
    );
  }

  void dispose() {
    _c2sKey?.fillRange(0, _c2sKey!.length, 0);
    _s2cKey?.fillRange(0, _s2cKey!.length, 0);
    _c2sKey = null;
    _s2cKey = null;
    _reassembler.reset();
    _sub.cancel();
    _messages.close();
  }
}
