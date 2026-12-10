import 'package:flutter/material.dart';

import '../../hid/keymap.dart';
import '../../main.dart';

/// Adaptive monochrome keyboard layout picker:
/// - 1..3 enabled layouts: crisp single-line pill selector (no checkmark)
/// - 4+ enabled layouts: clean monochrome dropdown menu
class LayoutSelector extends StatelessWidget {
  const LayoutSelector({
    super.key,
    required this.layouts,
    required this.selectedId,
    required this.onChanged,
  });

  final List<KeyboardLayoutProfile> layouts;
  final String selectedId;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final activeId = layouts.any((l) => l.id == selectedId)
        ? selectedId
        : layouts.first.id;

    if (layouts.length > 3) {
      return DropdownButtonFormField<String>(
        initialValue: activeId,
        dropdownColor: GhostColors.surfaceHigh,
        decoration: const InputDecoration(
          contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
        items: layouts
            .map(
              (l) => DropdownMenuItem<String>(
                value: l.id,
                child: Text(
                  l.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
              ),
            )
            .toList(),
        onChanged: (val) {
          if (val != null) onChanged(val);
        },
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: GhostColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: GhostColors.border),
      ),
      child: Row(
        children: layouts.map((layout) {
          final isSelected = layout.id == activeId;
          return Expanded(
            child: GestureDetector(
              onTap: () => onChanged(layout.id),
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
                decoration: BoxDecoration(
                  color: isSelected
                      ? GhostColors.textPrimary
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Text(
                  layout.shortLabel,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                    color: isSelected
                        ? GhostColors.bg
                        : GhostColors.textSecondary,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}
