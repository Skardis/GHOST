import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/hid/keymap.dart';

void main() {
  group('HidKeymap', () {
    test('US QWERTY basic ASCII and Shift symbols', () {
      final res = HidKeymap.encodeText('aZ1!@', KeyboardLayout.usQwerty);
      expect(res.unmappableChars, isEmpty);
      expect(res.keystrokes, [
        const HidKeystroke(0x00, 0x04), // a
        const HidKeystroke(0x02, 0x1D), // Z
        const HidKeystroke(0x00, 0x1E), // 1
        const HidKeystroke(0x02, 0x1E), // !
        const HidKeystroke(0x02, 0x1F), // @
      ]);
    });

    test(r'CZ QWERTZ swaps Y/Z, shifts digits, uses AltGr for @#$', () {
      final res = HidKeymap.encodeText('yz1ě@#', KeyboardLayout.czQwertz);
      expect(res.unmappableChars, isEmpty);
      expect(res.keystrokes, [
        const HidKeystroke(0x00, 0x1D), // y on QWERTZ
        const HidKeystroke(0x00, 0x1C), // z on QWERTZ
        const HidKeystroke(0x02, 0x1E), // 1 requires Shift
        const HidKeystroke(0x00, 0x1F), // ě unshifted
        const HidKeystroke(0x40, 0x19), // @ = AltGr + V
        const HidKeystroke(0x40, 0x1B), // # = AltGr + X
      ]);
    });

    test('CZ QWERTY keeps Y/Z standard while shifting digits', () {
      final res = HidKeymap.encodeText('yz1', KeyboardLayout.czQwerty);
      expect(res.unmappableChars, isEmpty);
      expect(res.keystrokes, [
        const HidKeystroke(0x00, 0x1C), // y
        const HidKeystroke(0x00, 0x1D), // z
        const HidKeystroke(0x02, 0x1E), // 1
      ]);
    });

    test('Reports unmappable characters cleanly', () {
      final res = HidKeymap.encodeText('abc€', KeyboardLayout.usQwerty);
      expect(res.unmappableChars, ['€']);
      expect(res.keystrokes.length, 3);
    });

    test('encodeLoginSequence inserts Tab and 200ms pause', () {
      final res = HidKeymap.encodeLoginSequence(
        username: 'u',
        password: 'p',
        layout: KeyboardLayout.usQwerty,
        pressEnter: true,
      );
      expect(res.keystrokes, [
        const HidKeystroke(0x00, 0x18), // u
        const HidKeystroke(0x00, 0x2B), // Tab
        const HidKeystroke(0xFF, 20), // 200ms pause
        const HidKeystroke(0x00, 0x13), // p
        const HidKeystroke(0x00, 0x28), // Enter
      ]);
    });
  });
}
