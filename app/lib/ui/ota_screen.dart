import 'dart:async';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/material.dart';

import '../main.dart';
import '../models/fido_drive.dart';
import '../services/firmware_update_service.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';

class OtaScreen extends StatefulWidget {
  const OtaScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<OtaScreen> createState() => _OtaScreenState();
}

class _OtaScreenState extends State<OtaScreen> {
  String? _selectedDeviceId;
  bool _loadingInfo = false;
  OtaInfo? _info;
  String? _error;

  String? _fileName;
  Uint8List? _fileBytes;
  String? _sha256Hex;

  bool _downloading = false;
  bool _uploading = false;
  bool _cancelRequested = false;
  int _downloadReceived = 0;
  int _downloadTotal = 0;
  int _sentBytes = 0;
  int _totalBytes = 0;
  DateTime? _startedAt;
  String? _doneMessage;

  bool get _isBusy => _downloading || _uploading;

  @override
  void initState() {
    super.initState();
    final ctrl = widget.controller;
    if (ctrl.selectedTargets.isNotEmpty) {
      _selectedDeviceId = ctrl.selectedTargets.first.id;
    } else if (ctrl.pairedDevices.isNotEmpty) {
      _selectedDeviceId = ctrl.pairedDevices.first.id;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _refreshAll(forceRelease: false));
  }

  Future<void> _refreshAll({required bool forceRelease}) async {
    await Future.wait([
      _refreshInfo(),
      widget.controller.checkLatestFirmwareRelease(force: forceRelease),
    ]);
  }

