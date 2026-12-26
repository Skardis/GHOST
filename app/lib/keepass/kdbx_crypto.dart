import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:xml/xml.dart';

/// Standard 8-byte Salsa20 nonce used by KeePass KDBX 3.1 inner random stream.
final Uint8List kdbxSalsa20Iv = Uint8List.fromList(const [
  0xE8, 0x30, 0x09, 0x4B, 0x97, 0x20, 0x5D, 0x2A,
]);

int _rotl32(int v, int c) => ((v << c) | ((v & 0xFFFFFFFF) >>> (32 - c))) & 0xFFFFFFFF;

int _readU32LE(Uint8List b, int off) =>
    (b[off] & 0xFF) |
    ((b[off + 1] & 0xFF) << 8) |
    ((b[off + 2] & 0xFF) << 16) |
    ((b[off + 3] & 0xFF) << 24);

void _writeU32LE(Uint8List b, int off, int v) {
  b[off] = v & 0xFF;
  b[off + 1] = (v >> 8) & 0xFF;
  b[off + 2] = (v >> 16) & 0xFF;
  b[off + 3] = (v >> 24) & 0xFF;
}

/// Pure-Dart stateful Salsa20/20 stream cipher (32-byte key, 8-byte nonce).
class Salsa20Stream {
  Salsa20Stream(Uint8List key32, Uint8List nonce8) {
    if (key32.length != 32) {
      throw ArgumentError.value(key32.length, 'key32', 'Must be 32 bytes');
    }
    if (nonce8.length != 8) {
      throw ArgumentError.value(nonce8.length, 'nonce8', 'Must be 8 bytes');
    }
    _state[0] = 0x61707865; // "expa"
    _state[1] = _readU32LE(key32, 0);
    _state[2] = _readU32LE(key32, 4);
    _state[3] = _readU32LE(key32, 8);
    _state[4] = _readU32LE(key32, 12);
    _state[5] = 0x3320646E; // "nd 3"
    _state[6] = _readU32LE(nonce8, 0);
    _state[7] = _readU32LE(nonce8, 4);
    _state[8] = 0; // counter low
    _state[9] = 0; // counter high
    _state[10] = 0x79622D32; // "2-by"
    _state[11] = _readU32LE(key32, 16);
    _state[12] = _readU32LE(key32, 20);
    _state[13] = _readU32LE(key32, 24);
    _state[14] = _readU32LE(key32, 28);
    _state[15] = 0x6B206574; // "te k"
  }

  final Uint32List _state = Uint32List(16);
  final Uint32List _work = Uint32List(16);
  final Uint8List _block = Uint8List(64);
  int _blockPos = 64;

