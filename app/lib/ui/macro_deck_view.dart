import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../models/macro_deck.dart';
import '../state/app_controller.dart';

class MacroDeckView extends StatefulWidget {
  const MacroDeckView({
    super.key,
    required this.controller,
    this.fullscreen = false,
    this.onExitFullscreen,
    this.onToggleOrientation,
    this.landscapeLocked = false,
  });

  final AppController controller;
  final bool fullscreen;
  final VoidCallback? onExitFullscreen;
  final VoidCallback? onToggleOrientation;
  final bool landscapeLocked;

  @override
  State<MacroDeckView> createState() => _MacroDeckViewState();
}

class _MacroDeckViewState extends State<MacroDeckView> {
  bool _editMode = false;
  String? _flashedTileId;

  void _showToast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          duration: const Duration(milliseconds: 1200),
        ),
      );
  }

  Future<void> _onTapTile(DeckProfile profile, DeckTile tile) async {
    if (_editMode) {
      await _openTileEditor(profile, existing: tile);
      return;
    }
    HapticFeedback.lightImpact();
    setState(() => _flashedTileId = tile.id);
    Future<void>.delayed(const Duration(milliseconds: 160), () {
      if (mounted && _flashedTileId == tile.id) {
        setState(() => _flashedTileId = null);
      }
    });
    try {
      final msg = await widget.controller.executeDeckTile(tile);
      if (!widget.fullscreen && msg != tile.name) {
        _showToast(msg);
      }
    } catch (e) {
      _showToast('$e');
    }
  }

  Future<void> _openTileEditor(
    DeckProfile profile, {
    DeckTile? existing,
  }) async {
    final saved = await showModalBottomSheet<DeckTile>(
      context: context,
      isScrollControlled: true,
      backgroundColor: GhostColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _DeckTileEditorSheet(
        controller: widget.controller,
        existing: existing,
      ),
    );
    if (saved == null) return;
    await widget.controller.addOrUpdateDeckTile(profile.id, saved);
  }

  Future<void> _createProfileDialog() async {
    final l10n = context.l10n;
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.t('deck_new_profile')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(labelText: l10n.t('deck_profile_name')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.t('action_cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(l10n.t('action_create')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name != null && name.isNotEmpty) {
      await widget.controller.addDeckProfile(name);
    }
  }

  Future<void> _manageProfileDialog(DeckProfile profile) async {
    final l10n = context.l10n;
    final ctrl = TextEditingController(text: profile.name);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.t('deck_edit_profile')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(labelText: l10n.t('deck_profile_name')),
        ),
        actions: [
          if (widget.controller.deckProfiles.length > 1)
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: Text(
                l10n.t('action_delete'),
                style: const TextStyle(color: GhostColors.danger),
              ),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.t('action_cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: Text(l10n.t('action_save')),
          ),
        ],
      ),
    );
    final newName = ctrl.text.trim();
    ctrl.dispose();
    if (action == 'delete') {
      await widget.controller.deleteDeckProfile(profile.id);
    } else if (action == 'save' && newName.isNotEmpty) {
      await widget.controller.renameDeckProfile(profile.id, newName);
    }
  }

  void _openFullscreen() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MacroDeckFullscreenScreen(controller: widget.controller),
      ),
    );
  }

  int _computeColumns(double width, double height) {
    final isLandscape = width > height;
    if (isLandscape) {
      if (width >= 900) return 6;
      if (width >= 680) return 5;
      return 4;
    }
    if (width >= 600) return 4;
    return 3;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final profiles = widget.controller.deckProfiles;
        final active = widget.controller.activeDeckProfile;
        final tiles = active.tiles;

        return Column(
          children: [
            // Compact toolbar: profile switcher + actions
            Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final p in profiles)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: GestureDetector(
                              onLongPress: () => _manageProfileDialog(p),
                              child: ChoiceChip(
                                label: Text(
                                  p.name,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                selected: p.id == active.id,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) =>
                                    widget.controller.selectDeckProfile(p.id),
                              ),
                            ),
                          ),
                        IconButton(
                          tooltip: context.l10n.t('deck_new_profile'),
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.add_circle_outline_rounded, size: 20),
                          onPressed: _createProfileDialog,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: _editMode
                      ? context.l10n.t('action_done')
                      : context.l10n.t('deck_edit'),
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _editMode ? Icons.check_rounded : Icons.edit_outlined,
                    size: 20,
                    color: _editMode
                        ? const Color(0xFF38BDF8)
                        : GhostColors.textSecondary,
                  ),
                  onPressed: () => setState(() => _editMode = !_editMode),
                ),
                if (widget.fullscreen && widget.onToggleOrientation != null)
                  IconButton(
                    tooltip: widget.landscapeLocked
                        ? context.l10n.t('deck_unlock_rotation')
                        : context.l10n.t('deck_rotate_landscape'),
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      widget.landscapeLocked
                          ? Icons.screen_lock_landscape_rounded
                          : Icons.screen_rotation_rounded,
                      size: 20,
                      color: widget.landscapeLocked
                          ? const Color(0xFF38BDF8)
                          : GhostColors.textSecondary,
                    ),
                    onPressed: widget.onToggleOrientation,
                  ),
                IconButton(
                  tooltip: widget.fullscreen
                      ? context.l10n.t('deck_exit_fullscreen')
                      : context.l10n.t('deck_fullscreen'),
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    widget.fullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    size: 22,
                    color: GhostColors.textPrimary,
                  ),
                  onPressed: widget.fullscreen
                      ? widget.onExitFullscreen
                      : _openFullscreen,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final cols = _computeColumns(
                    constraints.maxWidth,
                    constraints.maxHeight,
                  );
                  final showAdd = _editMode || tiles.isEmpty;
                  final itemCount = tiles.length + (showAdd ? 1 : 0);
                  final spacing = widget.fullscreen ? 12.0 : 10.0;

                  return GridView.builder(
                    padding: EdgeInsets.only(bottom: widget.fullscreen ? 8 : 4),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      crossAxisSpacing: spacing,
                      mainAxisSpacing: spacing,
                      childAspectRatio: 1.0,
                    ),
                    itemCount: itemCount,
                    itemBuilder: (ctx, i) {
                      if (i >= tiles.length) {
                        return _DeckAddTile(
                          onTap: () => _openTileEditor(active),
                        );
                      }
                      final tile = tiles[i];
                      final flashed = _flashedTileId == tile.id;
                      return _DeckIconTile(
                        tile: tile,
                        flashed: flashed,
                        editMode: _editMode,
                        canMoveLeft: i > 0,
                        canMoveRight: i < tiles.length - 1,
                        onTap: () => _onTapTile(active, tile),
                        onLongPress: () => _openTileEditor(active, existing: tile),
                        onMoveLeft: () => widget.controller
                            .moveDeckTile(active.id, i, i - 1),
                        onMoveRight: () => widget.controller
                            .moveDeckTile(active.id, i, i + 1),
                        onDelete: () => widget.controller
                            .deleteDeckTile(active.id, tile.id),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}

class _DeckIconTile extends StatelessWidget {
  const _DeckIconTile({
    required this.tile,
    required this.flashed,
    required this.editMode,
    required this.canMoveLeft,
    required this.canMoveRight,
    required this.onTap,
    required this.onLongPress,
    required this.onMoveLeft,
    required this.onMoveRight,
    required this.onDelete,
  });

  final DeckTile tile;
  final bool flashed;
  final bool editMode;
  final bool canMoveLeft;
  final bool canMoveRight;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onMoveLeft;
  final VoidCallback onMoveRight;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final accent = Color(tile.colorValue);
    final iconData = DeckIconCatalog.byKey(tile.iconKey).icon;
    final bgColor = flashed
        ? accent.withValues(alpha: 0.45)
        : accent.withValues(alpha: 0.16);
    final borderColor = flashed
        ? accent
        : accent.withValues(alpha: 0.55);

    return Tooltip(
      message: tile.name,
      child: Material(
        color: bgColor,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: BorderRadius.circular(18),
          splashColor: accent.withValues(alpha: 0.35),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: editMode ? Colors.white38 : borderColor,
                width: flashed ? 2.2 : 1.3,
              ),
            ),
            child: Stack(
              children: [
                Center(
                  child: LayoutBuilder(
                    builder: (_, c) {
                      final iconSize = (c.maxWidth * 0.40).clamp(26.0, 54.0);
                      return Icon(
                        iconData,
                        size: iconSize,
                        color: GhostColors.textPrimary,
                      );
                    },
                  ),
                ),
                if (editMode) ...[
                  Positioned(
                    top: 4,
                    right: 4,
                    child: InkWell(
                      onTap: onDelete,
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: GhostColors.danger,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 4,
                    left: 4,
                    right: 4,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        if (canMoveLeft)
                          InkWell(
                            onTap: onMoveLeft,
                            child: Container(
                              padding: const EdgeInsets.all(2),
                              decoration: const BoxDecoration(
                                color: Colors.black54,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.chevron_left_rounded,
                                size: 16,
                                color: GhostColors.textPrimary,
                              ),
                            ),
                          )
                        else
                          const SizedBox(width: 20),
                        if (canMoveRight)
                          InkWell(
                            onTap: onMoveRight,
                            child: Container(
                              padding: const EdgeInsets.all(2),
                              decoration: const BoxDecoration(
                                color: Colors.black54,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                Icons.chevron_right_rounded,
                                size: 16,
                                color: GhostColors.textPrimary,
                              ),
                            ),
                          )
                        else
                          const SizedBox(width: 20),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DeckAddTile extends StatelessWidget {
  const _DeckAddTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: GhostColors.surface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: GhostColors.border,
              width: 1.3,
            ),
          ),
          child: const Center(
            child: Icon(
              Icons.add_rounded,
              size: 36,
              color: GhostColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class MacroDeckFullscreenScreen extends StatefulWidget {
  const MacroDeckFullscreenScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<MacroDeckFullscreenScreen> createState() =>
      _MacroDeckFullscreenScreenState();
}

class _MacroDeckFullscreenScreenState extends State<MacroDeckFullscreenScreen> {
  bool _landscapeLocked = false;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  void _toggleOrientation() {
    setState(() => _landscapeLocked = !_landscapeLocked);
    if (_landscapeLocked) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const []);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: GhostColors.bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: MacroDeckView(
            controller: widget.controller,
            fullscreen: true,
            landscapeLocked: _landscapeLocked,
            onToggleOrientation: _toggleOrientation,
            onExitFullscreen: () => Navigator.of(context).pop(),
          ),
        ),
      ),
    );
  }
}

class _DeckTileEditorSheet extends StatefulWidget {
  const _DeckTileEditorSheet({
    required this.controller,
    this.existing,
  });

  final AppController controller;
  final DeckTile? existing;

  @override
  State<_DeckTileEditorSheet> createState() => _DeckTileEditorSheetState();
}

class _DeckTileEditorSheetState extends State<_DeckTileEditorSheet> {
  late final TextEditingController _nameCtrl;
  late String _iconKey;
  late int _colorValue;
  late DeckActionType _actionType;
  String? _presetId;
  late int _modifier;
  late int _keycode;
  late int _consumerUsage;
  bool _customShortcut = false;
  late final TextEditingController _keycodeHexCtrl;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(text: e?.name ?? 'Action');
    _iconKey = e?.iconKey ?? 'bolt';
    _colorValue = e?.colorValue ?? DeckColorCatalog.all[1].value;
    _actionType = e?.actionType ?? DeckActionType.shortcut;
    _presetId = e?.presetId ??
        (widget.controller.presets.isNotEmpty
            ? widget.controller.presets.first.id
            : null);
    _modifier = e?.modifier ?? DeckShortcutCatalog.all.first.modifier;
    _keycode = e?.keycode ?? DeckShortcutCatalog.all.first.keycode;
    _consumerUsage = e?.consumerUsage != null && e!.consumerUsage != 0
        ? e.consumerUsage
        : DeckConsumerCatalog.all.first.usage;
    _customShortcut =
        e != null &&
        e.actionType == DeckActionType.shortcut &&
        DeckShortcutCatalog.match(e.modifier, e.keycode) == null;
    _keycodeHexCtrl = TextEditingController(
      text: _keycode.toRadixString(16).toUpperCase().padLeft(2, '0'),
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _keycodeHexCtrl.dispose();
    super.dispose();
  }

  void _save() {
    final name = _nameCtrl.text.trim().isNotEmpty
        ? _nameCtrl.text.trim()
        : 'Action';
    final id =
        widget.existing?.id ?? 'tile_${DateTime.now().microsecondsSinceEpoch}';
    final parsedKey = int.tryParse(_keycodeHexCtrl.text.trim(), radix: 16);
    final finalKey = (_customShortcut && parsedKey != null)
        ? parsedKey.clamp(0, 0xFF)
        : _keycode;

    Navigator.of(context).pop(
      DeckTile(
        id: id,
        name: name,
        iconKey: _iconKey,
        colorValue: _colorValue,
        actionType: _actionType,
        presetId: _actionType == DeckActionType.preset ? _presetId : null,
        modifier: _actionType == DeckActionType.shortcut ? _modifier : 0,
        keycode: _actionType == DeckActionType.shortcut ? finalKey : 0,
        consumerUsage:
            _actionType == DeckActionType.consumer ? _consumerUsage : 0,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final presets = widget.controller.presets;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.existing == null
                  ? l10n.t('deck_add_btn')
                  : l10n.t('deck_edit_btn'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameCtrl,
              decoration: InputDecoration(
                labelText: l10n.t('deck_btn_name'),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              l10n.t('deck_action'),
              style: const TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            SegmentedButton<DeckActionType>(
              segments: [
                ButtonSegment(
                  value: DeckActionType.shortcut,
                  label: Text(l10n.t('deck_action_shortcut')),
                ),
                ButtonSegment(
                  value: DeckActionType.preset,
                  label: Text(l10n.t('deck_action_preset')),
                ),
                ButtonSegment(
                  value: DeckActionType.consumer,
                  label: Text(l10n.t('deck_action_media')),
                ),
              ],
              selected: {_actionType},
              onSelectionChanged: (sel) =>
                  setState(() => _actionType = sel.first),
            ),
            const SizedBox(height: 10),
            if (_actionType == DeckActionType.preset) ...[
              if (presets.isEmpty)
                Text(
                  l10n.t('deck_create_preset_first'),
                  style: const TextStyle(fontSize: 12, color: GhostColors.textSecondary),
                )
              else
                DropdownButtonFormField<String>(
                  initialValue: presets.any((p) => p.id == _presetId)
                      ? _presetId
                      : presets.first.id,
                  decoration: InputDecoration(
                    labelText: l10n.t('deck_action_preset'),
                  ),
                  items: [
                    for (final p in presets)
                      DropdownMenuItem(value: p.id, child: Text(p.name)),
                  ],
                  onChanged: (v) => setState(() => _presetId = v),
                ),
            ] else if (_actionType == DeckActionType.consumer) ...[
              DropdownButtonFormField<int>(
                initialValue: DeckConsumerCatalog.all
                        .any((c) => c.usage == _consumerUsage)
                    ? _consumerUsage
                    : DeckConsumerCatalog.all.first.usage,
                decoration: InputDecoration(
                  labelText: l10n.t('deck_media_key'),
                ),
                items: [
                  for (final c in DeckConsumerCatalog.all)
                    DropdownMenuItem(value: c.usage, child: Text(c.label)),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _consumerUsage = v);
                },
              ),
            ] else ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  l10n.t('deck_custom_keycode'),
                  style: const TextStyle(fontSize: 13),
                ),
                value: _customShortcut,
                onChanged: (v) => setState(() => _customShortcut = v),
              ),
              if (!_customShortcut)
                DropdownButtonFormField<String>(
                  initialValue:
                      DeckShortcutCatalog.match(_modifier, _keycode)?.id ??
                          DeckShortcutCatalog.all.first.id,
                  decoration: InputDecoration(
                    labelText: l10n.t('deck_action_shortcut'),
                  ),
                  items: [
                    for (final s in DeckShortcutCatalog.all)
                      DropdownMenuItem(value: s.id, child: Text(s.label)),
                  ],
                  onChanged: (id) {
                    final spec = DeckShortcutCatalog.all
                        .firstWhere((s) => s.id == id);
                    setState(() {
                      _modifier = spec.modifier;
                      _keycode = spec.keycode;
                      _keycodeHexCtrl.text = spec.keycode
                          .toRadixString(16)
                          .toUpperCase()
                          .padLeft(2, '0');
                      if (_nameCtrl.text.trim().isEmpty ||
                          _nameCtrl.text == 'Action') {
                        _nameCtrl.text = spec.label.split('(').first.trim();
                      }
                    });
                  },
                )
              else ...[
                Wrap(
                  spacing: 6,
                  children: [
                    FilterChip(
                      label: const Text('Ctrl'),
                      selected: (_modifier & 0x01) != 0,
                      onSelected: (v) => setState(
                        () => _modifier = v
                            ? (_modifier | 0x01)
                            : (_modifier & ~0x01),
                      ),
                    ),
                    FilterChip(
                      label: const Text('Shift'),
                      selected: (_modifier & 0x02) != 0,
                      onSelected: (v) => setState(
                        () => _modifier = v
                            ? (_modifier | 0x02)
                            : (_modifier & ~0x02),
                      ),
                    ),
                    FilterChip(
                      label: const Text('Alt'),
                      selected: (_modifier & 0x04) != 0,
                      onSelected: (v) => setState(
                        () => _modifier = v
                            ? (_modifier | 0x04)
                            : (_modifier & ~0x04),
                      ),
                    ),
                    FilterChip(
                      label: const Text('Win/Cmd'),
                      selected: (_modifier & 0x08) != 0,
                      onSelected: (v) => setState(
                        () => _modifier = v
                            ? (_modifier | 0x08)
                            : (_modifier & ~0x08),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _keycodeHexCtrl,
                  decoration: InputDecoration(
                    labelText: l10n.t('deck_keycode_label'),
                  ),
                ),
              ],
            ],
            const SizedBox(height: 14),
            Text(
              l10n.t('deck_color'),
              style: const TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                for (final c in DeckColorCatalog.all)
                  GestureDetector(
                    onTap: () => setState(() => _colorValue = c.value),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Color(c.value),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _colorValue == c.value
                              ? Colors.white
                              : Colors.white24,
                          width: _colorValue == c.value ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              l10n.t('deck_icon'),
              style: const TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final opt in DeckIconCatalog.all)
                  InkWell(
                    onTap: () => setState(() => _iconKey = opt.key),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: _iconKey == opt.key
                            ? Color(_colorValue).withValues(alpha: 0.35)
                            : GhostColors.surfaceHigh,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _iconKey == opt.key
                              ? Color(_colorValue)
                              : GhostColors.border,
                        ),
                      ),
                      child: Icon(opt.icon, size: 20),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: _save,
              child: Text(l10n.t('deck_save_btn')),
            ),
          ],
        ),
      ),
    );
  }
}
