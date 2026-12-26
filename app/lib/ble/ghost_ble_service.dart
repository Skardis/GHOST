import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../hid/keymap.dart';
import '../models/fido_drive.dart';
import '../models/ghost_device.dart';
import '../models/led_config.dart';
import '../protocol/crypto.dart';
import '../protocol/ghost_session.dart';

class _DongleConn {
  _DongleConn({
    required this.device,
    required this.rxChar,
    required this.txChar,
    required this.session,
    required this.connStateSub,
    required this.fidoSub,
    required this.attPayloadSize,
  });

  final BluetoothDevice device;
  final BluetoothCharacteristic rxChar;
  final BluetoothCharacteristic txChar;
  final GhostSessionClient session;
  final StreamSubscription<BluetoothConnectionState> connStateSub;
  final StreamSubscription<FidoPromptEvent> fidoSub;
  final int attPayloadSize;
  bool authenticated = false;
  bool usbReady = false;
}

class GhostBleService {
  GhostBleService({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  // Legacy single-device keys (auto-migrated to v2 list)
  static const _legacyKeyDeviceId = 'ghost_paired_device_id';
  static const _legacyKeyDeviceName = 'ghost_paired_device_name';

  // Multi-device list + per-device PSKs
  static const _keyPairedListV2 = 'ghost_paired_devices_v2';
  static const _keyPairingKeyPrefix = 'ghost_psk_';

  final FlutterSecureStorage _secureStorage;

  final Map<String, _DongleConn> _connections = {};
  final Set<String> _connectingIds = {};
  final Map<String, StreamSubscription<BluetoothConnectionState>> _autoWatchSubs = {};
  final Set<String> _autoWatchIds = {};
  final Set<String> _autoConnectArmedIds = {};
  final Set<String> _autoAuthInFlight = {};

  Stream<BluetoothAdapterState> get adapterState => FlutterBluePlus.adapterState;

  Future<bool> waitForBluetoothOn({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    try {
      if (FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on) {
        return true;
      }
      final state = await FlutterBluePlus.adapterState
          .where(
            (s) =>
                s == BluetoothAdapterState.on ||
                s == BluetoothAdapterState.off ||
                s == BluetoothAdapterState.unauthorized,
          )
          .first
          .timeout(timeout);
      return state == BluetoothAdapterState.on;
    } catch (_) {
      return FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on;
    }
  }

  void Function(String deviceId, GhostAck ack)? onAutoConnected;

  final StreamController<void> _stateChanged = StreamController<void>.broadcast();
  Stream<void> get onStateChanged => _stateChanged.stream;

  final StreamController<FidoPromptEvent> _fidoPrompts =
      StreamController<FidoPromptEvent>.broadcast();
  Stream<FidoPromptEvent> get onFidoPrompt => _fidoPrompts.stream;

  DongleRuntimeState stateFor(String id) {
    final conn = _connections[id];
    return DongleRuntimeState(
      connected: conn != null,
      authenticated: conn?.authenticated ?? false,
      usbReady: conn?.usbReady ?? false,
      connecting: _connectingIds.contains(id),
    );
  }

  Set<String> get connectedIds => _connections.keys.toSet();
  Set<String> get authenticatedIds => _connections.entries
      .where((e) => e.value.authenticated)
      .map((e) => e.key)
      .toSet();
  bool get isAnyAuthenticated => authenticatedIds.isNotEmpty;

  Future<int?> readRssi(String deviceId) async {
    final conn = _connections[deviceId];
    if (conn == null || !conn.authenticated) return null;
    try {
      return await conn.device.readRssi(timeout: 3);
    } catch (_) {
      return null;
    }
  }

  Future<List<PairedGhostDevice>> getPairedDevices() async {
    final rawList = await _secureStorage.read(key: _keyPairedListV2);
    if (rawList != null && rawList.isNotEmpty) {
      final decoded = jsonDecode(rawList) as List<dynamic>;
      final list = <PairedGhostDevice>[];
      for (final item in decoded) {
        final dev = PairedGhostDevice.fromJson(item as Map<String, dynamic>);
        final psk = await _secureStorage.read(key: '$_keyPairingKeyPrefix${dev.id}');
        if (psk != null && psk.isNotEmpty) {
          list.add(dev);
        }
      }
      return list;
    }

    // Migrate legacy single-device v1 entry if present
    final legacyId = await _secureStorage.read(key: _legacyKeyDeviceId);
    if (legacyId != null && legacyId.isNotEmpty) {
      final psk = await _secureStorage.read(key: '$_keyPairingKeyPrefix$legacyId');
      if (psk != null && psk.isNotEmpty) {
        final legacyName =
            await _secureStorage.read(key: _legacyKeyDeviceName) ?? 'GHOST';
        final migrated = [PairedGhostDevice(id: legacyId, bleName: legacyName)];
        await _savePairedDevices(migrated);
        await _secureStorage.delete(key: _legacyKeyDeviceId);
        await _secureStorage.delete(key: _legacyKeyDeviceName);
        return migrated;
      }
    }

    return const [];
  }

  Future<void> _savePairedDevices(List<PairedGhostDevice> devices) async {
    await _secureStorage.write(
      key: _keyPairedListV2,
      value: jsonEncode(devices.map((d) => d.toJson()).toList()),
    );
  }

  Future<void> renamePairedDevice(String id, String? alias) async {
    final list = await getPairedDevices();
    final updated = list
        .map((d) => d.id == id
            ? d.copyWith(alias: alias, clearAlias: alias == null || alias.trim().isEmpty)
            : d)
        .toList();
    await _savePairedDevices(updated);
    _stateChanged.add(null);
  }

  Future<void> forgetPairedDevice(String id) async {
    await disconnectDevice(id);
    final list = await getPairedDevices();
    final updated = list.where((d) => d.id != id).toList();
    await _savePairedDevices(updated);
    await _secureStorage.delete(key: '$_keyPairingKeyPrefix$id');
    _stateChanged.add(null);
  }

  Stream<List<DiscoveredGhostDevice>> scanDevices({
    Duration timeout = const Duration(seconds: 8),
  }) async* {
    await FlutterBluePlus.stopScan();
    await FlutterBluePlus.startScan(
      withServices: [Guid(GhostProtoConst.serviceUuid)],
      timeout: timeout,
    );

    await for (final results in FlutterBluePlus.scanResults) {
      final list = <DiscoveredGhostDevice>[];
      for (final r in results) {
        String? mfgName;
        final mfg = r.advertisementData.manufacturerData[0xFFFF];
        if (mfg != null && mfg.length >= 4 && mfg[0] == 0x47 && mfg[1] == 0x48) {
          final b4 = mfg[2].toRadixString(16).padLeft(2, '0').toUpperCase();
          final b5 = mfg[3].toRadixString(16).padLeft(2, '0').toUpperCase();
          mfgName = 'GHOST-$b4$b5';
        }
        final name = mfgName ??
            (r.advertisementData.advName.isNotEmpty
                ? r.advertisementData.advName
                : (r.device.platformName.isNotEmpty
                    ? r.device.platformName
                    : r.device.remoteId.str));
        list.add(DiscoveredGhostDevice(
          id: r.device.remoteId.str,
          name: name,
          rssi: r.rssi,
        ));
      }
      yield list;
    }
  }

  Future<void> stopScan() => FlutterBluePlus.stopScan();

  Future<void> findAndNotifyKnownDevices({
    required Set<String> targetIds,
    required void Function(String deviceId) onFound,
    Duration timeout = const Duration(milliseconds: 3000),
  }) async {
    if (targetIds.isEmpty) return;
    try {
      if (!await waitForBluetoothOn() || FlutterBluePlus.isScanningNow) {
        return;
      }

      final lowerToOrig = {for (final id in targetIds) id.toLowerCase(): id};
      final found = <String>{};

      for (final d in FlutterBluePlus.connectedDevices) {
        final orig = lowerToOrig[d.remoteId.str.toLowerCase()];
        if (orig != null && found.add(orig)) {
          onFound(orig);
        }
      }
      if (found.length == lowerToOrig.length) {
        return;
      }

      final sub = FlutterBluePlus.scanResults.listen((results) {
        for (final r in results) {
          final orig = lowerToOrig[r.device.remoteId.str.toLowerCase()];
          if (orig != null && found.add(orig)) {
            onFound(orig);
            if (found.length == lowerToOrig.length) {
              unawaited(FlutterBluePlus.stopScan().catchError((_) {}));
              break;
            }
          }
        }
      });

      try {
        await FlutterBluePlus.startScan(
          withServices: [Guid(GhostProtoConst.serviceUuid)],
          timeout: timeout,
        );
        await FlutterBluePlus.isScanning
            .where((scanning) => !scanning)
            .first
            .timeout(timeout + const Duration(seconds: 2));
      } finally {
        await sub.cancel();
      }
    } catch (_) {
      // Auto-connect scans are best-effort and intentionally silent.
    }
  }

  Future<_DongleConn> _setupSessionOnConnectedDevice(
    BluetoothDevice device,
    String deviceId,
  ) async {
    var attPayloadSize = 20;
    if (Platform.isAndroid) {
      try {
        final mtu = await device.requestMtu(247);
        attPayloadSize = (mtu - 3).clamp(20, 244);
      } catch (_) {
        attPayloadSize = 20;
      }
    } else {
      attPayloadSize = (device.mtuNow - 3).clamp(20, 244);
    }

    final services = await device.discoverServices();
    final ghostSvc = services.firstWhere(
      (s) => s.uuid.str.toLowerCase() == GhostProtoConst.serviceUuid,
      orElse: () => throw StateError('GHOST BLE service not found on device'),
    );

    final rxChar = ghostSvc.characteristics.firstWhere(
      (c) => c.uuid.str.toLowerCase() == GhostProtoConst.rxCharUuid,
      orElse: () => throw StateError('GHOST RX characteristic missing'),
    );
    final txChar = ghostSvc.characteristics.firstWhere(
      (c) => c.uuid.str.toLowerCase() == GhostProtoConst.txCharUuid,
      orElse: () => throw StateError('GHOST TX characteristic missing'),
    );

    await txChar.setNotifyValue(true);

    final session = GhostSessionClient(
      deviceId: deviceId,
      deviceName: device.platformName.isNotEmpty ? device.platformName : deviceId,
      sendChunk: (chunk) async {
        final canWriteNoResp = rxChar.properties.writeWithoutResponse;
        await rxChar.write(chunk, withoutResponse: canWriteNoResp);
      },
      rxChunks: txChar.onValueReceived,
      getAttPayloadSize: () => attPayloadSize,
    );

    final fidoSub = session.onFidoPrompt.listen((evt) {
      if (!_fidoPrompts.isClosed) _fidoPrompts.add(evt);
    });

    final connStateSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) {
        _cleanupConnection(deviceId);
      }
    });

    final conn = _DongleConn(
      device: device,
      rxChar: rxChar,
      txChar: txChar,
      session: session,
      connStateSub: connStateSub,
      fidoSub: fidoSub,
      attPayloadSize: attPayloadSize,
    );
    _connections[deviceId] = conn;
    return conn;
  }

