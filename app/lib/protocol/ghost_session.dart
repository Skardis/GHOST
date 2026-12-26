import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../hid/keymap.dart';
import '../models/fido_drive.dart';
import '../models/led_config.dart';
import 'crypto.dart';
import 'framing.dart';

enum GhostAckStatus {
  ok(0x00),
  busy(0x01),
  usbNotReady(0x02),
  aborted(0x03),
  invalidCommand(0x04),
  incompatibleVersion(0x05);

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

class DonglePairedPhone {
  const DonglePairedPhone({
    required this.keyId,
    required this.keyIdHex,
    required this.name,
    required this.isCurrent,
  });

  final Uint8List keyId;
  final String keyIdHex;
  final String name;
  final bool isCurrent;
}

class DonglePairedPhonesPage {
  const DonglePairedPhonesPage({
    required this.totalCount,
    required this.maxSlots,
    required this.offset,
    required this.currentKeyIdHex,
    required this.items,
  });

  final int totalCount;
  final int maxSlots;
  final int offset;
  final String currentKeyIdHex;
  final List<DonglePairedPhone> items;
}

enum UsbProfileMode {
  normal(0),
  stealthKeyboard(1);

  const UsbProfileMode(this.code);
  final int code;

  static UsbProfileMode fromCode(int code) {
    return code == 1 ? UsbProfileMode.stealthKeyboard : UsbProfileMode.normal;
  }
}

class UsbIdentityConfig {
  const UsbIdentityConfig({
    this.profile = UsbProfileMode.normal,
    this.hideFidoInStealth = false,
  });

  final UsbProfileMode profile;
  final bool hideFidoInStealth;

  bool get isStealth => profile == UsbProfileMode.stealthKeyboard;

