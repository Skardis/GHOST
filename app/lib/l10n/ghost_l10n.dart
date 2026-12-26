import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'translations/cs.dart';
import 'translations/de.dart';
import 'translations/en.dart';
import 'translations/es.dart';
import 'translations/fr.dart';
import 'translations/it.dart';
import 'translations/ja.dart';
import 'translations/ko.dart';
import 'translations/nl.dart';
import 'translations/pl.dart';
import 'translations/pt.dart';
import 'translations/ru.dart';
import 'translations/sk.dart';
import 'translations/uk.dart';
import 'translations/zh.dart';

class GhostLocaleOption {
  const GhostLocaleOption({
    required this.code,
    required this.nativeName,
    required this.englishName,
  });

  final String code;
  final String nativeName;
  final String englishName;
}

class GhostL10n {
  GhostL10n(this.locale);

  final Locale locale;

  static const List<Locale> supportedLocales = [
    Locale('en'),
    Locale('cs'),
    Locale('sk'),
    Locale('de'),
    Locale('pl'),
    Locale('es'),
    Locale('fr'),
    Locale('it'),
    Locale('pt'),
    Locale('nl'),
    Locale('uk'),
    Locale('ru'),
    Locale('ja'),
    Locale('zh'),
    Locale('ko'),
  ];

  static const List<GhostLocaleOption> localeOptions = [
    GhostLocaleOption(
      code: 'system',
      nativeName: 'System default',
      englishName: 'Automatic',
    ),
    GhostLocaleOption(code: 'en', nativeName: 'English', englishName: 'English'),
    GhostLocaleOption(code: 'cs', nativeName: 'Čeština', englishName: 'Czech'),
    GhostLocaleOption(
      code: 'sk',
      nativeName: 'Slovenčina',
      englishName: 'Slovak',
    ),
    GhostLocaleOption(code: 'de', nativeName: 'Deutsch', englishName: 'German'),
    GhostLocaleOption(code: 'pl', nativeName: 'Polski', englishName: 'Polish'),
    GhostLocaleOption(
      code: 'es',
      nativeName: 'Español',
      englishName: 'Spanish',
    ),
    GhostLocaleOption(
      code: 'fr',
      nativeName: 'Français',
      englishName: 'French',
    ),
    GhostLocaleOption(
      code: 'it',
      nativeName: 'Italiano',
      englishName: 'Italian',
    ),
    GhostLocaleOption(
      code: 'pt',
      nativeName: 'Português',
      englishName: 'Portuguese',
    ),
    GhostLocaleOption(
      code: 'nl',
      nativeName: 'Nederlands',
      englishName: 'Dutch',
    ),
    GhostLocaleOption(
      code: 'uk',
      nativeName: 'Українська',
      englishName: 'Ukrainian',
    ),
    GhostLocaleOption(
      code: 'ru',
      nativeName: 'Русский',
      englishName: 'Russian',
    ),
    GhostLocaleOption(code: 'ja', nativeName: '日本語', englishName: 'Japanese'),
    GhostLocaleOption(
      code: 'zh',
      nativeName: '简体中文',
      englishName: 'Chinese (Simplified)',
    ),
    GhostLocaleOption(code: 'ko', nativeName: '한국어', englishName: 'Korean'),
  ];

  static const Map<String, Map<String, String>> allTranslations = {
    'en': ghostStringsEn,
    'cs': ghostStringsCs,
    'sk': ghostStringsSk,
    'de': ghostStringsDe,
    'pl': ghostStringsPl,
    'es': ghostStringsEs,
    'fr': ghostStringsFr,
    'it': ghostStringsIt,
    'pt': ghostStringsPt,
    'nl': ghostStringsNl,
    'uk': ghostStringsUk,
    'ru': ghostStringsRu,
    'ja': ghostStringsJa,
    'zh': ghostStringsZh,
    'ko': ghostStringsKo,
  };

  static String labelForCode(String code) {
    return localeOptions
        .firstWhere(
          (o) => o.code == code,
          orElse: () => localeOptions.first,
        )
        .nativeName;
  }

  static const LocalizationsDelegate<GhostL10n> delegate =
      _GhostL10nDelegate();

  static GhostL10n of(BuildContext context) {
    return Localizations.of<GhostL10n>(context, GhostL10n) ??
        GhostL10n(const Locale('en'));
  }

  String t(String key, [Map<String, String>? params]) {
    final map = allTranslations[locale.languageCode] ?? ghostStringsEn;
    var text = map[key] ?? ghostStringsEn[key] ?? key;
    if (params != null) {
      params.forEach((k, v) {
        text = text.replaceAll('{$k}', v);
      });
    }
    return text;
  }
}

class _GhostL10nDelegate extends LocalizationsDelegate<GhostL10n> {
  const _GhostL10nDelegate();

  @override
  bool isSupported(Locale locale) =>
      GhostL10n.allTranslations.containsKey(locale.languageCode);

  @override
  Future<GhostL10n> load(Locale locale) =>
      SynchronousFuture<GhostL10n>(GhostL10n(locale));

  @override
  bool shouldReload(covariant LocalizationsDelegate<GhostL10n> old) => false;
}

extension GhostL10nContext on BuildContext {
  GhostL10n get l10n => GhostL10n.of(this);
}
