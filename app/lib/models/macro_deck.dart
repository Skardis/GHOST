import 'package:flutter/material.dart';

enum DeckActionType {
  preset('preset'),
  shortcut('shortcut'),
  consumer('consumer');

  const DeckActionType(this.id);
  final String id;

  static DeckActionType fromId(String? raw) {
    return DeckActionType.values.firstWhere(
      (e) => e.id == raw,
      orElse: () => DeckActionType.shortcut,
    );
  }
}

class DeckIconOption {
  const DeckIconOption({
    required this.key,
    required this.label,
    required this.icon,
  });

  final String key;
  final String label;
  final IconData icon;
}

class DeckIconCatalog {
  static const List<DeckIconOption> all = [
    DeckIconOption(key: 'lock', label: 'Lock', icon: Icons.lock_rounded),
    DeckIconOption(
      key: 'screenshot',
      label: 'Screenshot',
      icon: Icons.screenshot_monitor_rounded,
    ),
    DeckIconOption(key: 'mic_off', label: 'Mic', icon: Icons.mic_off_rounded),
    DeckIconOption(
      key: 'videocam_off',
      label: 'Camera',
      icon: Icons.videocam_off_rounded,
    ),
    DeckIconOption(
      key: 'volume_off',
      label: 'Mute',
      icon: Icons.volume_off_rounded,
    ),
    DeckIconOption(
      key: 'volume_up',
      label: 'Vol +',
      icon: Icons.volume_up_rounded,
    ),
    DeckIconOption(
      key: 'volume_down',
      label: 'Vol -',
      icon: Icons.volume_down_rounded,
    ),
    DeckIconOption(key: 'play', label: 'Play', icon: Icons.play_arrow_rounded),
    DeckIconOption(
      key: 'terminal',
      label: 'Terminal',
      icon: Icons.terminal_rounded,
    ),
    DeckIconOption(key: 'code', label: 'Code', icon: Icons.code_rounded),
    DeckIconOption(key: 'bolt', label: 'Bolt', icon: Icons.bolt_rounded),
    DeckIconOption(key: 'key', label: 'Key', icon: Icons.key_rounded),
    DeckIconOption(
      key: 'desktop',
      label: 'Desktop',
      icon: Icons.desktop_windows_rounded,
    ),
    DeckIconOption(key: 'apps', label: 'Apps', icon: Icons.apps_rounded),
    DeckIconOption(key: 'folder', label: 'Folder', icon: Icons.folder_rounded),
    DeckIconOption(
      key: 'rocket',
      label: 'Launch',
      icon: Icons.rocket_launch_rounded,
    ),
    DeckIconOption(
      key: 'headphones',
      label: 'Audio',
      icon: Icons.headphones_rounded,
    ),
    DeckIconOption(key: 'tv', label: 'Display', icon: Icons.tv_rounded),
    DeckIconOption(key: 'bug', label: 'Debug', icon: Icons.bug_report_rounded),
    DeckIconOption(key: 'build', label: 'Build', icon: Icons.build_rounded),
    DeckIconOption(key: 'cloud', label: 'Cloud', icon: Icons.cloud_rounded),
    DeckIconOption(key: 'shield', label: 'Shield', icon: Icons.shield_rounded),
    DeckIconOption(
      key: 'refresh',
      label: 'Refresh',
      icon: Icons.refresh_rounded,
    ),
    DeckIconOption(key: 'search', label: 'Search', icon: Icons.search_rounded),
    DeckIconOption(key: 'home', label: 'Home', icon: Icons.home_rounded),
    DeckIconOption(key: 'star', label: 'Star', icon: Icons.star_rounded),
    DeckIconOption(
      key: 'keyboard',
      label: 'Keyboard',
      icon: Icons.keyboard_rounded,
    ),
    DeckIconOption(
      key: 'hand',
      label: 'Hand',
      icon: Icons.pan_tool_alt_rounded,
    ),
  ];

