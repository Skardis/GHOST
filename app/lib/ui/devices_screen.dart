import 'dart:async';

import 'package:flutter/material.dart';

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
  bool _connecting = false;

  @override
  void dispose() {
    _scanSub?.cancel();
    super.dispose();
  }

  void _startScan() {
    _scanSub?.cancel();
    setState(() {
      _scanning = true;
      _discovered = const [];
    });
    _scanSub = widget.controller.ble.scanDevices().listen(
      (list) {
        if (mounted) setState(() => _discovered = list);
      },
      onDone: () {
        if (mounted) setState(() => _scanning = false);
      },
      onError: (e) {
        if (mounted) {
          setState(() => _scanning = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Scan error: $e')),
          );
        }
      },
    );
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
                  'Press the physical BOOT button on your ESP32-S3 within 60 seconds to confirm pairing.',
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
                widget.controller.ble.disconnect();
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
    final ctrl = widget.controller;
    final paired = ctrl.pairedDevice;
    final ble = ctrl.ble;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (paired != null) ...[
          Text('Paired Dongle', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: Icon(
                ble.isAuthenticated
                    ? Icons.bluetooth_connected
                    : Icons.bluetooth,
                color: ble.isAuthenticated ? Colors.greenAccent : null,
              ),
              title: Text(paired.name),
              subtitle: Text(
                ble.isAuthenticated
                    ? 'Authenticated (${ble.isUsbReady ? "USB HID Ready" : "USB Not Connected"})'
                    : paired.id,
              ),
              trailing: Wrap(
                spacing: 8,
                children: [
                  if (ble.isAuthenticated)
                    OutlinedButton(
                      onPressed: () => ble.disconnect(),
                      child: const Text('Disconnect'),
                    )
                  else
                    FilledButton(
                      onPressed: _connecting
                          ? null
                          : () async {
                              setState(() => _connecting = true);
                              try {
                                await ctrl.connectPaired();
                              } catch (e) {
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Connect failed: $e')),
                                );
                              } finally {
                                if (mounted) {
                                  setState(() => _connecting = false);
                                }
                              }
                            },
                      child: Text(_connecting ? '...' : 'Connect'),
                    ),
                  IconButton(
                    tooltip: 'Forget',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: ctrl.forgetPaired,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Nearby GHOST Dongles',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            FilledButton.tonalIcon(
              onPressed: _scanning ? null : _startScan,
              icon: _scanning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.radar),
              label: Text(_scanning ? 'Scanning...' : 'Scan'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const Text(
          'Tip: Hold BOOT on the ESP32-S3 for 3 seconds to enter Pairing Mode (blinking blue LED).',
        ),
        const SizedBox(height: 12),
        for (final d in _discovered)
          Card(
            child: ListTile(
              leading: const Icon(Icons.usb),
              title: Text(d.name),
              subtitle: Text('${d.id} • ${d.rssi} dBm'),
              trailing: FilledButton(
                onPressed: () => _pair(d),
                child: const Text('Pair'),
              ),
            ),
          ),
      ],
    );
  }
}
