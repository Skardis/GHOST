import 'dart:convert';
import 'package:http/http.dart' as http;

import 'keymap.dart';

class XkbVariantInfo {
  const XkbVariantInfo({required this.id, required this.displayName});

  final String id;
  final String displayName;
}

class XkbParser {
  static const Map<String, int> _xkbKeyToHid = {
    'TLDE': 0x35,
    'AE01': 0x1E,
    'AE02': 0x1F,
    'AE03': 0x20,
    'AE04': 0x21,
    'AE05': 0x22,
    'AE06': 0x23,
    'AE07': 0x24,
    'AE08': 0x25,
    'AE09': 0x26,
    'AE10': 0x27,
    'AE11': 0x2D,
    'AE12': 0x2E,
    'AD01': 0x14,
    'AD02': 0x1A,
    'AD03': 0x08,
    'AD04': 0x15,
    'AD05': 0x17,
    'AD06': 0x1C,
    'AD07': 0x18,
    'AD08': 0x0C,
    'AD09': 0x12,
    'AD10': 0x13,
    'AD11': 0x2F,
    'AD12': 0x30,
    'AC01': 0x04,
    'AC02': 0x16,
    'AC03': 0x07,
    'AC04': 0x09,
    'AC05': 0x0A,
    'AC06': 0x0B,
    'AC07': 0x0D,
    'AC08': 0x0E,
    'AC09': 0x0F,
    'AC10': 0x33,
    'AC11': 0x34,
    'BKSL': 0x31,
    'LSGT': 0x64,
    'AB01': 0x1D,
    'AB02': 0x1B,
    'AB03': 0x06,
    'AB04': 0x19,
    'AB05': 0x05,
    'AB06': 0x11,
    'AB07': 0x10,
    'AB08': 0x36,
    'AB09': 0x37,
    'AB10': 0x38,
    'SPCE': 0x2C,
  };

  static const Map<String, String> _keysymToChar = {
    'space': ' ',
    'exclam': '!',
    'quotedbl': '"',
    'numbersign': '#',
    'dollar': r'$',
    'percent': '%',
    'ampersand': '&',
    'apostrophe': '\'',
    'quoteright': '\'',
    'parenleft': '(',
    'parenright': ')',
    'asterisk': '*',
    'plus': '+',
    'comma': ',',
    'minus': '-',
    'period': '.',
    'slash': '/',
    'colon': ':',
    'semicolon': ';',
    'less': '<',
    'equal': '=',
    'greater': '>',
    'question': '?',
    'at': '@',
    'bracketleft': '[',
    'backslash': '\\',
    'bracketright': ']',
    'asciicircum': '^',
    'underscore': '_',
    'grave': '`',
    'quoteleft': '`',
    'braceleft': '{',
    'bar': '|',
    'braceright': '}',
    'asciitilde': '~',
    // Common European / Latin-2 keysyms
    'section': '§',
    'degree': '°',
    'sterling': '£',
    'EuroSign': '€',
    'ssharp': 'ß',
    'aacute': 'á',
    'Aacute': 'Á',
    'acircumflex': 'â',
    'Acircumflex': 'Â',
    'adiaeresis': 'ä',
    'Adiaeresis': 'Ä',
    'agrave': 'à',
    'Agrave': 'À',
    'aogonek': 'ą',
    'Aogonek': 'Ą',
    'ccaron': 'č',
    'Ccaron': 'Č',
    'cacute': 'ć',
    'Cacute': 'Ć',
    'ccedilla': 'ç',
    'Ccedilla': 'Ç',
    'dcaron': 'ď',
    'Dcaron': 'Ď',
    'eacute': 'é',
    'Eacute': 'É',
    'ecaron': 'ě',
    'Ecaron': 'Ě',
    'egrave': 'è',
    'Egrave': 'È',
    'eogonek': 'ę',
    'Eogonek': 'Ę',
    'iacute': 'í',
    'Iacute': 'Í',
    'lcaron': 'ľ',
    'Lcaron': 'Ľ',
    'lacute': 'ĺ',
    'Lacute': 'Ĺ',
    'lstroke': 'ł',
    'Lstroke': 'Ł',
    'ncaron': 'ň',
    'Ncaron': 'Ň',
    'nacute': 'ń',
    'Nacute': 'Ń',
    'ntilde': 'ñ',
    'Ntilde': 'Ñ',
    'oacute': 'ó',
    'Oacute': 'Ó',
    'ocircumflex': 'ô',
    'Ocircumflex': 'Ô',
    'odiaeresis': 'ö',
    'Odiaeresis': 'Ö',
    'odoubleacute': 'ő',
    'Odoubleacute': 'Ő',
    'rcaron': 'ř',
    'Rcaron': 'Ř',
    'racute': 'ŕ',
    'Racute': 'Ŕ',
    'scaron': 'š',
    'Scaron': 'Š',
    'sacute': 'ś',
    'Sacute': 'Ś',
    'tcaron': 'ť',
    'Tcaron': 'Ť',
    'uacute': 'ú',
    'Uacute': 'Ú',
    'uring': 'ů',
    'Uring': 'Ů',
    'udiaeresis': 'ü',
    'Udiaeresis': 'Ü',
    'udoubleacute': 'ű',
    'Udoubleacute': 'Ű',
    'yacute': 'ý',
    'Yacute': 'Ý',
    'zcaron': 'ž',
    'Zcaron': 'Ž',
    'zacute': 'ź',
    'Zacute': 'Ź',
    'zabovedot': 'ż',
    'Zabovedot': 'Ż',
  };

