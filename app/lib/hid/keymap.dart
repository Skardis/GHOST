// USB HID Keyboard Layout Mapper for GHOST.
//
// Supports:
// - US QWERTY (`usQwerty`)
// - Czech QWERTZ (`czQwertz`, Windows & Linux XKB standard)
// - Czech QWERTY (`czQwerty`, Windows & Linux XKB standard)

enum KeyboardLayout {
  usQwerty('US QWERTY', 'us'),
  czQwertz('CZ QWERTZ', 'cz_qwertz'),
  czQwerty('CZ QWERTY', 'cz_qwerty');

  const KeyboardLayout(this.label, this.storageKey);
  final String label;
  final String storageKey;

  static KeyboardLayout fromStorageKey(String? key) {
    return KeyboardLayout.values.firstWhere(
      (e) => e.storageKey == key,
      orElse: () => KeyboardLayout.usQwerty,
    );
  }
}

class HidModifiers {
  static const int none = 0x00;
  static const int leftCtrl = 0x01;
  static const int leftShift = 0x02;
  static const int leftAlt = 0x04;
  static const int rightAlt = 0x40; // AltGr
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

class HidKeymap {
  static const int _shift = HidModifiers.leftShift;
  static const int _altGr = HidModifiers.rightAlt;

  static const HidKeystroke tab = HidKeystroke(0, 0x2B);
  static const HidKeystroke enter = HidKeystroke(0, 0x28);

