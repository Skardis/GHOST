import 'dart:async';

import 'package:flutter/material.dart';

import '../main.dart';
import '../models/fido_drive.dart';
import '../services/widget_bridge.dart';
import '../state/app_controller.dart';
import 'files_screen.dart';
import 'remote_screen.dart';
import 'send_screen.dart';
import 'settings_screen.dart';
import 'touchpad_screen.dart';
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
  StreamSubscription<String>? _widgetSub;
  StreamSubscription<FidoPromptEvent>? _fidoSub;
  BuildContext? _fidoDialogContext;

  @override
  void initState() {
    super.initState();
    WidgetBridge.instance.silentHandler =
        (id) => widget.controller.runPresetById(id);
    _widgetSub = WidgetBridge.instance.onPresetTriggered.listen(_handleWidgetPreset);
    _fidoSub = widget.controller.onFidoPrompt.listen(_handleFidoPrompt);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final pending = await WidgetBridge.instance.consumePendingPresetId();
      if (pending != null && mounted) {
        await _handleWidgetPreset(pending);
      }
    });
  }

  @override
  void dispose() {
    if (_selectedIndex == 1) {
      widget.controller.syncTouchpadTabActive(false);
    }
    WidgetBridge.instance.silentHandler = null;
    _widgetSub?.cancel();
    _fidoSub?.cancel();
    super.dispose();
  }

  void _selectTab(int idx) {
    if (_selectedIndex == idx) return;
    setState(() => _selectedIndex = idx);
    widget.controller.syncTouchpadTabActive(idx == 1);
  }

  Future<void> _handleFidoPrompt(FidoPromptEvent evt) async {
    if (!mounted) return;
    if (evt.action == FidoAction.dismiss) {
      final ctx = _fidoDialogContext;
      _fidoDialogContext = null;
      if (ctx != null && ctx.mounted) {
        Navigator.of(ctx).pop(null);
      }
      if (widget.controller.ble.isAnyAuthenticated) {
        unawaited(
          widget.controller.refreshFidoInfo().then<void>((_) {}, onError: (_) {}),
        );
      }
      return;
    }

    final staleCtx = _fidoDialogContext;
    _fidoDialogContext = null;
    if (staleCtx != null && staleCtx.mounted) {
      Navigator.of(staleCtx).pop(null);
    }

    final approved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        _fidoDialogContext = ctx;
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.fingerprint_rounded, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  evt.action.title,
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Site / Relying Party: ${evt.rpId}',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              if (evt.userName.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Account: ${evt.userName}',
                  style: const TextStyle(
                    fontSize: 13,
                    color: GhostColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Dongle: ${evt.deviceName} (or press BOOT button on dongle)',
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Deny'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Approve'),
            ),
          ],
        );
      },
    );
    _fidoDialogContext = null;
    if (approved != null) {
      await widget.controller.respondToFidoPrompt(evt.deviceId, approved);
    }
  }

  Future<void> _handleWidgetPreset(String presetId) async {
    if (!mounted) return;
    _selectTab(0);
    try {
      final msg = await widget.controller.runPresetById(presetId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Widget preset error: $e')),
      );
    }
  }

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
        final pages = <Widget>[
          SendScreen(controller: widget.controller),
          TouchpadScreen(controller: widget.controller),
          RemoteScreen(controller: widget.controller),
          FilesScreen(controller: widget.controller),
          if (showVault) VaultScreen(controller: widget.controller),
        ];
        final safeIndex = _selectedIndex.clamp(0, pages.length - 1);

        final destinations = <NavigationDestination>[
          const NavigationDestination(
            icon: Icon(Icons.password_outlined),
            selectedIcon: Icon(Icons.password_rounded),
            label: 'Type',
          ),
          const NavigationDestination(
            icon: Icon(Icons.touch_app_outlined),
            selectedIcon: Icon(Icons.touch_app_rounded),
            label: 'Touchpad',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_remote_outlined),
            selectedIcon: Icon(Icons.settings_remote_rounded),
            label: 'Remote',
          ),
          const NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder_rounded),
            label: 'Files',
          ),
          if (showVault)
            const NavigationDestination(
              icon: Icon(Icons.shield_outlined),
              selectedIcon: Icon(Icons.shield_rounded),
              label: 'Vault',
            ),
        ];

        return PopScope(
          canPop: safeIndex == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && safeIndex != 0) {
              _selectTab(0);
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
            bottomNavigationBar: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Divider(height: 1),
                NavigationBar(
                  selectedIndex: safeIndex,
                  onDestinationSelected: _selectTab,
                  destinations: destinations,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
