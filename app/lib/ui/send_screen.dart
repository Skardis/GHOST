import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../hid/keymap.dart';
import '../hid/live_typing.dart';
import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../models/ghost_device.dart';
import '../state/app_controller.dart';
import 'devices_screen.dart';
import 'presets_screen.dart';
import 'widgets/ghost_logo.dart';
import 'widgets/layout_selector.dart';

class SendScreen extends StatefulWidget {
  const SendScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<SendScreen> createState() => _SendScreenState();
}

enum _TypeMode { batch, live }

enum _ModState { off, latched, locked }

class _SendScreenState extends State<SendScreen> {
  static const String _liveSentinel = '\u200B';

  _TypeMode _mode = _TypeMode.batch;
  final TextEditingController _textCtrl = TextEditingController();
  final TextEditingController _liveCtrl = TextEditingController(
    text: _liveSentinel,
  );
  final FocusNode _liveFocusNode = FocusNode();
  bool _resettingLive = false;
  String _liveSentWord = '';
  bool _hideLiveLog = true;
  final List<String> _liveRecentLabels = [];
  final List<HidKeystroke> _liveQueue = [];
  bool _liveFlushing = false;

  _ModState _modCtrl = _ModState.off;
  _ModState _modAlt = _ModState.off;
  _ModState _modWin = _ModState.off;
  _ModState _modShift = _ModState.off;

