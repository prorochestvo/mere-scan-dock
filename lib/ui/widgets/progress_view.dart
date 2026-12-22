import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../scan_progress.dart';
import '../theme.dart';

/// Scan progress as a bar (macOS) or a ring (iOS) with the status text.
///
/// The indicator is indeterminate when the progress has no fraction.
class ProgressView extends StatelessWidget {
  const ProgressView({super.key, required this.progress, this.ring = false});

  final ScanProgress progress;

  /// Draws a ring with the percent inside instead of a bar.
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final text = formatProgress(progress);
    final fraction = progress.fraction;
    final colors = scanColors(context);
    if (ring) {
      return Semantics(
        label: text,
        excludeSemantics: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 118,
              height: 118,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.expand(
                    child: CircularProgressIndicator(
                      value: fraction,
                      strokeWidth: 9,
                      color: accentColor,
                      backgroundColor: colors.line,
                    ),
                  ),
                  if (fraction != null)
                    Text(
                      '${(fraction * 100).floor()}%',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                      ),
                    )
                  else
                    const CupertinoActivityIndicator(),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(text, style: TextStyle(color: colors.muted, fontSize: 12.5)),
          ],
        ),
      );
    }
    return Semantics(
      label: text,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 180,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 5,
                color: accentColor,
                backgroundColor: colors.line,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Text(text, style: TextStyle(color: colors.muted, fontSize: 12)),
        ],
      ),
    );
  }
}
