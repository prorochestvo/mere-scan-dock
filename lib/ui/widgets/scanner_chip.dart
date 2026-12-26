import 'package:flutter/material.dart';

import '../theme.dart';

/// State shown by [ScannerChip].
enum ScannerState {
  noScanner,
  notConnected,
  connecting,
  ready,
  scanning,
  notReachable,
}

/// A dot and a text that tell the state of the scanner connection.
class ScannerChip extends StatelessWidget {
  const ScannerChip({super.key, required this.state, this.name});

  final ScannerState state;

  /// The scanner name, or the host when the name is unknown.
  final String? name;

  static Color dotColor(ScannerState state, ScanColors colors) =>
      switch (state) {
        ScannerState.noScanner => colors.muted.withValues(alpha: 0.5),
        ScannerState.notConnected => colors.muted,
        ScannerState.connecting => warnColor,
        ScannerState.ready => okColor,
        ScannerState.scanning => accentColor,
        ScannerState.notReachable => dangerColor,
      };

  static String label(ScannerState state, String? name) {
    final label = switch (state) {
      ScannerState.noScanner => 'No scanner',
      ScannerState.notConnected => 'Not connected',
      ScannerState.connecting => 'Connecting',
      ScannerState.ready => 'Ready',
      ScannerState.scanning => 'Scanning',
      ScannerState.notReachable => 'Not reachable',
    };
    if (name == null ||
        name.isEmpty ||
        state == ScannerState.notConnected ||
        state == ScannerState.noScanner) {
      return label;
    }
    return '$name · $label';
  }

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final color = dotColor(state, colors);
    final text = label(state, name);
    return Semantics(
      label: 'Scanner: $text',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.paper,
          border: Border.all(color: colors.line),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.18),
                      spreadRadius: 3,
                    ),
                  ],
                ),
                child: const SizedBox(width: 8, height: 8),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  text,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
