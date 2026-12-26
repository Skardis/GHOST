import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/services/firmware_update_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('FirmwareVersion', () {
    test('parses tag variants and compares major/minor/patch cleanly', () {
      expect(FirmwareVersion.tryParse('v1.7'), const FirmwareVersion(1, 7, 0));
      expect(FirmwareVersion.tryParse('1.7.0'), const FirmwareVersion(1, 7, 0));
      expect(FirmwareVersion.tryParse('fw-v2.0'), const FirmwareVersion(2, 0, 0));
      expect(FirmwareVersion.tryParse('v0.4.1'), const FirmwareVersion(0, 4, 1));
      expect(FirmwareVersion.tryParse('release-draft'), isNull);

      expect(const FirmwareVersion(1, 7) > const FirmwareVersion(1, 6), isTrue);
      expect(const FirmwareVersion(2, 0) > const FirmwareVersion(1, 9), isTrue);
      expect(const FirmwareVersion(1, 6) > const FirmwareVersion(1, 6), isFalse);
      expect(
        const FirmwareVersion(0, 4, 1) > const FirmwareVersion(0, 4, 0),
        isTrue,
      );
      expect(
        const FirmwareVersion(0, 0, 2) > const FirmwareVersion(0, 0, 1),
        isTrue,
      );
      expect(const FirmwareVersion(0, 4, 0).toString(), '0.4.0');
    });

    test('treats v0.4.0 as newer than legacy v1.x..v3.x firmware for migration', () {
      final rel040 = GitHubFirmwareRelease.fromGitHubJson({
        'tag_name': 'v0.4.0',
        'assets': [],
      })!;
      expect(rel040.version, const FirmwareVersion(0, 4, 0));
      expect(rel040.isNewerThan(3, 2, 0), isTrue);
      expect(rel040.isNewerThan(0, 3, 2), isTrue);
      expect(rel040.isNewerThan(0, 4, 0), isFalse);
      expect(rel040.isNewerThan(0, 4, 1), isFalse);
    });
  });

  group('GitHubFirmwareRelease', () {
    test('matches devkit, s3-zero, and SHA256SUMS assets by boardId', () {
      final rel = GitHubFirmwareRelease.fromGitHubJson({
        'tag_name': 'v1.8.0',
        'name': 'GHOST v1.8',
        'body': 'Added new release notes',
        'html_url': 'https://github.com/Skardis/GHOST/releases/tag/v1.8.0',
        'published_at': '2026-12-15T12:00:00Z',
        'assets': [
          {
            'name': 'ghost-devkit.bin',
            'url': 'https://api.github.com/repos/Skardis/GHOST/releases/assets/1',
            'browser_download_url': 'https://example.com/ghost-devkit.bin',
            'size': 870528,
          },
          {
            'name': 'ghost-s3-zero.bin',
            'url': 'https://api.github.com/repos/Skardis/GHOST/releases/assets/2',
            'browser_download_url': 'https://example.com/ghost-s3-zero.bin',
            'size': 870512,
          },
          {
            'name': 'SHA256SUMS.txt',
            'url': 'https://api.github.com/repos/Skardis/GHOST/releases/assets/3',
            'browser_download_url': 'https://example.com/SHA256SUMS.txt',
            'size': 167,
          },
        ],
      });

      expect(rel, isNotNull);
      expect(rel!.version, const FirmwareVersion(1, 8));
      expect(rel.hasAnyBinary, isTrue);
      expect(rel.assetForBoard(0)?.name, 'ghost-devkit.bin');
      expect(
        rel.assetForBoard(0)?.apiUrl,
        'https://api.github.com/repos/Skardis/GHOST/releases/assets/1',
      );
      expect(rel.assetForBoard(1)?.name, 'ghost-s3-zero.bin');
      expect(rel.checksumsAsset?.name, 'SHA256SUMS.txt');

      expect(rel.isNewerThan(1, 6), isTrue);
      expect(rel.isNewerThan(1, 8), isFalse);
      expect(rel.isNewerThan(1, 9), isFalse);

      final v160 = GitHubFirmwareRelease.fromGitHubJson({
        'tag_name': 'v1.6.0',
        'assets': [],
      });
      expect(v160!.isNewerThan(1, 6), isFalse);
    });

    test('maps all 5 supported ESP32-S3 board IDs to release binaries', () {
      final rel = GitHubFirmwareRelease.fromGitHubJson({
        'tag_name': 'v0.4.1',
        'assets': [
          {
            'name': 'ghost-devkit.bin',
            'browser_download_url': 'https://example.com/ghost-devkit.bin',
            'size': 100,
          },
          {
            'name': 'ghost-s3-zero.bin',
            'browser_download_url': 'https://example.com/ghost-s3-zero.bin',
            'size': 101,
          },
          {
            'name': 'ghost-supermini.bin',
            'browser_download_url': 'https://example.com/ghost-supermini.bin',
            'size': 102,
          },
          {
            'name': 'ghost-t-dongle-s3.bin',
            'browser_download_url': 'https://example.com/ghost-t-dongle-s3.bin',
            'size': 103,
          },
          {
            'name': 'ghost-pendrive-s3.bin',
            'browser_download_url': 'https://example.com/ghost-pendrive-s3.bin',
            'size': 104,
          },
        ],
      })!;

      expect(rel.assetForBoard(0)?.name, 'ghost-devkit.bin');
      expect(rel.assetForBoard(1)?.name, 'ghost-s3-zero.bin');
      expect(rel.assetForBoard(2)?.name, 'ghost-supermini.bin');
      expect(rel.assetForBoard(3)?.name, 'ghost-t-dongle-s3.bin');
      expect(rel.assetForBoard(4)?.name, 'ghost-pendrive-s3.bin');
      expect(rel.assetForBoard(99), isNull);
    });
  });

  group('FirmwareUpdateService HTTP flows', () {
    test('validates and normalizes owner/repo format', () {
      expect(FirmwareUpdateService.isValidRepo('Skardis/GHOST'), isTrue);
      expect(FirmwareUpdateService.isValidRepo('other-user/my_fork.1'), isTrue);
      expect(FirmwareUpdateService.isValidRepo('invalid'), isFalse);
      expect(FirmwareUpdateService.isValidRepo('a/b/c'), isFalse);
      expect(FirmwareUpdateService.isValidRepo(''), isFalse);

      expect(
        FirmwareUpdateService.normalizeRepo('  OtherUser/GHOST-fork  '),
        'OtherUser/GHOST-fork',
      );
      expect(
        FirmwareUpdateService.normalizeRepo('bad repo'),
        FirmwareUpdateService.defaultRepo,
      );
    });

    test('supports custom fork repository URL', () async {
      final forkClient = MockClient((req) async {
        expect(req.url.path, '/repos/OtherUser/GHOST-fork/releases');
        expect(req.url.queryParameters['per_page'], '25');
        expect(req.headers.containsKey('Authorization'), isFalse);
        return http.Response(
          jsonEncode([
            {
              'tag_name': 'v1.9',
              'name': 'Fork Release',
              'assets': [
                {
                  'name': 'ghost-devkit.bin',
                  'browser_download_url': 'https://example.com/ghost-devkit.bin',
                  'size': 870000,
                },
              ],
            },
          ]),
          200,
        );
      });
      final rel = await FirmwareUpdateService(client: forkClient)
          .fetchLatestRelease(repo: 'OtherUser/GHOST-fork');
      expect(rel, isNotNull);
      expect(rel!.version, const FirmwareVersion(1, 9));
    });

    test('filters hybrid releases cleanly between firmware and Android app',
        () async {
      final hybridPayload = jsonEncode([
        {
          'tag_name': 'app-v1.0.2',
          'name': 'Android Hotfix',
          'assets': [
            {
              'name': 'ghost-android.apk',
              'browser_download_url': 'https://example.com/ghost-android.apk',
              'size': 22000000,
            },
            {
              'name': 'SHA256SUMS-app.txt',
              'browser_download_url': 'https://example.com/SHA256SUMS-app.txt',
              'size': 120,
            },
          ],
        },
        {
          'tag_name': 'desktop-v1.0.1',
          'name': 'Desktop Hotfix',
          'assets': [
            {
              'name': 'ghost-desktop-linux-x86_64.tar.gz',
              'browser_download_url': 'https://example.com/desktop.tar.gz',
              'size': 9000000,
            },
          ],
        },
        {
          'tag_name': 'v1.0',
          'name': 'GHOST v1.0',
          'assets': [
            {
              'name': 'ghost-devkit.bin',
              'browser_download_url': 'https://example.com/ghost-devkit.bin',
              'size': 870000,
            },
            {
              'name': 'ghost-android.apk',
              'browser_download_url': 'https://example.com/v1.0/ghost-android.apk',
              'size': 21000000,
            },
          ],
        },
      ]);

      final client = MockClient((_) async => http.Response(hybridPayload, 200));
      final svc = FirmwareUpdateService(client: client);
      final fw = await svc.fetchLatestRelease();
      final app = await svc.fetchLatestAppRelease();

      expect(fw?.tagName, 'v1.0');
      expect(fw?.version, const FirmwareVersion(1, 0));
      expect(app?.tagName, 'app-v1.0.2');
      expect(app?.version, const AppVersion(1, 0, 2));
      expect(app?.checksumsAsset?.name, 'SHA256SUMS-app.txt');
      expect(app?.isNewerThan(const AppVersion(1, 0, 0)), isTrue);
      expect(app?.isNewerThan(const AppVersion(1, 0, 2)), isFalse);
    });

    test('fetchLatestRelease handles 200, 404, 401, and 500 with auth token',
        () async {
      final okClient = MockClient((req) async {
        expect(req.url.path, '/repos/Skardis/GHOST/releases');
        expect(req.headers['Authorization'], 'Bearer pat_secret_123');
        return http.Response(
          jsonEncode([
            {
              'tag_name': 'v1.8',
              'name': 'GHOST v1.8',
              'assets': [
                {
                  'name': 'ghost-s3-zero.bin',
                  'url': 'https://api.github.com/repos/Skardis/GHOST/releases/assets/2',
                  'browser_download_url': 'https://example.com/ghost-s3-zero.bin',
                  'size': 870512,
                },
              ],
            },
          ]),
          200,
        );
      });
      final rel = await FirmwareUpdateService(client: okClient)
          .fetchLatestRelease(authToken: 'pat_secret_123');
      expect(rel, isNotNull);
      expect(rel!.version, const FirmwareVersion(1, 8));
      expect(rel.assetForBoard(1)?.size, 870512);

      final notFoundClient = MockClient((_) async => http.Response('Not Found', 404));
      final none =
          await FirmwareUpdateService(client: notFoundClient).fetchLatestRelease();
      expect(none, isNull);

      final unauthClient = MockClient((_) async => http.Response('Bad creds', 401));
      await expectLater(
        FirmwareUpdateService(client: unauthClient)
            .fetchLatestRelease(authToken: 'bad'),
        throwsA(isA<FirmwareUpdateException>()),
      );

      final errClient = MockClient((_) async => http.Response('Error', 500));
      await expectLater(
        FirmwareUpdateService(client: errClient).fetchLatestRelease(),
        throwsA(isA<FirmwareUpdateException>()),
      );
    });

    test('fetchChecksums parses standard sha256sum output', () async {
      final hashA = 'a' * 64;
      final hashB = 'B' * 64;
      final client = MockClient((_) async {
        return http.Response(
          '$hashA  ghost-devkit.bin\n$hashB *ghost-s3-zero.bin\n',
          200,
        );
      });

      final sums = await FirmwareUpdateService(client: client).fetchChecksums(
        const GitHubReleaseAsset(
          name: 'SHA256SUMS.txt',
          downloadUrl: 'https://example.com/SHA256SUMS.txt',
          size: 167,
        ),
      );
      expect(sums['ghost-devkit.bin'], hashA);
      expect(sums['ghost-s3-zero.bin'], hashB.toLowerCase());
    });

    test(
        'downloadFirmwareBytes handles private API redirect without leaking auth header',
        () async {
      final validBytes = Uint8List(4096);
      validBytes[0] = 0xE9;
      final digest = await Sha256().hash(validBytes);
      final validHex = digest.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();

      final client = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          expect(req.headers['Authorization'], 'Bearer pat_private');
          expect(req.headers['Accept'], 'application/octet-stream');
          expect(req.followRedirects, isFalse);
          return http.Response(
            '',
            302,
            headers: {
              'location': 'https://objects.githubusercontent.com/signed-blob',
            },
          );
        }
        expect(req.url.host, 'objects.githubusercontent.com');
        expect(req.headers.containsKey('Authorization'), isFalse);
        return http.Response.bytes(validBytes, 200);
      });

      final downloaded =
          await FirmwareUpdateService(client: client).downloadFirmwareBytes(
        const GitHubReleaseAsset(
          name: 'ghost-s3-zero.bin',
          apiUrl: 'https://api.github.com/repos/Skardis/GHOST/releases/assets/2',
          downloadUrl: 'https://example.com/ghost-s3-zero.bin',
          size: 4096,
        ),
        expectedSha256: validHex,
        authToken: 'pat_private',
      );
      expect(downloaded.length, 4096);
    });

    test('downloadFirmwareBytes validates magic byte and SHA-256 checksum',
        () async {
      final validBytes = Uint8List(4096);
      validBytes[0] = 0xE9;
      final digest = await Sha256().hash(validBytes);
      final validHex = digest.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();

      final badMagicBytes = Uint8List(4096);
      badMagicBytes[0] = 0x00;

      final client = MockClient((req) async {
        if (req.url.path.endsWith('bad-magic.bin')) {
          return http.Response.bytes(badMagicBytes, 200);
        }
        return http.Response.bytes(validBytes, 200);
      });
      final service = FirmwareUpdateService(client: client);

      var progressCalls = 0;
      final downloaded = await service.downloadFirmwareBytes(
        const GitHubReleaseAsset(
          name: 'ghost-s3-zero.bin',
          downloadUrl: 'https://example.com/ghost-s3-zero.bin',
          size: 4096,
        ),
        expectedSha256: validHex,
        onProgress: (_, __) => progressCalls++,
      );
      expect(downloaded.length, 4096);
      expect(progressCalls, greaterThan(0));

      await expectLater(
        service.downloadFirmwareBytes(
          const GitHubReleaseAsset(
            name: 'ghost-s3-zero.bin',
            downloadUrl: 'https://example.com/ghost-s3-zero.bin',
            size: 4096,
          ),
          expectedSha256: '0' * 64,
        ),
        throwsA(isA<FirmwareUpdateException>()),
      );

      await expectLater(
        service.downloadFirmwareBytes(
          const GitHubReleaseAsset(
            name: 'bad-magic.bin',
            downloadUrl: 'https://example.com/bad-magic.bin',
            size: 4096,
          ),
        ),
        throwsA(isA<FirmwareUpdateException>()),
      );
    });

    test('AppVersion compares pre-releases and honors includePreReleases flag',
        () async {
      final b1 = AppVersion.tryParse('app-v1.1.0-beta.1')!;
      final b2 = AppVersion.tryParse('app-v1.1.0-beta.2')!;
      final rc1 = AppVersion.tryParse('app-v1.1.0-rc.1')!;
      final stable = AppVersion.tryParse('app-v1.1.0')!;

      expect(b1.preRelease, 'beta.1');
      expect(b2 > b1, isTrue);
      expect(rc1 > b2, isTrue);
      expect(stable > rc1, isTrue);
      expect(stable > b2, isTrue);

      final payload = jsonEncode([
        {
          'tag_name': 'app-v1.0.2',
          'name': 'Stable 1.0.2',
          'prerelease': false,
          'assets': [
            {
              'name': 'ghost-android.apk',
              'browser_download_url': 'https://example.com/102.apk',
              'size': 50000000,
            },
          ],
        },
        {
          'tag_name': 'app-v1.1.0-beta.2',
          'name': 'Beta 2',
          'prerelease': true,
          'assets': [
            {
              'name': 'ghost-android.apk',
              'browser_download_url': 'https://example.com/110b2.apk',
              'size': 55000000,
            },
          ],
        },
      ]);

      final client = MockClient((_) async => http.Response(payload, 200));
      final svc = FirmwareUpdateService(client: client);

      final stableOnly = await svc.fetchLatestAppRelease(includePreReleases: false);
      expect(stableOnly!.version, const AppVersion(1, 0, 2));
      expect(stableOnly.isPreRelease, isFalse);

      final withBeta = await svc.fetchLatestAppRelease(includePreReleases: true);
      expect(withBeta!.version, b2);
      expect(withBeta.isPreRelease, isTrue);
    });

    test('downloadApkToFile reuses SHA-256 verified cached APK and redownloads if corrupted',
        () async {
      final tmp = await Directory.systemTemp.createTemp('ghost_apk_cache_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      final apkBytes = Uint8List(2048);
      apkBytes[0] = 0x50; // P
      apkBytes[1] = 0x4B; // K
      for (var i = 2; i < apkBytes.length; i++) {
        apkBytes[i] = i & 0xFF;
      }
      final sha = (await Sha256().hash(apkBytes))
          .bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();

      var requests = 0;
      final client = MockClient.streaming((req, _) async {
        requests += 1;
        return http.StreamedResponse(
          Stream<List<int>>.value(apkBytes),
          200,
          contentLength: apkBytes.length,
        );
      });
      final svc = FirmwareUpdateService(client: client);
      final asset = GitHubReleaseAsset(
        name: 'ghost-android.apk',
        downloadUrl: 'https://example.com/ghost-android.apk',
        size: apkBytes.length,
      );
      final path = '${tmp.path}/ghost-app-v2.5.apk';

      // First call downloads.
      await svc.downloadApkToFile(asset, path, expectedSha256: sha);
      expect(requests, 1);

      // Second call reuses cache with 0 HTTP requests.
      var progressHit = 0;
      await svc.downloadApkToFile(
        asset,
        path,
        expectedSha256: sha,
        onProgress: (r, t) => progressHit = r,
      );
      expect(requests, 1);
      expect(progressHit, apkBytes.length);

      // Corrupt cached file -> must re-download.
      final bad = Uint8List.fromList(apkBytes);
      bad[10] ^= 0xFF;
      await File(path).writeAsBytes(bad);
      await svc.downloadApkToFile(asset, path, expectedSha256: sha);
      expect(requests, 2);
    });

    test('downloadFirmwareCached caches and reuses verified firmware image',
        () async {
      final tmp = await Directory.systemTemp.createTemp('ghost_fw_cache_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      final fwBytes = Uint8List(4096);
      fwBytes[0] = 0xE9;
      for (var i = 1; i < fwBytes.length; i++) {
        fwBytes[i] = (i * 3) & 0xFF;
      }
      final sha = (await Sha256().hash(fwBytes))
          .bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();

      var requests = 0;
      final client = MockClient.streaming((req, _) async {
        requests += 1;
        return http.StreamedResponse(
          Stream<List<int>>.value(fwBytes),
          200,
          contentLength: fwBytes.length,
        );
      });
      final svc = FirmwareUpdateService(client: client);
      final asset = GitHubReleaseAsset(
        name: 'ghost-s3-zero.bin',
        downloadUrl: 'https://example.com/ghost-s3-zero.bin',
        size: fwBytes.length,
      );
      final path = '${tmp.path}/ghost-fw-v2.5-ghost-s3-zero.bin';

      final first = await svc.downloadFirmwareCached(
        asset,
        path,
        expectedSha256: sha,
      );
      expect(requests, 1);
      expect(first, fwBytes);
      expect(await File(path).exists(), isTrue);

      final second = await svc.downloadFirmwareCached(
        asset,
        path,
        expectedSha256: sha,
      );
      expect(requests, 1);
      expect(second, fwBytes);
    });

    test('cleanupUpdatesCache removes old APKs, legacy file, and .part files while keeping newer APK',
        () async {
      final tmp = await Directory.systemTemp.createTemp('ghost_cleanup_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      final oldApk = await File('${tmp.path}/ghost-app-v2.3.apk').writeAsString('old');
      final sameApk = await File('${tmp.path}/ghost-app-v2.4.apk').writeAsString('same');
      final newerApk = await File('${tmp.path}/ghost-app-v2.5.apk').writeAsString('new');
      final legacyApk = await File('${tmp.path}/ghost-update.apk').writeAsString('legacy');
      final partFile = await File('${tmp.path}/ghost-app-v2.5.apk.part').writeAsString('part');

      await FirmwareUpdateService.cleanupUpdatesCache(
        tmp,
        currentAppVersion: const AppVersion(2, 4, 0),
      );

      expect(await oldApk.exists(), isFalse);
      expect(await sameApk.exists(), isFalse);
      expect(await legacyApk.exists(), isFalse);
      expect(await partFile.exists(), isFalse);
      expect(await newerApk.exists(), isTrue);
    });
  });
}
