import 'dart:async';
import 'dart:convert';
import 'dart:io';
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
  const FirmwareVersion(this.major, this.minor, [this.patch = 0]);

  final int major;
  final int minor;
  final int patch;

  static final RegExp _pattern = RegExp(r'v?(\d+)\.(\d+)(?:\.(\d+))?');

  static FirmwareVersion? tryParse(String raw) {
    final m = _pattern.firstMatch(raw.trim());
    if (m == null) return null;
    final major = int.tryParse(m.group(1)!);
    final minor = int.tryParse(m.group(2)!);
    final patch = m.group(3) != null ? int.tryParse(m.group(3)!) : 0;
    if (major == null || minor == null || patch == null) return null;
    return FirmwareVersion(major, minor, patch);
  }

  @override
  int compareTo(FirmwareVersion other) {
    final majCmp = major.compareTo(other.major);
    if (majCmp != 0) return majCmp;
    final minCmp = minor.compareTo(other.minor);
    if (minCmp != 0) return minCmp;
    return patch.compareTo(other.patch);
  }

  bool operator >(FirmwareVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is FirmwareVersion &&
      other.major == major &&
      other.minor == minor &&
      other.patch == patch;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, [this.preRelease]);

  final int major;
  final int minor;
  final int patch;
  final String? preRelease;

  static final RegExp _pattern =
      RegExp(r'v?(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?');

  static AppVersion? tryParse(String raw) {
    final cleaned = raw.trim().split('+').first;
    final m = _pattern.firstMatch(cleaned);
    if (m == null) return null;
    final major = int.tryParse(m.group(1)!);
    final minor = int.tryParse(m.group(2)!);
    final patch = m.group(3) != null ? int.tryParse(m.group(3)!) : 0;
    final pre = m.group(4)?.trim();
    if (major == null || minor == null || patch == null) return null;
    return AppVersion(
      major,
      minor,
      patch,
      (pre != null && pre.isNotEmpty) ? pre : null,
    );
  }

  static int _comparePreRelease(String a, String b) {
    final partsA = a.split('.');
    final partsB = b.split('.');
    final len = partsA.length < partsB.length ? partsA.length : partsB.length;
    for (var i = 0; i < len; i++) {
      final pa = partsA[i];
      final pb = partsB[i];
      if (pa == pb) continue;
      final na = int.tryParse(pa);
      final nb = int.tryParse(pb);
      if (na != null && nb != null) {
        return na.compareTo(nb);
      }
      if (na != null && nb == null) return -1;
      if (na == null && nb != null) return 1;
      return pa.compareTo(pb);
    }
    return partsA.length.compareTo(partsB.length);
  }

  @override
  int compareTo(AppVersion other) {
    final maj = major.compareTo(other.major);
    if (maj != 0) return maj;
    final min = minor.compareTo(other.minor);
    if (min != 0) return min;
    final pat = patch.compareTo(other.patch);
    if (pat != 0) return pat;
    final aPre = preRelease;
    final bPre = other.preRelease;
    if (aPre == null && bPre == null) return 0;
    if (aPre == null) return 1; // Stable > Pre-release
    if (bPre == null) return -1;
    return _comparePreRelease(aPre, bPre);
  }

  bool operator >(AppVersion other) => compareTo(other) > 0;

  @override
  bool operator ==(Object other) =>
      other is AppVersion &&
      other.major == major &&
      other.minor == minor &&
      other.patch == patch &&
      other.preRelease == preRelease;

  @override
  int get hashCode => Object.hash(major, minor, patch, preRelease);

  @override
  String toString() =>
      preRelease == null ? '$major.$minor.$patch' : '$major.$minor.$patch-$preRelease';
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

