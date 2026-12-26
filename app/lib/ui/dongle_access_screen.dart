import 'package:flutter/material.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../protocol/ghost_session.dart';
import '../state/app_controller.dart';

class PairedPhonesScreen extends StatefulWidget {
  const PairedPhonesScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<PairedPhonesScreen> createState() => _PairedPhonesScreenState();
}

class _PairedPhonesScreenState extends State<PairedPhonesScreen> {
  List<DonglePairedPhone> _phones = const [];
  int _maxSlots = 60;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.controller.listDonglePairedPhones();
      if (!mounted) return;
      setState(() {
        _phones = res.phones;
        _maxSlots = res.maxSlots;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _rename(DonglePairedPhone phone) async {
    final ctrl = TextEditingController(text: phone.name);
    final nextName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.t('phones_rename_title')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 20,
          decoration: InputDecoration(
            labelText: context.l10n.t('phones_device_name'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.l10n.t('action_cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(context.l10n.t('action_save')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (nextName == null || nextName.isEmpty) return;
    try {
      final ack =
          await widget.controller.renameDonglePairedPhone(phone.keyId, nextName);
      if (!mounted) return;
      if (ack.status != GhostAckStatus.ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Rename failed: ${ack.status.name}')),
        );
        return;
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.t('action_error', {'error': '$e'}))),
      );
    }
  }

  Future<void> _delete(DonglePairedPhone phone) async {
    final l10n = context.l10n;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.t('phones_revoke_title', {'name': phone.name})),
        content: Text(
          phone.isCurrent
              ? l10n.t('phones_revoke_current')
              : l10n.t('phones_revoke_other'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.t('action_cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: GhostColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.t('action_revoke')),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      final ack = await widget.controller.deleteDonglePairedPhone(phone.keyId);
      if (!mounted) return;
      if (ack.status != GhostAckStatus.ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Revoke failed: ${ack.status.name}')),
        );
        return;
      }
      if (phone.isCurrent) {
        Navigator.of(context).pop();
        return;
      }
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.t('phones_title')),
        actions: [
          IconButton(
            tooltip: context.l10n.t('action_refresh'),
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  const Icon(Icons.devices_rounded, size: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.t('phones_slots_used', {
                            'count': '${_phones.length}',
                            'max': '$_maxSlots',
                          }),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          context.l10n.t('phones_tip'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  _error!,
                  style: const TextStyle(color: GhostColors.danger),
                ),
              ),
            )
          else if (_phones.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(child: Text(context.l10n.t('phones_empty'))),
            )
          else
            for (final phone in _phones) ...[
              Card(
                child: ListTile(
                  leading: Icon(
                    phone.isCurrent
                        ? Icons.phone_android_rounded
                        : Icons.devices_other_rounded,
                  ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(
                          phone.name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (phone.isCurrent) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x2238BDF8),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: const Color(0x6638BDF8)),
                          ),
                          child: Text(
                            context.l10n.t('phones_this_phone'),
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF38BDF8),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Text(
                    'ID: ${phone.keyIdHex}',
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: PopupMenuButton<String>(
                    onSelected: (v) {
                      if (v == 'rename') _rename(phone);
                      if (v == 'delete') _delete(phone);
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'rename',
                        child: Text(context.l10n.t('action_rename')),
                      ),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(
                          context.l10n.t('phones_revoke_access'),
                          style: const TextStyle(color: GhostColors.danger),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
        ],
      ),
    );
  }
}

class UsbIdentityScreen extends StatefulWidget {
  const UsbIdentityScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<UsbIdentityScreen> createState() => _UsbIdentityScreenState();
}

class _UsbIdentityScreenState extends State<UsbIdentityScreen> {
  UsbIdentityConfig _cfg = const UsbIdentityConfig();
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cfg = await widget.controller.getUsbIdentity();
      if (!mounted) return;
      setState(() => _cfg = cfg);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _apply(UsbIdentityConfig next) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.controller.setUsbIdentity(next);
      if (!mounted) return;
      setState(() => _cfg = saved);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.l10n.t('usb_id_updated')),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.t('usb_id_title'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        _error!,
                        style: const TextStyle(color: GhostColors.danger),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Card(
                  child: SwitchListTile(
                    title: Text(l10n.t('usb_id_stealth')),
                    subtitle: Text(
                      _cfg.isStealth
                          ? l10n.t('usb_id_stealth_on')
                          : l10n.t('usb_id_stealth_off'),
                      style: const TextStyle(
                        fontSize: 12,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                    value: _cfg.isStealth,
                    onChanged: _saving
                        ? null
                        : (val) => _apply(
                              _cfg.copyWith(
                                profile: val
                                    ? UsbProfileMode.stealthKeyboard
                                    : UsbProfileMode.normal,
                              ),
                            ),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: SwitchListTile(
                    title: Text(l10n.t('usb_id_hide_fido')),
                    subtitle: Text(
                      l10n.t('usb_id_hide_fido_sub'),
                      style: const TextStyle(
                        fontSize: 12,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                    value: _cfg.hideFidoInStealth,
                    onChanged: (_saving || !_cfg.isStealth)
                        ? null
                        : (val) => _apply(
                              _cfg.copyWith(hideFidoInStealth: val),
                            ),
                  ),
                ),
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    l10n.t('usb_id_note'),
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
