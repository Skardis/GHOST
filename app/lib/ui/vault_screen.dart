import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../bitwarden/bw_client.dart';
import '../hid/keymap.dart';
import '../keepass/kdbx_reader.dart';
import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../models/vault_item.dart';
import '../services/biometric_service.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../vault/totp.dart';

class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  final TextEditingController _kpPassCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();

  bool _loading = false;
  bool _obscureMaster = true;
  bool _obscureKpMaster = true;
  bool _biometricSupported = false;
  bool _enableBiometricOnLogin = false;
  bool _enableKpBiometricOnLogin = false;
  bool _showMasterFallback = false;
  bool _showKpMasterFallback = false;
  bool _bwAutoPromptTriggered = false;
  bool _kpAutoPromptTriggered = false;
  String? _error;
  String? _kpError;
  String? _kpKeyFileName;
  Uint8List? _kpKeyFileBytes;

  Timer? _totpTimer;
  DateTime _now = DateTime.now();
  final Map<String, ({String raw, TotpConfig? config})> _totpCache = {};

  String get _effectiveSource {
    final s = widget.controller.settings;
    if (s.bitwardenEnabled && s.keepassEnabled) {
      return s.activeVaultSource;
    }
    if (s.keepassEnabled) return 'keepass';
    return 'bitwarden';
  }

  @override
  void initState() {
    super.initState();
    _emailCtrl.text = widget.controller.savedBitwardenEmail;
    _enableBiometricOnLogin =
        widget.controller.settings.bitwardenBiometricEnabled;
    _enableKpBiometricOnLogin =
        widget.controller.settings.keepassBiometricEnabled;
    BiometricService.instance.isSupported().then((supported) {
      if (!mounted) return;
      setState(() => _biometricSupported = supported);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _maybeAutoPromptActiveVault();
    });
  }

  void _maybeAutoPromptActiveVault() {
    if (_effectiveSource == 'bitwarden') {
      if (widget.controller.hasBiometricVaultSession &&
          !widget.controller.vault.isUnlocked &&
          !_bwAutoPromptTriggered) {
        _bwAutoPromptTriggered = true;
        _unlockWithBiometrics();
      }
    } else {
      if (widget.controller.hasBiometricKeepassSession &&
          !widget.controller.keepass.isUnlocked &&
          !_kpAutoPromptTriggered) {
        _kpAutoPromptTriggered = true;
        _unlockKeepassWithBiometrics();
      }
    }
  }

  void _syncTotpTimer(bool shouldTick) {
    if (shouldTick && _totpTimer == null) {
      _totpTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _now = DateTime.now());
      });
    } else if (!shouldTick && _totpTimer != null) {
      _totpTimer?.cancel();
      _totpTimer = null;
    }
  }

  TotpConfig? _getTotpConfig(VaultLoginItem item) {
    final raw = item.totp;
    if (raw == null || raw.trim().isEmpty) return null;
    final cached = _totpCache[item.id];
    if (cached != null && cached.raw == raw) return cached.config;
    final parsed = parseTotp(raw);
    _totpCache[item.id] = (raw: raw, config: parsed);
    return parsed;
  }

  @override
  void dispose() {
    _totpTimer?.cancel();
    _emailCtrl.dispose();
    _passCtrl.clear();
    _passCtrl.dispose();
    _kpPassCtrl.clear();
    _kpPassCtrl.dispose();
    _kpKeyFileBytes?.fillRange(0, _kpKeyFileBytes!.length, 0);
    _kpKeyFileBytes = null;
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _unlockWithBiometrics() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final ok = await widget.controller.unlockVaultWithBiometrics();
      if (!ok && mounted) {
        setState(() => _error = null);
      }
    } on VaultSessionExpiredException catch (e) {
      if (!mounted) return;
      setState(() {
        _showMasterFallback = true;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _unlock({String? twoFactorCode}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.controller.loginAndSyncVault(
        email: _emailCtrl.text,
        masterPassword: _passCtrl.text,
        twoFactorCode: twoFactorCode,
        enableBiometric:
            _biometricSupported ? _enableBiometricOnLogin : null,
      );
      _showMasterFallback = false;
      _passCtrl.clear();
    } on TwoFactorRequiredException {
      if (!mounted) return;
      final code = await _askTwoFactorCode();
      if (code != null && code.isNotEmpty) {
        await _unlock(twoFactorCode: code);
      }
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _importKeepassFile() async {
    setState(() {
      _loading = true;
      _kpError = null;
    });
    try {
      final imported = await widget.controller.importKeepassFile();
      if (imported && mounted) {
        _showKpMasterFallback = false;
        _kpAutoPromptTriggered = false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.l10n.t(
                'vault_imported',
                {'name': widget.controller.keepassFileName},
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _kpError = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickKeyFile() async {
    final picked = await NativeBridge.pickFile();
    if (picked == null || !mounted) return;
    _kpKeyFileBytes?.fillRange(0, _kpKeyFileBytes!.length, 0);
    setState(() {
      _kpKeyFileName = picked.name;
      _kpKeyFileBytes = picked.bytes;
      _kpError = null;
    });
  }

  void _clearKeyFile() {
    _kpKeyFileBytes?.fillRange(0, _kpKeyFileBytes!.length, 0);
    setState(() {
      _kpKeyFileName = null;
      _kpKeyFileBytes = null;
    });
  }

  Future<void> _unlockKeepassWithBiometrics() async {
    setState(() {
      _loading = true;
      _kpError = null;
    });
    try {
      final ok = await widget.controller.unlockKeepassWithBiometrics();
      if (!ok && mounted) {
        setState(() => _kpError = null);
      }
    } on KdbxInvalidCredentialsException catch (e) {
      if (!mounted) return;
      setState(() {
        _showKpMasterFallback = true;
        _kpError = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _kpError = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _unlockKeepass() async {
    setState(() {
      _loading = true;
      _kpError = null;
    });
    try {
      await widget.controller.unlockKeepass(
        password: _kpPassCtrl.text,
        keyFileBytes: _kpKeyFileBytes,
        enableBiometric:
            _biometricSupported ? _enableKpBiometricOnLogin : null,
      );
      _showKpMasterFallback = false;
      _kpPassCtrl.clear();
      _clearKeyFile();
    } catch (e) {
      if (mounted) setState(() => _kpError = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<String?> _askTwoFactorCode() async {
    final l10n = context.l10n;
    final ctrl = TextEditingController();
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.t('vault_two_factor_title')),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(
            labelText: l10n.t('vault_two_factor_label'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.t('action_cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(l10n.t('action_verify')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return res;
  }

  Future<void> _typeKeystrokes(
    List<HidKeystroke> keystrokes,
    List<String> unmappable,
  ) async {
    if (widget.controller.selectedTargets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.t('no_dongle_paired'))),
      );
      return;
    }
    if (unmappable.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Skipped unsupported chars: ${unmappable.join(' ')}'),
        ),
      );
    }
    try {
      final results =
          await widget.controller.sendKeystrokesToSelected(keystrokes);
      if (!mounted) return;
      final okCount = results.where((r) => r.ok).length;
      final msg = results.length == 1
          ? (results.first.error ??
              '${results.first.deviceName}: ${results.first.ack!.status.name}')
          : 'Typed on $okCount / ${results.length} devices';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.t('action_error', {'error': '$e'}))),
      );
    }
  }

  Widget _buildSourceSwitcher() {
    final l10n = context.l10n;
    final s = widget.controller.settings;
    if (!s.bitwardenEnabled || !s.keepassEnabled) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: SizedBox(
        width: double.infinity,
        child: SegmentedButton<String>(
          segments: [
            ButtonSegment<String>(
              value: 'bitwarden',
              icon: const Icon(Icons.cloud_outlined, size: 16),
              label: Text(l10n.t('vault_source_bitwarden')),
            ),
            ButtonSegment<String>(
              value: 'keepass',
              icon: const Icon(Icons.key_rounded, size: 16),
              label: Text(l10n.t('vault_source_keepass')),
            ),
          ],
          selected: {_effectiveSource},
          onSelectionChanged: (selection) async {
            final next = selection.first;
            if (next == _effectiveSource) return;
            await widget.controller.updateSettings(
              s.copyWith(activeVaultSource: next),
            );
            if (!mounted) return;
            setState(() {});
            _maybeAutoPromptActiveVault();
          },
        ),
      ),
    );
  }

  Widget _buildUnlockedList({
    required List<VaultLoginItem> logins,
    required bool isKeepass,
  }) {
    final l10n = context.l10n;
    final layout = widget.controller.defaultLayout;
    final pressEnter = widget.controller.settings.pressEnterAfterTyping;

    final hasAnyTotp = logins.any((item) => _getTotpConfig(item) != null);
    _syncTotpTimer(hasAnyTotp);

    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = logins.where((item) {
      if (query.isEmpty) return true;
      return item.name.toLowerCase().contains(query) ||
          (item.username?.toLowerCase().contains(query) ?? false) ||
          item.uris.any((u) => u.toLowerCase().contains(query));
    }).toList();

    return Column(
      children: [
        _buildSourceSwitcher(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: l10n.t('vault_search_hint'),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (!isKeepass)
                IconButton(
                  tooltip: l10n.t('vault_sync'),
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: _loading
                      ? null
                      : () async {
                          setState(() => _loading = true);
                          try {
                            await widget.controller.syncVault();
                          } finally {
                            if (mounted) setState(() => _loading = false);
                          }
                        },
                ),
              IconButton(
                tooltip: l10n.t('vault_lock_tooltip'),
                icon: const Icon(Icons.lock_outline_rounded),
                onPressed: isKeepass
                    ? widget.controller.lockKeepass
                    : widget.controller.lockVault,
              ),
              if (isKeepass)
                PopupMenuButton<String>(
                  tooltip: l10n.t('vault_source_keepass'),
                  onSelected: (value) async {
                    if (value == 'change') {
                      await _importKeepassFile();
                    } else if (value == 'forget') {
                      await widget.controller.signOutKeepass();
                      if (!mounted) return;
                      setState(() {
                        _showKpMasterFallback = false;
                        _kpError = null;
                      });
                    } else if (value == 'remove') {
                      await widget.controller.removeKeepassFile();
                      if (!mounted) return;
                      setState(() {
                        _showKpMasterFallback = false;
                        _kpError = null;
                      });
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'change',
                      child: Text(l10n.t('vault_kp_change')),
                    ),
                    if (widget.controller.hasBiometricKeepassSession)
                      PopupMenuItem(
                        value: 'forget',
                        child: Text(l10n.t('vault_kp_forget_bio')),
                      ),
                    PopupMenuItem(
                      value: 'remove',
                      child: Text(l10n.t('vault_kp_remove_db')),
                    ),
                  ],
                )
              else if (widget.controller.hasBiometricVaultSession)
                PopupMenuButton<String>(
                  tooltip: l10n.t('vault_source_bitwarden'),
                  onSelected: (value) async {
                    if (value == 'signout') {
                      await widget.controller.signOutVault();
                      if (!mounted) return;
                      setState(() {
                        _showMasterFallback = false;
                        _error = null;
                      });
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'signout',
                      child: Text(l10n.t('vault_sign_out_forget')),
                    ),
                  ],
                ),
            ],
          ),
        ),
        if (!isKeepass && widget.controller.vaultOfflineMode)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0x22F59E0B),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0x66F59E0B)),
            ),
            child: Row(
              children: [
                const Icon(Icons.cloud_off_rounded, size: 16, color: Color(0xFFF59E0B)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.t('vault_offline_banner'),
                    style: const TextStyle(fontSize: 12, color: Color(0xFFFDE68A)),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: filtered.isEmpty
              ? Center(child: Text(l10n.t('vault_no_matches')))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  itemCount: filtered.length,
                  itemBuilder: (ctx, i) {
                    final item = filtered[i];
                    final totpCfg = _getTotpConfig(item);
                    final liveTotp = totpCfg != null
                        ? generateTotp(totpCfg, now: _now)
                        : null;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _VaultItemTile(
                        item: item,
                        liveTotp: liveTotp,
                        onTypePassword: () {
                          final pass = item.password;
                          if (pass == null || pass.isEmpty) return;
                          final enc = HidKeymap.encodeText(
                            pass,
                            layout,
                            pressEnter: pressEnter,
                          );
                          _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                        },
                        onTypeUserAndPass: () {
                          final user = item.username ?? '';
                          final pass = item.password ?? '';
                          if (pass.isEmpty) return;
                          final enc = HidKeymap.encodeLoginSequence(
                            username: user,
                            password: pass,
                            layout: layout,
                            pressEnter: pressEnter,
                          );
                          _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                        },
                        onTypeUsername: () {
                          final user = item.username;
                          if (user == null || user.isEmpty) return;
                          final enc = HidKeymap.encodeText(user, layout);
                          _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                        },
                        onTypeTotp: liveTotp == null
                            ? null
                            : () {
                                final enc = HidKeymap.encodeText(
                                  liveTotp.code,
                                  layout,
                                  pressEnter: pressEnter,
                                );
                                _typeKeystrokes(
                                  enc.keystrokes,
                                  enc.unmappableChars,
                                );
                              },
                        onTypeTotpNoEnter: liveTotp == null
                            ? null
                            : () {
                                final enc = HidKeymap.encodeText(
                                  liveTotp.code,
                                  layout,
                                  pressEnter: false,
                                );
                                _typeKeystrokes(
                                  enc.keystrokes,
                                  enc.unmappableChars,
                                );
                              },
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildKeepassLockedView() {
    _syncTotpTimer(false);
    final l10n = context.l10n;
    final ctrl = widget.controller;

    if (!ctrl.hasKeepassFile) {
      return Column(
        children: [
          _buildSourceSwitcher(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Center(
                          child: Icon(
                            Icons.key_rounded,
                            size: 48,
                            color: GhostColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          l10n.t('vault_kp_import_title'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          l10n.t('vault_kp_import_desc'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                        if (_kpError != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            _kpError!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: GhostColors.danger,
                              fontSize: 13,
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: _loading ? null : _importKeepassFile,
                          icon: _loading
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.folder_open_rounded, size: 18),
                          label: Text(l10n.t('vault_kp_import_btn')),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final hasBio = ctrl.hasBiometricKeepassSession;
    if (hasBio && !_showKpMasterFallback) {
      return Column(
        children: [
          _buildSourceSwitcher(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Center(
                          child: Icon(
                            Icons.fingerprint_rounded,
                            size: 56,
                            color: GhostColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          l10n.t('vault_kp_locked'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          ctrl.keepassFileName,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                        if (_kpError != null) ...[
                          const SizedBox(height: 14),
                          Text(
                            _kpError!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: GhostColors.danger,
                              fontSize: 13,
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          onPressed:
                              _loading ? null : _unlockKeepassWithBiometrics,
                          icon: _loading
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.fingerprint_rounded, size: 20),
                          label: Text(
                            _loading
                                ? l10n.t('vault_unlocking')
                                : l10n.t('vault_unlock_bio'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton(
                          onPressed: _loading
                              ? null
                              : () => setState(() {
                                    _showKpMasterFallback = true;
                                    _kpError = null;
                                  }),
                          child: Text(l10n.t('vault_use_master')),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            TextButton(
                              onPressed: _loading
                                  ? null
                                  : () async {
                                      await ctrl.signOutKeepass();
                                      if (!mounted) return;
                                      setState(() {
                                        _showKpMasterFallback = false;
                                        _kpError = null;
                                      });
                                    },
                              child: Text(
                                l10n.t('vault_kp_forget_bio'),
                                style: const TextStyle(color: GhostColors.textSecondary),
                              ),
                            ),
                            TextButton(
                              onPressed: _loading ? null : _importKeepassFile,
                              child: Text(
                                l10n.t('settings_kp_change'),
                                style: const TextStyle(color: GhostColors.textSecondary),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        _buildSourceSwitcher(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.t('vault_unlock_kp'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        ctrl.keepassFileName,
                        style: const TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _kpPassCtrl,
                        obscureText: _obscureKpMaster,
                        maxLines: 1,
                        decoration: InputDecoration(
                          labelText: l10n.t('vault_kp_master_opt'),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureKpMaster
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 20,
                            ),
                            onPressed: () => setState(
                              () => _obscureKpMaster = !_obscureKpMaster,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _loading ? null : _pickKeyFile,
                            icon: const Icon(Icons.attach_file_rounded, size: 18),
                            label: Text(
                              _kpKeyFileName == null
                                  ? l10n.t('vault_kp_attach_key')
                                  : l10n.t('vault_kp_change_key'),
                            ),
                          ),
                          if (_kpKeyFileName != null)
                            InputChip(
                              label: Text(_kpKeyFileName!),
                              onDeleted: _loading ? null : _clearKeyFile,
                            ),
                        ],
                      ),
                      if (_biometricSupported &&
                          !ctrl.settings.keepassBiometricEnabled) ...[
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _enableKpBiometricOnLogin,
                          onChanged: _loading
                              ? null
                              : (val) => setState(
                                    () =>
                                        _enableKpBiometricOnLogin = val ?? false,
                                  ),
                          title: Text(
                            l10n.t('vault_enable_bio'),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                      if (_kpError != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _kpError!,
                          style: const TextStyle(
                            color: GhostColors.danger,
                            fontSize: 13,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _loading ? null : _unlockKeepass,
                        icon: _loading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.lock_open_rounded, size: 18),
                        label: Text(
                          _loading
                              ? l10n.t('vault_kp_decrypting')
                              : l10n.t('vault_kp_unlock_btn'),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          TextButton(
                            onPressed: _loading ? null : _importKeepassFile,
                            child: Text(l10n.t('vault_kp_change')),
                          ),
                          if (hasBio)
                            TextButton.icon(
                              onPressed: _loading
                                  ? null
                                  : () {
                                      setState(() {
                                        _showKpMasterFallback = false;
                                        _kpError = null;
                                      });
                                      _unlockKeepassWithBiometrics();
                                    },
                              icon: const Icon(
                                Icons.fingerprint_rounded,
                                size: 18,
                              ),
                              label: Text(l10n.t('vault_unlock_bio')),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBitwardenLockedView() {
    _syncTotpTimer(false);
    final l10n = context.l10n;
    final hasBio = widget.controller.hasBiometricVaultSession;
    if (hasBio && !_showMasterFallback) {
      return Column(
        children: [
          _buildSourceSwitcher(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Center(
                          child: Icon(
                            Icons.fingerprint_rounded,
                            size: 56,
                            color: GhostColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          l10n.t('vault_locked'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        if (widget.controller.savedBitwardenEmail.isNotEmpty)
                          Text(
                            widget.controller.savedBitwardenEmail,
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 13),
                          ),
                        const SizedBox(height: 2),
                        Text(
                          widget.controller.settings.bitwardenServerUrl,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 14),
                          Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: GhostColors.danger,
                              fontSize: 13,
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          onPressed: _loading ? null : _unlockWithBiometrics,
                          icon: _loading
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.fingerprint_rounded, size: 20),
                          label: Text(
                            _loading
                                ? l10n.t('vault_unlocking')
                                : l10n.t('vault_unlock_bio'),
                          ),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton(
                          onPressed: _loading
                              ? null
                              : () => setState(() {
                                    _showMasterFallback = true;
                                    _error = null;
                                  }),
                          child: Text(l10n.t('vault_use_master')),
                        ),
                        const SizedBox(height: 4),
                        TextButton(
                          onPressed: _loading
                              ? null
                              : () async {
                                  await widget.controller.signOutVault();
                                  if (!mounted) return;
                                  setState(() {
                                    _showMasterFallback = false;
                                    _error = null;
                                  });
                                },
                          child: Text(
                            l10n.t('vault_sign_out'),
                            style: const TextStyle(color: GhostColors.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Column(
      children: [
        _buildSourceSwitcher(),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.t('vault_unlock_bw'),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.controller.settings.bitwardenServerUrl,
                        style: const TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _emailCtrl,
                        keyboardType: TextInputType.emailAddress,
                        decoration: InputDecoration(
                          labelText: l10n.t('vault_email'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _passCtrl,
                        obscureText: _obscureMaster,
                        maxLines: 1,
                        decoration: InputDecoration(
                          labelText: l10n.t('vault_master_password'),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureMaster
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                              size: 20,
                            ),
                            onPressed: () => setState(
                              () => _obscureMaster = !_obscureMaster,
                            ),
                          ),
                        ),
                      ),
                      if (_biometricSupported &&
                          !widget.controller.settings.bitwardenBiometricEnabled) ...[
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _enableBiometricOnLogin,
                          onChanged: _loading
                              ? null
                              : (val) => setState(
                                    () => _enableBiometricOnLogin = val ?? false,
                                  ),
                          title: Text(
                            l10n.t('vault_enable_bio'),
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          style: const TextStyle(
                            color: GhostColors.danger,
                            fontSize: 13,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _loading ? null : () => _unlock(),
                        icon: _loading
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.lock_open_rounded, size: 18),
                        label: Text(
                          _loading
                              ? l10n.t('vault_unlocking')
                              : l10n.t('vault_unlock_sync'),
                        ),
                      ),
                      if (hasBio) ...[
                        const SizedBox(height: 8),
                        TextButton.icon(
                          onPressed: _loading
                              ? null
                              : () {
                                  setState(() {
                                    _showMasterFallback = false;
                                    _error = null;
                                  });
                                  _unlockWithBiometrics();
                                },
                          icon: const Icon(Icons.fingerprint_rounded, size: 18),
                          label: Text(l10n.t('vault_unlock_bio')),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_effectiveSource == 'keepass') {
      if (!widget.controller.keepass.isUnlocked) {
        return _buildKeepassLockedView();
      }
      return _buildUnlockedList(
        logins: widget.controller.keepass.logins,
        isKeepass: true,
      );
    }

    if (!widget.controller.vault.isUnlocked) {
      return _buildBitwardenLockedView();
    }
    return _buildUnlockedList(
      logins: widget.controller.vault.logins,
      isKeepass: false,
    );
  }
}

class _VaultItemTile extends StatelessWidget {
  const _VaultItemTile({
    required this.item,
    required this.onTypePassword,
    required this.onTypeUserAndPass,
    required this.onTypeUsername,
    this.liveTotp,
    this.onTypeTotp,
    this.onTypeTotpNoEnter,
  });

  final VaultLoginItem item;
  final VoidCallback onTypePassword;
  final VoidCallback onTypeUserAndPass;
  final VoidCallback onTypeUsername;
  final TotpCode? liveTotp;
  final VoidCallback? onTypeTotp;
  final VoidCallback? onTypeTotpNoEnter;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final totp = liveTotp;
    final totpColor = totp == null
        ? GhostColors.textSecondary
        : (totp.remainingSeconds <= 5
            ? GhostColors.danger
            : (totp.remainingSeconds <= 10
                ? const Color(0xFFF59E0B)
                : const Color(0xFF38BDF8)));

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.username ?? l10n.t('vault_no_username'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Wrap(
                  spacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if ((item.password ?? '').isNotEmpty)
                      FilledButton.tonal(
                        onPressed: onTypePassword,
                        child: Text(l10n.t('vault_pass')),
                      ),
                    PopupMenuButton<String>(
                      onSelected: (val) {
                        if (val == 'both') onTypeUserAndPass();
                        if (val == 'user') onTypeUsername();
                        if (val == 'totp') onTypeTotp?.call();
                        if (val == 'totp_no_enter') onTypeTotpNoEnter?.call();
                      },
                      itemBuilder: (_) => [
                        if ((item.username ?? '').isNotEmpty &&
                            (item.password ?? '').isNotEmpty)
                          PopupMenuItem(
                            value: 'both',
                            child: Text(l10n.t('vault_type_both')),
                          ),
                        if ((item.username ?? '').isNotEmpty)
                          PopupMenuItem(
                            value: 'user',
                            child: Text(l10n.t('vault_type_user')),
                          ),
                        if (totp != null) ...[
                          PopupMenuItem(
                            value: 'totp',
                            child: Text(l10n.t('vault_type_2fa')),
                          ),
                          PopupMenuItem(
                            value: 'totp_no_enter',
                            child: Text(l10n.t('vault_type_2fa_no_enter')),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ],
            ),
            if (totp != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: GhostColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: GhostColors.border),
                ),
                child: Row(
                  children: [
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        value: totp.progress,
                        strokeWidth: 2.5,
                        color: totpColor,
                        backgroundColor: GhostColors.border,
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 26,
                      child: Text(
                        '${totp.remainingSeconds}s',
                        style: TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                          color: totpColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        formatTotpForDisplay(totp.code),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                          letterSpacing: 1.5,
                        ),
                      ),
                    ),
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                      ),
                      onPressed: onTypeTotp,
                      child: Text(l10n.t('vault_2fa')),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
