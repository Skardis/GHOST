import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/services/firmware_update_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('FirmwareVersion', () {
    test('parses tag variants and compares major/minor cleanly', () {
      expect(FirmwareVersion.tryParse('v1.7'), const FirmwareVersion(1, 7));
      expect(FirmwareVersion.tryParse('1.7.0'), const FirmwareVersion(1, 7));
      expect(FirmwareVersion.tryParse('fw-v2.0'), const FirmwareVersion(2, 0));
      expect(FirmwareVersion.tryParse('release-draft'), isNull);

      expect(const FirmwareVersion(1, 7) > const FirmwareVersion(1, 6), isTrue);
      expect(const FirmwareVersion(2, 0) > const FirmwareVersion(1, 9), isTrue);
      expect(const FirmwareVersion(1, 6) > const FirmwareVersion(1, 6), isFalse);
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
  });
}
