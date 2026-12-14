import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../models/fido_drive.dart';

class FidoBackupBundle {
  const FidoBackupBundle({
    required this.masterSecret,
    required this.signCounter,
    required this.creds,
    required this.createdAtIso,
  });

  final Uint8List masterSecret;
  final int signCounter;
  final List<FidoResidentCred> creds;
  final String createdAtIso;
}

class FidoBackupCrypto {
  static const String formatTag = 'ghost-fido-backup-v1';
  static const int defaultIterations = 100000;

  static final AesGcm _aesGcm = AesGcm.with256bits();
  static final Random _rng = Random.secure();

  static Uint8List _randomBytes(int len) {
    final out = Uint8List(len);
    for (var i = 0; i < len; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }

  static Future<SecretKey> _deriveKey(
    String passphrase,
    Uint8List salt,
    int iterations,
  ) {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    );
    return pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
  }

  static Future<Uint8List> encryptBackup({
    required Uint8List masterSecret,
    required int signCounter,
    required List<FidoResidentCred> creds,
    required String passphrase,
  }) async {
    if (passphrase.isEmpty) {
      throw ArgumentError('Passphrase cannot be empty');
    }
    if (masterSecret.length != 32) {
      throw ArgumentError('masterSecret must be 32 bytes');
    }

    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = await _deriveKey(passphrase, salt, defaultIterations);

    final innerPayload = jsonEncode({
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'masterSecret': base64Encode(masterSecret),
      'signCounter': signCounter,
      'creds': creds.map((c) => c.toJson()).toList(),
    });

    final box = await _aesGcm.encrypt(
      utf8.encode(innerPayload),
      secretKey: key,
      nonce: nonce,
      aad: utf8.encode(formatTag),
    );

    final outer = jsonEncode({
      'format': formatTag,
      'kdf': 'pbkdf2-sha256',
      'iterations': defaultIterations,
      'salt': base64Encode(salt),
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    });
    return Uint8List.fromList(utf8.encode(outer));
  }

  static Future<FidoBackupBundle> decryptBackup({
    required Uint8List fileBytes,
    required String passphrase,
  }) async {
    if (passphrase.isEmpty) {
      throw const FormatException('Passphrase cannot be empty');
    }

    final Map<String, dynamic> outer;
    try {
      outer = jsonDecode(utf8.decode(fileBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw const FormatException('Invalid backup file format');
    }

    if (outer['format'] != formatTag) {
      throw const FormatException('Unsupported GHOST FIDO backup format');
    }

    final iterations = (outer['iterations'] as num?)?.toInt() ?? defaultIterations;
    if (iterations < 10000 || iterations > 2000000) {
      throw const FormatException('Invalid backup KDF parameters');
    }

    final salt = Uint8List.fromList(base64Decode(outer['salt'] as String));
    final nonce = Uint8List.fromList(base64Decode(outer['nonce'] as String));
    final ciphertext = Uint8List.fromList(base64Decode(outer['ciphertext'] as String));
    final macBytes = Uint8List.fromList(base64Decode(outer['mac'] as String));

    final key = await _deriveKey(passphrase, salt, iterations);
    final List<int> plainBytes;
    try {
      plainBytes = await _aesGcm.decrypt(
        SecretBox(ciphertext, nonce: nonce, mac: Mac(macBytes)),
        secretKey: key,
        aad: utf8.encode(formatTag),
      );
    } catch (_) {
      throw const FormatException('Wrong passphrase or corrupted backup file');
    }

    final inner = jsonDecode(utf8.decode(plainBytes)) as Map<String, dynamic>;
    final masterSecret =
        Uint8List.fromList(base64Decode(inner['masterSecret'] as String));
    if (masterSecret.length != 32) {
      throw const FormatException('Corrupted FIDO master secret in backup');
    }
    final signCounter = (inner['signCounter'] as num).toInt();
    final createdAtIso = (inner['createdAt'] as String?) ?? '';
    final rawCreds = (inner['creds'] as List<dynamic>?) ?? const [];
    final creds = rawCreds
        .map((e) => FidoResidentCred.fromJson(e as Map<String, dynamic>))
        .toList();

    return FidoBackupBundle(
      masterSecret: masterSecret,
      signCounter: signCounter,
      creds: creds,
      createdAtIso: createdAtIso,
    );
  }
}
