import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/hid/keymap.dart';
import 'package:ghost_app/hid/xkb_parser.dart';

const _sampleXkb = '''
default partial alphanumeric_keys
xkb_symbols "basic" {
    name[Group1]= "Sample QWERTZ";
    key <AE01> { [ plus, 1, exclam ] };
    key <AE02> { [ ecaron, 2, at ] };
    key <AE12> { [ dead_acute, dead_caron ] };
    key <AD06> { [ z, Z ] };
    key <AB01> { [ y, Y ] };
    key <AB04> { [ v, V, at ] };
};

partial alphanumeric_keys
xkb_symbols "qwerty" {
    include "sample(basic)"
    name[Group1]= "Sample QWERTY";
    key <AD06> { [ y, Y ] };
    key <AB01> { [ z, Z ] };
};
''';

void main() {
  group('XkbParser', () {
    test('Lists variants from XKB symbols source', () {
      final variants = XkbParser.listVariants(_sampleXkb);
      expect(variants.map((v) => v.id), ['basic', 'qwerty']);
      expect(variants.map((v) => v.displayName), [
        'Sample QWERTZ',
        'Sample QWERTY',
      ]);
    });

    test('Parses basic QWERTZ variant with Shift, AltGr, and dead-key synthesis', () {
      final profile = XkbParser.parse(
        _sampleXkb,
        id: 'xkb_sample_basic',
        name: 'Sample QWERTZ',
        shortLabel: 'SMP',
        variant: 'basic',
      );

      final res = HidKeymap.encodeText('yz1+ěá', profile);
      expect(res.unmappableChars, isEmpty);
      expect(res.keystrokes, [
        const HidKeystroke(0x00, 0x1D), // y on AB01
        const HidKeystroke(0x00, 0x1C), // z on AD06
        const HidKeystroke(0x02, 0x1E), // 1 = Shift + AE01
        const HidKeystroke(0x00, 0x1E), // + = AE01
        const HidKeystroke(0x00, 0x1F), // ě = AE02
        const HidKeystroke(0x00, 0x2E), // dead_acute (AE12)
        const HidKeystroke(0x00, 0x04), // a (AC01)
      ]);
    });

    test('Parses child variant with include and overrides Y/Z', () {
      final profile = XkbParser.parse(
        _sampleXkb,
        id: 'xkb_sample_qwerty',
        name: 'Sample QWERTY',
        shortLabel: 'SMPQ',
        variant: 'qwerty',
      );

      final res = HidKeymap.encodeText('yz1', profile);
      expect(res.unmappableChars, isEmpty);
      expect(res.keystrokes, [
        const HidKeystroke(0x00, 0x1C), // y on AD06
        const HidKeystroke(0x00, 0x1D), // z on AB01
        const HidKeystroke(0x02, 0x1E), // 1 inherited from basic
      ]);
    });
  });
}