  /// Encodes arbitrary text into USB HID keystroke pairs for the chosen layout.
  static EncodedKeystrokes encodeText(
    String text,
    KeyboardLayout layout, {
    bool pressEnter = false,
  }) {
    final out = <HidKeystroke>[];
    final unmappable = <String>[];

    for (final rune in text.runes) {
      final ch = String.fromCharCode(rune);
      final mapped = _mapChar(ch, layout);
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
    required KeyboardLayout layout,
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

  static List<HidKeystroke>? _mapChar(String ch, KeyboardLayout layout) {
    return switch (layout) {
      KeyboardLayout.usQwerty => _mapUsQwerty(ch),
      KeyboardLayout.czQwertz => _mapCzech(ch, isQwertz: true),
      KeyboardLayout.czQwerty => _mapCzech(ch, isQwertz: false),
    };
  }

  static List<HidKeystroke>? _mapUsQwerty(String ch) {
    final single = _usTable[ch];
    if (single != null) return [single];

    final code = ch.codeUnitAt(0);
    if (code >= 97 && code <= 122) {
      // 'a'..'z' -> 0x04..0x1D
      return [HidKeystroke(0, 0x04 + (code - 97))];
    }
    if (code >= 65 && code <= 90) {
      // 'A'..'Z'
      return [HidKeystroke(_shift, 0x04 + (code - 65))];
    }
    return null;
  }

  static List<HidKeystroke>? _mapCzech(String ch, {required bool isQwertz}) {
    // Handle Y/Z swap on QWERTZ
    if (isQwertz) {
      switch (ch) {
        case 'y':
          return [const HidKeystroke(0, 0x1D)];
        case 'Y':
          return [const HidKeystroke(_shift, 0x1D)];
        case 'z':
          return [const HidKeystroke(0, 0x1C)];
        case 'Z':
          return [const HidKeystroke(_shift, 0x1C)];
      }
    }

    final single = _czTable[ch];
    if (single != null) return [single];

    // Dead-key sequences on Czech layout for uppercase diacritics if needed
    final deadSeq = _czDeadSeqFor(ch, isQwertz: isQwertz);
    if (deadSeq != null) return deadSeq;

    final code = ch.codeUnitAt(0);
    if (code >= 97 && code <= 122) {
      return [HidKeystroke(0, 0x04 + (code - 97))];
    }
    if (code >= 65 && code <= 90) {
      return [HidKeystroke(_shift, 0x04 + (code - 65))];
    }
    return null;
  }

  static const Map<String, HidKeystroke> _usTable = {
    ' ': HidKeystroke(0, 0x2C),
    '\t': HidKeystroke(0, 0x2B),
    '\n': HidKeystroke(0, 0x28),
    '\r': HidKeystroke(0, 0x28),
    '1': HidKeystroke(0, 0x1E),
    '!': HidKeystroke(_shift, 0x1E),
    '2': HidKeystroke(0, 0x1F),
    '@': HidKeystroke(_shift, 0x1F),
    '3': HidKeystroke(0, 0x20),
    '#': HidKeystroke(_shift, 0x20),
    '4': HidKeystroke(0, 0x21),
    '\$': HidKeystroke(_shift, 0x21),
    '5': HidKeystroke(0, 0x22),
    '%': HidKeystroke(_shift, 0x22),
    '6': HidKeystroke(0, 0x23),
    '^': HidKeystroke(_shift, 0x23),
    '7': HidKeystroke(0, 0x24),
    '&': HidKeystroke(_shift, 0x24),
    '8': HidKeystroke(0, 0x25),
    '*': HidKeystroke(_shift, 0x25),
    '9': HidKeystroke(0, 0x26),
    '(': HidKeystroke(_shift, 0x26),
    '0': HidKeystroke(0, 0x27),
    ')': HidKeystroke(_shift, 0x27),
    '-': HidKeystroke(0, 0x2D),
    '_': HidKeystroke(_shift, 0x2D),
    '=': HidKeystroke(0, 0x2E),
    '+': HidKeystroke(_shift, 0x2E),
    '[': HidKeystroke(0, 0x2F),
    '{': HidKeystroke(_shift, 0x2F),
    ']': HidKeystroke(0, 0x30),
    '}': HidKeystroke(_shift, 0x30),
    '\\': HidKeystroke(0, 0x31),
    '|': HidKeystroke(_shift, 0x31),
    ';': HidKeystroke(0, 0x33),
    ':': HidKeystroke(_shift, 0x33),
    '\'': HidKeystroke(0, 0x34),
    '"': HidKeystroke(_shift, 0x34),
    '`': HidKeystroke(0, 0x35),
    '~': HidKeystroke(_shift, 0x35),
    ',': HidKeystroke(0, 0x36),
    '<': HidKeystroke(_shift, 0x36),
    '.': HidKeystroke(0, 0x37),
    '>': HidKeystroke(_shift, 0x37),
    '/': HidKeystroke(0, 0x38),
    '?': HidKeystroke(_shift, 0x38),
  };

  /// Czech (Windows & Linux XKB) direct single-key mappings.
  static const Map<String, HidKeystroke> _czTable = {
    ' ': HidKeystroke(0, 0x2C),
    '\t': HidKeystroke(0, 0x2B),
    '\n': HidKeystroke(0, 0x28),
    '\r': HidKeystroke(0, 0x28),

    // Top row: shifted digits, unshifted Czech characters + '+'
    '+': HidKeystroke(0, 0x1E),
    '1': HidKeystroke(_shift, 0x1E),
    'ě': HidKeystroke(0, 0x1F),
    '2': HidKeystroke(_shift, 0x1F),
    'š': HidKeystroke(0, 0x20),
    '3': HidKeystroke(_shift, 0x20),
    'č': HidKeystroke(0, 0x21),
    '4': HidKeystroke(_shift, 0x21),
    'ř': HidKeystroke(0, 0x22),
    '5': HidKeystroke(_shift, 0x22),
    'ž': HidKeystroke(0, 0x23),
    '6': HidKeystroke(_shift, 0x23),
    'ý': HidKeystroke(0, 0x24),
    '7': HidKeystroke(_shift, 0x24),
    'á': HidKeystroke(0, 0x25),
    '8': HidKeystroke(_shift, 0x25),
    'í': HidKeystroke(0, 0x26),
    '9': HidKeystroke(_shift, 0x26),
    'é': HidKeystroke(0, 0x27),
    '0': HidKeystroke(_shift, 0x27),

    // Key to the right of '0' (US '-' key 0x2D): '=' unshifted, '%' shifted
    '=': HidKeystroke(0, 0x2D),
    '%': HidKeystroke(_shift, 0x2D),

    // Key to the left of '1' (US '`' key 0x35): ';' unshifted
    ';': HidKeystroke(0, 0x35),

    // Punctuation & Czech letters on right side
    'ú': HidKeystroke(0, 0x2F),
    '/': HidKeystroke(_shift, 0x2F),
    ')': HidKeystroke(0, 0x30),
    '(': HidKeystroke(_shift, 0x30),
    'ů': HidKeystroke(0, 0x33),
    '"': HidKeystroke(_shift, 0x33),
    '§': HidKeystroke(0, 0x34),
    '!': HidKeystroke(_shift, 0x34),
    '\'': HidKeystroke(_shift, 0x31), // Shift + <BKSL>
    ',': HidKeystroke(0, 0x36),
    '?': HidKeystroke(_shift, 0x36),
    '.': HidKeystroke(0, 0x37),
    ':': HidKeystroke(_shift, 0x37),
    '-': HidKeystroke(0, 0x38),
    '_': HidKeystroke(_shift, 0x38),

    // AltGr symbols (shared between Windows Czech & Linux XKB cz)
    '@': HidKeystroke(_altGr, 0x19), // AltGr + V
    '#': HidKeystroke(_altGr, 0x1B), // AltGr + X
    '\$': HidKeystroke(_altGr, 0x33), // AltGr + ů (;)
    '&': HidKeystroke(_altGr, 0x06), // AltGr + C
    '\\': HidKeystroke(_altGr, 0x14), // AltGr + Q
    '|': HidKeystroke(_altGr, 0x1A), // AltGr + W
    '[': HidKeystroke(_altGr, 0x09), // AltGr + F
    ']': HidKeystroke(_altGr, 0x0A), // AltGr + G
    '{': HidKeystroke(_altGr, 0x05), // AltGr + B
    '}': HidKeystroke(_altGr, 0x11), // AltGr + N
    '<': HidKeystroke(_altGr, 0x36), // AltGr + ,
    '>': HidKeystroke(_altGr, 0x37), // AltGr + .
    '*': HidKeystroke(_altGr, 0x38), // AltGr + -
    '^': HidKeystroke(_altGr, 0x10), // AltGr + M
    '~': HidKeystroke(_altGr, 0x04), // AltGr + A
    '`': HidKeystroke(_altGr, 0x0B), // AltGr + H
  };

  static List<HidKeystroke>? _czDeadSeqFor(String ch, {required bool isQwertz}) {
    if (isQwertz) {
      if (ch == 'Ý') {
        return const [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x1D)];
      }
      if (ch == 'Ž') {
        return const [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x1C)];
      }
    }
    return _czDeadSeq[ch];
  }

