import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../scan_session.dart';
import '../scanner_controller.dart';
import '../theme.dart';
import '../widgets/error_card.dart';
import '../widgets/page_strip.dart';
import '../widgets/page_viewer.dart';
import '../widgets/progress_view.dart';
import '../widgets/scanner_chip.dart';
import 'export_sheet.dart';
import 'settings_sheet.dart';
import 'scanners_page.dart';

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
  final _address = TextEditingController();

  /// The status serial of the error the user dismissed; the card stays
  /// hidden for that error only.
  int? _dismissed;
  Route<void>? _scannersRoute;
  bool _routeSyncScheduled = false;

  ScanSession get _s => widget.session;

  @override
  void initState() {
    super.initState();
    _s.addListener(_fillAddress);
    widget.controller.addListener(_scannersChanged);
    _fillAddress();
  }

  void _scannersChanged() {
    if (_routeSyncScheduled) return;
    _routeSyncScheduled = true;
    scheduleMicrotask(() {
      _routeSyncScheduled = false;
      if (mounted) _syncScannersRoute();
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

  /// Shows the selected scanner address once, when the field is still empty.
  void _fillAddress() {
    if (_address.text.isEmpty && _s.address.isNotEmpty) {
      _address.text = _s.address;
      _s.removeListener(_fillAddress);
    }
  }

  @override
  void dispose() {
    _s.removeListener(_fillAddress);
    widget.controller.removeListener(_scannersChanged);
    _address.dispose();
    super.dispose();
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

  void _openScanSettings() =>
      showSettingsSheet(context, session: _s, address: _address);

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
                if (_s.capabilities != null) _strip(),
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
              onPressed: _s.phase == SessionPhase.ready ? _newDocument : null,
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
            _s.statusIsError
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
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Semantics(
        button: true,
        label: widget.controller.selected == null
            ? 'No scanner. Add a scanner.'
            : 'Scanner settings',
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
      _openScanSettings();
    }
  }

  void _openScanners() {
    widget.controller.requestScanners();
    _routeSyncScheduled = false;
    _syncScannersRoute();
  }

  Widget _errorCard() {
    if (!_s.statusIsError || _s.statusSerial == _dismissed) {
      return const SizedBox.shrink();
    }
    final denied = _s.localNetworkDenied;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: ErrorCard(
        key: const Key('error-card'),
        title: denied
            ? 'Local network access may be denied'
            : 'Something went wrong',
        message: _s.status,
        onDismiss: () => setState(() => _dismissed = _s.statusSerial),
        onRetry: _s.canRetry ? () => unawaited(_s.retry()) : null,
        onOpenSettings: denied ? () => unawaited(_openSettings()) : null,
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
              onTap: ready && count > 0 ? _export : null,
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
                  Text(label, style: TextStyle(color: color, fontSize: 12)),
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
