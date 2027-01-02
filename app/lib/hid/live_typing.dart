import 'keymap.dart';

class LiveTypingEdit {
  const LiveTypingEdit({
    required this.keystrokes,
    required this.nextWord,
    required this.resetField,
    this.consumeModifiers = false,
    this.logLabel,
  });

  final List<HidKeystroke> keystrokes;
  final String nextWord;
  final bool resetField;
  final bool consumeModifiers;
  final String? logLabel;
}

bool _isWordCommitChar(int rune) =>
    rune == 0x20 || rune == 0x0A || rune == 0x0D || rune == 0x09;

LiveTypingEdit computeLiveTypingEdit({
  required String previousWord,
  required String rawFieldValue,
  required int activeModifiers,
  required KeyboardLayoutProfile layout,
  String sentinel = '\u200B',
}) {
  if (rawFieldValue.isEmpty) {
    return LiveTypingEdit(
      keystrokes: [HidKeystroke(activeModifiers, 0x2A)],
      nextWord: '',
      resetField: true,
      consumeModifiers: true,
      logLabel: '⌫',
    );
  }

  final nextText = rawFieldValue.replaceAll(sentinel, '');
  final oldRunes = previousWord.runes.toList();
  final newRunes = nextText.runes.toList();

  var common = 0;
  final minLen = oldRunes.length < newRunes.length ? oldRunes.length : newRunes.length;
  while (common < minLen && oldRunes[common] == newRunes[common]) {
    common++;
  }

  final backspaces = oldRunes.length - common;
  final addedRunes = newRunes.sublist(common);
  final addedStr = String.fromCharCodes(addedRunes);

  if (activeModifiers != 0) {
    if (addedStr.isEmpty && backspaces > 0) {
      return LiveTypingEdit(
        keystrokes: [HidKeystroke(activeModifiers, 0x2A)],
        nextWord: '',
        resetField: true,
        consumeModifiers: true,
        logLabel: '⌫',
      );
    }
    final encoded = HidKeymap.encodeText(addedStr, layout);
    final ks = List<HidKeystroke>.from(encoded.keystrokes);
    if (ks.isNotEmpty) {
      final first = ks.first;
      ks[0] = HidKeystroke(first.modifier | activeModifiers, first.keycode);
    }
    return LiveTypingEdit(
      keystrokes: ks,
      nextWord: '',
      resetField: true,
      consumeModifiers: ks.isNotEmpty,
      logLabel: ks.isNotEmpty ? addedStr : null,
    );
  }

  final ks = <HidKeystroke>[];
  for (var i = 0; i < backspaces; i++) {
    ks.add(const HidKeystroke(0, 0x2A));
  }

  final mappableAdded = <int>[];
  var hasUnmappable = false;
  for (final rune in addedRunes) {
    final ch = String.fromCharCode(rune);
    final encoded = HidKeymap.encodeText(ch, layout);
    if (encoded.keystrokes.isNotEmpty) {
      ks.addAll(encoded.keystrokes);
      mappableAdded.add(rune);
    } else {
      hasUnmappable = true;
    }
  }

  final effectiveRunes = [...oldRunes.sublist(0, common), ...mappableAdded];
  final effectiveSent = String.fromCharCodes(effectiveRunes);

  if (newRunes.isNotEmpty && _isWordCommitChar(newRunes.last)) {
    final last = newRunes.last;
    final trimmed = effectiveSent.trim();
    final suffix = (last == 0x0A || last == 0x0D)
        ? '↵'
        : (last == 0x09 ? '⇥' : '␣');
    final label = trimmed.isNotEmpty ? '$trimmed$suffix' : suffix;
    return LiveTypingEdit(
      keystrokes: ks,
      nextWord: '',
      resetField: true,
      logLabel: label,
    );
  }

  var lastCommitIdx = -1;
  for (var i = 0; i < effectiveRunes.length; i++) {
    if (_isWordCommitChar(effectiveRunes[i])) {
      lastCommitIdx = i;
    }
  }
  if (lastCommitIdx >= 0) {
    final tail = String.fromCharCodes(effectiveRunes.sublist(lastCommitIdx + 1));
    return LiveTypingEdit(
      keystrokes: ks,
      nextWord: tail,
      resetField: true,
      logLabel: addedStr.isNotEmpty ? addedStr : null,
    );
  }

  final resetField = !rawFieldValue.startsWith(sentinel) || hasUnmappable;
  final label = addedStr.isNotEmpty ? addedStr : (backspaces > 0 ? '⌫' : null);
  return LiveTypingEdit(
    keystrokes: ks,
    nextWord: effectiveSent,
    resetField: resetField,
    logLabel: label,
  );
}
