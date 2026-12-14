import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'fat_fs.dart';

class FileSectorStore implements SectorStore {
  FileSectorStore(this.file, this.totalSectors);

  final File file;
  final int totalSectors;

  RandomAccessFile? _raf;
  Future<void> _ioChain = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _ioChain = _ioChain.then((_) async {
      try {
        final res = await action();
        if (!completer.isCompleted) completer.complete(res);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<RandomAccessFile> _ensureOpen() async {
    if (_raf != null) return _raf!;
    if (!await file.exists()) {
      await file.create(recursive: true);
    }
    final raf = await file.open(mode: FileMode.append);
    final expectedLen = totalSectors * 512;
    final currentLen = await raf.length();
    if (currentLen != expectedLen) {
      if (currentLen < expectedLen) {
        await raf.setPosition(expectedLen - 1);
        await raf.writeByte(0);
      } else {
        await raf.truncate(expectedLen);
      }
    }
    _raf = raf;
    return raf;
  }

  @override
  Future<Uint8List> readSector(int lba) => readSectors(lba, 1);

  Future<Uint8List> readSectors(int lba, int count) {
    return _serialized(() async {
      if (lba < 0 || count <= 0 || lba + count > totalSectors) {
        throw RangeError('Sector range [$lba + $count] out of bounds ($totalSectors)');
      }
      final raf = await _ensureOpen();
      await raf.setPosition(lba * 512);
      final bytes = await raf.read(count * 512);
      if (bytes.length == count * 512) {
        return bytes;
      }
      final padded = Uint8List(count * 512);
      padded.setRange(0, bytes.length, bytes);
      return padded;
    });
  }

  @override
  Future<void> writeSector(int lba, Uint8List sector512) {
    if (sector512.length != 512) {
      throw ArgumentError('Sector must be 512 bytes');
    }
    return writeSectors(lba, 1, sector512);
  }

  Future<void> writeSectors(int lba, int count, Uint8List data) {
    return _serialized(() async {
      if (lba < 0 || count <= 0 || lba + count > totalSectors) {
        throw RangeError('Sector range [$lba + $count] out of bounds ($totalSectors)');
      }
      if (data.length != count * 512) {
        throw ArgumentError('Expected ${count * 512} bytes, got ${data.length}');
      }
      final raf = await _ensureOpen();
      await raf.setPosition(lba * 512);
      await raf.writeFrom(data);
    });
  }

  Future<void> close() async {
    await _serialized(() async {
      final r = _raf;
      _raf = null;
      if (r != null) {
        await r.flush();
        await r.close();
      }
    });
  }
}

class WifiBridgeClient extends ChangeNotifier {
  FileSectorStore? _store;
  Socket? _socket;
  bool _running = false;
  bool _connected = false;
  bool _shouldStayConnected = false;
  bool _reconnecting = false;
  int _bytesRx = 0;
  int _bytesTx = 0;
  String? _lastError;
  String _lastHost = '192.168.4.1';
  int _lastPort = 7777;
  Uint8List? _lastToken;

  bool get isRunning => _running;
  bool get isConnected => _connected;
  int get bytesRx => _bytesRx;
  int get bytesTx => _bytesTx;
  String? get lastError => _lastError;
  FileSectorStore? get store => _store;

  FatVolume? createFatVolume() {
    final s = _store;
    return s == null ? null : FatVolume(s);
  }

  Future<void> ensureImageFormatted({
    required File imageFile,
    required int totalSectors,
    bool force = false,
  }) async {
    await stop();
    final store = FileSectorStore(imageFile, totalSectors);
    _store = store;
    final vol = FatVolume(store);
    var needsFormat = force;
    if (!needsFormat) {
      try {
        final bpb = await vol.mount();
        if (bpb.totSec != totalSectors) {
          needsFormat = true;
        }
      } catch (_) {
        needsFormat = true;
      }
    }
    if (needsFormat) {
      await FatVolume.formatFat32(store, totalSectors: totalSectors);
    }
    notifyListeners();
  }

  Future<void> start({
    required File imageFile,
    required int totalSectors,
    required Uint8List token,
    String host = '192.168.4.1',
    int port = 7777,
  }) async {
    await ensureImageFormatted(imageFile: imageFile, totalSectors: totalSectors);
    final store = _store!;

    _shouldStayConnected = true;
    _lastHost = host;
    _lastPort = port;
    _lastToken = Uint8List.fromList(token);

    _running = true;
    _connected = false;
    _bytesRx = 0;
    _bytesTx = 0;
    _lastError = null;
    notifyListeners();

    await _connectAndAuthenticate(store, maxAttempts: 25);
  }

  Future<void> _connectAndAuthenticate(
    FileSectorStore store, {
    required int maxAttempts,
  }) async {
    final token = _lastToken;
    if (token == null || token.length < 16) {
      throw StateError('Missing Wi-Fi bridge token');
    }

    Socket? sock;
    for (var attempt = 0;
        attempt < maxAttempts && _shouldStayConnected && _store == store;
        attempt++) {
      try {
        sock = await Socket.connect(
          _lastHost,
          _lastPort,
          timeout: const Duration(milliseconds: 1200),
        );
        break;
      } catch (e) {
        _lastError = e.toString();
        if (attempt + 1 < maxAttempts) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    }

    if (sock == null || !_shouldStayConnected || _store != store) {
      if (sock != null) {
        try {
          sock.destroy();
        } catch (_) {}
      }
      if (!(_shouldStayConnected && _store == store)) {
        _running = false;
        _connected = false;
        notifyListeners();
        return;
      }
      _running = false;
      _connected = false;
      notifyListeners();
      throw StateError(_lastError ?? 'Could not reach GHOST Wi-Fi bridge');
    }

    _socket = sock;
    sock.setOption(SocketOption.tcpNoDelay, true);

    final reader = _SocketReader(sock);
    try {
      // Authenticate: b"GHBR" + 16-byte token
      final auth = Uint8List(20);
      auth.setRange(0, 4, 'GHBR'.codeUnits);
      auth.setRange(4, 20, token.sublist(0, 16));
      sock.add(auth);
      await sock.flush();

      final okRsp = await reader.readExact(4).timeout(const Duration(seconds: 5));
      if (okRsp[0] != 0x4F || okRsp[1] != 0x4B) {
        throw const FormatException('Wi-Fi bridge rejected token');
      }

      _running = true;
      _connected = true;
      _lastError = null;
      notifyListeners();

      unawaited(_serveLoop(sock, reader, store));
    } catch (e) {
      _lastError = e.toString();
      await reader.close();
      await sock.close().catchError((_) {});
      if (_socket == sock) _socket = null;
      _connected = false;
      notifyListeners();
      rethrow;
    }
  }

  Future<void> _reconnectLoop(FileSectorStore store) async {
    if (_reconnecting) return;
    _reconnecting = true;
    try {
      for (var i = 0; i < 15 && _shouldStayConnected && _store == store; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (!_shouldStayConnected || _store != store) return;
        try {
          await _connectAndAuthenticate(store, maxAttempts: 1);
          return;
        } catch (e) {
          _lastError = e.toString();
          notifyListeners();
        }
      }
      if (_shouldStayConnected && _store == store) {
        _running = false;
        _connected = false;
        notifyListeners();
      }
    } finally {
      _reconnecting = false;
    }
  }

  Future<void> _serveLoop(
    Socket sock,
    _SocketReader reader,
    FileSectorStore store,
  ) async {
    try {
      while (_running) {
        final hdr = await reader.readExactOrNull(7);
        if (hdr == null) break;
        final op = hdr[0];
        final bd = ByteData.sublistView(hdr);
        final lba = bd.getUint32(1, Endian.little);
        final count = bd.getUint16(5, Endian.little);
        if (count == 0 || count > 8) {
          sock.add([0x01]);
          await sock.flush();
          continue;
        }

        if (op == 0x01) {
          // READ(lba, count)
          try {
            final data = await store.readSectors(lba, count);
            final reply = BytesBuilder(copy: false)
              ..addByte(0x00)
              ..add(data);
            sock.add(reply.takeBytes());
            await sock.flush();
            _bytesTx += data.length;
            notifyListeners();
          } catch (_) {
            sock.add([0x01]);
            await sock.flush();
          }
        } else if (op == 0x02) {
          // WRITE(lba, count, data)
          final data = await reader.readExact(count * 512);
          try {
            await store.writeSectors(lba, count, data);
            sock.add([0x00]);
            await sock.flush();
            _bytesRx += data.length;
            notifyListeners();
          } catch (_) {
            sock.add([0x01]);
            await sock.flush();
          }
        } else {
          break;
        }
      }
    } catch (e) {
      _lastError = e.toString();
    } finally {
      _connected = false;
      await reader.close();
      try {
        sock.destroy();
      } catch (_) {}
      if (_socket == sock) _socket = null;
      if (_shouldStayConnected && _store == store) {
        unawaited(_reconnectLoop(store));
      } else {
        _running = false;
      }
      notifyListeners();
    }
  }

  Future<void> stop() async {
    _shouldStayConnected = false;
    _running = false;
    _connected = false;
    final sock = _socket;
    _socket = null;
    if (sock != null) {
      try {
        sock.destroy();
      } catch (_) {}
    }
    final store = _store;
    _store = null;
    if (store != null) {
      await store.close();
    }
    notifyListeners();
  }
}

class _SocketReader {
  _SocketReader(Socket socket) {
    _sub = socket.listen(
      (chunk) {
        _buf.addAll(chunk);
        _wake();
      },
      onError: (Object err) {
        _err = err;
        _closed = true;
        _wake();
      },
      onDone: () {
        _closed = true;
        _wake();
      },
    );
  }

  late final StreamSubscription<Uint8List> _sub;
  final List<int> _buf = [];
  Completer<void>? _waiter;
  bool _closed = false;
  Object? _err;

  void _wake() {
    final w = _waiter;
    if (w != null && !w.isCompleted) {
      _waiter = null;
      w.complete();
    }
  }

  Future<Uint8List> readExact(int len) async {
    final res = await readExactOrNull(len);
    if (res == null) {
      throw _err ?? const SocketException('Socket closed cleanly');
    }
    return res;
  }

  Future<Uint8List?> readExactOrNull(int len) async {
    while (_buf.length < len) {
      if (_closed) return null;
      _waiter ??= Completer<void>();
      await _waiter!.future;
    }
    final out = Uint8List.fromList(_buf.sublist(0, len));
    _buf.removeRange(0, len);
    return out;
  }

  Future<void> close() async {
    _closed = true;
    _wake();
    await _sub.cancel();
  }
}
