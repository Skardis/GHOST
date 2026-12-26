import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:xml/xml.dart';

import '../models/vault_item.dart';
import 'kdbx_crypto.dart';

class KdbxFormatException implements Exception {
  KdbxFormatException(this.message);
  final String message;

  @override
  String toString() => message;
}

class KdbxInvalidCredentialsException implements Exception {
  KdbxInvalidCredentialsException([
    this.message = 'Invalid master password or key file.',
  ]);
  final String message;

  @override
  String toString() => message;
}

class KdbxUnsupportedException implements Exception {
  KdbxUnsupportedException(this.message);
  final String message;

  @override
  String toString() => message;
}

const List<int> _kdbxSig = [
  0x03, 0xD9, 0xA2, 0x9A, 0x67, 0xFB, 0x4B, 0xB5,
];

const List<int> _cipherAes256Cbc = [
  0x31, 0xC1, 0xF2, 0xE6, 0xBF, 0x71, 0x43, 0x50,
  0xBE, 0x58, 0x05, 0x21, 0x6A, 0xFC, 0x5A, 0xFF,
];

const List<int> _cipherChaCha20 = [
  0xD6, 0x03, 0x8A, 0x2B, 0x8B, 0x6F, 0x4C, 0xB5,
  0xA5, 0x24, 0x33, 0x9A, 0x31, 0xDB, 0xB5, 0x9A,
];

const List<int> _kdfAesKdbx3 = [
  0xC9, 0xD9, 0xF3, 0x9A, 0x62, 0x8A, 0x44, 0x60,
  0xBF, 0x74, 0x0D, 0x08, 0xC1, 0x8A, 0x4F, 0xEA,
];

const List<int> _kdfAesKdbx4 = [
  0x7C, 0x02, 0xBB, 0x82, 0x79, 0xA7, 0x4A, 0xC0,
  0x92, 0x7D, 0x11, 0x4A, 0x00, 0x64, 0x82, 0x38,
];

const List<int> _kdfArgon2d = [
  0xEF, 0x63, 0x6D, 0xDF, 0x8C, 0x29, 0x44, 0x4B,
  0x91, 0xF7, 0xA9, 0xA4, 0x03, 0xE3, 0x0A, 0x0C,
];

const List<int> _kdfArgon2id = [
  0x9E, 0x29, 0x8B, 0x19, 0x56, 0xDB, 0x47, 0x73,
  0xB2, 0x3D, 0xFC, 0x3E, 0xC6, 0xF0, 0xA1, 0xE6,
];

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _OuterHeader {
  int majorVersion = 0;
  int minorVersion = 0;
  Uint8List? cipherId;
  int compressionFlags = 0;
  Uint8List? masterSeed;
  Uint8List? transformSeed;
  int transformRounds = 0;
  Uint8List? encryptionIv;
  Uint8List? protectedStreamKey;
  Uint8List? streamStartBytes;
  int innerRandomStreamId = 0;
  Map<String, dynamic>? kdfParams;
  int headerEndOffset = 0;
}

class KdbxReader {
  static bool isValidKdbxHeader(Uint8List bytes) {
    if (bytes.length < 12) return false;
    for (var i = 0; i < _kdbxSig.length; i++) {
      if (bytes[i] != _kdbxSig[i]) return false;
    }
    final major = bytes[10] | (bytes[11] << 8);
    return major == 3 || major == 4;
  }

