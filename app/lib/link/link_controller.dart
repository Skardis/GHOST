import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../hid/keymap.dart';
import '../services/link_foreground_bridge.dart';
import '../services/local_input_bridge.dart';
import 'link_api.dart';
import 'link_crypto.dart';
import 'link_models.dart';

enum LinkConnectionPhase {
  idle,
  waitingPeer,
  awaitingApproval,
  handshaking,
  connected,
}

typedef RemoteTypeCallback = Future<({int status, String detail})> Function(
  List<HidKeystroke> keystrokes,
  int delayMs,
);

typedef RemoteTypeTextCallback = Future<({int status, String detail})> Function(
  String text,
  bool pressEnter,
  int delayMs,
);

typedef RemoteConsumerKeyCallback = Future<({int status, String detail})> Function(
  int usageId,
);

typedef RemoteMouseReportCallback = Future<({int status, String detail})> Function(
  int buttons,
  int dx,
  int dy,
  int wheel,
  int pan,
);

typedef RemoteAbortCallback = Future<void> Function();

typedef DongleStatusCallback = ({
  bool hasDongle,
  String dongleName,
  bool usbReady,
  String defaultLayout,
}) Function();

typedef DirectInputStatusCallback = ({
  bool enabled,
  bool ready,
  String platform,
  bool supportsText,
  bool supportsMedia,
  bool supportsMouse,
  String? permissionNote,
}) Function();

class LinkController extends ChangeNotifier {
  LinkController({
    LinkApiClient? api,
    FlutterSecureStorage? secureStorage,
    required this.onRemoteTypeKeystrokes,
    required this.onRemoteAbort,
    required this.readDongleStatus,
    this.onRemoteTypeText,
    this.onRemoteConsumerKey,
    this.onRemoteMouseReport,
    this.readDirectInputStatus,
  })  : _api = api ?? LinkApiClient(),
        _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const _uuid = Uuid();
  static const defaultServerUrl = 'https://ghost.martinskarda.cz';
  static const _defaultPublicHosts = {
    'ghost.martinskarda.cz',
    'ghost.martinskarda.com',
  };
  static const _builtInPublicKeyObf = <int>[
    61, 50, 53, 41, 46, 5, 60, 20, 31, 24, 9, 27, 43, 107, 19, 23, 2, 61, 43,
    61, 51, 0, 32, 9, 29, 110, 2, 43, 23, 106,
  ];

  static const _prefServerUrl = 'ghost_link_server_url';
  static const _prefGuestName = 'ghost_link_guest_name';
  static const _prefDeviceId = 'ghost_link_device_id_v1';
  static const _prefDeviceName = 'ghost_link_device_name_v1';
  static const _prefAllowDirectInput = 'ghost_link_allow_direct_input_v1';
  static const _secureAuthTokenKey = 'ghost_link_auth_token_v1';
  static const _secureAccessKeyKey = 'ghost_link_access_key_v1';

  final LinkApiClient _api;
  final FlutterSecureStorage _secureStorage;
  final RemoteTypeCallback onRemoteTypeKeystrokes;
  final RemoteAbortCallback onRemoteAbort;
  final DongleStatusCallback readDongleStatus;
  final RemoteTypeTextCallback? onRemoteTypeText;
  final RemoteConsumerKeyCallback? onRemoteConsumerKey;
  final RemoteMouseReportCallback? onRemoteMouseReport;
  final DirectInputStatusCallback? readDirectInputStatus;

  LinkIdentity? _identity;
  LinkIdentity? get identity => _identity;

  String _serverUrl = defaultServerUrl;
  String get serverUrl => _serverUrl;

  String _guestDisplayName = 'GHOST Guest';
  String get guestDisplayName => _guestDisplayName;

  String _accessKey = '';
  String get accessKey => _accessKey;
  bool get hasAccessKey => _effectiveAccessKey.isNotEmpty;

  bool get isUsingDefaultPublicServer {
    final host = Uri.tryParse(_serverUrl)?.host.toLowerCase() ?? '';
    return _defaultPublicHosts.contains(host);
  }

  bool get isUsingBuiltInDefaultKey =>
      _accessKey.isEmpty && isUsingDefaultPublicServer;

  static String _decodeBuiltInPublicKey() {
    return String.fromCharCodes(
      _builtInPublicKeyObf.map((b) => b ^ 0x5A),
    );
  }

  String get _effectiveAccessKey {
    if (_accessKey.isNotEmpty) return _accessKey;
    if (isUsingDefaultPublicServer) return _decodeBuiltInPublicKey();
    return '';
  }

  String? _authToken;
  LinkUser? _currentUser;
  LinkUser? get currentUser => _currentUser;
  bool get isSignedIn => _authToken != null && _currentUser != null;

  LinkHealthInfo? _healthInfo;
  LinkHealthInfo? get healthInfo => _healthInfo;

  List<LinkFriend> _friends = const [];
  List<LinkFriend> get friends => _friends;

  List<LinkFriendRequest> _incomingRequests = const [];
  List<LinkFriendRequest> get incomingRequests => _incomingRequests;

  List<LinkFriendRequest> _outgoingRequests = const [];
  List<LinkFriendRequest> get outgoingRequests => _outgoingRequests;

  String _deviceId = '';
  String get deviceId => _deviceId;

  String _deviceName = 'Android Phone';
  String get deviceName => _deviceName;

  bool _allowDirectInput = true;
  bool get allowDirectInput => _allowDirectInput;

  bool _directInputAccessibilityReady = false;
  bool get directInputAccessibilityReady => _directInputAccessibilityReady;

  bool get isDirectInputReady {
    final cb = readDirectInputStatus;
    if (cb != null) {
      return cb().ready;
    }
    return _allowDirectInput && _directInputAccessibilityReady;
  }

  List<LinkDevice> _myDevices = const [];
  List<LinkDevice> get myDevices => _myDevices;
  List<LinkDevice> get otherDevices =>
      _myDevices.where((d) => d.id != _deviceId).toList(growable: false);

  String? _pendingVerificationEmail;
  String? get pendingVerificationEmail => _pendingVerificationEmail;

  final Map<String, LinkIncomingInvite> _pendingInvitesByHostId = {};
  final Set<String> _notifiedInviteIds = {};
  final Set<String> _notifiedRequestIds = {};
  List<LinkIncomingInvite> get pendingInvites =>
      _pendingInvitesByHostId.values.toList(growable: false);
  LinkIncomingInvite? pendingInviteFrom(String hostUserId) =>
      _pendingInvitesByHostId[hostUserId];

  WebSocket? _inboxWs;
  bool get isInboxConnected => _inboxWs != null;
  StreamSubscription<dynamic>? _inboxSub;
  Timer? _inboxReconnectTimer;
  Completer<bool>? _inboxPongWaiter;
  bool _inboxConnecting = false;
  bool _appInForeground = true;
  bool _syncInFlight = false;
  DateTime? _pausedAt;
  DateTime? _lastSyncAt;
  DateTime? _lastNetworkEventAt;
  bool _disposed = false;

  // Active E2EE session state (either Host or Client)
  LinkConnectionPhase _phase = LinkConnectionPhase.idle;
  LinkConnectionPhase get phase => _phase;

  LinkRole? _activeRole;
  LinkRole? get activeRole => _activeRole;

  String? _activeSessionId;
  String? get activeSessionId => _activeSessionId;
  String? _activeSessionToken;
  String? _activePeerName;
  String? get activePeerName => _activePeerName;
  String? _activeExpectedPeerPubKey;
  bool _activeSessionApproved = false;
  bool get activeSessionApproved => _activeSessionApproved;
  bool _activeIsGuest = false;
  bool get activeIsGuest => _activeIsGuest;
  bool _activeIsOwnDevice = false;
  bool get activeIsOwnDevice => _activeIsOwnDevice;
  String? _activeTargetDeviceId;
  String? get activeTargetDeviceId => _activeTargetDeviceId;
  Completer<void>? _sessionReadyCompleter;
  Completer<LinkCapabilities>? _capabilitiesWaiter;

  LinkRoomCreated? _activeRoom;
  LinkRoomCreated? get activeRoom => _activeRoom;

  LinkE2eeSession? _e2ee;
  String? get sessionSas => _e2ee?.sessionSas;
  bool get isSessionE2eeReady => _e2ee?.isReady ?? false;

  LinkCapabilities? _remoteCapabilities;
  LinkCapabilities? get remoteCapabilities => _remoteCapabilities;

  int _blindPacketsTyped = 0;
  int get blindPacketsTyped => _blindPacketsTyped;

  String? _lastError;
  String? get lastError => _lastError;

  String? _updateRequiredMessage;
  String? get updateRequiredMessage => _updateRequiredMessage;

