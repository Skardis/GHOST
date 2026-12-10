import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

class StretchedKey {
  const StretchedKey({required this.encKey, required this.macKey});

  final Uint8List encKey;
  final Uint8List macKey;

  void zeroize() {
    encKey.fillRange(0, encKey.length, 0);
    macKey.fillRange(0, macKey.length, 0);
  }
}

class BitwardenCrypto {
  static final Sha256 _sha256 = Sha256();
  static final Hmac _hmacSha256 = Hmac.sha256();
  static final AesCbc _aesCbc = AesCbc.with256bits(macAlgorithm: MacAlgorithm.empty);

  /// Derives the 32-byte Master Key using PBKDF2-SHA256 (kdf=0) or Argon2id (kdf=1).
  static Future<Uint8List> deriveMasterKey({
    required String email,
    required String masterPassword,
    required int kdf,
    required int kdfIterations,
    int? kdfMemoryMiB,
    int? kdfParallelism,
  }) async {
    final normalizedEmail = utf8.encode(email.trim().toLowerCase());
    final passwordBytes = utf8.encode(masterPassword);

    if (kdf == 0) {
      final pbkdf2 = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: kdfIterations,
        bits: 256,
      );
      final key = await pbkdf2.deriveKey(
        secretKey: SecretKey(passwordBytes),
        nonce: normalizedEmail,
      );
      return Uint8List.fromList(await key.extractBytes());
    } else if (kdf == 1) {
      final emailHash = (await _sha256.hash(normalizedEmail)).bytes;
      final argon2 = Argon2id(
        parallelism: kdfParallelism ?? 4,
        memory: (kdfMemoryMiB ?? 64) * 1024, // KiB
        iterations: kdfIterations,
        hashLength: 32,
      );
      final key = await argon2.deriveKey(
        secretKey: SecretKey(passwordBytes),
        nonce: emailHash,
      );
      return Uint8List.fromList(await key.extractBytes());
    } else {
      throw UnsupportedError('Unsupported Bitwarden KDF type: $kdf');
    }
  }

  /// Derives the Master Password Hash sent to `/connect/token`:
  /// PBKDF2-HMAC-SHA256(password = masterKey, salt = masterPassword, 1 iteration) -> Base64.
  static Future<String> deriveMasterPasswordHash({
    required Uint8List masterKey,
    required String masterPassword,
  }) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 1,
      bits: 256,
    );
    final derived = await pbkdf2.deriveKey(
      secretKey: SecretKey(masterKey),
      nonce: utf8.encode(masterPassword),
    );
    return base64Encode(await derived.extractBytes());
  }

  /// Stretches a 32-byte Master Key into `(encKey, macKey)` via HKDF-Expand-only
  /// (`HMAC-SHA256(masterKey, "enc" || 0x01)` and `HMAC-SHA256(masterKey, "mac" || 0x01)`).
  static Future<StretchedKey> stretchMasterKey(Uint8List masterKey) async {
    final encMac = await _hmacSha256.calculateMac(
      [...utf8.encode('enc'), 0x01],
      secretKey: SecretKey(masterKey),
    );
    final macMac = await _hmacSha256.calculateMac(
      [...utf8.encode('mac'), 0x01],
      secretKey: SecretKey(masterKey),
    );
    return StretchedKey(
      encKey: Uint8List.fromList(encMac.bytes),
      macKey: Uint8List.fromList(macMac.bytes),
    );
  }

  /// Decrypts a Bitwarden CipherString (`2.<iv_b64>|<ct_b64>|<mac_b64>` or `0.<iv_b64>|<ct_b64>`).
  static Future<Uint8List> decryptCipherBytes(
    String cipherString,
    StretchedKey keys,
  ) async {
    final dotIdx = cipherString.indexOf('.');
    if (dotIdx <= 0) {
      throw const FormatException('Invalid CipherString prefix');
    }
    final encType = int.parse(cipherString.substring(0, dotIdx));
    final parts = cipherString.substring(dotIdx + 1).split('|');

    if (encType == 2) {
      if (parts.length != 3) {
        throw const FormatException('Invalid EncType 2 CipherString');
      }
      final iv = base64Decode(parts[0]);
      final ct = base64Decode(parts[1]);
      final expectedMac = base64Decode(parts[2]);

      final computed = await _hmacSha256.calculateMac(
        [...iv, ...ct],
        secretKey: SecretKey(keys.macKey),
      );
      if (!_constantTimeEquals(computed.bytes, expectedMac)) {
        throw StateError('Bitwarden CipherString MAC verification failed');
      }

      final plain = await _aesCbc.decrypt(
        SecretBox(ct, nonce: iv, mac: Mac.empty),
        secretKey: SecretKey(keys.encKey),
      );
      return Uint8List.fromList(plain);
    } else if (encType == 0) {
      if (parts.length != 2) {
        throw const FormatException('Invalid EncType 0 CipherString');
      }
      final iv = base64Decode(parts[0]);
      final ct = base64Decode(parts[1]);
      final plain = await _aesCbc.decrypt(
        SecretBox(ct, nonce: iv, mac: Mac.empty),
        secretKey: SecretKey(keys.encKey),
      );
      return Uint8List.fromList(plain);
    } else {
      throw UnsupportedError('Unsupported CipherString encType: $encType');
    }
  }

  static Future<String?> decryptOptionalString(
    String? cipherString,
    StretchedKey keys,
  ) async {
    if (cipherString == null || cipherString.isEmpty) return null;
    final bytes = await decryptCipherBytes(cipherString, keys);
    try {
      return utf8.decode(bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
