import '../hid/keymap.dart';

enum MacroStepType {
  text('text'),
  secret('secret'),
  key('key'),
  delay('delay');

  const MacroStepType(this.id);
  final String id;

  static MacroStepType fromId(String? raw) {
    return MacroStepType.values.firstWhere(
      (e) => e.id == raw,
      orElse: () => MacroStepType.text,
    );
  }
}

class MacroSpecialKeySpec {
  const MacroSpecialKeySpec({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.keystroke,
  });

  final String id;
  final String label;
  final String shortLabel;
  final HidKeystroke keystroke;
}

class MacroSpecialKeys {
  static const List<MacroSpecialKeySpec> all = [
    MacroSpecialKeySpec(
      id: 'enter',
      label: 'Enter',
      shortLabel: '↵',
      keystroke: HidKeystroke(0x00, 0x28),
    ),
    MacroSpecialKeySpec(
      id: 'tab',
      label: 'Tab',
      shortLabel: '⇥',
      keystroke: HidKeystroke(0x00, 0x2B),
    ),
    MacroSpecialKeySpec(
      id: 'esc',
      label: 'Esc',
      shortLabel: 'Esc',
      keystroke: HidKeystroke(0x00, 0x29),
    ),
    MacroSpecialKeySpec(
      id: 'space',
      label: 'Space',
      shortLabel: '␣',
      keystroke: HidKeystroke(0x00, 0x2C),
    ),
    MacroSpecialKeySpec(
      id: 'backspace',
      label: 'Backspace',
      shortLabel: '⌫',
      keystroke: HidKeystroke(0x00, 0x2A),
    ),
    MacroSpecialKeySpec(
      id: 'win_l',
      label: 'Lock (Win+L)',
      shortLabel: 'Win+L',
      keystroke: HidKeystroke(0x08, 0x0F),
    ),
    MacroSpecialKeySpec(
      id: 'ctrl_alt_del',
      label: 'Ctrl+Alt+Del',
      shortLabel: 'CAD',
      keystroke: HidKeystroke(0x05, 0x4C),
    ),
    MacroSpecialKeySpec(
      id: 'alt_f4',
      label: 'Alt+F4',
      shortLabel: 'Alt+F4',
      keystroke: HidKeystroke(0x04, 0x3D),
    ),
    MacroSpecialKeySpec(
      id: 'up',
      label: 'Up',
      shortLabel: '↑',
      keystroke: HidKeystroke(0x00, 0x52),
    ),
    MacroSpecialKeySpec(
      id: 'down',
      label: 'Down',
      shortLabel: '↓',
      keystroke: HidKeystroke(0x00, 0x51),
    ),
    MacroSpecialKeySpec(
      id: 'left',
      label: 'Left',
      shortLabel: '←',
      keystroke: HidKeystroke(0x00, 0x50),
    ),
    MacroSpecialKeySpec(
      id: 'right',
      label: 'Right',
      shortLabel: '→',
      keystroke: HidKeystroke(0x00, 0x4F),
    ),
  ];

  static MacroSpecialKeySpec byId(String id) {
    return all.firstWhere(
      (k) => k.id == id,
      orElse: () => all.first,
    );
  }

  static HidKeystroke keystrokeFor(String id) => byId(id).keystroke;
}

class MacroStep {
  const MacroStep({
    required this.type,
    this.value = '',
    this.delayMs = 200,
  });

  final MacroStepType type;
  final String value;
  final int delayMs;

  MacroStep copyWith({
    MacroStepType? type,
    String? value,
    int? delayMs,
  }) {
    return MacroStep(
      type: type ?? this.type,
      value: value ?? this.value,
      delayMs: (delayMs ?? this.delayMs).clamp(50, 5000),
    );
  }

  /// Non-sensitive compact label (NEVER contains typed secrets/usernames).
  String get safeSummaryLabel => switch (type) {
        MacroStepType.text => 'Text',
        MacroStepType.secret => 'Pass',
        MacroStepType.key => MacroSpecialKeys.byId(value).shortLabel,
        MacroStepType.delay => '${delayMs.clamp(50, 5000)}ms',
      };

  Map<String, dynamic> toJson() => {
        'type': type.id,
        'value': value,
        'delayMs': delayMs.clamp(50, 5000),
      };

  factory MacroStep.fromJson(Map<String, dynamic> json) {
    final type = MacroStepType.fromId(json['type'] as String?);
    final rawDelay = (json['delayMs'] as num?)?.toInt() ?? 200;
    return MacroStep(
      type: type,
      value: (json['value'] as String?) ?? '',
      delayMs: rawDelay.clamp(50, 5000),
    );
  }
}

enum MacroPresetTargetType {
  active('active'),
  dongle('dongle'),
  linkDevice('link_device');

  const MacroPresetTargetType(this.id);
  final String id;

  static MacroPresetTargetType fromId(String? raw) {
    return MacroPresetTargetType.values.firstWhere(
      (e) => e.id == raw,
      orElse: () => MacroPresetTargetType.active,
    );
  }
}