  static DeckIconOption byKey(String key) {
    return all.firstWhere(
      (opt) => opt.key == key,
      orElse: () => all.first,
    );
  }
}

class DeckColorOption {
  const DeckColorOption({required this.label, required this.value});

  final String label;
  final int value;
}

class DeckColorCatalog {
  static const List<DeckColorOption> all = [
    DeckColorOption(label: 'Slate', value: 0xFF27272A),
    DeckColorOption(label: 'Sky', value: 0xFF0284C7),
    DeckColorOption(label: 'Emerald', value: 0xFF059669),
    DeckColorOption(label: 'Amber', value: 0xFFD97706),
    DeckColorOption(label: 'Rose', value: 0xFFE11D48),
    DeckColorOption(label: 'Violet', value: 0xFF7C3AED),
    DeckColorOption(label: 'Cyan', value: 0xFF0891B2),
    DeckColorOption(label: 'Orange', value: 0xFFEA580C),
  ];
}

class DeckShortcutSpec {
  const DeckShortcutSpec({
    required this.id,
    required this.label,
    required this.modifier,
    required this.keycode,
  });

  final String id;
  final String label;
  final int modifier;
  final int keycode;
}

class DeckShortcutCatalog {
  static const List<DeckShortcutSpec> all = [
    DeckShortcutSpec(
      id: 'lock_pc',
      label: 'Lock PC (Win+L)',
      modifier: 0x08,
      keycode: 0x0F,
    ),
    DeckShortcutSpec(
      id: 'screenshot',
      label: 'Screenshot (Win+Shift+S)',
      modifier: 0x0A,
      keycode: 0x16,
    ),
    DeckShortcutSpec(
      id: 'show_desktop',
      label: 'Show Desktop (Win+D)',
      modifier: 0x08,
      keycode: 0x07,
    ),
    DeckShortcutSpec(
      id: 'task_manager',
      label: 'Task Manager (Ctrl+Shift+Esc)',
      modifier: 0x03,
      keycode: 0x29,
    ),
    DeckShortcutSpec(
      id: 'mute_mic',
      label: 'Mute Mic (Ctrl+Shift+M)',
      modifier: 0x03,
      keycode: 0x10,
    ),
    DeckShortcutSpec(
      id: 'toggle_cam',
      label: 'Toggle Camera (Ctrl+Shift+O)',
      modifier: 0x03,
      keycode: 0x12,
    ),
    DeckShortcutSpec(
      id: 'alt_tab',
      label: 'Switch Window (Alt+Tab)',
      modifier: 0x04,
      keycode: 0x2B,
    ),
    DeckShortcutSpec(
      id: 'close_window',
      label: 'Close Window (Alt+F4)',
      modifier: 0x04,
      keycode: 0x3D,
    ),
    DeckShortcutSpec(
      id: 'copy',
      label: 'Copy (Ctrl+C)',
      modifier: 0x01,
      keycode: 0x06,
    ),
    DeckShortcutSpec(
      id: 'paste',
      label: 'Paste (Ctrl+V)',
      modifier: 0x01,
      keycode: 0x19,
    ),
    DeckShortcutSpec(
      id: 'undo',
      label: 'Undo (Ctrl+Z)',
      modifier: 0x01,
      keycode: 0x1D,
    ),
    DeckShortcutSpec(
      id: 'save',
      label: 'Save (Ctrl+S)',
      modifier: 0x01,
      keycode: 0x16,
    ),
    DeckShortcutSpec(
      id: 'new_tab',
      label: 'New Tab (Ctrl+T)',
      modifier: 0x01,
      keycode: 0x17,
    ),
    DeckShortcutSpec(
      id: 'close_tab',
      label: 'Close Tab (Ctrl+W)',
      modifier: 0x01,
      keycode: 0x1A,
    ),
    DeckShortcutSpec(
      id: 'terminal',
      label: 'Terminal (Ctrl+Alt+T)',
      modifier: 0x05,
      keycode: 0x17,
    ),
    DeckShortcutSpec(
      id: 'emoji',
      label: 'Emoji (Win+.)',
      modifier: 0x08,
      keycode: 0x37,
    ),
    DeckShortcutSpec(
      id: 'raise_hand',
      label: 'Raise Hand (Ctrl+Shift+K)',
      modifier: 0x03,
      keycode: 0x0E,
    ),
  ];

