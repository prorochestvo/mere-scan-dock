import 'package:flutter/material.dart';

import '../scanner_controller.dart';
import '../scanner_store.dart';
import '../theme.dart';

/// The colour of the checkmark of the selected row for [state]: green when
/// ready, orange while connecting, red when not reachable, grey otherwise.
Color rowStateColor(ScannerRowState state, ScanColors colors) =>
    switch (state) {
      ScannerRowState.ready => okColor,
      ScannerRowState.connecting => warnColor,
      ScannerRowState.notReachable => dangerColor,
      ScannerRowState.notChecked || ScannerRowState.checking => colors.muted,
    };

String _stateText(ScannerRowState state) => switch (state) {
  ScannerRowState.ready => 'Ready',
  ScannerRowState.connecting => 'Connecting…',
  ScannerRowState.notReachable => 'Not reachable',
  ScannerRowState.checking => 'Checking…',
  ScannerRowState.notChecked => '',
};

/// The Scanners section of the sidebar (frames A–E of `mockup-v3.html`): the
/// saved scanners, or the two first-use actions when none is saved.
///
/// The selected row has a highlight and a checkmark in the state colour in
/// place of its dot. One click on another row selects it. While [lockReason]
/// is set, the other rows are disabled and the reason shows below the list.
class SidebarScanners extends StatelessWidget {
  const SidebarScanners({
    super.key,
    required this.scanners,
    required this.selectedId,
    required this.stateOf,
    required this.loaded,
    required this.lockReason,
    required this.onSelect,
    required this.onManage,
    required this.onFind,
    required this.onAddByAddress,
  });

  final List<SavedScanner> scanners;
  final String? selectedId;
  final ScannerRowState Function(String id) stateOf;

  /// True when the saved scanners are loaded. Before that the section is
  /// blank, so the empty state does not flash at start.
  final bool loaded;
  final String? lockReason;
  final ValueChanged<String> onSelect;
  final VoidCallback onManage;
  final VoidCallback onFind;
  final VoidCallback onAddByAddress;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'SCANNERS',
                  style: TextStyle(
                    color: colors.muted,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
              IconButton(
                key: const Key('scanners-gear'),
                tooltip: 'Open the Scanners window',
                onPressed: onManage,
                iconSize: 16,
                color: colors.muted,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 24,
                  height: 24,
                ),
                icon: const Icon(Icons.settings_outlined),
              ),
            ],
          ),
        ),
        if (!loaded)
          const SizedBox.shrink()
        else if (scanners.isEmpty)
          _empty(colors)
        else ...[
          for (final scanner in scanners) _row(context, colors, scanner),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const Key('manage-scanners'),
              onPressed: onManage,
              child: const Text('Manage Scanners…'),
            ),
          ),
          if (lockReason != null)
            Text(
              lockReason!,
              key: const Key('scanner-locked'),
              style: TextStyle(
                color: colors.muted,
                fontSize: 11.5,
                height: 1.35,
              ),
            ),
        ],
      ],
    );
  }

  Widget _empty(ScanColors colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'No saved scanners.',
        key: const Key('scanners-empty'),
        style: TextStyle(color: colors.muted, fontSize: 12.5),
      ),
      const SizedBox(height: 10),
      FilledButton(
        key: const Key('find-scanners'),
        onPressed: onFind,
        child: const Text('Find Scanners…'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('add-by-address'),
        onPressed: onAddByAddress,
        child: const Text('Add by Address…'),
      ),
    ],
  );

  Widget _row(BuildContext context, ScanColors colors, SavedScanner scanner) {
    final selected = scanner.id == selectedId;
    final state = selected ? stateOf(scanner.id) : ScannerRowState.notChecked;
    final disabled = !selected && lockReason != null;
    final stateText = selected ? _stateText(state) : '';
    final sub = stateText.isEmpty
        ? scanner.address
        : '$stateText · ${scanner.address}';
    final color = rowStateColor(state, colors);
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      enabled: !disabled,
      label: '${scanner.displayName}, $sub',
      excludeSemantics: true,
      onTap: disabled ? null : () => onSelect(scanner.id),
      child: Opacity(
        opacity: disabled ? 0.5 : 1,
        child: Material(
          key: Key('scanner-row-${scanner.id}'),
          color: selected
              ? accentColor.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: disabled ? null : () => onSelect(scanner.id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 18,
                    child: Center(
                      child: selected
                          ? Icon(
                              Icons.check,
                              key: Key('scanner-tick-${scanner.id}'),
                              size: 16,
                              color: color,
                            )
                          : DecoratedBox(
                              key: Key('scanner-dot-${scanner.id}'),
                              decoration: BoxDecoration(
                                color: colors.muted.withValues(alpha: 0.6),
                                shape: BoxShape.circle,
                              ),
                              child: const SizedBox(width: 8, height: 8),
                            ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          scanner.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: colors.muted, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