  static Future<List<VaultLoginItem>> decryptKdbxWithCompositeKey(
    Uint8List fileBytes,
    Uint8List compositeKey,
  ) async {
    if (!isValidKdbxHeader(fileBytes)) {
      throw KdbxFormatException(
        'Selected file is not a valid KeePass (.kdbx) v3/v4 database.',
      );
    }
    if (compositeKey.length != 32) {
      throw ArgumentError.value(compositeKey.length, 'compositeKey', 'Must be 32 bytes');
    }

    final header = _parseOuterHeader(fileBytes);
    final cipherId = header.cipherId;
    if (cipherId == null) {
      throw KdbxFormatException('Missing CipherID in KDBX header.');
    }
    final isAes = _bytesEqual(cipherId, _cipherAes256Cbc);
    final isChaCha = _bytesEqual(cipherId, _cipherChaCha20);
    if (!isAes && !isChaCha) {
      throw KdbxUnsupportedException(
        'Unsupported KDBX cipher (only AES-256-CBC and ChaCha20 are supported).',
      );
    }
    if (header.masterSeed == null || header.masterSeed!.length != 32) {
      throw KdbxFormatException('Invalid or missing MasterSeed in KDBX header.');
    }
    if (header.encryptionIv == null) {
      throw KdbxFormatException('Missing EncryptionIV in KDBX header.');
    }

    if (header.majorVersion == 3) {
      return _decryptV3(fileBytes, header, compositeKey, isAes: isAes);
    } else if (header.majorVersion == 4) {
      return _decryptV4(fileBytes, header, compositeKey, isAes: isAes);
    } else {
      throw KdbxUnsupportedException(
        'Unsupported KDBX version: ${header.majorVersion}',
      );
    }
  }

  static _OuterHeader _parseOuterHeader(Uint8List bytes) {
    final bd = ByteData.sublistView(bytes);
    final header = _OuterHeader()
      ..minorVersion = bd.getUint16(8, Endian.little)
      ..majorVersion = bd.getUint16(10, Endian.little);

    var off = 12;
    while (true) {
      if (off >= bytes.length) {
        throw KdbxFormatException('Unexpected end of KDBX header.');
      }
      final fieldId = bytes[off++];
      final int fieldLen;
      if (header.majorVersion == 4) {
        if (off + 4 > bytes.length) {
          throw KdbxFormatException('Truncated KDBX4 header field length.');
        }
        fieldLen = bd.getUint32(off, Endian.little);
        off += 4;
      } else {
        if (off + 2 > bytes.length) {
          throw KdbxFormatException('Truncated KDBX3 header field length.');
        }
        fieldLen = bd.getUint16(off, Endian.little);
        off += 2;
      }
      if (off + fieldLen > bytes.length) {
        throw KdbxFormatException('Truncated KDBX header field data.');
      }
      final data = Uint8List.sublistView(bytes, off, off + fieldLen);
      off += fieldLen;

      switch (fieldId) {
        case 0: // End of header
          header.headerEndOffset = off;
          return header;
        case 2: // CipherID
          header.cipherId = Uint8List.fromList(data);
          break;
        case 3: // CompressionFlags
          if (data.length >= 4) {
            header.compressionFlags = ByteData.sublistView(data).getUint32(0, Endian.little);
          }
          break;
        case 4: // MasterSeed
          header.masterSeed = Uint8List.fromList(data);
          break;
        case 5: // TransformSeed (v3)
          header.transformSeed = Uint8List.fromList(data);
          break;
        case 6: // TransformRounds (v3)
          if (data.length >= 8) {
            header.transformRounds = ByteData.sublistView(data).getUint64(0, Endian.little);
          }
          break;
        case 7: // EncryptionIV
          header.encryptionIv = Uint8List.fromList(data);
          break;
        case 8: // ProtectedStreamKey (v3)
          header.protectedStreamKey = Uint8List.fromList(data);
          break;
        case 9: // StreamStartBytes (v3)
          header.streamStartBytes = Uint8List.fromList(data);
          break;
        case 10: // InnerRandomStreamID (v3)
          if (data.length >= 4) {
            header.innerRandomStreamId =
                ByteData.sublistView(data).getUint32(0, Endian.little);
          }
          break;
        case 11: // KdfParameters (v4 VariantDictionary)
          header.kdfParams = _parseVariantDictionary(data);
          break;
        default:
          break;
      }
    }
  }

