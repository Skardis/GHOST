import 'package:flutter/material.dart';

import '../main.dart';
import '../state/app_controller.dart';
import 'send_screen.dart';
import 'settings_screen.dart';
import 'vault_screen.dart';
import 'widgets/ghost_logo.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.controller});

  final AppController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _selectedIndex = 0;

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(controller: widget.controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final showVault = widget.controller.settings.bitwardenEnabled;
        final safeIndex = showVault ? _selectedIndex.clamp(0, 1) : 0;

        final pages = <Widget>[
          SendScreen(controller: widget.controller),
          if (showVault) VaultScreen(controller: widget.controller),
        ];

        return PopScope(
          canPop: safeIndex == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && safeIndex != 0) {
              setState(() => _selectedIndex = 0);
            }
          },
          child: Scaffold(
            appBar: AppBar(
              title: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GhostLogoMark(size: 24, color: GhostColors.textPrimary),
                  SizedBox(width: 10),
                  Text(
                    'GHOST',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 2.0,
                    ),
                  ),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: 'Settings',
                  icon: const Icon(Icons.tune_rounded),
                  onPressed: _openSettings,
                ),
                const SizedBox(width: 4),
              ],
            ),
            body: IndexedStack(
              index: safeIndex,
              children: pages,
            ),
            bottomNavigationBar: showVault
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Divider(height: 1),
                      NavigationBar(
                        selectedIndex: safeIndex,
                        onDestinationSelected: (idx) =>
                            setState(() => _selectedIndex = idx),
                        destinations: const [
                          NavigationDestination(
                            icon: Icon(Icons.password_outlined),
                            selectedIcon: Icon(Icons.password_rounded),
                            label: 'Type',
                          ),
                          NavigationDestination(
                            icon: Icon(Icons.shield_outlined),
                            selectedIcon: Icon(Icons.shield_rounded),
                            label: 'Vault',
                          ),
                        ],
                      ),
                    ],
                  )
                : null,
          ),
        );
      },
    );
  }
}