  String? _requiredAppVersion;
  String? get requiredAppVersion => _requiredAppVersion;

  void setAppVersion(String version) {
    final trimmed = version.trim();
    if (trimmed.isNotEmpty) {
      _api.appVersion = trimmed;
    }
  }

  bool _busy = false;
  bool get busy => _busy;

  bool _hostFgsActive = false;
  bool _hostNotifPermRequested = false;
  String _lastHostFgsTitle = '';
  String _lastHostFgsBody = '';

  WebSocket? _sessionWs;
  StreamSubscription<dynamic>? _sessionSub;
  Timer? _hostAutoExpireTimer;

  Completer<({String status, LinkSessionInfo? updated})>? _pendingFriendApproval;
  final Map<int, Completer<({int status, String detail})>> _pendingAcks = {};

  final StreamController<LinkIncomingSessionRequest> _incomingSessionRequests =
      StreamController<LinkIncomingSessionRequest>.broadcast();
  Stream<LinkIncomingSessionRequest> get onIncomingRequest =>
      _incomingSessionRequests.stream;

  final StreamController<LinkIncomingInvite> _incomingInvites =
      StreamController<LinkIncomingInvite>.broadcast();
  Stream<LinkIncomingInvite> get onIncomingInvite => _incomingInvites.stream;

  final StreamController<String> _statusEvents =
      StreamController<String>.broadcast();
  Stream<String> get onStatusEvent => _statusEvents.stream;

  bool get isHostingLive =>
      _activeRole == LinkRole.host && _phase != LinkConnectionPhase.idle;

  String? get activeDeepLinkString {
    final room = _activeRoom;
    final id = _identity;
    if (room == null || id == null) return null;
    return LinkDeepLink(
      code: room.roomCode,
      serverUrl: _serverUrl,
      hostPublicKey: id.publicKeyBase64,
    ).toUri().toString();
  }

