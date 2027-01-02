import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/hid/keymap.dart';
import 'package:ghost_app/hid/live_typing.dart';

void main() {
  final us = BuiltInLayouts.usQwerty;
  final cz = BuiltInLayouts.czQwertz;
  const sentinel = '\u200B';

  test('typing "ahoj" char-by-char keeps word visible without resetting field', () {
    var word = '';
    final collected = <int>[];

    for (final ch in ['a', 'h', 'o', 'j']) {
      final edit = computeLiveTypingEdit(
        previousWord: word,
        rawFieldValue: '$sentinel$word$ch',
        activeModifiers: 0,
        layout: us,
      );
      expect(edit.resetField, isFalse);
      expect(edit.consumeModifiers, isFalse);
      expect(edit.keystrokes.length, 1);
      expect(edit.keystrokes.first.modifier, 0);
      collected.add(edit.keystrokes.first.keycode);
      word = edit.nextWord;
    }

    expect(word, 'ahoj');
    expect(collected, [0x04, 0x0B, 0x12, 0x0D]); // a, h, o, j
  });

  test('backspace inside word sends 0x2A and keeps remaining word visible', () {
    final edit = computeLiveTypingEdit(
      previousWord: 'ahoj',
      rawFieldValue: '${sentinel}aho',
      activeModifiers: 0,
      layout: us,
    );
    expect(edit.keystrokes.length, 1);
    expect(edit.keystrokes.first.keycode, 0x2A);
    expect(edit.nextWord, 'aho');
    expect(edit.resetField, isFalse);
    expect(edit.logLabel, '⌫');
  });

  test('backspace from single char back to sentinel leaves empty word without reset', () {
    final edit = computeLiveTypingEdit(
      previousWord: 'a',
      rawFieldValue: sentinel,
      activeModifiers: 0,
      layout: us,
    );
    expect(edit.keystrokes.length, 1);
    expect(edit.keystrokes.first.keycode, 0x2A);
    expect(edit.nextWord, '');
    expect(edit.resetField, isFalse);
  });

  test('backspace deleting sentinel sends 0x2A and resets field', () {
    final edit = computeLiveTypingEdit(
      previousWord: '',
      rawFieldValue: '',
      activeModifiers: 0,
      layout: us,
    );
    expect(edit.keystrokes.length, 1);
    expect(edit.keystrokes.first.keycode, 0x2A);
    expect(edit.nextWord, '');
    expect(edit.resetField, isTrue);
    expect(edit.consumeModifiers, isTrue);
  });

  test('pressing Space sends 0x2C and clears the textbox', () {
    final edit = computeLiveTypingEdit(
      previousWord: 'ahoj',
      rawFieldValue: '${sentinel}ahoj ',
      activeModifiers: 0,
      layout: us,
    );
    expect(edit.keystrokes.length, 1);
    expect(edit.keystrokes.first.keycode, 0x2C);
    expect(edit.nextWord, '');
    expect(edit.resetField, isTrue);
    expect(edit.logLabel, 'ahoj␣');
  });

  test('pressing Enter via newline sends 0x28 and clears the textbox', () {
    final edit = computeLiveTypingEdit(
      previousWord: 'ahoj',
      rawFieldValue: '${sentinel}ahoj\n',
      activeModifiers: 0,
      layout: us,
    );
    expect(edit.keystrokes.length, 1);
    expect(edit.keystrokes.first.keycode, 0x28);
    expect(edit.nextWord, '');
    expect(edit.resetField, isTrue);
    expect(edit.logLabel, 'ahoj↵');
  });

  test('IME accent replacement c -> č on cz_qwertz sends Backspace + č', () {
    final expectedC = HidKeymap.encodeText('č', cz).keystrokes;
    expect(expectedC, isNotEmpty);

    final edit = computeLiveTypingEdit(
      previousWord: 'c',
      rawFieldValue: '$sentinelč',
      activeModifiers: 0,
      layout: cz,
    );
    expect(edit.keystrokes.first.keycode, 0x2A);
    expect(edit.keystrokes.sublist(1).map((k) => (k.modifier, k.keycode)),
        expectedC.map((k) => (k.modifier, k.keycode)));
    expect(edit.nextWord, 'č');
    expect(edit.resetField, isFalse);
  });

  test('multi-word paste sends all keystrokes and keeps only trailing word', () {
    final expected = HidKeymap.encodeText('hello world', us).keystrokes;
    final edit = computeLiveTypingEdit(
      previousWord: '',
      rawFieldValue: '${sentinel}hello world',
      activeModifiers: 0,
      layout: us,
    );
    expect(edit.keystrokes.map((k) => (k.modifier, k.keycode)),
        expected.map((k) => (k.modifier, k.keycode)));
    expect(edit.nextWord, 'world');
    expect(edit.resetField, isTrue);
  });

  test('active modifier shortcut sends Ctrl+c, clears word, and consumes modifier', () {
    final edit = computeLiveTypingEdit(
      previousWord: 'ahoj',
      rawFieldValue: '${sentinel}ahojc',
      activeModifiers: 0x01, // Ctrl
      layout: us,
    );
    expect(edit.keystrokes.length, 1);
    expect(edit.keystrokes.first.modifier, 0x01);
    expect(edit.keystrokes.first.keycode, 0x06); // c
    expect(edit.nextWord, '');
    expect(edit.resetField, isTrue);
    expect(edit.consumeModifiers, isTrue);
    expect(edit.logLabel, 'c');
  });

  test('unmappable character (emoji) is skipped without desyncing nextWord', () {
    final edit = computeLiveTypingEdit(
      previousWord: 'hi',
      rawFieldValue: '${sentinel}hi😀',
      activeModifiers: 0,
      layout: us,
    );
    expect(edit.keystrokes, isEmpty);
    expect(edit.nextWord, 'hi');
    expect(edit.resetField, isTrue);
  });
}
