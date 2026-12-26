import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../models/ghost_device.dart';
import '../state/app_controller.dart';

class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  StreamSubscription<List<DiscoveredGhostDevice>>? _scanSub;
  List<DiscoveredGhostDevice> _discovered = const [];
  bool _scanning = false;

  @override
  void dispose() {
    _scanSub?.cancel();
    widget.controller.setAutoConnectSuspended(false);
    super.dispose();
  }

  void _startScan() {
    _scanSub?.cancel();
    widget.controller.setAutoConnectSuspended(true);
    setState(() {
      _scanning = true;
      _discovered = const [];
    });
    _scanSub = widget.controller.ble.scanDevices().listen(
      (list) {
        if (mounted) setState(() => _discovered = list);
      },
      onDone: () {
        widget.controller.setAutoConnectSuspended(false);
        if (mounted) setState(() => _scanning = false);
      },
      onError: (e) {
        widget.controller.setAutoConnectSuspended(false);
        if (mounted) {
          setState(() => _scanning = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Scan error: $e')),
          );
        }
      },
    );
  }

  Future<void> _rename(PairedGhostDevice dev) async {
    final textCtrl = TextEditingController(text: dev.alias ?? '');
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Rename ${dev.bleName}'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          maxLength: 24,
          decoration: InputDecoration(
            labelText: 'Custom nickname',
            hintText: dev.bleName,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          if ((dev.alias ?? '').isNotEmpty)
            TextButton(
              onPressed: () => Navigator.pop(ctx, ''),
              child: const Text('Reset'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, textCtrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (next != null) {
      await widget.controller.renameDevice(dev.id, next);
    }
  }

  Future<void> _pair(DiscoveredGhostDevice dev) async {
    await widget.controller.ble.stopScan();
    if (mounted) setState(() => _scanning = false);

    final sasNotifier = ValueNotifier<String?>(null);
    var dialogOpen = true;

    if (!mounted) {
      sasNotifier.dispose();
      return;
    }
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ValueListenableBuilder<String?>(
        valueListenable: sasNotifier,
        builder: (ctx, currentSas, _) => AlertDialog(
          title: Text(
            currentSas == null ? 'Pairing ${dev.name}' : 'Confirm on ${dev.name}',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (currentSas == null) ...[
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                const Text('Exchanging keys over BLE...'),
              ] else ...[
                const Text('Verification code (SAS):'),
                const SizedBox(height: 8),
                Text(
                  currentSas,
                  style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                        letterSpacing: 4,
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Press the physical BOOT button on your GHOST Dongle within 60 seconds to confirm pairing.',
                  textAlign: TextAlign.center,
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                dialogOpen = false;
                Navigator.of(ctx).pop();
                widget.controller.disconnectDevice(dev.id);
              },
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    ).then((_) => dialogOpen = false);

    try {
      await widget.controller.pairDevice(
        deviceId: dev.id,
        deviceName: dev.name,
        onSasReady: (sas) {
          sasNotifier.value = sas;
        },
      );
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Paired with ${dev.name}!')),
        );
      }
    } catch (e) {
      if (mounted && dialogOpen) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Pairing failed: $e')),
        );
      }
    } finally {
      sasNotifier.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.t('devices_title'))),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final ctrl = widget.controller;
          final paired = ctrl.pairedDevices;

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (paired.isNotEmpty) ...[
                Text(
                  context.l10n.t('devices_paired'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                for (final dev in paired) ...[
                  _PairedTile(
                    device: dev,
                    state: ctrl.ble.stateFor(dev.id),
                    onConnect: () async {
                      try {
                        await ctrl.connectDevice(dev.id);
                      } catch (e) {
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Connect failed: $e')),
                        );
                      }
                    },
                    onDisconnect: () => ctrl.disconnectDevice(dev.id),
                    onRename: () => _rename(dev),
                    onForget: () => ctrl.forgetDevice(dev.id),
                  ),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 16),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    context.l10n.t('devices_nearby'),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _scanning ? null : _startScan,
                    icon: _scanning
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.radar_rounded, size: 18),
                    label: Text(
                      _scanning
                          ? context.l10n.t('devices_scanning')
                          : context.l10n.t('devices_scan'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Hold BOOT on a GHOST Dongle for 3 seconds to enter Pairing Mode (blinking blue LED).',
                style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
              ),
              const SizedBox(height: 12),
              for (final d in _discovered) ...[
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.usb_rounded),
                    title: Text(d.name),
                    subtitle: Text(
                      '${d.id} · ${d.rssi} dBm',
                      style: const TextStyle(
                        fontSize: 12,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                    trailing: FilledButton(
                      onPressed: () => _pair(d),
                      child: const Text('Pair'),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _PairedTile extends StatelessWidget {
  const _PairedTile({
    required this.device,
    required this.state,
    required this.onConnect,
    required this.onDisconnect,
    required this.onRename,
    required this.onForget,
  });

  final PairedGhostDevice device;
  final DongleRuntimeState state;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;
  final VoidCallback onRename;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final Color statusColor;
    final String statusText;
    if (state.authenticated && state.usbReady) {
      statusColor = GhostColors.ready;
      statusText = 'USB Ready';
    } else if (state.authenticated) {
      statusColor = GhostColors.warning;
      statusText = 'BLE Connected · USB not connected';
    } else if (state.connecting) {
      statusColor = GhostColors.textSecondary;
      statusText = 'Connecting...';
    } else {
      statusColor = GhostColors.textSecondary;
      statusText = device.alias != null ? device.bleName : device.id;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: statusColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    device.displayName,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    statusText,
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (state.connecting)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else if (state.authenticated)
              OutlinedButton(
                onPressed: onDisconnect,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(context.l10n.t('action_disconnect')),
              )
            else
              FilledButton(
                onPressed: onConnect,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                child: Text(context.l10n.t('action_connect')),
              ),
            PopupMenuButton<String>(
              onSelected: (v) {
                if (v == 'rename') onRename();
                if (v == 'forget') onForget();
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'rename',
                  child: Text(context.l10n.t('action_rename')),
                ),
                const PopupMenuItem(value: 'forget', child: Text('Forget')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