  UsbIdentityConfig copyWith({
    UsbProfileMode? profile,
    bool? hideFidoInStealth,
  }) {
    return UsbIdentityConfig(
      profile: profile ?? this.profile,
      hideFidoInStealth: hideFidoInStealth ?? this.hideFidoInStealth,
    );
  }
}

String _hexBytes(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

class GhostSessionClient {
  GhostSessionClient({
    required Future<void> Function(Uint8List chunk) sendChunk,
    required Stream<List<int>> rxChunks,
    required int Function() getAttPayloadSize,
    this.deviceId = '',
    this.deviceName = 'GHOST',
  })  : _sendChunk = sendChunk,
        _getAttPayloadSize = getAttPayloadSize {
    _sub = rxChunks.listen(_onIncomingChunk);
  }

  final Future<void> Function(Uint8List chunk) _sendChunk;
  final int Function() _getAttPayloadSize;
  final String deviceId;
  final String deviceName;

  late final StreamSubscription<List<int>> _sub;
  final ChunkReassembler _reassembler = ChunkReassembler();
  final StreamController<Uint8List> _handshakeMsgs =
      StreamController<Uint8List>.broadcast();
  final StreamController<Uint8List> _rpcReplies =
      StreamController<Uint8List>.broadcast();
  final StreamController<FidoPromptEvent> _fidoPrompts =
      StreamController<FidoPromptEvent>.broadcast();

  Stream<FidoPromptEvent> get onFidoPrompt => _fidoPrompts.stream;

  Uint8List? _c2sKey;
  Uint8List? _s2cKey;
  int _txCounter = 0;
  int _rxCounter = 0;
  Future<void> _txChain = Future<void>.value();
  Future<void> _rxChain = Future<void>.value();

  bool get isAuthenticated => _c2sKey != null && _s2cKey != null;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _txChain = _txChain.then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  void _onIncomingChunk(List<int> chunk) {
    try {
      final msg = _reassembler.feed(chunk);
      if (msg == null) return;
      if (!isAuthenticated) {
        if (!_handshakeMsgs.isClosed) _handshakeMsgs.add(msg);
      } else {
        _rxChain = _rxChain.then((_) => _processEncryptedServerFrame(msg));
      }
    } catch (e) {
      if (!isAuthenticated) {
        if (!_handshakeMsgs.isClosed) _handshakeMsgs.addError(e);
      } else {
        if (!_rpcReplies.isClosed) _rpcReplies.addError(e);
      }
    }
  }

  Future<void> _processEncryptedServerFrame(Uint8List frame) async {
    final s2c = _s2cKey;
    if (s2c == null) return;
    try {
      final (plain, nextCounter) = await GhostCrypto.decryptFrame(
        key: s2c,
        direction: GhostProtoConst.dirServerToClient,
        expectedMsgType: GhostProtoConst.msgServerData,
        lastRxCounter: _rxCounter,
        frame: frame,
      );
      _rxCounter = nextCounter;
      if (plain.isNotEmpty && plain[0] == 0x84) {
        final evt = _decodeFidoPrompt(plain);
        if (evt != null && !_fidoPrompts.isClosed) {
          _fidoPrompts.add(evt);
        }
      } else if (!_rpcReplies.isClosed) {
        _rpcReplies.add(plain);
      }
    } catch (e) {
      if (!_rpcReplies.isClosed) _rpcReplies.addError(e);
    }
  }

  FidoPromptEvent? _decodeFidoPrompt(Uint8List data) {
    if (data.length < 4 || data[0] != 0x84) return null;
    final action = FidoAction.fromCode(data[1]);
    final rpLen = data[2];
    var pos = 3;
    if (pos + rpLen + 1 > data.length) return null;
    final rpId = utf8.decode(data.sublist(pos, pos + rpLen), allowMalformed: true);
    pos += rpLen;
    final userLen = data[pos];
    pos += 1;
    if (pos + userLen > data.length) return null;
    final userName = utf8.decode(data.sublist(pos, pos + userLen), allowMalformed: true);
    pos += userLen;
    final uvRequired = pos < data.length ? data[pos] != 0 : false;
    return FidoPromptEvent(
      deviceId: deviceId,
      deviceName: deviceName,
      action: action,
      rpId: rpId,
      userName: userName,
      uvRequired: uvRequired,
    );
  }

  Future<void> _sendMessage(Uint8List msg) async {
    final mtuPayload = _getAttPayloadSize().clamp(20, 244);
    final chunks = GhostFraming.encodeChunks(msg, mtuPayload);
    for (final c in chunks) {
      await _sendChunk(c);
    }
  }

  Future<Uint8List> _waitForHandshakeMsg(Duration timeout) {
    return _handshakeMsgs.stream.first.timeout(timeout);
  }

  Future<Uint8List> pair({
    required void Function(String sasCode) onSasReady,
    Duration confirmTimeout = const Duration(seconds: 65),
  }) async {
    final kp = await GhostCrypto.generateX25519KeyPair();
    final phonePk = await GhostCrypto.x25519PublicBytes(kp);

    final hello = Uint8List(33);
    hello[0] = GhostProtoConst.msgPairHello;
    hello.setRange(1, 33, phonePk);

    final replyFuture = _waitForHandshakeMsg(const Duration(seconds: 10));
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

    final complete = await _waitForHandshakeMsg(confirmTimeout);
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

  Future<void> authenticate(Uint8List pairingKey) async {
    final kp = await GhostCrypto.generateX25519KeyPair();
    final cPk = await GhostCrypto.x25519PublicBytes(kp);
    final cNonce = GhostCrypto.randomBytes(16);
    final keyId = await GhostCrypto.computeKeyId(pairingKey);

    final clientHelloV2 = Uint8List(57);
    clientHelloV2[0] = GhostProtoConst.msgClientHello;
    clientHelloV2.setRange(1, 33, cPk);
    clientHelloV2.setRange(33, 49, cNonce);
    clientHelloV2.setRange(49, 57, keyId);

    var serverHelloFuture = _waitForHandshakeMsg(const Duration(seconds: 10));
    await _sendMessage(clientHelloV2);
    var serverHello = await serverHelloFuture;

    // Seamless fallback for pre-Multi-Phone firmware (v0.4.0..v0.4.3) that only accepts 49B ClientHello.
    if (serverHello.length == 2 &&
        serverHello[0] == GhostProtoConst.msgAuthResult &&
        serverHello[1] == GhostProtoConst.authStatusFailed) {
      final clientHelloLegacy = Uint8List(49);
      clientHelloLegacy[0] = GhostProtoConst.msgClientHello;
      clientHelloLegacy.setRange(1, 33, cPk);
      clientHelloLegacy.setRange(33, 49, cNonce);

      serverHelloFuture = _waitForHandshakeMsg(const Duration(seconds: 10));
      await _sendMessage(clientHelloLegacy);
      serverHello = await serverHelloFuture;
    }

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

    final authResFuture = _waitForHandshakeMsg(const Duration(seconds: 10));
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
    plain[0] = 0x01;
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

  Future<GhostAck> ping() => _sendEncryptedCommand(Uint8List.fromList([0x02]));

  Future<GhostAck> abort() => _sendEncryptedCommand(Uint8List.fromList([0x03]));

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

  Future<void> sendMouseReport({
    int buttons = 0,
    int dx = 0,
    int dy = 0,
    int wheel = 0,
    int pan = 0,
  }) async {
    final plain = Uint8List.fromList([
      0x06,
      buttons & 0x07,
      dx.clamp(-127, 127) & 0xFF,
      dy.clamp(-127, 127) & 0xFF,
      wheel.clamp(-127, 127) & 0xFF,
      pan.clamp(-127, 127) & 0xFF,
    ]);
    await _serialized(() async {
      final c2s = _c2sKey;
      if (c2s == null) {
        throw StateError('Session not authenticated');
      }
      _txCounter += 1;
      final frame = await GhostCrypto.encryptFrame(
        key: c2s,
        direction: GhostProtoConst.dirClientToServer,
        msgType: GhostProtoConst.msgClientData,
        counter: _txCounter,
        plaintext: plain,
      );
      await _sendMessage(frame);
    });
  }

  Future<GhostAck> sendConsumerKey(int usageId) {
    final plain = Uint8List.fromList([0x07, usageId & 0xFF, (usageId >> 8) & 0xFF]);
    return _sendEncryptedCommand(plain);
  }

  Future<GhostAck> setJiggler({
    required bool enabled,
    required int intervalSecs,
  }) {
    final plain = Uint8List.fromList([
      0x08,
      enabled ? 1 : 0,
      intervalSecs.clamp(5, 255),
    ]);
    return _sendEncryptedCommand(plain);
  }

  Future<({bool enabled, int intervalSecs})> getJiggler() async {
    final rspPlain = await _sendEncryptedRaw(Uint8List.fromList([0x09]));
    if (rspPlain.isEmpty) throw const FormatException('Empty server response');
    if (rspPlain[0] == 0x8F && rspPlain.length >= 2) {
      throw GhostAuthException('Device returned protocol error 0x${rspPlain[1].toRadixString(16)}');
    }
    if (rspPlain[0] != 0x83 || rspPlain.length != 3) {
      throw const FormatException('Unexpected jiggler state response');
    }
    return (
      enabled: rspPlain[1] != 0,
      intervalSecs: rspPlain[2].clamp(5, 255),
    );
  }

  Future<GhostAck> sendFidoResponse(int decision) {
    return _sendEncryptedCommand(Uint8List.fromList([0x0A, decision & 0xFF]));
  }

  Future<GhostAck> setMouseEnabled(bool enabled) {
    return _sendEncryptedCommand(Uint8List.fromList([0x11, enabled ? 1 : 0]));
  }

  Future<GhostAck> setMouseConfig({
    required bool smoothing,
    required bool lowLatency,
  }) {
    return _sendEncryptedCommand(
      Uint8List.fromList([0x21, smoothing ? 1 : 0, lowLatency ? 1 : 0]),
    );
  }

  Future<({bool hasCrash, String text})> getDiagLog() async {
    final buf = <int>[];
    var hasCrash = false;
    var offset = 0;
    var totalLen = 0;

    for (var step = 0; step < 16; step++) {
      final rsp = await _sendEncryptedRaw(
        Uint8List.fromList([0x22, offset & 0xFF, (offset >> 8) & 0xFF]),
      );
      if (rsp.length < 6 || rsp[0] != 0x8C) {
        throw const FormatException('Unexpected diagnostic log response');
      }
      final bd = ByteData.sublistView(rsp);
      hasCrash = rsp[1] != 0;
      totalLen = bd.getUint16(2, Endian.little);
      final chunk = rsp.sublist(6);
      if (chunk.isEmpty) break;
      buf.addAll(chunk);
      offset = buf.length;
      if (offset >= totalLen) break;
    }

    return (
      hasCrash: hasCrash,
      text: utf8.decode(buf, allowMalformed: true),
    );
  }

  Future<GhostAck> clearDiagLog() {
    return _sendEncryptedCommand(Uint8List.fromList([0x23]));
  }

  Future<FidoInfo> getFidoInfo() async {
    final rsp = await _sendEncryptedRaw(Uint8List.fromList([0x10]));
    if (rsp.isEmpty || rsp[0] != 0x87 || (rsp.length != 7 && rsp.length != 10)) {
      throw const FormatException('Unexpected FIDO info response');
    }
    final bd = ByteData.sublistView(rsp);
    final hasExt = rsp.length == 10;
    return FidoInfo(
      residentCount: rsp[1],
      maxResident: rsp[2],
      signCounter: bd.getUint32(3, Endian.little),
      pinSet: hasExt ? rsp[7] != 0 : false,
      pinRetries: hasExt ? rsp[8] : 8,
      biometricUvEnabled: hasExt ? rsp[9] != 0 : true,
    );
  }

  Future<({int maxSlots, List<int> occupiedSlots})> listFidoSlots() async {
    final rsp = await _sendEncryptedRaw(Uint8List.fromList([0x13]));
    if (rsp.length < 3 || rsp[0] != 0x89) {
      throw const FormatException('Unexpected FIDO slots response');
    }
    final maxSlots = rsp[1];
    final count = rsp[2];
    if (rsp.length < 3 + count) {
      throw const FormatException('Truncated FIDO slots response');
    }
    return (
      maxSlots: maxSlots,
      occupiedSlots: rsp.sublist(3, 3 + count).toList(),
    );
  }

  Future<FidoResidentCred?> readFidoCred(int slot) async {
    final rsp = await _sendEncryptedRaw(Uint8List.fromList([0x12, slot & 0xFF]));
    if (rsp.length < 3 || rsp[0] != 0x88) {
      throw const FormatException('Unexpected FIDO credential response');
    }
    if (rsp[2] == 0) return null;
    if (rsp.length < 54) {
      throw const FormatException('Truncated FIDO credential payload');
    }
    final rpIdHash = Uint8List.fromList(rsp.sublist(3, 35));
    final credNonce = Uint8List.fromList(rsp.sublist(35, 51));
    var pos = 51;
    final uLen = rsp[pos++];
    final userId = Uint8List.fromList(rsp.sublist(pos, pos + uLen));
    pos += uLen;
    final rLen = rsp[pos++];
    final rpId = utf8.decode(rsp.sublist(pos, pos + rLen), allowMalformed: true);
    pos += rLen;
    final nLen = rsp[pos++];
    final userName =
        utf8.decode(rsp.sublist(pos, pos + nLen), allowMalformed: true);
    return FidoResidentCred(
      slot: rsp[1],
      rpIdHash: rpIdHash,
      credNonce: credNonce,
      userId: userId,
      rpId: rpId,
      userName: userName,
    );
  }

  Future<GhostAck> deleteFidoCred(int slot) {
    return _sendEncryptedCommand(Uint8List.fromList([0x14, slot & 0xFF]));
  }

  Future<FidoBackupState> exportFidoState() async {
    final rsp = await _sendEncryptedRaw(Uint8List.fromList([0x15]));
    if (rsp.length != 37 || rsp[0] != 0x8A) {
      throw const FormatException('Unexpected FIDO export state response');
    }
    final bd = ByteData.sublistView(rsp);
    return FidoBackupState(
      masterSecret: Uint8List.fromList(rsp.sublist(1, 33)),
      signCounter: bd.getUint32(33, Endian.little),
    );
  }

  Future<GhostAck> importFidoState({
    required Uint8List masterSecret,
    required int signCounter,
    required bool clearCreds,
  }) {
    if (masterSecret.length != 32) {
      throw ArgumentError('masterSecret must be 32 bytes');
    }
    final plain = Uint8List(38);
    plain[0] = 0x16;
    plain.setRange(1, 33, masterSecret);
    ByteData.sublistView(plain).setUint32(33, signCounter, Endian.little);
    plain[37] = clearCreds ? 1 : 0;
    return _sendEncryptedCommand(plain);
  }

  Future<GhostAck> importFidoCred(FidoResidentCred cred) {
    final rpBytes = _fitUtf8(cred.rpId, 48);
    final nameBytes = _fitUtf8(cred.userName, 48);
    final uLen = cred.userId.length.clamp(0, 32);
    final plain = BytesBuilder(copy: false)
      ..addByte(0x17)
      ..add(cred.rpIdHash.sublist(0, 32))
      ..add(cred.credNonce.sublist(0, 16))
      ..addByte(uLen)
      ..add(cred.userId.sublist(0, uLen))
      ..addByte(rpBytes.length)
      ..add(rpBytes)
      ..addByte(nameBytes.length)
      ..add(nameBytes);
    return _sendEncryptedCommand(plain.takeBytes());
  }

  Future<GhostAck> resetDongle(int flags) {
    return _sendEncryptedCommand(Uint8List.fromList([0x18, flags & 0xFF]));
  }

  Future<GhostAck> setFidoPin(String pin) {
    final pinBytes = utf8.encode(pin);
    if (pinBytes.isNotEmpty && (pinBytes.length < 4 || pinBytes.length > 63)) {
      throw ArgumentError('PIN must be empty (to clear) or 4-63 UTF-8 bytes');
    }
    final plain = Uint8List(2 + pinBytes.length);
    plain[0] = 0x19;
    plain[1] = pinBytes.length;
    if (pinBytes.isNotEmpty) {
      plain.setRange(2, 2 + pinBytes.length, pinBytes);
    }
    try {
      return _sendEncryptedCommand(plain);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<GhostAck> setFidoUvConfig(bool enabled) {
    return _sendEncryptedCommand(Uint8List.fromList([0x1A, enabled ? 1 : 0]));
  }

  Future<OtaInfo> getOtaInfo() async {
    final rsp = await _sendEncryptedRaw(Uint8List.fromList([0x1B]));
    if ((rsp.length != 10 && rsp.length < 12) || rsp[0] != 0x8B) {
      throw const FormatException('Unexpected OTA info response');
    }
    final bd = ByteData.sublistView(rsp);
    return OtaInfo(
      otaSupported: rsp[1] != 0,
      activeSlot: rsp[2],
      boardId: rsp[3],
      maxSlotSize: bd.getUint32(4, Endian.little),
      fwMajor: rsp[8],
      fwMinor: rsp[9],
      fwPatch: rsp.length >= 14 ? rsp[12] : 0,
      minAppMajor: rsp.length >= 12 ? rsp[10] : 0,
      minAppMinor: rsp.length >= 12 ? rsp[11] : 0,
      minAppPatch: rsp.length >= 14 ? rsp[13] : 0,
    );
  }

  Future<GhostAck> setClientVersion(int appMajor, int appMinor, [int? appPatch]) {
    final bytes = appPatch != null
        ? [0x20, appMajor & 0xFF, appMinor & 0xFF, appPatch & 0xFF]
        : [0x20, appMajor & 0xFF, appMinor & 0xFF];
    return _sendEncryptedCommand(Uint8List.fromList(bytes));
  }

  Future<GhostAck> otaBegin(int totalSize, Uint8List sha256) {
    if (sha256.length != 32) {
      throw ArgumentError('sha256 must be 32 bytes');
    }
    final plain = Uint8List(37);
    plain[0] = 0x1C;
    ByteData.sublistView(plain).setUint32(1, totalSize, Endian.little);
    plain.setRange(5, 37, sha256);
    return _sendEncryptedCommand(
      plain,
      timeout: const Duration(seconds: 20),
    );
  }

  Future<GhostAck> otaChunk(int offset, Uint8List chunk) {
    if (chunk.isEmpty || chunk.length > 512) {
      throw ArgumentError('OTA chunk must be 1..512 bytes');
    }
    final plain = Uint8List(5 + chunk.length);
    plain[0] = 0x1D;
    ByteData.sublistView(plain).setUint32(1, offset, Endian.little);
    plain.setRange(5, 5 + chunk.length, chunk);
    return _sendEncryptedCommand(
      plain,
      timeout: const Duration(seconds: 20),
    );
  }

  Future<GhostAck> otaFinish() {
    return _sendEncryptedCommand(
      Uint8List.fromList([0x1E]),
      timeout: const Duration(seconds: 30),
    );
  }

  Future<GhostAck> otaAbort() {
    return _sendEncryptedCommand(Uint8List.fromList([0x1F]));
  }

  static List<int> _fitUtf8(String s, int maxBytes) {
    var out = utf8.encode(s);
    if (out.length <= maxBytes) return out;
    var trimmed = s;
    while (trimmed.isNotEmpty) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
      out = utf8.encode(trimmed);
      if (out.length <= maxBytes) return out;
    }
    return const [];
  }

  Future<DriveState> setDriveMode(DriveMode mode, {int diskSizeMb = 64}) async {
    final plain = Uint8List(4);
    plain[0] = 0x0B;
    plain[1] = mode.code;
    plain[2] = diskSizeMb & 0xFF;
    plain[3] = (diskSizeMb >> 8) & 0xFF;
    final rsp = await _sendEncryptedRaw(plain);
    return _decodeDriveState(rsp);
  }

  Future<DriveState> getDriveState() async {
    final rsp = await _sendEncryptedRaw(Uint8List.fromList([0x0C]));
    return _decodeDriveState(rsp);
  }

  Future<Uint8List> readStorageSector(int lba) async {
    final plain = Uint8List(5);
    plain[0] = 0x0D;
    ByteData.sublistView(plain).setUint32(1, lba, Endian.little);
    final rsp = await _sendEncryptedRaw(plain);
    if (rsp.length != 517 || rsp[0] != 0x86) {
      throw const FormatException('Unexpected sector read response');
    }
    return Uint8List.fromList(rsp.sublist(5));
  }

  Future<GhostAck> writeStorageSector(int lba, Uint8List sector512) {
    if (sector512.length != 512) {
      throw ArgumentError('Sector must be 512 bytes');
    }
    final plain = Uint8List(517);
    plain[0] = 0x0E;
    ByteData.sublistView(plain).setUint32(1, lba, Endian.little);
    plain.setRange(5, 517, sector512);
    return _sendEncryptedCommand(plain);
  }

  Future<GhostAck> formatInternalStorage() {
    return _sendEncryptedCommand(Uint8List.fromList([0x0F]));
  }

  DriveState _decodeDriveState(Uint8List data) {
    if (data.length < 26 || data[0] != 0x85) {
      throw const FormatException('Unexpected drive state response');
    }
    final bd = ByteData.sublistView(data);
    final mode = DriveMode.fromCode(data[1]);
    final mounted = data[2] != 0;
    final wifiReady = data[3] != 0;
    final diskSectors = bd.getUint32(4, Endian.little);
    final ssidLen = data[8];
    var pos = 9;
    final ssid = utf8.decode(data.sublist(pos, pos + ssidLen), allowMalformed: true);
    pos += ssidLen;
    final passLen = data[pos];
    pos += 1;
    final pass = utf8.decode(data.sublist(pos, pos + passLen), allowMalformed: true);
    pos += passLen;
    final token = Uint8List.fromList(data.sublist(pos, pos + 16));
    return DriveState(
      mode: mode,
      mounted: mounted,
      wifiReady: wifiReady,
      diskSectors: diskSectors,
      ssid: ssid,
      pass: pass,
      token: token,
    );
  }

  static DonglePairedPhonesPage decodePairedDevicesResponse(Uint8List rsp) {
    if (rsp.length < 13 || rsp[0] != 0x8D) {
      throw const FormatException('Invalid paired devices response');
    }
    final totalCount = rsp[1];
    final maxSlots = rsp[2];
    final offset = rsp[3];
    final currentHex = _hexBytes(rsp.sublist(4, 12));
    final count = rsp[12];
    var pos = 13;
    final items = <DonglePairedPhone>[];
    for (var i = 0; i < count; i++) {
      if (pos + 9 > rsp.length) break;
      final kid = Uint8List.fromList(rsp.sublist(pos, pos + 8));
      pos += 8;
      final nameLen = rsp[pos++];
      if (pos + nameLen > rsp.length) break;
      final name = utf8.decode(
        rsp.sublist(pos, pos + nameLen),
        allowMalformed: true,
      );
      pos += nameLen;
      final kidHex = _hexBytes(kid);
      items.add(
        DonglePairedPhone(
          keyId: kid,
          keyIdHex: kidHex,
          name: name.isNotEmpty ? name : 'Phone',
          isCurrent: kidHex == currentHex,
        ),
      );
    }
    return DonglePairedPhonesPage(
      totalCount: totalCount,
      maxSlots: maxSlots,
      offset: offset,
      currentKeyIdHex: currentHex,
      items: items,
    );
  }

  static UsbIdentityConfig decodeUsbIdentityResponse(Uint8List rsp) {
    if (rsp.length != 3 || rsp[0] != 0x8E) {
      throw const FormatException('Invalid USB identity response');
    }
    return UsbIdentityConfig(
      profile: UsbProfileMode.fromCode(rsp[1]),
      hideFidoInStealth: rsp[2] != 0,
    );
  }

  Future<DonglePairedPhonesPage> listPairedDevicesPage({int offset = 0}) async {
    final rsp = await _sendEncryptedRaw(
      Uint8List.fromList([0x24, offset.clamp(0, 255)]),
    );
    return decodePairedDevicesResponse(rsp);
  }

  Future<({List<DonglePairedPhone> phones, int maxSlots})>
      listAllPairedDevices() async {
    final all = <DonglePairedPhone>[];
    var maxSlots = 60;
    var offset = 0;
    while (true) {
      final page = await listPairedDevicesPage(offset: offset);
      maxSlots = page.maxSlots;
      all.addAll(page.items);
      if (page.items.isEmpty || all.length >= page.totalCount) break;
      offset += page.items.length;
    }
    return (phones: all, maxSlots: maxSlots);
  }

  Future<GhostAck> renamePairedDevice(Uint8List keyId, String name) {
    if (keyId.length != 8) {
      throw ArgumentError.value(keyId.length, 'keyId', 'Must be 8 bytes');
    }
    var nameBytes = utf8.encode(name.trim());
    if (nameBytes.length > 20) {
      var end = 20;
      while (end > 0 && (nameBytes[end] & 0xC0) == 0x80) {
        end -= 1;
      }
      nameBytes = nameBytes.sublist(0, end);
    }
    final plain = Uint8List(10 + nameBytes.length);
    plain[0] = 0x25;
    plain.setRange(1, 9, keyId);
    plain[9] = nameBytes.length;
    plain.setRange(10, 10 + nameBytes.length, nameBytes);
    return _sendEncryptedCommand(plain);
  }

  Future<GhostAck> deletePairedDevice(Uint8List keyId) {
    if (keyId.length != 8) {
      throw ArgumentError.value(keyId.length, 'keyId', 'Must be 8 bytes');
    }
    final plain = Uint8List(9);
    plain[0] = 0x26;
    plain.setRange(1, 9, keyId);
    return _sendEncryptedCommand(plain);
  }

  Future<UsbIdentityConfig> getUsbIdentity() async {
    final rsp = await _sendEncryptedRaw(Uint8List.fromList([0x27]));
    return decodeUsbIdentityResponse(rsp);
  }

  Future<UsbIdentityConfig> setUsbIdentity(UsbIdentityConfig cfg) async {
    final rsp = await _sendEncryptedRaw(
      Uint8List.fromList([
        0x28,
        cfg.profile.code,
        cfg.hideFidoInStealth ? 1 : 0,
      ]),
    );
    return decodeUsbIdentityResponse(rsp);
  }

  Future<Uint8List> _sendEncryptedRaw(
    Uint8List plainCmd, {
    Duration timeout = const Duration(seconds: 12),
  }) {
    return _serialized(() async {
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

      final rspFuture = _rpcReplies.stream.first.timeout(timeout);
      await _sendMessage(frame);
      return rspFuture;
    });
  }

  Future<GhostAck> _sendEncryptedCommand(
    Uint8List plainCmd, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final rspPlain = await _sendEncryptedRaw(plainCmd, timeout: timeout);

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
    _handshakeMsgs.close();
    _rpcReplies.close();
    _fidoPrompts.close();
  }
}
