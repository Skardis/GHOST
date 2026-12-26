import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';

class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  String? _selectedDeviceId;
  bool _loading = false;
  bool _clearing = false;
  bool _hasCrash = false;
  String? _reportText;
  String? _error;

  @override
  void initState() {
    super.initState();
    final connected = widget.controller.connectedDevices;
    if (connected.isNotEmpty) {
      _selectedDeviceId = connected.first.id;
      _loadReport();
    }
  }

  String get _platformLabel {
    if (kIsWeb) return 'web';
    return '${Platform.operatingSystem} ${Platform.operatingSystemVersion}';
  }

  Future<void> _loadReport() async {
    final deviceId = _selectedDeviceId;
    if (deviceId == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ctrl = widget.controller;
      final res = await ctrl.getDiagLog(deviceId);
      final dev = ctrl.pairedDevices.where((d) => d.id == deviceId).firstOrNull;
      final fw = ctrl.otaInfoFor(deviceId);
      final header = StringBuffer()
        ..writeln('App: v${ctrl.appVersion} ($_platformLabel)')
        ..writeln(
          'Dongle: ${dev?.displayName ?? deviceId}'
          '${fw != null ? ' (FW v${fw.fwMajor}.${fw.fwMinor})' : ''}',
        )
        ..writeln();
      if (!mounted) return;
      setState(() {
        _hasCrash = res.hasCrash;
        _reportText = '$header${res.text.trimRight()}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Failed to read diagnostics: $e';
        _reportText = null;
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _clearCrashLog() async {
    final deviceId = _selectedDeviceId;
    if (deviceId == null || !_hasCrash) return;
    setState(() => _clearing = true);
    try {
      await widget.controller.clearDiagLog(deviceId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Saved crash log cleared from dongle.')),
      );
      await _loadReport();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to clear crash log: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _clearing = false);
      }
    }
  }

  Future<void> _copyReport() async {
    final text = _reportText;
    if (text == null || text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Diagnostic report copied to clipboard.')),
    );
  }

  Future<void> _saveReport() async {
    final text = _reportText;
    if (text == null || text.isEmpty) return;
    final ts = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .split('.')
        .first;
    final fileName = 'ghost-crash-report-$ts.txt';
    final ok = await NativeBridge.saveFile(
      fileName,
      Uint8List.fromList(utf8.encode(text)),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Saved $fileName'
              : 'Could not save file on this platform — use Copy instead.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final connected = widget.controller.connectedDevices;
        if (_selectedDeviceId == null && connected.isNotEmpty) {
          _selectedDeviceId = connected.first.id;
        } else if (_selectedDeviceId != null &&
            !connected.any((d) => d.id == _selectedDeviceId)) {
          _selectedDeviceId = connected.isNotEmpty ? connected.first.id : null;
        }

        return Scaffold(
          appBar: AppBar(
            title: Text(context.l10n.t('diag_title')),
            actions: [
              IconButton(
                tooltip: 'Refresh',
                onPressed:
                    (_loading || _selectedDeviceId == null) ? null : _loadReport,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.verified_user_outlined,
                        size: 20,
                        color: GhostColors.ready,
                      ),
                      SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Privacy-safe: logs only contain firmware version, reset reason, command opcodes, and crash backtrace addresses. Typed text, passwords, keys, FIDO2 data, and filenames are never recorded.',
                          style: TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              if (connected.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'Connect a GHOST dongle via BLE to read diagnostics. If a crash occurred, CRASH.TXT is also written to the internal 1.25 MB USB drive on reboot.',
                      style: TextStyle(
                        fontSize: 13,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                  ),
                )
              else ...[
                if (connected.length > 1) ...[
                  DropdownButtonFormField<String>(
                    initialValue: _selectedDeviceId,
                    decoration: const InputDecoration(
                      labelText: 'Connected Dongle',
                      border: OutlineInputBorder(),
                    ),
                    items: connected
                        .map(
                          (d) => DropdownMenuItem<String>(
                            value: d.id,
                            child: Text(d.displayName),
                          ),
                        )
                        .toList(),
                    onChanged: (val) {
                      if (val == null || val == _selectedDeviceId) return;
                      setState(() => _selectedDeviceId = val);
                      _loadReport();
                    },
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: (_hasCrash
                                ? GhostColors.warning
                                : GhostColors.ready)
                            .withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: _hasCrash
                              ? GhostColors.warning
                              : GhostColors.ready,
                        ),
                      ),
                      child: Text(
                        _hasCrash ? 'CRASH REPORT SAVED' : 'LIVE DIAGNOSTICS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: _hasCrash
                              ? GhostColors.warning
                              : GhostColors.ready,
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (_loading)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (_error != null)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: GhostColors.danger,
                        ),
                      ),
                    ),
                  )
                else if (_reportText != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: GhostColors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: GhostColors.border),
                    ),
                    child: SelectableText(
                      _reportText!,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                        height: 1.4,
                      ),
                    ),
                  )
                else if (!_loading)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(14),
                      child: Text(
                        'Tap Refresh to load diagnostic report.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed:
                          (_reportText == null || _loading) ? null : _copyReport,
                      icon: const Icon(Icons.copy_rounded, size: 17),
                      label: const Text('Copy'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed:
                          (_reportText == null || _loading) ? null : _saveReport,
                      icon: const Icon(Icons.save_alt_rounded, size: 17),
                      label: const Text('Save .txt'),
                    ),
                    OutlinedButton.icon(
                      onPressed: (!_hasCrash || _clearing || _loading)
                          ? null
                          : _clearCrashLog,
                      icon: const Icon(Icons.delete_outline_rounded, size: 17),
                      label: Text(_clearing ? 'Clearing...' : 'Clear Crash Log'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
