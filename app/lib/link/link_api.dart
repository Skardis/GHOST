import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'link_models.dart';

class LinkApiException implements Exception {
  LinkApiException(
    this.message, {
    this.statusCode,
    this.code,
    this.requiredVersion,
  });

  final String message;
  final int? statusCode;
  final String? code;
  final String? requiredVersion;

  @override
  String toString() => message;
}

class LinkApiClient {
  LinkApiClient({http.Client? client, this.appVersion})
      : _http = client ?? http.Client();

  final http.Client _http;
  String? appVersion;
  static const Duration _timeout = Duration(seconds: 12);

  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  static String httpToWsBase(String baseUrl) {
    final norm = normalizeBaseUrl(baseUrl);
    if (norm.startsWith('https://')) {
      return 'wss://${norm.substring(8)}';
    }
    if (norm.startsWith('http://')) {
      return 'ws://${norm.substring(7)}';
    }
    return norm;
  }

  Uri _uri(String baseUrl, String path) {
    final norm = normalizeBaseUrl(baseUrl);
    if (norm.isEmpty) {
      throw LinkApiException('Set a GHOST Relay Server URL first');
    }
    final parsed = Uri.tryParse('$norm$path');
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      throw LinkApiException('Invalid Relay Server URL: $baseUrl');
    }
    return parsed;
  }

  Future<Map<String, dynamic>> _requestJson(
    String method,
    String baseUrl,
    String path, {
    String? bearerToken,
    String? sessionToken,
    String? accessKey,
    Map<String, dynamic>? body,
  }) async {
    final url = _uri(baseUrl, path);
    final headers = <String, String>{
      'Accept': 'application/json',
      if (body != null) 'Content-Type': 'application/json',
      if (bearerToken != null && bearerToken.isNotEmpty)
        'Authorization': 'Bearer $bearerToken',
      if (sessionToken != null && sessionToken.isNotEmpty)
        'X-Session-Token': sessionToken,
      if (accessKey != null && accessKey.trim().isNotEmpty)
        'X-Ghost-Key': accessKey.trim(),
      if (appVersion != null && appVersion!.trim().isNotEmpty)
        'X-Ghost-App-Version': appVersion!.trim(),
    };

    late http.Response res;
    try {
      final encoded = body != null ? jsonEncode(body) : null;
      res = await switch (method) {
        'GET' => _http.get(url, headers: headers).timeout(_timeout),
        'POST' => _http.post(url, headers: headers, body: encoded).timeout(_timeout),
        'PATCH' => _http.patch(url, headers: headers, body: encoded).timeout(_timeout),
        'DELETE' => _http.delete(url, headers: headers).timeout(_timeout),
        _ => throw ArgumentError('Unsupported HTTP method $method'),
      };
    } on SocketException catch (e) {
      throw LinkApiException('Cannot reach relay server: ${e.message}');
    } on HttpException catch (e) {
      throw LinkApiException('HTTP error: ${e.message}');
    } catch (e) {
      throw LinkApiException('Relay request failed: $e');
    }

    Map<String, dynamic> decoded = {};
    if (res.body.isNotEmpty) {
      try {
        final raw = jsonDecode(res.body);
        if (raw is Map<String, dynamic>) decoded = raw;
      } catch (_) {}
    }

    if (res.statusCode < 200 || res.statusCode >= 300) {
      final msg = (decoded['message'] as String?) ??
          (decoded['error'] as String?) ??
          'Relay error (HTTP ${res.statusCode})';
      throw LinkApiException(
        msg,
        statusCode: res.statusCode,
        code: decoded['error'] as String?,
        requiredVersion: decoded['requiredVersion'] as String?,
      );
    }
    return decoded;
  }

  Future<LinkHealthInfo> health(String baseUrl) async {
    final json = await _requestJson('GET', baseUrl, '/api/v1/health');
    return LinkHealthInfo.fromJson(json);
  }

  Future<LinkRegisterResult> register(
    String baseUrl, {
    required String name,
    required String email,
    required String password,
    required String publicKey,
    String? accessKey,
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/auth/register',
      accessKey: accessKey,
      body: {
        'name': name,
        'email': email,
        'password': password,
        'publicKey': publicKey,
      },
    );
    if (json['verificationRequired'] == true) {
      return LinkRegisterResult(
        verificationRequired: true,
        email: (json['email'] as String?) ?? email,
        expiresInSeconds: (json['expiresInSeconds'] as num?)?.toInt() ?? 900,
      );
    }
    final user = LinkUser.fromJson(json['user'] as Map<String, dynamic>);
    return LinkRegisterResult(
      verificationRequired: false,
      email: user.email,
      token: json['token'] as String,
      user: user,
    );
  }

  Future<({String token, LinkUser user})> verifyEmail(
    String baseUrl, {
    required String email,
    required String code,
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/auth/verify-email',
      body: {
        'email': email,
        'code': code,
      },
    );
    return (
      token: json['token'] as String,
      user: LinkUser.fromJson(json['user'] as Map<String, dynamic>),
    );
  }

  Future<void> resendVerificationCode(
    String baseUrl, {
    required String email,
  }) async {
    await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/auth/resend-code',
      body: {'email': email},
    );
  }

  Future<({String token, LinkUser user})> login(
    String baseUrl, {
    required String email,
    required String password,
    required String publicKey,
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/auth/login',
      body: {
        'email': email,
        'password': password,
        'publicKey': publicKey,
      },
    );
    return (
      token: json['token'] as String,
      user: LinkUser.fromJson(json['user'] as Map<String, dynamic>),
    );
  }

  Future<LinkUser> me(String baseUrl, String bearerToken) async {
    final json = await _requestJson(
      'GET',
      baseUrl,
      '/api/v1/auth/me',
      bearerToken: bearerToken,
    );
    return LinkUser.fromJson(json['user'] as Map<String, dynamic>);
  }

  Future<void> logout(String baseUrl, String bearerToken) async {
    await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/auth/logout',
      bearerToken: bearerToken,
    );
  }

  Future<
      ({
        List<LinkFriend> friends,
        List<LinkFriendRequest> incoming,
        List<LinkFriendRequest> outgoing,
        List<LinkIncomingInvite> pendingInvites,
        List<LinkIncomingSessionRequest> pendingSessionRequests,
      })> listFriends(String baseUrl, String bearerToken) async {
    final json = await _requestJson(
      'GET',
      baseUrl,
      '/api/v1/friends',
      bearerToken: bearerToken,
    );
    final friends = (json['friends'] as List<dynamic>? ?? const [])
        .map((e) => LinkFriend.fromJson(e as Map<String, dynamic>))
        .toList();
    final incoming = (json['incomingRequests'] as List<dynamic>? ?? const [])
        .map((e) => LinkFriendRequest.fromJson(e as Map<String, dynamic>))
        .toList();
    final outgoing = (json['outgoingRequests'] as List<dynamic>? ?? const [])
        .map((e) => LinkFriendRequest.fromJson(e as Map<String, dynamic>))
        .toList();
    final pendingInvites = (json['pendingInvites'] as List<dynamic>? ?? const [])
        .map((e) => LinkIncomingInvite.fromJson(e as Map<String, dynamic>))
        .where((i) => i.sessionId.isNotEmpty && i.hostUserId.isNotEmpty)
        .toList();
    final pendingSessionRequests =
        (json['pendingSessionRequests'] as List<dynamic>? ?? const [])
            .map((e) {
              final m = e as Map<String, dynamic>;
              return LinkIncomingSessionRequest(
                sessionId: (m['sessionId'] as String?) ?? '',
                peerName: (m['clientName'] as String?) ?? 'Friend',
                peerEmail: m['clientEmail'] as String?,
                peerPublicKey: (m['clientPublicKey'] as String?) ?? '',
                scopes: (m['scopes'] as List<dynamic>? ?? const ['type'])
                    .map((s) => s.toString())
                    .toList(),
                isGuest: false,
              );
            })
            .where((r) => r.sessionId.isNotEmpty)
            .toList();
    return (
      friends: friends,
      incoming: incoming,
      outgoing: outgoing,
      pendingInvites: pendingInvites,
      pendingSessionRequests: pendingSessionRequests,
    );
  }

  Future<({String friendshipId, String status})> sendFriendRequest(
    String baseUrl,
    String bearerToken,
    String email,
  ) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/friends/request',
      bearerToken: bearerToken,
      body: {'email': email},
    );
    return (
      friendshipId: (json['friendshipId'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'pending',
    );
  }

  Future<void> acceptFriendRequest(
    String baseUrl,
    String bearerToken,
    String friendshipId,
  ) async {
    await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/friends/$friendshipId/accept',
      bearerToken: bearerToken,
    );
  }

  Future<void> deleteFriend(
    String baseUrl,
    String bearerToken,
    String friendshipId,
  ) async {
    await _requestJson(
      'DELETE',
      baseUrl,
      '/api/v1/friends/$friendshipId',
      bearerToken: bearerToken,
    );
  }

  Future<void> updateFriendPermissions(
    String baseUrl,
    String bearerToken,
    String friendshipId, {
    required bool alwaysAllow,
    List<String> scopes = const ['type'],
  }) async {
    await _requestJson(
      'PATCH',
      baseUrl,
      '/api/v1/friends/$friendshipId/permissions',
      bearerToken: bearerToken,
      body: {'alwaysAllow': alwaysAllow, 'scopes': scopes},
    );
  }

  Future<LinkSessionInfo> createFriendSession(
    String baseUrl,
    String bearerToken, {
    required String hostUserId,
    List<String> scopes = const ['type'],
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/sessions/friend',
      bearerToken: bearerToken,
      body: {'hostUserId': hostUserId, 'scopes': scopes},
    );
    return LinkSessionInfo.fromFriendResp(json);
  }

  Future<LinkSessionInfo> inviteFriendSession(
    String baseUrl,
    String bearerToken, {
    required String clientUserId,
    String? dongleName,
    List<String> scopes = const ['type'],
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/sessions/invite',
      bearerToken: bearerToken,
      body: {
        'clientUserId': clientUserId,
        if (dongleName != null && dongleName.isNotEmpty)
          'dongleName': dongleName,
        'scopes': scopes,
      },
    );
    return LinkSessionInfo(
      sessionId: (json['sessionId'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'approved',
      autoApproved: true,
      token: (json['hostToken'] as String?) ?? '',
      peerName: (json['clientName'] as String?) ?? 'Friend',
      peerPublicKey: (json['clientPublicKey'] as String?) ?? '',
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
      isGuestRoom: false,
    );
  }

  Future<void> respondSession(
    String baseUrl,
    String bearerToken,
    String sessionId, {
    required bool approve,
  }) async {
    await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/sessions/$sessionId/respond',
      bearerToken: bearerToken,
      body: {'approve': approve},
    );
  }

  Future<void> revokeSession(
    String baseUrl,
    String sessionId, {
    String? bearerToken,
    String? sessionToken,
  }) async {
    await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/sessions/$sessionId/revoke',
      bearerToken: bearerToken,
      sessionToken: sessionToken,
    );
  }

  Future<LinkRoomCreated> createGuestRoom(
    String baseUrl, {
    required String hostName,
    required String hostPublicKey,
    List<String> scopes = const ['type'],
    int ttlSeconds = 900,
    String? accessKey,
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/rooms',
      accessKey: accessKey,
      body: {
        'hostName': hostName,
        'hostPublicKey': hostPublicKey,
        'scopes': scopes,
        'ttlSeconds': ttlSeconds,
      },
    );
    return LinkRoomCreated.fromJson(json);
  }

  Future<LinkSessionInfo> joinGuestRoom(
    String baseUrl, {
    required String roomCode,
    required String guestName,
    required String guestPublicKey,
  }) async {
    final encoded = Uri.encodeComponent(roomCode.trim());
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/rooms/$encoded/join',
      body: {
        'guestName': guestName,
        'guestPublicKey': guestPublicKey,
      },
    );
    return LinkSessionInfo.fromJoinResp(json);
  }

  Future<LinkDevice> registerDevice(
    String baseUrl,
    String bearerToken, {
    required String deviceId,
    required String name,
    required String platform,
    required String publicKey,
    required bool allowDirectInput,
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/devices/register',
      bearerToken: bearerToken,
      body: {
        'deviceId': deviceId,
        'name': name,
        'platform': platform,
        'publicKey': publicKey,
        'allowDirectInput': allowDirectInput,
      },
    );
    return LinkDevice.fromJson((json['device'] as Map<String, dynamic>?) ?? const {});
  }

  Future<List<LinkDevice>> listDevices(
    String baseUrl,
    String bearerToken,
  ) async {
    final json = await _requestJson(
      'GET',
      baseUrl,
      '/api/v1/devices',
      bearerToken: bearerToken,
    );
    final raw = json['devices'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(LinkDevice.fromJson)
        .toList();
  }

  Future<LinkDevice> updateDevice(
    String baseUrl,
    String bearerToken,
    String deviceId, {
    String? name,
    bool? allowDirectInput,
  }) async {
    final json = await _requestJson(
      'PATCH',
      baseUrl,
      '/api/v1/devices/${Uri.encodeComponent(deviceId)}',
      bearerToken: bearerToken,
      body: {
        if (name != null) 'name': name,
        if (allowDirectInput != null) 'allowDirectInput': allowDirectInput,
      },
    );
    return LinkDevice.fromJson((json['device'] as Map<String, dynamic>?) ?? const {});
  }

  Future<void> deleteDevice(
    String baseUrl,
    String bearerToken,
    String deviceId,
  ) async {
    await _requestJson(
      'DELETE',
      baseUrl,
      '/api/v1/devices/${Uri.encodeComponent(deviceId)}',
      bearerToken: bearerToken,
    );
  }

  Future<LinkSessionInfo> createDeviceSession(
    String baseUrl,
    String bearerToken, {
    required String targetDeviceId,
    String? sourceDeviceId,
    List<String> scopes = const ['type', 'text', 'media', 'mouse'],
  }) async {
    final json = await _requestJson(
      'POST',
      baseUrl,
      '/api/v1/sessions/device',
      bearerToken: bearerToken,
      body: {
        'targetDeviceId': targetDeviceId,
        if (sourceDeviceId != null && sourceDeviceId.isNotEmpty)
          'sourceDeviceId': sourceDeviceId,
        'scopes': scopes,
      },
    );
    return LinkSessionInfo.fromDeviceResp(json);
  }

  Future<WebSocket> connectInboxWs(
    String baseUrl,
    String bearerToken, {
    String? deviceId,
  }) async {
    final wsBase = httpToWsBase(baseUrl);
    final ver = appVersion?.trim();
    final verQ = (ver != null && ver.isNotEmpty)
        ? '&v=${Uri.encodeQueryComponent(ver)}'
        : '';
    final dev = deviceId?.trim();
    final devQ = (dev != null && dev.isNotEmpty)
        ? '&deviceId=${Uri.encodeQueryComponent(dev)}'
        : '';
    final url =
        '$wsBase/ws/inbox?token=${Uri.encodeQueryComponent(bearerToken)}$verQ$devQ';
    final ws = await WebSocket.connect(url).timeout(_timeout);
    ws.pingInterval = const Duration(seconds: 20);
    return ws;
  }

  Future<WebSocket> connectSessionWs(
    String baseUrl, {
    required String sessionId,
    required String token,
    required String role,
  }) async {
    final wsBase = httpToWsBase(baseUrl);
    final url =
        '$wsBase/ws/session/${Uri.encodeComponent(sessionId)}?token=${Uri.encodeQueryComponent(token)}&role=${Uri.encodeQueryComponent(role)}';
    final ws = await WebSocket.connect(url).timeout(_timeout);
    ws.pingInterval = const Duration(seconds: 20);
    return ws;
  }
}
