import '../protocol/ghost_session.dart';

class PairedGhostDevice {
  const PairedGhostDevice({
    required this.id,
    required this.bleName,
    this.alias,
  });

  final String id;
  final String bleName;
  final String? alias;

  String get displayName {
    final trimmed = alias?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return trimmed;
    }
    return bleName;
  }

  PairedGhostDevice copyWith({
    String? id,
    String? bleName,
    String? alias,
    bool clearAlias = false,
  }) {
    return PairedGhostDevice(
      id: id ?? this.id,
      bleName: bleName ?? this.bleName,
      alias: clearAlias ? null : (alias ?? this.alias),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'bleName': bleName,
        if (alias != null && alias!.trim().isNotEmpty) 'alias': alias!.trim(),
      };

  factory PairedGhostDevice.fromJson(Map<String, dynamic> json) {
    return PairedGhostDevice(
      id: json['id'] as String,
      bleName: (json['bleName'] as String?) ?? 'GHOST',
      alias: json['alias'] as String?,
    );
  }
}

class DiscoveredGhostDevice {
  const DiscoveredGhostDevice({
    required this.id,
    required this.name,
    required this.rssi,
  });

  final String id;
  final String name;
  final int rssi;
}

class DongleRuntimeState {
  const DongleRuntimeState({
    this.connected = false,
    this.authenticated = false,
    this.usbReady = false,
    this.connecting = false,
  });

  final bool connected;
  final bool authenticated;
  final bool usbReady;
  final bool connecting;

  DongleRuntimeState copyWith({
    bool? connected,
    bool? authenticated,
    bool? usbReady,
    bool? connecting,
  }) {
    return DongleRuntimeState(
      connected: connected ?? this.connected,
      authenticated: authenticated ?? this.authenticated,
      usbReady: usbReady ?? this.usbReady,
      connecting: connecting ?? this.connecting,
    );
  }
}

class DongleSendResult {
  const DongleSendResult({
    required this.deviceId,
    required this.deviceName,
    this.ack,
    this.error,
  });

  final String deviceId;
  final String deviceName;
  final GhostAck? ack;
  final String? error;

  bool get ok => error == null && ack?.status == GhostAckStatus.ok;
}
