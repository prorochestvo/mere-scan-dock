import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../scan_session.dart';
import '../scanner_controller.dart';
import '../scanner_store.dart';
import '../theme.dart';
import '../widgets/error_card.dart';
import '../widgets/page_strip.dart';
import '../widgets/page_viewer.dart';
import '../widgets/progress_view.dart';
import '../widgets/scanner_chip.dart';
import 'export_sheet.dart';
import 'settings_sheet.dart';
import 'scanners_page.dart';
import '../../wsd/errors.dart'
    show formatCertificateDigest, isCertificateDigest;
import '../mac/trust_sheet.dart' show TrustPrompt, formatFingerprint;

/// Opens [uri]; returns false when it could not be opened.
typedef UriLauncher = Future<bool> Function(Uri uri);

/// The URL that opens the Settings page of the app on iOS
/// (`UIApplication.openSettingsURLString`).
final Uri appSettingsUri = Uri.parse('app-settings:');

/// The text under the progress ring while a scan runs.
const keepAppOpenText =
    'Keep the app open. The scan stops if you leave the app; scanned pages '
    'stay.';

Future<bool> _launch(Uri uri) => launchUrl(uri);

/// The iPhone layout of the sketch: pages, one Scan button, sheets for
/// settings and export.
class IosScanScreen extends StatefulWidget {
  const IosScanScreen({
    super.key,
    required this.session,
    required this.controller,
    this.exportKey,
    this.launcher = _launch,
  });

  final ScanSession session;
  final ScannerController controller;

  /// Key of the Export button. The share sheet anchors to its render box.
  final GlobalKey? exportKey;

  /// Opens the Settings page for "Open Settings". Tests inject a fake.
  final UriLauncher launcher;

  @override
  State<IosScanScreen> createState() => _IosScanScreenState();
}

class _IosScanScreenState extends State<IosScanScreen> {
  final GlobalKey _pillKey = GlobalKey();

  /// The status serial of the error the user dismissed; the card stays
  /// hidden for that error only.
  int? _dismissed;
  Route<void>? _scannersRoute;
  Route<bool>? _trustRoute;
  TrustRequest? _shownTrust;
  final Set<TrustRequest> _presentedTrust = Set.identity();
  bool _routeSyncScheduled = false;

