import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/bitwarden/bw_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('BitwardenClient.normalizeServerUrl', () {
    test('prepends https:// for bare host with port and trims slashes', () {
      expect(
        BitwardenClient.normalizeServerUrl('  homeassistant.tail73ddb1.ts.net:7277///  '),
        'https://homeassistant.tail73ddb1.ts.net:7277',
      );
    });

    test('preserves explicit http:// and https:// schemes', () {
      expect(
        BitwardenClient.normalizeServerUrl('http://192.168.1.50:8080/'),
        'http://192.168.1.50:8080',
      );
      expect(
        BitwardenClient.normalizeServerUrl('https://vault.example.com/'),
        'https://vault.example.com',
      );
    });
  });

  group('BitwardenClient.resolveBases', () {
    test('maps official US and EU cloud hosts (with or without scheme)', () {
      final us = BitwardenClient.resolveBases('vault.bitwarden.com');
      expect(us.apiBase.toString(), 'https://api.bitwarden.com');
      expect(us.identityBase.toString(), 'https://identity.bitwarden.com');

      final eu = BitwardenClient.resolveBases('https://vault.bitwarden.eu/');
      expect(eu.apiBase.toString(), 'https://api.bitwarden.eu');
      expect(eu.identityBase.toString(), 'https://identity.bitwarden.eu');
    });

    test('maps self-hosted Vaultwarden with and without scheme', () {
      final bare = BitwardenClient.resolveBases('homeassistant.tail73ddb1.ts.net:7277');
      expect(bare.apiBase.toString(), 'https://homeassistant.tail73ddb1.ts.net:7277/api');
      expect(
        bare.identityBase.toString(),
        'https://homeassistant.tail73ddb1.ts.net:7277/identity',
      );
    });
  });

  group('BitwardenClient.prelogin', () {
    test('calls /identity/accounts/prelogin first and parses PascalCase Argon2id', () async {
      final requestedUris = <Uri>[];
      final bw = BitwardenClient(
        clientFactory: (_) => MockClient((req) async {
          requestedUris.add(req.url);
          return http.Response(
            jsonEncode({
              'Kdf': 1,
              'KdfIterations': 3,
              'KdfMemory': 64,
              'KdfParallelism': 4,
            }),
            200,
          );
        }),
      );

      final pre = await bw.prelogin(
        serverUrl: 'homeassistant.tail73ddb1.ts.net:7277',
        email: 'user@example.com',
        allowSelfSigned: false,
      );

      expect(requestedUris, [
        Uri.parse('https://homeassistant.tail73ddb1.ts.net:7277/identity/accounts/prelogin'),
      ]);
      expect(pre.kdf, 1);
      expect(pre.kdfIterations, 3);
      expect(pre.kdfMemory, 64);
      expect(pre.kdfParallelism, 4);
    });

    test('falls back to /api/accounts/prelogin on 404', () async {
      final requestedUris = <Uri>[];
      final bw = BitwardenClient(
        clientFactory: (_) => MockClient((req) async {
          requestedUris.add(req.url);
          if (req.url.path == '/identity/accounts/prelogin') {
            return http.Response('{"error":"not found"}', 404);
          }
          return http.Response(
            jsonEncode({'kdf': 0, 'kdfIterations': 600000}),
            200,
          );
        }),
      );

      final pre = await bw.prelogin(
        serverUrl: 'https://legacy.example.com',
        email: 'user@example.com',
        allowSelfSigned: false,
      );

      expect(requestedUris, [
        Uri.parse('https://legacy.example.com/identity/accounts/prelogin'),
        Uri.parse('https://legacy.example.com/api/accounts/prelogin'),
      ]);
      expect(pre.kdf, 0);
      expect(pre.kdfIterations, 600000);
    });
  });

  group('BitwardenClient.loginAndSync error handling', () {
    test('surfaces ErrorModel.Message when error_description is empty string', () async {
      final bw = BitwardenClient(
        clientFactory: (_) => MockClient((req) async {
          if (req.url.path == '/identity/accounts/prelogin') {
            return http.Response(jsonEncode({'Kdf': 0, 'KdfIterations': 1}), 200);
          }
          return http.Response(
            jsonEncode({
              'error': '',
              'error_description': '',
              'ErrorModel': {
                'Message': 'Username or password is incorrect. Try again.',
              },
            }),
            400,
          );
        }),
      );

      await expectLater(
        bw.loginAndSync(
          serverUrl: 'https://vault.example.com',
          email: 'user@example.com',
          masterPassword: 'wrong',
          allowSelfSigned: false,
        ),
        throwsA(
          predicate(
            (e) => e.toString().contains('Username or password is incorrect. Try again.'),
          ),
        ),
      );
    });

    test('triggers TwoFactorRequiredException from TwoFactorProviders2 map', () async {
      final bw = BitwardenClient(
        clientFactory: (_) => MockClient((req) async {
          if (req.url.path == '/identity/accounts/prelogin') {
            return http.Response(jsonEncode({'Kdf': 0, 'KdfIterations': 1}), 200);
          }
          return http.Response(
            jsonEncode({
              'error': 'invalid_grant',
              'error_description': 'Two factor required.',
              'TwoFactorProviders2': {'0': null, '7': {}},
            }),
            400,
          );
        }),
      );

      await expectLater(
        bw.loginAndSync(
          serverUrl: 'https://vault.example.com',
          email: 'user@example.com',
          masterPassword: 'secret',
          allowSelfSigned: false,
        ),
        throwsA(
          isA<TwoFactorRequiredException>().having(
            (e) => e.providers,
            'providers',
            [0, 7],
          ),
        ),
      );
    });
  });

  group('BitwardenClient biometric session restore & refresh', () {
    test('refreshes access token automatically on 401 during syncVault', () async {
      final calls = <String>[];
      var syncAttempt = 0;
      final bw = BitwardenClient(
        clientFactory: (_) => MockClient((req) async {
          calls.add('${req.method} ${req.url.path}');
          if (req.url.path == '/api/sync') {
            syncAttempt++;
            if (syncAttempt == 1) {
              return http.Response('{"error":"unauthorized"}', 401);
            }
            expect(req.headers['Authorization'], 'Bearer new-access-token');
            return http.Response(jsonEncode({'ciphers': []}), 200);
          }
          if (req.url.path == '/identity/connect/token') {
            expect(req.body, contains('grant_type=refresh_token'));
            expect(req.body, contains('refresh_token=old-refresh'));
            return http.Response(
              jsonEncode({
                'access_token': 'new-access-token',
                'refresh_token': 'new-refresh',
              }),
              200,
            );
          }
          return http.Response('not found', 404);
        }),
      );

      final fakeKey = base64Encode(List<int>.generate(64, (i) => i));
      final res = await bw.restoreSessionAndSync(
        serverUrl: 'https://vault.example.com',
        allowSelfSigned: false,
        vaultKeyBase64: fakeKey,
        accessToken: 'expired-token',
        refreshToken: 'old-refresh',
        cachedSyncJson: jsonEncode({'ciphers': []}),
      );

      expect(res.offline, isFalse);
      expect(bw.accessToken, 'new-access-token');
      expect(bw.refreshToken, 'new-refresh');
      expect(bw.isUnlocked, isTrue);
      expect(calls, [
        'GET /api/sync',
        'POST /identity/connect/token',
        'GET /api/sync',
      ]);
    });

    test('falls back to offline cached sync JSON on network failure', () async {
      final bw = BitwardenClient(
        clientFactory: (_) => MockClient((req) async {
          return http.Response('server error', 503);
        }),
      );

      final fakeKey = base64Encode(List<int>.generate(64, (i) => i));
      final res = await bw.restoreSessionAndSync(
        serverUrl: 'https://vault.example.com',
        allowSelfSigned: false,
        vaultKeyBase64: fakeKey,
        accessToken: 'tok',
        refreshToken: 'ref',
        cachedSyncJson: jsonEncode({'ciphers': []}),
      );

      expect(res.offline, isTrue);
      expect(bw.isUnlocked, isTrue);
    });

    test('throws VaultSessionExpiredException when refresh token is rejected', () async {
      final bw = BitwardenClient(
        clientFactory: (_) => MockClient((req) async {
          if (req.url.path == '/api/sync') {
            return http.Response('unauthorized', 401);
          }
          return http.Response('{"error":"invalid_grant"}', 400);
        }),
      );

      final fakeKey = base64Encode(List<int>.generate(64, (i) => i));
      await expectLater(
        bw.restoreSessionAndSync(
          serverUrl: 'https://vault.example.com',
          allowSelfSigned: false,
          vaultKeyBase64: fakeKey,
          accessToken: 'expired-tok',
          refreshToken: 'revoked-ref',
          cachedSyncJson: jsonEncode({'ciphers': []}),
        ),
        throwsA(isA<VaultSessionExpiredException>()),
      );
      expect(bw.isUnlocked, isFalse);
    });

    test('decrypts login.totp onto VaultLoginItem.totp', () async {
      final encKey = List<int>.generate(32, (i) => i + 1);
      final macKey = List<int>.generate(32, (i) => i + 33);
      final aes = AesCbc.with256bits(macAlgorithm: MacAlgorithm.empty);
      final hmac = Hmac.sha256();

      Future<String> enc(String plain) async {
        final iv = List<int>.generate(16, (i) => i + 9);
        final box = await aes.encrypt(
          utf8.encode(plain),
          secretKey: SecretKey(encKey),
          nonce: iv,
        );
        final mac = await hmac.calculateMac(
          [...iv, ...box.cipherText],
          secretKey: SecretKey(macKey),
        );
        return '2.${base64Encode(iv)}|${base64Encode(box.cipherText)}|${base64Encode(mac.bytes)}';
      }

      final syncJson = jsonEncode({
        'ciphers': [
          {
            'id': 'c1',
            'type': 1,
            'name': await enc('GitHub'),
            'login': {
              'username': await enc('alice@example.com'),
              'password': await enc('s3cr3t'),
              'totp': await enc('otpauth://totp/GitHub:alice?secret=JBSWY3DPEHPK3PXP'),
              'uris': [],
            },
          },
        ],
      });

      final bw = BitwardenClient(
        clientFactory: (_) => MockClient(
          (req) async => http.Response(syncJson, 200),
        ),
      );
      final fakeKey = base64Encode([...encKey, ...macKey]);
      final res = await bw.restoreSessionAndSync(
        serverUrl: 'https://vault.example.com',
        allowSelfSigned: false,
        vaultKeyBase64: fakeKey,
        accessToken: 'tok',
        refreshToken: 'ref',
      );
      expect(res.offline, isFalse);
      expect(bw.logins.length, 1);
      expect(bw.logins.first.hasTotp, isTrue);
      expect(
        bw.logins.first.totp,
        'otpauth://totp/GitHub:alice?secret=JBSWY3DPEHPK3PXP',
      );
    });
  });
}