  void _nextBlock() {
    for (var i = 0; i < 16; i++) {
      _work[i] = _state[i];
    }
    for (var i = 0; i < 10; i++) {
      // Column rounds
      _work[4] ^= _rotl32((_work[0] + _work[12]) & 0xFFFFFFFF, 7);
      _work[8] ^= _rotl32((_work[4] + _work[0]) & 0xFFFFFFFF, 9);
      _work[12] ^= _rotl32((_work[8] + _work[4]) & 0xFFFFFFFF, 13);
      _work[0] ^= _rotl32((_work[12] + _work[8]) & 0xFFFFFFFF, 18);

      _work[9] ^= _rotl32((_work[5] + _work[1]) & 0xFFFFFFFF, 7);
      _work[13] ^= _rotl32((_work[9] + _work[5]) & 0xFFFFFFFF, 9);
      _work[1] ^= _rotl32((_work[13] + _work[9]) & 0xFFFFFFFF, 13);
      _work[5] ^= _rotl32((_work[1] + _work[13]) & 0xFFFFFFFF, 18);

      _work[14] ^= _rotl32((_work[10] + _work[6]) & 0xFFFFFFFF, 7);
      _work[2] ^= _rotl32((_work[14] + _work[10]) & 0xFFFFFFFF, 9);
      _work[6] ^= _rotl32((_work[2] + _work[14]) & 0xFFFFFFFF, 13);
      _work[10] ^= _rotl32((_work[6] + _work[2]) & 0xFFFFFFFF, 18);

      _work[3] ^= _rotl32((_work[15] + _work[11]) & 0xFFFFFFFF, 7);
      _work[7] ^= _rotl32((_work[3] + _work[15]) & 0xFFFFFFFF, 9);
      _work[11] ^= _rotl32((_work[7] + _work[3]) & 0xFFFFFFFF, 13);
      _work[15] ^= _rotl32((_work[11] + _work[7]) & 0xFFFFFFFF, 18);

      // Row rounds
      _work[1] ^= _rotl32((_work[0] + _work[3]) & 0xFFFFFFFF, 7);
      _work[2] ^= _rotl32((_work[1] + _work[0]) & 0xFFFFFFFF, 9);
      _work[3] ^= _rotl32((_work[2] + _work[1]) & 0xFFFFFFFF, 13);
      _work[0] ^= _rotl32((_work[3] + _work[2]) & 0xFFFFFFFF, 18);

      _work[6] ^= _rotl32((_work[5] + _work[4]) & 0xFFFFFFFF, 7);
      _work[7] ^= _rotl32((_work[6] + _work[5]) & 0xFFFFFFFF, 9);
      _work[4] ^= _rotl32((_work[7] + _work[6]) & 0xFFFFFFFF, 13);
      _work[5] ^= _rotl32((_work[4] + _work[7]) & 0xFFFFFFFF, 18);

      _work[11] ^= _rotl32((_work[10] + _work[9]) & 0xFFFFFFFF, 7);
      _work[8] ^= _rotl32((_work[11] + _work[10]) & 0xFFFFFFFF, 9);
      _work[9] ^= _rotl32((_work[8] + _work[11]) & 0xFFFFFFFF, 13);
      _work[10] ^= _rotl32((_work[9] + _work[8]) & 0xFFFFFFFF, 18);

      _work[12] ^= _rotl32((_work[15] + _work[14]) & 0xFFFFFFFF, 7);
      _work[13] ^= _rotl32((_work[12] + _work[15]) & 0xFFFFFFFF, 9);
      _work[14] ^= _rotl32((_work[13] + _work[12]) & 0xFFFFFFFF, 13);
      _work[15] ^= _rotl32((_work[14] + _work[13]) & 0xFFFFFFFF, 18);
    }

    for (var i = 0; i < 16; i++) {
      _writeU32LE(_block, i * 4, (_work[i] + _state[i]) & 0xFFFFFFFF);
    }

    // Increment 64-bit block counter
    final nextLow = (_state[8] + 1) & 0xFFFFFFFF;
    _state[8] = nextLow;
    if (nextLow == 0) {
      _state[9] = (_state[9] + 1) & 0xFFFFFFFF;
    }
    _blockPos = 0;
  }

  Uint8List process(Uint8List input) {
    final out = Uint8List(input.length);
    for (var i = 0; i < input.length; i++) {
      if (_blockPos >= 64) _nextBlock();
      out[i] = input[i] ^ _block[_blockPos++];
    }
    return out;
  }

  void zeroize() {
    _state.fillRange(0, _state.length, 0);
    _work.fillRange(0, _work.length, 0);
    _block.fillRange(0, _block.length, 0);
    _blockPos = 64;
  }
}

/// Pure-Dart RFC 8439 stateful ChaCha20 stream cipher (32-byte key, 12-byte nonce).
class ChaCha20Stream {
  ChaCha20Stream(Uint8List key32, Uint8List nonce12, {int initialCounter = 0}) {
    if (key32.length != 32) {
      throw ArgumentError.value(key32.length, 'key32', 'Must be 32 bytes');
    }
    if (nonce12.length != 12) {
      throw ArgumentError.value(nonce12.length, 'nonce12', 'Must be 12 bytes');
    }
    _state[0] = 0x61707865;
    _state[1] = 0x3320646E;
    _state[2] = 0x79622D32;
    _state[3] = 0x6B206574;
    for (var i = 0; i < 8; i++) {
      _state[4 + i] = _readU32LE(key32, i * 4);
    }
    _state[12] = initialCounter & 0xFFFFFFFF;
    _state[13] = _readU32LE(nonce12, 0);
    _state[14] = _readU32LE(nonce12, 4);
    _state[15] = _readU32LE(nonce12, 8);
  }

  final Uint32List _state = Uint32List(16);
  final Uint32List _work = Uint32List(16);
  final Uint8List _block = Uint8List(64);
  int _blockPos = 64;

