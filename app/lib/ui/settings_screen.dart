import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../models/app_settings.dart';
import '../models/fido_drive.dart';
import '../services/biometric_service.dart';
import '../services/proximity_engine.dart';
import '../state/app_controller.dart';
import 'devices_screen.dart';
import 'diagnostics_screen.dart';
import 'layouts_screen.dart';
import 'led_settings_screen.dart';
import 'link_screen.dart';
import 'ota_screen.dart';
import 'passkeys_screen.dart';
import 'presets_screen.dart';
import 'proximity_screen.dart';
import 'widgets/layout_selector.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
    this.initialTabIndex = 0,
  });

  final AppController controller;
  final int initialTabIndex;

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

  Future<void> _openGithubSourceDialog(AppController ctrl) async {
    final repoCtrl = TextEditingController(text: ctrl.settings.githubRepo);
    final tokenCtrl = TextEditingController();
    var isPrivate = ctrl.settings.githubRepoPrivate;
    var clearToken = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('GitHub Releases Source'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: repoCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Repository (owner/repo or URL)',
                    hintText: 'Skardis/GHOST',
                  ),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Private Repository'),
                  subtitle: const Text(
                    'Requires a fine-grained PAT with Contents: Read-only',
                    style: TextStyle(fontSize: 11, color: GhostColors.textSecondary),
                  ),
                  value: isPrivate,
                  onChanged: (v) => setDlg(() => isPrivate = v),
                ),
                if (isPrivate) ...[
                  const SizedBox(height: 8),
                  TextField(
                    controller: tokenCtrl,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: 'GitHub PAT Token',
                      hintText: (ctrl.hasGithubToken && !clearToken)
                          ? 'Saved (leave blank to keep)'
                          : 'github_pat_...',
                    ),
                  ),
                  if (ctrl.hasGithubToken && !clearToken)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => setDlg(() => clearToken = true),
                        child: const Text(
                          'Remove saved token',
                          style: TextStyle(color: GhostColors.danger, fontSize: 12),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save & Check'),
            ),
          ],
        ),
      ),
    );

    final repoText = repoCtrl.text;
    final tokenText = tokenCtrl.text;
    repoCtrl.dispose();
    tokenCtrl.dispose();

    if (saved != true) return;
    await ctrl.updateGithubSource(
      repo: repoText,
      isPrivate: isPrivate,
      token: tokenText,
      clearToken: clearToken,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final s = ctrl.settings;
        final badgeColor =
            ctrl.hasStableUpdate ? GhostColors.ready : GhostColors.warning;

        return DefaultTabController(
          length: 5,
          initialIndex: widget.initialTabIndex.clamp(0, 4),
          child: Scaffold(
            appBar: AppBar(
              title: const Text('Settings'),
              bottom: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                indicatorColor: GhostColors.textPrimary,
                labelColor: GhostColors.textPrimary,
                unselectedLabelColor: GhostColors.textSecondary,
                dividerColor: GhostColors.border,
                labelStyle:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                unselectedLabelStyle: const TextStyle(fontSize: 13),
                tabs: [
                  const Tab(text: 'Hardware'),
                  const Tab(text: 'Input'),
                  const Tab(text: 'Account'),
                  Tab(
                    child: Badge(
                      isLabelVisible: ctrl.hasAnyUpdate,
                      backgroundColor: badgeColor,
                      smallSize: 7,
                      offset: const Offset(10, -2),
                      child: const Text('Updates'),
                    ),
                  ),
                  const Tab(text: 'Security'),
                ],
              ),
            ),
            body: TabBarView(
              children: [
                _buildHardwareTab(context, ctrl),
                _buildInputTab(context, ctrl, s),
                _buildAccountTab(context, ctrl, s),
                _buildUpdatesTab(context, ctrl, s),
                _buildSecurityTab(context, ctrl, s),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sectionHeader(String title, {Color color = GhostColors.textSecondary}) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: color,
      ),
    );
  }

  Widget _statusPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _buildHardwareTab(BuildContext context, AppController ctrl) {
    final pairedCount = ctrl.pairedDevices.length;
    final onlineCount = ctrl.ble.authenticatedIds.length;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionHeader('Dongle Hardware'),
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
      ],
    );
  }

  Widget _buildUpdatesTab(
    BuildContext context,
    AppController ctrl,
    AppSettings s,
  ) {
    final primaryInfo = ctrl.primaryOtaInfo;
    final latestFw = ctrl.latestRelease;
    final hasFwUpdate =
        ctrl.hasAnyFirmwareUpdate && primaryInfo != null && latestFw != null;
    final fwAccent =
        (latestFw?.isPreRelease ?? false) ? GhostColors.warning : GhostColors.ready;
    final incompat = ctrl.primaryIncompatibility;

    final String fwSubtitle;
    Color fwSubColor = GhostColors.textSecondary;
    if (incompat?.status == DongleCompatibility.firmwareTooOld) {
      fwSubtitle = incompat!.message;
      fwSubColor = GhostColors.warning;
    } else if (hasFwUpdate) {
      fwSubtitle =
          'Update available: v${primaryInfo.fwVersionString} → v${latestFw.version} (${primaryInfo.boardName})';
      fwSubColor = fwAccent;
    } else if (primaryInfo != null &&
        latestFw != null &&
        !latestFw.isNewerThan(
          primaryInfo.fwMajor,
          primaryInfo.fwMinor,
          primaryInfo.fwPatch,
        )) {
      fwSubtitle =
          'Up to date · v${primaryInfo.fwVersionString} (${primaryInfo.boardName})';
    } else if (primaryInfo != null) {
      fwSubtitle =
          'Firmware v${primaryInfo.fwVersionString} · ${primaryInfo.boardName}';
    } else if (ctrl.releaseCheckError != null) {
      fwSubtitle = ctrl.releaseCheckError!;
      fwSubColor = GhostColors.danger;
    } else {
      fwSubtitle = 'Update GHOST Dongle firmware wirelessly over BLE';
    }

    final appRel = ctrl.latestAppRelease;
    final hasAppUpd = ctrl.hasAppUpdate && appRel != null;
    final appIsBeta = appRel?.isPreRelease ?? false;
    final appAccent = appIsBeta ? GhostColors.warning : GhostColors.ready;

    final String appSub;
    Color appSubColor = GhostColors.textSecondary;
    if (_appUpdating) {
      final pct = _appUpdateTotal > 0
          ? ((_appUpdateReceived * 100) ~/ _appUpdateTotal).clamp(0, 100)
          : 0;
      appSub = 'Downloading APK ($pct%)...';
    } else if (_appUpdateHint != null) {
      appSub = _appUpdateHint!;
    } else if (incompat?.status == DongleCompatibility.appTooOld) {
      appSub = incompat!.message;
      appSubColor = GhostColors.warning;
    } else if (hasAppUpd) {
      appSub = 'Update available: v${ctrl.appVersion} → v${appRel.version}';
      appSubColor = appAccent;
    } else if (appRel != null) {
      appSub = 'Up to date · v${ctrl.appVersion}';
    } else if (ctrl.appReleaseError != null) {
      appSub = ctrl.appReleaseError!;
      appSubColor = GhostColors.danger;
    } else {
      appSub =
          'GHOST App v${ctrl.appVersion} · GitHub (${s.githubRepo})';
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionHeader('Software & Firmware Updates'),
        const SizedBox(height: 8),
        Card(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.install_mobile_rounded),
                title: Row(
                  children: [
                    const Text('App Update'),
                    if (appRel != null && appIsBeta) ...[
                      const SizedBox(width: 8),
                      _statusPill('PRE-RELEASE', GhostColors.warning),
                    ],
                  ],
                ),
                subtitle: Text(
                  appSub,
                  style: TextStyle(fontSize: 12, color: appSubColor),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasAppUpd && !_appUpdating)
                      FilledButton.tonal(
                        style: appIsBeta
                            ? FilledButton.styleFrom(
                                backgroundColor:
                                    GhostColors.warning.withValues(alpha: 0.2),
                                foregroundColor: GhostColors.warning,
                              )
                            : null,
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
                        ? (_appUpdateReceived / _appUpdateTotal).clamp(0.0, 1.0)
                        : null,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.system_update_alt_rounded),
            title: Row(
              children: [
                const Flexible(child: Text('Firmware Update (OTA)')),
                if (latestFw != null && latestFw.isPreRelease) ...[
                  const SizedBox(width: 8),
                  _statusPill('PRE-RELEASE', GhostColors.warning),
                ],
              ],
            ),
            subtitle: Text(
              fwSubtitle,
              style: TextStyle(fontSize: 12, color: fwSubColor),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasFwUpdate) ...[
                  _statusPill('v${latestFw.version}', fwAccent),
                  const SizedBox(width: 4),
                ],
                if (ctrl.checkingRelease)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  IconButton(
                    tooltip: 'Check for firmware update',
                    onPressed: () =>
                        ctrl.checkLatestFirmwareRelease(force: true),
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                const Icon(Icons.chevron_right_rounded),
              ],
            ),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => OtaScreen(controller: ctrl),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: (ctrl.checkingAppRelease || ctrl.checkingRelease)
                ? null
                : () async {
                    await Future.wait([
                      ctrl.checkLatestAppRelease(force: true),
                      ctrl.checkLatestFirmwareRelease(force: true),
                    ]);
                  },
            icon: const Icon(Icons.sync_rounded, size: 18),
            label: const Text('Check App & Firmware Now'),
          ),
        ),
        const Divider(height: 32),
        _sectionHeader('Update Settings & GitHub Source'),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Auto-check GitHub releases'),
          subtitle: const Text(
            'Checks App & Firmware on startup and every 30 minutes.',
            style: TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          value: s.autoCheckUpdates,
          onChanged: (val) => ctrl.updateSettings(
            s.copyWith(autoCheckUpdates: val),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Row(
            children: [
              const Flexible(child: Text('Include Pre-releases (Beta)')),
              const SizedBox(width: 8),
              _statusPill('BETA', GhostColors.warning),
            ],
          ),
          subtitle: const Text(
            'Show beta/pre-release app & firmware updates highlighted in orange.',
            style: TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          value: s.includePreReleases,
          onChanged: (val) => ctrl.updateSettings(
            s.copyWith(includePreReleases: val),
          ),
        ),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: Icon(
              s.githubRepoPrivate ? Icons.lock_outline_rounded : Icons.public_rounded,
            ),
            title: const Text('GitHub Repository'),
            subtitle: Text(
              s.githubRepoPrivate
                  ? '${s.githubRepo} · Private (${ctrl.hasGithubToken ? "PAT saved" : "No PAT token"})'
                  : '${s.githubRepo} · Public',
              style: const TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
              ),
            ),
            trailing: TextButton(
              onPressed: () => _openGithubSourceDialog(ctrl),
              child: const Text('Configure'),
            ),
            onTap: () => _openGithubSourceDialog(ctrl),
          ),
        ),
      ],
    );
  }

  Widget _buildInputTab(
    BuildContext context,
    AppController ctrl,
    AppSettings s,
  ) {
    final enabledLayouts = ctrl.enabledLayouts;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionHeader('Keyboard'),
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
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.widgets_outlined),
            title: const Text('Quick Presets & Home Widget'),
            subtitle: Text(
              '${ctrl.presets.length} preset(s) · Encrypted sequences & Android widgets',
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
        _sectionHeader('Touchpad & Mouse'),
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
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text(
            'Kinetic scroll (momentum)',
            style: TextStyle(fontSize: 14),
          ),
          subtitle: const Text(
            'Smooth inertial coasting after a fast two-finger flick; slow micro-scrolls stop immediately.',
            style: TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          value: s.kineticScroll,
          onChanged: (val) => ctrl.updateSettings(
            s.copyWith(kineticScroll: val),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text(
            'Smooth cursor & scroll interpolation',
            style: TextStyle(fontSize: 14),
          ),
          subtitle: const Text(
            'Splits BLE motion and high-res scroll into 500 Hz USB sub-steps on the dongle.',
            style: TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          value: s.mouseSmoothing,
          onChanged: (val) => ctrl.updateSettings(
            s.copyWith(mouseSmoothing: val),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text(
            'High-rate BLE touchpad',
            style: TextStyle(fontSize: 14),
          ),
          subtitle: const Text(
            'Uses low-latency BLE (~7.5–15 ms) while Touchpad is open. Uses slightly more phone battery.',
            style: TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          value: s.highRateBleMouse,
          onChanged: (val) => ctrl.updateSettings(
            s.copyWith(highRateBleMouse: val),
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Touchpad report rate',
          style: TextStyle(fontSize: 14),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
            segments: const [
              ButtonSegment<int>(value: 20, label: Text('50 Hz')),
              ButtonSegment<int>(value: 12, label: Text('80 Hz')),
              ButtonSegment<int>(value: 8, label: Text('125 Hz')),
            ],
            selected: {s.touchpadReportIntervalMs},
            onSelectionChanged: (sel) => ctrl.updateSettings(
              s.copyWith(touchpadReportIntervalMs: sel.first),
            ),
          ),
        ),
        const SizedBox(height: 4),
        const Text(
          'Higher report rates feel smoother; 50 Hz saves more phone battery.',
          style: TextStyle(
            fontSize: 12,
            color: GhostColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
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
      ],
    );
  }

  Widget _buildAccountTab(
    BuildContext context,
    AppController ctrl,
    AppSettings s,
  ) {
    final link = ctrl.link;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionHeader('GHOST Link Account & Relay'),
        const SizedBox(height: 8),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.hub_outlined, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        link.isSignedIn
                            ? link.currentUser!.name
                            : 'Not Signed In',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (link.hasAccessKey)
                      _statusPill(
                        link.isUsingBuiltInDefaultKey
                            ? 'DEFAULT KEY'
                            : 'CUSTOM KEY',
                        GhostColors.ready,
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  link.isSignedIn
                      ? '${link.currentUser!.email} · ${link.friends.length} friend(s)'
                      : 'Sign in for friends & Always Allow, or use Quick Link without an account.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Server: ${link.serverUrl}',
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              LinkScreen(controller: ctrl, initialTabIndex: 1),
                        ),
                      ),
                      icon: Icon(
                        link.isSignedIn
                            ? Icons.group_outlined
                            : Icons.login_rounded,
                        size: 16,
                      ),
                      label: Text(
                        link.isSignedIn ? 'Account & Friends' : 'Sign In / Register',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              LinkScreen(controller: ctrl, initialTabIndex: 2),
                        ),
                      ),
                      icon: const Icon(Icons.dns_outlined, size: 16),
                      label: const Text('Server & Access Key'),
                    ),
                    if (link.isSignedIn)
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: GhostColors.danger,
                        ),
                        onPressed: link.logout,
                        icon: const Icon(Icons.logout_rounded, size: 16),
                        label: const Text('Sign Out'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 36),
        _sectionHeader('Vault Integration (Optional)'),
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
          const SizedBox(height: 6),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Unlock Vault with Biometrics'),
            subtitle: const Text(
              'Use Fingerprint or Face ID instead of typing your Master Password every time. Stores the encrypted vault key in device Keystore (never your Master Password).',
              style: TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
              ),
            ),
            value: s.bitwardenBiometricEnabled,
            onChanged: (val) async {
              if (!val) {
                await ctrl.updateSettings(
                  s.copyWith(bitwardenBiometricEnabled: false),
                );
                return;
              }
              final supported = await BiometricService.instance.isSupported();
              if (!supported) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'No biometrics or device lock screen configured on this device.',
                    ),
                  ),
                );
                return;
              }
              final ok = await BiometricService.instance.authenticate(
                reason: 'Enable biometric unlock for Bitwarden Vault',
              );
              if (!ok) return;
              await ctrl.updateSettings(
                s.copyWith(bitwardenBiometricEnabled: true),
              );
            },
          ),
          if (ctrl.hasBiometricVaultSession) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () async {
                  await ctrl.signOutVault();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Signed out and cleared biometric vault key.'),
                    ),
                  );
                },
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: const Text('Sign out & clear biometric key'),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildSecurityTab(
    BuildContext context,
    AppController ctrl,
    AppSettings s,
  ) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _sectionHeader('Device Lock'),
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
                    content: Text(
                      'Biometric or device lock is not configured on this device.',
                    ),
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
        const Divider(height: 32),
        _sectionHeader('Diagnostics & Crash Report'),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.bug_report_outlined),
            title: const Text('Diagnostics & Crash Report'),
            subtitle: const Text(
              'View privacy-safe firmware crash logs or copy/save a report.',
              style: TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
              ),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => DiagnosticsScreen(controller: ctrl),
              ),
            ),
          ),
        ),
        const Divider(height: 32),
        _sectionHeader('Experimental'),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Experimental features'),
          subtitle: const Text(
            'Enable early or hardware-dependent features that may require manual tuning.',
            style: TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          value: s.experimentalFeaturesEnabled,
          onChanged: (val) => ctrl.updateSettings(
            s.copyWith(
              experimentalFeaturesEnabled: val,
              proximityEnabled: val ? s.proximityEnabled : false,
            ),
          ),
        ),
        if (s.experimentalFeaturesEnabled) ...[
          const SizedBox(height: 8),
          Card(
            child: ListTile(
              leading: Icon(
                Icons.radar_rounded,
                color: s.proximityEnabled ? GhostColors.ready : null,
              ),
              title: Row(
                children: [
                  const Flexible(child: Text('Proximity Auto-Lock')),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: GhostColors.warning.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: GhostColors.warning.withValues(alpha: 0.55),
                      ),
                    ),
                    child: const Text(
                      'EXPERIMENTAL',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: GhostColors.warning,
                      ),
                    ),
                  ),
                ],
              ),
              subtitle: Text(
                s.proximityEnabled
                    ? () {
                        final st = switch (ctrl.proximityState) {
                          ProximityState.disabled => 'Off',
                          ProximityState.waitingForDongle => 'Waiting',
                          ProximityState.monitoring => 'Monitoring',
                          ProximityState.armed => 'Armed',
                          ProximityState.pendingConfirm => 'Confirm Unlock',
                        };
                        final rssi = ctrl.proximitySmoothedRssi;
                        return rssi != null
                            ? 'Active · $st · ${rssi.round()} dBm'
                            : 'Active · $st';
                      }()
                    : 'Off · Auto-lock/unlock PC by BLE signal strength',
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ProximityScreen(controller: ctrl),
                ),
              ),
            ),
          ),
        ],
        const Divider(height: 32),
        _sectionHeader('Danger Zone', color: GhostColors.danger),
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
  }
}
