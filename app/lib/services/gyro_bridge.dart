import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class GyroSample {
  const GyroSample({
    required this.gx,
    required this.gy,
    required this.gz,
    required this.dt,
  });

  final double gx;
  final double gy;
  final double gz;
  final double dt;
}

class GyroBridge {
  GyroBridge._();

  static final GyroBridge instance = GyroBridge._();

  static const MethodChannel _ctrlChannel =
      MethodChannel('dev.ghost.ghost_app/gyro_ctrl');
  static const EventChannel _streamChannel =
      EventChannel('dev.ghost.ghost_app/gyro_stream');

  Stream<GyroSample>? _cachedStream;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<bool> hasGyroscope() async {
    if (!_isAndroid) return false;
    try {
      final ok = await _ctrlChannel.invokeMethod<bool>('hasGyroscope');
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Stream<GyroSample> get stream {
    if (!_isAndroid) return const Stream<GyroSample>.empty();
    return _cachedStream ??= _streamChannel
        .receiveBroadcastStream()
        .map((event) {
          final list = event as List<dynamic>;
          return GyroSample(
            gx: (list[0] as num).toDouble(),
            gy: (list[1] as num).toDouble(),
            gz: (list[2] as num).toDouble(),
            dt: (list[3] as num).toDouble(),
          );
        })
        .handleError((_) {});
  }
}