  void _quarterRound(int a, int b, int c, int d) {
    final w = _work;
    w[a] = (w[a] + w[b]) & 0xFFFFFFFF;
    w[d] = _rotl32(w[d] ^ w[a], 16);
    w[c] = (w[c] + w[d]) & 0xFFFFFFFF;
    w[b] = _rotl32(w[b] ^ w[c], 12);
    w[a] = (w[a] + w[b]) & 0xFFFFFFFF;
    w[d] = _rotl32(w[d] ^ w[a], 8);
    w[c] = (w[c] + w[d]) & 0xFFFFFFFF;
    w[b] = _rotl32(w[b] ^ w[c], 7);
  }

  void _nextBlock() {
    for (var i = 0; i < 16; i++) {
      _work[i] = _state[i];
    }
    for (var i = 0; i < 10; i++) {
      // Column rounds
      _quarterRound(0, 4, 8, 12);
      _quarterRound(1, 5, 9, 13);
      _quarterRound(2, 6, 10, 14);
      _quarterRound(3, 7, 11, 15);
      // Diagonal rounds
      _quarterRound(0, 5, 10, 15);
      _quarterRound(1, 6, 11, 12);
      _quarterRound(2, 7, 8, 13);
      _quarterRound(3, 4, 9, 14);
    }
    for (var i = 0; i < 16; i++) {
      _writeU32LE(_block, i * 4, (_work[i] + _state[i]) & 0xFFFFFFFF);
    }
    _state[12] = (_state[12] + 1) & 0xFFFFFFFF;
    _blockPos = 0;
  }

  Uint8List process(Uint8List input) {
    final out = Uint8List(input.length);
    for (var i = 0; i < input.length; i++) {
      if (_blockPos >= 64) _nextBlock();
      out[i] = input[i] ^ _block[_blockPos++];
    }
    return out;
  }

  void zeroize() {
    _state.fillRange(0, _state.length, 0);
    _work.fillRange(0, _work.length, 0);
    _block.fillRange(0, _block.length, 0);
    _blockPos = 64;
  }
}

/// Pure-Dart FIPS 197 AES-256 single-block encryptor (used by KeePass AES-KDF).
class Aes256Block {
  Aes256Block(Uint8List key32) {
    if (key32.length != 32) {
      throw ArgumentError.value(key32.length, 'key32', 'Must be 32 bytes');
    }
    _expandKey(key32);
  }

  static const List<int> _sbox = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
  ];

  static const List<int> _rcon = [
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40,
  ];

  final Uint8List _rk = Uint8List(240); // 15 * 16 bytes
  final Uint8List _tmp = Uint8List(16);

  void _expandKey(Uint8List key) {
    _rk.setRange(0, 32, key);
    var rconIdx = 1;
    for (var i = 32; i < 240; i += 4) {
      var t0 = _rk[i - 4];
      var t1 = _rk[i - 3];
      var t2 = _rk[i - 2];
      var t3 = _rk[i - 1];
      final mod32 = i % 32;
      if (mod32 == 0) {
        final orig0 = t0;
        t0 = _sbox[t1] ^ _rcon[rconIdx++];
        t1 = _sbox[t2];
        t2 = _sbox[t3];
        t3 = _sbox[orig0];
      } else if (mod32 == 16) {
        t0 = _sbox[t0];
        t1 = _sbox[t1];
        t2 = _sbox[t2];
        t3 = _sbox[t3];
      }
      _rk[i] = _rk[i - 32] ^ t0;
      _rk[i + 1] = _rk[i - 31] ^ t1;
      _rk[i + 2] = _rk[i - 30] ^ t2;
      _rk[i + 3] = _rk[i - 29] ^ t3;
    }
  }

  static int _xtime(int a) => ((a << 1) ^ ((a & 0x80) != 0 ? 0x1B : 0x00)) & 0xFF;

  /// Encrypts a 16-byte block in place.
  void encryptBlockInPlace(Uint8List s) {
    // Round 0: AddRoundKey
    for (var i = 0; i < 16; i++) {
      s[i] ^= _rk[i];
    }

    for (var round = 1; round <= 14; round++) {
      final rkOff = round * 16;
      // SubBytes + ShiftRows
      _tmp[0] = _sbox[s[0]];
      _tmp[1] = _sbox[s[5]];
      _tmp[2] = _sbox[s[10]];
      _tmp[3] = _sbox[s[15]];
      _tmp[4] = _sbox[s[4]];
      _tmp[5] = _sbox[s[9]];
      _tmp[6] = _sbox[s[14]];
      _tmp[7] = _sbox[s[3]];
      _tmp[8] = _sbox[s[8]];
      _tmp[9] = _sbox[s[13]];
      _tmp[10] = _sbox[s[2]];
      _tmp[11] = _sbox[s[7]];
      _tmp[12] = _sbox[s[12]];
      _tmp[13] = _sbox[s[1]];
      _tmp[14] = _sbox[s[6]];
      _tmp[15] = _sbox[s[11]];

      if (round < 14) {
        // MixColumns + AddRoundKey
        for (var c = 0; c < 16; c += 4) {
          final a0 = _tmp[c];
          final a1 = _tmp[c + 1];
          final a2 = _tmp[c + 2];
          final a3 = _tmp[c + 3];
          final t = a0 ^ a1 ^ a2 ^ a3;
          s[c] = a0 ^ t ^ _xtime(a0 ^ a1) ^ _rk[rkOff + c];
          s[c + 1] = a1 ^ t ^ _xtime(a1 ^ a2) ^ _rk[rkOff + c + 1];
          s[c + 2] = a2 ^ t ^ _xtime(a2 ^ a3) ^ _rk[rkOff + c + 2];
          s[c + 3] = a3 ^ t ^ _xtime(a3 ^ a0) ^ _rk[rkOff + c + 3];
        }
      } else {
        // Final round: no MixColumns
        for (var i = 0; i < 16; i++) {
          s[i] = _tmp[i] ^ _rk[rkOff + i];
        }
      }
    }
  }

  /// Encrypts a copy of a 16-byte block and returns it.
  Uint8List encryptBlock(Uint8List block16) {
    final out = Uint8List.fromList(block16);
    encryptBlockInPlace(out);
    return out;
  }

  void zeroize() {
    _rk.fillRange(0, _rk.length, 0);
    _tmp.fillRange(0, _tmp.length, 0);
  }
}

