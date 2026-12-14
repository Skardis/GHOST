import 'package:flutter/material.dart';

import '../main.dart';
import '../models/fido_drive.dart';
import '../protocol/fido_backup.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';

class PasskeysScreen extends StatefulWidget {
  const PasskeysScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<PasskeysScreen> createState() => _PasskeysScreenState();
}

class _PasskeysScreenState extends State<PasskeysScreen> {
  String? _selectedDeviceId;
  bool _loading = false;
  FidoInfo? _info;
  List<FidoResidentCred> _creds = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    final ctrl = widget.controller;
    if (ctrl.selectedTargets.isNotEmpty) {
      _selectedDeviceId = ctrl.selectedTargets.first.id;
    } else if (ctrl.pairedDevices.isNotEmpty) {
      _selectedDeviceId = ctrl.pairedDevices.first.id;
    }
    if (_selectedDeviceId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    }
  }

  Future<void> _refresh() async {
    final id = _selectedDeviceId;
    if (id == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await widget.controller.refreshFidoInfo(id);
      final creds = await widget.controller.listFidoResidentCreds(id);
      if (!mounted) return;
      setState(() {
        _info = info;
        _creds = creds;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteCred(FidoResidentCred cred) async {
    final id = _selectedDeviceId;
    if (id == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Passkey?'),
        content: Text(
          'Remove resident passkey for ${cred.rpId.isEmpty ? "(unknown site)" : cred.rpId}'
          '${cred.userName.isNotEmpty ? " (${cred.userName})" : ""} from this GHOST Dongle?\n\n'
          'You will no longer be able to sign in with this passkey unless you re-register or restore a backup.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: GhostColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _loading = true);
    try {
      await widget.controller.deleteFidoCred(id, cred.slot);
      await _refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted ${cred.rpId}')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Delete failed: $e')),
      );
    }
  }

  Future<void> _exportBackup() async {
    final id = _selectedDeviceId;
    if (id == null) return;

    final passCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? mismatch;
    final passphrase = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Export Encrypted FIDO2 Backup'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'This exports your FIDO2 master secret (all standard 2FA keys) and all resident passkeys encrypted with AES-256-GCM.',
                style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passCtrl,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Backup passphrase'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: confirmCtrl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: 'Confirm passphrase',
                  errorText: mismatch,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final p1 = passCtrl.text;
                final p2 = confirmCtrl.text;
                if (p1.length < 6) {
                  setDlgState(() => mismatch = 'Use at least 6 characters');
                  return;
                }
                if (p1 != p2) {
                  setDlgState(() => mismatch = 'Passphrases do not match');
                  return;
                }
                Navigator.pop(ctx, p1);
              },
              child: const Text('Encrypt & Save'),
            ),
          ],
        ),
      ),
    );
    passCtrl.dispose();
    confirmCtrl.dispose();

    if (passphrase == null) return;

    setState(() => _loading = true);
    try {
      final encryptedBytes =
          await widget.controller.exportEncryptedFidoBackup(id, passphrase);
      final saved = await NativeBridge.saveFile(
        'ghost_fido_backup.ghostfido',
        encryptedBytes,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved
                ? 'Encrypted FIDO2 backup saved'
                : 'Backup save cancelled',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Export failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _importBackup() async {
    final id = _selectedDeviceId;
    if (id == null) return;

    final picked = await NativeBridge.pickFile();
    if (picked == null) return;
    if (!mounted) return;

    final passCtrl = TextEditingController();
    final passphrase = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Decrypt FIDO2 Backup'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'File: ${picked.name}',
              style: const TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: passCtrl,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Backup passphrase'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, passCtrl.text),
            child: const Text('Decrypt'),
          ),
        ],
      ),
    );
    passCtrl.dispose();

    if (passphrase == null || passphrase.isEmpty) return;

    FidoBackupBundle bundle;
    try {
      bundle = await FidoBackupCrypto.decryptBackup(
        fileBytes: picked.bytes,
        passphrase: passphrase,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$e')),
      );
      return;
    }

    if (!mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore FIDO2 Keys?'),
        content: Text(
          'This backup contains ${bundle.creds.length} resident passkey(s) and sign counter ${bundle.signCounter}.\n\n'
          'Restoring will REPLACE the current FIDO2 master secret and resident passkeys on this dongle.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: GhostColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (confirm != true) {
      bundle.masterSecret.fillRange(0, bundle.masterSecret.length, 0);
      return;
    }

    setState(() => _loading = true);
    try {
      await widget.controller.importEncryptedFidoBackup(id, bundle);
      await _refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Restored ${bundle.creds.length} resident passkey(s)'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Import failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final paired = widget.controller.pairedDevices;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Security Key (FIDO2)'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: paired.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Pair a GHOST Dongle first to inspect or back up FIDO2 passkeys.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: GhostColors.textSecondary),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (paired.length > 1) ...[
                  DropdownButtonFormField<String>(
                    initialValue: _selectedDeviceId,
                    decoration: const InputDecoration(labelText: 'Target Dongle'),
                    items: paired
                        .map(
                          (d) => DropdownMenuItem(
                            value: d.id,
                            child: Text(d.displayName),
                          ),
                        )
                        .toList(),
                    onChanged: _loading
                        ? null
                        : (v) {
                            if (v == null) return;
                            setState(() => _selectedDeviceId = v);
                            _refresh();
                          },
                  ),
                  const SizedBox(height: 12),
                ],
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _info == null
                              ? 'Reading security key...'
                              : '${_info!.residentCount} / ${_info!.maxResident} resident passkeys · ${_info!.signCounter} signatures',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'Standard 2FA security keys are derived cryptographically from the dongle master secret and do not use resident slots.',
                          style: TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _loading ? null : _exportBackup,
                                icon: const Icon(Icons.upload_rounded, size: 18),
                                label: const Text('Export Backup'),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _loading ? null : _importBackup,
                                icon: const Icon(Icons.download_rounded, size: 18),
                                label: const Text('Import Backup'),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Stored Resident Passkeys',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                  )
                else if (_error != null)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: GhostColors.danger,
                        ),
                      ),
                    ),
                  )
                else if (_creds.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(18),
                      child: Center(
                        child: Text(
                          'No resident passkeys stored on this dongle.',
                          style: TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  ..._creds.map(
                    (cred) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        child: ListTile(
                          leading: const Icon(Icons.vpn_key_outlined, size: 20),
                          title: Text(
                            cred.rpId.isNotEmpty ? cred.rpId : '(unknown site)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          subtitle: Text(
                            '${cred.userName.isNotEmpty ? cred.userName : "No username"} · Slot #${cred.slot + 1}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              color: GhostColors.textSecondary,
                            ),
                          ),
                          trailing: IconButton(
                            tooltip: 'Delete Passkey',
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              color: GhostColors.danger,
                            ),
                            onPressed: () => _deleteCred(cred),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
