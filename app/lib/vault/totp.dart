import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

enum TotpAlgorithm { sha1, sha256, sha512 }

class TotpConfig {
  const TotpConfig({
    required this.secret,
    this.digits = 6,
    this.period = 30,
    this.algorithm = TotpAlgorithm.sha1,
    this.isSteam = false,
  });

  final Uint8List secret;
  final int digits;
  final int period;
  final TotpAlgorithm algorithm;
  final bool isSteam;
}

class TotpCode {
  const TotpCode({
    required this.code,
    required this.remainingSeconds,
    required this.period,
  });

  final String code;
  final int remainingSeconds;
  final int period;

  double get progress => period > 0 ? remainingSeconds / period : 0.0;
}

const String _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
const String _steamAlphabet = '23456789BCDFGHJKMNPQRTVWXY';

Uint8List? decodeBase32(String input) {
  final cleaned = input
      .toUpperCase()
      .replaceAll(RegExp(r'[\s\-=]'), '');
  if (cleaned.isEmpty) return null;

  var buffer = 0;
  var bitsLeft = 0;
  final out = <int>[];

  for (var i = 0; i < cleaned.length; i++) {
    final val = _base32Alphabet.indexOf(cleaned[i]);
    if (val < 0) return null;
    buffer = (buffer << 5) | val;
    bitsLeft += 5;
    if (bitsLeft >= 8) {
      bitsLeft -= 8;
      out.add((buffer >> bitsLeft) & 0xFF);
    }
  }

  if (out.isEmpty) return null;
  return Uint8List.fromList(out);
}

TotpConfig? parseTotp(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  final lower = trimmed.toLowerCase();

  // Bitwarden Steam Guard format: steam://<base32>
  if (lower.startsWith('steam://')) {
    final secretPart = trimmed.substring(8).split('?').first.trim();
    final secret = decodeBase32(secretPart);
    if (secret == null) return null;
    return TotpConfig(
      secret: secret,
      digits: 5,
      period: 30,
      algorithm: TotpAlgorithm.sha1,
      isSteam: true,
    );
  }

  // Standard otpauth:// URI
  if (lower.startsWith('otpauth://')) {
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.toLowerCase() != 'totp') {
      return null;
    }
    final secretParam = uri.queryParameters['secret'];
    if (secretParam == null || secretParam.trim().isEmpty) return null;
    final secret = decodeBase32(secretParam);
    if (secret == null) return null;

    final encoder = (uri.queryParameters['encoder'] ?? '').toLowerCase();
    final isSteam = encoder == 'steam';

    final rawDigits = int.tryParse(uri.queryParameters['digits'] ?? '');
    final digits = isSteam ? 5 : (rawDigits ?? 6).clamp(5, 10);

    final rawPeriod = int.tryParse(uri.queryParameters['period'] ?? '');
    final period = (rawPeriod ?? 30).clamp(1, 300);

    final algoParam = (uri.queryParameters['algorithm'] ?? 'SHA1').toUpperCase();
    final TotpAlgorithm algorithm;
    switch (algoParam) {
      case 'SHA256':
      case 'SHA-256':
        algorithm = TotpAlgorithm.sha256;
        break;
      case 'SHA512':
      case 'SHA-512':
        algorithm = TotpAlgorithm.sha512;
        break;
      case 'SHA1':
      case 'SHA-1':
      default:
        algorithm = TotpAlgorithm.sha1;
        break;
    }

    return TotpConfig(
      secret: secret,
      digits: digits,
      period: period,
      algorithm: algorithm,
      isSteam: isSteam,
    );
  }

  // Ignore other unknown URI schemes (e.g. otpauth-migration://)
  if (trimmed.contains('://')) {
    return null;
  }

  // Bare Base32 secret
  final secret = decodeBase32(trimmed);
  if (secret == null) return null;
  return TotpConfig(secret: secret);
}

TotpCode generateTotp(TotpConfig config, {DateTime? now}) {
  final utcNow = (now ?? DateTime.now()).toUtc();
  final unixSeconds = utcNow.millisecondsSinceEpoch ~/ 1000;
  final period = config.period.clamp(1, 300);
  final counter = unixSeconds ~/ period;
  final remaining = period - (unixSeconds % period);

  final counterBytes = ByteData(8)..setUint64(0, counter, Endian.big);

  final DartHmac hmac;
  switch (config.algorithm) {
    case TotpAlgorithm.sha1:
      hmac = const DartHmac(DartSha1());
      break;
    case TotpAlgorithm.sha256:
      hmac = const DartHmac(DartSha256());
      break;
    case TotpAlgorithm.sha512:
      hmac = const DartHmac(DartSha512());
      break;
  }

  final mac = hmac.calculateMacSync(
    counterBytes.buffer.asUint8List(),
    secretKeyData: SecretKeyData(config.secret),
    nonce: const [],
  );
  final digest = mac.bytes;
  final offset = digest[digest.length - 1] & 0x0F;
  var binCode = ((digest[offset] & 0x7F) << 24) |
      ((digest[offset + 1] & 0xFF) << 16) |
      ((digest[offset + 2] & 0xFF) << 8) |
      (digest[offset + 3] & 0xFF);

  final String code;
  if (config.isSteam) {
    final buf = StringBuffer();
    for (var i = 0; i < 5; i++) {
      buf.write(_steamAlphabet[binCode % _steamAlphabet.length]);
      binCode ~/= _steamAlphabet.length;
    }
    code = buf.toString();
  } else {
    var mod = 1;
    for (var i = 0; i < config.digits; i++) {
      mod *= 10;
    }
    code = (binCode % mod).toString().padLeft(config.digits, '0');
  }

  return TotpCode(
    code: code,
    remainingSeconds: remaining,
    period: period,
  );
}

String formatTotpForDisplay(String code) {
  if (code.length == 6) {
    return '${code.substring(0, 3)} ${code.substring(3)}';
  }
  if (code.length == 8) {
    return '${code.substring(0, 4)} ${code.substring(4)}';
  }
  return code;
}