/// Runs KeePass AES-KDF in a background isolate so high round counts do not block the UI.
Future<Uint8List> aesKdfTransform(
  Uint8List compositeKey,
  Uint8List transformSeed,
  int rounds,
) async {
  if (compositeKey.length != 32 || transformSeed.length != 32) {
    throw ArgumentError('AES-KDF requires 32-byte compositeKey and transformSeed');
  }
  if (rounds < 1) {
    throw ArgumentError.value(rounds, 'rounds', 'Must be >= 1');
  }
  final keyCopy = Uint8List.fromList(compositeKey);
  final seedCopy = Uint8List.fromList(transformSeed);
  return Isolate.run(() {
    final left = Uint8List.sublistView(keyCopy, 0, 16);
    final right = Uint8List.sublistView(keyCopy, 16, 32);
    final aes = Aes256Block(seedCopy);
    try {
      for (var i = 0; i < rounds; i++) {
        aes.encryptBlockInPlace(left);
        aes.encryptBlockInPlace(right);
      }
      final digest = const DartSha256().hashSync(keyCopy);
      return Uint8List.fromList(digest.bytes);
    } finally {
      aes.zeroize();
      keyCopy.fillRange(0, keyCopy.length, 0);
      seedCopy.fillRange(0, seedCopy.length, 0);
    }
  });
}

/// Runs KeePass KDBX 4 Argon2d / Argon2id KDF using `package:cryptography`.
Future<Uint8List> argon2KdfTransform({
  required bool argon2id,
  required Uint8List compositeKey,
  required Uint8List salt,
  required int memoryKiB,
  required int iterations,
  required int parallelism,
  required int version,
}) async {
  if (parallelism < 1 || parallelism > 255) {
    throw ArgumentError.value(parallelism, 'parallelism', 'Invalid Argon2 parallelism');
  }
  if (iterations < 1 || iterations > 1000) {
    throw ArgumentError.value(iterations, 'iterations', 'Invalid Argon2 iterations');
  }
  if (memoryKiB < 8 * parallelism || memoryKiB > 512 * 1024) {
    throw ArgumentError.value(memoryKiB, 'memoryKiB', 'Invalid Argon2 memory size');
  }

  final state = DartArgon2State(
    version: version,
    mode: argon2id ? DartArgon2Mode.argon2id : DartArgon2Mode.argon2d,
    parallelism: parallelism,
    memory: memoryKiB,
    iterations: iterations,
    hashLength: 32,
  );
  try {
    final derived = await state.deriveKeyBytes(
      password: compositeKey,
      nonce: salt,
    );
    return Uint8List.fromList(derived);
  } finally {
    state.tryReleaseMemory();
  }
}