  Future<void> _refreshInfo() async {
    final id = _selectedDeviceId;
    if (id == null) return;
    setState(() {
      _loadingInfo = true;
      _error = null;
    });
    try {
      final info = await widget.controller.getOtaInfo(id);
      if (!mounted) return;
      setState(() => _info = info);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loadingInfo = false);
    }
  }

  Future<void> _pickFirmware() async {
    final picked = await NativeBridge.pickFile();
    if (picked == null || !mounted) return;
    final bytes = picked.bytes;
    if (bytes.length < 4096 || bytes[0] != 0xE9) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Invalid firmware image (missing ESP32 0xE9 magic header).'),
        ),
      );
      return;
    }
    final maxSize = _info?.maxSlotSize ?? 0;
    if (maxSize > 0 && bytes.length > maxSize) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Firmware too large (${_fmtBytes(bytes.length)} > max ${_fmtBytes(maxSize)}).',
          ),
        ),
      );
      return;
    }
    final digest = await Sha256().hash(bytes);
    final hex = digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    if (!mounted) return;
    setState(() {
      _fileName = picked.name;
      _fileBytes = bytes;
      _sha256Hex = hex;
      _doneMessage = null;
      _error = null;
    });
  }

  Future<void> _startFlash() async {
    final id = _selectedDeviceId;
    final bytes = _fileBytes;
    if (id == null || bytes == null) return;

    setState(() {
      _downloading = false;
      _uploading = true;
      _cancelRequested = false;
      _sentBytes = 0;
      _totalBytes = bytes.length;
      _startedAt = DateTime.now();
      _error = null;
      _doneMessage = null;
    });

    try {
      await widget.controller.uploadFirmwareOta(
        id,
        bytes,
        onProgress: (sent, total) {
          if (!mounted) return;
          setState(() {
            _sentBytes = sent;
            _totalBytes = total;
          });
        },
        isCancelled: () => _cancelRequested,
      );
      if (!mounted) return;
      setState(() {
        _doneMessage =
            'SHA-256 verified and activated. GHOST Dongle is rebooting into the new firmware...';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() => _uploading = false);
      }
    }
  }

  Future<void> _downloadAndInstallRelease(GitHubFirmwareRelease release) async {
    final id = _selectedDeviceId;
    final info = _info;
    if (id == null || info == null) return;
    final asset = release.assetForBoard(info.boardId);
    if (asset == null) return;

    if (info.maxSlotSize > 0 && asset.size > info.maxSlotSize) {
      setState(() {
        _error =
            'Release binary (${_fmtBytes(asset.size)}) exceeds dongle OTA slot (${_fmtBytes(info.maxSlotSize)}).';
      });
      return;
    }

    setState(() {
      _downloading = true;
      _uploading = false;
      _cancelRequested = false;
      _downloadReceived = 0;
      _downloadTotal = asset.size;
      _sentBytes = 0;
      _totalBytes = asset.size;
      _startedAt = DateTime.now();
      _error = null;
      _doneMessage = null;
    });

    try {
      String? expectedSha;
      if (release.checksumsAsset != null) {
        final checksums =
            await widget.controller.fetchReleaseChecksums(release.checksumsAsset!);
        expectedSha = checksums[asset.name.toLowerCase()];
        if (expectedSha == null) {
          throw FirmwareUpdateException(
            'SHA256SUMS.txt does not list ${asset.name}.',
          );
        }
      }

      if (_cancelRequested) {
        throw FirmwareUpdateException('Firmware download cancelled.');
      }

      final bytes = await widget.controller.downloadReleaseFirmware(
        asset,
        releaseTag: release.tagName,
        expectedSha256: expectedSha,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _downloadReceived = received;
            _downloadTotal = total;
          });
        },
        isCancelled: () => _cancelRequested,
      );

      if (info.maxSlotSize > 0 && bytes.length > info.maxSlotSize) {
        throw FirmwareUpdateException(
          'Downloaded image (${_fmtBytes(bytes.length)}) exceeds OTA slot (${_fmtBytes(info.maxSlotSize)}).',
        );
      }

      if (!mounted) return;
      setState(() {
        _downloading = false;
        _uploading = true;
        _sentBytes = 0;
        _totalBytes = bytes.length;
        _startedAt = DateTime.now();
      });

      await widget.controller.uploadFirmwareOta(
        id,
        bytes,
        onProgress: (sent, total) {
          if (!mounted) return;
          setState(() {
            _sentBytes = sent;
            _totalBytes = total;
          });
        },
        isCancelled: () => _cancelRequested,
      );

      if (!mounted) return;
      setState(() {
        _doneMessage =
            'Updated to v${release.version}. GHOST Dongle is rebooting...';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _uploading = false;
        });
      }
    }
  }

  String _fmtBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }

  String _speedLabel(int transferredBytes) {
    final start = _startedAt;
    if (start == null || transferredBytes == 0) return '0.0 KB/s';
    final ms = DateTime.now().difference(start).inMilliseconds;
    if (ms <= 0) return '0.0 KB/s';
    final kbps = (transferredBytes / 1024) / (ms / 1000.0);
    return '${kbps.toStringAsFixed(1)} KB/s';
  }

  Future<void> _openGithubSourceDialog() async {
    final ctrl = widget.controller;
    final repoCtrl = TextEditingController(text: ctrl.settings.githubRepo);
    final tokenCtrl = TextEditingController();
    var isPrivate = ctrl.settings.githubRepoPrivate;
    var obscureToken = true;
    var clearToken = false;
    String? validationError;

    final result = await showDialog<
        ({String repo, bool isPrivate, String token, bool clearToken})?>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('GitHub Release Source'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: repoCtrl,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setDlg(() => validationError = null),
                  decoration: InputDecoration(
                    labelText: 'Repository (owner/repo)',
                    helperText: 'e.g. ${FirmwareUpdateService.defaultRepo}',
                    errorText: validationError,
                    suffixIcon: repoCtrl.text.trim() !=
                            FirmwareUpdateService.defaultRepo
                        ? TextButton(
                            onPressed: () => setDlg(() {
                              repoCtrl.text = FirmwareUpdateService.defaultRepo;
                              validationError = null;
                            }),
                            child: const Text('Reset'),
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Repository Visibility',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment<bool>(
                        value: false,
                        icon: Icon(Icons.public_rounded, size: 16),
                        label: Text('Public'),
                      ),
                      ButtonSegment<bool>(
                        value: true,
                        icon: Icon(Icons.lock_outline_rounded, size: 16),
                        label: Text('Private'),
                      ),
                    ],
                    selected: {isPrivate},
                    onSelectionChanged: (sel) {
                      setDlg(() => isPrivate = sel.first);
                    },
                  ),
                ),
                if (isPrivate) ...[
                  const SizedBox(height: 16),
                  TextField(
                    controller: tokenCtrl,
                    obscureText: obscureToken,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) {
                      if (clearToken) setDlg(() => clearToken = false);
                    },
                    decoration: InputDecoration(
                      labelText: 'GitHub Token (PAT)',
                      hintText: (ctrl.hasGithubToken && !clearToken)
                          ? 'Saved — leave empty to keep'
                          : 'github_pat_...',
                      helperText: 'Fine-grained PAT with Contents: Read',
                      suffixIcon: IconButton(
                        tooltip: obscureToken ? 'Show' : 'Hide',
                        icon: Icon(
                          obscureToken
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 18,
                        ),
                        onPressed: () =>
                            setDlg(() => obscureToken = !obscureToken),
                      ),
                    ),
                  ),
                  if (ctrl.hasGithubToken && !clearToken) ...[
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => setDlg(() {
                          tokenCtrl.clear();
                          clearToken = true;
                        }),
                        child: const Text('Clear saved token'),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final repo = repoCtrl.text.trim();
                if (!FirmwareUpdateService.isValidRepo(repo)) {
                  setDlg(() {
                    validationError = 'Enter repository as owner/repo';
                  });
                  return;
                }
                Navigator.pop(ctx, (
                  repo: repo,
                  isPrivate: isPrivate,
                  token: tokenCtrl.text.trim(),
                  clearToken: clearToken,
                ));
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    repoCtrl.dispose();
    tokenCtrl.dispose();
    if (result == null || !mounted) return;
    await widget.controller.updateGithubSource(
      repo: result.repo,
      isPrivate: result.isPrivate,
      token: result.token,
      clearToken: result.clearToken,
    );
  }

  Widget _buildGitHubReleaseCard(AppController ctrl) {
    final checking = ctrl.checkingRelease;
    final release = ctrl.latestRelease;
    final noRelease = ctrl.noReleasePublished;
    final checkError = ctrl.releaseCheckError;
    final info = _info;

    Widget bodyContent;
    if (checking && release == null) {
      bodyContent = const Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 12),
          Text('Checking GitHub releases...'),
        ],
      );
    } else if (checkError != null && release == null) {
      bodyContent = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            checkError,
            style: const TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: (_loadingInfo || _isBusy || checking)
                ? null
                : () => ctrl.checkLatestFirmwareRelease(force: true),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Retry'),
          ),
        ],
      );
    } else if (noRelease && release == null) {
      final repo = ctrl.settings.githubRepo;
      bodyContent = Text(
        ctrl.settings.githubRepoPrivate
            ? (ctrl.hasGithubToken
                ? 'No releases published on $repo yet (or token lacks access). You can still flash a local .bin image below.'
                : 'No releases found on $repo. Tap the settings icon above to add a read-only GitHub token or switch to Public.')
            : 'No public release found on $repo. If the repository is private, tap the settings icon above to set it to Private and add a token.',
        style: const TextStyle(fontSize: 12, color: GhostColors.textSecondary),
      );
    } else if (release == null) {
      bodyContent = Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: (_loadingInfo || _isBusy || checking)
              ? null
              : () => ctrl.checkLatestFirmwareRelease(force: true),
          icon: const Icon(Icons.cloud_download_outlined, size: 18),
          label: const Text('Check GitHub Releases'),
        ),
      );
    } else {
      final asset = info != null ? release.assetForBoard(info.boardId) : null;
      final hasNewer =
          info != null && release.isNewerThan(info.fwMajor, info.fwMinor);
      final otaReady = info?.otaSupported ?? false;

      bodyContent = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  release.name == release.tagName
                      ? 'Latest: ${release.tagName}'
                      : '${release.name} (${release.tagName})',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: release.isPreRelease
                        ? GhostColors.warning
                        : GhostColors.textPrimary,
                  ),
                ),
              ),
              if (release.isPreRelease) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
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
                    'PRE-RELEASE',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: GhostColors.warning,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              if (checking)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (info == null)
            const Text(
              'Connect to your GHOST Dongle to compare its installed version and board.',
              style: TextStyle(fontSize: 12, color: GhostColors.textSecondary),
            )
          else if (asset == null)
            Text(
              'Release ${release.tagName} does not contain ${release.expectedAssetNameForBoard(info.boardId)}.',
              style: const TextStyle(fontSize: 12, color: GhostColors.warning),
            )
          else if (hasNewer) ...[
            Text(
              'v${info.fwMajor}.${info.fwMinor} → v${release.version} · ${asset.name} (${_fmtBytes(asset.size)})',
              style: const TextStyle(
                fontSize: 12,
                color: GhostColors.ready,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (release.body.isNotEmpty) ...[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 110),
                child: SingleChildScrollView(
                  child: Text(
                    release.body,
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: (!_isBusy && !_loadingInfo && otaReady)
                    ? () => _downloadAndInstallRelease(release)
                    : null,
                icon: const Icon(Icons.cloud_download_rounded, size: 18),
                label: Text('Download & Install v${release.version}'),
              ),
            ),
          ] else ...[
            Row(
              children: [
                const Icon(
                  Icons.check_circle_outline_rounded,
                  size: 16,
                  color: GhostColors.ready,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Up to date (v${info.fwMajor}.${info.fwMinor}) · ${asset.name}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.ready,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: (!_isBusy && !_loadingInfo && otaReady)
                    ? () => _downloadAndInstallRelease(release)
                    : null,
                child: Text('Reinstall v${release.version}'),
              ),
            ),
          ],
        ],
      );
    }

    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: _isBusy ? null : _openGithubSourceDialog,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              const Icon(Icons.cloud_sync_rounded, size: 18),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  'GitHub Releases (${ctrl.settings.githubRepo})',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (ctrl.settings.githubRepoPrivate) ...[
                                const SizedBox(width: 6),
                                Icon(
                                  Icons.lock_outline_rounded,
                                  size: 14,
                                  color: ctrl.hasGithubToken
                                      ? GhostColors.ready
                                      : GhostColors.textSecondary,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'GitHub source settings',
                      visualDensity: VisualDensity.compact,
                      onPressed: _isBusy ? null : _openGithubSourceDialog,
                      icon: const Icon(Icons.settings_outlined, size: 19),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: bodyContent,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          SwitchListTile(
            dense: true,
            title: const Text(
              'Auto-check GitHub releases',
              style: TextStyle(fontSize: 13),
            ),
            value: ctrl.settings.autoCheckUpdates,
            onChanged: _isBusy
                ? null
                : (v) async {
                    await ctrl.updateSettings(
                      ctrl.settings.copyWith(autoCheckUpdates: v),
                    );
                    if (v) {
                      unawaited(ctrl.checkLatestFirmwareRelease(silent: true));
                    }
                  },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final paired = ctrl.pairedDevices;
        final activeTransferred = _downloading ? _downloadReceived : _sentBytes;
        final activeTotal = _downloading ? _downloadTotal : _totalBytes;
        final progress = activeTotal > 0
            ? (activeTransferred / activeTotal).clamp(0.0, 1.0)
            : 0.0;
        final canFlashLocal = !_isBusy &&
            !_loadingInfo &&
            (_info?.otaSupported ?? false) &&
            _fileBytes != null;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Firmware Update (OTA)'),
            actions: [
              IconButton(
                tooltip: 'Refresh',
                onPressed: (_loadingInfo || _isBusy || ctrl.checkingRelease)
                    ? null
                    : () => _refreshAll(forceRelease: true),
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          body: paired.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'Pair a GHOST Dongle first to inspect or update its firmware over BLE.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: GhostColors.textSecondary),
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (paired.length > 1) ...[
                      DropdownButtonFormField<String>(
                        initialValue: _selectedDeviceId,
                        decoration:
                            const InputDecoration(labelText: 'Target Dongle'),
                        items: paired
                            .map(
                              (d) => DropdownMenuItem(
                                value: d.id,
                                child: Text(d.displayName),
                              ),
                            )
                            .toList(),
                        onChanged: (_loadingInfo || _isBusy)
                            ? null
                            : (v) {
                                if (v == null) return;
                                setState(() => _selectedDeviceId = v);
                                _refreshInfo();
                              },
                      ),
                      const SizedBox(height: 12),
                    ],
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: _loadingInfo
                            ? const Row(
                                children: [
                                  SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  ),
                                  SizedBox(width: 12),
                                  Text('Querying dongle partition layout...'),
                                ],
                              )
                            : _info == null
                                ? const Text(
                                    'Tap Refresh to read firmware and OTA slot info.',
                                    style: TextStyle(
                                      color: GhostColors.textSecondary,
                                    ),
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Firmware v${_info!.fwMajor}.${_info!.fwMinor} · ${_info!.boardName}',
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        _info!.otaSupported
                                            ? 'Dual-slot OTA ready · Active slot: ${_info!.slotName} · Max image: ${_fmtBytes(_info!.maxSlotSize)}'
                                            : 'OTA partition table not found on dongle.',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: _info!.otaSupported
                                              ? GhostColors.textSecondary
                                              : GhostColors.warning,
                                        ),
                                      ),
                                      if (!_info!.otaSupported) ...[
                                        const SizedBox(height: 8),
                                        const Text(
                                          'Flash the dongle once over USB with partitions.csv (espflash) to enable wireless BLE OTA updates.',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: GhostColors.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _buildGitHubReleaseCard(ctrl),
                    const SizedBox(height: 14),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Manual Firmware File (.bin)',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _fileName == null
                                  ? 'Offline fallback: select a local espflash save-image .bin matching ${_info?.boardName ?? 'your board'}.'
                                  : '$_fileName (${_fmtBytes(_fileBytes!.length)})',
                              style: const TextStyle(
                                fontSize: 12,
                                color: GhostColors.textSecondary,
                              ),
                            ),
                            if (_sha256Hex != null) ...[
                              const SizedBox(height: 6),
                              Text(
                                'SHA-256: ${_sha256Hex!.substring(0, 16)}…${_sha256Hex!.substring(_sha256Hex!.length - 8)}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                  color: GhostColors.textSecondary,
                                ),
                              ),
                            ],
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: _isBusy ? null : _pickFirmware,
                                    icon: const Icon(
                                      Icons.folder_open_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Select .bin'),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: FilledButton.icon(
                                    onPressed:
                                        canFlashLocal ? _startFlash : null,
                                    icon: const Icon(
                                      Icons.system_update_alt_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Flash via BLE'),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_isBusy) ...[
                      const SizedBox(height: 14),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    _downloading
                                        ? 'Downloading ${(progress * 100).toStringAsFixed(1)}%'
                                        : 'Flashing via BLE ${(progress * 100).toStringAsFixed(1)}%',
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    '${_fmtBytes(activeTransferred)} / ${_fmtBytes(activeTotal)} · ${_speedLabel(activeTransferred)}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: GhostColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              LinearProgressIndicator(
                                value: activeTotal > 0 ? progress : null,
                              ),
                              const SizedBox(height: 10),
                              Align(
                                alignment: Alignment.centerRight,
                                child: TextButton(
                                  onPressed: _cancelRequested
                                      ? null
                                      : () => setState(
                                            () => _cancelRequested = true,
                                          ),
                                  child: Text(
                                    _cancelRequested
                                        ? 'Cancelling...'
                                        : 'Cancel',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (_doneMessage != null) ...[
                      const SizedBox(height: 14),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.check_circle_outline_rounded,
                                color: GhostColors.ready,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _doneMessage!,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Text(
                            _error!,
                            style: const TextStyle(
                              fontSize: 12,
                              color: GhostColors.danger,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}
