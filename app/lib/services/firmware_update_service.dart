import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

class FirmwareUpdateException implements Exception {
  FirmwareUpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

class FirmwareVersion implements Comparable<FirmwareVersion> {
  const FirmwareVersion(this.major, this.minor);

  final int major;
  final int minor;

  static final RegExp _pattern = RegExp(r'v?(\d+)\.(\d+)(?:\.(\d+))?');

  static FirmwareVersion? tryParse(String raw) {
    final m = _pattern.firstMatch(raw.trim());
    if (m == null) return null;
    final major = int.tryParse(m.group(1)!);
    final minor = int.tryParse(m.group(2)!);
    if (major == null || minor == null) return null;
    return FirmwareVersion(major, minor);
  }

  @override
  int compareTo(FirmwareVersion other) {
    final majCmp = major.compareTo(other.major);
    if (majCmp != 0) return majCmp;
    return minor.compareTo(other.minor);
  }

  bool operator >(FirmwareVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is FirmwareVersion && other.major == major && other.minor == minor;

  @override
  int get hashCode => Object.hash(major, minor);

  @override
  String toString() => '$major.$minor';
}

class GitHubReleaseAsset {
  const GitHubReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.size,
    this.apiUrl = '',
  });

  final String name;
  final String downloadUrl;
  final String apiUrl;
  final int size;
}

class GitHubFirmwareRelease {
  const GitHubFirmwareRelease({
    required this.tagName,
    required this.version,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.publishedAt,
    this.devkitAsset,
    this.s3ZeroAsset,
    this.checksumsAsset,
  });

  final String tagName;
  final FirmwareVersion version;
  final String name;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final GitHubReleaseAsset? devkitAsset;
  final GitHubReleaseAsset? s3ZeroAsset;
  final GitHubReleaseAsset? checksumsAsset;

  GitHubReleaseAsset? assetForBoard(int boardId) =>
      boardId == 1 ? s3ZeroAsset : devkitAsset;

  String expectedAssetNameForBoard(int boardId) =>
      boardId == 1 ? 'ghost-s3-zero.bin' : 'ghost-devkit.bin';

  bool isNewerThan(int fwMajor, int fwMinor) =>
      version > FirmwareVersion(fwMajor, fwMinor);

  bool get hasAnyBinary => devkitAsset != null || s3ZeroAsset != null;

  static GitHubFirmwareRelease? fromGitHubJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] as String?)?.trim() ?? '';
    final version = FirmwareVersion.tryParse(tagName);
    if (version == null) return null;

    GitHubReleaseAsset? devkitAsset;
    GitHubReleaseAsset? s3ZeroAsset;
    GitHubReleaseAsset? checksumsAsset;

    final rawAssets = json['assets'];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is! Map<String, dynamic>) continue;
        final assetName = (item['name'] as String?)?.trim() ?? '';
        final url = (item['browser_download_url'] as String?)?.trim() ?? '';
        final apiUrl = (item['url'] as String?)?.trim() ?? '';
        final size = (item['size'] as num?)?.toInt() ?? 0;
        if (assetName.isEmpty || (url.isEmpty && apiUrl.isEmpty)) continue;

        final parsed = GitHubReleaseAsset(
          name: assetName,
          downloadUrl: url,
          apiUrl: apiUrl,
          size: size,
        );
        final lower = assetName.toLowerCase();
        if (lower == 'ghost-devkit.bin') {
          devkitAsset = parsed;
        } else if (lower == 'ghost-s3-zero.bin') {
          s3ZeroAsset = parsed;
        } else if (lower == 'sha256sums.txt') {
          checksumsAsset = parsed;
        }
      }
    }

    final pubRaw = json['published_at'] as String?;
    return GitHubFirmwareRelease(
      tagName: tagName,
      version: version,
      name: ((json['name'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['name'] as String).trim()
          : tagName,
      body: (json['body'] as String?)?.trim() ?? '',
      htmlUrl: (json['html_url'] as String?)?.trim() ?? '',
      publishedAt: pubRaw != null ? DateTime.tryParse(pubRaw) : null,
      devkitAsset: devkitAsset,
      s3ZeroAsset: s3ZeroAsset,
      checksumsAsset: checksumsAsset,
    );
  }
}