  Future<void> _disconnectActiveOnly(String deviceId) async {
    final conn = _connections[deviceId];
    _cleanupConnection(deviceId);
    if (conn != null) {
      try {
        await conn.device.disconnect();
      } catch (_) {}
    }
  }

  Future<_DongleConn> _connectRaw(String deviceId) async {
    final wasArmed = _autoConnectArmedIds.remove(deviceId);
    await _disconnectActiveOnly(deviceId);

    final device = BluetoothDevice.fromId(deviceId);
    if (wasArmed && !device.isConnected) {
      try {
        await device.disconnect(queue: false);
      } catch (_) {}
    }
    if (!device.isConnected) {
      await device.connect(timeout: const Duration(seconds: 12), autoConnect: false);
    }
    return _setupSessionOnConnectedDevice(device, deviceId);
  }

  Future<GhostAck> _attachAndAuthenticate(
    BluetoothDevice device,
    String deviceId,
    Uint8List psk,
  ) async {
    final existing = _connections[deviceId];
    if (existing != null && existing.authenticated) {
      final ack = await existing.session.ping();
      existing.usbReady = ack.usbReady;
      _stateChanged.add(null);
      return ack;
    }

    _cleanupConnection(deviceId);
    final conn = await _setupSessionOnConnectedDevice(device, deviceId);
    await conn.session.authenticate(psk);
    conn.authenticated = true;
    final ack = await conn.session.ping();
    conn.usbReady = ack.usbReady;
    return ack;
  }

