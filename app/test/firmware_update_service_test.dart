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
        'tag_name': 'v1.7.0',
        'name': 'GHOST v1.7',
        'body': 'Added new release notes',
        'html_url': 'https://github.com/Skardis/GHOST/releases/tag/v1.7.0',
        'published_at': '2026-12-15T12:00:00Z',
        'assets': [
          {
            'name': 'ghost-devkit.bin',
            'browser_download_url': 'https://example.com/ghost-devkit.bin',
            'size': 870496,
          },
          {
            'name': 'ghost-s3-zero.bin',
            'browser_download_url': 'https://example.com/ghost-s3-zero.bin',
            'size': 870480,
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url': 'https://example.com/SHA256SUMS.txt',
            'size': 164,
          },
        ],
      });

      expect(rel, isNotNull);
      expect(rel!.version, const FirmwareVersion(1, 7));
      expect(rel.hasAnyBinary, isTrue);
      expect(rel.assetForBoard(0)?.name, 'ghost-devkit.bin');
      expect(rel.assetForBoard(1)?.name, 'ghost-s3-zero.bin');
      expect(rel.checksumsAsset?.name, 'SHA256SUMS.txt');

      expect(rel.isNewerThan(1, 6), isTrue);
      expect(rel.isNewerThan(1, 7), isFalse);
      expect(rel.isNewerThan(1, 8), isFalse);

      final v160 = GitHubFirmwareRelease.fromGitHubJson({
        'tag_name': 'v1.6.0',
        'assets': [],
      });
      expect(v160!.isNewerThan(1, 6), isFalse);
    });
  });

  group('FirmwareUpdateService HTTP flows', () {
    test('fetchLatestRelease handles 200, 404, and 500', () async {
      final okClient = MockClient((req) async {
        expect(req.url.path, '/repos/Skardis/GHOST/releases/latest');
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.7',
            'name': 'GHOST v1.7',
            'assets': [
              {
                'name': 'ghost-s3-zero.bin',
                'browser_download_url': 'https://example.com/ghost-s3-zero.bin',
                'size': 870480,
              },
            ],
          }),
          200,
        );
      });
      final rel = await FirmwareUpdateService(client: okClient).fetchLatestRelease();
      expect(rel, isNotNull);
      expect(rel!.version, const FirmwareVersion(1, 7));
      expect(rel.assetForBoard(1)?.size, 870480);

      final notFoundClient = MockClient((_) async => http.Response('Not Found', 404));
      final none =
          await FirmwareUpdateService(client: notFoundClient).fetchLatestRelease();
      expect(none, isNull);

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

      final sums = await FirmwareUpdateService(client: client)
          .fetchChecksums('https://example.com/SHA256SUMS.txt');
      expect(sums['ghost-devkit.bin'], hashA);
      expect(sums['ghost-s3-zero.bin'], hashB.toLowerCase());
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
  });
}
