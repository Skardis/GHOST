import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../hid/keymap.dart';
import '../models/ghost_device.dart';
import '../protocol/crypto.dart';
import '../protocol/ghost_session.dart';

class GhostBleService {
  GhostBleService({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  static const _keyDeviceId = 'ghost_paired_device_id';
  static const _keyDeviceName = 'ghost_paired_device_name';
  static const _keyPairingKeyPrefix = 'ghost_psk_';

  final FlutterSecureStorage _secureStorage;

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rxChar;
  BluetoothCharacteristic? _txChar;
  StreamSubscription<BluetoothConnectionState>? _connStateSub;
  GhostSessionClient? _session;

  int _attPayloadSize = 20;
  bool _connected = false;
  bool _authenticated = false;
  bool _usbReady = false;

  bool get isConnected => _connected;
  bool get isAuthenticated => _authenticated;
  bool get isUsbReady => _usbReady;
  String? get connectedDeviceId => _device?.remoteId.str;
  String? get connectedDeviceName => _device?.platformName;

  final StreamController<void> _stateChanged = StreamController<void>.broadcast();
  Stream<void> get onStateChanged => _stateChanged.stream;

  Future<PairedGhostDevice?> getPairedDevice() async {
    final id = await _secureStorage.read(key: _keyDeviceId);
    final name = await _secureStorage.read(key: _keyDeviceName);
    if (id == null || id.isEmpty) return null;
    final psk = await _secureStorage.read(key: '$_keyPairingKeyPrefix$id');
    if (psk == null || psk.isEmpty) return null;
    return PairedGhostDevice(id: id, name: name ?? 'GHOST');
  }

  Future<void> forgetPairedDevice(String id) async {
    await disconnect();
    await _secureStorage.delete(key: _keyDeviceId);
    await _secureStorage.delete(key: _keyDeviceName);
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
        final name = r.advertisementData.advName.isNotEmpty
            ? r.advertisementData.advName
            : (r.device.platformName.isNotEmpty
                ? r.device.platformName
                : r.device.remoteId.str);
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

  Future<void> _connectRaw(String deviceId) async {
    await disconnect();

    final device = BluetoothDevice.fromId(deviceId);
    _device = device;

    await device.connect(timeout: const Duration(seconds: 12), autoConnect: false);
    _connected = true;

    _connStateSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected) {
        _cleanupConnection();
      }
    });

    if (Platform.isAndroid) {
      try {
        final mtu = await device.requestMtu(247);
        _attPayloadSize = (mtu - 3).clamp(20, 244);
      } catch (_) {
        _attPayloadSize = 20;
      }
    } else {
      _attPayloadSize = (device.mtuNow - 3).clamp(20, 244);
    }

    final services = await device.discoverServices();
    final ghostSvc = services.firstWhere(
      (s) => s.uuid.str.toLowerCase() == GhostProtoConst.serviceUuid,
      orElse: () => throw StateError('GHOST BLE service not found on device'),
    );

    _rxChar = ghostSvc.characteristics.firstWhere(
      (c) => c.uuid.str.toLowerCase() == GhostProtoConst.rxCharUuid,
      orElse: () => throw StateError('GHOST RX characteristic missing'),
    );
    _txChar = ghostSvc.characteristics.firstWhere(
      (c) => c.uuid.str.toLowerCase() == GhostProtoConst.txCharUuid,
      orElse: () => throw StateError('GHOST TX characteristic missing'),
    );

    await _txChar!.setNotifyValue(true);

    _session = GhostSessionClient(
      sendChunk: (chunk) async {
        final canWriteNoResp = _rxChar!.properties.writeWithoutResponse;
        await _rxChar!.write(chunk, withoutResponse: canWriteNoResp);
      },
      rxChunks: _txChar!.onValueReceived,
      getAttPayloadSize: () => _attPayloadSize,
    );
  }

  /// Pairs with [deviceId], invoking [onSasReady] with the 6-digit SAS code
  /// while waiting for the physical BOOT button press on the ESP32-S3.
  Future<void> pairAndSave({
    required String deviceId,
    required String deviceName,
    required void Function(String sasCode) onSasReady,
  }) async {
    await _connectRaw(deviceId);
    try {
      final psk = await _session!.pair(onSasReady: onSasReady);
      await _secureStorage.write(
        key: '$_keyPairingKeyPrefix$deviceId',
        value: base64Encode(psk),
      );
      await _secureStorage.write(key: _keyDeviceId, value: deviceId);
      await _secureStorage.write(key: _keyDeviceName, value: deviceName);

      // Authenticate immediately on the same connection
      await _session!.authenticate(psk);
      psk.fillRange(0, psk.length, 0);
      _authenticated = true;

      final ack = await _session!.ping();
      _usbReady = ack.usbReady;
      _stateChanged.add(null);
    } catch (e) {
      await disconnect();
      rethrow;
    }
  }

  /// Connects and authenticates with a previously paired GHOST device.
  Future<GhostAck> connectAndAuthenticate(String deviceId) async {
    final pskB64 = await _secureStorage.read(key: '$_keyPairingKeyPrefix$deviceId');
    if (pskB64 == null) {
      throw GhostNotPairedException();
    }
    final psk = Uint8List.fromList(base64Decode(pskB64));
    try {
      await _connectRaw(deviceId);
      await _session!.authenticate(psk);
      _authenticated = true;
      final ack = await _session!.ping();
      _usbReady = ack.usbReady;
      _stateChanged.add(null);
      return ack;
    } catch (e) {
      await disconnect();
      rethrow;
    } finally {
      psk.fillRange(0, psk.length, 0);
    }
  }

  Future<GhostAck> sendKeystrokes(
    List<HidKeystroke> keystrokes, {
    int delayMs = 12,
  }) async {
    final session = _session;
    if (session == null || !_authenticated) {
      throw StateError('Not connected to paired GHOST dongle');
    }
    final ack = await session.sendKeystrokes(keystrokes, delayMs: delayMs);
    _usbReady = ack.usbReady;
    _stateChanged.add(null);
    return ack;
  }

  Future<GhostAck> refreshStatus() async {
    final session = _session;
    if (session == null || !_authenticated) {
      throw StateError('Not connected');
    }
    final ack = await session.ping();
    _usbReady = ack.usbReady;
    _stateChanged.add(null);
    return ack;
  }

  Future<GhostAck?> abortTyping() async {
    final session = _session;
    if (session == null || !_authenticated) return null;
    return session.abort();
  }

  Future<void> disconnect() async {
    final dev = _device;
    _cleanupConnection();
    if (dev != null) {
      try {
        await dev.disconnect();
      } catch (_) {}
    }
  }

  void _cleanupConnection() {
    _connStateSub?.cancel();
    _connStateSub = null;
    _session?.dispose();
    _session = null;
    _rxChar = null;
    _txChar = null;
    _device = null;
    _connected = false;
    _authenticated = false;
    _usbReady = false;
    _stateChanged.add(null);
  }

  void dispose() {
    _cleanupConnection();
    _stateChanged.close();
  }
}