List<GitHubReleaseAsset> _parseReleaseAssets(dynamic rawAssets) {
  final out = <GitHubReleaseAsset>[];
  if (rawAssets is! List) return out;
  for (final item in rawAssets) {
    if (item is! Map<String, dynamic>) continue;
    final assetName = (item['name'] as String?)?.trim() ?? '';
    final url = (item['browser_download_url'] as String?)?.trim() ?? '';
    final apiUrl = (item['url'] as String?)?.trim() ?? '';
    final size = (item['size'] as num?)?.toInt() ?? 0;
    if (assetName.isEmpty || (url.isEmpty && apiUrl.isEmpty)) continue;
    out.add(
      GitHubReleaseAsset(
        name: assetName,
        downloadUrl: url,
        apiUrl: apiUrl,
        size: size,
      ),
    );
  }
  return out;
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
    this.boardAssets = const {},
    this.checksumsAsset,
    this.isPreRelease = false,
  });

  final String tagName;
  final FirmwareVersion version;
  final String name;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final GitHubReleaseAsset? devkitAsset;
  final GitHubReleaseAsset? s3ZeroAsset;
  final Map<int, GitHubReleaseAsset> boardAssets;
  final GitHubReleaseAsset? checksumsAsset;
  final bool isPreRelease;

  static const Map<int, String> boardAssetNames = {
    0: 'ghost-devkit.bin',
    1: 'ghost-s3-zero.bin',
    2: 'ghost-supermini.bin',
    3: 'ghost-t-dongle-s3.bin',
    4: 'ghost-pendrive-s3.bin',
  };

  GitHubReleaseAsset? assetForBoard(int boardId) {
    final fromMap = boardAssets[boardId];
    if (fromMap != null) return fromMap;
    if (boardId == 0) return devkitAsset;
    if (boardId == 1) return s3ZeroAsset;
    return null;
  }

  String expectedAssetNameForBoard(int boardId) =>
      boardAssetNames[boardId] ?? 'ghost-devkit.bin';

  bool isNewerThan(int fwMajor, int fwMinor, [int fwPatch = 0]) {
    // Allow seamless one-time OTA migration from legacy 1.x..3.x versions onto 0.4.0+.
    if (fwMajor >= 1 && fwMajor <= 3 && version.major == 0) {
      return true;
    }
    return version > FirmwareVersion(fwMajor, fwMinor, fwPatch);
  }

  bool get hasAnyBinary =>
      boardAssets.isNotEmpty || devkitAsset != null || s3ZeroAsset != null;

  static GitHubFirmwareRelease? fromGitHubJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] as String?)?.trim() ?? '';
    final version = FirmwareVersion.tryParse(tagName);
    if (version == null) return null;

    final boardAssets = <int, GitHubReleaseAsset>{};
    GitHubReleaseAsset? checksumsAsset;

    final byName = <String, int>{
      for (final entry in boardAssetNames.entries)
        entry.value.toLowerCase(): entry.key,
    };

    for (final parsed in _parseReleaseAssets(json['assets'])) {
      final lower = parsed.name.toLowerCase();
      final mappedBoard = byName[lower];
      if (mappedBoard != null) {
        boardAssets[mappedBoard] = parsed;
      } else if (lower == 'sha256sums.txt') {
        checksumsAsset = parsed;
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
      devkitAsset: boardAssets[0],
      s3ZeroAsset: boardAssets[1],
      boardAssets: Map.unmodifiable(boardAssets),
      checksumsAsset: checksumsAsset,
      isPreRelease: json['prerelease'] == true,
    );
  }
}

class GitHubAppRelease {
  const GitHubAppRelease({
    required this.tagName,
    required this.version,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.publishedAt,
    required this.apkAsset,
    this.checksumsAsset,
    this.isPreRelease = false,
  });

  final String tagName;
  final AppVersion version;
  final String name;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final GitHubReleaseAsset apkAsset;
  final GitHubReleaseAsset? checksumsAsset;
  final bool isPreRelease;

  bool isNewerThan(AppVersion current) => version > current;

