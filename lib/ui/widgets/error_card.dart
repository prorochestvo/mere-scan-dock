import 'package:flutter/material.dart';

import '../theme.dart';

/// A warning box with a title, a text and the recovery actions.
///
/// It shows Retry when [onRetry] is set and Dismiss otherwise. It adds
/// "Open Settings" when [onOpenSettings] is set.
class ErrorCard extends StatelessWidget {
  const ErrorCard({
    super.key,
    required this.title,
    required this.message,
    required this.onDismiss,
    this.onRetry,
    this.onOpenSettings,
    this.extraActions = const [],
  });

  final String title;
  final String message;
  final VoidCallback onDismiss;
  final VoidCallback? onRetry;
  final VoidCallback? onOpenSettings;

  /// More actions after the others, for example "Manage Scanners…".
  final List<Widget> extraActions;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final actions = <Widget>[
      if (onRetry != null)
        TextButton(onPressed: onRetry, child: const Text('Retry'))
      else
        TextButton(onPressed: onDismiss, child: const Text('Dismiss')),
      if (onOpenSettings != null)
        TextButton(
          onPressed: onOpenSettings,
          child: const Text('Open Settings'),
        ),
      ...extraActions,
    ];
    return Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.errorFill,
          border: Border.all(color: colors.errorLine),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: DefaultTextStyle.merge(
            style: TextStyle(
              color: colors.errorText,
              fontSize: 12.5,
              height: 1.4,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 3),
                Text(message),
                const SizedBox(height: 4),
                Wrap(spacing: 8, children: actions),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
