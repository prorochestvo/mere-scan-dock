import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../document/document.dart';
import '../scan_session.dart';
import '../scanner_controller.dart';
import '../scanner_store.dart';
import '../theme.dart';
import '../widgets/error_card.dart';
import '../widgets/page_strip.dart';
import '../widgets/page_viewer.dart';
import '../widgets/progress_view.dart';
import '../widgets/scanner_chip.dart';
import 'save_as_dialog.dart';
import 'scanner_list.dart';
import 'trust_sheet.dart';

const double _inspectorWidth = 290;

class _PreviewIntent extends Intent {
  const _PreviewIntent();
}

class _ScanIntent extends Intent {
  const _ScanIntent();
}

class _SaveAsIntent extends Intent {
  const _SaveAsIntent();
}

class _NewDocumentIntent extends Intent {
  const _NewDocumentIntent();
}

/// An action that runs only when [enabled] says so. A disabled action leaves
/// the key event unhandled.
class _GuardedAction<T extends Intent> extends Action<T> {
  _GuardedAction(this.enabled, this.run);

  final bool Function() enabled;
  final VoidCallback run;

  @override
  bool isEnabled(T intent) => enabled();

  @override
  Object? invoke(T intent) {
    run();
    return null;
  }
}

/// True while the keyboard focus is in a text field.
bool _textFieldFocused() =>
    FocusManager.instance.primaryFocus?.context
        ?.findAncestorWidgetOfExactType<EditableText>() !=
    null;

/// The macOS layout: toolbar, page viewer with strip and status bar, and the
/// inspector.
class MacScanScreen extends StatefulWidget {
  const MacScanScreen({
    super.key,
    required this.session,
    required this.controller,
  });

  final ScanSession session;

  /// The saved scanners. The sidebar lists them, and the Scanners window
  /// requests go through it.
  final ScannerController controller;

  @override
  State<MacScanScreen> createState() => _MacScanScreenState();
}

class _MacScanScreenState extends State<MacScanScreen> {
  final _docName = TextEditingController();
  final _docNameFocus = FocusNode();
  final _rootFocus = FocusNode(debugLabel: 'MacScanScreen');
  bool _actualSize = false;
  bool _adjustmentsOpen = false;

  /// The status serial of the error the user dismissed; the card hides
  /// while that error is current.
  int? _dismissedError;

  /// The trust request the user answered; its sheet stays hidden while the
  /// controller still lists it.
  TrustRequest? _decidedTrust;

  ScanSession get _s => widget.session;
  ScannerController get _c => widget.controller;

  bool get _ready => _s.phase == SessionPhase.ready;
  bool get _canEditDocument => _ready || _s.phase == SessionPhase.disconnected;
  bool get _canScan => _ready;
  bool get _canSave => _canEditDocument && _s.pageCount > 0;