  Future<void> enablePassiveAutoConnect(String deviceId) async {
    final device = BluetoothDevice.fromId(deviceId);
    if (_autoWatchIds.add(deviceId)) {
      await _autoWatchSubs.remove(deviceId)?.cancel();
      _autoWatchSubs[deviceId] = device.connectionState.listen((state) {
        if (state == BluetoothConnectionState.connected) {
          _autoConnectArmedIds.remove(deviceId);
          final conn = _connections[deviceId];
          if (conn?.authenticated != true &&
              !_connectingIds.contains(deviceId) &&
              !_autoAuthInFlight.contains(deviceId)) {
            unawaited(_completeAutoConnect(device, deviceId));
          }
        } else if (state == BluetoothConnectionState.disconnected) {
          _autoConnectArmedIds.remove(deviceId);
          _cleanupConnection(deviceId);
          if (_autoWatchIds.contains(deviceId) &&
              FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on) {
            unawaited(
              Future<void>.delayed(const Duration(milliseconds: 500), () async {
                if (_autoWatchIds.contains(deviceId) &&
                    !device.isConnected &&
                    !_connectingIds.contains(deviceId) &&
                    _autoConnectArmedIds.add(deviceId) &&
                    FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on) {
                  try {
                    await device.connect(mtu: null, autoConnect: true);
                  } catch (_) {
                    _autoConnectArmedIds.remove(deviceId);
                  }
                }
              }),
            );
          }
        }
      });
    }

    if (device.isConnected) {
      _autoConnectArmedIds.remove(deviceId);
      if (_connections[deviceId]?.authenticated != true &&
          !_connectingIds.contains(deviceId) &&
          !_autoAuthInFlight.contains(deviceId)) {
        unawaited(_completeAutoConnect(device, deviceId));
      }
    } else if (!_connectingIds.contains(deviceId) &&
        !_autoConnectArmedIds.contains(deviceId) &&
        FlutterBluePlus.adapterStateNow == BluetoothAdapterState.on) {
      _autoConnectArmedIds.add(deviceId);
      try {
        await device.connect(mtu: null, autoConnect: true);
      } catch (_) {
        _autoConnectArmedIds.remove(deviceId);
      }
    }
  }

