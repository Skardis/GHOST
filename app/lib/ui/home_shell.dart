import 'dart:async';

import 'package:flutter/material.dart';

import '../l10n/ghost_l10n.dart';
import '../link/link_controller.dart';
import '../link/link_crypto.dart';
import '../link/link_models.dart';
import '../main.dart';
import '../models/fido_drive.dart';
import '../services/biometric_service.dart';
import '../services/network_bridge.dart';
import '../services/share_bridge.dart';
import '../services/widget_bridge.dart';
import '../state/app_controller.dart';
import 'files_screen.dart';
import 'link_screen.dart';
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

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _selectedIndex = 0;
  StreamSubscription<String>? _widgetSub;
  StreamSubscription<String>? _shareSub;
  StreamSubscription<String>? _deepLinkSub;
  StreamSubscription<FidoPromptEvent>? _fidoSub;
  StreamSubscription<LinkIncomingSessionRequest>? _linkReqSub;
  StreamSubscription<LinkIncomingInvite>? _linkInviteSub;
  StreamSubscription<void>? _networkSub;
  final Set<String> _shownInviteDialogs = {};
  BuildContext? _fidoDialogContext;
  bool _locked = false;
  bool _wasBackgrounded = false;
  bool _unlockInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _locked = widget.controller.settings.appLockEnabled;
    WidgetBridge.instance.silentHandler =
        (id) => widget.controller.runPresetById(id);
    _widgetSub = WidgetBridge.instance.onPresetTriggered.listen(_handleWidgetPreset);
    _shareSub = ShareBridge.instance.onSharedText.listen(_handleSharedText);
    _deepLinkSub = ShareBridge.instance.onDeepLink.listen(_handleDeepLink);
    _fidoSub = widget.controller.onFidoPrompt.listen(_handleFidoPrompt);
    _linkReqSub = widget.controller.link.onIncomingRequest.listen(_handleLinkRequest);
    _linkInviteSub = widget.controller.link.onIncomingInvite.listen(_handleLinkInvite);
    _networkSub = NetworkBridge.instance.onNetworkAvailable.listen(
      (_) => unawaited(widget.controller.link.onNetworkAvailable()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      widget.controller.startAutoConnectMonitor();
      widget.controller.startPeriodicUpdateChecks();
      if (_locked) {
        unawaited(_unlockApp());
      }
      final pending = await WidgetBridge.instance.consumePendingPresetId();
      if (pending != null && mounted) {
        await _handleWidgetPreset(pending);
      }
      final shared = await ShareBridge.instance.consumePendingSharedText();
      if (shared != null && mounted) {
        _handleSharedText(shared);
      }
      final deepLink = await ShareBridge.instance.consumePendingDeepLink();
      if (deepLink != null && mounted) {
        _handleDeepLink(deepLink);
      } else if (mounted && widget.controller.link.pendingInvites.isNotEmpty) {
        unawaited(_handleLinkInvite(widget.controller.link.pendingInvites.first));
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      if (!widget.controller.settings.proximityEnabled &&
          !widget.controller.link.isHostingLive) {
        widget.controller.stopAutoConnectMonitor();
      }
      widget.controller.stopPeriodicUpdateChecks();
      if (_selectedIndex == 1) {
        widget.controller.onTouchpadForegroundChanged(false);
      }
      widget.controller.link.onAppPaused();
      if (widget.controller.settings.appLockEnabled) {
        _wasBackgrounded = true;
      }
      return;
    }
    if (state == AppLifecycleState.resumed) {
      widget.controller.startAutoConnectMonitor();
      widget.controller.startPeriodicUpdateChecks(checkImmediatelyIfStale: true);
      if (_selectedIndex == 1) {
        widget.controller.onTouchpadForegroundChanged(true);
      }
      unawaited(widget.controller.link.onAppResumed());
      if (widget.controller.settings.appLockEnabled && _wasBackgrounded) {
        _wasBackgrounded = false;
        if (!BiometricService.instance.isPromptActive && !_locked) {
          setState(() => _locked = true);
          unawaited(_unlockApp());
        }
      }
    }
  }

  Future<void> _unlockApp() async {
    if (_unlockInFlight) return;
    _unlockInFlight = true;
    try {
      final ok = await BiometricService.instance.authenticate(
        reason: 'Unlock GHOST',
      );
      if (mounted && ok) {
        setState(() => _locked = false);
      }
    } finally {
      _unlockInFlight = false;
    }
  }

  void _handleSharedText(String text) {
    if (!mounted) return;
    _selectTab(0);
    widget.controller.setIncomingSharedText(text);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(context.l10n.t('shared_text_loaded'))),
    );
  }

  @override
  void dispose() {
    widget.controller.stopAutoConnectMonitor();
    widget.controller.stopPeriodicUpdateChecks();
    WidgetsBinding.instance.removeObserver(this);
    if (_selectedIndex == 1) {
      widget.controller.syncTouchpadTabActive(false);
    }
    WidgetBridge.instance.silentHandler = null;
    _widgetSub?.cancel();
    _shareSub?.cancel();
    _deepLinkSub?.cancel();
    _fidoSub?.cancel();
    _linkReqSub?.cancel();
    _linkInviteSub?.cancel();
    _networkSub?.cancel();
    super.dispose();
  }

  void _handleDeepLink(String uri) {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LinkScreen(
          controller: widget.controller,
          initialJoinInput: uri,
          initialTabIndex: 0,
        ),
      ),
    );
  }

  Future<void> _handleLinkRequest(LinkIncomingSessionRequest req) async {
    if (!mounted) return;
    final approve = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(Icons.hub_outlined, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                req.isGuest
                    ? 'Approve One-Time Guest?'
                    : 'Remote Typing Request',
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
              req.peerName,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            if (req.peerEmail != null && req.peerEmail!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                req.peerEmail!,
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
            ],
            if (req.sasCode != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: GhostColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: GhostColors.border),
                ),
                child: Column(
                  children: [
                    const Text(
                      'Session SAS Code',
                      style: TextStyle(
                        fontSize: 11,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${req.sasCode!.substring(0, 3)} ${req.sasCode!.substring(3)}',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 3,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            const Text(
              'Permission: Blind-Type text only (no FIDO2 passkeys, files, OTA, or reset). Keystrokes are never displayed on this phone.',
              style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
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
      ),
    );
    if (approve != null) {
      await widget.controller.link.respondToIncomingRequest(
        req,
        approve: approve,
      );
    }
  }

  Future<void> _handleLinkInvite(LinkIncomingInvite invite) async {
    if (!mounted || !_shownInviteDialogs.add(invite.sessionId)) return;
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.hub_outlined, size: 22),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Dongle Invite',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${invite.hostName} invited you to type on ${invite.dongleName}',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            if (invite.hostEmail.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                invite.hostEmail,
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
            ],
            const SizedBox(height: 10),
            const Text(
              'End-to-end encrypted blind typing — keystrokes are never stored or echoed back to the host.',
              style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Decline'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Connect'),
          ),
        ],
      ),
    );
    if (accept == true) {
      try {
        await widget.controller.link.acceptIncomingInvite(invite);
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => LinkScreen(
              controller: widget.controller,
              initialTabIndex: 1,
            ),
          ),
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } else if (accept == false) {
      await widget.controller.link.declineIncomingInvite(invite);
    }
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
              if (evt.uvRequired) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: GhostColors.surfaceHigh,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: GhostColors.border),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.verified_user_outlined, size: 15, color: GhostColors.ready),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'Fingerprint / Face ID verification required',
                          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Text(
                evt.uvRequired
                    ? 'Dongle: ${evt.deviceName} (Biometric verification required)'
                    : 'Dongle: ${evt.deviceName} (or press BOOT button on dongle)',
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
      var decision = 0;
      if (approved) {
        final bioUvEnabled =
            widget.controller.fidoInfo?.biometricUvEnabled ?? true;
        if (evt.uvRequired) {
          final ok = await BiometricService.instance.authenticate(
            reason: 'Verify identity for ${evt.rpId}',
            biometricOnly: true,
          );
          if (ok) {
            decision = 2;
          } else {
            decision = 0;
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Biometric verification failed — request denied'),
                ),
              );
            }
          }
        } else if (bioUvEnabled && await BiometricService.instance.isSupported()) {
          final ok = await BiometricService.instance.authenticate(
            reason: 'Approve ${evt.rpId}',
          );
          decision = ok ? 2 : 0;
        } else {
          decision = 1;
        }
      }
      await widget.controller.respondToFidoPrompt(evt.deviceId, decision);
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

  void _openLinkHub() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LinkScreen(controller: widget.controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final showVault = widget.controller.settings.bitwardenEnabled ||
            widget.controller.settings.keepassEnabled;
        final pages = <Widget>[
          SendScreen(controller: widget.controller),
          TouchpadScreen(controller: widget.controller),
          RemoteScreen(controller: widget.controller),
          FilesScreen(controller: widget.controller),
          if (showVault) VaultScreen(controller: widget.controller),
        ];
        final safeIndex = _selectedIndex.clamp(0, pages.length - 1);

        final l10n = context.l10n;
        final destinations = <NavigationDestination>[
          NavigationDestination(
            icon: const Icon(Icons.password_outlined),
            selectedIcon: const Icon(Icons.password_rounded),
            label: l10n.t('nav_type'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.touch_app_outlined),
            selectedIcon: const Icon(Icons.touch_app_rounded),
            label: l10n.t('nav_touchpad'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.settings_remote_outlined),
            selectedIcon: const Icon(Icons.settings_remote_rounded),
            label: l10n.t('nav_remote'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.folder_outlined),
            selectedIcon: const Icon(Icons.folder_rounded),
            label: l10n.t('nav_files'),
          ),
          if (showVault)
            NavigationDestination(
              icon: const Icon(Icons.shield_outlined),
              selectedIcon: const Icon(Icons.shield_rounded),
              label: l10n.t('nav_vault'),
            ),
        ];

        return Stack(
          children: [
            PopScope(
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
                      tooltip: l10n.t('nav_link'),
                      icon: Badge(
                        isLabelVisible: widget.controller.link.isHostingLive ||
                            widget.controller.link.phase !=
                                LinkConnectionPhase.idle,
                        backgroundColor: GhostColors.ready,
                        smallSize: 8,
                        child: const Icon(Icons.hub_outlined),
                      ),
                      onPressed: _openLinkHub,
                    ),
                    IconButton(
                      tooltip: l10n.t('nav_settings'),
                      icon: Badge(
                        isLabelVisible: widget.controller.hasAnyUpdate,
                        backgroundColor: widget.controller.hasStableUpdate
                            ? GhostColors.ready
                            : GhostColors.warning,
                        smallSize: 8,
                        child: const Icon(Icons.tune_rounded),
                      ),
                      onPressed: _openSettings,
                    ),
                    const SizedBox(width: 4),
                  ],
                ),
                body: Column(
                  children: [
                    if (widget.controller.primaryIncompatibility != null)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: const BoxDecoration(
                          color: GhostColors.surfaceHigh,
                          border: Border(
                            bottom: BorderSide(color: GhostColors.warning),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.warning_amber_rounded,
                              size: 16,
                              color: GhostColors.warning,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                widget.controller.primaryIncompatibility!.message,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: GhostColors.warning,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => SettingsScreen(
                                      controller: widget.controller,
                                      initialTabIndex: 3,
                                    ),
                                  ),
                                );
                              },
                              child: const Text('Update'),
                            ),
                          ],
                        ),
                      ),
                    if (widget.controller.link.activeRole == LinkRole.host &&
                        widget.controller.link.phase !=
                            LinkConnectionPhase.idle)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        decoration: const BoxDecoration(
                          color: GhostColors.surfaceHigh,
                          border: Border(
                            bottom: BorderSide(color: GhostColors.border),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.shield_rounded,
                              size: 16,
                              color: GhostColors.ready,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                widget.controller.link.phase ==
                                        LinkConnectionPhase.connected
                                    ? 'Remote Host: ${widget.controller.link.activePeerName ?? "Peer"} · ${widget.controller.link.blindPacketsTyped} typed'
                                    : 'GHOST Link Host active (${widget.controller.link.activeRoom?.roomCode ?? "waiting"})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            TextButton(
                              style: TextButton.styleFrom(
                                foregroundColor: GhostColors.danger,
                                minimumSize: Size.zero,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              onPressed: () => widget.controller.link
                                  .disconnectActiveSession(),
                              child: const Text(
                                'STOP',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: IndexedStack(
                        index: safeIndex,
                        children: pages,
                      ),
                    ),
                  ],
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
            ),
            if (_locked)
              Positioned.fill(
                child: Material(
                  color: GhostColors.bg,
                  child: SafeArea(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const GhostLogoMark(
                              size: 56,
                              color: GhostColors.textPrimary,
                            ),
                            const SizedBox(height: 18),
                            Text(
                              l10n.t('app_locked'),
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.0,
                              ),
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Authenticate to access dongles and passkeys.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: GhostColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 24),
                            FilledButton.icon(
                              onPressed: _unlockApp,
                              icon: const Icon(Icons.fingerprint_rounded),
                              label: Text(l10n.t('app_unlock_btn')),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