  /// Clears the document; asks first when pages exist.
  Future<void> _newDocument() async {
    final count = _s.pageCount;
    if (count == 0) {
      _s.newDocument();
      return;
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Start a new document?'),
        content: Text('This removes $count ${count == 1 ? 'page' : 'pages'}.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('new-confirm'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('New Document'),
          ),
        ],
      ),
    );
    if (sure ?? false) _s.newDocument();
  }

  bool get _canNewDocument =>
      _canEditDocument && (_s.pageCount > 0 || _s.previewPage != null);

  @override
  void initState() {
    super.initState();
    _docName.text = _s.documentName;
    _s.addListener(_syncName);
  }

  /// Selects the scanner [id] and connects to it. A connection in progress
  /// to another scanner is cancelled. The list shows a lock; a refusal here
  /// means the lock came after the click, so it needs no extra message.
  Future<void> _selectScanner(String id) async {
    try {
      await _s.changeScanners(() => _c.select(id));
    } on ScannerChangeBlocked {
      // The list shows the lock.
    } on ScannerStoreWriteException {
      // The controller error shows in the status.
    }
  }

  @override
  void dispose() {
    _c.cancelTrustRequests(null);
    _s.removeListener(_syncName);
    _docName.dispose();
    _docNameFocus.dispose();
    _rootFocus.dispose();
    super.dispose();
  }

  /// Keeps the name field in step with the session, for example after New
  /// Document, unless the user is typing in it.
  void _syncName() {
    if (!_docNameFocus.hasFocus && _docName.text != _s.documentName) {
      _docName.text = _s.documentName;
    }
  }

  Future<void> _saveAs() async {
    if (!_canSave) return;
    final options = await showSaveAsDialog(
      context,
      name: _s.documentName,
      pageCount: _s.pageCount,
      hasSelection: _s.selectedPage != null,
    );
    if (options == null || !mounted) return;
    _s.documentName = options.baseName;
    await _s.export(options);
  }

  void _focusRootIfLost() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && FocusManager.instance.primaryFocus is FocusScopeNode) {
        _rootFocus.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_s, _c]),
      builder: (context, _) {
        final colors = scanColors(context);
        final trust = _c.trustRequest;
        final showTrust =
            trust != null &&
            trust.owner == null &&
            !identical(trust, _decidedTrust);
        final screen = Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.keyR, meta: true):
                _PreviewIntent(),
            SingleActivator(LogicalKeyboardKey.enter, meta: true):
                _ScanIntent(),
            SingleActivator(LogicalKeyboardKey.keyS, meta: true):
                _SaveAsIntent(),
            SingleActivator(LogicalKeyboardKey.keyN, meta: true):
                _NewDocumentIntent(),
          },
          child: Actions(
            actions: {
              _PreviewIntent: _GuardedAction<_PreviewIntent>(
                () => _canScan && !_textFieldFocused(),
                _s.preview,
              ),
              _ScanIntent: _GuardedAction<_ScanIntent>(
                () => _canScan && !_textFieldFocused(),
                _s.scanNextPage,
              ),
              _SaveAsIntent: _GuardedAction<_SaveAsIntent>(
                () => _canSave,
                _saveAs,
              ),
              _NewDocumentIntent: _GuardedAction<_NewDocumentIntent>(
                () => _canNewDocument && !_textFieldFocused(),
                _newDocument,
              ),
            },
            child: Focus(
              focusNode: _rootFocus,
              autofocus: true,
              child: Listener(
                onPointerDown: (_) => _focusRootIfLost(),
                child: Scaffold(
                  body: Column(
                    children: [
                      _toolbar(colors),
                      Divider(height: 1, color: colors.line),
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(child: _stage(colors)),
                            _inspector(colors),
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
        if (!showTrust) return screen;
        return Stack(
          children: [
            ExcludeFocus(child: screen),
            Positioned.fill(
              child: TrustSheet(
                key: ObjectKey(trust),
                prompt: TrustPrompt.fromRequest(trust),
                onDecision: (approve) {
                  setState(() => _decidedTrust = trust);
                  if (approve) {
                    trust.approve();
                  } else {
                    trust.decline();
                  }
                },
              ),
            ),
          ],
        );
      },
    );
  }

  // ---- toolbar ----

  ScannerState get _chipState => switch (_s.phase) {
    SessionPhase.connecting => ScannerState.connecting,
    SessionPhase.scanning => ScannerState.scanning,
    SessionPhase.ready || SessionPhase.saving => ScannerState.ready,
    SessionPhase.disconnected =>
      _c.selected == null
          ? ScannerState.noScanner
          : _s.statusIsError
          ? ScannerState.notReachable
          : ScannerState.notConnected,
  };

  /// A toolbar button; its tooltip names the keyboard shortcut.
  Widget _shortcutButton({
    required Key key,
    required String label,
    required String shortcut,
    required VoidCallback? onPressed,
    bool filled = false,
  }) {
    final child = Text(label);
    return Tooltip(
      message: '$label ($shortcut)',
      child: filled
          ? FilledButton(key: key, onPressed: onPressed, child: child)
          : OutlinedButton(key: key, onPressed: onPressed, child: child),
    );
  }

  Widget _toolbar(ScanColors colors) {
    return ColoredBox(
      color: colors.sidebar,
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              const Text(
                'MereScan',
                style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
              const SizedBox(width: 12),
              // The chip takes the free space, so the buttons end at the
              // right edge.
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ScannerChip(
                    state: _c.selected == null
                        ? ScannerState.noScanner
                        : _chipState,
                    name: _s.scannerName ?? _c.selected?.displayName,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _shortcutButton(
                key: const Key('preview'),
                label: 'Preview',
                shortcut: '⌘R',
                onPressed: _canScan ? _s.preview : null,
              ),
              const SizedBox(width: 10),
              _shortcutButton(
                key: const Key('scan'),
                label: 'Scan Page',
                shortcut: '⌘↩',
                filled: true,
                onPressed: _canScan ? _s.scanNextPage : null,
              ),
              const SizedBox(width: 10),
              _shortcutButton(
                key: const Key('saveAs'),
                label: 'Save As…',
                shortcut: '⌘S',
                onPressed: _canSave ? _saveAs : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- stage ----

  Widget _stage(ScanColors colors) {
    final pages = _s.pages;
    final scanningPage =
        _s.phase == SessionPhase.scanning && _s.scanKind == ScanKind.page;
    return ColoredBox(
      color: colors.stage,
      child: Column(
        children: [
          Expanded(child: _viewerArea(colors, pages)),
          if (_s.capabilities != null || _s.pageCount > 0) ...[
            Divider(height: 1, color: colors.line),
            PageStrip(
              items: [
                for (final p in pages)
                  PageStripItem(p.file, quarterTurns: p.quarterTurns),
              ],
              selected: _s.selectedPage,
              onSelect: _s.select,
              onRemove: _s.removePage,
              onReorder: _s.reorder,
              onAdd: _canScan ? _s.scanNextPage : null,
              busy: scanningPage,
              busyFraction: _s.progress?.fraction,
            ),
          ],
          _statusBar(colors),
        ],
      ),
    );
  }

  Widget _viewerArea(ScanColors colors, List<ProcessedPage> pages) {
    final preview = _s.previewPage;
    final selected = _s.selectedPage;
    final showError = _s.statusIsError && _dismissedError != _s.statusSerial;
    final failed = _s.connectFailed && _c.selected != null;
    final name = _c.selected?.displayName ?? '';
    Widget content;
    if (preview != null) {
      content = Padding(
        padding: const EdgeInsets.all(22),
        child: Center(
          child: PageViewer(
            key: ValueKey(preview.file.path),
            file: preview.file,
            quarterTurns: preview.quarterTurns,
            previewDpi: _s.resolutions.isEmpty ? null : _s.resolutions.first,
          ),
        ),
      );
    } else if (selected != null && selected < pages.length) {
      final page = pages[selected];
      content = Stack(
        children: [
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.all(22),
              child: Center(
                child: PageViewer(
                  key: ValueKey(page.file.path),
                  file: page.file,
                  quarterTurns: page.quarterTurns,
                  actualSize: _actualSize,
                ),
              ),
            ),
          ),
          Positioned(
            top: 14,
            right: 16,
            child: Row(
              children: [
                _tool(
                  key: const Key('fit'),
                  tooltip: _actualSize ? 'Fit to window' : 'Actual size',
                  icon: Icons.open_in_full,
                  onPressed: () => setState(() => _actualSize = !_actualSize),
                ),
                _tool(
                  key: const Key('rotate'),
                  tooltip: 'Rotate',
                  icon: Icons.rotate_right,
                  onPressed: () => _s.rotate(selected),
                ),
                _tool(
                  key: const Key('delete'),
                  tooltip: 'Delete page',
                  icon: Icons.delete_outline,
                  onPressed: () => _s.removePage(selected),
                ),
              ],
            ),
          ),
          Positioned(
            right: 12,
            bottom: 10,
            child: Text(
              'Page ${selected + 1} of ${pages.length}',
              key: const Key('pageLabel'),
              style: TextStyle(color: colors.muted, fontSize: 11),
            ),
          ),
        ],
      );
    } else {
      content = Center(
        child: Text(
          _s.capabilities == null
              ? (_c.selected == null
                    ? 'Add a scanner to start.'
                    : 'Connect to a scanner to start.')
              : 'No pages yet. Place a sheet on the glass, then press '
                    'Scan Page.',
          style: TextStyle(color: colors.muted),
        ),
      );
    }
    return Column(
      children: [
        if (showError)
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 14, 22, 0),
            child: ErrorCard(
              title: _s.canRetry
                  ? 'Cannot reach the scanner'
                  : failed
                  ? 'Cannot connect to $name'
                  : 'The action failed',
              message: _s.status,
              onDismiss: () =>
                  setState(() => _dismissedError = _s.statusSerial),
              onRetry: _s.canRetry
                  ? () => _s.retry()
                  : failed
                  ? () => _s.connect()
                  : null,
              extraActions: [
                if (failed)
                  TextButton(
                    key: const Key('error-manage'),
                    onPressed: _c.requestScanners,
                    child: const Text('Manage Scanners…'),
                  ),
              ],
            ),
          ),
        Expanded(child: content),
      ],
    );
  }

  Widget _tool({
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    final colors = scanColors(context);
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: IconButton(
        key: key,
        tooltip: tooltip,
        onPressed: onPressed,
        iconSize: 16,
        color: colors.muted,
        style: IconButton.styleFrom(
          backgroundColor: colors.paper,
          side: BorderSide(color: colors.line),
          fixedSize: const Size(30, 28),
          padding: EdgeInsets.zero,
        ),
        icon: Icon(icon),
      ),
    );
  }

  /// The scanner state for the status bar. A failed connection shows a short
  /// line, because the card above the page shows the details.
  String get _statusText {
    if (!_c.loaded) return '';
    final selected = _c.selected;
    if (selected == null) return 'No scanner. Find or add a scanner to start.';
    if (_s.statusIsError) {
      return _s.connectFailed
          ? '${selected.displayName} is not reachable.'
          : '';
    }
    return _s.status;
  }

  Widget _statusBar(ScanColors colors) {
    final progress = _s.progress;
    final scanning = _s.phase == SessionPhase.scanning;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.sidebar,
        border: Border(top: BorderSide(color: colors.line)),
      ),
      child: SizedBox(
        height: 34,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              if (scanning && progress != null) ...[
                ProgressView(progress: progress),
                const Spacer(),
                TextButton(
                  key: const Key('cancel'),
                  onPressed: _s.cancel,
                  child: const Text('Cancel'),
                ),
              ] else
                Expanded(
                  child: Text(
                    _statusText,
                    key: const Key('status'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.muted, fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ---- inspector ----

  Widget _inspector(ScanColors colors) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.sidebar,
        border: Border(left: BorderSide(color: colors.line)),
      ),
      child: SizedBox(
        width: _inspectorWidth,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: DefaultTextStyle.merge(
            style: const TextStyle(fontSize: 13),
            child: _s.previewPage != null
                ? _previewPanel(colors)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _scannerSection(colors),
                      if (_s.capabilities != null) ...[
                        _divider(colors),
                        _scanSection(colors),
                        _divider(colors),
                        _adjustmentsSection(colors),
                      ],
                      if (_s.capabilities != null || _s.pageCount > 0) ...[
                        _divider(colors),
                        _documentSection(colors),
                      ],
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _divider(ScanColors colors) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 14),
    child: Divider(height: 1, color: colors.line),
  );

  Widget _heading(ScanColors colors, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 9),
    child: Text(
      text.toUpperCase(),
      style: TextStyle(
        color: colors.muted,
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.6,
      ),
    ),
  );

  Widget _hint(ScanColors colors, String text, {Key? key}) => Padding(
    padding: const EdgeInsets.only(top: 5),
    child: Text(
      text,
      key: key,
      style: TextStyle(color: colors.muted, fontSize: 11.5, height: 1.35),
    ),
  );

  Widget _previewPanel(ScanColors colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _heading(colors, 'Preview'),
      Text(
        'A fast low-resolution pass of the whole glass. It shows placement '
        'and tone. It is not added to the document.',
        key: const Key('previewPanel'),
        style: TextStyle(color: colors.muted, fontSize: 12.5, height: 1.4),
      ),
    ],
  );

  Widget _scannerSection(ScanColors colors) {
    return SidebarScanners(
      scanners: _c.scanners,
      selectedId: _c.selectedScannerId,
      stateOf: _c.rowState,
      loaded: _c.loaded,
      lockReason: _c.selectLockReason(),
      onSelect: _selectScanner,
      onManage: _c.requestScanners,
      onFind: _c.findScanners,
      onAddByAddress: _c.requestAddAddress,
    );
  }

  static String _colorLabel(String mode) => switch (mode) {
    'Grayscale8' => 'Gray',
    'RGB24' => 'Color',
    'BlackAndWhite1' => 'B&W',
    _ => mode,
  };

  static String _inches(int thousandths) =>
      (thousandths / 1000).toStringAsFixed(1);

  Widget _scanSection(ScanColors colors) {
    final caps = _s.capabilities!;
    final enabled = _ready;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(colors, 'Scan'),
        SegmentedButton<String>(
          key: const Key('colorMode'),
          showSelectedIcon: false,
          style: const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          segments: [
            for (final c in caps.colorModes)
              ButtonSegment(value: c, label: Text(_colorLabel(c))),
          ],
          selected: {?_s.colorMode},
          onSelectionChanged: enabled ? (v) => _s.setColorMode(v.first) : null,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Expanded(child: Text('Resolution')),
            DropdownButton<int>(
              key: const Key('resolution'),
              value: _s.resolution,
              isDense: true,
              items: [
                for (final r in _s.resolutions)
                  DropdownMenuItem(value: r, child: Text('$r dpi')),
              ],
              onChanged: enabled ? (v) => _s.setResolution(v!) : null,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            const Expanded(child: Text('Area')),
            Text(
              '${_inches(caps.maxWidth)} × ${_inches(caps.maxHeight)} in',
              key: const Key('area'),
              style: TextStyle(color: colors.muted),
            ),
          ],
        ),
        if (_s.timeHint case final hint?)
          _hint(
            colors,
            'This setting takes $hint.',
            key: const Key('timeHint'),
          ),
      ],
    );
  }

  Widget _slider({
    required String label,
    required Key key,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double>? onChanged,
  }) => Row(
    children: [
      SizedBox(width: 78, child: Text(label)),
      Expanded(
        child: Slider(
          key: key,
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ),
    ],
  );

  Widget _adjustmentsSection(ScanColors colors) {
    final enabled = _ready;
    final tonal = _s.tonal;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                key: const Key('adjustmentsToggle'),
                onTap: () =>
                    setState(() => _adjustmentsOpen = !_adjustmentsOpen),
                child: Row(
                  children: [
                    Icon(
                      _adjustmentsOpen
                          ? Icons.expand_more
                          : Icons.chevron_right,
                      size: 16,
                      color: colors.muted,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      'ADJUSTMENTS',
                      style: TextStyle(
                        color: colors.muted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_adjustmentsOpen)
              TextButton(
                key: const Key('reset'),
                onPressed: enabled && !tonal.isNeutral
                    ? () => _s.setTonal(const TonalAdjustment())
                    : null,
                child: const Text('Reset'),
              ),
          ],
        ),
        if (_adjustmentsOpen) ...[
          _slider(
            label: 'Brightness',
            key: const Key('brightness'),
            value: tonal.brightness,
            min: -1,
            max: 1,
            onChanged: enabled
                ? (v) => _s.setTonal(
                    TonalAdjustment(brightness: v, contrast: tonal.contrast),
                  )
                : null,
          ),
          _slider(
            label: 'Contrast',
            key: const Key('contrast'),
            value: tonal.contrast,
            min: 0,
            max: 4,
            onChanged: enabled
                ? (v) => _s.setTonal(
                    TonalAdjustment(brightness: tonal.brightness, contrast: v),
                  )
                : null,
          ),
          _hint(colors, 'Applied to the next page and visible in Preview.'),
        ],
      ],
    );
  }

  Widget _documentSection(ScanColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heading(colors, 'Document'),
        Row(
          children: [
            const Expanded(child: Text('Pages')),
            Text('${_s.pageCount}', key: const Key('pageCount')),
          ],
        ),
        const SizedBox(height: 9),
        Row(
          children: [
            const SizedBox(width: 60, child: Text('Name')),
            Expanded(
              child: TextField(
                key: const Key('docName'),
                controller: _docName,
                focusNode: _docNameFocus,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                ),
                onChanged: (v) => _s.documentName = v,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Tooltip(
          message: 'New Document (⌘N)',
          child: OutlinedButton(
            key: const Key('newDocument'),
            onPressed: _canNewDocument ? _newDocument : null,
            child: const Text('New Document'),
          ),
        ),
      ],
    );
  }
}