  static Map<String, dynamic> _parseVariantDictionary(Uint8List data) {
    if (data.length < 3) {
      throw KdbxFormatException('Truncated VariantDictionary.');
    }
    final bd = ByteData.sublistView(data);
    final version = bd.getUint16(0, Endian.little);
    final major = (version >> 8) & 0xFF;
    if (major != 1) {
      throw KdbxUnsupportedException('Unsupported VariantDictionary version: $major');
    }

    final map = <String, dynamic>{};
    var off = 2;
    while (off < data.length) {
      final type = data[off++];
      if (type == 0) break;
      if (off + 4 > data.length) {
        throw KdbxFormatException('Truncated VariantDictionary key length.');
      }
      final keyLen = bd.getUint32(off, Endian.little);
      off += 4;
      if (off + keyLen + 4 > data.length) {
        throw KdbxFormatException('Truncated VariantDictionary entry.');
      }
      final key = utf8.decode(Uint8List.sublistView(data, off, off + keyLen));
      off += keyLen;
      final valLen = bd.getUint32(off, Endian.little);
      off += 4;
      if (off + valLen > data.length) {
        throw KdbxFormatException('Truncated VariantDictionary value.');
      }
      final valBytes = Uint8List.sublistView(data, off, off + valLen);
      final valBd = ByteData.sublistView(valBytes);
      off += valLen;

      switch (type) {
        case 0x04: // uint32
          map[key] = valBd.getUint32(0, Endian.little);
          break;
        case 0x05: // uint64
          map[key] = valBd.getUint64(0, Endian.little);
          break;
        case 0x08: // bool
          map[key] = valBytes.isNotEmpty && valBytes[0] != 0;
          break;
        case 0x0C: // int32
          map[key] = valBd.getInt32(0, Endian.little);
          break;
        case 0x0D: // int64
          map[key] = valBd.getInt64(0, Endian.little);
          break;
        case 0x18: // string
          map[key] = utf8.decode(valBytes);
          break;
        case 0x42: // bytes
          map[key] = Uint8List.fromList(valBytes);
          break;
        default:
          map[key] = Uint8List.fromList(valBytes);
          break;
      }
    }
    return map;
  }

  static Future<Uint8List> _decryptOuterPayload(
    Uint8List cipherBytes,
    Uint8List cipherKey,
    Uint8List iv, {
    required bool isAes,
  }) async {
    if (isAes) {
      if (iv.length != 16) {
        throw KdbxFormatException('AES-256-CBC requires a 16-byte IV.');
      }
      final aes = const DartAesCbc.with256bits(
        macAlgorithm: MacAlgorithm.empty,
      );
      final plain = await aes.decrypt(
        SecretBox(cipherBytes, nonce: iv, mac: Mac.empty),
        secretKey: SecretKey(cipherKey),
      );
      return Uint8List.fromList(plain);
    } else {
      if (iv.length != 12) {
        throw KdbxFormatException('ChaCha20 requires a 12-byte IV.');
      }
      final stream = ChaCha20Stream(cipherKey, iv);
      try {
        return stream.process(cipherBytes);
      } finally {
        stream.zeroize();
      }
    }
  }

  static Uint8List _maybeDecompress(Uint8List data, int compressionFlags) {
    if (compressionFlags == 0) return data;
    if (compressionFlags == 1) {
      return Uint8List.fromList(gzip.decode(data));
    }
    throw KdbxUnsupportedException(
      'Unsupported KDBX compression flag: $compressionFlags',
    );
  }

  static Future<List<VaultLoginItem>> _decryptV3(
    Uint8List fileBytes,
    _OuterHeader header,
    Uint8List compositeKey, {
    required bool isAes,
  }) async {
    if (header.transformSeed == null ||
        header.streamStartBytes == null ||
        header.streamStartBytes!.length != 32) {
      throw KdbxFormatException('Incomplete KDBX 3.1 header.');
    }

    final transformed = await aesKdfTransform(
      compositeKey,
      header.transformSeed!,
      header.transformRounds,
    );
    final masterKey = computeSha256([...header.masterSeed!, ...transformed]);
    transformed.fillRange(0, transformed.length, 0);

    Uint8List decrypted;
    try {
      final cipherBytes =
          Uint8List.sublistView(fileBytes, header.headerEndOffset);
      decrypted = await _decryptOuterPayload(
        cipherBytes,
        masterKey,
        header.encryptionIv!,
        isAes: isAes,
      );
    } catch (_) {
      throw KdbxInvalidCredentialsException();
    } finally {
      masterKey.fillRange(0, masterKey.length, 0);
    }

    if (decrypted.length < 32 ||
        !constantTimeEquals(
          Uint8List.sublistView(decrypted, 0, 32),
          header.streamStartBytes!,
        )) {
      throw KdbxInvalidCredentialsException();
    }

    final hashedPayload = _readV3HashedBlocks(Uint8List.sublistView(decrypted, 32));
    final xmlBytes = _maybeDecompress(hashedPayload, header.compressionFlags);
    final xmlText = utf8.decode(xmlBytes);

    return _parseAndDecryptXml(
      xmlText,
      innerStreamId: header.innerRandomStreamId,
      innerStreamKey: header.protectedStreamKey,
    );
  }

