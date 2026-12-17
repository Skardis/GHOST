import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../models/fido_drive.dart';
import '../services/biometric_service.dart';
import '../state/app_controller.dart';
import 'devices_screen.dart';
import 'layouts_screen.dart';
import 'led_settings_screen.dart';
import 'link_screen.dart';
import 'ota_screen.dart';
import 'passkeys_screen.dart';
import 'presets_screen.dart';
import 'widgets/layout_selector.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlCtrl;
  bool _appUpdating = false;
  bool _appUpdateCancelled = false;
  int _appUpdateReceived = 0;
  int _appUpdateTotal = 0;
  String? _appUpdateHint;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(
      text: widget.controller.settings.bitwardenServerUrl,
    );
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _startAppSelfUpdate(AppController ctrl) async {
    setState(() {
      _appUpdating = true;
      _appUpdateCancelled = false;
      _appUpdateReceived = 0;
      _appUpdateTotal = ctrl.latestAppRelease?.apkAsset.size ?? 0;
      _appUpdateHint = null;
    });
    try {
      final status = await ctrl.downloadAndInstallAppUpdate(
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _appUpdateReceived = received;
            _appUpdateTotal = total;
          });
        },
        isCancelled: () => _appUpdateCancelled,
      );
      if (!mounted) return;
      if (status == 'permission_required') {
        setState(() {
          _appUpdateHint =
              'Enable "Allow from this source" in Android Settings, then tap Install again.';
        });
      } else if (status == 'started') {
        setState(() {
          _appUpdateHint = 'Android installer opened.';
        });
      } else {
        setState(() {
          _appUpdateHint = 'Install status: $status';
        });
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    } finally {
      if (mounted) {
        setState(() => _appUpdating = false);
      }
    }
  }

  Future<void> _editDelayNumber(int currentMs) async {
    final textCtrl = TextEditingController(text: currentMs.toString());
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Keystroke Delay (ms)'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Delay in milliseconds (2–50)',
            suffixText: 'ms',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final parsed = int.tryParse(textCtrl.text.trim());
              if (parsed != null) {
                Navigator.pop(ctx, parsed.clamp(2, 50));
              }
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (value != null) {
      final s = widget.controller.settings;
      await widget.controller.updateSettings(
        s.copyWith(keystrokeDelayMs: value),
      );
    }
  }

  Future<void> _openResetDongleDialog() async {
    final ctrl = widget.controller;
    final paired = ctrl.pairedDevices;
    if (paired.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No paired GHOST Dongle')),
      );
      return;
    }

    var targetId = ctrl.selectedTargets.isNotEmpty
        ? ctrl.selectedTargets.first.id
        : paired.first.id;
    var wipePairing = true;
    var wipeLed = true;
    var wipeFido = false;
    var wipeStorage = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          final anySelected = wipePairing || wipeLed || wipeFido || wipeStorage;
          return AlertDialog(
            title: const Text('Reset GHOST Dongle'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (paired.length > 1) ...[
                    DropdownButtonFormField<String>(
                      initialValue: targetId,
                      decoration: const InputDecoration(labelText: 'Select Dongle'),
                      items: paired
                          .map(
                            (d) => DropdownMenuItem(
                              value: d.id,
                              child: Text(d.displayName),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlg(() => targetId = v);
                      },
                    ),
                    const SizedBox(height: 12),
                  ] else ...[
                    Text(
                      'Target: ${paired.first.displayName}',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ActionChip(
                        label: const Text('Keep FIDO2'),
                        onPressed: () => setDlg(() {
                          wipePairing = true;
                          wipeLed = true;
                          wipeFido = false;
                          wipeStorage = false;
                        }),
                      ),
                      ActionChip(
                        label: const Text('Full Factory Reset'),
                        onPressed: () => setDlg(() {
                          wipePairing = true;
                          wipeLed = true;
                          wipeFido = true;
                          wipeStorage = true;
                        }),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Pairing Key'),
                    subtitle: const Text('Unpairs phone & dongle'),
                    value: wipePairing,
                    onChanged: (v) => setDlg(() => wipePairing = v ?? false),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('LED Configuration'),
                    subtitle: const Text('Restores default colors & brightness'),
                    value: wipeLed,
                    onChanged: (v) => setDlg(() => wipeLed = v ?? false),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('FIDO2 Security Key & Passkeys'),
                    subtitle: const Text('Erases master secret & all 50 slots'),
                    value: wipeFido,
                    onChanged: (v) => setDlg(() => wipeFido = v ?? false),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Internal 1.5 MB USB Drive'),
                    subtitle: const Text('Formats drive & erases stored files'),
                    value: wipeStorage,
                    onChanged: (v) => setDlg(() => wipeStorage = v ?? false),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: GhostColors.danger),
                onPressed: anySelected ? () => Navigator.pop(ctx, true) : null,
                child: const Text('Continue'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed != true || !mounted) return;

    final selectedNames = <String>[
      if (wipePairing) 'Pairing Key',
      if (wipeLed) 'LED Configuration',
      if (wipeFido) 'FIDO2 Security Key & Passkeys',
      if (wipeStorage) 'Internal 1.5 MB USB Drive',
    ];
    final targetDev = paired.firstWhere((d) => d.id == targetId);

    final finalConfirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm Dongle Wipe'),
        content: Text(
          'Erase on ${targetDev.displayName}:\n'
          '${selectedNames.map((n) => '• $n').join('\n')}\n\n'
          'This action cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: GhostColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reset Now'),
          ),
        ],
      ),
    );

    if (finalConfirm != true) return;

    var flags = 0;
    if (wipePairing) flags |= ResetDongleFlags.pairing;
    if (wipeLed) flags |= ResetDongleFlags.led;
    if (wipeFido) flags |= ResetDongleFlags.fido;
    if (wipeStorage) flags |= ResetDongleFlags.storage;

    try {
      await ctrl.resetDongle(targetId, flags);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Reset completed on ${targetDev.displayName}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Reset failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final ctrl = widget.controller;
          final s = ctrl.settings;
          final pairedCount = ctrl.pairedDevices.length;
          final onlineCount = ctrl.ble.authenticatedIds.length;
          final enabledLayouts = ctrl.enabledLayouts;

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Hardware',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.usb_rounded),
                  title: const Text('GHOST Dongles'),
                  subtitle: Text(
                    pairedCount == 0
                        ? 'No dongles paired'
                        : '$pairedCount paired · $onlineCount connected',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DevicesScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.hub_outlined),
                  title: const Text('GHOST Link (Remote Access)'),
                  subtitle: Text(
                    ctrl.link.isSignedIn
                        ? 'Signed in as ${ctrl.link.currentUser!.name} · ${ctrl.link.friends.length} friend(s)'
                        : 'E2EE one-time links, friends & private relay server',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LinkScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.lightbulb_outline_rounded),
                  title: const Text('Dongle LED'),
                  subtitle: Text(
                    '${ctrl.lastLedConfig.mode.label} · ${ctrl.lastLedConfig.brightness}% brightness',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LedSettingsScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.fingerprint_rounded),
                  title: const Text('Security Key (FIDO2 / Passkeys)'),
                  subtitle: Text(
                    ctrl.fidoInfo == null
                        ? 'Manage up to 50 resident passkeys & encrypted backups'
                        : '${ctrl.fidoInfo!.residentCount}/${ctrl.fidoInfo!.maxResident} resident passkeys · ${ctrl.fidoInfo!.signCounter} signatures',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PasskeysScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Builder(
                builder: (_) {
                  final primaryInfo = ctrl.primaryOtaInfo;
                  final latest = ctrl.latestRelease;
                  final hasUpdate = ctrl.hasAnyFirmwareUpdate &&
                      primaryInfo != null &&
                      latest != null;
                  final String subtitle;
                  Color subtitleColor = GhostColors.textSecondary;
                  if (hasUpdate) {
                    subtitle =
                        'Update available: v${primaryInfo.fwMajor}.${primaryInfo.fwMinor} → v${latest.version} (${primaryInfo.boardName})';
                    subtitleColor = GhostColors.ready;
                  } else if (primaryInfo != null &&
                      latest != null &&
                      !latest.isNewerThan(
                        primaryInfo.fwMajor,
                        primaryInfo.fwMinor,
                      )) {
                    subtitle =
                        'Up to date · v${primaryInfo.fwMajor}.${primaryInfo.fwMinor} (${primaryInfo.boardName})';
                  } else if (primaryInfo != null) {
                    subtitle =
                        'Firmware v${primaryInfo.fwMajor}.${primaryInfo.fwMinor} · ${primaryInfo.boardName}';
                  } else {
                    subtitle =
                        'Update GHOST Dongle firmware wirelessly over BLE';
                  }

                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.system_update_alt_rounded),
                      title: const Text('Firmware Update (OTA)'),
                      subtitle: Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: subtitleColor,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (hasUpdate) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: GhostColors.ready.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: GhostColors.ready.withValues(alpha: 0.5),
                                ),
                              ),
                              child: Text(
                                'v${latest.version}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: GhostColors.ready,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                          const Icon(Icons.chevron_right_rounded),
                        ],
                      ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => OtaScreen(controller: ctrl),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              Builder(
                builder: (_) {
                  final appRel = ctrl.latestAppRelease;
                  final hasAppUpd = ctrl.hasAppUpdate && appRel != null;
                  final String appSub;
                  Color appSubColor = GhostColors.textSecondary;
                  if (_appUpdating) {
                    final pct = _appUpdateTotal > 0
                        ? ((_appUpdateReceived * 100) ~/ _appUpdateTotal)
                            .clamp(0, 100)
                        : 0;
                    appSub = 'Downloading APK ($pct%)...';
                  } else if (_appUpdateHint != null) {
                    appSub = _appUpdateHint!;
                  } else if (hasAppUpd) {
                    appSub =
                        'Update available: v${ctrl.appVersion} → v${appRel.version}';
                    appSubColor = GhostColors.ready;
                  } else if (appRel != null) {
                    appSub = 'Up to date · v${ctrl.appVersion}';
                  } else if (ctrl.appReleaseError != null) {
                    appSub = ctrl.appReleaseError!;
                    appSubColor = GhostColors.danger;
                  } else {
                    appSub =
                        'GHOST App v${ctrl.appVersion} · GitHub (${ctrl.settings.githubRepo})';
                  }

                  return Card(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ListTile(
                          leading: const Icon(Icons.install_mobile_rounded),
                          title: const Text('App Update'),
                          subtitle: Text(
                            appSub,
                            style: TextStyle(
                              fontSize: 12,
                              color: appSubColor,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (hasAppUpd && !_appUpdating)
                                FilledButton.tonal(
                                  onPressed: () => _startAppSelfUpdate(ctrl),
                                  child: Text('Install v${appRel.version}'),
                                )
                              else if (_appUpdating)
                                IconButton(
                                  tooltip: 'Cancel download',
                                  onPressed: () {
                                    setState(() => _appUpdateCancelled = true);
                                  },
                                  icon: const Icon(Icons.close_rounded),
                                )
                              else if (ctrl.checkingAppRelease)
                                const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              else
                                IconButton(
                                  tooltip: 'Check for app update',
                                  onPressed: () =>
                                      ctrl.checkLatestAppRelease(force: true),
                                  icon: const Icon(Icons.refresh_rounded),
                                ),
                            ],
                          ),
                        ),
                        if (_appUpdating)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            child: LinearProgressIndicator(
                              value: _appUpdateTotal > 0
                                  ? (_appUpdateReceived / _appUpdateTotal)
                                      .clamp(0.0, 1.0)
                                  : null,
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 24),
              const Text(
                'Keyboard',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.language_rounded),
                  title: const Text('Manage Keyboard Layouts'),
                  subtitle: Text(
                    '${enabledLayouts.length} active · Download XKB or add custom JSON',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LayoutsScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.widgets_outlined),
                  title: const Text('Quick Presets & Home Widget'),
                  subtitle: Text(
                    '${ctrl.presets.length} preset(s) · Encrypted sequences & 4×4 Android widget',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PresetsScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Default Layout',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LayoutSelector(
                layouts: enabledLayouts,
                selectedId: s.defaultLayoutId,
                onChanged: (id) =>
                    ctrl.updateSettings(s.copyWith(defaultLayoutId: id)),
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Press Enter after typing',
                  style: TextStyle(fontSize: 14),
                ),
                value: s.pressEnterAfterTyping,
                onChanged: (val) => ctrl.updateSettings(
                  s.copyWith(pressEnterAfterTyping: val),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Keystroke delay',
                    style: TextStyle(fontSize: 14),
                  ),
                  InkWell(
                    onTap: () => _editDelayNumber(s.keystrokeDelayMs),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: GhostColors.surfaceHigh,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: GhostColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${s.keystrokeDelayMs} ms',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.edit_outlined,
                            size: 13,
                            color: GhostColors.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              Slider(
                value: s.keystrokeDelayMs.clamp(2, 50).toDouble(),
                min: 2,
                max: 50,
                divisions: 48,
                label: '${s.keystrokeDelayMs} ms',
                onChanged: (v) => ctrl.updateSettings(
                  s.copyWith(keystrokeDelayMs: v.round()),
                ),
              ),
              const Divider(height: 32),
              const Text(
                'Touchpad & Mouse',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Cursor sensitivity',
                    style: TextStyle(fontSize: 14),
                  ),
                  Text(
                    '${s.touchpadSensitivity.toStringAsFixed(1)}×',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              Slider(
                value: s.touchpadSensitivity.clamp(0.5, 4.0),
                min: 0.5,
                max: 4.0,
                divisions: 35,
                label: '${s.touchpadSensitivity.toStringAsFixed(1)}×',
                onChanged: (v) => ctrl.updateSettings(
                  s.copyWith(touchpadSensitivity: v),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Scroll speed',
                    style: TextStyle(fontSize: 14),
                  ),
                  Text(
                    '${s.scrollSensitivity.toStringAsFixed(1)}×',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              Slider(
                value: s.scrollSensitivity.clamp(0.3, 3.0),
                min: 0.3,
                max: 3.0,
                divisions: 27,
                label: '${s.scrollSensitivity.toStringAsFixed(1)}×',
                onChanged: (v) => ctrl.updateSettings(
                  s.copyWith(scrollSensitivity: v),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Natural scrolling',
                  style: TextStyle(fontSize: 14),
                ),
                subtitle: const Text(
                  'Matches phone & laptop trackpad scroll direction.',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                value: s.naturalScroll,
                onChanged: (val) => ctrl.updateSettings(
                  s.copyWith(naturalScroll: val),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Mouse jiggler interval',
                    style: TextStyle(fontSize: 14),
                  ),
                  Text(
                    '${s.jigglerIntervalSecs} s',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              Slider(
                value: s.jigglerIntervalSecs.clamp(5, 120).toDouble(),
                min: 5,
                max: 120,
                divisions: 23,
                label: '${s.jigglerIntervalSecs} s',
                onChanged: (v) => ctrl.updateSettings(
                  s.copyWith(jigglerIntervalSecs: v.round()),
                ),
              ),
              const Divider(height: 32),
              const Text(
                'Vault Integration (Optional)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enable Bitwarden / Vaultwarden tab'),
                subtitle: const Text(
                  'When off, GHOST stays minimal and works with manual entry or OS Google/Apple/Bitwarden Autofill.',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                value: s.bitwardenEnabled,
                onChanged: (val) => ctrl.updateSettings(
                  s.copyWith(bitwardenEnabled: val),
                ),
              ),
              if (s.bitwardenEnabled) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Server URL (Bitwarden or RPi Vaultwarden)',
                    hintText: 'https://vault.example.local',
                  ),
                  onSubmitted: (v) => ctrl.updateSettings(
                    s.copyWith(bitwardenServerUrl: v.trim()),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ActionChip(
                      label: const Text('Bitwarden.com'),
                      onPressed: () {
                        const url = 'https://vault.bitwarden.com';
                        _urlCtrl.text = url;
                        ctrl.updateSettings(s.copyWith(bitwardenServerUrl: url));
                      },
                    ),
                    ActionChip(
                      label: const Text('Bitwarden.eu'),
                      onPressed: () {
                        const url = 'https://vault.bitwarden.eu';
                        _urlCtrl.text = url;
                        ctrl.updateSettings(s.copyWith(bitwardenServerUrl: url));
                      },
                    ),
                    FilledButton.tonal(
                      onPressed: () {
                        ctrl.updateSettings(
                          s.copyWith(bitwardenServerUrl: _urlCtrl.text.trim()),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Server URL saved')),
                        );
                      },
                      child: const Text('Save URL'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Allow self-signed HTTPS certificate'),
                  subtitle: const Text(
                    'Only for trusted local Raspberry Pi LAN setups.',
                    style: TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  value: s.allowSelfSignedCerts,
                  onChanged: (val) => ctrl.updateSettings(
                    s.copyWith(allowSelfSignedCerts: val),
                  ),
                ),
              ],
              const Divider(height: 36),
              const Text(
                'Security',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('App Lock (Fingerprint / Face ID)'),
                subtitle: const Text(
                  'Require biometric or device unlock when opening or resuming GHOST.',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                value: s.appLockEnabled,
                onChanged: (val) async {
                  if (val) {
                    final supported = await BiometricService.instance.isSupported();
                    if (!supported) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Biometric or device lock is not configured on this device.'),
                        ),
                      );
                      return;
                    }
                    final ok = await BiometricService.instance.authenticate(
                      reason: 'Enable biometric lock for GHOST',
                    );
                    if (!ok) {
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Authentication cancelled.'),
                        ),
                      );
                      return;
                    }
                  }
                  await ctrl.updateSettings(s.copyWith(appLockEnabled: val));
                },
              ),
              const Divider(height: 36),
              const Text(
                'Danger Zone',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.danger,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: GhostColors.danger.withValues(alpha: 0.45),
                  ),
                ),
                child: ListTile(
                  leading: const Icon(
                    Icons.delete_forever_rounded,
                    color: GhostColors.danger,
                  ),
                  title: const Text(
                    'Reset GHOST Dongle',
                    style: TextStyle(color: GhostColors.danger),
                  ),
                  subtitle: const Text(
                    'Selectively wipe pairing, LED config, FIDO2 keys, or internal drive.',
                    style: TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _openResetDongleDialog,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