  static DeckShortcutSpec? match(int modifier, int keycode) {
    for (final s in all) {
      if (s.modifier == modifier && s.keycode == keycode) return s;
    }
    return null;
  }
}

class DeckConsumerSpec {
  const DeckConsumerSpec({required this.label, required this.usage});

  final String label;
  final int usage;
}

class DeckConsumerCatalog {
  static const List<DeckConsumerSpec> all = [
    DeckConsumerSpec(label: 'Mute', usage: 0x00E2),
    DeckConsumerSpec(label: 'Play / Pause', usage: 0x00CD),
    DeckConsumerSpec(label: 'Volume Up', usage: 0x00E9),
    DeckConsumerSpec(label: 'Volume Down', usage: 0x00EA),
    DeckConsumerSpec(label: 'Next Track', usage: 0x00B5),
    DeckConsumerSpec(label: 'Previous Track', usage: 0x00B6),
    DeckConsumerSpec(label: 'Brightness Up', usage: 0x006F),
    DeckConsumerSpec(label: 'Brightness Down', usage: 0x0070),
  ];
}

class DeckTile {
  const DeckTile({
    required this.id,
    required this.name,
    this.iconKey = 'bolt',
    this.colorValue = 0xFF27272A,
    this.actionType = DeckActionType.shortcut,
    this.presetId,
    this.modifier = 0,
    this.keycode = 0,
    this.consumerUsage = 0,
  });

  final String id;
  final String name;
  final String iconKey;
  final int colorValue;
  final DeckActionType actionType;
  final String? presetId;
  final int modifier;
  final int keycode;
  final int consumerUsage;

  DeckTile copyWith({
    String? id,
    String? name,
    String? iconKey,
    int? colorValue,
    DeckActionType? actionType,
    String? presetId,
    bool clearPresetId = false,
    int? modifier,
    int? keycode,
    int? consumerUsage,
  }) {
    return DeckTile(
      id: id ?? this.id,
      name: name ?? this.name,
      iconKey: iconKey ?? this.iconKey,
      colorValue: colorValue ?? this.colorValue,
      actionType: actionType ?? this.actionType,
      presetId: clearPresetId ? null : (presetId ?? this.presetId),
      modifier: modifier ?? this.modifier,
      keycode: keycode ?? this.keycode,
      consumerUsage: consumerUsage ?? this.consumerUsage,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'iconKey': iconKey,
        'colorValue': colorValue,
        'actionType': actionType.id,
        'presetId': presetId,
        'modifier': modifier,
        'keycode': keycode,
        'consumerUsage': consumerUsage,
      };

  factory DeckTile.fromJson(Map<String, dynamic> json) {
    return DeckTile(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? 'Tile',
      iconKey: (json['iconKey'] as String?) ?? 'bolt',
      colorValue: (json['colorValue'] as num?)?.toInt() ?? 0xFF27272A,
      actionType: DeckActionType.fromId(json['actionType'] as String?),
      presetId: json['presetId'] as String?,
      modifier: (json['modifier'] as num?)?.toInt() ?? 0,
      keycode: (json['keycode'] as num?)?.toInt() ?? 0,
      consumerUsage: (json['consumerUsage'] as num?)?.toInt() ?? 0,
    );
  }
}

class DeckProfile {
  const DeckProfile({
    required this.id,
    required this.name,
    required this.tiles,
  });

  final String id;
  final String name;
  final List<DeckTile> tiles;

  DeckProfile copyWith({
    String? id,
    String? name,
    List<DeckTile>? tiles,
  }) {
    return DeckProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      tiles: tiles ?? this.tiles,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'tiles': tiles.map((t) => t.toJson()).toList(),
      };