  static Uint8List _readV3HashedBlocks(Uint8List data) {
    final bd = ByteData.sublistView(data);
    final out = BytesBuilder(copy: false);
    var off = 0;
    var expectedIdx = 0;
    while (true) {
      if (off + 40 > data.length) {
        throw KdbxFormatException('Truncated KDBX 3.1 hashed block.');
      }
      final blockIdx = bd.getUint32(off, Endian.little);
      off += 4;
      final hash = Uint8List.sublistView(data, off, off + 32);
      off += 32;
      final blockLen = bd.getUint32(off, Endian.little);
      off += 4;
      if (blockIdx != expectedIdx) {
        throw KdbxFormatException('Unexpected block index in KDBX 3.1 stream.');
      }
      if (blockLen == 0) {
        break;
      }
      if (off + blockLen > data.length) {
        throw KdbxFormatException('Truncated KDBX 3.1 block payload.');
      }
      final block = Uint8List.sublistView(data, off, off + blockLen);
      off += blockLen;
      final actualHash = computeSha256(block);
      if (!constantTimeEquals(actualHash, hash)) {
        throw KdbxFormatException('KDBX 3.1 block SHA-256 verification failed.');
      }
      out.add(block);
      expectedIdx++;
    }
    return out.toBytes();
  }

  static Uint8List _hmacBlockKey(Uint8List hmacKey64, int blockIndex) {
    final buf = Uint8List(8 + hmacKey64.length);
    ByteData.sublistView(buf).setUint64(0, blockIndex, Endian.little);
    buf.setRange(8, buf.length, hmacKey64);
    try {
      return computeSha512(buf);
    } finally {
      buf.fillRange(0, buf.length, 0);
    }
  }

  static Future<Uint8List> _deriveV4TransformedKey(
    Uint8List compositeKey,
    Map<String, dynamic> kdf,
  ) async {
    final uuid = kdf[r'$UUID'];
    if (uuid is! Uint8List || uuid.length != 16) {
      throw KdbxFormatException('Missing KDF UUID in KDBX 4 header.');
    }

    if (_bytesEqual(uuid, _kdfAesKdbx3) || _bytesEqual(uuid, _kdfAesKdbx4)) {
      final seed = kdf['S'] as Uint8List?;
      final rounds = (kdf['R'] as num?)?.toInt();
      if (seed == null || rounds == null) {
        throw KdbxFormatException('Invalid AES-KDF parameters in KDBX 4 header.');
      }
      return aesKdfTransform(compositeKey, seed, rounds);
    }

    final isArgon2d = _bytesEqual(uuid, _kdfArgon2d);
    final isArgon2id = _bytesEqual(uuid, _kdfArgon2id);
    if (isArgon2d || isArgon2id) {
      final salt = kdf['S'] as Uint8List?;
      final parallelism = (kdf['P'] as num?)?.toInt();
      final memoryBytes = (kdf['M'] as num?)?.toInt();
      final iterations = (kdf['I'] as num?)?.toInt();
      final version = (kdf['V'] as num?)?.toInt() ?? 0x13;
      if (salt == null ||
          parallelism == null ||
          memoryBytes == null ||
          iterations == null) {
        throw KdbxFormatException('Invalid Argon2 parameters in KDBX 4 header.');
      }
      final memoryKiB = memoryBytes ~/ 1024;
      return argon2KdfTransform(
        argon2id: isArgon2id,
        compositeKey: compositeKey,
        salt: salt,
        memoryKiB: memoryKiB,
        iterations: iterations,
        parallelism: parallelism,
        version: version,
      );
    }

    throw KdbxUnsupportedException('Unsupported KDBX 4 KDF.');
  }