  Future<void> _completeAutoConnect(
    BluetoothDevice device,
    String deviceId,
  ) async {
    if (_autoAuthInFlight.contains(deviceId) ||
        _connectingIds.contains(deviceId) ||
        !_autoWatchIds.contains(deviceId)) {
      return;
    }
    final existing = _connections[deviceId];
    if (existing != null && existing.authenticated) return;

    final pskB64 =
        await _secureStorage.read(key: '$_keyPairingKeyPrefix$deviceId');
    if (pskB64 == null || pskB64.isEmpty) return;

    final psk = Uint8List.fromList(base64Decode(pskB64));
    _autoAuthInFlight.add(deviceId);
    _connectingIds.add(deviceId);
    _stateChanged.add(null);
    try {
      final ack = await _attachAndAuthenticate(device, deviceId, psk);
      onAutoConnected?.call(deviceId, ack);
    } catch (_) {
      _cleanupConnection(deviceId);
      try {
        await device.disconnect(queue: false);
      } catch (_) {}
    } finally {
      psk.fillRange(0, psk.length, 0);
      _autoAuthInFlight.remove(deviceId);
      _connectingIds.remove(deviceId);
      _stateChanged.add(null);
    }
  }

  Future<void> disablePassiveAutoConnect(
    String deviceId, {
    bool disconnect = false,
  }) async {
    _autoWatchIds.remove(deviceId);
    _autoConnectArmedIds.remove(deviceId);
    await _autoWatchSubs.remove(deviceId)?.cancel();
    if (disconnect) {
      _cleanupConnection(deviceId);
      try {
        await BluetoothDevice.fromId(deviceId).disconnect(queue: false);
      } catch (_) {}
    }
  }

