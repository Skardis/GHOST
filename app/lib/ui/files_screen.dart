import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../models/fido_drive.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../storage/fat_fs.dart';

class FilesScreen extends StatefulWidget {
  const FilesScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends State<FilesScreen> {
  List<FatFileEntry> _files = const [];
  bool _loadingFiles = false;

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _switchMode(DriveMode mode) async {
    try {
      await widget.controller.setDriveMode(
        mode,
        diskSizeMb: widget.controller.settings.directWifiCapacityMb,
      );
      if (mode != DriveMode.off) {
        await _refreshFiles();
      } else {
        setState(() => _files = const []);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Drive switch failed: $e')),
      );
    }
  }

  Future<void> _refreshFiles() async {
    setState(() => _loadingFiles = true);
    try {
      final list = await widget.controller.listActiveDriveFiles();
      if (mounted) {
        setState(() => _files = list);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not read files: $e')),
      );
    } finally {
      if (mounted) setState(() => _loadingFiles = false);
    }
  }

  Future<void> _uploadFromPhone() async {
    try {
      final picked = await NativeBridge.pickFile();
      if (picked == null) return;
      setState(() => _loadingFiles = true);
      await widget.controller.uploadDriveFile(picked.name, picked.bytes);
      await _refreshFiles();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Uploaded ${picked.name}')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingFiles = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Upload failed: $e')),
      );
    }
  }

  Future<void> _downloadToPhone(FatFileEntry entry) async {
    try {
      setState(() => _loadingFiles = true);
      final bytes = await widget.controller.downloadDriveFile(entry);
      final saved = await NativeBridge.saveFile(entry.name, bytes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            saved ? 'Saved ${entry.name}' : 'Save cancelled',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Download failed: $e')),
      );
    } finally {
      if (mounted) setState(() => _loadingFiles = false);
    }
  }

  Future<void> _deleteEntry(FatFileEntry entry) async {
    try {
      setState(() => _loadingFiles = true);
      await widget.controller.deleteDriveFile(entry);
      await _refreshFiles();
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingFiles = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Delete failed: $e')),
      );
    }
  }

  Future<void> _formatDrive() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Format USB Drive?'),
        content: const Text(
          'All files on the currently active virtual drive will be erased.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Format'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      setState(() => _loadingFiles = true);
      await widget.controller.formatActiveDrive();
      await _refreshFiles();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Drive formatted')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingFiles = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Format failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final state = ctrl.driveState;
        final currentMode = state?.mode ?? DriveMode.off;
        final bridge = ctrl.wifiBridge;
        final busy = ctrl.driveBusy || _loadingFiles;

        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            Text(
              context.l10n.t('files_title'),
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: GhostColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              height: 44,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: GhostColors.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: GhostColors.border),
              ),
              child: Row(
                children: [
                  _DriveModeButton(
                    label: context.l10n.t('files_mode_off'),
                    selected: currentMode == DriveMode.off,
                    onTap: busy ? null : () => _switchMode(DriveMode.off),
                  ),
                  _DriveModeButton(
                    label: '${context.l10n.t('files_mode_internal')} 1.25MB',
                    selected: currentMode == DriveMode.internalFlash,
                    onTap: busy
                        ? null
                        : () => _switchMode(DriveMode.internalFlash),
                  ),
                  _DriveModeButton(
                    label: '${context.l10n.t('files_mode_wifi')} [BETA]',
                    selected: false,
                    disabled: true,
                    onTap: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'Direct Wi-Fi is currently in progress [BETA] and temporarily disabled.',
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (ctrl.driveBusy) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'Switching drive mode...',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      TextButton(
                        onPressed: ctrl.cancelDriveSwitch,
                        child: const Text('Cancel'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (currentMode == DriveMode.off)
              const Card(
                child: Padding(
                  padding: EdgeInsets.all(14),
                  child: Text(
                    'Stealth mode: PC sees no USB flash drive. Choose "Internal 1.25MB" for small keys/docs via BLE. Direct Wi-Fi [BETA] is temporarily disabled while under development.',
                    style: TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                ),
              ),
            if (currentMode == DriveMode.directWifi) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: bridge.isConnected
                                  ? GhostColors.ready
                                  : GhostColors.warning,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              bridge.isConnected
                                  ? 'Phone Disk Mounted on PC (${(state?.sizeMb ?? 0) > 0 ? state!.sizeMb : ctrl.settings.directWifiCapacityMb} MB)'
                                  : 'Wi-Fi Bridge Disconnected',
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (!bridge.isConnected && !ctrl.driveBusy)
                            TextButton(
                              onPressed: ctrl.reconnectWifiBridge,
                              child: const Text('Reconnect'),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Transferred · From PC: ${_formatBytes(bridge.bytesRx)} · To PC: ${_formatBytes(bridge.bytesTx)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                      if (state != null && state.ssid.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'AP: ${state.ssid} · PW: ${state.pass}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                  color: GhostColors.textSecondary,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Copy Wi-Fi Password',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.copy_rounded, size: 16),
                              onPressed: () {
                                Clipboard.setData(
                                  ClipboardData(text: state.pass),
                                );
                              },
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
            ],
            if (currentMode != DriveMode.off) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Text(
                    'Files on Drive',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: context.l10n.t('action_refresh'),
                    onPressed: busy ? null : _refreshFiles,
                    icon: const Icon(Icons.refresh_rounded, size: 19),
                  ),
                  IconButton(
                    tooltip: 'Format Drive',
                    onPressed: busy ? null : _formatDrive,
                    icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                  ),
                  const SizedBox(width: 4),
                  FilledButton.icon(
                    onPressed: busy ? null : _uploadFromPhone,
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.upload_file_rounded, size: 16),
                    label: const Text('Upload'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (busy)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else if (_files.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Center(
                      child: Text(
                        'Drive is empty. Drop files onto GHOST on PC or tap Upload.',
                        style: TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                )
              else
                ..._files.map(
                  (entry) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      child: ListTile(
                        leading: Icon(
                          entry.isDirectory
                              ? Icons.folder_outlined
                              : Icons.insert_drive_file_outlined,
                        ),
                        title: Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        subtitle: Text(
                          _formatBytes(entry.size),
                          style: const TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!entry.isDirectory)
                              IconButton(
                                tooltip: 'Save to Phone',
                                icon: const Icon(Icons.download_rounded),
                                onPressed: () => _downloadToPhone(entry),
                              ),
                            IconButton(
                              tooltip: context.l10n.t('action_delete'),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                color: GhostColors.danger,
                              ),
                              onPressed: () => _deleteEntry(entry),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

class _DriveModeButton extends StatelessWidget {
  const _DriveModeButton({
    required this.label,
    required this.selected,
    required this.onTap,
    this.disabled = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final color = disabled
        ? GhostColors.textSecondary.withValues(alpha: 0.45)
        : (selected ? GhostColors.textPrimary : GhostColors.textSecondary);
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: double.infinity,
          decoration: BoxDecoration(
            color: selected ? GhostColors.surfaceHigh : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                color: color,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
