class LinkUser {
  const LinkUser({
    required this.id,
    required this.name,
    required this.email,
    required this.publicKey,
    required this.createdAt,
  });

  final String id;
  final String name;
  final String email;
  final String publicKey;
  final int createdAt;

  factory LinkUser.fromJson(Map<String, dynamic> json) {
    return LinkUser(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      publicKey: (json['publicKey'] as String?) ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class LinkFriend {
  const LinkFriend({
    required this.friendshipId,
    required this.userId,
    required this.name,
    required this.email,
    required this.publicKey,
    required this.iAllowThem,
    required this.myScopesForThem,
    required this.theyAllowMe,
    required this.theirScopesForMe,
    required this.online,
    required this.hosting,
    this.hostingDongleName,
  });

  final String friendshipId;
  final String userId;
  final String name;
  final String email;
  final String publicKey;
  final bool iAllowThem;
  final List<String> myScopesForThem;
  final bool theyAllowMe;
  final List<String> theirScopesForMe;
  final bool online;
  final bool hosting;
  final String? hostingDongleName;

  factory LinkFriend.fromJson(Map<String, dynamic> json) {
    return LinkFriend(
      friendshipId: (json['friendshipId'] as String?) ?? '',
      userId: (json['userId'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      publicKey: (json['publicKey'] as String?) ?? '',
      iAllowThem: (json['iAllowThem'] as bool?) ?? false,
      myScopesForThem: (json['myScopesForThem'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      theyAllowMe: (json['theyAllowMe'] as bool?) ?? false,
      theirScopesForMe: (json['theirScopesForMe'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      online: (json['online'] as bool?) ?? false,
      hosting: (json['hosting'] as bool?) ?? false,
      hostingDongleName: json['hostingDongleName'] as String?,
    );
  }

  LinkFriend copyWith({
    bool? online,
    bool? hosting,
    String? hostingDongleName,
    bool clearDongleName = false,
  }) {
    return LinkFriend(
      friendshipId: friendshipId,
      userId: userId,
      name: name,
      email: email,
      publicKey: publicKey,
      iAllowThem: iAllowThem,
      myScopesForThem: myScopesForThem,
      theyAllowMe: theyAllowMe,
      theirScopesForMe: theirScopesForMe,
      online: online ?? this.online,
      hosting: hosting ?? this.hosting,
      hostingDongleName:
          clearDongleName ? null : (hostingDongleName ?? this.hostingDongleName),
    );
  }
}

class LinkRegisterResult {
  const LinkRegisterResult({
    required this.verificationRequired,
    required this.email,
    this.expiresInSeconds = 900,
    this.token,
    this.user,
  });

  final bool verificationRequired;
  final String email;
  final int expiresInSeconds;
  final String? token;
  final LinkUser? user;
}

class LinkIncomingInvite {
  const LinkIncomingInvite({
    required this.sessionId,
    required this.hostUserId,
    required this.hostName,
    required this.hostEmail,
    required this.hostPublicKey,
    required this.dongleName,
    required this.scopes,
    required this.expiresAt,
  });

  final String sessionId;
  final String hostUserId;
  final String hostName;
  final String hostEmail;
  final String hostPublicKey;
  final String dongleName;
  final List<String> scopes;
  final int expiresAt;

  factory LinkIncomingInvite.fromJson(Map<String, dynamic> json) {
    return LinkIncomingInvite(
      sessionId: (json['sessionId'] as String?) ?? '',
      hostUserId: (json['hostUserId'] as String?) ?? '',
      hostName: (json['hostName'] as String?) ?? 'Friend',
      hostEmail: (json['hostEmail'] as String?) ?? '',
      hostPublicKey: (json['hostPublicKey'] as String?) ?? '',
      dongleName: (json['dongleName'] as String?) ?? 'GHOST Dongle',
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class LinkFriendRequest {
  const LinkFriendRequest({
    required this.friendshipId,
    required this.userId,
    required this.name,
    required this.email,
    required this.publicKey,
    required this.createdAt,
  });

  final String friendshipId;
  final String userId;
  final String name;
  final String email;
  final String publicKey;
  final int createdAt;

  factory LinkFriendRequest.fromJson(Map<String, dynamic> json) {
    return LinkFriendRequest(
      friendshipId: (json['friendshipId'] as String?) ?? '',
      userId: (json['userId'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      email: (json['email'] as String?) ?? '',
      publicKey: (json['publicKey'] as String?) ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class LinkRoomCreated {
  const LinkRoomCreated({
    required this.roomCode,
    required this.sessionId,
    required this.hostToken,
    required this.expiresAt,
    required this.scopes,
  });

  final String roomCode;
  final String sessionId;
  final String hostToken;
  final int expiresAt;
  final List<String> scopes;

  factory LinkRoomCreated.fromJson(Map<String, dynamic> json) {
    return LinkRoomCreated(
      roomCode: (json['roomCode'] as String?) ?? '',
      sessionId: (json['sessionId'] as String?) ?? '',
      hostToken: (json['hostToken'] as String?) ?? '',
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

class LinkDevice {
  const LinkDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.allowDirectInput,
    required this.online,
    required this.hosting,
    this.dongleName,
    this.directInputReady = false,
    this.lastSeenAt = 0,
    this.createdAt = 0,
  });

  final String id;
  final String name;
  final String platform;
  final String publicKey;
  final bool allowDirectInput;
  final bool online;
  final bool hosting;
  final String? dongleName;
  final bool directInputReady;
  final int lastSeenAt;
  final int createdAt;

  bool get canReceiveCommands => online && (directInputReady || hosting);
  bool get isDesktop =>
      platform == 'linux' || platform == 'windows' || platform == 'macos';

  factory LinkDevice.fromJson(Map<String, dynamic> json) {
    return LinkDevice(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Device',
      platform: (json['platform'] as String?) ?? 'unknown',
      publicKey: (json['publicKey'] as String?) ?? '',
      allowDirectInput: (json['allowDirectInput'] as bool?) ?? true,
      online: (json['online'] as bool?) ?? false,
      hosting: (json['hosting'] as bool?) ?? false,
      dongleName: json['dongleName'] as String?,
      directInputReady: (json['directInputReady'] as bool?) ?? false,
      lastSeenAt: (json['lastSeenAt'] as num?)?.toInt() ?? 0,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }

  LinkDevice copyWith({
    String? name,
    bool? allowDirectInput,
    bool? online,
    bool? hosting,
    String? dongleName,
    bool clearDongleName = false,
    bool? directInputReady,
  }) {
    return LinkDevice(
      id: id,
      name: name ?? this.name,
      platform: platform,
      publicKey: publicKey,
      allowDirectInput: allowDirectInput ?? this.allowDirectInput,
      online: online ?? this.online,
      hosting: hosting ?? this.hosting,
      dongleName: clearDongleName ? null : (dongleName ?? this.dongleName),
      directInputReady: directInputReady ?? this.directInputReady,
      lastSeenAt: lastSeenAt,
      createdAt: createdAt,
    );
  }
}

class LinkIncomingDeviceSession {
  const LinkIncomingDeviceSession({
    required this.sessionId,
    required this.hostToken,
    this.sourceDeviceId,
    required this.sourceName,
    required this.sourcePlatform,
    required this.sourcePublicKey,
    required this.targetDeviceId,
    required this.scopes,
    required this.expiresAt,
  });

  final String sessionId;
  final String hostToken;
  final String? sourceDeviceId;
  final String sourceName;
  final String sourcePlatform;
  final String sourcePublicKey;
  final String targetDeviceId;
  final List<String> scopes;
  final int expiresAt;

  factory LinkIncomingDeviceSession.fromJson(Map<String, dynamic> json) {
    return LinkIncomingDeviceSession(
      sessionId: (json['sessionId'] as String?) ?? '',
      hostToken: (json['hostToken'] as String?) ?? '',
      sourceDeviceId: json['sourceDeviceId'] as String?,
      sourceName: (json['sourceName'] as String?) ?? 'My Device',
      sourcePlatform: (json['sourcePlatform'] as String?) ?? 'unknown',
      sourcePublicKey: (json['sourcePublicKey'] as String?) ?? '',
      targetDeviceId: (json['targetDeviceId'] as String?) ?? '',
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class LinkSessionInfo {
  const LinkSessionInfo({
    required this.sessionId,
    required this.status,
    required this.autoApproved,
    required this.token,
    required this.peerName,
    required this.peerPublicKey,
    required this.scopes,
    required this.expiresAt,
    this.isGuestRoom = false,
    this.targetDeviceId,
    this.targetPlatform,
    this.isOwnDevice = false,
  });

  final String sessionId;
  final String status;
  final bool autoApproved;
  final String token;
  final String peerName;
  final String peerPublicKey;
  final List<String> scopes;
  final int expiresAt;
  final bool isGuestRoom;
  final String? targetDeviceId;
  final String? targetPlatform;
  final bool isOwnDevice;

  factory LinkSessionInfo.fromFriendResp(Map<String, dynamic> json) {
    return LinkSessionInfo(
      sessionId: (json['sessionId'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'pending',
      autoApproved: (json['autoApproved'] as bool?) ?? false,
      token: (json['clientToken'] as String?) ?? '',
      peerName: (json['hostName'] as String?) ?? '',
      peerPublicKey: (json['hostPublicKey'] as String?) ?? '',
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
      isGuestRoom: false,
    );
  }

  factory LinkSessionInfo.fromDeviceResp(Map<String, dynamic> json) {
    return LinkSessionInfo(
      sessionId: (json['sessionId'] as String?) ?? '',
      status: (json['status'] as String?) ?? 'approved',
      autoApproved: (json['autoApproved'] as bool?) ?? true,
      token: (json['clientToken'] as String?) ?? '',
      peerName: (json['hostName'] as String?) ?? '',
      peerPublicKey: (json['hostPublicKey'] as String?) ?? '',
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
      isGuestRoom: false,
      targetDeviceId: json['targetDeviceId'] as String?,
      targetPlatform: json['targetPlatform'] as String?,
      isOwnDevice: true,
    );
  }

  factory LinkSessionInfo.fromJoinResp(Map<String, dynamic> json) {
    return LinkSessionInfo(
      sessionId: (json['sessionId'] as String?) ?? '',
      status: 'approved',
      autoApproved: false,
      token: (json['guestToken'] as String?) ?? '',
      peerName: (json['hostName'] as String?) ?? '',
      peerPublicKey: (json['hostPublicKey'] as String?) ?? '',
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
      isGuestRoom: true,
    );
  }
}

class LinkIncomingSessionRequest {
  const LinkIncomingSessionRequest({
    required this.sessionId,
    required this.peerName,
    required this.peerPublicKey,
    required this.scopes,
    required this.isGuest,
    this.peerEmail,
    this.sasCode,
  });

  final String sessionId;
  final String peerName;
  final String peerPublicKey;
  final List<String> scopes;
  final bool isGuest;
  final String? peerEmail;
  final String? sasCode;
}

class LinkCapabilities {
  const LinkCapabilities({
    required this.version,
    required this.scopes,
    required this.dongleName,
    required this.usbReady,
    required this.defaultLayout,
    this.directInputReady = false,
    this.platform = 'unknown',
    this.supportsText = false,
    this.supportsMedia = false,
    this.supportsMouse = false,
    this.permissionNote,
  });

  final int version;
  final List<String> scopes;
  final String dongleName;
  final bool usbReady;
  final String defaultLayout;
  final bool directInputReady;
  final String platform;
  final bool supportsText;
  final bool supportsMedia;
  final bool supportsMouse;
  final String? permissionNote;

  Map<String, dynamic> toJson() => {
        'v': version,
        'scopes': scopes,
        'dongleName': dongleName,
        'usbReady': usbReady,
        'defaultLayout': defaultLayout,
        'directInputReady': directInputReady,
        'platform': platform,
        'supportsText': supportsText,
        'supportsMedia': supportsMedia,
        'supportsMouse': supportsMouse,
        if (permissionNote != null) 'permissionNote': permissionNote,
      };

  factory LinkCapabilities.fromJson(Map<String, dynamic> json) {
    return LinkCapabilities(
      version: (json['v'] as num?)?.toInt() ?? 1,
      scopes: (json['scopes'] as List<dynamic>? ?? const ['type'])
          .map((e) => e.toString())
          .toList(),
      dongleName: (json['dongleName'] as String?) ?? 'GHOST Dongle',
      usbReady: (json['usbReady'] as bool?) ?? false,
      defaultLayout: (json['defaultLayout'] as String?) ?? 'us',
      directInputReady: (json['directInputReady'] as bool?) ?? false,
      platform: (json['platform'] as String?) ?? 'unknown',
      supportsText: (json['supportsText'] as bool?) ?? false,
      supportsMedia: (json['supportsMedia'] as bool?) ?? false,
      supportsMouse: (json['supportsMouse'] as bool?) ?? false,
      permissionNote: json['permissionNote'] as String?,
    );
  }
}

class LinkVersionPolicy {
  const LinkVersionPolicy({
    required this.mode,
    this.requiredVersion,
    this.match = 'gte',
    this.allowPrereleaseClients = false,
    this.latestIncludePrerelease = false,
    this.repo = 'Skardis/GHOST',
    this.status = 'disabled',
  });

  final String mode;
  final String? requiredVersion;
  final String match;
  final bool allowPrereleaseClients;
  final bool latestIncludePrerelease;
  final String repo;
  final String status;

  factory LinkVersionPolicy.fromJson(Map<String, dynamic> json) {
    return LinkVersionPolicy(
      mode: (json['mode'] as String?) ?? 'disabled',
      requiredVersion: json['requiredVersion'] as String?,
      match: (json['match'] as String?) ?? 'gte',
      allowPrereleaseClients: (json['allowPrereleaseClients'] as bool?) ?? false,
      latestIncludePrerelease:
          (json['latestIncludePrerelease'] as bool?) ?? false,
      repo: (json['repo'] as String?) ?? 'Skardis/GHOST',
      status: (json['status'] as String?) ?? 'disabled',
    );
  }
}

class LinkHealthInfo {
  const LinkHealthInfo({
    required this.ok,
    required this.server,
    required this.version,
    required this.p2pSignaling,
    this.accessKeyRequired = false,
    this.registrationOpen = true,
    this.emailVerificationRequired = false,
    this.minAppVersion,
    this.versionPolicy,
  });

  final bool ok;
  final String server;
  final String version;
  final bool p2pSignaling;
  final bool accessKeyRequired;
  final bool registrationOpen;
  final bool emailVerificationRequired;
  final String? minAppVersion;
  final LinkVersionPolicy? versionPolicy;

  factory LinkHealthInfo.fromJson(Map<String, dynamic> json) {
    final rawPolicy = json['versionPolicy'];
    return LinkHealthInfo(
      ok: (json['ok'] as bool?) ?? false,
      server: (json['server'] as String?) ?? 'unknown',
      version: (json['version'] as String?) ?? '0.0.0',
      p2pSignaling: (json['p2pSignaling'] as bool?) ?? false,
      accessKeyRequired: (json['accessKeyRequired'] as bool?) ?? false,
      registrationOpen: (json['registrationOpen'] as bool?) ?? true,
      emailVerificationRequired:
          (json['emailVerificationRequired'] as bool?) ?? false,
      minAppVersion: json['minAppVersion'] as String?,
      versionPolicy: rawPolicy is Map<String, dynamic>
          ? LinkVersionPolicy.fromJson(rawPolicy)
          : null,
    );
  }
}

class LinkDeepLink {
  const LinkDeepLink({
    required this.code,
    this.serverUrl,
    this.hostPublicKey,
  });

  final String code;
  final String? serverUrl;
  final String? hostPublicKey;

  Uri toUri() {
    final params = <String, String>{
      'c': code,
      if (serverUrl != null && serverUrl!.trim().isNotEmpty)
        's': serverUrl!.trim(),
      if (hostPublicKey != null && hostPublicKey!.trim().isNotEmpty)
        'k': hostPublicKey!.trim(),
    };
    return Uri(scheme: 'ghost', host: 'link', queryParameters: params);
  }

  static String? normalizeRoomCode(String raw) {
    final clean =
        raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (clean.length != 8) return null;
    return '${clean.substring(0, 4)}-${clean.substring(4, 8)}';
  }

  static LinkDeepLink? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('ghost://')) {
      final uri = Uri.tryParse(trimmed);
      if (uri == null || uri.host != 'link') return null;
      final code = normalizeRoomCode(uri.queryParameters['c'] ?? '');
      if (code == null) return null;
      final server = uri.queryParameters['s']?.trim();
      final pub = uri.queryParameters['k']?.trim();
      return LinkDeepLink(
        code: code,
        serverUrl: (server != null && server.isNotEmpty) ? server : null,
        hostPublicKey: (pub != null && pub.isNotEmpty) ? pub : null,
      );
    }
    final code = normalizeRoomCode(trimmed);
    if (code == null) return null;
    return LinkDeepLink(code: code);
  }
}