  Future<void> disableAllPassiveAutoConnect({
    bool disconnectUnauthenticated = true,
  }) async {
    final ids = _autoWatchIds.toList();
    for (final id in ids) {
      final isAuthed = _connections[id]?.authenticated ?? false;
      await disablePassiveAutoConnect(
        id,
        disconnect: disconnectUnauthenticated && !isAuthed,
      );
    }
  }

  /// Pairs with [deviceId], invoking [onSasReady] with the 6-digit SAS code
  /// while waiting for the physical BOOT button press on the ESP32-S3.
  Future<void> pairAndSave({
    required String deviceId,
    required String deviceName,
    required void Function(String sasCode) onSasReady,
  }) async {
    _connectingIds.add(deviceId);
    _stateChanged.add(null);
    try {
      final conn = await _connectRaw(deviceId);
      final psk = await conn.session.pair(onSasReady: onSasReady);
      await _secureStorage.write(
        key: '$_keyPairingKeyPrefix$deviceId',
        value: base64Encode(psk),
      );

      final existing = await getPairedDevices();
      final idx = existing.indexWhere((d) => d.id == deviceId);
      if (idx >= 0) {
        existing[idx] = existing[idx].copyWith(bleName: deviceName);
        await _savePairedDevices(existing);
      } else {
        await _savePairedDevices([
          ...existing,
          PairedGhostDevice(id: deviceId, bleName: deviceName),
        ]);
      }

      // Authenticate immediately on the same connection
      await conn.session.authenticate(psk);
      psk.fillRange(0, psk.length, 0);
      conn.authenticated = true;

      final ack = await conn.session.ping();
      conn.usbReady = ack.usbReady;
    } catch (e) {
      await disconnectDevice(deviceId);
      rethrow;
    } finally {
      _connectingIds.remove(deviceId);
      _stateChanged.add(null);
    }
  }

  /// Connects and authenticates with a previously paired GHOST device.
  Future<GhostAck> connectAndAuthenticate(String deviceId) async {
    final existing = _connections[deviceId];
    if (existing != null && existing.authenticated) {
      final ack = await existing.session.ping();
      existing.usbReady = ack.usbReady;
      _stateChanged.add(null);
      return ack;
    }

    final pskB64 =
        await _secureStorage.read(key: '$_keyPairingKeyPrefix$deviceId');
    if (pskB64 == null) {
      throw GhostNotPairedException();
    }
    final psk = Uint8List.fromList(base64Decode(pskB64));
    _connectingIds.add(deviceId);
    _stateChanged.add(null);
    try {
      final device = BluetoothDevice.fromId(deviceId);
      if (!device.isConnected) {
        await device.connect(
          timeout: const Duration(seconds: 12),
          autoConnect: false,
        );
      }
      return await _attachAndAuthenticate(device, deviceId, psk);
    } catch (e) {
      await _disconnectActiveOnly(deviceId);
      rethrow;
    } finally {
      psk.fillRange(0, psk.length, 0);
      _connectingIds.remove(deviceId);
      _stateChanged.add(null);
    }
  }

  /// Sends [keystrokes] concurrently to all [targetIds] (auto-connecting if needed).
  Future<List<DongleSendResult>> sendKeystrokesToTargets({
    required List<PairedGhostDevice> targets,
    required List<HidKeystroke> keystrokes,
    int delayMs = 12,
  }) async {
    if (targets.isEmpty) {
      throw StateError('No target dongles selected');
    }

    return Future.wait(
      targets.map((target) async {
        try {
          var conn = _connections[target.id];
          if (conn == null || !conn.authenticated) {
            await connectAndAuthenticate(target.id);
            conn = _connections[target.id];
          }
          if (conn == null || !conn.authenticated) {
            return DongleSendResult(
              deviceId: target.id,
              deviceName: target.displayName,
              error: 'Not connected',
            );
          }
          final ack = await conn.session.sendKeystrokes(
            keystrokes,
            delayMs: delayMs,
          );
          conn.usbReady = ack.usbReady;
          _stateChanged.add(null);
          return DongleSendResult(
            deviceId: target.id,
            deviceName: target.displayName,
            ack: ack,
          );
        } catch (e) {
          return DongleSendResult(
            deviceId: target.id,
            deviceName: target.displayName,
            error: e.toString(),
          );
        }
      }),
    );
  }

