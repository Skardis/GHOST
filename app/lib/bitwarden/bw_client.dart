import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:uuid/uuid.dart';

import '../models/vault_item.dart';
import 'bw_crypto.dart';

class PreloginInfo {
  const PreloginInfo({
    required this.kdf,
    required this.kdfIterations,
    this.kdfMemory,
    this.kdfParallelism,
  });

  final int kdf;
  final int kdfIterations;
  final int? kdfMemory;
  final int? kdfParallelism;
}

class TwoFactorRequiredException implements Exception {
  TwoFactorRequiredException(this.providers);
  final List<int> providers;

  @override
  String toString() => 'Two-factor authentication required (providers: $providers)';
}

class VaultSessionExpiredException implements Exception {
  VaultSessionExpiredException([
    this.message = 'Session expired. Please sign in with your Master Password.',
  ]);
  final String message;

  @override
  String toString() => message;
}

class BitwardenClient {
  BitwardenClient({
    http.Client Function(bool allowSelfSigned)? clientFactory,
  }) : _clientFactory = clientFactory ?? _defaultHttpClient;

  final http.Client Function(bool allowSelfSigned) _clientFactory;
  String _accessToken = '';
  String _refreshToken = '';
  String _lastEncryptedSyncJson = '';
  StretchedKey? _vaultKey;
  List<VaultLoginItem> _cachedLogins = const [];

  String get accessToken => _accessToken;
  String get refreshToken => _refreshToken;
  String get lastEncryptedSyncJson => _lastEncryptedSyncJson;

  bool get isUnlocked =>
      _vaultKey != null && (_accessToken.isNotEmpty || _cachedLogins.isNotEmpty);
  List<VaultLoginItem> get logins => _cachedLogins;

  String? exportVaultKeyBase64() {
    final key = _vaultKey;
    if (key == null) return null;
    final combined = <int>[...key.encKey, ...key.macKey];
    return base64Encode(combined);
  }

  void lock() {
    _accessToken = '';
    _refreshToken = '';
    _lastEncryptedSyncJson = '';
    _vaultKey?.zeroize();
    _vaultKey = null;
    _cachedLogins = const [];
  }