  factory DeckProfile.fromJson(Map<String, dynamic> json) {
    final rawTiles = (json['tiles'] as List<dynamic>?) ?? const [];
    return DeckProfile(
      id: (json['id'] as String?) ?? 'profile',
      name: (json['name'] as String?) ?? 'Profile',
      tiles: rawTiles
          .whereType<Map<String, dynamic>>()
          .map(DeckTile.fromJson)
          .toList(),
    );
  }
}

class DeckDefaults {
  static List<DeckProfile> defaultProfiles() => const [
        DeckProfile(
          id: 'default_general',
          name: 'General',
          tiles: [
            DeckTile(
              id: 'gen_lock',
              name: 'Lock PC',
              iconKey: 'lock',
              colorValue: 0xFFE11D48,
              actionType: DeckActionType.shortcut,
              modifier: 0x08,
              keycode: 0x0F,
            ),
            DeckTile(
              id: 'gen_screenshot',
              name: 'Screenshot',
              iconKey: 'screenshot',
              colorValue: 0xFF0284C7,
              actionType: DeckActionType.shortcut,
              modifier: 0x0A,
              keycode: 0x16,
            ),
            DeckTile(
              id: 'gen_desktop',
              name: 'Show Desktop',
              iconKey: 'desktop',
              colorValue: 0xFF0891B2,
              actionType: DeckActionType.shortcut,
              modifier: 0x08,
              keycode: 0x07,
            ),
            DeckTile(
              id: 'gen_terminal',
              name: 'Terminal',
              iconKey: 'terminal',
              colorValue: 0xFF059669,
              actionType: DeckActionType.shortcut,
              modifier: 0x05,
              keycode: 0x17,
            ),
            DeckTile(
              id: 'gen_mute',
              name: 'Mute Audio',
              iconKey: 'volume_off',
              colorValue: 0xFFD97706,
              actionType: DeckActionType.consumer,
              consumerUsage: 0x00E2,
            ),
            DeckTile(
              id: 'gen_play',
              name: 'Play / Pause',
              iconKey: 'play',
              colorValue: 0xFF7C3AED,
              actionType: DeckActionType.consumer,
              consumerUsage: 0x00CD,
            ),
          ],
        ),
        DeckProfile(
          id: 'default_meeting',
          name: 'Meeting',
          tiles: [
            DeckTile(
              id: 'mtg_mic',
              name: 'Mute Mic',
              iconKey: 'mic_off',
              colorValue: 0xFFE11D48,
              actionType: DeckActionType.shortcut,
              modifier: 0x03,
              keycode: 0x10,
            ),
            DeckTile(
              id: 'mtg_cam',
              name: 'Toggle Camera',
              iconKey: 'videocam_off',
              colorValue: 0xFF0284C7,
              actionType: DeckActionType.shortcut,
              modifier: 0x03,
              keycode: 0x12,
            ),
            DeckTile(
              id: 'mtg_hand',
              name: 'Raise Hand',
              iconKey: 'hand',
              colorValue: 0xFFD97706,
              actionType: DeckActionType.shortcut,
              modifier: 0x03,
              keycode: 0x0E,
            ),
            DeckTile(
              id: 'mtg_vol_down',
              name: 'Volume Down',
              iconKey: 'volume_down',
              colorValue: 0xFF27272A,
              actionType: DeckActionType.consumer,
              consumerUsage: 0x00EA,
            ),
            DeckTile(
              id: 'mtg_vol_up',
              name: 'Volume Up',
              iconKey: 'volume_up',
              colorValue: 0xFF27272A,
              actionType: DeckActionType.consumer,
              consumerUsage: 0x00E9,
            ),
            DeckTile(
              id: 'mtg_leave',
              name: 'Close Window',
              iconKey: 'shield',
              colorValue: 0xFFEA580C,
              actionType: DeckActionType.shortcut,
              modifier: 0x04,
              keycode: 0x3D,
            ),
          ],
        ),
      ];
}
