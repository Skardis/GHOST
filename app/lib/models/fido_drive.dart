import 'dart:convert';
import 'dart:typed_data';

enum FidoAction {
  makeCredential(1, 'Register Passkey'),
  getAssertion(2, 'Sign In (Passkey / U2F)'),
  reset(3, 'Reset Security Key'),
  dismiss(4, 'Dismiss');

  const FidoAction(this.code, this.title);
  final int code;
  final String title;

  static FidoAction fromCode(int code) {
    return FidoAction.values.firstWhere(
      (e) => e.code == code,
      orElse: () => FidoAction.getAssertion,
    );
  }
}

class FidoPromptEvent {
  const FidoPromptEvent({
    required this.deviceId,
    required this.deviceName,
    required this.action,
    required this.rpId,
    required this.userName,
    this.uvRequired = false,
  });

  final String deviceId;
  final String deviceName;
  final FidoAction action;
  final String rpId;
  final String userName;
  final bool uvRequired;
}

class FidoInfo {
  const FidoInfo({
    required this.residentCount,
    required this.maxResident,
    required this.signCounter,
    this.pinSet = false,
    this.pinRetries = 8,
    this.biometricUvEnabled = true,
  });

  final int residentCount;
  final int maxResident;
  final int signCounter;
  final bool pinSet;
  final int pinRetries;
  final bool biometricUvEnabled;
}

class OtaInfo {
  const OtaInfo({
    required this.otaSupported,
    required this.activeSlot,
    required this.boardId,
    required this.maxSlotSize,
    required this.fwMajor,
    required this.fwMinor,
    this.fwPatch = 0,
    this.minAppMajor = 0,
    this.minAppMinor = 0,
    this.minAppPatch = 0,
  });

  final bool otaSupported;
  final int activeSlot;
  final int boardId;
  final int maxSlotSize;
  final int fwMajor;
  final int fwMinor;
  final int fwPatch;
  final int minAppMajor;
  final int minAppMinor;
  final int minAppPatch;

  String get fwVersionString => '$fwMajor.$fwMinor.$fwPatch';

  String get boardName {
    switch (boardId) {
      case 0:
        return 'ESP32-S3-DevKitC-1';
      case 1:
        return 'ESP32-S3-Zero';
      case 2:
        return 'ESP32-S3 SuperMini';
      case 3:
        return 'LILYGO T-Dongle-S3';
      case 4:
        return 'ThingPulse Pendrive S3';
      default:
        return 'ESP32-S3 (Board #$boardId)';
    }
  }

  String get slotName {
    if (activeSlot == 0) return 'ota_0';
    if (activeSlot == 1) return 'ota_1';
    return 'none';
  }
}

class FidoResidentCred {
  const FidoResidentCred({
    required this.slot,
    required this.rpIdHash,
    required this.credNonce,
    required this.userId,
    required this.rpId,
    required this.userName,
  });

  final int slot;
  final Uint8List rpIdHash;
  final Uint8List credNonce;
  final Uint8List userId;
  final String rpId;
  final String userName;

  Map<String, dynamic> toJson() => {
        'slot': slot,
        'rpIdHash': base64Encode(rpIdHash),
        'credNonce': base64Encode(credNonce),
        'userId': base64Encode(userId),
        'rpId': rpId,
        'userName': userName,
      };

  static FidoResidentCred fromJson(Map<String, dynamic> json) {
    final rpIdHash = Uint8List.fromList(base64Decode(json['rpIdHash'] as String));
    final credNonce = Uint8List.fromList(base64Decode(json['credNonce'] as String));
    final userId = Uint8List.fromList(base64Decode(json['userId'] as String));
    if (rpIdHash.length != 32 || credNonce.length != 16 || userId.length > 32) {
      throw const FormatException('Invalid resident credential entry');
    }
    return FidoResidentCred(
      slot: (json['slot'] as num?)?.toInt() ?? 0,
      rpIdHash: rpIdHash,
      credNonce: credNonce,
      userId: userId,
      rpId: (json['rpId'] as String?) ?? '',
      userName: (json['userName'] as String?) ?? '',
    );
  }
}

class FidoBackupState {
  const FidoBackupState({
    required this.masterSecret,
    required this.signCounter,
  });

  final Uint8List masterSecret;
  final int signCounter;
}

class ResetDongleFlags {
  static const int pairing = 0x01;
  static const int led = 0x02;
  static const int fido = 0x04;
  static const int storage = 0x08;
  static const int all = pairing | led | fido | storage;
}

enum DriveMode {
  off(0, 'Off'),
  internalFlash(1, 'Internal'),
  directWifi(2, 'Direct Wi-Fi');

  const DriveMode(this.code, this.label);
  final int code;
  final String label;

  static DriveMode fromCode(int code) {
    return DriveMode.values.firstWhere(
      (e) => e.code == code,
      orElse: () => DriveMode.off,
    );
  }
}

class DriveState {
  const DriveState({
    required this.mode,
    required this.mounted,
    required this.wifiReady,
    required this.diskSectors,
    required this.ssid,
    required this.pass,
    required this.token,
  });

  final DriveMode mode;
  final bool mounted;
  final bool wifiReady;
  final int diskSectors;
  final String ssid;
  final String pass;
  final Uint8List token;

  int get sizeMb => (diskSectors * 512) ~/ (1024 * 1024);
}
