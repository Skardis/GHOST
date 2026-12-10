// Extensible USB HID Keyboard Layout Engine for GHOST.
//
// Built-in profiles:
// - US QWERTY (`us`)
// - Czech QWERTZ (`cz_qwertz`)
// - Czech QWERTY (`cz_qwerty`)
// - Czech Programmers (`cz_prog`)
// - Slovak QWERTZ (`sk_qwertz`)
// - German QWERTZ (`de_qwertz`)
// - UK QWERTY (`gb`)
//
// Plus dynamic profiles imported from upstream XKB (`xkeyboard-config`) or custom JSON.

class HidModifiers {
  static const int none = 0x00;
  static const int leftCtrl = 0x01;
  static const int leftShift = 0x02;
  static const int leftAlt = 0x04;
  static const int rightAlt = 0x40; // AltGr
  static const int shiftAltGr = 0x42; // Left Shift + AltGr
  static const int pause = 0xFF; // GHOST protocol sleep: keycode * 10 ms
}

class HidKeystroke {
  const HidKeystroke(this.modifier, this.keycode);

  final int modifier;
  final int keycode;

  static HidKeystroke pauseMs(int ms) {
    final ticks = (ms / 10).round().clamp(1, 255);
    return HidKeystroke(HidModifiers.pause, ticks);
  }

  List<int> toJson() => [modifier, keycode];