class MacroPreset {
  const MacroPreset({
    required this.id,
    required this.name,
    this.iconKey = 'key',
    this.layoutId,
    this.showOnWidget = true,
    this.targetType = MacroPresetTargetType.active,
    this.targetId,
    this.targetLabel,
    required this.steps,
  });

  static const List<String> allowedIcons = [
    'key',
    'school',
    'work',
    'terminal',
    'lock',
    'home',
    'bolt',
    'star',
  ];

  final String id;
  final String name;
  final String iconKey;
  final String? layoutId;
  final bool showOnWidget;
  final MacroPresetTargetType targetType;
  final String? targetId;
  final String? targetLabel;
  final List<MacroStep> steps;

  MacroPreset copyWith({
    String? id,
    String? name,
    String? iconKey,
    String? layoutId,
    bool clearLayoutId = false,
    bool? showOnWidget,
    MacroPresetTargetType? targetType,
    String? targetId,
    String? targetLabel,
    bool clearTarget = false,
    List<MacroStep>? steps,
  }) {
    return MacroPreset(
      id: id ?? this.id,
      name: name ?? this.name,
      iconKey: iconKey ?? this.iconKey,
      layoutId: clearLayoutId ? null : (layoutId ?? this.layoutId),
      showOnWidget: showOnWidget ?? this.showOnWidget,
      targetType: clearTarget
          ? MacroPresetTargetType.active
          : (targetType ?? this.targetType),
      targetId: clearTarget ? null : (targetId ?? this.targetId),
      targetLabel: clearTarget ? null : (targetLabel ?? this.targetLabel),
      steps: steps ?? this.steps,
    );
  }

  /// Concise non-sensitive summary suitable for Android home screen widgets.
  String get stepSummary {
    if (steps.isEmpty) return 'Empty';
    return steps.map((s) => s.safeSummaryLabel).join(' · ');
  }

  /// Encodes all macro steps into a single USB HID keystroke sequence.
  EncodedKeystrokes encode(KeyboardLayoutProfile layout) {
    final keystrokes = <HidKeystroke>[];
    final unmappable = <String>[];

    for (final step in steps) {
      switch (step.type) {
        case MacroStepType.text:
        case MacroStepType.secret:
          if (step.value.isEmpty) break;
          final res = HidKeymap.encodeText(
            step.value,
            layout,
            pressEnter: false,
          );
          keystrokes.addAll(res.keystrokes);
          for (final ch in res.unmappableChars) {
            if (!unmappable.contains(ch)) unmappable.add(ch);
          }
          break;
        case MacroStepType.key:
          keystrokes.add(MacroSpecialKeys.keystrokeFor(step.value));
          break;
        case MacroStepType.delay:
          var remaining = step.delayMs.clamp(50, 5000);
          while (remaining > 0) {
            final chunk = remaining > 2550 ? 2550 : remaining;
            keystrokes.add(HidKeystroke.pauseMs(chunk));
            remaining -= chunk;
          }
          break;
      }
    }

    return EncodedKeystrokes(keystrokes, unmappable);
  }

  /// Non-sensitive metadata synced to Android widget SharedPreferences.
  /// Intentionally excludes [steps] so no secrets or usernames leave Keystore.
  Map<String, dynamic> toWidgetMetadataJson() => {
        'id': id,
        'name': name,
        'iconKey': allowedIcons.contains(iconKey) ? iconKey : 'key',
        'summary': stepSummary,
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'iconKey': iconKey,
        if (layoutId != null) 'layoutId': layoutId,
        'showOnWidget': showOnWidget,
        if (targetType != MacroPresetTargetType.active) ...{
          'targetType': targetType.id,
          if (targetId != null && targetId!.isNotEmpty) 'targetId': targetId,
          if (targetLabel != null && targetLabel!.isNotEmpty)
            'targetLabel': targetLabel,
        },
        'steps': steps.map((s) => s.toJson()).toList(),
      };

  factory MacroPreset.fromJson(Map<String, dynamic> json) {
    final rawSteps = json['steps'] as List<dynamic>? ?? const [];
    final rawIcon = (json['iconKey'] as String?) ?? 'key';
    final targetType = MacroPresetTargetType.fromId(json['targetType'] as String?);
    final rawTargetId = (json['targetId'] as String?)?.trim();
    final rawTargetLabel = (json['targetLabel'] as String?)?.trim();
    return MacroPreset(
      id: (json['id'] as String).trim(),
      name: ((json['name'] as String?) ?? 'Preset').trim(),
      iconKey: allowedIcons.contains(rawIcon) ? rawIcon : 'key',
      layoutId: json['layoutId'] as String?,
      showOnWidget: json['showOnWidget'] as bool? ?? true,
      targetType: targetType,
      targetId: targetType == MacroPresetTargetType.active ||
              rawTargetId == null ||
              rawTargetId.isEmpty
          ? null
          : rawTargetId,
      targetLabel: targetType == MacroPresetTargetType.active ||
              rawTargetLabel == null ||
              rawTargetLabel.isEmpty
          ? null
          : rawTargetLabel,
      steps: rawSteps
          .map((e) => MacroStep.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