  static String _currentPlatform() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isWindows) return 'windows';
    return 'linux';
  }

  Future<void> init() async {
    _identity = await LinkIdentity.loadOrCreate(secureStorage: _secureStorage);
    LinkForegroundBridge.instance.onDisconnectRequested = () {
      unawaited(disconnectActiveSession());
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedUrl = prefs.getString(_prefServerUrl)?.trim();
      _serverUrl =
          (savedUrl != null && savedUrl.isNotEmpty) ? savedUrl : defaultServerUrl;
      _guestDisplayName = prefs.getString(_prefGuestName) ?? 'GHOST Guest';
      var savedDeviceId = prefs.getString(_prefDeviceId)?.trim() ?? '';
      if (savedDeviceId.isEmpty) {
        savedDeviceId = _uuid.v4();
        await prefs.setString(_prefDeviceId, savedDeviceId);
      }
      _deviceId = savedDeviceId;

      var savedDeviceName = prefs.getString(_prefDeviceName)?.trim() ?? '';
      if (savedDeviceName.isEmpty) {
        final model = await LocalInputBridge.instance.getDeviceModel();
        savedDeviceName = model ??
            (Platform.isAndroid ? 'Android Phone' : Platform.localHostname);
        await prefs.setString(_prefDeviceName, savedDeviceName);
      }
      _deviceName = savedDeviceName;
      _allowDirectInput = prefs.getBool(_prefAllowDirectInput) ?? true;
    } catch (_) {
      _serverUrl = defaultServerUrl;
      if (_deviceId.isEmpty) _deviceId = _uuid.v4();
    }

    await refreshDirectInputStatus(notify: false);

    try {
      final savedKey = await _secureStorage.read(key: _secureAccessKeyKey);
      _accessKey = savedKey?.trim() ?? '';
      final tok = await _secureStorage.read(key: _secureAuthTokenKey);
      if (tok != null && tok.trim().isNotEmpty && _serverUrl.isNotEmpty) {
        _authToken = tok.trim();
        await _restoreAccountSilently();
      }
    } catch (_) {}

    notifyListeners();
  }

  Future<void> refreshDirectInputStatus({bool notify = true}) async {
    final ready = await LocalInputBridge.instance.isAccessibilityEnabled();
    final changed = ready != _directInputAccessibilityReady;
    _directInputAccessibilityReady = ready;
    if (changed) {
      sendPresenceUpdate();
      if (_activeRole == LinkRole.host &&
          _phase == LinkConnectionPhase.connected &&
          (_e2ee?.isReady ?? false)) {
        unawaited(_sendCapabilitiesFrame());
      }
      if (notify && !_disposed) {
        notifyListeners();
      }
    }
  }

  bool _handleApiError(Object error) {
    if (error is LinkApiException &&
        (error.statusCode == 426 || error.code == 'APP_UPDATE_REQUIRED')) {
      _updateRequiredMessage = error.message;
      _requiredAppVersion = error.requiredVersion;
      _inboxReconnectTimer?.cancel();
      _inboxReconnectTimer = null;
      unawaited(_closeInboxWs());
      notifyListeners();
      return true;
    }
    return false;
  }

  void _clearUpdateRequired() {
    if (_updateRequiredMessage != null || _requiredAppVersion != null) {
      _updateRequiredMessage = null;
      _requiredAppVersion = null;
    }
  }

  Future<void> _restoreAccountSilently() async {
    final tok = _authToken;
    if (tok == null || _serverUrl.isEmpty) return;
    try {
      _currentUser = await _api.me(_serverUrl, tok);
      await _registerCurrentDevice();
      await Future.wait([
        refreshFriends(),
        refreshMyDevices().catchError((_) {}),
      ]);
      unawaited(_connectInboxWs());
    } on LinkApiException catch (e) {
      if (_handleApiError(e)) return;
      if (e.statusCode == 401) {
        _authToken = null;
        _currentUser = null;
        try {
          await _secureStorage.delete(key: _secureAuthTokenKey);
        } catch (_) {}
      } else {
        _scheduleInboxReconnect();
      }
    } catch (_) {
      _scheduleInboxReconnect();
    }
  }

  Future<void> setServerUrl(String url) async {
    final normRaw = LinkApiClient.normalizeBaseUrl(url);
    final norm = normRaw.isEmpty ? defaultServerUrl : normRaw;
    if (norm == _serverUrl) return;
    _serverUrl = norm;
    _healthInfo = null;
    _lastError = null;
    _clearUpdateRequired();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefServerUrl, norm);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setGuestDisplayName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _guestDisplayName = trimmed;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefGuestName, trimmed);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> setAccessKey(String key) async {
    final trimmed = key.trim();
    if (trimmed == _accessKey) return;
    _accessKey = trimmed;
    try {
      if (trimmed.isEmpty) {
        await _secureStorage.delete(key: _secureAccessKeyKey);
      } else {
        await _secureStorage.write(key: _secureAccessKeyKey, value: trimmed);
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<LinkHealthInfo> testConnection([String? overrideUrl]) async {
    final target = LinkApiClient.normalizeBaseUrl(overrideUrl ?? _serverUrl);
    _lastError = null;
    final info = await _api.health(target);
    _healthInfo = info;
    if (overrideUrl != null && target != _serverUrl) {
      await setServerUrl(target);
    } else {
      notifyListeners();
    }
    return info;
  }

  Future<void> _completeSignedIn({
    required String token,
    required LinkUser user,
  }) async {
    _clearUpdateRequired();
    _pendingVerificationEmail = null;
    _authToken = token;
    _currentUser = user;
    await _secureStorage.write(key: _secureAuthTokenKey, value: token);
    await _registerCurrentDevice();
    await Future.wait([
      refreshFriends(),
      refreshMyDevices().catchError((_) {}),
    ]);
    unawaited(_connectInboxWs());
  }

  Future<void> _registerCurrentDevice() async {
    final tok = _authToken;
    final id = _identity;
    if (tok == null || id == null || _serverUrl.isEmpty || _deviceId.isEmpty) {
      return;
    }
    try {
      await _api.registerDevice(
        _serverUrl,
        tok,
        deviceId: _deviceId,
        name: _deviceName,
        platform: _currentPlatform(),
        publicKey: id.publicKeyBase64,
        allowDirectInput: _allowDirectInput,
      );
    } on LinkApiException catch (e) {
      _handleApiError(e);
    } catch (_) {}
  }

  Future<void> refreshMyDevices() async {
    final tok = _authToken;
    if (tok == null || _serverUrl.isEmpty) return;
    try {
      _myDevices = await _api.listDevices(_serverUrl, tok);
      notifyListeners();
    } catch (e) {
      _handleApiError(e);
      rethrow;
    }
  }

  Future<void> setAllowDirectInput(bool enabled) async {
    _allowDirectInput = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefAllowDirectInput, enabled);
    } catch (_) {}
    sendPresenceUpdate();
    if (_activeRole == LinkRole.host &&
        _phase == LinkConnectionPhase.connected &&
        (_e2ee?.isReady ?? false)) {
      unawaited(_sendCapabilitiesFrame());
    }
    final tok = _authToken;
    if (tok != null && _deviceId.isNotEmpty) {
      unawaited(
        _api
            .updateDevice(
              _serverUrl,
              tok,
              _deviceId,
              allowDirectInput: enabled,
            )
            .then((_) => refreshMyDevices())
            .catchError((_) {}),
      );
    }
    notifyListeners();
  }

  Future<void> renameDevice(String targetDeviceId, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return;
    if (targetDeviceId == _deviceId) {
      _deviceName = trimmed;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_prefDeviceName, trimmed);
      } catch (_) {}
      notifyListeners();
    }
    final tok = _authToken;
    if (tok == null) return;
    await _api.updateDevice(_serverUrl, tok, targetDeviceId, name: trimmed);
    await refreshMyDevices();
  }

  Future<void> removeDevice(String targetDeviceId) async {
    final tok = _authToken;
    if (tok == null) return;
    await _api.deleteDevice(_serverUrl, tok, targetDeviceId);
    await refreshMyDevices();
  }

  Future<void> register({
    required String name,
    required String email,
    required String password,
  }) async {
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );
    _setBusy(true);
    try {
      final res = await _api.register(
        _serverUrl,
        name: name.trim(),
        email: email.trim(),
        password: password,
        publicKey: id.publicKeyBase64,
        accessKey: _effectiveAccessKey,
      );
      _clearUpdateRequired();
      if (res.verificationRequired) {
        _pendingVerificationEmail = res.email;
        _statusEvents.add('Verification code sent to ${res.email}');
        notifyListeners();
        return;
      }
      if (res.token != null && res.user != null) {
        await _completeSignedIn(token: res.token!, user: res.user!);
      }
    } catch (e) {
      _handleApiError(e);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> login({
    required String email,
    required String password,
  }) async {
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );
    _setBusy(true);
    try {
      final res = await _api.login(
        _serverUrl,
        email: email.trim(),
        password: password,
        publicKey: id.publicKeyBase64,
      );
      await _completeSignedIn(token: res.token, user: res.user);
    } on LinkApiException catch (e) {
      _handleApiError(e);
      if (e.code == 'EMAIL_NOT_VERIFIED') {
        _pendingVerificationEmail = email.trim();
        notifyListeners();
      }
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> verifyEmailCode(String code) async {
    final email = _pendingVerificationEmail;
    if (email == null || email.isEmpty) {
      throw StateError('No pending email verification');
    }
    _setBusy(true);
    try {
      final res = await _api.verifyEmail(
        _serverUrl,
        email: email,
        code: code.trim(),
      );
      await _completeSignedIn(token: res.token, user: res.user);
    } catch (e) {
      _handleApiError(e);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> resendVerificationCode() async {
    final email = _pendingVerificationEmail;
    if (email == null || email.isEmpty) {
      throw StateError('No pending email verification');
    }
    _setBusy(true);
    try {
      await _api.resendVerificationCode(_serverUrl, email: email);
      _statusEvents.add('New verification code sent to $email');
    } catch (e) {
      _handleApiError(e);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  void clearPendingVerification() {
    _pendingVerificationEmail = null;
    notifyListeners();
  }

  Future<void> logout() async {
    final tok = _authToken;
    _pendingVerificationEmail = null;
    _clearUpdateRequired();
    _pausedAt = null;
    _lastSyncAt = null;
    _lastNetworkEventAt = null;
    _pendingInvitesByHostId.clear();
    _notifiedInviteIds.clear();
    _notifiedRequestIds.clear();
    await _closeInboxWs();
    await disconnectActiveSession();
    _authToken = null;
    _currentUser = null;
    _friends = const [];
    _incomingRequests = const [];
    _outgoingRequests = const [];
    _myDevices = const [];
    try {
      await _secureStorage.delete(key: _secureAuthTokenKey);
    } catch (_) {}
    if (tok != null && _serverUrl.isNotEmpty) {
      unawaited(_api.logout(_serverUrl, tok).catchError((_) {}));
    }
    notifyListeners();
  }

  Future<void> refreshFriends() async {
    final tok = _authToken;
    if (tok == null || _serverUrl.isEmpty) return;
    late final ({
      List<LinkFriend> friends,
      List<LinkFriendRequest> incoming,
      List<LinkFriendRequest> outgoing,
      List<LinkIncomingInvite> pendingInvites,
      List<LinkIncomingSessionRequest> pendingSessionRequests,
    }) res;
    try {
      res = await _api.listFriends(_serverUrl, tok);
    } catch (e) {
      _handleApiError(e);
      rethrow;
    }
    _clearUpdateRequired();
    _lastSyncAt = DateTime.now();
    _friends = res.friends;
    _incomingRequests = res.incoming;
    _outgoingRequests = res.outgoing;

    final freshInvites = <String, LinkIncomingInvite>{};
    for (final inv in res.pendingInvites) {
      if (inv.sessionId == _activeSessionId) continue;
      freshInvites.putIfAbsent(inv.hostUserId, () => inv);
    }
    _pendingInvitesByHostId
      ..clear()
      ..addAll(freshInvites);

    for (final inv in freshInvites.values) {
      if (_notifiedInviteIds.add(inv.sessionId)) {
        _incomingInvites.add(inv);
      }
    }
    for (final req in res.pendingSessionRequests) {
      if (req.sessionId == _activeSessionId) continue;
      if (_notifiedRequestIds.add(req.sessionId)) {
        _incomingSessionRequests.add(req);
      }
    }

    notifyListeners();
  }

  Future<String> sendFriendRequest(String email) async {
    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    final res = await _api.sendFriendRequest(_serverUrl, tok, email.trim());
    await refreshFriends();
    return res.status;
  }

  Future<void> acceptFriendRequest(String friendshipId) async {
    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    await _api.acceptFriendRequest(_serverUrl, tok, friendshipId);
    await refreshFriends();
  }

  Future<void> removeFriend(String friendshipId) async {
    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    await _api.deleteFriend(_serverUrl, tok, friendshipId);
    await refreshFriends();
  }

  Future<void> setFriendAlwaysAllow(String friendshipId, bool alwaysAllow) async {
    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    await _api.updateFriendPermissions(
      _serverUrl,
      tok,
      friendshipId,
      alwaysAllow: alwaysAllow,
      scopes: const ['type'],
    );
    await refreshFriends();
  }

  void sendPresenceUpdate() {
    final ws = _inboxWs;
    if (ws == null) return;
    final st = readDongleStatus();
    final effectiveHosting = st.hasDongle;
    try {
      ws.add(jsonEncode({
        't': 'presence',
        'hosting': effectiveHosting,
        if (effectiveHosting) 'dongleName': st.dongleName,
        'directInputReady': isDirectInputReady,
      }));
    } catch (_) {}
  }

  /// Notifies remote client (if currently hosting) when dongle BLE/USB status changes.
  void notifyLocalDongleChanged() {
    sendPresenceUpdate();
    if (_activeRole == LinkRole.host &&
        _phase == LinkConnectionPhase.connected &&
        (_e2ee?.isReady ?? false)) {
      unawaited(_sendCapabilitiesFrame());
    }
  }

  Future<void> _connectInboxWs({bool syncAfterConnect = false}) async {
    final tok = _authToken;
    if (_disposed ||
        !_appInForeground ||
        _updateRequiredMessage != null ||
        tok == null ||
        _serverUrl.isEmpty ||
        _inboxConnecting) {
      return;
    }
    if (_inboxWs != null) return;
    _inboxConnecting = true;
    try {
      final ws = await _api.connectInboxWs(
        _serverUrl,
        tok,
        deviceId: _deviceId.isNotEmpty ? _deviceId : null,
      );
      if (_disposed || _authToken != tok) {
        unawaited(ws.close());
        return;
      }
      _inboxWs = ws;
      _inboxSub = ws.listen(
        _onInboxMessage,
        onDone: _handleInboxClosed,
        onError: (_) => _handleInboxClosed(),
      );
      sendPresenceUpdate();
      if (syncAfterConnect) {
        unawaited(refreshFriends().catchError((_) {}));
        unawaited(refreshMyDevices().catchError((_) {}));
      }
      notifyListeners();
    } catch (_) {
      _scheduleInboxReconnect();
    } finally {
      _inboxConnecting = false;
    }
  }

  void _completeInboxPong(bool alive) {
    final waiter = _inboxPongWaiter;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete(alive);
    }
    _inboxPongWaiter = null;
  }

  void _handleInboxClosed() {
    _completeInboxPong(false);
    _inboxSub?.cancel();
    _inboxSub = null;
    _inboxWs = null;
    if (!_disposed) {
      notifyListeners();
    }
    if (!_disposed && _authToken != null) {
      _scheduleInboxReconnect();
    }
  }

  void _scheduleInboxReconnect() {
    _inboxReconnectTimer?.cancel();
    if (_disposed ||
        _authToken == null ||
        !_appInForeground ||
        _updateRequiredMessage != null) {
      return;
    }
    _inboxReconnectTimer = Timer(const Duration(seconds: 6), () {
      if (_currentUser == null) {
        unawaited(syncNow());
      } else {
        unawaited(_connectInboxWs(syncAfterConnect: true));
      }
    });
  }

  Future<bool> _pingInboxWs({
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final ws = _inboxWs;
    if (ws == null) return false;
    final waiter = Completer<bool>();
    _inboxPongWaiter = waiter;
    try {
      ws.add(jsonEncode({'t': 'ping'}));
      return await waiter.future.timeout(timeout, onTimeout: () => false);
    } catch (_) {
      return false;
    } finally {
      if (identical(_inboxPongWaiter, waiter)) {
        _inboxPongWaiter = null;
      }
    }
  }

  Future<void> syncNow({
    bool checkInboxHealth = false,
    Duration minInterval = Duration.zero,
  }) async {
    if (_disposed ||
        _syncInFlight ||
        _authToken == null ||
        _serverUrl.isEmpty) {
      return;
    }
    _syncInFlight = true;
    try {
      if (_currentUser == null) {
        await _restoreAccountSilently();
        return;
      }

      var wsReconnected = false;
      if (_inboxWs == null) {
        await _connectInboxWs();
        wsReconnected = _inboxWs != null;
      } else if (checkInboxHealth) {
        final alive = await _pingInboxWs();
        if (!alive) {
          await _closeInboxWs();
          await _connectInboxWs();
          wsReconnected = _inboxWs != null;
        }
      }

      final shouldRefresh = wsReconnected ||
          _lastSyncAt == null ||
          DateTime.now().difference(_lastSyncAt!) >= minInterval;
      if (shouldRefresh) {
        await Future.wait([
          refreshFriends().catchError((_) {}),
          refreshMyDevices().catchError((_) {}),
        ]);
      }
    } finally {
      _syncInFlight = false;
    }
  }

  void onAppPaused() {
    _appInForeground = false;
    _pausedAt = DateTime.now();
    _inboxReconnectTimer?.cancel();
    _inboxReconnectTimer = null;
  }

  Future<void> onAppResumed() async {
    _appInForeground = true;
    unawaited(refreshDirectInputStatus());
    final awayFor =
        _pausedAt == null ? Duration.zero : DateTime.now().difference(_pausedAt!);
    _pausedAt = null;
    if (_inboxWs != null && awayFor < const Duration(seconds: 4)) {
      return;
    }
    await syncNow(
      checkInboxHealth: true,
      minInterval: const Duration(seconds: 10),
    );
  }

  Future<void> onNetworkAvailable() async {
    if (!_appInForeground || _authToken == null) return;
    final now = DateTime.now();
    if (_lastNetworkEventAt != null &&
        now.difference(_lastNetworkEventAt!) < const Duration(seconds: 3)) {
      return;
    }
    _lastNetworkEventAt = now;
    if (_inboxWs != null &&
        _lastSyncAt != null &&
        now.difference(_lastSyncAt!) < const Duration(seconds: 5)) {
      return;
    }
    await syncNow(
      checkInboxHealth: true,
      minInterval: const Duration(seconds: 5),
    );
  }

  Future<void> _closeInboxWs() async {
    _completeInboxPong(false);
    _inboxReconnectTimer?.cancel();
    _inboxReconnectTimer = null;
    await _inboxSub?.cancel();
    _inboxSub = null;
    try {
      await _inboxWs?.close();
    } catch (_) {}
    _inboxWs = null;
  }

  void _onInboxMessage(dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final t = msg['t'] as String?;
    switch (t) {
      case 'pong':
        _completeInboxPong(true);
        break;
      case 'friend_update':
        unawaited(refreshFriends().catchError((_) {}));
        break;
      case 'devices_changed':
        unawaited(refreshMyDevices().catchError((_) {}));
        break;
      case 'device_presence_update':
        final devId = (msg['deviceId'] as String?) ?? '';
        if (devId.isEmpty) break;
        final online = msg['online'] == true;
        final hosting = msg['hosting'] == true;
        final dongleName = msg['dongleName'] as String?;
        final directReady = msg['directInputReady'] == true;
        var changed = false;
        _myDevices = [
          for (final d in _myDevices)
            if (d.id == devId)
              (() {
                changed = true;
                return d.copyWith(
                  online: online,
                  hosting: hosting,
                  dongleName: hosting ? dongleName : null,
                  clearDongleName: !hosting,
                  directInputReady: directReady,
                );
              })()
            else
              d,
        ];
        if (changed) {
          notifyListeners();
        }
        break;
      case 'device_session_incoming':
        final incoming = LinkIncomingDeviceSession.fromJson(msg);
        if (incoming.sessionId.isEmpty || incoming.hostToken.isEmpty) break;
        if (incoming.targetDeviceId.isNotEmpty &&
            incoming.targetDeviceId != _deviceId) {
          break;
        }
        unawaited(_acceptAndHostOwnDeviceSession(incoming));
        break;
      case 'presence_update':
        final uid = (msg['userId'] as String?) ?? '';
        if (uid.isEmpty) break;
        final online = msg['online'] == true;
        final hosting = msg['hosting'] == true;
        final dongleName = msg['hostingDongleName'] as String?;
        var changed = false;
        _friends = [
          for (final f in _friends)
            if (f.userId == uid)
              (() {
                changed = true;
                return f.copyWith(
                  online: online,
                  hosting: hosting,
                  hostingDongleName: hosting ? dongleName : null,
                  clearDongleName: !hosting,
                );
              })()
            else
              f,
        ];
        if (changed) {
          notifyListeners();
        }
        break;
      case 'session_invite':
        final invite = LinkIncomingInvite.fromJson(msg);
        if (invite.sessionId.isNotEmpty && invite.hostUserId.isNotEmpty) {
          _pendingInvitesByHostId[invite.hostUserId] = invite;
          if (_notifiedInviteIds.add(invite.sessionId)) {
            _incomingInvites.add(invite);
          }
          notifyListeners();
        }
        break;
      case 'session_request':
        final sid = (msg['sessionId'] as String?) ?? '';
        final peerName = (msg['clientName'] as String?) ?? 'Friend';
        final peerEmail = msg['clientEmail'] as String?;
        final peerPk = (msg['clientPublicKey'] as String?) ?? '';
        final scopes = (msg['scopes'] as List<dynamic>? ?? const ['type'])
            .map((e) => e.toString())
            .toList();
        if (sid.isNotEmpty && _notifiedRequestIds.add(sid)) {
          _incomingSessionRequests.add(
            LinkIncomingSessionRequest(
              sessionId: sid,
              peerName: peerName,
              peerEmail: peerEmail,
              peerPublicKey: peerPk,
              scopes: scopes,
              isGuest: false,
            ),
          );
        }
        break;
      case 'session_auto_approved':
        final sid = (msg['sessionId'] as String?) ?? '';
        final peerName = (msg['clientName'] as String?) ?? 'Trusted Friend';
        final peerPk = (msg['clientPublicKey'] as String?) ?? '';
        if (sid.isNotEmpty && readDongleStatus().hasDongle) {
          unawaited(_acceptAndHostFriendSession(
            sessionId: sid,
            peerName: peerName,
            expectedPeerPubKey: peerPk,
            autoApproved: true,
          ));
        }
        break;
      case 'session_approved':
        final sid = (msg['sessionId'] as String?) ?? '';
        if (_activeSessionId == sid &&
            _pendingFriendApproval != null &&
            !_pendingFriendApproval!.isCompleted) {
          _pendingFriendApproval!.complete((status: 'approved', updated: null));
        }
        break;
      case 'session_denied':
        final sid = (msg['sessionId'] as String?) ?? '';
        if (_activeSessionId == sid &&
            _pendingFriendApproval != null &&
            !_pendingFriendApproval!.isCompleted) {
          _pendingFriendApproval!.complete((status: 'denied', updated: null));
        }
        break;
      case 'session_revoked':
        final sid = (msg['sessionId'] as String?) ?? '';
        final beforeInvites = _pendingInvitesByHostId.length;
        _pendingInvitesByHostId.removeWhere((_, inv) => inv.sessionId == sid);
        if (_pendingInvitesByHostId.length != beforeInvites) {
          notifyListeners();
        }
        if (_activeSessionId == sid) {
          _statusEvents.add('Remote session revoked by peer');
          unawaited(_teardownActiveSession(notifyServer: false));
        }
        break;
    }
  }

  /// Host responds to a pending Friend or Guest approval request.
  Future<void> respondToIncomingRequest(
    LinkIncomingSessionRequest req, {
    required bool approve,
  }) async {
    if (req.isGuest) {
      if (_activeSessionId != req.sessionId || _activeRole != LinkRole.host) {
        return;
      }
      if (!approve) {
        await disconnectActiveSession();
        return;
      }
      _activeSessionApproved = true;
      _phase = LinkConnectionPhase.connected;
      notifyListeners();
      await _sendCapabilitiesFrame();
      return;
    }

    final tok = _authToken;
    if (tok == null) return;
    await _api.respondSession(_serverUrl, tok, req.sessionId, approve: approve);
    if (approve) {
      await _acceptAndHostFriendSession(
        sessionId: req.sessionId,
        peerName: req.peerName,
        expectedPeerPubKey: req.peerPublicKey,
        autoApproved: false,
      );
    }
  }

  Future<void> _acceptAndHostFriendSession({
    required String sessionId,
    required String peerName,
    required String expectedPeerPubKey,
    required bool autoApproved,
  }) async {
    final tok = _authToken;
    if (tok == null) return;
    await _teardownActiveSession(notifyServer: true);
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );
    _activeRole = LinkRole.host;
    _activeSessionId = sessionId;
    _activeSessionToken = tok;
    _activePeerName = peerName;
    _activeExpectedPeerPubKey = expectedPeerPubKey;
    _activeSessionApproved = true;
    _activeIsGuest = false;
    _blindPacketsTyped = 0;
    _phase = LinkConnectionPhase.handshaking;
    _e2ee = await LinkE2eeSession.create(
      sessionId: sessionId,
      role: LinkRole.host,
      identity: id,
    );
    notifyListeners();

    await _connectSessionWs(sessionId: sessionId, token: tok, role: 'host');
    _statusEvents.add(
      autoApproved
          ? 'Trusted friend $peerName connected automatically'
          : 'Connected with $peerName',
    );
  }

  Future<void> _acceptAndHostOwnDeviceSession(
    LinkIncomingDeviceSession incoming,
  ) async {
    if (_disposed) return;
    if (incoming.sourcePublicKey.isEmpty) return;

    var trusted = _myDevices.any((d) => d.publicKey == incoming.sourcePublicKey);
    if (!trusted) {
      try {
        await refreshMyDevices();
      } catch (_) {}
      trusted = _myDevices.any((d) => d.publicKey == incoming.sourcePublicKey);
    }
    if (!trusted) {
      _statusEvents.add('Rejected untrusted device session request');
      return;
    }

    await _teardownActiveSession(notifyServer: true);
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );
    _activeRole = LinkRole.host;
    _activeSessionId = incoming.sessionId;
    _activeSessionToken = incoming.hostToken;
    _activePeerName = incoming.sourceName;
    _activeExpectedPeerPubKey = incoming.sourcePublicKey;
    _activeSessionApproved = true;
    _activeIsGuest = false;
    _activeIsOwnDevice = true;
    _activeTargetDeviceId = incoming.sourceDeviceId;
    _blindPacketsTyped = 0;
    _phase = LinkConnectionPhase.handshaking;
    _e2ee = await LinkE2eeSession.create(
      sessionId: incoming.sessionId,
      role: LinkRole.host,
      identity: id,
    );
    notifyListeners();

    await _connectSessionWs(
      sessionId: incoming.sessionId,
      token: incoming.hostToken,
      role: 'host',
    );
    _statusEvents.add('Connected with your device ${incoming.sourceName}');
  }

  /// Host explicitly invites a specific friend to type on the local dongle.
  Future<void> inviteFriend(LinkFriend friend) async {
    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    final st = readDongleStatus();
    if (!st.hasDongle) {
      throw StateError('Connect a GHOST Dongle first');
    }
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );

    _setBusy(true);
    try {
      await _teardownActiveSession(notifyServer: true);
      await _connectInboxWs();

      final sess = await _api.inviteFriendSession(
        _serverUrl,
        tok,
        clientUserId: friend.userId,
        dongleName: st.dongleName,
        scopes: const ['type'],
      );

      _activeRole = LinkRole.host;
      _activeSessionId = sess.sessionId;
      _activeSessionToken = sess.token;
      _activePeerName = friend.name;
      _activeExpectedPeerPubKey = friend.publicKey;
      _activeSessionApproved = true;
      _activeIsGuest = false;
      _blindPacketsTyped = 0;
      _phase = LinkConnectionPhase.waitingPeer;
      _e2ee = await LinkE2eeSession.create(
        sessionId: sess.sessionId,
        role: LinkRole.host,
        identity: id,
      );

      _hostAutoExpireTimer?.cancel();
      _hostAutoExpireTimer = Timer(const Duration(minutes: 15), () {
        if (_activeSessionId == sess.sessionId) {
          _statusEvents.add('Invite to ${friend.name} expired');
          unawaited(_teardownActiveSession(notifyServer: false));
        }
      });

      await _connectSessionWs(
        sessionId: sess.sessionId,
        token: sess.token,
        role: 'host',
      );
      _statusEvents.add('Invite sent to ${friend.name}');
      notifyListeners();
    } catch (e) {
      _handleApiError(e);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Client accepts an incoming direct invite from a friend.
  Future<void> acceptIncomingInvite(LinkIncomingInvite invite) async {
    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    _pendingInvitesByHostId.remove(invite.hostUserId);
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );

    _setBusy(true);
    try {
      await _teardownActiveSession(notifyServer: true);
      await _connectInboxWs();

      _activeRole = LinkRole.client;
      _activeSessionId = invite.sessionId;
      _activeSessionToken = tok;
      _activePeerName = invite.hostName;
      _activeExpectedPeerPubKey = invite.hostPublicKey;
      _activeSessionApproved = true;
      _activeIsGuest = false;
      _remoteCapabilities = null;
      _phase = LinkConnectionPhase.handshaking;
      _e2ee = await LinkE2eeSession.create(
        sessionId: invite.sessionId,
        role: LinkRole.client,
        identity: id,
      );
      notifyListeners();

      await _connectSessionWs(
        sessionId: invite.sessionId,
        token: tok,
        role: 'client',
      );
    } finally {
      _setBusy(false);
    }
  }

  Future<void> declineIncomingInvite(LinkIncomingInvite invite) async {
    _pendingInvitesByHostId.remove(invite.hostUserId);
    notifyListeners();
    if (_authToken != null && _serverUrl.isNotEmpty) {
      unawaited(
        _api
            .revokeSession(_serverUrl, invite.sessionId, bearerToken: _authToken)
            .catchError((_) {}),
      );
    }
  }

  /// Creates a one-time Guest Room (no account required!) and waits on Host WS.
  Future<LinkRoomCreated> createGuestRoom({int ttlSeconds = 900}) async {
    final st = readDongleStatus();
    if (!st.hasDongle) {
      throw StateError('Connect a GHOST Dongle first');
    }
    if (_serverUrl.isEmpty) {
      throw StateError('Set a GHOST Relay Server URL first');
    }
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );
    _setBusy(true);
    try {
      await _teardownActiveSession(notifyServer: true);
      final hostName = _currentUser?.name ?? _guestDisplayName;
      final room = await _api.createGuestRoom(
        _serverUrl,
        hostName: hostName,
        hostPublicKey: id.publicKeyBase64,
        ttlSeconds: ttlSeconds,
        accessKey: _effectiveAccessKey,
      );
      _activeRoom = room;
      _activeRole = LinkRole.host;
      _activeSessionId = room.sessionId;
      _activeSessionToken = room.hostToken;
      _activePeerName = null;
      _activeExpectedPeerPubKey = null;
      _activeSessionApproved = false;
      _activeIsGuest = true;
      _blindPacketsTyped = 0;
      _phase = LinkConnectionPhase.waitingPeer;
      _e2ee = await LinkE2eeSession.create(
        sessionId: room.sessionId,
        role: LinkRole.host,
        identity: id,
      );

      _hostAutoExpireTimer?.cancel();
      _hostAutoExpireTimer = Timer(Duration(seconds: ttlSeconds), () {
        if (_activeSessionId == room.sessionId) {
          _statusEvents.add('One-time link room expired');
          unawaited(_teardownActiveSession(notifyServer: false));
        }
      });

      await _connectSessionWs(
        sessionId: room.sessionId,
        token: room.hostToken,
        role: 'host',
      );
      notifyListeners();
      return room;
    } catch (e) {
      _handleApiError(e);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Client joins a one-time Guest Room (no account required!).
  Future<void> joinGuestRoom({
    required String codeOrUri,
    String? guestName,
  }) async {
    final parsed = LinkDeepLink.tryParse(codeOrUri);
    if (parsed == null) {
      throw const FormatException('Invalid room code or ghost://link URI');
    }
    if (parsed.serverUrl != null && parsed.serverUrl!.isNotEmpty) {
      await setServerUrl(parsed.serverUrl!);
    }
    if (_serverUrl.isEmpty) {
      throw StateError('Set a GHOST Relay Server URL first');
    }
    if (guestName != null && guestName.trim().isNotEmpty) {
      await setGuestDisplayName(guestName);
    }
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );

    _setBusy(true);
    try {
      await _teardownActiveSession(notifyServer: true);
      final sess = await _api.joinGuestRoom(
        _serverUrl,
        roomCode: parsed.code,
        guestName: _guestDisplayName,
        guestPublicKey: id.publicKeyBase64,
      );
      _activeRole = LinkRole.client;
      _activeSessionId = sess.sessionId;
      _activeSessionToken = sess.token;
      _activePeerName = sess.peerName;
      _activeExpectedPeerPubKey = parsed.hostPublicKey ?? sess.peerPublicKey;
      _activeSessionApproved = true;
      _activeIsGuest = true;
      _remoteCapabilities = null;
      _phase = LinkConnectionPhase.handshaking;
      _e2ee = await LinkE2eeSession.create(
        sessionId: sess.sessionId,
        role: LinkRole.client,
        identity: id,
      );
      notifyListeners();

      await _connectSessionWs(
        sessionId: sess.sessionId,
        token: sess.token,
        role: 'client',
      );
    } catch (e) {
      _handleApiError(e);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Connects directly to one of the user's own registered devices (PC or phone).
  Future<void> connectToOwnDevice(
    LinkDevice device, {
    Duration waitTimeout = const Duration(seconds: 10),
  }) async {
    if (_activeRole == LinkRole.client &&
        _phase == LinkConnectionPhase.connected &&
        _activeTargetDeviceId == device.id &&
        isSessionE2eeReady) {
      return;
    }

    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );

    _setBusy(true);
    try {
      await _teardownActiveSession(notifyServer: true);
      await _connectInboxWs();

      final sess = await _api.createDeviceSession(
        _serverUrl,
        tok,
        targetDeviceId: device.id,
        sourceDeviceId: _deviceId.isNotEmpty ? _deviceId : null,
        scopes: const ['type', 'text', 'media', 'mouse'],
      );

      final readyCompleter = Completer<void>();
      final capsWaiter = Completer<LinkCapabilities>();
      _sessionReadyCompleter = readyCompleter;
      _capabilitiesWaiter = capsWaiter;

      _activeRole = LinkRole.client;
      _activeSessionId = sess.sessionId;
      _activeSessionToken = sess.clientToken;
      _activePeerName = device.name;
      _activeExpectedPeerPubKey = device.publicKey;
      _activeSessionApproved = true;
      _activeIsGuest = false;
      _activeIsOwnDevice = true;
      _activeTargetDeviceId = device.id;
      _remoteCapabilities = null;
      _phase = LinkConnectionPhase.handshaking;
      _e2ee = await LinkE2eeSession.create(
        sessionId: sess.sessionId,
        role: LinkRole.client,
        identity: id,
      );
      notifyListeners();

      await _connectSessionWs(
        sessionId: sess.sessionId,
        token: sess.clientToken,
        role: 'client',
      );

      await readyCompleter.future.timeout(
        waitTimeout,
        onTimeout: () => throw TimeoutException(
          'Timed out waiting for ${device.name} to respond',
        ),
      );
      if (_remoteCapabilities == null) {
        await capsWaiter.future
            .timeout(const Duration(milliseconds: 1500))
            .catchError((_) => const LinkCapabilities(
                  version: 1,
                  scopes: ['type'],
                  dongleName: '',
                  usbReady: false,
                  defaultLayout: 'us',
                ));
      }
    } catch (e) {
      _handleApiError(e);
      if (_activeTargetDeviceId == device.id &&
          _phase != LinkConnectionPhase.connected) {
        await _teardownActiveSession(notifyServer: true);
      }
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Client connects to a friend's GHOST Dongle.
  Future<void> connectToFriend(LinkFriend friend) async {
    final tok = _authToken;
    if (tok == null) throw StateError('Sign in first');
    final id = _identity ??= await LinkIdentity.loadOrCreate(
      secureStorage: _secureStorage,
    );

    _setBusy(true);
    try {
      await _teardownActiveSession(notifyServer: true);
      await _connectInboxWs();

      final sess = await _api.createFriendSession(
        _serverUrl,
        tok,
        hostUserId: friend.userId,
        scopes: const ['type'],
      );

      _activeRole = LinkRole.client;
      _activeSessionId = sess.sessionId;
      _activeSessionToken = sess.clientToken;
      _activePeerName = friend.name;
      _activeExpectedPeerPubKey = friend.publicKey;
      _activeSessionApproved = sess.autoApproved;
      _activeIsGuest = false;
      _remoteCapabilities = null;
      _e2ee = await LinkE2eeSession.create(
        sessionId: sess.sessionId,
        role: LinkRole.client,
        identity: id,
      );

      if (!sess.autoApproved) {
        _phase = LinkConnectionPhase.awaitingApproval;
        notifyListeners();
        final waiter = Completer<({String status, LinkSessionInfo? updated})>();
        _pendingFriendApproval = waiter;
        final result = await waiter.future.timeout(
          const Duration(seconds: 60),
          onTimeout: () => (status: 'timeout', updated: null),
        );
        _pendingFriendApproval = null;
        if (_activeSessionId != sess.sessionId) {
          throw StateError('Connection cancelled');
        }
        if (result.status != 'approved') {
          await disconnectActiveSession();
          throw StateError(
            result.status == 'denied'
                ? '${friend.name} denied the request'
                : 'Request timed out waiting for ${friend.name}',
          );
        }
      }

      _activeSessionApproved = true;
      _phase = LinkConnectionPhase.handshaking;
      notifyListeners();

      await _connectSessionWs(
        sessionId: sess.sessionId,
        token: sess.clientToken,
        role: 'client',
      );
    } catch (e) {
      _handleApiError(e);
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _connectSessionWs({
    required String sessionId,
    required String token,
    required String role,
  }) async {
    final ws = await _api.connectSessionWs(
      _serverUrl,
      sessionId: sessionId,
      token: token,
      role: role,
    );
    if (_activeSessionId != sessionId) {
      unawaited(ws.close());
      return;
    }
    _sessionWs = ws;
    _sessionSub = ws.listen(
      (raw) => unawaited(_onSessionWsMessage(raw)),
      onDone: () {
        if (_activeSessionId == sessionId) {
          _statusEvents.add('Remote tunnel closed');
          unawaited(_teardownActiveSession(notifyServer: false));
        }
      },
      onError: (_) {
        if (_activeSessionId == sessionId) {
          _statusEvents.add('Remote tunnel disconnected');
          unawaited(_teardownActiveSession(notifyServer: false));
        }
      },
    );

    final hello = await _e2ee!.buildHelloEnvelope();
    ws.add(jsonEncode(hello));
  }

  Future<void> _onSessionWsMessage(dynamic raw) async {
    if (raw is! String) return;
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }

    final t = msg['t'] as String?;
    switch (t) {
      case 'guest_claimed':
        final guestName = (msg['guestName'] as String?) ?? 'Guest';
        final guestPk = (msg['guestPublicKey'] as String?) ?? '';
        _activePeerName = guestName;
        if (guestPk.isNotEmpty) {
          _activeExpectedPeerPubKey = guestPk;
        }
        if (_phase == LinkConnectionPhase.waitingPeer) {
          _phase = LinkConnectionPhase.handshaking;
        }
        notifyListeners();
        break;
      case 'peer_left':
        _statusEvents.add('Peer disconnected from tunnel');
        if (_activeRole == LinkRole.client) {
          await _teardownActiveSession(notifyServer: false);
        }
        break;
      case 'session_revoked':
        _statusEvents.add('Session revoked');
        await _teardownActiveSession(notifyServer: false);
        break;
      case 'e2ee_hello':
        await _handlePeerHello(msg);
        break;
      case 'e2ee_frame':
        await _handleEncryptedFrame(msg);
        break;
    }
  }

  Future<void> _handlePeerHello(Map<String, dynamic> envelope) async {
    final e2ee = _e2ee;
    if (e2ee == null) return;
    try {
      final sas = await e2ee.processPeerHello(
        envelope,
        expectedPeerPublicKey: _activeExpectedPeerPubKey,
      );
      if (_activeRole == LinkRole.host && _activeIsGuest && !_activeSessionApproved) {
        _phase = LinkConnectionPhase.awaitingApproval;
        notifyListeners();
        _incomingSessionRequests.add(
          LinkIncomingSessionRequest(
            sessionId: _activeSessionId ?? '',
            peerName: _activePeerName ?? 'One-Time Guest',
            peerPublicKey: e2ee.peerIdentityPublicKey ?? '',
            scopes: const ['type'],
            isGuest: true,
            sasCode: sas,
          ),
        );
      } else {
        _activeSessionApproved = true;
        _phase = LinkConnectionPhase.connected;
        final ready = _sessionReadyCompleter;
        if (ready != null && !ready.isCompleted) {
          ready.complete();
        }
        _sessionReadyCompleter = null;
        notifyListeners();
        if (_activeRole == LinkRole.host) {
          await _sendCapabilitiesFrame();
        }
      }
    } catch (e) {
      final ready = _sessionReadyCompleter;
      if (ready != null && !ready.isCompleted) {
        ready.completeError(e);
      }
      _sessionReadyCompleter = null;
      _lastError = 'E2EE verification failed: $e';
      _statusEvents.add(_lastError!);
      await disconnectActiveSession();
    }
  }

  Future<void> _sendCapabilitiesFrame() async {
    final e2ee = _e2ee;
    final ws = _sessionWs;
    if (e2ee == null || !e2ee.isReady || ws == null) return;
    final st = readDongleStatus();
    final direct = readDirectInputStatus?.call() ??
        (
          enabled: _allowDirectInput,
          ready: _allowDirectInput && _directInputAccessibilityReady,
          platform: _currentPlatform(),
          supportsText: _allowDirectInput && _directInputAccessibilityReady,
          supportsMedia: _allowDirectInput && Platform.isAndroid,
          supportsMouse: false,
          permissionNote: Platform.isAndroid && !_directInputAccessibilityReady
              ? 'Enable GHOST Direct Input in Android Accessibility settings'
              : null,
        );
    final scopes = <String>[
      if (st.hasDongle || direct.ready) 'type',
      if (direct.supportsText || st.hasDongle) 'text',
      if (direct.supportsMedia || st.hasDongle) 'media',
      if (direct.supportsMouse || st.hasDongle) 'mouse',
    ];
    final caps = LinkCapabilities(
      version: 2,
      scopes: scopes,
      dongleName: st.hasDongle ? st.dongleName : '',
      usbReady: st.usbReady,
      defaultLayout: st.defaultLayout,
      directInputReady: direct.ready,
      platform: direct.platform,
      supportsText: direct.supportsText,
      supportsMedia: direct.supportsMedia,
      supportsMouse: direct.supportsMouse,
      permissionNote: direct.permissionNote,
    );
    final payload = LinkE2eeSession.encodeCapabilities(caps);
    try {
      final env = await e2ee.encryptEnvelope(LinkMsgType.capabilities, payload);
      ws.add(jsonEncode(env));
    } finally {
      zeroizeBytes(payload);
    }
  }

  Future<void> _handleEncryptedFrame(Map<String, dynamic> envelope) async {
    final e2ee = _e2ee;
    if (e2ee == null || !e2ee.isReady) return;

    Uint8List? decryptedPayload;
    try {
      final res = await e2ee.decryptEnvelope(envelope);
      decryptedPayload = res.payload;

      if (_activeRole == LinkRole.host) {
        await _dispatchHostCommand(
          msgType: res.msgType,
          counter: res.counter,
          payload: decryptedPayload,
        );
      } else {
        _dispatchClientMessage(
          msgType: res.msgType,
          payload: decryptedPayload,
        );
      }
    } catch (e) {
      _lastError = 'Decryption error: $e';
    } finally {
      if (decryptedPayload != null) {
        zeroizeBytes(decryptedPayload);
      }
    }
  }

  Future<void> _dispatchHostCommand({
    required int msgType,
    required int counter,
    required Uint8List payload,
  }) async {
    switch (msgType) {
      case LinkMsgType.typeKeystrokes:
        if (!_activeSessionApproved) {
          await _sendAck(counter, LinkAckStatus.denied, 'Awaiting host approval');
          return;
        }
        try {
          final parsed = LinkE2eeSession.decodeTypeKeystrokes(payload);
          final res = await onRemoteTypeKeystrokes(
            parsed.keystrokes,
            parsed.delayMs,
          );
          if (res.status == LinkAckStatus.ok) {
            _blindPacketsTyped += 1;
            notifyListeners();
          }
          await _sendAck(counter, res.status, res.detail);
        } catch (e) {
          await _sendAck(counter, LinkAckStatus.error, e.toString());
        }
        break;
      case LinkMsgType.typeText:
        if (!_activeSessionApproved) {
          await _sendAck(counter, LinkAckStatus.denied, 'Awaiting host approval');
          return;
        }
        final handler = onRemoteTypeText;
        if (handler == null) {
          await _sendAck(counter, LinkAckStatus.denied, 'Direct text input not supported');
          return;
        }
        try {
          final parsed = LinkE2eeSession.decodeTypeText(payload);
          final res = await handler(
            parsed.text,
            parsed.pressEnter,
            parsed.delayMs,
          );
          if (res.status == LinkAckStatus.ok) {
            _blindPacketsTyped += 1;
            notifyListeners();
          }
          await _sendAck(counter, res.status, res.detail);
        } catch (e) {
          await _sendAck(counter, LinkAckStatus.error, e.toString());
        }
        break;
      case LinkMsgType.consumerKey:
        if (!_activeSessionApproved) {
          await _sendAck(counter, LinkAckStatus.denied, 'Awaiting host approval');
          return;
        }
        final handler = onRemoteConsumerKey;
        if (handler == null) {
          await _sendAck(counter, LinkAckStatus.denied, 'Media keys not supported');
          return;
        }
        try {
          final usageId = LinkE2eeSession.decodeConsumerKey(payload);
          final res = await handler(usageId);
          if (res.status == LinkAckStatus.ok) {
            _blindPacketsTyped += 1;
            notifyListeners();
          }
          await _sendAck(counter, res.status, res.detail);
        } catch (e) {
          await _sendAck(counter, LinkAckStatus.error, e.toString());
        }
        break;
      case LinkMsgType.mouseReport:
        if (!_activeSessionApproved) {
          await _sendAck(counter, LinkAckStatus.denied, 'Awaiting host approval');
          return;
        }
        final handler = onRemoteMouseReport;
        if (handler == null) {
          await _sendAck(counter, LinkAckStatus.denied, 'Mouse control not supported');
          return;
        }
        try {
          final rep = LinkE2eeSession.decodeMouseReport(payload);
          final res = await handler(
            rep.buttons,
            rep.dx,
            rep.dy,
            rep.wheel,
            rep.pan,
          );
          await _sendAck(counter, res.status, res.detail);
        } catch (e) {
          await _sendAck(counter, LinkAckStatus.error, e.toString());
        }
        break;
      case LinkMsgType.abortTyping:
        if (_activeSessionApproved) {
          await onRemoteAbort();
        }
        await _sendAck(counter, LinkAckStatus.ok, 'Aborted');
        break;
      case LinkMsgType.ping:
        await _sendAck(counter, LinkAckStatus.ok, 'pong');
        break;
      case LinkMsgType.close:
        _statusEvents.add('Remote peer disconnected');
        await _teardownActiveSession(notifyServer: false);
        break;
    }
  }

  void _dispatchClientMessage({
    required int msgType,
    required Uint8List payload,
  }) {
    switch (msgType) {
      case LinkMsgType.capabilities:
        try {
          final caps = LinkE2eeSession.decodeCapabilities(payload);
          _remoteCapabilities = caps;
          final waiter = _capabilitiesWaiter;
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(caps);
          }
          _capabilitiesWaiter = null;
          notifyListeners();
        } catch (_) {}
        break;
      case LinkMsgType.ack:
        try {
          final ack = LinkE2eeSession.decodeAck(payload);
          final c = _pendingAcks.remove(ack.reqCounter);
          if (c != null && !c.isCompleted) {
            c.complete((status: ack.status, detail: ack.detail));
          }
        } catch (_) {}
        break;
      case LinkMsgType.close:
        _statusEvents.add('Host ended the session');
        unawaited(_teardownActiveSession(notifyServer: false));
        break;
    }
  }

  Future<void> _sendAck(int reqCounter, int status, String detail) async {
    final e2ee = _e2ee;
    final ws = _sessionWs;
    if (e2ee == null || !e2ee.isReady || ws == null) return;
    final payload = LinkE2eeSession.encodeAck(reqCounter, status, detail);
    try {
      final env = await e2ee.encryptEnvelope(LinkMsgType.ack, payload);
      ws.add(jsonEncode(env));
    } finally {
      zeroizeBytes(payload);
    }
  }

  Future<({int status, String detail})> _sendEncryptedAndWaitAck(
    int msgType,
    Uint8List payload, {
    Duration timeout = const Duration(seconds: 15),
    String timeoutMessage = 'Timed out waiting for remote device confirmation',
  }) async {
    final e2ee = _e2ee;
    final ws = _sessionWs;
    if (_activeRole != LinkRole.client ||
        _phase != LinkConnectionPhase.connected ||
        e2ee == null ||
        !e2ee.isReady ||
        ws == null) {
      zeroizeBytes(payload);
      throw StateError('Remote E2EE tunnel is not connected');
    }

    late Map<String, dynamic> env;
    try {
      env = await e2ee.encryptEnvelope(msgType, payload);
    } finally {
      zeroizeBytes(payload);
    }

    final counter = env['counter'] as int;
    final completer = Completer<({int status, String detail})>();
    _pendingAcks[counter] = completer;
    ws.add(jsonEncode(env));

    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pendingAcks.remove(counter);
        throw TimeoutException(timeoutMessage);
      },
    );
  }

  Future<({int status, String detail})> sendRemoteKeystrokes(
    List<HidKeystroke> keystrokes, {
    required int delayMs,
  }) {
    final payload =
        LinkE2eeSession.encodeTypeKeystrokes(keystrokes, delayMs: delayMs);
    return _sendEncryptedAndWaitAck(
      LinkMsgType.typeKeystrokes,
      payload,
      timeoutMessage: 'Timed out waiting for remote dongle confirmation',
    );
  }

  Future<({int status, String detail})> sendRemoteText(
    String text, {
    bool pressEnter = false,
    int delayMs = 12,
  }) {
    final payload = LinkE2eeSession.encodeTypeText(
      text,
      pressEnter: pressEnter,
      delayMs: delayMs,
    );
    return _sendEncryptedAndWaitAck(
      LinkMsgType.typeText,
      payload,
      timeoutMessage: 'Timed out waiting for remote device to type text',
    );
  }

  Future<({int status, String detail})> sendRemoteConsumerKey(int usageId) {
    final payload = LinkE2eeSession.encodeConsumerKey(usageId);
    return _sendEncryptedAndWaitAck(
      LinkMsgType.consumerKey,
      payload,
      timeout: const Duration(seconds: 8),
      timeoutMessage: 'Timed out waiting for remote media key confirmation',
    );
  }

  Future<({int status, String detail})> sendRemoteMouseReport({
    required int buttons,
    int dx = 0,
    int dy = 0,
    int wheel = 0,
    int pan = 0,
  }) {
    final payload = LinkE2eeSession.encodeMouseReport(
      buttons: buttons,
      dx: dx,
      dy: dy,
      wheel: wheel,
      pan: pan,
    );
    return _sendEncryptedAndWaitAck(
      LinkMsgType.mouseReport,
      payload,
      timeout: const Duration(seconds: 5),
      timeoutMessage: 'Timed out waiting for remote mouse confirmation',
    );
  }

  Future<void> sendRemoteAbort() async {
    final e2ee = _e2ee;
    final ws = _sessionWs;
    if (_activeRole != LinkRole.client ||
        e2ee == null ||
        !e2ee.isReady ||
        ws == null) {
      return;
    }
    final env = await e2ee.encryptEnvelope(LinkMsgType.abortTyping, Uint8List(0));
    ws.add(jsonEncode(env));
  }

  Future<void> disconnectActiveSession() async {
    await _teardownActiveSession(notifyServer: true);
  }

  Future<void> _teardownActiveSession({required bool notifyServer}) async {
    _hostAutoExpireTimer?.cancel();
    _hostAutoExpireTimer = null;

    if (_pendingFriendApproval != null && !_pendingFriendApproval!.isCompleted) {
      _pendingFriendApproval!.complete((status: 'cancelled', updated: null));
      _pendingFriendApproval = null;
    }

    if (_sessionReadyCompleter != null && !_sessionReadyCompleter!.isCompleted) {
      _sessionReadyCompleter!.completeError(StateError('Session closed'));
    }
    _sessionReadyCompleter = null;

    if (_capabilitiesWaiter != null && !_capabilitiesWaiter!.isCompleted) {
      _capabilitiesWaiter!.completeError(StateError('Session closed'));
    }
    _capabilitiesWaiter = null;

    for (final c in _pendingAcks.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('Session closed'));
      }
    }
    _pendingAcks.clear();

    final sid = _activeSessionId;
    final sTok = _activeSessionToken;
    final e2ee = _e2ee;
    final ws = _sessionWs;

    if (notifyServer && ws != null && e2ee != null && e2ee.isReady) {
      try {
        final closeEnv =
            await e2ee.encryptEnvelope(LinkMsgType.close, Uint8List(0));
        ws.add(jsonEncode(closeEnv));
      } catch (_) {}
    }

    await _sessionSub?.cancel();
    _sessionSub = null;
    try {
      await ws?.close();
    } catch (_) {}
    _sessionWs = null;

    e2ee?.dispose();
    _e2ee = null;

    if (notifyServer && sid != null && _serverUrl.isNotEmpty) {
      unawaited(
        _api
            .revokeSession(
              _serverUrl,
              sid,
              bearerToken: _authToken,
              sessionToken: sTok,
            )
            .catchError((_) {}),
      );
    }

    _activeRole = null;
    _activeSessionId = null;
    _activeSessionToken = null;
    _activePeerName = null;
    _activeExpectedPeerPubKey = null;
    _activeSessionApproved = false;
    _activeIsGuest = false;
    _activeIsOwnDevice = false;
    _activeTargetDeviceId = null;
    _activeRoom = null;
    _remoteCapabilities = null;
    _blindPacketsTyped = 0;
    _phase = LinkConnectionPhase.idle;
    notifyListeners();
  }

  void _syncHostForegroundService() {
    if (!_disposed && isHostingLive) {
      const title = 'GHOST Link active';
      final hasDongle = readDongleStatus().hasDongle;
      final String body;
      if (_phase == LinkConnectionPhase.connected) {
        final typed = _blindPacketsTyped > 0 ? ' ($_blindPacketsTyped typed)' : '';
        body = hasDongle
            ? 'Hosting dongle for ${_activePeerName ?? 'friend'}$typed'
            : 'Direct Input active for ${_activePeerName ?? 'your device'}$typed';
      } else if (_phase == LinkConnectionPhase.awaitingApproval) {
        body = 'Approval requested by ${_activePeerName ?? 'guest'}';
      } else if (_activeRoom != null) {
        body = 'Room ${_activeRoom!.roomCode} - waiting for peer';
      } else {
        body = 'Waiting for ${_activePeerName ?? 'friend'} to connect';
      }
      if (!_hostFgsActive) {
        _hostFgsActive = true;
        if (!_hostNotifPermRequested) {
          _hostNotifPermRequested = true;
          unawaited(LinkForegroundBridge.instance.requestNotificationPermission());
        }
      }
      if (title != _lastHostFgsTitle || body != _lastHostFgsBody) {
        _lastHostFgsTitle = title;
        _lastHostFgsBody = body;
        unawaited(
          LinkForegroundBridge.instance.startOrUpdate(title: title, body: body),
        );
      }
    } else if (_hostFgsActive) {
      _hostFgsActive = false;
      _lastHostFgsTitle = '';
      _lastHostFgsBody = '';
      unawaited(LinkForegroundBridge.instance.stop());
    }
  }

  @override
  void notifyListeners() {
    _syncHostForegroundService();
    super.notifyListeners();
  }

  void _setBusy(bool value) {
    _busy = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    LinkForegroundBridge.instance.onDisconnectRequested = null;
    if (_hostFgsActive) {
      _hostFgsActive = false;
      _lastHostFgsTitle = '';
      _lastHostFgsBody = '';
      unawaited(LinkForegroundBridge.instance.stop());
    }
    _inboxReconnectTimer?.cancel();
    _hostAutoExpireTimer?.cancel();
    unawaited(_teardownActiveSession(notifyServer: false));
    unawaited(_closeInboxWs());
    _incomingSessionRequests.close();
    _incomingInvites.close();
    _statusEvents.close();
    super.dispose();
  }
}

extension on LinkSessionInfo {
  String get clientToken => token;
}
