import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../models/macro_preset.dart';
import '../state/app_controller.dart';

IconData presetIconData(String iconKey) => switch (iconKey) {
      'school' => Icons.school_outlined,
      'work' => Icons.work_outline_rounded,
      'terminal' => Icons.terminal_rounded,
      'lock' => Icons.lock_outline_rounded,
      'home' => Icons.home_outlined,
      'bolt' => Icons.bolt_rounded,
      'star' => Icons.star_outline_rounded,
      _ => Icons.vpn_key_outlined,
    };

class PresetsScreen extends StatelessWidget {
  const PresetsScreen({super.key, required this.controller});

  final AppController controller;

  Future<void> _openEditor(
    BuildContext context, [
    MacroPreset? existing,
  ]) async {
    final saved = await Navigator.of(context).push<MacroPreset>(
      MaterialPageRoute<MacroPreset>(
        builder: (_) => PresetEditorScreen(
          controller: controller,
          existing: existing,
        ),
      ),
    );
    if (saved != null) {
      await controller.addOrUpdatePreset(saved);
    }
  }

  Future<void> _runPreset(BuildContext context, MacroPreset preset) async {
    HapticFeedback.lightImpact();
    try {
      final msg = await controller.runPresetById(preset.id);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Preset error: $e')),
      );
    }
  }

  Future<void> _pinWidget(BuildContext context) async {
    await controller.syncHomeWidget();
    final requested = await controller.requestPinHomeWidget();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          requested
              ? 'Follow launcher prompt to place the 4×4 GHOST widget'
              : 'Add "GHOST Presets" from your Android launcher Widgets menu',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.t('presets_title')),
        actions: [
          IconButton(
            tooltip: l10n.t('presets_widget_title'),
            icon: const Icon(Icons.widgets_outlined),
            onPressed: () => _pinWidget(context),
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(context),
        backgroundColor: GhostColors.textPrimary,
        foregroundColor: GhostColors.bg,
        icon: const Icon(Icons.add_rounded),
        label: Text(l10n.t('presets_new')),
      ),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final presets = controller.presets;

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 88),
            children: [
              Card(
                child: ListTile(
                  leading: const Icon(Icons.widgets_outlined),
                  title: Text(
                    l10n.t('presets_widget_title'),
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Encrypted secrets stay in Android Keystore. Only preset titles appear on the home screen.',
                    style: TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: OutlinedButton(
                    onPressed: () => _pinWidget(context),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    child: Text(l10n.t('presets_widget_pin')),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.bolt_rounded, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.t('presets_qs_title'),
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l10n.t('presets_qs_sub'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String?>(
                        initialValue: presets.any(
                          (p) => p.id == controller.settings.quickTilePresetId,
                        )
                            ? controller.settings.quickTilePresetId
                            : null,
                        decoration: InputDecoration(
                          labelText: l10n.t('presets_qs_label'),
                          isDense: true,
                        ),
                        items: [
                          DropdownMenuItem<String?>(
                            value: null,
                            child: Text(l10n.t('action_none')),
                          ),
                          for (final p in presets)
                            DropdownMenuItem<String?>(
                              value: p.id,
                              child: Text(p.name),
                            ),
                        ],
                        onChanged: (val) => controller.updateSettings(
                          val == null
                              ? controller.settings
                                  .copyWith(clearQuickTilePresetId: true)
                              : controller.settings
                                  .copyWith(quickTilePresetId: val),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final ok = await controller.requestAddQuickTile();
                            if (!ok && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    l10n.t('presets_qs_manual'),
                                  ),
                                ),
                              );
                            }
                          },
                          icon: const Icon(Icons.add_box_outlined, size: 18),
                          label: Text(l10n.t('presets_qs_add')),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              if (presets.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 48, horizontal: 16),
                  child: Column(
                    children: [
                      Icon(
                        Icons.bolt_rounded,
                        size: 36,
                        color: GhostColors.textSecondary,
                      ),
                      SizedBox(height: 12),
                      Text(
                        'No presets yet',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: 6),
                      Text(
                        'Create one-tap login sequences like "User → Tab → Pass → Enter" or single-step password macros.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                )
              else
                ReorderableListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: presets.length,
                  onReorder: controller.reorderPresets,
                  itemBuilder: (context, idx) {
                    final preset = presets[idx];
                    final layoutBadge = preset.layoutId == null
                        ? null
                        : controller.layoutById(preset.layoutId!).shortLabel;
                    final targetBadge = switch (preset.targetType) {
                      MacroPresetTargetType.active => null,
                      MacroPresetTargetType.dongle =>
                        'Dongle: ${preset.targetLabel ?? "Paired"}',
                      MacroPresetTargetType.linkDevice =>
                        'Link: ${preset.targetLabel ?? "Device"}',
                    };

                    return Padding(
                      key: ValueKey(preset.id),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        child: ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: GhostColors.surfaceHigh,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: GhostColors.border),
                            ),
                            child: Icon(
                              presetIconData(preset.iconKey),
                              size: 20,
                              color: GhostColors.textPrimary,
                            ),
                          ),
                          title: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  preset.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (layoutBadge != null) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: GhostColors.surfaceHigh,
                                    borderRadius: BorderRadius.circular(5),
                                    border:
                                        Border.all(color: GhostColors.border),
                                  ),
                                  child: Text(
                                    layoutBadge,
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: GhostColors.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                              if (targetBadge != null) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: GhostColors.surfaceHigh,
                                    borderRadius: BorderRadius.circular(5),
                                    border:
                                        Border.all(color: GhostColors.border),
                                  ),
                                  child: Text(
                                    targetBadge,
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: GhostColors.ready,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          subtitle: Text(
                            '${preset.stepSummary}${preset.showOnWidget ? '' : ' · Hidden from widget'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: GhostColors.textSecondary,
                            ),
                          ),
                          onTap: () => _openEditor(context, preset),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: 'Run preset',
                                icon: const Icon(Icons.play_arrow_rounded),
                                onPressed: () => _runPreset(context, preset),
                              ),
                              PopupMenuButton<String>(
                                onSelected: (action) async {
                                  if (action == 'edit') {
                                    await _openEditor(context, preset);
                                  } else if (action == 'delete') {
                                    await controller.deletePreset(preset.id);
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: 'edit',
                                    child: Text('Edit'),
                                  ),
                                  PopupMenuItem(
                                    value: 'delete',
                                    child: Text('Delete'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          );
        },
      ),
    );
  }
}

class PresetEditorScreen extends StatefulWidget {
  const PresetEditorScreen({
    super.key,
    required this.controller,
    this.existing,
  });

  final AppController controller;
  final MacroPreset? existing;

  @override
  State<PresetEditorScreen> createState() => _PresetEditorScreenState();
}

class _EditableStep {
  _EditableStep({
    required this.type,
    String value = '',
    int delayMs = 200,
  })  : textCtrl = TextEditingController(text: value),
        keyId = type == MacroStepType.key
            ? (value.isEmpty ? 'enter' : value)
            : 'enter',
        delayMs = delayMs.clamp(50, 5000);

  MacroStepType type;
  final TextEditingController textCtrl;
  String keyId;
  int delayMs;
  bool obscure = true;

  MacroStep toMacroStep() => MacroStep(
        type: type,
        value: type == MacroStepType.key ? keyId : textCtrl.text,
        delayMs: delayMs,
      );

  void dispose() => textCtrl.dispose();
}

class _PresetEditorScreenState extends State<PresetEditorScreen> {
  static const _uuid = Uuid();

  late final TextEditingController _nameCtrl;
  late String _iconKey;
  String? _layoutId;
  bool _showOnWidget = true;
  MacroPresetTargetType _targetType = MacroPresetTargetType.active;
  String? _targetId;
  String? _targetLabel;
  final List<_EditableStep> _steps = [];

  @override
  void initState() {
    super.initState();
    final ex = widget.existing;
    _nameCtrl = TextEditingController(text: ex?.name ?? '');
    _iconKey = ex?.iconKey ?? 'key';
    _layoutId = ex?.layoutId;
    _showOnWidget = ex?.showOnWidget ?? true;
    _targetType = ex?.targetType ?? MacroPresetTargetType.active;
    _targetId = ex?.targetId;
    _targetLabel = ex?.targetLabel;
    if (ex != null && ex.steps.isNotEmpty) {
      for (final s in ex.steps) {
        _steps.add(
          _EditableStep(
            type: s.type,
            value: s.value,
            delayMs: s.delayMs,
          ),
        );
      }
    } else {
      _applyTemplateLogin();
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    for (final s in _steps) {
      s.dispose();
    }
    super.dispose();
  }

  void _replaceSteps(List<_EditableStep> next) {
    for (final s in _steps) {
      s.dispose();
    }
    _steps
      ..clear()
      ..addAll(next);
    setState(() {});
  }

  void _applyTemplateLogin() {
    _replaceSteps([
      _EditableStep(type: MacroStepType.text),
      _EditableStep(type: MacroStepType.key, value: 'tab'),
      _EditableStep(type: MacroStepType.delay, delayMs: 200),
      _EditableStep(type: MacroStepType.secret),
      _EditableStep(type: MacroStepType.key, value: 'enter'),
    ]);
  }

  void _applyTemplatePassEnter() {
    _replaceSteps([
      _EditableStep(type: MacroStepType.secret),
      _EditableStep(type: MacroStepType.key, value: 'enter'),
    ]);
  }

  void _applyTemplatePassOnly() {
    _replaceSteps([
      _EditableStep(type: MacroStepType.secret),
    ]);
  }

  void _addStep(MacroStepType type) {
    setState(() {
      _steps.add(
        _EditableStep(
          type: type,
          value: type == MacroStepType.key ? 'enter' : '',
          delayMs: 200,
        ),
      );
    });
  }

  void _moveStep(int index, int delta) {
    final target = index + delta;
    if (target < 0 || target >= _steps.length) return;
    setState(() {
      final item = _steps.removeAt(index);
      _steps.insert(target, item);
    });
  }

  void _removeStep(int index) {
    setState(() {
      _steps.removeAt(index).dispose();
    });
  }

  void _save() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a preset name')),
      );
      return;
    }
    final builtSteps = _steps.map((s) => s.toMacroStep()).toList();
    if (builtSteps.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least one macro step')),
      );
      return;
    }
    final preset = MacroPreset(
      id: widget.existing?.id ?? _uuid.v4(),
      name: name,
      iconKey: _iconKey,
      layoutId: _layoutId,
      showOnWidget: _showOnWidget,
      targetType: _targetType,
      targetId: _targetType == MacroPresetTargetType.active ? null : _targetId,
      targetLabel:
          _targetType == MacroPresetTargetType.active ? null : _targetLabel,
      steps: builtSteps,
    );
    Navigator.of(context).pop(preset);
  }

  @override
  Widget build(BuildContext context) {
    final layouts = widget.controller.enabledLayouts;
    final effectiveLayoutId = (_layoutId != null &&
            layouts.any((l) => l.id == _layoutId))
        ? _layoutId
        : null;

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existing == null ? 'New Preset' : 'Edit Preset'),
        actions: [
          TextButton(
            onPressed: _save,
            child: const Text(
              'Save',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: 'Preset name',
              hintText: 'e.g. School PC, Work SSH, Lock PC',
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Icon',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: GhostColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: MacroPreset.allowedIcons.map((key) {
              final selected = key == _iconKey;
              return GestureDetector(
                onTap: () => setState(() => _iconKey = key),
                child: Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: selected
                        ? GhostColors.textPrimary
                        : GhostColors.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected
                          ? GhostColors.textPrimary
                          : GhostColors.border,
                    ),
                  ),
                  child: Icon(
                    presetIconData(key),
                    size: 20,
                    color: selected
                        ? GhostColors.bg
                        : GhostColors.textSecondary,
                  ),
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<String?>(
            initialValue: effectiveLayoutId,
            decoration: const InputDecoration(labelText: 'Keyboard layout'),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('Use App Default Layout'),
              ),
              ...layouts.map(
                (l) => DropdownMenuItem<String?>(
                  value: l.id,
                  child: Text('${l.name} (${l.shortLabel})'),
                ),
              ),
            ],
            onChanged: (v) => setState(() => _layoutId = v),
          ),
          const SizedBox(height: 12),
          Builder(
            builder: (context) {
              final targetLabels = <String, String>{
                'active': 'Active Dongle (Current Selection)',
              };
              final items = <DropdownMenuItem<String>>[
                const DropdownMenuItem(
                  value: 'active',
                  child: Text('Active Dongle (Current Selection)'),
                ),
              ];
              for (final d in widget.controller.pairedDevices) {
                final key = 'dongle:${d.id}';
                final label = 'Dongle: ${d.displayName}';
                targetLabels[key] = d.displayName;
                items.add(DropdownMenuItem(value: key, child: Text(label)));
              }
              for (final d in widget.controller.link.otherDevices) {
                final key = 'link_device:${d.id}';
                final statusSuffix = d.online ? ' (Online)' : ' (Offline)';
                final label = 'Link: ${d.name}$statusSuffix';
                targetLabels[key] = d.name;
                items.add(DropdownMenuItem(value: key, child: Text(label)));
              }
              final currentTargetKey =
                  _targetType == MacroPresetTargetType.active ||
                          _targetId == null ||
                          _targetId!.isEmpty
                      ? 'active'
                      : '${_targetType.id}:$_targetId';
              if (!targetLabels.containsKey(currentTargetKey)) {
                final fallbackLabel = _targetLabel ?? _targetId ?? 'Saved';
                final prefix = _targetType == MacroPresetTargetType.dongle
                    ? 'Dongle'
                    : 'Link';
                targetLabels[currentTargetKey] = fallbackLabel;
                items.add(
                  DropdownMenuItem(
                    value: currentTargetKey,
                    child: Text('$prefix: $fallbackLabel (Unavailable)'),
                  ),
                );
              }
              return DropdownButtonFormField<String>(
                key: ValueKey(currentTargetKey),
                initialValue: currentTargetKey,
                decoration: const InputDecoration(labelText: 'Target device'),
                items: items,
                onChanged: (val) {
                  if (val == null || val == 'active') {
                    setState(() {
                      _targetType = MacroPresetTargetType.active;
                      _targetId = null;
                      _targetLabel = null;
                    });
                    return;
                  }
                  final sep = val.indexOf(':');
                  final typeStr = val.substring(0, sep);
                  final idStr = val.substring(sep + 1);
                  setState(() {
                    _targetType = MacroPresetTargetType.fromId(typeStr);
                    _targetId = idStr;
                    _targetLabel = targetLabels[val];
                  });
                },
              );
            },
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Show on Home Screen Widget',
              style: TextStyle(fontSize: 14),
            ),
            subtitle: const Text(
              'Only tile name and icon appear on your launcher.',
              style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
            ),
            value: _showOnWidget,
            onChanged: (v) => setState(() => _showOnWidget = v),
          ),
          const Divider(height: 24),
          const Text(
            'Templates',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: GhostColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ActionChip(
                label: const Text('User → Tab → Pass → ↵'),
                onPressed: _applyTemplateLogin,
              ),
              ActionChip(
                label: const Text('Pass → ↵'),
                onPressed: _applyTemplatePassEnter,
              ),
              ActionChip(
                label: const Text('Pass only'),
                onPressed: _applyTemplatePassOnly,
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Sequence Steps',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                '${_steps.length} step(s)',
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < _steps.length; i++) _buildStepCard(i),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _addStep(MacroStepType.text),
                icon: const Icon(Icons.text_fields_rounded, size: 16),
                label: const Text('+ Text'),
              ),
              OutlinedButton.icon(
                onPressed: () => _addStep(MacroStepType.secret),
                icon: const Icon(Icons.password_rounded, size: 16),
                label: const Text('+ Secret'),
              ),
              OutlinedButton.icon(
                onPressed: () => _addStep(MacroStepType.key),
                icon: const Icon(Icons.keyboard_return_rounded, size: 16),
                label: const Text('+ Key'),
              ),
              OutlinedButton.icon(
                onPressed: () => _addStep(MacroStepType.delay),
                icon: const Icon(Icons.timer_outlined, size: 16),
                label: const Text('+ Delay'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStepCard(int index) {
    final step = _steps[index];
    final title = switch (step.type) {
      MacroStepType.text => 'Text (Username / Command)',
      MacroStepType.secret => 'Secret (Password)',
      MacroStepType.key => 'Special Key / Shortcut',
      MacroStepType.delay => 'Pause / Delay',
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    '${index + 1}. $title',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                    onPressed: index > 0 ? () => _moveStep(index, -1) : null,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                    onPressed: index < _steps.length - 1
                        ? () => _moveStep(index, 1)
                        : null,
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: GhostColors.danger,
                    ),
                    onPressed: () => _removeStep(index),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (step.type == MacroStepType.text ||
                  step.type == MacroStepType.secret)
                TextField(
                  controller: step.textCtrl,
                  obscureText: step.type == MacroStepType.secret && step.obscure,
                  enableSuggestions: false,
                  autocorrect: false,
                  maxLines: 1,
                  decoration: InputDecoration(
                    hintText: step.type == MacroStepType.secret
                        ? 'Password or token'
                        : 'Username or text to type',
                    suffixIcon: step.type == MacroStepType.secret
                        ? IconButton(
                            icon: Icon(
                              step.obscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 18,
                            ),
                            onPressed: () =>
                                setState(() => step.obscure = !step.obscure),
                          )
                        : null,
                  ),
                )
              else if (step.type == MacroStepType.key)
                DropdownButtonFormField<String>(
                  value: step.keyId,
                  items: MacroSpecialKeys.all
                      .map(
                        (k) => DropdownMenuItem<String>(
                          value: k.id,
                          child: Text('${k.label} (${k.shortLabel})'),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => step.keyId = v);
                  },
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Wait duration', style: TextStyle(fontSize: 13)),
                        Text(
                          '${step.delayMs} ms',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: step.delayMs.clamp(50, 2000).toDouble(),
                      min: 50,
                      max: 2000,
                      divisions: 39,
                      label: '${step.delayMs} ms',
                      onChanged: (v) =>
                          setState(() => step.delayMs = v.round()),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