  static const Map<String, Map<String, String>> _deadKeyCompositions = {
    'dead_acute': {
      'a': 'á', 'A': 'Á', 'e': 'é', 'E': 'É', 'i': 'í', 'I': 'Í',
      'o': 'ó', 'O': 'Ó', 'u': 'ú', 'U': 'Ú', 'y': 'ý', 'Y': 'Ý',
      'c': 'ć', 'C': 'Ć', 'n': 'ń', 'N': 'Ń', 's': 'ś', 'S': 'Ś',
      'z': 'ź', 'Z': 'Ź', 'r': 'ŕ', 'R': 'Ŕ', 'l': 'ĺ', 'L': 'Ĺ',
    },
    'dead_caron': {
      'c': 'č', 'C': 'Č', 'd': 'ď', 'D': 'Ď', 'e': 'ě', 'E': 'Ě',
      'l': 'ľ', 'L': 'Ľ', 'n': 'ň', 'N': 'Ň', 'r': 'ř', 'R': 'Ř',
      's': 'š', 'S': 'Š', 't': 'ť', 'T': 'Ť', 'z': 'ž', 'Z': 'Ž',
    },
    'dead_abovering': {
      'u': 'ů', 'U': 'Ů', 'a': 'å', 'A': 'Å',
    },
    'dead_diaeresis': {
      'a': 'ä', 'A': 'Ä', 'e': 'ë', 'E': 'Ë', 'i': 'ï', 'I': 'Ï',
      'o': 'ö', 'O': 'Ö', 'u': 'ü', 'U': 'Ü', 'y': 'ÿ',
    },
    'dead_circumflex': {
      'a': 'â', 'A': 'Â', 'e': 'ê', 'E': 'Ê', 'i': 'î', 'I': 'Î',
      'o': 'ô', 'O': 'Ô', 'u': 'û', 'U': 'Û',
    },
    'dead_doubleacute': {
      'o': 'ő', 'O': 'Ő', 'u': 'ű', 'U': 'Ű',
    },
    'dead_tilde': {
      'a': 'ã', 'A': 'Ã', 'n': 'ñ', 'N': 'Ñ', 'o': 'õ', 'O': 'Õ',
    },
  };

  static String _stripComments(String src) {
    final noBlock = src.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
    return noBlock.replaceAll(RegExp(r'//.*$', multiLine: true), '');
  }

  /// Extracts all `xkb_symbols "<variant>" { ... };` blocks in [xkbSource].
  static Map<String, String> _extractBlocks(String xkbSource) {
    final clean = _stripComments(xkbSource);
    final blocks = <String, String>{};
    final headerRegex = RegExp(r'xkb_symbols\s+"([^"]+)"\s*\{');
    for (final m in headerRegex.allMatches(clean)) {
      final name = m.group(1)!;
      var depth = 1;
      var i = m.end;
      while (i < clean.length && depth > 0) {
        final ch = clean[i];
        if (ch == '{') depth++;
        if (ch == '}') depth--;
        i++;
      }
      if (depth == 0) {
        blocks[name] = clean.substring(m.end, i - 1);
      }
    }
    return blocks;
  }

  /// Lists available variants (`id` + friendly `name`) inside an XKB symbols file.
  static List<XkbVariantInfo> listVariants(String xkbSource) {
    final blocks = _extractBlocks(xkbSource);
    final out = <XkbVariantInfo>[];
    for (final entry in blocks.entries) {
      final nameMatch =
          RegExp(r'name\s*\[\s*Group1\s*\]\s*=\s*"([^"]+)"').firstMatch(entry.value);
      out.add(XkbVariantInfo(
        id: entry.key,
        displayName: nameMatch?.group(1) ?? entry.key,
      ));
    }
    return out;
  }

  static String? _resolveKeysym(String sym) {
    final s = sym.trim();
    if (s.isEmpty || s == 'NoSymbol' || s == 'VoidSymbol') return null;
    if (s.length == 1) return s;
    final mapped = _keysymToChar[s];
    if (mapped != null) return mapped;
    if (s.startsWith('U') && s.length >= 5) {
      final cp = int.tryParse(s.substring(1), radix: 16);
      if (cp != null && cp > 0) return String.fromCharCode(cp);
    }
    if (s.startsWith('0x100')) {
      final cp = int.tryParse(s.substring(5), radix: 16);
      if (cp != null && cp > 0) return String.fromCharCode(cp);
    }
    return null;
  }