  static Future<List<VaultLoginItem>> _decryptV4(
    Uint8List fileBytes,
    _OuterHeader header,
    Uint8List compositeKey, {
    required bool isAes,
  }) async {
    final hdrEnd = header.headerEndOffset;
    if (hdrEnd + 64 > fileBytes.length) {
      throw KdbxFormatException('Truncated KDBX 4 header hashes.');
    }
    final headerBytes = Uint8List.sublistView(fileBytes, 0, hdrEnd);
    final expectedHeaderHash = Uint8List.sublistView(fileBytes, hdrEnd, hdrEnd + 32);
    final expectedHeaderHmac =
        Uint8List.sublistView(fileBytes, hdrEnd + 32, hdrEnd + 64);

    final actualHeaderHash = computeSha256(headerBytes);
    if (!constantTimeEquals(actualHeaderHash, expectedHeaderHash)) {
      throw KdbxFormatException('KDBX 4 header SHA-256 mismatch.');
    }

    final kdf = header.kdfParams;
    if (kdf == null) {
      throw KdbxFormatException('Missing KdfParameters in KDBX 4 header.');
    }

    final transformed = await _deriveV4TransformedKey(compositeKey, kdf);
    final combined = <int>[...header.masterSeed!, ...transformed];
    transformed.fillRange(0, transformed.length, 0);
    final masterKey = computeSha256(combined);
    final hmacKeyMaterial = <int>[...combined, 0x01];
    combined.fillRange(0, combined.length, 0);
    final hmacKey = computeSha512(hmacKeyMaterial);
    hmacKeyMaterial.fillRange(0, hmacKeyMaterial.length, 0);

    try {
      // Verify header HMAC with block index 0xFFFFFFFFFFFFFFFF (-1 as signed int64)
      final hdrHmacKey = _hmacBlockKey(hmacKey, -1);
      final actualHeaderHmac = computeHmacSha256(hdrHmacKey, headerBytes);
      hdrHmacKey.fillRange(0, hdrHmacKey.length, 0);
      if (!constantTimeEquals(actualHeaderHmac, expectedHeaderHmac)) {
        throw KdbxInvalidCredentialsException();
      }

      final cipherBytes = _readV4HmacBlocks(
        Uint8List.sublistView(fileBytes, hdrEnd + 64),
        hmacKey,
      );

      final rawInner = await _decryptOuterPayload(
        cipherBytes,
        masterKey,
        header.encryptionIv!,
        isAes: isAes,
      );
      final innerBytes = _maybeDecompress(rawInner, header.compressionFlags);
      final inner = _parseV4InnerHeader(innerBytes);
      final xmlText = utf8.decode(
        Uint8List.sublistView(innerBytes, inner.endOffset),
      );

      return _parseAndDecryptXml(
        xmlText,
        innerStreamId: inner.streamId,
        innerStreamKey: inner.streamKey,
      );
    } finally {
      masterKey.fillRange(0, masterKey.length, 0);
      hmacKey.fillRange(0, hmacKey.length, 0);
    }
  }

  static Uint8List _readV4HmacBlocks(Uint8List data, Uint8List hmacKey) {
    final bd = ByteData.sublistView(data);
    final out = BytesBuilder(copy: false);
    var off = 0;
    var blockIdx = 0;
    while (true) {
      if (off + 36 > data.length) {
        throw KdbxFormatException('Truncated KDBX 4 HMAC block.');
      }
      final storedHmac = Uint8List.sublistView(data, off, off + 32);
      off += 32;
      final blockLenBytes = Uint8List.sublistView(data, off, off + 4);
      final blockLen = bd.getUint32(off, Endian.little);
      off += 4;
      if (off + blockLen > data.length) {
        throw KdbxFormatException('Truncated KDBX 4 block payload.');
      }
      final block = Uint8List.sublistView(data, off, off + blockLen);
      off += blockLen;

      final msg = Uint8List(8 + 4 + blockLen);
      ByteData.sublistView(msg).setUint64(0, blockIdx, Endian.little);
      msg.setRange(8, 12, blockLenBytes);
      msg.setRange(12, msg.length, block);

      final bKey = _hmacBlockKey(hmacKey, blockIdx);
      final actualHmac = computeHmacSha256(bKey, msg);
      bKey.fillRange(0, bKey.length, 0);

      if (!constantTimeEquals(actualHmac, storedHmac)) {
        throw KdbxFormatException('KDBX 4 block HMAC verification failed.');
      }
      if (blockLen == 0) {
        break;
      }
      out.add(block);
      blockIdx++;
    }
    return out.toBytes();
  }

