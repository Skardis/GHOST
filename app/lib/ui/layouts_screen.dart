import 'package:flutter/material.dart';

import '../hid/xkb_parser.dart';
import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../state/app_controller.dart';

class LayoutsScreen extends StatefulWidget {
  const LayoutsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<LayoutsScreen> createState() => _LayoutsScreenState();
}

class _LayoutsScreenState extends State<LayoutsScreen> {
  Future<void> _downloadXkbDialog() async {
    final codeCtrl = TextEditingController();
    String? xkbSource;
    List<XkbVariantInfo> variants = const [];
    String? selectedVariant;
    var loading = false;
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> fetch() async {
            final query = codeCtrl.text.trim();
            if (query.isEmpty) return;
            setDialogState(() {
              loading = true;
              error = null;
            });
            try {
              final src = await LayoutImportService.fetchXkbSource(query);
              final list = XkbParser.listVariants(src);
              if (list.isEmpty) {
                throw const FormatException('No variants found in XKB file');
              }
              setDialogState(() {
                xkbSource = src;
                variants = list;
                selectedVariant = list
                    .firstWhere(
                      (v) => v.id == 'basic',
                      orElse: () => list.first,
                    )
                    .id;
              });
            } catch (e) {
              setDialogState(() => error = e.toString());
            } finally {
              setDialogState(() => loading = false);
            }
          }

          return AlertDialog(
            title: const Text('Download XKB Layout'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Fetches real Linux XKB keyboard definitions from upstream xkeyboard-config.',
                    style: TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: codeCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Layout code or URL',
                            hintText: 'pl, fr, hu, se, ch, cz...',
                          ),
                          onSubmitted: (_) => fetch(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: loading ? null : fetch,
                        child: loading
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Text('Fetch'),
                      ),
                    ],
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      error!,
                      style: const TextStyle(
                        color: GhostColors.danger,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  if (variants.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    DropdownButtonFormField<String>(
                      initialValue: selectedVariant,
                      isExpanded: true,
                      dropdownColor: GhostColors.surfaceHigh,
                      decoration: const InputDecoration(labelText: 'Variant'),
                      items: variants
                          .map(
                            (v) => DropdownMenuItem(
                              value: v.id,
                              child: Text(
                                '${v.displayName} (${v.id})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setDialogState(() => selectedVariant = v),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              if (xkbSource != null && selectedVariant != null)
                FilledButton(
                  onPressed: () async {
                    final code = codeCtrl.text.trim().toLowerCase();
                    final vInfo = variants.firstWhere(
                      (v) => v.id == selectedVariant,
                    );
                    final safeCode = code.startsWith('http')
                        ? Uri.parse(code).pathSegments.last
                        : code;
                    final id = 'xkb_${safeCode}_${vInfo.id}';
                    final short = safeCode.toUpperCase();
                    final profile = XkbParser.parse(
                      xkbSource!,
                      id: id,
                      name: vInfo.displayName,
                      shortLabel: short.length > 8 ? short.substring(0, 8) : short,
                      variant: vInfo.id,
                      sourceLabel: 'XKB ($safeCode:${vInfo.id})',
                    );
                    await widget.controller.addOrReplaceCustomLayout(profile);
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                  child: const Text('Add Layout'),
                ),
            ],
          );
        },
      ),
    );
    codeCtrl.dispose();
  }

  Future<void> _importJsonDialog() async {
    final jsonCtrl = TextEditingController(
      text: LayoutImportService.exampleJsonTemplate(),
    );
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Import Custom JSON Layout'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Pairs are [modifier, hid_keycode] (0=none, 2=Shift, 64=AltGr).',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: jsonCtrl,
                  maxLines: 10,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    error!,
                    style: const TextStyle(
                      color: GhostColors.danger,
                      fontSize: 12,
                    ),
                  ),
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
              onPressed: () async {
                try {
                  final profile = LayoutImportService.parseCustomJson(
                    jsonCtrl.text,
                  );
                  await widget.controller.addOrReplaceCustomLayout(profile);
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setDialogState(() => error = e.toString());
                }
              },
              child: const Text('Import'),
            ),
          ],
        ),
      ),
    );
    jsonCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.t('layouts_title'))),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final ctrl = widget.controller;
          final enabledIds = ctrl.settings.enabledLayoutIds;
          final all = ctrl.allLayouts;

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _downloadXkbDialog,
                      icon: const Icon(Icons.download_rounded, size: 18),
                      label: const Text('Download XKB'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _importJsonDialog,
                      icon: const Icon(Icons.code_rounded, size: 18),
                      label: const Text('Custom JSON'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                enabledIds.length <= 3
                    ? 'Active: ${enabledIds.length} (shown as pill bar). Select 4+ to switch to dropdown.'
                    : 'Active: ${enabledIds.length} (shown as dropdown menu on main screen).',
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 16),
              for (final layout in all) ...[
                Card(
                  child: CheckboxListTile(
                    value: enabledIds.contains(layout.id),
                    onChanged: (_) => ctrl.toggleLayoutEnabled(layout.id),
                    title: Text(
                      layout.name,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    subtitle: Text(
                      layout.isBuiltIn
                          ? 'Built-in · ${layout.shortLabel}'
                          : '${layout.sourceLabel ?? "Custom JSON"} · ${layout.map.length} chars',
                      style: const TextStyle(
                        fontSize: 12,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                    secondary: layout.isBuiltIn
                        ? null
                        : IconButton(
                            tooltip: 'Delete layout',
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => ctrl.removeCustomLayout(layout.id),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ],
          );
        },
      ),
    );
  }
}