  factory HidKeystroke.fromJson(List<dynamic> json) {
    return HidKeystroke(
      (json[0] as num).toInt(),
      (json[1] as num).toInt(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is HidKeystroke &&
      other.modifier == modifier &&
      other.keycode == keycode;

  @override
  int get hashCode => Object.hash(modifier, keycode);

  @override
  String toString() =>
      'HidKeystroke(0x${modifier.toRadixString(16)}, 0x${keycode.toRadixString(16)})';
}

class EncodedKeystrokes {
  const EncodedKeystrokes(this.keystrokes, this.unmappableChars);

  final List<HidKeystroke> keystrokes;
  final List<String> unmappableChars;

  bool get hasUnmappable => unmappableChars.isNotEmpty;
}

class KeyboardLayoutProfile {
  const KeyboardLayoutProfile({
    required this.id,
    required this.name,
    required this.shortLabel,
    required this.map,
    this.isBuiltIn = false,
    this.sourceLabel,
  });

  final String id;
  final String name;
  final String shortLabel;
  final Map<String, List<HidKeystroke>> map;
  final bool isBuiltIn;
  final String? sourceLabel;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'shortLabel': shortLabel,
        if (sourceLabel != null) 'sourceLabel': sourceLabel,
        'map': map.map(
          (k, v) => MapEntry(k, v.map((ks) => ks.toJson()).toList()),
        ),
      };

  factory KeyboardLayoutProfile.fromJson(Map<String, dynamic> json) {
    final rawMap = json['map'] as Map<String, dynamic>;
    final parsedMap = <String, List<HidKeystroke>>{};
    for (final entry in rawMap.entries) {
      final list = entry.value as List<dynamic>;
      parsedMap[entry.key] = list
          .map((e) => HidKeystroke.fromJson(e as List<dynamic>))
          .toList();
    }
    final name = (json['name'] as String?)?.trim() ?? 'Custom';
    final shortLabel =
        (json['shortLabel'] as String?)?.trim() ?? name.toUpperCase();
    return KeyboardLayoutProfile(
      id: (json['id'] as String).trim(),
      name: name,
      shortLabel: shortLabel,
      map: parsedMap,
      isBuiltIn: false,
      sourceLabel: json['sourceLabel'] as String?,
    );
  }
}

class HidKeymap {
  static const HidKeystroke tab = HidKeystroke(0, 0x2B);
  static const HidKeystroke enter = HidKeystroke(0, 0x28);

  /// Encodes arbitrary text into USB HID keystroke pairs for [layout].
  static EncodedKeystrokes encodeText(
    String text,
    KeyboardLayoutProfile layout, {
    bool pressEnter = false,
  }) {
    final out = <HidKeystroke>[];
    final unmappable = <String>[];

    for (final rune in text.runes) {
      final ch = String.fromCharCode(rune);
      final mapped = layout.map[ch];
      if (mapped == null) {
        if (!unmappable.contains(ch)) {
          unmappable.add(ch);
        }
      } else {
        out.addAll(mapped);
      }
    }

    if (pressEnter) {
      out.add(enter);
    }

    return EncodedKeystrokes(out, unmappable);
  }

  /// Encodes `username + Tab + pause(200ms) + password (+ Enter)`.
  static EncodedKeystrokes encodeLoginSequence({
    required String username,
    required String password,
    required KeyboardLayoutProfile layout,
    bool pressEnter = true,
    int tabPauseMs = 200,
  }) {
    final userRes = encodeText(username, layout);
    final passRes = encodeText(password, layout, pressEnter: pressEnter);

    final out = <HidKeystroke>[
      ...userRes.keystrokes,
      tab,
      HidKeystroke.pauseMs(tabPauseMs),
      ...passRes.keystrokes,
    ];

    final unmappable = <String>{
      ...userRes.unmappableChars,
      ...passRes.unmappableChars,
    }.toList();

    return EncodedKeystrokes(out, unmappable);
  }
}

class BuiltInLayouts {
  static const int _shift = HidModifiers.leftShift;
  static const int _altGr = HidModifiers.rightAlt;

  static const List<String> defaultEnabledIds = ['us', 'cz_qwertz'];

  static Map<String, List<HidKeystroke>> _azBase({bool qwertz = false}) {
    final m = <String, List<HidKeystroke>>{
      ' ': const [HidKeystroke(0, 0x2C)],
      '\t': const [HidKeystroke(0, 0x2B)],
      '\n': const [HidKeystroke(0, 0x28)],
      '\r': const [HidKeystroke(0, 0x28)],
    };
    for (var i = 0; i < 26; i++) {
      final lower = String.fromCharCode(97 + i);
      final upper = String.fromCharCode(65 + i);
      final code = 0x04 + i;
      m[lower] = [HidKeystroke(0, code)];
      m[upper] = [HidKeystroke(_shift, code)];
    }
    if (qwertz) {
      m['y'] = const [HidKeystroke(0, 0x1D)];
      m['Y'] = const [HidKeystroke(_shift, 0x1D)];
      m['z'] = const [HidKeystroke(0, 0x1C)];
      m['Z'] = const [HidKeystroke(_shift, 0x1C)];
    }
    return m;
  }

  static final KeyboardLayoutProfile usQwerty = KeyboardLayoutProfile(
    id: 'us',
    name: 'US QWERTY',
    shortLabel: 'US',
    isBuiltIn: true,
    map: {
      ..._azBase(),
      '1': const [HidKeystroke(0, 0x1E)],
      '!': const [HidKeystroke(_shift, 0x1E)],
      '2': const [HidKeystroke(0, 0x1F)],
      '@': const [HidKeystroke(_shift, 0x1F)],
      '3': const [HidKeystroke(0, 0x20)],
      '#': const [HidKeystroke(_shift, 0x20)],
      '4': const [HidKeystroke(0, 0x21)],
      r'$': const [HidKeystroke(_shift, 0x21)],
      '5': const [HidKeystroke(0, 0x22)],
      '%': const [HidKeystroke(_shift, 0x22)],
      '6': const [HidKeystroke(0, 0x23)],
      '^': const [HidKeystroke(_shift, 0x23)],
      '7': const [HidKeystroke(0, 0x24)],
      '&': const [HidKeystroke(_shift, 0x24)],
      '8': const [HidKeystroke(0, 0x25)],
      '*': const [HidKeystroke(_shift, 0x25)],
      '9': const [HidKeystroke(0, 0x26)],
      '(': const [HidKeystroke(_shift, 0x26)],
      '0': const [HidKeystroke(0, 0x27)],
      ')': const [HidKeystroke(_shift, 0x27)],
      '-': const [HidKeystroke(0, 0x2D)],
      '_': const [HidKeystroke(_shift, 0x2D)],
      '=': const [HidKeystroke(0, 0x2E)],
      '+': const [HidKeystroke(_shift, 0x2E)],
      '[': const [HidKeystroke(0, 0x2F)],
      '{': const [HidKeystroke(_shift, 0x2F)],
      ']': const [HidKeystroke(0, 0x30)],
      '}': const [HidKeystroke(_shift, 0x30)],
      '\\': const [HidKeystroke(0, 0x31)],
      '|': const [HidKeystroke(_shift, 0x31)],
      ';': const [HidKeystroke(0, 0x33)],
      ':': const [HidKeystroke(_shift, 0x33)],
      '\'': const [HidKeystroke(0, 0x34)],
      '"': const [HidKeystroke(_shift, 0x34)],
      '`': const [HidKeystroke(0, 0x35)],
      '~': const [HidKeystroke(_shift, 0x35)],
      ',': const [HidKeystroke(0, 0x36)],
      '<': const [HidKeystroke(_shift, 0x36)],
      '.': const [HidKeystroke(0, 0x37)],
      '>': const [HidKeystroke(_shift, 0x37)],
      '/': const [HidKeystroke(0, 0x38)],
      '?': const [HidKeystroke(_shift, 0x38)],
    },
  );

  static Map<String, List<HidKeystroke>> _czMap({required bool qwertz}) {
    final m = _azBase(qwertz: qwertz);
    m.addAll({
      '+': const [HidKeystroke(0, 0x1E)],
      '1': const [HidKeystroke(_shift, 0x1E)],
      'ě': const [HidKeystroke(0, 0x1F)],
      '2': const [HidKeystroke(_shift, 0x1F)],
      'š': const [HidKeystroke(0, 0x20)],
      '3': const [HidKeystroke(_shift, 0x20)],
      'č': const [HidKeystroke(0, 0x21)],
      '4': const [HidKeystroke(_shift, 0x21)],
      'ř': const [HidKeystroke(0, 0x22)],
      '5': const [HidKeystroke(_shift, 0x22)],
      'ž': const [HidKeystroke(0, 0x23)],
      '6': const [HidKeystroke(_shift, 0x23)],
      'ý': const [HidKeystroke(0, 0x24)],
      '7': const [HidKeystroke(_shift, 0x24)],
      'á': const [HidKeystroke(0, 0x25)],
      '8': const [HidKeystroke(_shift, 0x25)],
      'í': const [HidKeystroke(0, 0x26)],
      '9': const [HidKeystroke(_shift, 0x26)],
      'é': const [HidKeystroke(0, 0x27)],
      '0': const [HidKeystroke(_shift, 0x27)],
      '=': const [HidKeystroke(0, 0x2D)],
      '%': const [HidKeystroke(_shift, 0x2D)],
      ';': const [HidKeystroke(0, 0x35)],
      'ú': const [HidKeystroke(0, 0x2F)],
      '/': const [HidKeystroke(_shift, 0x2F)],
      ')': const [HidKeystroke(0, 0x30)],
      '(': const [HidKeystroke(_shift, 0x30)],
      'ů': const [HidKeystroke(0, 0x33)],
      '"': const [HidKeystroke(_shift, 0x33)],
      '§': const [HidKeystroke(0, 0x34)],
      '!': const [HidKeystroke(_shift, 0x34)],
      '\'': const [HidKeystroke(_shift, 0x31)],
      ',': const [HidKeystroke(0, 0x36)],
      '?': const [HidKeystroke(_shift, 0x36)],
      '.': const [HidKeystroke(0, 0x37)],
      ':': const [HidKeystroke(_shift, 0x37)],
      '-': const [HidKeystroke(0, 0x38)],
      '_': const [HidKeystroke(_shift, 0x38)],
      '@': const [HidKeystroke(_altGr, 0x19)],
      '#': const [HidKeystroke(_altGr, 0x1B)],
      r'$': const [HidKeystroke(_altGr, 0x33)],
      '&': const [HidKeystroke(_altGr, 0x06)],
      '\\': const [HidKeystroke(_altGr, 0x14)],
      '|': const [HidKeystroke(_altGr, 0x1A)],
      '[': const [HidKeystroke(_altGr, 0x09)],
      ']': const [HidKeystroke(_altGr, 0x0A)],
      '{': const [HidKeystroke(_altGr, 0x05)],
      '}': const [HidKeystroke(_altGr, 0x11)],
      '<': const [HidKeystroke(_altGr, 0x36)],
      '>': const [HidKeystroke(_altGr, 0x37)],
      '*': const [HidKeystroke(_altGr, 0x38)],
      '^': const [HidKeystroke(_altGr, 0x10)],
      '~': const [HidKeystroke(_altGr, 0x04)],
      '`': const [HidKeystroke(_altGr, 0x0B)],
      // Dead-key diacritics
      'ó': const [HidKeystroke(0, 0x2E), HidKeystroke(0, 0x12)],
      'Ó': const [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x12)],
      'Á': const [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x04)],
      'É': const [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x08)],
      'Í': const [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x0C)],
      'Ú': const [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x18)],
      'Ý': [const HidKeystroke(0, 0x2E), HidKeystroke(_shift, qwertz ? 0x1D : 0x1C)],
      'Č': const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x06)],
      'Ě': const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x08)],
      'Ř': const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x15)],
      'Š': const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x16)],
      'Ž': [const HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, qwertz ? 0x1C : 0x1D)],
      'ď': const [HidKeystroke(_shift, 0x2E), HidKeystroke(0, 0x07)],
      'Ď': const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x07)],
      'ť': const [HidKeystroke(_shift, 0x2E), HidKeystroke(0, 0x17)],
      'Ť': const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x17)],
      'ň': const [HidKeystroke(_shift, 0x2E), HidKeystroke(0, 0x11)],
      'Ň': const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x11)],
      'Ů': const [HidKeystroke(_shift, 0x35), HidKeystroke(_shift, 0x18)],
    });
    return m;
  }

  static final KeyboardLayoutProfile czQwertz = KeyboardLayoutProfile(
    id: 'cz_qwertz',
    name: 'CZ QWERTZ',
    shortLabel: 'CZ QWERTZ',
    isBuiltIn: true,
    map: _czMap(qwertz: true),
  );

  static final KeyboardLayoutProfile czQwerty = KeyboardLayoutProfile(
    id: 'cz_qwerty',
    name: 'CZ QWERTY',
    shortLabel: 'CZ QWERTY',
    isBuiltIn: true,
    map: _czMap(qwertz: false),
  );

  /// Czech Programmers: US ASCII base + Czech diacritics on AltGr/dead keys.
  static final KeyboardLayoutProfile czProgrammers = KeyboardLayoutProfile(
    id: 'cz_prog',
    name: 'CZ Programmers',
    shortLabel: 'CZ PROG',
    isBuiltIn: true,
    map: {
      ...usQwerty.map,
      'ě': const [HidKeystroke(_altGr, 0x1F)],
      'š': const [HidKeystroke(_altGr, 0x20)],
      'č': const [HidKeystroke(_altGr, 0x21)],
      'ř': const [HidKeystroke(_altGr, 0x22)],
      'ž': const [HidKeystroke(_altGr, 0x23)],
      'ý': const [HidKeystroke(_altGr, 0x24)],
      'á': const [HidKeystroke(_altGr, 0x25)],
      'í': const [HidKeystroke(_altGr, 0x26)],
      'é': const [HidKeystroke(_altGr, 0x27)],
      'ú': const [HidKeystroke(_altGr, 0x2F)],
      'ů': const [HidKeystroke(_altGr, 0x33)],
      'ó': const [HidKeystroke(_altGr, 0x12)],
      'ď': const [HidKeystroke(_altGr, 0x07)],
      'ť': const [HidKeystroke(_altGr, 0x17)],
      'ň': const [HidKeystroke(_altGr, 0x11)],
      'Á': const [HidKeystroke(_altGr, 0x2E), HidKeystroke(_shift, 0x04)],
      'É': const [HidKeystroke(_altGr, 0x2E), HidKeystroke(_shift, 0x08)],
      'Í': const [HidKeystroke(_altGr, 0x2E), HidKeystroke(_shift, 0x0C)],
      'Ó': const [HidKeystroke(_altGr, 0x2E), HidKeystroke(_shift, 0x12)],
      'Ú': const [HidKeystroke(_altGr, 0x2E), HidKeystroke(_shift, 0x18)],
      'Ý': const [HidKeystroke(_altGr, 0x2E), HidKeystroke(_shift, 0x1C)],
    },
  );

  static final KeyboardLayoutProfile skQwertz = KeyboardLayoutProfile(
    id: 'sk_qwertz',
    name: 'SK QWERTZ',
    shortLabel: 'SK',
    isBuiltIn: true,
    map: {
      ..._czMap(qwertz: true),
      'ľ': const [HidKeystroke(0, 0x1F)],
      'ť': const [HidKeystroke(0, 0x22)],
      'ô': const [HidKeystroke(0, 0x33)],
      'ä': const [HidKeystroke(0, 0x30)],
      'ň': const [HidKeystroke(0, 0x34)],
    },
  );

  static final KeyboardLayoutProfile deQwertz = KeyboardLayoutProfile(
    id: 'de_qwertz',
    name: 'DE QWERTZ',
    shortLabel: 'DE',
    isBuiltIn: true,
    map: {
      ..._azBase(qwertz: true),
      '1': const [HidKeystroke(0, 0x1E)],
      '!': const [HidKeystroke(_shift, 0x1E)],
      '2': const [HidKeystroke(0, 0x1F)],
      '"': const [HidKeystroke(_shift, 0x1F)],
      '3': const [HidKeystroke(0, 0x20)],
      '§': const [HidKeystroke(_shift, 0x20)],
      '4': const [HidKeystroke(0, 0x21)],
      r'$': const [HidKeystroke(_shift, 0x21)],
      '5': const [HidKeystroke(0, 0x22)],
      '%': const [HidKeystroke(_shift, 0x22)],
      '6': const [HidKeystroke(0, 0x23)],
      '&': const [HidKeystroke(_shift, 0x23)],
      '7': const [HidKeystroke(0, 0x24)],
      '/': const [HidKeystroke(_shift, 0x24)],
      '{': const [HidKeystroke(_altGr, 0x24)],
      '8': const [HidKeystroke(0, 0x25)],
      '(': const [HidKeystroke(_shift, 0x25)],
      '[': const [HidKeystroke(_altGr, 0x25)],
      '9': const [HidKeystroke(0, 0x26)],
      ')': const [HidKeystroke(_shift, 0x26)],
      ']': const [HidKeystroke(_altGr, 0x26)],
      '0': const [HidKeystroke(0, 0x27)],
      '=': const [HidKeystroke(_shift, 0x27)],
      '}': const [HidKeystroke(_altGr, 0x27)],
      'ß': const [HidKeystroke(0, 0x2D)],
      '?': const [HidKeystroke(_shift, 0x2D)],
      '\\': const [HidKeystroke(_altGr, 0x2D)],
      'ü': const [HidKeystroke(0, 0x2F)],
      'Ü': const [HidKeystroke(_shift, 0x2F)],
      '+': const [HidKeystroke(0, 0x30)],
      '*': const [HidKeystroke(_shift, 0x30)],
      '~': const [HidKeystroke(_altGr, 0x30)],
      '#': const [HidKeystroke(0, 0x31)],
      '\'': const [HidKeystroke(_shift, 0x31)],
      'ö': const [HidKeystroke(0, 0x33)],
      'Ö': const [HidKeystroke(_shift, 0x33)],
      'ä': const [HidKeystroke(0, 0x34)],
      'Ä': const [HidKeystroke(_shift, 0x34)],
      '^': const [HidKeystroke(0, 0x35)],
      ',': const [HidKeystroke(0, 0x36)],
      ';': const [HidKeystroke(_shift, 0x36)],
      '.': const [HidKeystroke(0, 0x37)],
      ':': const [HidKeystroke(_shift, 0x37)],
      '-': const [HidKeystroke(0, 0x38)],
      '_': const [HidKeystroke(_shift, 0x38)],
      '@': const [HidKeystroke(_altGr, 0x14)],
      '|': const [HidKeystroke(_altGr, 0x64)],
      '<': const [HidKeystroke(0, 0x64)],
      '>': const [HidKeystroke(_shift, 0x64)],
    },
  );

  static final KeyboardLayoutProfile ukQwerty = KeyboardLayoutProfile(
    id: 'gb',
    name: 'UK QWERTY',
    shortLabel: 'UK',
    isBuiltIn: true,
    map: {
      ...usQwerty.map,
      '"': const [HidKeystroke(_shift, 0x1F)],
      '@': const [HidKeystroke(_shift, 0x34)],
      '#': const [HidKeystroke(0, 0x32)],
      '~': const [HidKeystroke(_shift, 0x32)],
      '£': const [HidKeystroke(_shift, 0x20)],
      '\\': const [HidKeystroke(0, 0x64)],
      '|': const [HidKeystroke(_shift, 0x64)],
    },
  );

  static final List<KeyboardLayoutProfile> all = [
    usQwerty,
    czQwertz,
    czQwerty,
    czProgrammers,
    skQwertz,
    deQwertz,
    ukQwerty,
  ];
}