  static ({int streamId, Uint8List? streamKey, int endOffset})
      _parseV4InnerHeader(Uint8List data) {
    final bd = ByteData.sublistView(data);
    var off = 0;
    var streamId = 0;
    Uint8List? streamKey;

    while (true) {
      if (off + 5 > data.length) {
        throw KdbxFormatException('Truncated KDBX 4 inner header.');
      }
      final fieldId = data[off++];
      final fieldLen = bd.getUint32(off, Endian.little);
      off += 4;
      if (off + fieldLen > data.length) {
        throw KdbxFormatException('Truncated KDBX 4 inner header field.');
      }
      final val = Uint8List.sublistView(data, off, off + fieldLen);
      off += fieldLen;

      switch (fieldId) {
        case 0: // End
          return (streamId: streamId, streamKey: streamKey, endOffset: off);
        case 1: // InnerRandomStreamID
          if (val.length >= 4) {
            streamId = ByteData.sublistView(val).getUint32(0, Endian.little);
          }
          break;
        case 2: // InnerRandomStreamKey
          streamKey = Uint8List.fromList(val);
          break;
        default: // 3 = Binary attachments (ignored)
          break;
      }
    }
  }

  static List<VaultLoginItem> _parseAndDecryptXml(
    String xmlText, {
    required int innerStreamId,
    required Uint8List? innerStreamKey,
  }) {
    final doc = XmlDocument.parse(xmlText);

    Salsa20Stream? salsa;
    ChaCha20Stream? chacha;
    if (innerStreamId == 2 && innerStreamKey != null) {
      final key = computeSha256(innerStreamKey);
      salsa = Salsa20Stream(key, kdbxSalsa20Iv);
      key.fillRange(0, key.length, 0);
    } else if (innerStreamId == 3 && innerStreamKey != null) {
      final h = computeSha512(innerStreamKey);
      final key = Uint8List.fromList(h.sublist(0, 32));
      final nonce = Uint8List.fromList(h.sublist(32, 44));
      chacha = ChaCha20Stream(key, nonce);
      h.fillRange(0, h.length, 0);
      key.fillRange(0, key.length, 0);
      nonce.fillRange(0, nonce.length, 0);
    } else if (innerStreamId != 0) {
      throw KdbxUnsupportedException(
        'Unsupported inner random stream ID: $innerStreamId',
      );
    }

    // CRITICAL: Decrypt ALL <Value Protected="True"> elements in strict XML
    // document order BEFORE skipping Recycle Bin or <History> entries.
    try {
      final protectedValues = <XmlElement>[];
      for (final node in doc.descendants) {
        if (node is! XmlElement || node.name.local != 'Value') continue;
        final protectedAttr = node.getAttribute('Protected');
        if (protectedAttr != null && protectedAttr.toLowerCase() == 'true') {
          protectedValues.add(node);
        }
      }
      for (final node in protectedValues) {
        final b64 = node.innerText.trim();
        if (b64.isEmpty) continue;
        final cipher = Uint8List.fromList(base64Decode(b64));
        Uint8List plain;
        if (salsa != null) {
          plain = salsa.process(cipher);
        } else if (chacha != null) {
          plain = chacha.process(cipher);
        } else {
          plain = cipher;
        }
        node.innerText = utf8.decode(plain);
      }
    } finally {
      salsa?.zeroize();
      chacha?.zeroize();
    }

    final rootEl = doc.rootElement;
    final metaEl = _firstChild(rootEl, 'Meta');
    final recycleEnabled =
        (_firstChild(metaEl, 'RecycleBinEnabled')?.innerText.trim().toLowerCase() ?? 'true') != 'false';
    final recycleUuid = recycleEnabled
        ? _firstChild(metaEl, 'RecycleBinUuid')?.innerText.trim()
        : null;

    final dbRoot = _firstChild(_firstChild(rootEl, 'Root'), 'Group');
    if (dbRoot == null) return const [];

    final items = <VaultLoginItem>[];
    var fallbackIdx = 0;

    void walkGroup(XmlElement group) {
      final groupUuid = _firstChild(group, 'UUID')?.innerText.trim();
      if (recycleUuid != null &&
          recycleUuid.isNotEmpty &&
          groupUuid == recycleUuid) {
        return;
      }

      for (final entry in group.findElements('Entry')) {
        fallbackIdx++;
        final uuid = _firstChild(entry, 'UUID')?.innerText.trim();
        final fields = <String, String>{};
        for (final s in entry.findElements('String')) {
          final k = _firstChild(s, 'Key')?.innerText.trim();
          final v = _firstChild(s, 'Value')?.innerText;
          if (k != null && k.isNotEmpty && v != null) {
            fields[k] = v;
          }
        }

        final title = (fields['Title'] ?? '').trim();
        final username = fields['UserName'];
        final password = fields['Password'];
        final url = (fields['URL'] ?? '').trim();
        final totp = _extractTotp(fields);

        final hasAnyContent = title.isNotEmpty ||
            (username != null && username.isNotEmpty) ||
            (password != null && password.isNotEmpty) ||
            totp != null;
        if (!hasAnyContent) continue;

        items.add(
          VaultLoginItem(
            id: (uuid != null && uuid.isNotEmpty) ? uuid : 'kp_$fallbackIdx',
            name: title.isNotEmpty ? title : 'Unnamed',
            username: (username != null && username.isNotEmpty) ? username : null,
            password: (password != null && password.isNotEmpty) ? password : null,
            uris: url.isNotEmpty ? [url] : const [],
            totp: totp,
          ),
        );
      }

      for (final subGroup in group.findElements('Group')) {
        walkGroup(subGroup);
      }
    }

    walkGroup(dbRoot);
    items.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return items;
  }