  /// Dead-key sequences (`0x2E` = dead acute / Shift dead caron, `0x35` Shift = dead ring)
  static const Map<String, List<HidKeystroke>> _czDeadSeq = {
    'ó': [HidKeystroke(0, 0x2E), HidKeystroke(0, 0x12)],
    'Ó': [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x12)],
    'Á': [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x04)],
    'É': [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x08)],
    'Í': [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x0C)],
    'Ú': [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x18)],
    'Ý': [HidKeystroke(0, 0x2E), HidKeystroke(_shift, 0x1C)],
    'Č': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x06)],
    'Ě': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x08)],
    'Ř': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x15)],
    'Š': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x16)],
    'Ž': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x1D)],
    'ď': [HidKeystroke(_shift, 0x2E), HidKeystroke(0, 0x07)],
    'Ď': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x07)],
    'ť': [HidKeystroke(_shift, 0x2E), HidKeystroke(0, 0x17)],
    'Ť': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x17)],
    'ň': [HidKeystroke(_shift, 0x2E), HidKeystroke(0, 0x11)],
    'Ň': [HidKeystroke(_shift, 0x2E), HidKeystroke(_shift, 0x11)],
    'Ů': [HidKeystroke(_shift, 0x35), HidKeystroke(_shift, 0x18)],
  };
}