  static String normalizeServerUrl(String serverUrl) {
    final trimmed = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return trimmed;
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('https://') || lower.startsWith('http://')) {
      return trimmed;
    }
    return 'https://$trimmed';
  }

  static ({Uri apiBase, Uri identityBase}) resolveBases(String serverUrl) {
    final normalized = normalizeServerUrl(serverUrl);
    final lower = normalized.toLowerCase();
    if (lower == 'https://vault.bitwarden.com' ||
        lower == 'https://bitwarden.com') {
      return (
        apiBase: Uri.parse('https://api.bitwarden.com'),
        identityBase: Uri.parse('https://identity.bitwarden.com'),
      );
    }
    if (lower == 'https://vault.bitwarden.eu' ||
        lower == 'https://bitwarden.eu') {
      return (
        apiBase: Uri.parse('https://api.bitwarden.eu'),
        identityBase: Uri.parse('https://identity.bitwarden.eu'),
      );
    }
    // Self-hosted Vaultwarden / Bitwarden Unified serves both under /api and /identity
    return (
      apiBase: Uri.parse('$normalized/api'),
      identityBase: Uri.parse('$normalized/identity'),
    );
  }

  static http.Client _defaultHttpClient(bool allowSelfSigned) {
    if (!allowSelfSigned) {
      return http.Client();
    }
    final ioClient = HttpClient()
      ..badCertificateCallback = (X509Certificate cert, String host, int port) => true;
    return IOClient(ioClient);
  }

  Future<PreloginInfo> prelogin({
    required String serverUrl,
    required String email,
    required bool allowSelfSigned,
  }) async {
    final bases = resolveBases(serverUrl);
    final client = _clientFactory(allowSelfSigned);
    final payload = jsonEncode({'email': email.trim()});
    try {
      var resp = await client.post(
        Uri.parse('${bases.identityBase}/accounts/prelogin'),
        headers: {'Content-Type': 'application/json'},
        body: payload,
      );
      if (resp.statusCode == 404) {
        resp = await client.post(
          Uri.parse('${bases.apiBase}/accounts/prelogin'),
          headers: {'Content-Type': 'application/json'},
          body: payload,
        );
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('Prelogin failed (${resp.statusCode}): ${resp.body}');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      return PreloginInfo(
        kdf: ((data['kdf'] ?? data['Kdf']) as num?)?.toInt() ?? 0,
        kdfIterations: ((data['kdfIterations'] ?? data['KdfIterations']) as num?)?.toInt() ?? 600000,
        kdfMemory: ((data['kdfMemory'] ?? data['KdfMemory']) as num?)?.toInt(),
        kdfParallelism: ((data['kdfParallelism'] ?? data['KdfParallelism']) as num?)?.toInt(),
      );
    } finally {
      client.close();
    }
  }

  Future<void> loginAndSync({
    required String serverUrl,
    required String email,
    required String masterPassword,
    required bool allowSelfSigned,
    String? twoFactorCode,
    int twoFactorProvider = 0, // 0 = TOTP Authenticator
  }) async {
    final pre = await prelogin(
      serverUrl: serverUrl,
      email: email,
      allowSelfSigned: allowSelfSigned,
    );

    final masterKey = await BitwardenCrypto.deriveMasterKey(
      email: email,
      masterPassword: masterPassword,
      kdf: pre.kdf,
      kdfIterations: pre.kdfIterations,
      kdfMemoryMiB: pre.kdfMemory,
      kdfParallelism: pre.kdfParallelism,
    );
    final passwordHash = await BitwardenCrypto.deriveMasterPasswordHash(
      masterKey: masterKey,
      masterPassword: masterPassword,
    );
    final stretchedMaster = await BitwardenCrypto.stretchMasterKey(masterKey);
    masterKey.fillRange(0, masterKey.length, 0);

    final bases = resolveBases(serverUrl);
    final client = _clientFactory(allowSelfSigned);
    try {
      final form = <String, String>{
        'grant_type': 'password',
        'username': email.trim(),
        'password': passwordHash,
        'scope': 'api offline_access',
        'client_id': 'mobile',
        'deviceType': Platform.isIOS ? '1' : '0',
        'deviceIdentifier': const Uuid().v4(),
        'deviceName': 'GHOST',
      };
      if (twoFactorCode != null && twoFactorCode.isNotEmpty) {
        form['twoFactorToken'] = twoFactorCode.trim();
        form['twoFactorProvider'] = twoFactorProvider.toString();
        form['twoFactorRemember'] = '0';
      }

      final authEmail = base64UrlEncode(utf8.encode(email.trim().toLowerCase())).replaceAll('=', '');
      final resp = await client.post(
        Uri.parse('${bases.identityBase}/connect/token'),
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Auth-Email': authEmail,
          'Bitwarden-Client-Name': 'mobile',
          'Bitwarden-Client-Version': '2024.12.0',
        },
        body: form,
      );

      Map<String, dynamic> bodyJson;
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          bodyJson = decoded;
        } else {
          throw HttpException('Login failed (${resp.statusCode}): ${resp.body}');
        }
      } on FormatException {
        throw HttpException('Login failed (${resp.statusCode}): ${resp.body}');
      }

      if (resp.statusCode == 400) {
        final rawProviders = bodyJson['TwoFactorProviders'] ?? bodyJson['twoFactorProviders'];
        if (rawProviders is List<dynamic> && rawProviders.isNotEmpty) {
          final providers = rawProviders.map((e) => int.tryParse(e.toString()) ?? 0).toList();
          throw TwoFactorRequiredException(providers);
        }
        final rawProviders2 = bodyJson['TwoFactorProviders2'] ?? bodyJson['twoFactorProviders2'];
        if (rawProviders2 is Map<String, dynamic> && rawProviders2.isNotEmpty) {
          final providers = rawProviders2.keys.map((e) => int.tryParse(e) ?? 0).toList();
          throw TwoFactorRequiredException(providers);
        }
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        final errModel = bodyJson['ErrorModel'] ?? bodyJson['errorModel'];
        final errModelMap = errModel is Map<String, dynamic> ? errModel : null;
        final candidates = [
          errModelMap?['Message'],
          errModelMap?['message'],
          bodyJson['error_description'],
          bodyJson['error'],
          resp.body,
        ];
        String errDesc = '';
        for (final c in candidates) {
          final s = c?.toString().trim() ?? '';
          if (s.isNotEmpty) {
            errDesc = s;
            break;
          }
        }
        final valErrors = errModelMap?['ValidationErrors'] ?? errModelMap?['validationErrors'];
        if (valErrors is Map<String, dynamic> && valErrors.isNotEmpty) {
          errDesc = '$errDesc (${jsonEncode(valErrors)})'.trim();
        }
        throw HttpException('Login failed (${resp.statusCode}): $errDesc');
      }

      final token = bodyJson['access_token'] as String?;
      final encUserKey = (bodyJson['Key'] ?? bodyJson['key']) as String?;
      if (token == null || encUserKey == null) {
        throw const FormatException('Missing access_token or Key in token response');
      }

      final symKeyBytes = await BitwardenCrypto.decryptCipherBytes(encUserKey, stretchedMaster);
      if (symKeyBytes.length < 64) {
        symKeyBytes.fillRange(0, symKeyBytes.length, 0);
        throw const FormatException('Unexpected user symmetric key length');
      }
      _vaultKey?.zeroize();
      _vaultKey = StretchedKey(
        encKey: symKeyBytes.sublist(0, 32),
        macKey: symKeyBytes.sublist(32, 64),
      );
      symKeyBytes.fillRange(0, symKeyBytes.length, 0);
      _accessToken = token;
      _refreshToken = (bodyJson['refresh_token'] as String?) ?? '';
    } finally {
      stretchedMaster.zeroize();
      client.close();
    }

    await syncVault(serverUrl: serverUrl, allowSelfSigned: allowSelfSigned);
  }

  Future<void> refreshAccessToken({
    required String serverUrl,
    required bool allowSelfSigned,
  }) async {
    if (_refreshToken.isEmpty) {
      throw VaultSessionExpiredException();
    }
    final bases = resolveBases(serverUrl);
    final client = _clientFactory(allowSelfSigned);
    try {
      final resp = await client.post(
        Uri.parse('${bases.identityBase}/connect/token'),
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Bitwarden-Client-Name': 'mobile',
          'Bitwarden-Client-Version': '2024.12.0',
        },
        body: {
          'grant_type': 'refresh_token',
          'client_id': 'mobile',
          'refresh_token': _refreshToken,
        },
      );
      if (resp.statusCode == 400 || resp.statusCode == 401) {
        throw VaultSessionExpiredException();
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('Token refresh failed (${resp.statusCode}): ${resp.body}');
      }
      final bodyJson = jsonDecode(resp.body) as Map<String, dynamic>;
      final token = bodyJson['access_token'] as String?;
      if (token == null || token.isEmpty) {
        throw VaultSessionExpiredException();
      }
      _accessToken = token;
      final nextRefresh = bodyJson['refresh_token'] as String?;
      if (nextRefresh != null && nextRefresh.isNotEmpty) {
        _refreshToken = nextRefresh;
      }
    } finally {
      client.close();
    }
  }

  Future<List<VaultLoginItem>> decryptSyncPayload(String rawJson) async {
    final vaultKey = _vaultKey;
    if (vaultKey == null) {
      throw StateError('Vault is locked');
    }

    final data = jsonDecode(rawJson) as Map<String, dynamic>;
    final ciphers = (data['ciphers'] as List<dynamic>?) ??
        (data['Ciphers'] as List<dynamic>?) ??
        const [];

    final items = <VaultLoginItem>[];
    for (final raw in ciphers) {
      final c = raw as Map<String, dynamic>;
      final type = (c['type'] ?? c['Type']) as int?;
      final deletedDate = c['deletedDate'] ?? c['DeletedDate'];
      if (type != 1 || deletedDate != null) continue; // Type 1 = Login

      final loginObj = (c['login'] ?? c['Login']) as Map<String, dynamic>?;
      if (loginObj == null) continue;

      StretchedKey? cipherKey;
      try {
        final encCipherKey = (c['key'] ?? c['Key']) as String?;
        if (encCipherKey != null && encCipherKey.isNotEmpty) {
          final keyBytes = await BitwardenCrypto.decryptCipherBytes(encCipherKey, vaultKey);
          if (keyBytes.length >= 64) {
            cipherKey = StretchedKey(
              encKey: keyBytes.sublist(0, 32),
              macKey: keyBytes.sublist(32, 64),
            );
          }
          keyBytes.fillRange(0, keyBytes.length, 0);
        }
        final activeKey = cipherKey ?? vaultKey;

        final encName = (c['name'] ?? c['Name']) as String?;
        final encUser = (loginObj['username'] ?? loginObj['Username']) as String?;
        final encPass = (loginObj['password'] ?? loginObj['Password']) as String?;
        final encTotp = (loginObj['totp'] ?? loginObj['Totp']) as String?;
        final rawUris = (loginObj['uris'] ?? loginObj['Uris']) as List<dynamic>? ?? const [];

        final name = (await BitwardenCrypto.decryptOptionalString(encName, activeKey)) ?? 'Unnamed';
        final username = await BitwardenCrypto.decryptOptionalString(encUser, activeKey);
        final password = await BitwardenCrypto.decryptOptionalString(encPass, activeKey);
        final totp = await BitwardenCrypto.decryptOptionalString(encTotp, activeKey);

        final uris = <String>[];
        for (final u in rawUris) {
          final um = u as Map<String, dynamic>;
          final dec = await BitwardenCrypto.decryptOptionalString(
            (um['uri'] ?? um['Uri']) as String?,
            activeKey,
          );
          if (dec != null && dec.isNotEmpty) uris.add(dec);
        }

        items.add(VaultLoginItem(
          id: ((c['id'] ?? c['Id']) ?? '').toString(),
          name: name,
          username: username,
          password: password,
          uris: uris,
          totp: totp,
        ));
      } catch (_) {
        // Skip unreadable organization items or unsupported cipher types without aborting sync
        continue;
      } finally {
        cipherKey?.zeroize();
      }
    }

    items.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return items;
  }

  Future<({bool offline})> restoreSessionAndSync({
    required String serverUrl,
    required bool allowSelfSigned,
    required String vaultKeyBase64,
    required String accessToken,
    required String refreshToken,
    String? cachedSyncJson,
  }) async {
    final rawKey = base64Decode(vaultKeyBase64);
    if (rawKey.length < 64) {
      rawKey.fillRange(0, rawKey.length, 0);
      throw VaultSessionExpiredException('Stored vault key is invalid. Please sign in again.');
    }

    _vaultKey?.zeroize();
    _vaultKey = StretchedKey(
      encKey: rawKey.sublist(0, 32),
      macKey: rawKey.sublist(32, 64),
    );
    rawKey.fillRange(0, rawKey.length, 0);
    _accessToken = accessToken;
    _refreshToken = refreshToken;
    _lastEncryptedSyncJson = cachedSyncJson ?? '';
    _cachedLogins = const [];

    var cacheDecrypted = false;
    if (cachedSyncJson != null && cachedSyncJson.isNotEmpty) {
      try {
        _cachedLogins = await decryptSyncPayload(cachedSyncJson);
        cacheDecrypted = true;
      } catch (_) {
        _cachedLogins = const [];
      }
    }

    try {
      await syncVault(serverUrl: serverUrl, allowSelfSigned: allowSelfSigned);
      return (offline: false);
    } on VaultSessionExpiredException {
      lock();
      rethrow;
    } catch (_) {
      if (_cachedLogins.isNotEmpty || cacheDecrypted) {
        return (offline: true);
      }
      lock();
      rethrow;
    }
  }

  Future<List<VaultLoginItem>> syncVault({
    required String serverUrl,
    required bool allowSelfSigned,
  }) async {
    if (_vaultKey == null) {
      throw StateError('Vault is locked');
    }
    if (_accessToken.isEmpty) {
      if (_refreshToken.isNotEmpty) {
        await refreshAccessToken(
          serverUrl: serverUrl,
          allowSelfSigned: allowSelfSigned,
        );
      } else {
        throw VaultSessionExpiredException();
      }
    }

    final bases = resolveBases(serverUrl);
    final client = _clientFactory(allowSelfSigned);
    try {
      var resp = await client.get(
        Uri.parse('${bases.apiBase}/sync'),
        headers: {'Authorization': 'Bearer $_accessToken'},
      );
      if (resp.statusCode == 401) {
        if (_refreshToken.isEmpty) {
          throw VaultSessionExpiredException();
        }
        await refreshAccessToken(
          serverUrl: serverUrl,
          allowSelfSigned: allowSelfSigned,
        );
        resp = await client.get(
          Uri.parse('${bases.apiBase}/sync'),
          headers: {'Authorization': 'Bearer $_accessToken'},
        );
        if (resp.statusCode == 401) {
          throw VaultSessionExpiredException();
        }
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('Sync failed (${resp.statusCode}): ${resp.body}');
      }

      _lastEncryptedSyncJson = resp.body;
      final items = await decryptSyncPayload(resp.body);
      _cachedLogins = items;
      return items;
    } finally {
      client.close();
    }
  }
}