  ScanSession get _s => widget.session;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_scannersChanged);
  }

  void _scannersChanged() {
    if (_routeSyncScheduled) return;
    _routeSyncScheduled = true;
    scheduleMicrotask(() {
      _routeSyncScheduled = false;
      if (mounted) {
        _syncScannersRoute();
        _syncTrustPrompt();
      }
    });
  }

  void _syncScannersRoute() {
    final navigator = Navigator.of(context, rootNavigator: true);
    if (widget.controller.scannersRequested) {
      if (_scannersRoute != null || !mounted) return;
      final route = MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => ScannersPage(
          session: _s,
          controller: widget.controller,
          launcher: widget.launcher,
        ),
      );
      _scannersRoute = route;
      unawaited(
        navigator.push(route).whenComplete(() {
          if (!mounted) return;
          _scannersRoute = null;
          if (widget.controller.scannersRequested) {
            widget.controller.dismissScanners();
          }
        }),
      );
    } else {
      final route = _scannersRoute;
      _scannersRoute = null;
      if (route != null && route.isActive) navigator.removeRoute(route);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_scannersChanged);
    widget.controller.cancelTrustRequests(null);
    super.dispose();
  }

  void _syncTrustPrompt() {
    final request = widget.controller.trustRequest;
    if (request == null || request.owner != null) {
      _removeTrustRoute();
      return;
    }
    if (identical(request, _shownTrust)) return;
    if (_trustRoute != null) _removeTrustRoute();
    if (_presentedTrust.contains(request)) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    final prompt = TrustPrompt.fromRequest(request);
    _shownTrust = request;
    _presentedTrust.add(request);
    final route = CupertinoDialogRoute<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) => _trustDialog(context, request, prompt),
    );
    _trustRoute = route;
    unawaited(
      navigator.push(route).then((approved) {
        if (approved ?? false) {
          request.approve();
        } else {
          request.decline();
        }
        if (identical(_trustRoute, route)) {
          _trustRoute = null;
          _shownTrust = null;
        }
      }),
    );
  }

  void _removeTrustRoute() {
    final route = _trustRoute;
    if (route != null && route.isActive) {
      Navigator.of(context, rootNavigator: true).removeRoute(route);
    }
    _trustRoute = null;
    _shownTrust = null;
  }

  Widget _trustDialog(
    BuildContext context,
    TrustRequest request,
    TrustPrompt prompt,
  ) {
    final changed = request.kind == TrustKind.changed;
    final theme = Theme.of(context);
    final colors = scanColors(context);
    final observed = formatFingerprint(prompt.observedDigest);
    final stored = prompt.storedDigest == null
        ? null
        : _shortFingerprint(prompt.storedDigest!);
    Widget fingerprint(String label, String value, Key key) => Semantics(
      label: '$label fingerprint: ${value.replaceAll('\n', ' ')}',
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: colors.paper,
          border: Border.all(color: colors.line),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            SelectableText(
              value,
              key: key,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurface,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      ),
    );
    return CupertinoAlertDialog(
      title: Text(
        changed ? 'Certificate changed' : 'Trust "${prompt.scannerName}"?',
      ),
      content: SingleChildScrollView(
        child: Column(
          children: [
            const SizedBox(height: 8),
            Text(
              changed
                  ? 'The certificate of "${prompt.scannerName}" is not the trusted one. The app did not connect.'
                  : '${prompt.address} uses a self-signed certificate. Compare the fingerprint with the one on the scanner\'s web page or report.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            if (changed && stored != null) ...[
              fingerprint('Trusted', stored, const Key('trust-stored')),
              const SizedBox(height: 8),
            ],
            fingerprint(
              changed ? 'New' : 'SHA-256',
              observed,
              const Key('trust-observed'),
            ),
          ],
        ),
      ),
      actions: changed
          ? [
              CupertinoDialogAction(
                key: const Key('trust-cancel'),
                isDefaultAction: true,
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Don\'t Connect'),
              ),
              CupertinoDialogAction(
                key: const Key('trust-approve'),
                isDestructiveAction: true,
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Trust New Certificate'),
              ),
            ]
          : [
              CupertinoDialogAction(
                key: const Key('trust-approve'),
                isDefaultAction: true,
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Trust and Connect'),
              ),
              CupertinoDialogAction(
                key: const Key('trust-cancel'),
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
            ],
    );
  }

  String _shortFingerprint(String digest) {
    if (!isCertificateDigest(digest)) return digest;
    final bytes = formatCertificateDigest(digest).split(':');
    return '${bytes.take(8).join(':')}:…:${bytes.skip(29).join(':')}';
  }

  Future<void> _openSettings() async {
    try {
      await widget.launcher(appSettingsUri);
    } on Object {
      // The card text names the Settings path; nothing else to do.
    }
  }

  Future<void> _newDocument() async {
    if (_s.pageCount == 0) {
      _s.newDocument();
      return;
    }
    final sure = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: const Text('Start a new document?'),
        content: Text(
          'This removes ${_s.pageCount} '
          '${_s.pageCount == 1 ? 'page' : 'pages'}.',
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          CupertinoDialogAction(
            key: const Key('new-confirm'),
            isDestructiveAction: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('New Document'),
          ),
        ],
      ),
    );
    if (sure ?? false) _s.newDocument();
  }

  Future<void> _export() async {
    final options = await showExportSheet(
      context,
      documentName: _s.documentName,
      canSelectPage: _s.selectedPage != null,
    );
    if (options != null) unawaited(_s.export(options));
  }

  void _removePage(int index) {
    final pages = _s.pages;
    if (index < 0 || index >= pages.length) return;
    evictPageImage(pages[index].file);
    _s.removePage(index);
  }

  void _openScanSettings() => showSettingsSheet(
    context,
    session: _s,
    controller: widget.controller,
    onOpenScanners: _openScanners,
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _s,
      builder: (context, _) {
        final colors = scanColors(context);
        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
          body: SafeArea(
            child: Column(
              children: [
                _header(),
                _pill(colors),
                _errorCard(),
                Expanded(child: _stage(colors)),
                if (_s.capabilities != null || _s.pageCount > 0) _strip(),
                _caption(colors),
                _bottomBar(),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _header() {
    final canNew = _s.pageCount > 0;
    final canEdit =
        _s.phase == SessionPhase.ready || _s.phase == SessionPhase.disconnected;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              'Scan',
              style: TextStyle(fontSize: 34, fontWeight: FontWeight.bold),
            ),
          ),
          if (canNew)
            TextButton(
              key: const Key('new-document'),
              onPressed: canEdit ? _newDocument : null,
              child: const Text('New'),
            ),
          IconButton(
            key: const Key('settings-button'),
            tooltip: 'Scan settings',
            icon: const Icon(CupertinoIcons.gear),
            onPressed: _openScanSettings,
          ),
        ],
      ),
    );
  }

  ScannerState get _scannerState => widget.controller.selected == null
      ? ScannerState.noScanner
      : switch (_s.phase) {
          SessionPhase.connecting => ScannerState.connecting,
          SessionPhase.scanning => ScannerState.scanning,
          SessionPhase.ready || SessionPhase.saving => ScannerState.ready,
          SessionPhase.disconnected =>
            _s.connectFailed
                ? ScannerState.notReachable
                : ScannerState.notConnected,
        };

  String? get _modeLine {
    final mode = _s.colorMode;
    final dpi = _s.resolution;
    if (mode == null || dpi == null) return null;
    return '${colorModeLabel(mode)} · $dpi dpi';
  }

  Widget _pill(ScanColors colors) {
    final line = _modeLine;
    return Padding(
      key: _pillKey,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Semantics(
        button: true,
        label: widget.controller.selected == null
            ? 'No scanner. Add a scanner.'
            : 'Scanner. Choose a scanner.',
        excludeSemantics: true,
        onTap: _pillTap,
        child: GestureDetector(
          key: const Key('scanner-pill'),
          behavior: HitTestBehavior.opaque,
          onTap: _pillTap,
          child: Row(
            children: [
              Flexible(
                child: ScannerChip(state: _scannerState, name: _s.scannerName),
              ),
              if (line != null) ...[
                const SizedBox(width: 10),
                Text(
                  line,
                  key: const Key('mode-line'),
                  style: TextStyle(color: colors.muted, fontSize: 12.5),
                ),
              ],
              const SizedBox(width: 4),
              Icon(CupertinoIcons.chevron_right, size: 14, color: colors.muted),
            ],
          ),
        ),
      ),
    );
  }

  void _pillTap() {
    if (widget.controller.selected == null) {
      _openScanners();
    } else {
      unawaited(_showScannerPicker());
    }
  }

  Future<void> _showScannerPicker() async {
    final selectedId = widget.controller.selectedScannerId;
    final lock = widget.controller.selectLockReason();
    final box = _pillKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final bottomRight = box.localToGlobal(
      box.size.bottomRight(Offset.zero),
      ancestor: overlay,
    );
    final result = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromPoints(topLeft, bottomRight),
        Offset.zero & overlay.size,
      ),
      items: [
        for (final scanner in widget.controller.scanners)
          PopupMenuItem<String>(
            key: Key('picker-${scanner.id}'),
            value: scanner.id,
            enabled: lock == null || scanner.id == selectedId,
            child: _pickerItem(scanner, scanner.id == selectedId),
          ),
        const PopupMenuDivider(),
        if (lock != null)
          PopupMenuItem<String>(
            key: const Key('picker-lock'),
            enabled: false,
            child: Text(
              lock,
              style: TextStyle(color: scanColors(context).muted),
            ),
          ),
        PopupMenuItem<String>(
          key: const Key('manage-scanners'),
          value: '__manage__',
          child: const Row(
            children: [
              Expanded(child: Text('Manage Scanners…')),
              Icon(CupertinoIcons.gear, size: 16),
            ],
          ),
        ),
      ],
    );
    if (!mounted || result == null) return;
    if (result == '__manage__') {
      _openScanners();
      return;
    }
    if (result == selectedId) return;
    try {
      await widget.controller.select(result);
    } on ScannerChangeBlocked {
      // The current lock text remains visible in the menu.
    } on ScannerStoreWriteException {
      // The controller publishes its write error to the status line.
    }
  }

  Widget _pickerItem(SavedScanner scanner, bool selected) {
    final colors = scanColors(context);
    final rowState = widget.controller.rowState(scanner.id);
    final state = switch (rowState) {
      ScannerRowState.notChecked => ScannerState.notConnected,
      ScannerRowState.checking ||
      ScannerRowState.connecting => ScannerState.connecting,
      ScannerRowState.ready => ScannerState.ready,
      ScannerRowState.notReachable => ScannerState.notReachable,
    };
    final stateText = switch (rowState) {
      ScannerRowState.notChecked => 'Not checked',
      ScannerRowState.checking => 'Checking',
      ScannerRowState.connecting => 'Connecting',
      ScannerRowState.ready => 'Ready',
      ScannerRowState.notReachable => 'Not reachable',
    };
    return Row(
      children: [
        Icon(
          selected ? CupertinoIcons.check_mark : null,
          size: 17,
          color: ScannerChip.dotColor(state, colors),
        ),
        const SizedBox(width: 8),
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: ScannerChip.dotColor(state, colors),
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                scanner.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                stateText,
                style: TextStyle(color: colors.muted, fontSize: 12),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _openScanners() {
    widget.controller.requestScanners();
    _routeSyncScheduled = false;
    _syncScannersRoute();
  }

  Widget _errorCard() {
    final selected = widget.controller.selected;
    final unreachable = selected != null && _s.connectFailed;
    if ((!_s.statusIsError && !unreachable) || _s.statusSerial == _dismissed) {
      return const SizedBox.shrink();
    }
    final denied = _s.localNetworkDenied;
    final certificate = _s.status.toLowerCase().contains('certificate');
    final message = unreachable && !denied && !certificate
        ? '"${selected.displayName}" does not answer. Check that it is on and on the same Wi-Fi network.'
        : _s.status;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: ErrorCard(
        key: const Key('error-card'),
        title: denied
            ? 'Local network access may be denied'
            : unreachable
            ? 'Cannot reach the scanner'
            : 'Something went wrong',
        message: message,
        onDismiss: () => setState(() => _dismissed = _s.statusSerial),
        onRetry: denied
            ? (_s.canRetry ? () => unawaited(_s.retry()) : null)
            : unreachable
            ? () => unawaited(_s.connect())
            : (_s.canRetry ? () => unawaited(_s.retry()) : null),
        onOpenSettings: denied ? () => unawaited(_openSettings()) : null,
        extraActions: [
          if (unreachable && !denied)
            TextButton(
              key: const Key('choose-scanner'),
              onPressed: () => unawaited(_showScannerPicker()),
              child: const Text('Choose Scanner'),
            ),
        ],
      ),
    );
  }

  Widget _stage(ScanColors colors) {
    final progress = _s.progress;
    if (_s.phase == SessionPhase.scanning && progress != null) {
      final preview = _s.scanKind == ScanKind.preview;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ProgressView(progress: progress, ring: true),
              const SizedBox(height: 16),
              Text(
                preview
                    ? 'Scanning a preview'
                    : 'Scanning page ${_s.pageCount + 1}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              Text(
                keepAppOpenText,
                key: const Key('keep-open'),
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.muted, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                key: const Key('cancel-scan'),
                onPressed: _s.cancel,
                child: const Text('Cancel'),
              ),
            ],
          ),
        ),
      );
    }
    final pages = _s.pages;
    final previewPage = _s.previewPage;
    final selected = _s.selectedPage;
    final Widget content;
    if (previewPage != null) {
      content = PageViewer(
        key: const Key('viewer-preview'),
        file: previewPage.file,
        quarterTurns: previewPage.quarterTurns,
        previewDpi: _s.resolutions.isEmpty ? null : _s.resolutions.first,
      );
    } else if (selected != null && selected < pages.length) {
      final page = pages[selected];
      content = Stack(
        children: [
          Positioned.fill(
            child: PageViewer(
              key: const Key('viewer-page'),
              file: page.file,
              quarterTurns: page.quarterTurns,
            ),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: IconButton.filledTonal(
              key: const Key('rotate'),
              tooltip: 'Rotate',
              icon: const Icon(Icons.rotate_right),
              onPressed: () => _s.rotate(selected),
            ),
          ),
        ],
      );
    } else if (widget.controller.selected == null && _s.pageCount == 0) {
      content = Column(
        key: const Key('empty-stage'),
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(CupertinoIcons.viewfinder, size: 42, color: colors.muted),
          const SizedBox(height: 14),
          const Text(
            'No scanner yet',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(
            'Find a scanner on this network or enter its address.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.muted),
          ),
          const SizedBox(height: 14),
          FilledButton(
            key: const Key('add-scanner'),
            onPressed: _openScanners,
            child: const Text('Add Scanner'),
          ),
        ],
      );
    } else {
      content = Text(
        _s.capabilities == null
            ? 'Connect a scanner to start.'
            : 'Place a sheet on the glass, then tap Scan.',
        key: const Key('empty-stage'),
        style: TextStyle(color: colors.muted),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Center(child: content),
    );
  }

  Widget _strip() {
    final pages = _s.pages;
    final scanningPage =
        _s.phase == SessionPhase.scanning && _s.scanKind == ScanKind.page;
    return PageStrip(
      items: [
        for (final p in pages)
          PageStripItem(p.file, quarterTurns: p.quarterTurns),
      ],
      selected: _s.selectedPage,
      onSelect: _s.select,
      onRemove: _removePage,
      onReorder: _s.reorder,
      onAdd: _s.phase == SessionPhase.ready ? _s.scanNextPage : null,
      busy: scanningPage,
      busyFraction: scanningPage ? _s.progress?.fraction : null,
      immediateDrag: false,
    );
  }

  Widget _caption(ScanColors colors) {
    if (_s.statusIsError) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Text(
        _s.status,
        key: const Key('status'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: colors.muted, fontSize: 12),
      ),
    );
  }

  Widget _bottomBar() {
    final ready = _s.phase == SessionPhase.ready;
    final canEdit = ready || _s.phase == SessionPhase.disconnected;
    final count = _s.pageCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: _SideAction(
              key: const Key('preview-button'),
              icon: CupertinoIcons.viewfinder,
              label: 'Preview',
              onTap: ready ? _s.preview : null,
            ),
          ),
          _ScanButton(onTap: ready ? _s.scanNextPage : null),
          Expanded(
            child: _SideAction(
              key: widget.exportKey ?? const Key('export-button'),
              icon: CupertinoIcons.share,
              label: 'Export',
              badge: count > 0 ? count : null,
              onTap: canEdit && count > 0 ? _export : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _SideAction extends StatelessWidget {
  const _SideAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.badge,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final int? badge;

  @override
  Widget build(BuildContext context) {
    final colors = scanColors(context);
    final enabled = onTap != null;
    final color = enabled ? accentColor : colors.muted.withValues(alpha: 0.5);
    return Semantics(
      button: true,
      enabled: enabled,
      label: badge == null ? label : '$label, $badge pages',
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: color, fontSize: 12),
                    ),
                  ),
                  if (badge != null) ...[
                    const SizedBox(width: 4),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: accentColor,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        child: Text(
                          '$badge',
                          key: const Key('page-badge'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScanButton extends StatelessWidget {
  const _ScanButton({required this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final color = onTap == null ? const Color(0xFFC7C7CC) : accentColor;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: 'Scan page',
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: 'Scan page',
        child: GestureDetector(
          key: const Key('scan-button'),
          onTap: onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: color, width: 3),
            ),
            child: Padding(
              padding: const EdgeInsets.all(5),
              child: DecoratedBox(
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                child: const SizedBox(width: 56, height: 56),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