  static void _applyBlock(
    String blockName,
    Map<String, String> allBlocks,
    Map<String, List<HidKeystroke>> charMap,
    Map<String, HidKeystroke> deadKeys,
    Set<String> visited,
  ) {
    if (!visited.add(blockName)) return;
    final body = allBlocks[blockName];
    if (body == null) return;

    // Resolve includes first (e.g. include "cz(basic)")
    final incRegex = RegExp(r'include\s+"([^"]+)"');
    for (final m in incRegex.allMatches(body)) {
      final target = m.group(1)!;
      final parenMatch = RegExp(r'^[^(]+\(([^)]+)\)$').firstMatch(target);
      if (parenMatch != null) {
        final subVariant = parenMatch.group(1)!;
        if (allBlocks.containsKey(subVariant)) {
          _applyBlock(subVariant, allBlocks, charMap, deadKeys, visited);
        }
      } else if (target == 'us') {
        charMap.addAll(BuiltInLayouts.usQwerty.map);
      }
    }

    const levelModifiers = [
      HidModifiers.none,
      HidModifiers.leftShift,
      HidModifiers.rightAlt,
      HidModifiers.shiftAltGr,
    ];

    final definedInCurrent = <String>{};
    final keyRegex = RegExp(
      r'key\s+<([A-Z0-9_]+)>\s*\{\s*\[\s*([^\]]+)\s*\]\s*\}\s*;',
    );
    for (final m in keyRegex.allMatches(body)) {
      final keyName = m.group(1)!;
      final hidCode = _xkbKeyToHid[keyName];
      if (hidCode == null) continue;

      final levels = m.group(2)!.split(',');
      for (var i = 0; i < levels.length && i < 4; i++) {
        final sym = levels[i].trim();
        final ks = HidKeystroke(levelModifiers[i], hidCode);
        if (_deadKeyCompositions.containsKey(sym)) {
          deadKeys.putIfAbsent(sym, () => ks);
          continue;
        }
        final ch = _resolveKeysym(sym);
        if (ch != null) {
          final existing = charMap[ch];
          if (!definedInCurrent.contains(ch) ||
              existing == null ||
              (existing.length == 1 && ks.modifier < existing.first.modifier)) {
            charMap[ch] = [ks];
            definedInCurrent.add(ch);
          }
        }
      }
    }
  }

  /// Parses an XKB symbols file into a [KeyboardLayoutProfile].
  static KeyboardLayoutProfile parse(
    String xkbSource, {
    required String id,
    required String name,
    required String shortLabel,
    String? variant,
    String? sourceLabel,
  }) {
    final blocks = _extractBlocks(xkbSource);
    if (blocks.isEmpty) {
      throw const FormatException('No xkb_symbols blocks found in file');
    }

    final targetVariant = variant ??
        (blocks.containsKey('basic') ? 'basic' : blocks.keys.first);
    if (!blocks.containsKey(targetVariant)) {
      throw FormatException('Variant "$targetVariant" not found in XKB file');
    }

    // Start from US QWERTY base so ASCII letters/whitespace always exist
    final charMap = Map<String, List<HidKeystroke>>.from(
      BuiltInLayouts.usQwerty.map,
    );
    final deadKeys = <String, HidKeystroke>{};
    _applyBlock(targetVariant, blocks, charMap, deadKeys, <String>{});

    // Synthesize dead-key combinations for any missing accented characters
    for (final deadEntry in deadKeys.entries) {
      final compositions = _deadKeyCompositions[deadEntry.key];
      if (compositions == null) continue;
      for (final comp in compositions.entries) {
        final baseKeystrokes = charMap[comp.key];
        final composedChar = comp.value;
        if (!charMap.containsKey(composedChar) &&
            baseKeystrokes != null &&
            baseKeystrokes.length == 1) {
          charMap[composedChar] = [deadEntry.value, baseKeystrokes.first];
        }
      }
    }

    return KeyboardLayoutProfile(
      id: id,
      name: name,
      shortLabel: shortLabel,
      map: charMap,
      isBuiltIn: false,
      sourceLabel: sourceLabel,
    );
  }
}

class LayoutImportService {
  static Uri xkbUpstreamUri(String layoutCode) {
    final clean = layoutCode.trim().toLowerCase();
    return Uri.parse(
      'https://gitlab.freedesktop.org/xkeyboard-config/xkeyboard-config/-/raw/master/symbols/$clean',
    );
  }

  static Future<String> fetchXkbSource(String codeOrUrl) async {
    final trimmed = codeOrUrl.trim();
    final uri = (trimmed.startsWith('http://') || trimmed.startsWith('https://'))
        ? Uri.parse(trimmed)
        : xkbUpstreamUri(trimmed);

    final resp = await http.get(uri).timeout(const Duration(seconds: 15));
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw Exception('Failed to download XKB layout (${resp.statusCode}) from $uri');
    }
    return resp.body;
  }

  static KeyboardLayoutProfile parseCustomJson(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    return KeyboardLayoutProfile.fromJson(decoded);
  }

  static String exampleJsonTemplate() {
    return const JsonEncoder.withIndent('  ').convert({
      'id': 'custom_my_layout',
      'name': 'My Custom Layout',
      'shortLabel': 'CUSTOM',
      'map': {
        'a': [
          [0, 4],
        ],
        'A': [
          [2, 4],
        ],
        '@': [
          [64, 25],
        ],
      },
    });
  }
}