  Future<void> abortTargets(Set<String> targetIds) async {
    await Future.wait(
      targetIds.map((id) async {
        final conn = _connections[id];
        if (conn != null && conn.authenticated) {
          try {
            await conn.session.abort();
          } catch (_) {}
        }
      }),
    );
  }

  Future<DongleLedConfig> getLedConfig(String deviceId) async {
    var conn = _connections[deviceId];
    if (conn == null || !conn.authenticated) {
      await connectAndAuthenticate(deviceId);
      conn = _connections[deviceId];
    }
    if (conn == null || !conn.authenticated) {
      throw StateError('Not connected');
    }
    return conn.session.getLedConfig();
  }

  Future<List<DongleSendResult>> setLedConfigToTargets({
    required List<PairedGhostDevice> targets,
    required DongleLedConfig config,
  }) async {
    return _sendCommandToTargets(
      targets: targets,
      send: (session) => session.setLedConfig(config),
    );
  }

  /// Streams a fire-and-forget mouse report only to already-authenticated targets.
  Future<void> sendMouseReportToTargets({
    required Set<String> targetIds,
    int buttons = 0,
    int dx = 0,
    int dy = 0,
    int wheel = 0,
    int pan = 0,
  }) async {
    final futures = <Future<void>>[];
    for (final id in targetIds) {
      final conn = _connections[id];
      if (conn != null && conn.authenticated) {
        futures.add(
          conn.session
              .sendMouseReport(
                buttons: buttons,
                dx: dx,
                dy: dy,
                wheel: wheel,
                pan: pan,
              )
              .catchError((_) {}),
        );
      }
    }
    if (futures.isNotEmpty) {
      await Future.wait(futures);
    }
  }

  Future<List<DongleSendResult>> sendConsumerKeyToTargets({
    required List<PairedGhostDevice> targets,
    required int usageId,
  }) async {
    return _sendCommandToTargets(
      targets: targets,
      send: (session) => session.sendConsumerKey(usageId),
    );
  }

  Future<List<DongleSendResult>> setJigglerToTargets({
    required List<PairedGhostDevice> targets,
    required bool enabled,
    required int intervalSecs,
  }) async {
    return _sendCommandToTargets(
      targets: targets,
      send: (session) =>
          session.setJiggler(enabled: enabled, intervalSecs: intervalSecs),
    );
  }

  /// Requests high/balanced BLE connection priority on Android for connected targets.
  Future<void> setConnectionPriorityForTargets({
    required Iterable<String> targetIds,
    required bool high,
  }) async {
    if (!Platform.isAndroid) return;
    final priority =
        high ? ConnectionPriority.high : ConnectionPriority.balanced;
    for (final id in targetIds) {
      final conn = _connections[id];
      if (conn == null) continue;
      try {
        await conn.device.requestConnectionPriority(
          connectionPriorityRequest: priority,
        );
      } catch (_) {}
    }
  }

  /// Sends CMD_SET_MOUSE_CONFIG only to already-authenticated targets.
  /// Errors (e.g. older firmware < v2.2) are ignored gracefully.
  Future<void> setMouseConfigToTargets({
    required List<PairedGhostDevice> targets,
    required bool smoothing,
    required bool lowLatency,
  }) async {
    final active = targets.where((t) {
      final c = _connections[t.id];
      return c != null && c.authenticated;
    }).toList();
    if (active.isEmpty) return;
    await Future.wait(
      active.map((target) async {
        final conn = _connections[target.id]!;
        try {
          await conn.session.setMouseConfig(
            smoothing: smoothing,
            lowLatency: lowLatency,
          );
        } catch (_) {}
      }),
    );
  }

  /// Sends CMD_SET_MOUSE_ENABLED only to already-authenticated targets
  /// (never triggers a surprise BLE reconnect when leaving the Touchpad tab).
  Future<List<DongleSendResult>> setMouseEnabledToTargets({
    required List<PairedGhostDevice> targets,
    required bool enabled,
  }) async {
    final active = targets.where((t) {
      final c = _connections[t.id];
      return c != null && c.authenticated;
    }).toList();
    if (active.isEmpty) return const [];
    return Future.wait(
      active.map((target) async {
        final conn = _connections[target.id]!;
        try {
          final ack = await conn.session.setMouseEnabled(enabled);
          conn.usbReady = ack.usbReady;
          _stateChanged.add(null);
          return DongleSendResult(
            deviceId: target.id,
            deviceName: target.displayName,
            ack: ack,
          );
        } catch (e) {
          return DongleSendResult(
            deviceId: target.id,
            deviceName: target.displayName,
            error: e.toString(),
          );
        }
      }),
    );
  }

