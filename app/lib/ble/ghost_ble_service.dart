import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../hid/keymap.dart';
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
    required this.attPayloadSize,
  });

  final BluetoothDevice device;
  final BluetoothCharacteristic rxChar;
  final BluetoothCharacteristic txChar;
  final GhostSessionClient session;
  final StreamSubscription<BluetoothConnectionState> connStateSub;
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

  final StreamController<void> _stateChanged = StreamController<void>.broadcast();
  Stream<void> get onStateChanged => _stateChanged.stream;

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

  Future<_DongleConn> _connectRaw(String deviceId) async {
    await disconnectDevice(deviceId);

    final device = BluetoothDevice.fromId(deviceId);
    await device.connect(timeout: const Duration(seconds: 12), autoConnect: false);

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
      sendChunk: (chunk) async {
        final canWriteNoResp = rxChar.properties.writeWithoutResponse;
        await rxChar.write(chunk, withoutResponse: canWriteNoResp);
      },
      rxChunks: txChar.onValueReceived,
      getAttPayloadSize: () => attPayloadSize,
    );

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
      attPayloadSize: attPayloadSize,
    );
    _connections[deviceId] = conn;
    return conn;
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
      final conn = await _connectRaw(deviceId);
      await conn.session.authenticate(psk);
      conn.authenticated = true;
      final ack = await conn.session.ping();
      conn.usbReady = ack.usbReady;
      return ack;
    } catch (e) {
      await disconnectDevice(deviceId);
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
          final ack = await conn.session.setLedConfig(config);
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

  Future<void> disconnectDevice(String deviceId) async {
    final conn = _connections[deviceId];
    _cleanupConnection(deviceId);
    if (conn != null) {
      try {
        await conn.device.disconnect();
      } catch (_) {}
    }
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
    conn.session.dispose();
    _stateChanged.add(null);
  }

  void dispose() {
    for (final id in _connections.keys.toList()) {
      _cleanupConnection(id);
    }
    _stateChanged.close();
  }
}