  String? _overrideLayoutId;
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    _liveCtrl.selection = const TextSelection.collapsed(offset: 1);
    widget.controller.incomingSharedText.addListener(_onIncomingSharedText);
    _consumeSharedText();
  }

  void _onIncomingSharedText() {
    if (!mounted) return;
    _consumeSharedText();
  }

  void _consumeSharedText() {
    final text = widget.controller.incomingSharedText.value;
    if (text == null || text.isEmpty) return;
    _mode = _TypeMode.batch;
    _textCtrl.text = text;
    widget.controller.clearIncomingSharedText();
  }

  @override
  void dispose() {
    widget.controller.incomingSharedText.removeListener(_onIncomingSharedText);
    _textCtrl.clear();
    _textCtrl.dispose();
    _liveCtrl.dispose();
    _liveFocusNode.dispose();
    super.dispose();
  }

  int get _activeModBits {
    var bits = 0;
    if (_modCtrl != _ModState.off) bits |= 0x01;
    if (_modShift != _ModState.off) bits |= 0x02;
    if (_modAlt != _ModState.off) bits |= 0x04;
    if (_modWin != _ModState.off) bits |= 0x08;
    return bits;
  }

  String _formatModPrefix(int bits) {
    final parts = <String>[];
    if ((bits & 0x01) != 0) parts.add('Ctrl');
    if ((bits & 0x04) != 0) parts.add('Alt');
    if ((bits & 0x08) != 0) parts.add('Win');
    if ((bits & 0x02) != 0) parts.add('Shift');
    return parts.isEmpty ? '' : '${parts.join('+')}+';
  }

  void _cycleMod(String which) {
    HapticFeedback.selectionClick();
    setState(() {
      _ModState next(_ModState s) => switch (s) {
            _ModState.off => _ModState.latched,
            _ModState.latched => _ModState.locked,
            _ModState.locked => _ModState.off,
          };
      switch (which) {
        case 'ctrl':
          _modCtrl = next(_modCtrl);
        case 'alt':
          _modAlt = next(_modAlt);
        case 'win':
          _modWin = next(_modWin);
        case 'shift':
          _modShift = next(_modShift);
      }
    });
  }

  void _clearMod(String which) {
    setState(() {
      switch (which) {
        case 'ctrl':
          _modCtrl = _ModState.off;
        case 'alt':
          _modAlt = _ModState.off;
        case 'win':
          _modWin = _ModState.off;
        case 'shift':
          _modShift = _ModState.off;
      }
    });
  }

  void _consumeLatchedModifiers() {
    if (_modCtrl == _ModState.latched ||
        _modAlt == _ModState.latched ||
        _modWin == _ModState.latched ||
        _modShift == _ModState.latched) {
      setState(() {
        if (_modCtrl == _ModState.latched) _modCtrl = _ModState.off;
        if (_modAlt == _ModState.latched) _modAlt = _ModState.off;
        if (_modWin == _ModState.latched) _modWin = _ModState.off;
        if (_modShift == _ModState.latched) _modShift = _ModState.off;
      });
    }
  }

  void _recordLiveLabel(String label) {
    if (_hideLiveLog) return;
    setState(() {
      _liveRecentLabels.insert(0, label);
      if (_liveRecentLabels.length > 10) {
        _liveRecentLabels.removeLast();
      }
    });
  }

  void _resetLiveField({String word = ''}) {
    _liveSentWord = word;
    _resettingLive = true;
    final full = '$_liveSentinel$word';
    _liveCtrl.value = TextEditingValue(
      text: full,
      selection: TextSelection.collapsed(offset: full.length),
    );
    _resettingLive = false;
  }

  void _enqueueLiveKeystrokes(List<HidKeystroke> ks) {
    if (ks.isEmpty) return;
    _liveQueue.addAll(ks);
    if (!_liveFlushing) {
      unawaited(_flushLiveQueue());
    }
  }

  Future<void> _flushLiveQueue() async {
    _liveFlushing = true;
    try {
      while (_liveQueue.isNotEmpty && mounted) {
        final count = _liveQueue.length.clamp(1, 16);
        final batch = _liveQueue.sublist(0, count);
        _liveQueue.removeRange(0, count);
        try {
          await widget.controller.sendLiveKeystrokes(batch);
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Live key error: $e'),
                duration: const Duration(seconds: 2),
              ),
            );
          }
          _liveQueue.clear();
          break;
        }
      }
    } finally {
      _liveFlushing = false;
    }
  }

  void _onLiveChanged(String val) {
    if (_resettingLive) return;
    final mods = _activeModBits;
    final edit = computeLiveTypingEdit(
      previousWord: _liveSentWord,
      rawFieldValue: val,
      activeModifiers: mods,
      layout: _effectiveLayout,
      sentinel: _liveSentinel,
    );
    _liveSentWord = edit.nextWord;
    if (edit.keystrokes.isNotEmpty) {
      _enqueueLiveKeystrokes(edit.keystrokes);
    }
    if (edit.logLabel != null && edit.logLabel!.isNotEmpty) {
      _recordLiveLabel(
        mods != 0 ? '${_formatModPrefix(mods)}${edit.logLabel}' : edit.logLabel!,
      );
    }
    if (edit.consumeModifiers) {
      _consumeLatchedModifiers();
    }
    if (edit.resetField) {
      _resetLiveField(word: edit.nextWord);
    }
  }

  void _onLiveSubmitted(String _) {
    final mods = _activeModBits;
    _enqueueLiveKeystrokes([HidKeystroke(mods, 0x28)]); // Enter
    final word = _liveSentWord;
    _recordLiveLabel('${_formatModPrefix(mods)}${word.isNotEmpty ? '$word↵' : '↵'}');
    _consumeLatchedModifiers();
    _resetLiveField();
    _liveFocusNode.requestFocus();
  }

  void _sendLiveSpecial(int keycode, String label) {
    HapticFeedback.lightImpact();
    final mods = _activeModBits;
    _enqueueLiveKeystrokes([HidKeystroke(mods, keycode)]);
    _recordLiveLabel('${_formatModPrefix(mods)}$label');
    _consumeLatchedModifiers();
    if (keycode == 0x2A && mods == 0 && _liveSentWord.isNotEmpty) {
      final runes = _liveSentWord.runes.toList();
      final popped = String.fromCharCodes(runes.sublist(0, runes.length - 1));
      _resetLiveField(word: popped);
    } else if (_liveSentWord.isNotEmpty) {
      _resetLiveField();
    }
  }

  KeyboardLayoutProfile get _effectiveLayout {
    final ctrl = widget.controller;
    final enabled = ctrl.enabledLayouts;
    if (_overrideLayoutId != null) {
      final match = enabled.where((l) => l.id == _overrideLayoutId);
      if (match.isNotEmpty) return match.first;
    }
    return ctrl.defaultLayout;
  }

  void _openDevices() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DevicesScreen(controller: widget.controller),
      ),
    );
  }

  void _openPresets() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PresetsScreen(controller: widget.controller),
      ),
    );
  }

  Future<void> _runPreset(String presetId) async {
    try {
      final msg = await widget.controller.runPresetById(presetId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Preset error: $e')),
      );
    }
  }

  Future<void> _send() async {
    final text = _textCtrl.text;
    if (text.isEmpty) return;

    final layout = _effectiveLayout;
    final encoded = HidKeymap.encodeText(
      text,
      layout,
      pressEnter: widget.controller.settings.pressEnterAfterTyping,
    );
    if (encoded.hasUnmappable) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Unsupported characters'),
          content: Text(
            'These characters cannot be typed on ${layout.name} '
            'and will be skipped: ${encoded.unmappableChars.join(' ')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Type anyway'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    if (encoded.keystrokes.isEmpty) return;

    try {
      final results =
          await widget.controller.sendKeystrokesToSelected(encoded.keystrokes);
      if (!mounted) return;
      _textCtrl.clear();
      setState(() {});
      final okCount = results.where((r) => r.ok).length;
      final summary = results.length == 1
          ? (results.first.error ??
              '${results.first.deviceName}: ${results.first.ack!.status.name}')
          : 'Sent to $okCount / ${results.length} dongles';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(summary)),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Type error: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final enabledLayouts = ctrl.enabledLayouts;
    final layout = _effectiveLayout;
    final preview = HidKeymap.encodeText(_textCtrl.text, layout);
    final targets = ctrl.activeTargets;

    final canSend =
        targets.isNotEmpty && !ctrl.busyTyping && _textCtrl.text.isNotEmpty;

    final buttonLabel = ctrl.busyTyping
        ? 'Typing...'
        : (targets.length <= 1
            ? 'Type'
            : 'Type · ${targets.length} dongles');

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _TargetDongleCard(
          controller: ctrl,
          onOpenDevices: _openDevices,
        ),
        const SizedBox(height: 14),
        Container(
          height: 38,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: GhostColors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: GhostColors.border),
          ),
          child: Row(
            children: [
              _TypeModeTab(
                label: context.l10n.t('type_mode_batch'),
                icon: Icons.text_fields_rounded,
                selected: _mode == _TypeMode.batch,
                onTap: () {
                  if (_liveSentWord.isNotEmpty) _resetLiveField();
                  setState(() => _mode = _TypeMode.batch);
                },
              ),
              _TypeModeTab(
                label: context.l10n.t('type_mode_live'),
                icon: Icons.keyboard_rounded,
                selected: _mode == _TypeMode.live,
                onTap: () {
                  setState(() => _mode = _TypeMode.live);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _liveFocusNode.requestFocus();
                  });
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (_mode == _TypeMode.live)
          ..._buildLiveKeyboardSection(ctrl, enabledLayouts, layout, targets.isNotEmpty)
        else ...[
        AutofillGroup(
          child: TextField(
            controller: _textCtrl,
            obscureText: _obscure,
            autofillHints: const [AutofillHints.password],
            enableSuggestions: false,
            autocorrect: false,
            maxLines: 1,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: context.l10n.t('type_field_label'),
              hintText: 'Paste, type, or use OS Autofill',
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: _obscure ? 'Show' : 'Hide',
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 20,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                  if (_textCtrl.text.isNotEmpty)
                    IconButton(
                      tooltip: context.l10n.t('action_clear'),
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () => setState(() => _textCtrl.clear()),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),
        const Text(
          'Keyboard Layout',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: GhostColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        LayoutSelector(
          layouts: enabledLayouts,
          selectedId: layout.id,
          onChanged: (id) => setState(() => _overrideLayoutId = id),
        ),
        if (preview.hasUnmappable)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              'Unsupported on ${layout.name}: ${preview.unmappableChars.join(' ')}',
              style: const TextStyle(color: GhostColors.danger, fontSize: 13),
            ),
          ),
        const SizedBox(height: 20),
        _SendActionButton(
          enabled: canSend,
          busy: ctrl.busyTyping,
          label: buttonLabel,
          onTap: canSend ? _send : null,
        ),
        if (ctrl.busyTyping) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: ctrl.abortTyping,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              foregroundColor: GhostColors.danger,
              side: const BorderSide(color: GhostColors.danger),
            ),
            icon: const Icon(Icons.stop_rounded, size: 18),
            label: Text(context.l10n.t('action_abort')),
          ),
        ],
        if (ctrl.lastStatusMessage != null) ...[
          const SizedBox(height: 16),
          Text(
            ctrl.lastStatusMessage!,
            style: const TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
        ],
        const SizedBox(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              context.l10n.t('type_btn_presets'),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: GhostColors.textSecondary,
              ),
            ),
            TextButton.icon(
              onPressed: _openPresets,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              icon: Icon(
                ctrl.presets.isEmpty ? Icons.add_rounded : Icons.tune_rounded,
                size: 16,
              ),
              label: Text(ctrl.presets.isEmpty ? 'Add' : 'Manage'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (ctrl.presets.isEmpty)
          Card(
            child: ListTile(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              leading: const Icon(
                Icons.widgets_outlined,
                color: GhostColors.textSecondary,
              ),
              title: const Text(
                'Create quick presets & 4×4 home widget',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
              ),
              subtitle: const Text(
                'e.g. User → Tab → Pass → Enter in one tap',
                style: TextStyle(
                  fontSize: 11,
                  color: GhostColors.textSecondary,
                ),
              ),
              trailing: const Icon(
                Icons.chevron_right_rounded,
                color: GhostColors.textSecondary,
              ),
              onTap: _openPresets,
            ),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: ctrl.presets.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
              mainAxisExtent: 82,
            ),
            itemBuilder: (context, index) {
              final preset = ctrl.presets[index];
              final busy = ctrl.busyTyping || targets.isEmpty;
              return Card(
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: busy ? null : () => _runPreset(preset.id),
                  onLongPress: _openPresets,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Icon(
                              presetIconData(preset.iconKey),
                              size: 16,
                              color: busy
                                  ? GhostColors.textSecondary
                                  : GhostColors.textPrimary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                preset.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          preset.stepSummary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }

  List<Widget> _buildLiveKeyboardSection(
    AppController ctrl,
    List<KeyboardLayoutProfile> enabledLayouts,
    KeyboardLayoutProfile layout,
    bool hasTargets,
  ) {
    final navKeys = const [
      (code: 0x29, label: 'Esc'),
      (code: 0x2B, label: 'Tab'),
      (code: 0x4C, label: 'Del'),
      (code: 0x4A, label: 'Home'),
      (code: 0x4D, label: 'End'),
      (code: 0x4B, label: 'PgUp'),
      (code: 0x4E, label: 'PgDn'),
    ];
    final arrowKeys = const [
      (code: 0x50, label: '←'),
      (code: 0x52, label: '↑'),
      (code: 0x51, label: '↓'),
      (code: 0x4F, label: '→'),
      (code: 0x2A, label: '⌫'),
      (code: 0x28, label: '↵'),
    ];

    return [
      TextField(
        controller: _liveCtrl,
        focusNode: _liveFocusNode,
        enabled: hasTargets,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.send,
        onChanged: _onLiveChanged,
        onSubmitted: _onLiveSubmitted,
        style: const TextStyle(fontSize: 15),
        decoration: InputDecoration(
          labelText: 'Live Keyboard',
          hintText: hasTargets
              ? context.l10n.t('type_live_hint')
              : 'Connect a dongle first',
          helperText: 'Tap modifier once to latch, twice to lock',
          suffixIcon: IconButton(
            tooltip: _hideLiveLog ? 'Show recent keys' : 'Hide recent keys',
            icon: Icon(
              _hideLiveLog
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 19,
            ),
            onPressed: () => setState(() {
              _hideLiveLog = !_hideLiveLog;
              if (_hideLiveLog) _liveRecentLabels.clear();
            }),
          ),
        ),
      ),
      if (!_hideLiveLog && _liveRecentLabels.isNotEmpty) ...[
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: _liveRecentLabels
              .map(
                (label) => Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: GhostColors.surfaceHigh,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: GhostColors.border),
                  ),
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ),
              )
              .toList(),
        ),
      ],
      const SizedBox(height: 14),
      const Text(
        'Modifiers',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: GhostColors.textSecondary,
        ),
      ),
      const SizedBox(height: 6),
      Row(
        children: [
          Expanded(
            child: _StickyModKey(
              label: 'Ctrl',
              state: _modCtrl,
              onTap: () => _cycleMod('ctrl'),
              onLongPress: () => _clearMod('ctrl'),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _StickyModKey(
              label: 'Alt',
              state: _modAlt,
              onTap: () => _cycleMod('alt'),
              onLongPress: () => _clearMod('alt'),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _StickyModKey(
              label: 'Win',
              state: _modWin,
              onTap: () => _cycleMod('win'),
              onLongPress: () => _clearMod('win'),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _StickyModKey(
              label: 'Shift',
              state: _modShift,
              onTap: () => _cycleMod('shift'),
              onLongPress: () => _clearMod('shift'),
            ),
          ),
        ],
      ),
      const SizedBox(height: 14),
      const Text(
        'Navigation & Arrows',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: GhostColors.textSecondary,
        ),
      ),
      const SizedBox(height: 6),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: navKeys
              .map(
                (k) => Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: _LiveKeyCap(
                    label: k.label,
                    onTap: hasTargets
                        ? () => _sendLiveSpecial(k.code, k.label)
                        : null,
                  ),
                ),
              )
              .toList(),
        ),
      ),
      const SizedBox(height: 8),
      Row(
        children: arrowKeys
            .map(
              (k) => Expanded(
                child: Padding(
                  padding: EdgeInsets.only(
                    right: k == arrowKeys.last ? 0 : 6,
                  ),
                  child: _LiveKeyCap(
                    label: k.label,
                    expand: true,
                    onTap: hasTargets
                        ? () => _sendLiveSpecial(k.code, k.label)
                        : null,
                  ),
                ),
              ),
            )
            .toList(),
      ),
      const SizedBox(height: 14),
      const Text(
        'Function Keys',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: GhostColors.textSecondary,
        ),
      ),
      const SizedBox(height: 6),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: List.generate(12, (i) {
            final label = 'F${i + 1}';
            final code = 0x3A + i;
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _LiveKeyCap(
                label: label,
                onTap: hasTargets ? () => _sendLiveSpecial(code, label) : null,
              ),
            );
          }),
        ),
      ),
      const SizedBox(height: 18),
      const Text(
        'Keyboard Layout',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: GhostColors.textSecondary,
        ),
      ),
      const SizedBox(height: 8),
      LayoutSelector(
        layouts: enabledLayouts,
        selectedId: layout.id,
        onChanged: (id) => setState(() => _overrideLayoutId = id),
      ),
    ];
  }
}

