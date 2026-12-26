import 'dart:convert';
import 'dart:typed_data';

import '../models/vault_item.dart';
import 'kdbx_crypto.dart';
import 'kdbx_reader.dart';

class KeepassClient {
  Uint8List? _compositeKey;
  List<VaultLoginItem> _cachedLogins = const [];

  bool get isUnlocked => _compositeKey != null;
  List<VaultLoginItem> get logins => _cachedLogins;

  String? exportCompositeKeyBase64() {
    final key = _compositeKey;
    if (key == null) return null;
    return base64Encode(key);
  }

  Future<List<VaultLoginItem>> unlockWithCredentials({
    required Uint8List kdbxBytes,
    required String password,
    Uint8List? keyFileBytes,
  }) async {
    Uint8List? candidateKey;
    try {
      if (password.isEmpty && keyFileBytes != null) {
        // KeePass distinguishes keyfile-only vs empty-password + keyfile.
        candidateKey = buildCompositeKey(
          password: null,
          keyFileBytes: keyFileBytes,
        );
        try {
          final items = await KdbxReader.decryptKdbxWithCompositeKey(
            kdbxBytes,
            candidateKey,
          );
          _setUnlocked(candidateKey, items);
          candidateKey = null;
          return items;
        } on KdbxInvalidCredentialsException {
          final prev = candidateKey;
          if (prev != null) prev.fillRange(0, prev.length, 0);
          candidateKey = buildCompositeKey(
            password: '',
            keyFileBytes: keyFileBytes,
          );
          final items = await KdbxReader.decryptKdbxWithCompositeKey(
            kdbxBytes,
            candidateKey,
          );
          _setUnlocked(candidateKey, items);
          candidateKey = null;
          return items;
        }
      }

      candidateKey = buildCompositeKey(
        password: password,
        keyFileBytes: keyFileBytes,
      );
      final items = await KdbxReader.decryptKdbxWithCompositeKey(
        kdbxBytes,
        candidateKey,
      );
      _setUnlocked(candidateKey, items);
      candidateKey = null;
      return items;
    } finally {
      candidateKey?.fillRange(0, candidateKey.length, 0);
    }
  }

  Future<List<VaultLoginItem>> unlockWithCompositeKey({
    required Uint8List kdbxBytes,
    required String compositeKeyBase64,
  }) async {
    final raw = Uint8List.fromList(base64Decode(compositeKeyBase64));
    if (raw.length != 32) {
      raw.fillRange(0, raw.length, 0);
      throw KdbxInvalidCredentialsException('Stored biometric key is invalid.');
    }
    try {
      final items = await KdbxReader.decryptKdbxWithCompositeKey(kdbxBytes, raw);
      _setUnlocked(raw, items);
      return items;
    } catch (_) {
      raw.fillRange(0, raw.length, 0);
      rethrow;
    }
  }

  void _setUnlocked(Uint8List key, List<VaultLoginItem> items) {
    _compositeKey?.fillRange(0, _compositeKey!.length, 0);
    _compositeKey = key;
    _cachedLogins = items;
  }

  void lock() {
    _compositeKey?.fillRange(0, _compositeKey!.length, 0);
    _compositeKey = null;
    _cachedLogins = const [];
  }
}