  static XmlElement? _firstChild(XmlElement? parent, String localName) {
    if (parent == null) return null;
    for (final child in parent.childElements) {
      if (child.name.local == localName) return child;
    }
    return null;
  }

  static String? _extractTotp(Map<String, String> fields) {
    // 1. KeePassXC / KeePassDX standard `otp` field
    final otp = fields['otp']?.trim();
    if (otp != null && otp.isNotEmpty) {
      return otp;
    }

    // 2. KeeTrayTOTP / KeePass2 plugin: `TOTP Seed` + optional `TOTP Settings`
    final totpSeed = fields['TOTP Seed']?.trim();
    if (totpSeed != null && totpSeed.isNotEmpty) {
      final settings = fields['TOTP Settings']?.trim() ?? '';
      final parts = settings.split(';');
      final period = (parts.isNotEmpty ? int.tryParse(parts[0].trim()) : null) ?? 30;
      final sizePart = parts.length > 1 ? parts[1].trim() : '6';
      if (sizePart.toUpperCase() == 'S') {
        return 'steam://${totpSeed.replaceAll(RegExp(r'\s+'), '')}';
      }
      final digits = int.tryParse(sizePart) ?? 6;
      return Uri(
        scheme: 'otpauth',
        host: 'totp',
        path: '/KeePass',
        queryParameters: {
          'secret': totpSeed.replaceAll(RegExp(r'\s+'), ''),
          'period': period.toString(),
          'digits': digits.toString(),
        },
      ).toString();
    }

    // 3. Official KeePass 2.47+ built-in `TimeOtp-Secret-Base32`
    final timeOtpSecret = fields['TimeOtp-Secret-Base32']?.trim();
    if (timeOtpSecret != null && timeOtpSecret.isNotEmpty) {
      final period = fields['TimeOtp-Period']?.trim() ?? '30';
      final digits = fields['TimeOtp-Length']?.trim() ?? '6';
      final rawAlgo = (fields['TimeOtp-Algorithm']?.trim() ?? 'HMAC-SHA-1').toUpperCase();
      final String algo;
      if (rawAlgo.contains('512')) {
        algo = 'SHA512';
      } else if (rawAlgo.contains('256')) {
        algo = 'SHA256';
      } else {
        algo = 'SHA1';
      }
      return Uri(
        scheme: 'otpauth',
        host: 'totp',
        path: '/KeePass',
        queryParameters: {
          'secret': timeOtpSecret.replaceAll(RegExp(r'\s+'), ''),
          'period': period,
          'digits': digits,
          'algorithm': algo,
        },
      ).toString();
    }

    return null;
  }
}