class _TypeModeTab extends StatelessWidget {
  const _TypeModeTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: double.infinity,
          decoration: BoxDecoration(
            color: selected ? GhostColors.surfaceHigh : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: selected
                    ? GhostColors.textPrimary
                    : GhostColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected
                      ? GhostColors.textPrimary
                      : GhostColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StickyModKey extends StatelessWidget {
  const _StickyModKey({
    required this.label,
    required this.state,
    required this.onTap,
    required this.onLongPress,
  });

  final String label;
  final _ModState state;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final bg = switch (state) {
      _ModState.off => GhostColors.surface,
      _ModState.latched => GhostColors.surfaceHigh,
      _ModState.locked => GhostColors.textPrimary,
    };
    final fg = switch (state) {
      _ModState.off => GhostColors.textSecondary,
      _ModState.latched => GhostColors.textPrimary,
      _ModState.locked => GhostColors.bg,
    };
    final borderColor = switch (state) {
      _ModState.off => GhostColors.border,
      _ModState.latched => GhostColors.textPrimary,
      _ModState.locked => GhostColors.textPrimary,
    };
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
              if (state == _ModState.locked) ...[
                const SizedBox(width: 4),
                Icon(Icons.lock_rounded, size: 12, color: fg),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveKeyCap extends StatelessWidget {
  const _LiveKeyCap({
    required this.label,
    required this.onTap,
    this.expand = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: GhostColors.surface,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 42,
          padding: EdgeInsets.symmetric(horizontal: expand ? 4 : 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: GhostColors.border),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: onTap != null
                  ? GhostColors.textPrimary
                  : GhostColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SendActionButton extends StatelessWidget {
  const _SendActionButton({
    required this.enabled,
    required this.busy,
    required this.label,
    required this.onTap,
  });

  final bool enabled;
  final bool busy;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bgColor = enabled ? GhostColors.textPrimary : GhostColors.surfaceHigh;
    final fgColor = enabled ? GhostColors.bg : GhostColors.textSecondary;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          height: 56,
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: enabled ? GhostColors.textPrimary : GhostColors.border,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: fgColor,
                  ),
                )
              else
                GhostLogoMark(size: 18, color: fgColor),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                  color: fgColor,
                ),
              ),
              if (!busy) ...[
                const SizedBox(width: 6),
                Icon(Icons.arrow_forward_rounded, size: 18, color: fgColor),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TargetDongleCard extends StatelessWidget {
  const _TargetDongleCard({
    required this.controller,
    required this.onOpenDevices,
  });

  final AppController controller;
  final VoidCallback onOpenDevices;

  Color _dotColor(DongleRuntimeState state) {
    if (state.authenticated && state.usbReady) return GhostColors.ready;
    if (state.authenticated) return GhostColors.warning;
    return GhostColors.textSecondary;
  }

  String _statusText(DongleRuntimeState state) {
    if (state.connecting) return 'Connecting...';
    if (state.authenticated && state.usbReady) return 'USB Ready';
    if (state.authenticated) return 'BLE Connected · USB not ready';
    return 'Tap Connect or Type to auto-connect';
  }

  @override
  Widget build(BuildContext context) {
    final devices = controller.pairedDevices;
    final connected = controller.connectedDevices;

    if (devices.isEmpty) {
      return Card(
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          leading: const Icon(Icons.usb_rounded, color: GhostColors.textSecondary),
          title: const Text(
            'No GHOST Dongle paired',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
          ),
          subtitle: const Text(
            'Pair your GHOST Dongle to start typing',
            style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
          ),
          trailing: FilledButton(
            onPressed: onOpenDevices,
            child: const Text('Pair'),
          ),
        ),
      );
    }

    if (connected.isEmpty) {
      final anyConnecting =
          devices.any((d) => controller.ble.stateFor(d.id).connecting);
      final scanning = controller.isAutoScanning;
      final busy = anyConnecting || scanning;

      return Card(
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          onTap: onOpenDevices,
          leading: busy
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Container(
                  width: 10,
                  height: 10,
                  decoration: const BoxDecoration(
                    color: GhostColors.textSecondary,
                    shape: BoxShape.circle,
                  ),
                ),
          title: Text(
            anyConnecting
                ? 'Connecting to GHOST Dongle...'
                : (scanning
                    ? 'Searching for GHOST Dongle...'
                    : 'No GHOST Dongle connected'),
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            'Plug dongle into PC to auto-connect · ${devices.length} paired',
            style: const TextStyle(fontSize: 12, color: GhostColors.textSecondary),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!busy)
                OutlinedButton(
                  onPressed: controller.triggerReconnectScan,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text('Reconnect', style: TextStyle(fontSize: 12)),
                ),
              const SizedBox(width: 4),
              const Icon(
                Icons.chevron_right_rounded,
                color: GhostColors.textSecondary,
              ),
            ],
          ),
        ),
      );
    }

    if (connected.length == 1) {
      final dev = connected.first;
      final state = controller.ble.stateFor(dev.id);
      final dot = _dotColor(state);

      return Card(
        child: ListTile(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          onTap: onOpenDevices,
          leading: Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
          ),
          title: Text(
            dev.displayName,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            _statusText(state),
            style: const TextStyle(fontSize: 12, color: GhostColors.textSecondary),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                onPressed: () => controller.disconnectDevice(dev.id),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                child: const Text('Disconnect', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 4),
              const Icon(
                Icons.chevron_right_rounded,
                color: GhostColors.textSecondary,
              ),
            ],
          ),
        ),
      );
    }