Uint8List _hexDecode(String hex) {
  final clean = hex.replaceAll(RegExp(r'\s+'), '');
  if (clean.length.isOdd) {
    throw const FormatException('Invalid hex length');
  }
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

bool _isAsciiHex(Uint8List bytes) {
  for (final b in bytes) {
    final isDigit = b >= 0x30 && b <= 0x39;
    final isUpper = b >= 0x41 && b <= 0x46;
    final isLower = b >= 0x61 && b <= 0x66;
    if (!isDigit && !isUpper && !isLower) return false;
  }
  return true;
}

/// Parses a KeePass keyfile (XML v2.0, XML v1.0, raw 32B, hex 64B, or arbitrary file hashed with SHA-256).
Uint8List parseKeepassKeyFile(Uint8List bytes) {
  try {
    final text = utf8.decode(bytes);
    if (text.contains('<KeyFile')) {
      final doc = XmlDocument.parse(text);
      final root = doc.rootElement;
      if (root.name.local == 'KeyFile') {
        final dataEl = root
            .findElements('Key')
            .expand((k) => k.findElements('Data'))
            .cast<XmlElement?>()
            .firstWhere((e) => e != null, orElse: () => null);
        if (dataEl != null) {
          final rawData = dataEl.innerText.replaceAll(RegExp(r'\s+'), '');
          final hashAttr = dataEl.getAttribute('Hash');
          if (hashAttr != null && hashAttr.trim().isNotEmpty) {
            // XML v2.0: hex key with 4-byte SHA-256 hash attribute
            final keyBytes = _hexDecode(rawData);
            final expectedHash = _hexDecode(hashAttr);
            final actualDigest = const DartSha256().hashSync(keyBytes).bytes;
            if (expectedHash.length != 4 ||
                actualDigest[0] != expectedHash[0] ||
                actualDigest[1] != expectedHash[1] ||
                actualDigest[2] != expectedHash[2] ||
                actualDigest[3] != expectedHash[3]) {
              throw const FormatException('KeePass v2.0 keyfile hash verification failed');
            }
            return keyBytes;
          } else {
            // XML v1.0: base64-encoded 32-byte key
            final keyBytes = base64Decode(rawData);
            if (keyBytes.length == 32) {
              return Uint8List.fromList(keyBytes);
            }
          }
        }
      }
    }
  } on FormatException catch (e) {
    if (e.message.contains('hash verification')) rethrow;
    // Otherwise fall through to binary keyfile handling.
  } on XmlException {
    // Fall through to binary keyfile handling.
  }

  if (bytes.length == 32) {
    return Uint8List.fromList(bytes);
  }
  if (bytes.length == 64 && _isAsciiHex(bytes)) {
    return _hexDecode(ascii.decode(bytes));
  }
  return Uint8List.fromList(const DartSha256().hashSync(bytes).bytes);
}

/// Derives the 32-byte KeePass composite key from optional password and optional keyfile bytes.
Uint8List buildCompositeKey({
  String? password,
  Uint8List? keyFileBytes,
}) {
  if (password == null && keyFileBytes == null) {
    throw ArgumentError('Provide at least a password or a keyfile');
  }
  final parts = <int>[];
  Uint8List? pwHash;
  Uint8List? kfHash;
  try {
    if (password != null) {
      final pwBytes = utf8.encode(password);
      pwHash = Uint8List.fromList(const DartSha256().hashSync(pwBytes).bytes);
      parts.addAll(pwHash);
    }
    if (keyFileBytes != null) {
      kfHash = parseKeepassKeyFile(keyFileBytes);
      parts.addAll(kfHash);
    }
    return Uint8List.fromList(const DartSha256().hashSync(parts).bytes);
  } finally {
    pwHash?.fillRange(0, pwHash.length, 0);
    kfHash?.fillRange(0, kfHash.length, 0);
    parts.fillRange(0, parts.length, 0);
  }
}

Uint8List computeSha256(List<int> data) =>
    Uint8List.fromList(const DartSha256().hashSync(data).bytes);

Uint8List computeSha512(List<int> data) =>
    Uint8List.fromList(const DartSha512().hashSync(data).bytes);

Uint8List computeHmacSha256(Uint8List key, List<int> data) {
  final mac = const DartHmac(DartSha256()).calculateMacSync(
    data,
    secretKeyData: SecretKeyData(key),
    nonce: const [],
  );
  return Uint8List.fromList(mac.bytes);
}

bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
