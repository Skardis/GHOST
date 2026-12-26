import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/vault/totp.dart';

void main() {
  group('TOTP RFC 6238 official test vectors', () {
    // Secret strings from RFC 6238 Appendix B
    final secretSha1 = Uint8List.fromList(utf8.encode('12345678901234567890'));
    final secretSha256 =
        Uint8List.fromList(utf8.encode('12345678901234567890123456789012'));
    final secretSha512 = Uint8List.fromList(
      utf8.encode(
        '1234567890123456789012345678901234567890123456789012345678901234',
      ),
    );

    final vectors = [
      (ts: 59, sha1: '94287082', sha256: '46119246', sha512: '90693936'),
      (ts: 1111111109, sha1: '07081804', sha256: '68084774', sha512: '25091201'),
      (ts: 1111111111, sha1: '14050471', sha256: '67062674', sha512: '99943326'),
      (ts: 1234567890, sha1: '89005924', sha256: '91819424', sha512: '93441116'),
      (ts: 2000000000, sha1: '69279037', sha256: '90698825', sha512: '38618901'),
      (
        ts: 20000000000,
        sha1: '65353130',
        sha256: '77737706',
        sha512: '47863826',
      ),
    ];

    for (final v in vectors) {
      test('matches RFC 6238 vectors at unix=${v.ts}', () {
        final now = DateTime.fromMillisecondsSinceEpoch(v.ts * 1000, isUtc: true);
        expect(
          generateTotp(
            TotpConfig(secret: secretSha1, digits: 8, algorithm: TotpAlgorithm.sha1),
            now: now,
          ).code,
          v.sha1,
        );
        expect(
          generateTotp(
            TotpConfig(secret: secretSha256, digits: 8, algorithm: TotpAlgorithm.sha256),
            now: now,
          ).code,
          v.sha256,
        );
        expect(
          generateTotp(
            TotpConfig(secret: secretSha512, digits: 8, algorithm: TotpAlgorithm.sha512),
            now: now,
          ).code,
          v.sha512,
        );
      });
    }

    test('6-digit SHA1 code and remainingSeconds calculation', () {
      final now = DateTime.fromMillisecondsSinceEpoch(59 * 1000, isUtc: true);
      final res = generateTotp(
        TotpConfig(secret: secretSha1, digits: 6, period: 30),
        now: now,
      );
      expect(res.code, '287082');
      expect(res.remainingSeconds, 1);
      expect(formatTotpForDisplay(res.code), '287 082');
    });
  });

  group('parseTotp', () {
    test('parses bare Base32 secret with spaces, lowercase, and hyphens', () {
      final cfg = parseTotp('jbsw-y3dp ee==');
      expect(cfg, isNotNull);
      expect(utf8.decode(cfg!.secret), 'Hello!');
      expect(cfg.digits, 6);
      expect(cfg.period, 30);
      expect(cfg.algorithm, TotpAlgorithm.sha1);
      expect(cfg.isSteam, isFalse);
    });

    test('parses otpauth://totp URI with custom algorithm, digits, and period', () {
      final cfg = parseTotp(
        'otpauth://totp/Example:alice@example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Example&algorithm=SHA256&digits=8&period=60',
      );
      expect(cfg, isNotNull);
      expect(cfg!.algorithm, TotpAlgorithm.sha256);
      expect(cfg.digits, 8);
      expect(cfg.period, 60);
      expect(cfg.isSteam, isFalse);
      expect(formatTotpForDisplay('12345678'), '1234 5678');
    });

    test('parses Steam Guard steam:// and encoder=steam URIs', () {
      final cfg1 = parseTotp('steam://GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
      final cfg2 = parseTotp(
        'otpauth://totp/Steam:user?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&encoder=steam',
      );
      expect(cfg1, isNotNull);
      expect(cfg2, isNotNull);
      expect(cfg1!.isSteam, isTrue);
      expect(cfg2!.isSteam, isTrue);
      final now = DateTime.fromMillisecondsSinceEpoch(1234567890 * 1000, isUtc: true);
      final code1 = generateTotp(cfg1, now: now).code;
      final code2 = generateTotp(cfg2, now: now).code;
      expect(code1, code2);
      expect(code1.length, 5);
      expect(RegExp(r'^[23456789BCDFGHJKMNPQRTVWXY]{5}$').hasMatch(code1), isTrue);
    });

    test('returns null for HOTP, invalid Base32, or unknown URI schemes', () {
      expect(parseTotp('otpauth://hotp/Test?secret=JBSWY3DPEHPK3PXP&counter=1'), isNull);
      expect(parseTotp('otpauth-migration://offline?data=abc'), isNull);
      expect(parseTotp('NOT!VALID!BASE32'), isNull);
      expect(parseTotp('   '), isNull);
      expect(parseTotp(null), isNull);
    });
  });
}