  Future<GhostSessionClient> _ensureSession(String deviceId) async {
    var conn = _connections[deviceId];
    if (conn == null || !conn.authenticated) {
      await connectAndAuthenticate(deviceId);
      conn = _connections[deviceId];
    }
    if (conn == null || !conn.authenticated) {
      throw StateError('Not connected');
    }
    return conn.session;
  }

  Future<({bool enabled, int intervalSecs})> getJiggler(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.getJiggler();
  }

  Future<GhostAck> sendFidoResponse(String deviceId, int decision) async {
    final s = await _ensureSession(deviceId);
    return s.sendFidoResponse(decision);
  }

  Future<FidoInfo> getFidoInfo(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.getFidoInfo();
  }

  Future<GhostAck> setFidoPin(String deviceId, String pin) async {
    final s = await _ensureSession(deviceId);
    return s.setFidoPin(pin);
  }

  Future<GhostAck> setFidoUvConfig(String deviceId, bool enabled) async {
    final s = await _ensureSession(deviceId);
    return s.setFidoUvConfig(enabled);
  }

  Future<List<FidoResidentCred>> listFidoResidentCreds(String deviceId) async {
    final s = await _ensureSession(deviceId);
    final slots = await s.listFidoSlots();
    final out = <FidoResidentCred>[];
    for (final slot in slots.occupiedSlots) {
      final cred = await s.readFidoCred(slot);
      if (cred != null) {
        out.add(cred);
      }
    }
    return out;
  }

  Future<GhostAck> deleteFidoCred(String deviceId, int slot) async {
    final s = await _ensureSession(deviceId);
    return s.deleteFidoCred(slot);
  }

  Future<({FidoBackupState state, List<FidoResidentCred> creds})> exportFidoBackup(
    String deviceId,
  ) async {
    final s = await _ensureSession(deviceId);
    final st = await s.exportFidoState();
    final slots = await s.listFidoSlots();
    final creds = <FidoResidentCred>[];
    for (final slot in slots.occupiedSlots) {
      final cred = await s.readFidoCred(slot);
      if (cred != null) {
        creds.add(cred);
      }
    }
    return (state: st, creds: creds);
  }

  Future<void> importFidoBackup(
    String deviceId, {
    required Uint8List masterSecret,
    required int signCounter,
    required List<FidoResidentCred> creds,
  }) async {
    final s = await _ensureSession(deviceId);
    final stateAck = await s.importFidoState(
      masterSecret: masterSecret,
      signCounter: signCounter,
      clearCreds: true,
    );
    if (stateAck.status != GhostAckStatus.ok) {
      throw StateError('Failed to import FIDO2 state (${stateAck.status.name})');
    }
    for (final cred in creds) {
      final credAck = await s.importFidoCred(cred);
      if (credAck.status != GhostAckStatus.ok) {
        throw StateError(
          'Failed to import passkey ${cred.rpId} (${credAck.status.name})',
        );
      }
    }
  }

  Future<GhostAck> resetDongle(String deviceId, int flags) async {
    final s = await _ensureSession(deviceId);
    return s.resetDongle(flags);
  }

  Future<OtaInfo> getOtaInfo(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.getOtaInfo();
  }

  Future<GhostAck> setClientVersion(
    String deviceId,
    int appMajor,
    int appMinor, [
    int? appPatch,
  ]) async {
    final s = await _ensureSession(deviceId);
    return s.setClientVersion(appMajor, appMinor, appPatch);
  }

  Future<GhostAck> otaBegin(String deviceId, int totalSize, Uint8List sha256) async {
    final s = await _ensureSession(deviceId);
    return s.otaBegin(totalSize, sha256);
  }

  Future<GhostAck> otaChunk(String deviceId, int offset, Uint8List chunk) async {
    final s = await _ensureSession(deviceId);
    return s.otaChunk(offset, chunk);
  }

