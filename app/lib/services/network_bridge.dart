import 'dart:async';

import 'package:flutter/services.dart';

class NetworkBridge {
  NetworkBridge._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static final NetworkBridge instance = NetworkBridge._();

  static const MethodChannel _channel =
      MethodChannel('dev.ghost.ghost_app/network');

  final StreamController<void> _networkAvailable =
      StreamController<void>.broadcast();

  Stream<void> get onNetworkAvailable => _networkAvailable.stream;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'online') {
      _networkAvailable.add(null);
    }
    return null;
  }
}
