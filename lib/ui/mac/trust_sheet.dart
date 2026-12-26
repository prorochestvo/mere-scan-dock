import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../wsd/errors.dart';
import '../scanner_controller.dart';
import '../theme.dart';
import 'settings_snapshot.dart';

/// What a trust sheet shows: the scanner and the certificate fingerprints.
class TrustPrompt {
  const TrustPrompt({
    required this.kind,
    required this.scannerName,
    required this.address,
    required this.observedDigest,
    required this.storedDigest,
  });

  factory TrustPrompt.fromRequest(TrustRequest r) => TrustPrompt(
    kind: r.kind,
    scannerName: r.scannerName,
    address: r.address,
    observedDigest: r.observedDigest,
    storedDigest: r.storedDigest,
  );

  factory TrustPrompt.fromSnapshot(SettingsTrust t) => TrustPrompt(
    kind: t.kind,
    scannerName: t.scannerName,
    address: t.address,
    observedDigest: t.observedDigest,
    storedDigest: t.storedDigest,
  );

  final TrustKind kind;
  final String scannerName;
  final String address;
  final String observedDigest;
  final String? storedDigest;
}

/// Formats a SHA-256 digest of 64 hexadecimal characters as upper-case byte
/// pairs separated by colons, 16 pairs to a line. Any other text is returned
/// as it is.
String formatFingerprint(String digest) {
  if (!isCertificateDigest(digest)) return digest;
  final bytes = formatCertificateDigest(digest);
  const split = 16 * 3 - 1; // The colon after the sixteenth byte.
  return '${bytes.substring(0, split)}\n${bytes.substring(split + 1)}';
}

/// The certificate sheet of frames M8 and M9: a modal panel at the top of the
/// window. [onDecision] gets true to trust the certificate and false to
/// refuse it. Escape refuses. Return refuses a changed certificate and trusts
/// a first-use one, which is the primary button of the frame.
class TrustSheet extends StatelessWidget {
  const TrustSheet({super.key, required this.prompt, required this.onDecision});

  final TrustPrompt prompt;
  final ValueChanged<bool> onDecision;

  bool get _changed => prompt.kind == TrustKind.changed;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final title = _changed
        ? 'The certificate of "${prompt.scannerName}" changed'
        : 'Trust the certificate of "${prompt.scannerName}"?';
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            onDecision(false),
        const SingleActivator(LogicalKeyboardKey.enter): () =>
            onDecision(!_changed),
        const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
            onDecision(!_changed),
      },
      child: FocusScope(
        autofocus: true,
        child: Focus(
          autofocus: true,
          child: Stack(
            children: [
              const ModalBarrier(dismissible: false, color: Color(0x66000000)),
              Align(
                alignment: Alignment.topCenter,
                child: Semantics(
                  key: const Key('trust-sheet'),
                  scopesRoute: true,
                  explicitChildNodes: true,
                  label: title,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Material(
                      color: colors.paper,
                      elevation: 8,
                      shape: RoundedRectangleBorder(
                        side: BorderSide(color: colors.line),
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(12),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: _content(context, colors, title),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, ScanColors colors, String title) {
    final body = _changed
        ? 'The app did not connect. A firmware update or a reset can change '
              'the certificate. Another device at this address can too.'
        : 'The scanner at ${prompt.address} uses a self-signed certificate. '
              'Compare this fingerprint with the one on the scanner\'s web '
              'page or report.';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Icon(
                _changed ? Icons.warning_amber_rounded : Icons.lock_outline,
                color: _changed ? warnColor : accentColor,
                size: 26,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    body,
                    style: TextStyle(
                      color: colors.muted,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_changed) ...[
          _fingerprint(
            colors,
            'Trusted (SHA-256)',
            prompt.storedDigest ?? '',
            const Key('trust-stored'),
          ),
          const SizedBox(height: 8),
          _fingerprint(
            colors,
            'New (SHA-256)',
            prompt.observedDigest,
            const Key('trust-observed'),
          ),
        ] else ...[
          _fingerprint(
            colors,
            'SHA-256 fingerprint',
            prompt.observedDigest,
            const Key('trust-observed'),
          ),
          const SizedBox(height: 10),
          Text(
            'The app remembers this certificate for this scanner and warns '
            'you if it changes.',
            style: TextStyle(color: colors.muted, fontSize: 12.5),
          ),
        ],
        const SizedBox(height: 14),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 10,
          runSpacing: 8,
          children: _changed
              ? [
                  Semantics(
                    button: true,
                    label: 'Trust the new certificate and connect',
                    excludeSemantics: true,
                    child: FilledButton(
                      key: const Key('trust-approve'),
                      style: FilledButton.styleFrom(
                        backgroundColor: dangerColor,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => onDecision(true),
                      child: const Text('Trust New Certificate'),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: 'Do not connect. Keep the saved certificate',
                    excludeSemantics: true,
                    child: FilledButton(
                      key: const Key('trust-cancel'),
                      onPressed: () => onDecision(false),
                      child: const Text('Don\'t Connect'),
                    ),
                  ),
                ]
              : [
                  Semantics(
                    button: true,
                    label: 'Cancel. Save no certificate',
                    excludeSemantics: true,
                    child: OutlinedButton(
                      key: const Key('trust-cancel'),
                      onPressed: () => onDecision(false),
                      child: const Text('Cancel'),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: 'Trust the certificate and connect',
                    excludeSemantics: true,
                    child: FilledButton(
                      key: const Key('trust-approve'),
                      onPressed: () => onDecision(true),
                      child: const Text('Trust and Connect'),
                    ),
                  ),
                ],
        ),
      ],
    );
  }

  Widget _fingerprint(ScanColors colors, String label, String digest, Key key) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.sidebar,
        border: Border.all(color: colors.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                color: colors.muted,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Semantics(
              label: '$label: $digest',
              child: SelectableText(
                formatFingerprint(digest),
                key: key,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
