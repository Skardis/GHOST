import 'package:flutter/material.dart';

import '../state/app_controller.dart';
import 'devices_screen.dart';
import 'send_screen.dart';
import 'settings_screen.dart';
import 'vault_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});

  final AppController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final showVault = widget.controller.settings.bitwardenEnabled;

        final destinations = <NavigationDestination>[
          const NavigationDestination(
            icon: Icon(Icons.keyboard_outlined),
            selectedIcon: Icon(Icons.keyboard),
            label: 'Send',
          ),
          if (showVault)
            const NavigationDestination(
              icon: Icon(Icons.lock_outline),
              selectedIcon: Icon(Icons.lock),
              label: 'Vault',
            ),
          const NavigationDestination(
            icon: Icon(Icons.bluetooth_outlined),
            selectedIcon: Icon(Icons.bluetooth_connected),
            label: 'Devices',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ];

        final pages = <Widget>[
          SendScreen(controller: widget.controller),
          if (showVault) VaultScreen(controller: widget.controller),
          DevicesScreen(controller: widget.controller),
          SettingsScreen(controller: widget.controller),
        ];

        final safeIndex = _selectedIndex.clamp(0, pages.length - 1);

        return Scaffold(
          appBar: AppBar(
            title: const Text('GHOST'),
            actions: [
              _ConnectionBadge(controller: widget.controller),
              const SizedBox(width: 12),
            ],
          ),
          body: IndexedStack(
            index: safeIndex,
            children: pages,
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: safeIndex,
            onDestinationSelected: (idx) => setState(() => _selectedIndex = idx),
            destinations: destinations,
          ),
        );
      },
    );
  }
}

class _ConnectionBadge extends StatelessWidget {
  const _ConnectionBadge({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final ble = controller.ble;
    final Color color;
    final String label;
    if (ble.isAuthenticated && ble.isUsbReady) {
      color = Colors.greenAccent;
      label = 'USB Ready';
    } else if (ble.isAuthenticated) {
      color = Colors.amberAccent;
      label = 'BLE Only';
    } else {
      color = Colors.grey;
      label = 'Disconnected';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: 8, color: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 12, color: color)),
        ],
      ),
    );
  }
}