class FirmwareUpdateService {
  FirmwareUpdateService({http.Client? client})
      : _client = client ?? http.Client();

  static const String defaultRepo = 'Skardis/GHOST';
  static final RegExp repoPattern = RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$');

  static bool isValidRepo(String raw) => repoPattern.hasMatch(raw.trim());

  static String normalizeRepo(String raw) {
    final trimmed = raw.trim();
    return isValidRepo(trimmed) ? trimmed : defaultRepo;
  }

  final http.Client _client;

  static const Map<String, String> _jsonHeaders = {
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'GHOST-App',
  };

  String? _normalizeToken(String? authToken) {
    final trimmed = authToken?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  Future<GitHubFirmwareRelease?> fetchLatestRelease({
    String repo = defaultRepo,
    String? authToken,
  }) async {
    final uri = Uri.https('api.github.com', '/repos/$repo/releases/latest');
    final token = _normalizeToken(authToken);
    final headers = <String, String>{
      ..._jsonHeaders,
      if (token != null) 'Authorization': 'Bearer $token',
    };

    final http.Response resp;
    try {
      resp = await _client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 10));
    } on TimeoutException {
      throw FirmwareUpdateException('GitHub update check timed out.');
    } catch (e) {
      throw FirmwareUpdateException('Unable to reach GitHub: $e');
    }