  static GitHubAppRelease? fromGitHubJson(Map<String, dynamic> json) {
    final tagName = (json['tag_name'] as String?)?.trim() ?? '';
    final version = AppVersion.tryParse(tagName);
    if (version == null) return null;

    GitHubReleaseAsset? apkAsset;
    GitHubReleaseAsset? checksumsAsset;

    for (final parsed in _parseReleaseAssets(json['assets'])) {
      final lower = parsed.name.toLowerCase();
      if (lower == 'ghost-android.apk') {
        apkAsset = parsed;
      } else if (lower == 'sha256sums-app.txt' ||
          (checksumsAsset == null && lower == 'sha256sums.txt')) {
        checksumsAsset = parsed;
      }
    }
    if (apkAsset == null) return null;

    final pubRaw = json['published_at'] as String?;
    return GitHubAppRelease(
      tagName: tagName,
      version: version,
      name: ((json['name'] as String?)?.trim().isNotEmpty ?? false)
          ? (json['name'] as String).trim()
          : tagName,
      body: (json['body'] as String?)?.trim() ?? '',
      htmlUrl: (json['html_url'] as String?)?.trim() ?? '',
      publishedAt: pubRaw != null ? DateTime.tryParse(pubRaw) : null,
      apkAsset: apkAsset,
      checksumsAsset: checksumsAsset,
      isPreRelease: json['prerelease'] == true || version.preRelease != null,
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

  Future<List<Map<String, dynamic>>> _fetchReleasesList({
    required String repo,
    String? authToken,
    bool includePreReleases = false,
  }) async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/$repo/releases',
      const {'per_page': '25'},
    );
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
      return const [];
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
      if (decoded is List) {
        return decoded
            .whereType<Map<String, dynamic>>()
            .where((r) =>
                r['draft'] != true &&
                (includePreReleases || r['prerelease'] != true))
            .toList(growable: false);
      }
      if (decoded is Map<String, dynamic>) {
        if (decoded['draft'] == true ||
            (!includePreReleases && decoded['prerelease'] == true)) {
          return const [];
        }
        return [decoded];
      }
      throw FirmwareUpdateException('Unexpected GitHub release payload.');
    } on FirmwareUpdateException {
      rethrow;
    } catch (e) {
      throw FirmwareUpdateException('Failed to parse GitHub releases: $e');
    }
  }

  Future<GitHubFirmwareRelease?> fetchLatestRelease({
    String repo = defaultRepo,
    String? authToken,
    bool includePreReleases = false,
  }) async {
    final releases = await _fetchReleasesList(
      repo: repo,
      authToken: authToken,
      includePreReleases: includePreReleases,
    );
    GitHubFirmwareRelease? best;
    for (final item in releases) {
      final parsed = GitHubFirmwareRelease.fromGitHubJson(item);
      if (parsed == null || !parsed.hasAnyBinary) continue;
      if (best == null || parsed.version > best.version) {
        best = parsed;
      }
    }
    return best;
  }

  Future<GitHubAppRelease?> fetchLatestAppRelease({
    String repo = defaultRepo,
    String? authToken,
    bool includePreReleases = false,
  }) async {
    final releases = await _fetchReleasesList(
      repo: repo,
      authToken: authToken,
      includePreReleases: includePreReleases,
    );
    GitHubAppRelease? best;
    for (final item in releases) {
      final parsed = GitHubAppRelease.fromGitHubJson(item);
      if (parsed == null) continue;
      if (best == null || parsed.version > best.version) {
        best = parsed;
      }
    }
    return best;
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

  static Future<String> sha256FileHex(File file) async {
    final hashSink = Sha256().newHashSink();
    await for (final chunk in file.openRead()) {
      hashSink.add(chunk);
    }
    hashSink.close();
    final digest = await hashSink.hash();
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static Future<bool> isCachedApkValid(
    File file, {
    int expectedSize = 0,
    String? expectedSha256,
  }) async {
    if (!await file.exists()) return false;
    final len = await file.length();
    if (len < 1024) return false;
    if (expectedSize > 0 && len != expectedSize) return false;

    final raf = await file.open();
    final List<int> header;
    try {
      header = await raf.read(2);
    } finally {
      await raf.close();
    }
    if (header.length < 2 || header[0] != 0x50 || header[1] != 0x4B) {
      return false;
    }

    if (expectedSha256 != null && expectedSha256.trim().isNotEmpty) {
      final actualHex = await sha256FileHex(file);
      return actualHex == expectedSha256.trim().toLowerCase();
    }
    return expectedSize > 0;
  }

  static Future<void> cleanupUpdatesCache(
    Directory updatesDir, {
    required AppVersion currentAppVersion,
    String? keepFileName,
  }) async {
    if (!await updatesDir.exists()) return;
    final fwFiles = <File>[];

    try {
      await for (final entity in updatesDir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : entity.path.split(Platform.pathSeparator).last;

        if (name == keepFileName) {
          if (name.startsWith('ghost-fw-') && name.endsWith('.bin')) {
            fwFiles.add(entity);
          }
          continue;
        }

        if (name.endsWith('.part') || name == 'ghost-update.apk') {
          try {
            await entity.delete();
          } catch (_) {}
          continue;
        }

        if (name.startsWith('ghost-app-') && name.endsWith('.apk')) {
          final tag = name.substring('ghost-app-'.length, name.length - 4);
          final parsed = AppVersion.tryParse(tag);
          final replacingApk =
              keepFileName != null && keepFileName.startsWith('ghost-app-');
          if (replacingApk ||
              parsed == null ||
              !(parsed > currentAppVersion)) {
            try {
              await entity.delete();
            } catch (_) {}
          }
          continue;
        }

        if (name.startsWith('ghost-fw-') && name.endsWith('.bin')) {
          fwFiles.add(entity);
        }
      }

      if (fwFiles.length > 4) {
        fwFiles.sort((a, b) {
          try {
            return b.lastModifiedSync().compareTo(a.lastModifiedSync());
          } catch (_) {
            return 0;
          }
        });
        for (final file in fwFiles.skip(4)) {
          final name = file.uri.pathSegments.isNotEmpty
              ? file.uri.pathSegments.last
              : file.path.split(Platform.pathSeparator).last;
          if (name == keepFileName) continue;
          try {
            await file.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<Uint8List> downloadFirmwareCached(
    GitHubReleaseAsset asset,
    String cachePath, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
    String? expectedSha256,
    String? authToken,
  }) async {
    final cacheFile = File(cachePath);
    if (await cacheFile.exists()) {
      try {
        final len = await cacheFile.length();
        if (len >= 4096 && (asset.size <= 0 || len == asset.size)) {
          final bytes = await cacheFile.readAsBytes();
          if (bytes.length >= 4096 && bytes[0] == 0xE9) {
            var shaOk = true;
            if (expectedSha256 != null && expectedSha256.trim().isNotEmpty) {
              final digest = await Sha256().hash(bytes);
              final actualHex = digest.bytes
                  .map((b) => b.toRadixString(16).padLeft(2, '0'))
                  .join();
              shaOk = actualHex == expectedSha256.trim().toLowerCase();
            }
            if (shaOk) {
              onProgress?.call(bytes.length, bytes.length);
              return bytes;
            }
          }
        }
      } catch (_) {}
    }

    final bytes = await downloadFirmwareBytes(
      asset,
      onProgress: onProgress,
      isCancelled: isCancelled,
      expectedSha256: expectedSha256,
      authToken: authToken,
    );

    try {
      await cacheFile.parent.create(recursive: true);
      final partFile = File('$cachePath.part');
      await partFile.writeAsBytes(bytes, flush: true);
      if (await cacheFile.exists()) {
        await cacheFile.delete();
      }
      await partFile.rename(cachePath);
    } catch (_) {}

    return bytes;
  }

  Future<File> downloadApkToFile(
    GitHubReleaseAsset asset,
    String destinationPath, {
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
    String? expectedSha256,
    String? authToken,
    bool reuseCached = true,
  }) async {
    final destFile = File(destinationPath);
    if (reuseCached &&
        await isCachedApkValid(
          destFile,
          expectedSize: asset.size,
          expectedSha256: expectedSha256,
        )) {
      final len = await destFile.length();
      onProgress?.call(len, len);
      return destFile;
    }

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
        'APK download returned HTTP ${resp.statusCode}.',
      );
    }

    final total =
        (resp.contentLength != null && resp.contentLength! > 0)
            ? resp.contentLength!
            : asset.size;

    await destFile.parent.create(recursive: true);
    final partFile = File('$destinationPath.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    final sink = partFile.openWrite();
    final hashSink = Sha256().newHashSink();
    var received = 0;
    final header = <int>[];

    try {
      await for (final chunk in resp.stream.timeout(const Duration(seconds: 20))) {
        if (isCancelled?.call() ?? false) {
          throw FirmwareUpdateException('APK download cancelled.');
        }
        if (header.length < 2) {
          for (final b in chunk) {
            header.add(b);
            if (header.length == 2) break;
          }
        }
        sink.add(chunk);
        hashSink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total > 0 ? total : received);
      }
      await sink.flush();
      await sink.close();
      hashSink.close();
    } catch (e) {
      await sink.close().catchError((_) {});
      if (await partFile.exists()) {
        await partFile.delete().catchError((_) => partFile);
      }
      if (e is FirmwareUpdateException) rethrow;
      throw FirmwareUpdateException('APK download failed: $e');
    }

    if (received < 1024 ||
        header.length < 2 ||
        header[0] != 0x50 ||
        header[1] != 0x4B) {
      await partFile.delete().catchError((_) => partFile);
      throw FirmwareUpdateException(
        'Downloaded file is not a valid Android APK archive.',
      );
    }

    if (expectedSha256 != null && expectedSha256.trim().isNotEmpty) {
      final digest = await hashSink.hash();
      final actualHex = digest.bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      if (actualHex != expectedSha256.trim().toLowerCase()) {
        await partFile.delete().catchError((_) => partFile);
        throw FirmwareUpdateException(
          'SHA-256 checksum mismatch for ${asset.name}.',
        );
      }
    }

    if (await destFile.exists()) {
      await destFile.delete();
    }
    return partFile.rename(destinationPath);
  }
}