  Future<GhostAck> otaFinish(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.otaFinish();
  }

  Future<GhostAck> otaAbort(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.otaAbort();
  }

  Future<DriveState> setDriveMode(
    String deviceId,
    DriveMode mode, {
    int diskSizeMb = 64,
  }) async {
    final s = await _ensureSession(deviceId);
    return s.setDriveMode(mode, diskSizeMb: diskSizeMb);
  }

  Future<DriveState> getDriveState(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.getDriveState();
  }

  Future<Uint8List> readStorageSector(String deviceId, int lba) async {
    final s = await _ensureSession(deviceId);
    return s.readStorageSector(lba);
  }

  Future<GhostAck> writeStorageSector(
    String deviceId,
    int lba,
    Uint8List sector512,
  ) async {
    final s = await _ensureSession(deviceId);
    return s.writeStorageSector(lba, sector512);
  }

  Future<GhostAck> formatInternalStorage(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.formatInternalStorage();
  }

  Future<List<DongleSendResult>> _sendCommandToTargets({
    required List<PairedGhostDevice> targets,
    required Future<GhostAck> Function(GhostSessionClient session) send,
  }) async {
    if (targets.isEmpty) {
      throw StateError('No target dongles selected');
    }
    return Future.wait(
      targets.map((target) async {
        try {
          var conn = _connections[target.id];
          if (conn == null || !conn.authenticated) {
            await connectAndAuthenticate(target.id);
            conn = _connections[target.id];
          }
          if (conn == null || !conn.authenticated) {
            return DongleSendResult(
              deviceId: target.id,
              deviceName: target.displayName,
              error: 'Not connected',
            );
          }
          final ack = await send(conn.session);
          conn.usbReady = ack.usbReady;
          _stateChanged.add(null);
          return DongleSendResult(
            deviceId: target.id,
            deviceName: target.displayName,
            ack: ack,
          );
        } catch (e) {
          return DongleSendResult(
            deviceId: target.id,
            deviceName: target.displayName,
            error: e.toString(),
          );
        }
      }),
    );
  }

  Future<({bool hasCrash, String text})> getDiagLog(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.getDiagLog();
  }

  Future<GhostAck> clearDiagLog(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.clearDiagLog();
  }

  Future<({List<DonglePairedPhone> phones, int maxSlots})>
      listDonglePairedPhones(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.listAllPairedDevices();
  }

  Future<GhostAck> renameDonglePairedPhone(
    String deviceId,
    Uint8List keyId,
    String name,
  ) async {
    final s = await _ensureSession(deviceId);
    return s.renamePairedDevice(keyId, name);
  }

  Future<GhostAck> deleteDonglePairedPhone(
    String deviceId,
    Uint8List keyId,
  ) async {
    final s = await _ensureSession(deviceId);
    return s.deletePairedDevice(keyId);
  }

  Future<UsbIdentityConfig> getUsbIdentity(String deviceId) async {
    final s = await _ensureSession(deviceId);
    return s.getUsbIdentity();
  }

  Future<UsbIdentityConfig> setUsbIdentity(
    String deviceId,
    UsbIdentityConfig cfg,
  ) async {
    final s = await _ensureSession(deviceId);
    return s.setUsbIdentity(cfg);
  }

  Future<void> disconnectDevice(String deviceId) async {
    await disablePassiveAutoConnect(deviceId, disconnect: true);
    await _disconnectActiveOnly(deviceId);
  }

  Future<void> disconnectAll() async {
    final ids = _connections.keys.toList();
    for (final id in ids) {
      await disconnectDevice(id);
    }
  }

  void _cleanupConnection(String deviceId) {
    final conn = _connections.remove(deviceId);
    if (conn == null) return;
    conn.connStateSub.cancel();
    conn.fidoSub.cancel();
    conn.session.dispose();
    _stateChanged.add(null);
  }

  void dispose() {
    for (final sub in _autoWatchSubs.values) {
      sub.cancel();
    }
    _autoWatchSubs.clear();
    _autoWatchIds.clear();
    for (final id in _connections.keys.toList()) {
      _cleanupConnection(id);
    }
    _fidoPrompts.close();
    _stateChanged.close();
  }
}