    if (resp.statusCode == 404) {
      return null;
    }
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw FirmwareUpdateException(
        'GitHub token rejected or missing Contents: Read permission (HTTP ${resp.statusCode}).',
      );
    }
    if (resp.statusCode != 200) {
      throw FirmwareUpdateException(
        'GitHub API returned HTTP ${resp.statusCode}.',
      );
    }

    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) {
        throw FirmwareUpdateException('Unexpected GitHub release payload.');
      }
      final parsed = GitHubFirmwareRelease.fromGitHubJson(decoded);
      if (parsed == null) {
        throw FirmwareUpdateException(
          'Latest GitHub release has an unrecognized version tag.',
        );
      }
      return parsed;
    } on FirmwareUpdateException {
      rethrow;
    } catch (e) {
      throw FirmwareUpdateException('Failed to parse GitHub release: $e');
    }
  }

  Future<http.StreamedResponse> _sendAssetRequest(
    GitHubReleaseAsset asset, {
    String? authToken,
  }) async {
    final token = _normalizeToken(authToken);
    if (token != null) {
      final initialUri = Uri.parse(
        asset.apiUrl.isNotEmpty ? asset.apiUrl : asset.downloadUrl,
      );
      final req = http.Request('GET', initialUri)
        ..followRedirects = false
        ..headers.addAll({
          'User-Agent': 'GHOST-App',
          'Authorization': 'Bearer $token',
          'Accept': 'application/octet-stream',
        });

      final http.StreamedResponse resp;
      try {
        resp = await _client.send(req).timeout(const Duration(seconds: 15));
      } on TimeoutException {
        throw FirmwareUpdateException('GitHub asset request timed out.');
      } catch (e) {
        throw FirmwareUpdateException('GitHub asset request failed: $e');
      }

      if (resp.statusCode == 301 ||
          resp.statusCode == 302 ||
          resp.statusCode == 303 ||
          resp.statusCode == 307 ||
          resp.statusCode == 308) {
        final location = resp.headers['location'];
        await resp.stream.drain<void>().catchError((_) {});
        if (location == null || location.isEmpty) {
          throw FirmwareUpdateException(
            'GitHub asset redirect missing target URL.',
          );
        }
        final redirectUri = initialUri.resolve(location);
        final redirectReq = http.Request('GET', redirectUri)
          ..headers.addAll({'User-Agent': 'GHOST-App'});
        try {
          return await _client
              .send(redirectReq)
              .timeout(const Duration(seconds: 15));
        } on TimeoutException {
          throw FirmwareUpdateException('Firmware download timed out.');
        } catch (e) {
          throw FirmwareUpdateException('Firmware download failed: $e');
        }
      }

      return resp;
    }

    final targetUri = Uri.parse(
      asset.downloadUrl.isNotEmpty ? asset.downloadUrl : asset.apiUrl,
    );
    final req = http.Request('GET', targetUri)
      ..headers.addAll({'User-Agent': 'GHOST-App'});
    try {
      return await _client.send(req).timeout(const Duration(seconds: 15));
    } on TimeoutException {
      throw FirmwareUpdateException('Firmware download timed out.');
    } catch (e) {
      throw FirmwareUpdateException('Firmware download failed: $e');
    }
  }

  Future<Map<String, String>> fetchChecksums(
    GitHubReleaseAsset asset, {
    String? authToken,
  }) async {
    final resp = await _sendAssetRequest(asset, authToken: authToken);
    final bodyBytes = await resp.stream.toBytes().timeout(
      const Duration(seconds: 10),
      onTimeout: () =>
          throw FirmwareUpdateException('Checksum download timed out.'),
    );
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw FirmwareUpdateException(
        'GitHub token rejected or missing Contents: Read permission (HTTP ${resp.statusCode}).',
      );
    }
    if (resp.statusCode != 200) {
      throw FirmwareUpdateException(
        'Failed to fetch SHA256SUMS.txt (HTTP ${resp.statusCode}).',
      );
    }

    final body = utf8.decode(bodyBytes, allowMalformed: true);
    final lineRe = RegExp(r'^\s*([a-fA-F0-9]{64})\s+\*?(.+?)\s*$');
    final result = <String, String>{};
    for (final line in LineSplitter.split(body)) {
      final match = lineRe.firstMatch(line);
      if (match == null) continue;
      final hash = match.group(1)!.toLowerCase();
      final filename = match.group(2)!.trim().toLowerCase();
      if (filename.isNotEmpty) {
        result[filename] = hash;
      }
    }
    return result;
  }

  Future<Uint8List> downloadFirmwareBytes(
    GitHubReleaseAsset asset, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
    String? expectedSha256,
    String? authToken,
  }) async {
    final resp = await _sendAssetRequest(asset, authToken: authToken);

    if (resp.statusCode == 401 || resp.statusCode == 403) {
      await resp.stream.drain<void>().catchError((_) {});
      throw FirmwareUpdateException(
        'GitHub token rejected or missing Contents: Read permission (HTTP ${resp.statusCode}).',
      );
    }
    if (resp.statusCode != 200) {
      await resp.stream.drain<void>().catchError((_) {});
      throw FirmwareUpdateException(
        'Firmware download returned HTTP ${resp.statusCode}.',
      );
    }

    final total =
        (resp.contentLength != null && resp.contentLength! > 0)
            ? resp.contentLength!
            : asset.size;
    final builder = BytesBuilder(copy: false);
    var received = 0;

    await for (final chunk in resp.stream.timeout(const Duration(seconds: 15))) {
      if (isCancelled?.call() ?? false) {
        throw FirmwareUpdateException('Firmware download cancelled.');
      }
      builder.add(chunk);
      received += chunk.length;
      onProgress?.call(received, total > 0 ? total : received);
    }

    if (isCancelled?.call() ?? false) {
      throw FirmwareUpdateException('Firmware download cancelled.');
    }

    final bytes = builder.takeBytes();
    if (bytes.length < 4096 || bytes[0] != 0xE9) {
      throw FirmwareUpdateException(
        'Downloaded file is not a valid ESP32-S3 firmware image (missing 0xE9 magic header).',
      );
    }

    if (expectedSha256 != null && expectedSha256.trim().isNotEmpty) {
      final digest = await Sha256().hash(bytes);
      final actualHex = digest.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      if (actualHex != expectedSha256.trim().toLowerCase()) {
        throw FirmwareUpdateException(
          'SHA-256 checksum mismatch for ${asset.name}.',
        );
      }
    }

    return bytes;
  }
}
