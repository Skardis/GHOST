import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/l10n/ghost_l10n.dart';
import 'package:ghost_app/models/app_settings.dart';

Set<String> _extractPlaceholders(String value) {
  final re = RegExp(r'\{([a-zA-Z0-9_]+)\}');
  return re.allMatches(value).map((m) => m.group(1)!).toSet();
}

void main() {
  group('GhostL10n parity', () {
    test('all supported locales are registered in allTranslations and options', () {
      final supportedCodes =
          GhostL10n.supportedLocales.map((l) => l.languageCode).toSet();
      expect(supportedCodes.length, 15);
      expect(GhostL10n.allTranslations.keys.toSet(), supportedCodes);
      expect(
        GhostL10n.localeOptions.map((o) => o.code).toSet(),
        {'system', ...supportedCodes},
      );
      expect(AppSettings.supportedLocaleCodes.toSet(), supportedCodes);
    });

    test('all 14 translations match English keys, non-empty values, and placeholders', () {
      final en = GhostL10n.allTranslations['en']!;
      expect(en, isNotEmpty);

      for (final entry in GhostL10n.allTranslations.entries) {
        final code = entry.key;
        final map = entry.value;

        final missing = en.keys.toSet().difference(map.keys.toSet());
        final extra = map.keys.toSet().difference(en.keys.toSet());
        expect(missing, isEmpty, reason: 'Locale "$code" is missing keys: $missing');
        expect(extra, isEmpty, reason: 'Locale "$code" has extra keys: $extra');

        for (final key in en.keys) {
          final enVal = en[key]!;
          final locVal = map[key]!;
          expect(
            locVal.trim(),
            isNotEmpty,
            reason: 'Locale "$code" has empty translation for "$key"',
          );
          expect(
            _extractPlaceholders(locVal),
            _extractPlaceholders(enVal),
            reason:
                'Locale "$code" placeholder mismatch for "$key": "$locVal" vs "$enVal"',
          );
        }
      }
    });
  });

  group('GhostL10n lookup & fallback', () {
    test('interpolates placeholders and falls back cleanly', () {
      final cs = GhostL10n(const Locale('cs'));
      final slots = cs.t('phones_slots_used', {'count': '3', 'max': '60'});
      expect(slots, contains('3'));
      expect(slots, contains('60'));

      final missing = cs.t('nonexistent_key_xyz');
      expect(missing, 'nonexistent_key_xyz');

      final unsupported = GhostL10n(const Locale('zz'));
      expect(unsupported.t('nav_settings'), 'Settings');
    });

    test('AppSettings.normalizeLocaleCode validates codes', () {
      expect(AppSettings.normalizeLocaleCode('system'), 'system');
      expect(AppSettings.normalizeLocaleCode('CS'), 'cs');
      for (final code in AppSettings.supportedLocaleCodes) {
        expect(AppSettings.normalizeLocaleCode(code), code);
      }
      expect(AppSettings.normalizeLocaleCode('invalid'), 'system');
      expect(AppSettings.normalizeLocaleCode(''), 'system');
      expect(AppSettings.normalizeLocaleCode(null), 'system');
    });
  });
}