    final activeIds = controller.activeTargets.map((d) => d.id).toSet();
    final allSelected = controller.isAllTargetsSelected;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Connected (${activeIds.length}/${connected.length})',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: controller.selectAllTargets,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: allSelected
                          ? GhostColors.textPrimary
                          : GhostColors.surfaceHigh,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: GhostColors.border),
                    ),
                    child: Text(
                      allSelected ? 'All selected' : 'Select all',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: allSelected
                            ? GhostColors.bg
                            : GhostColors.textPrimary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                InkWell(
                  onTap: onOpenDevices,
                  borderRadius: BorderRadius.circular(8),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(
                      Icons.settings_bluetooth_rounded,
                      size: 18,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: connected.map((dev) {
                final isSelected = activeIds.contains(dev.id);
                final state = controller.ble.stateFor(dev.id);
                final dot = _dotColor(state);

                return GestureDetector(
                  onTap: () => controller.toggleTarget(dev.id),
                  onLongPress: () => controller.selectOnlyTarget(dev.id),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? GhostColors.textPrimary
                          : GhostColors.surfaceHigh,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: isSelected
                            ? GhostColors.textPrimary
                            : GhostColors.border,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: dot,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          dev.displayName,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: isSelected
                                ? GhostColors.bg
                                : GhostColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ),
      ),
    );
  }
}
