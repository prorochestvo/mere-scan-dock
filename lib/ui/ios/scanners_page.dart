import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../scan_session.dart';
import '../../wsd/client.dart' show scannerEndpoint;
import '../scanner_controller.dart';
import '../scanner_store.dart';
import '../theme.dart';
import '../widgets/error_card.dart';
import '../discovery/discovery.dart';
import '../mac/scanner_list.dart';
import 'ios_scan_screen.dart' show UriLauncher, appSettingsUri;

/// The saved scanner manager for iPhone.
class ScannersPage extends StatefulWidget {
  const ScannersPage({
    super.key,
    required this.session,
    required this.controller,
    required this.launcher,
  });

  final ScanSession session;
  final ScannerController controller;
  final UriLauncher launcher;

  @override
  State<ScannersPage> createState() => _ScannersPageState();
}

class _ScannersPageState extends State<ScannersPage> {
  final _address = TextEditingController();
  final _rename = TextEditingController();
  String? _renaming;
  String? _actionError;
  String? _addressError;
  String? _openSwipe;

  ScanSession get _session => widget.session;
  ScannerController get _controller => widget.controller;

  @override
  void dispose() {
    _address.dispose();
    _rename.dispose();
    super.dispose();
  }

  Future<void> _select(SavedScanner scanner) async {
    if (scanner.id == _controller.selectedScannerId) return;
    try {
      await _session.changeScanners(() => _controller.select(scanner.id));
      if (mounted) setState(() => _actionError = null);
    } on ScannerChangeBlocked catch (e) {
      if (mounted) setState(() => _actionError = e.reason);
    } on ScannerStoreWriteException catch (e) {
      if (mounted) {
        setState(() => _actionError = _controller.error ?? e.toString());
      }
    }
  }

  Future<void> _remove(String id) async {
    try {
      await _controller.remove(id);
      if (mounted) {
        setState(() {
          _actionError = null;
          _openSwipe = null;
        });
      }
    } on ScannerChangeBlocked catch (e) {
      if (mounted) setState(() => _actionError = e.reason);
    } on ScannerStoreWriteException catch (e) {
      if (mounted) {
        setState(() => _actionError = _controller.error ?? e.toString());
      }
    }
  }

  void _beginRename(SavedScanner scanner) {
    setState(() {
      _renaming = scanner.id;
      _rename.text = scanner.displayName;
      _openSwipe = null;
      _actionError = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _renaming != scanner.id) return;
      final field = _rename;
      field.selection = TextSelection(
        baseOffset: 0,
        extentOffset: field.text.length,
      );
    });
  }

  Future<void> _saveRename() async {
    final id = _renaming;
    if (id == null) return;
    try {
      await _controller.rename(id, _rename.text);
      if (mounted) {
        setState(() {
          _renaming = null;
          _actionError = null;
        });
      }
    } on ScannerStoreWriteException catch (e) {
      if (mounted) {
        setState(() => _actionError = _controller.error ?? e.toString());
      }
    }
  }

  Future<void> _removeMenu(SavedScanner scanner) async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [
          CupertinoActionSheetAction(
            key: const Key('menu-rename'),
            onPressed: () {
              Navigator.pop(context);
              _beginRename(scanner);
            },
            child: const Text('Rename'),
          ),
          CupertinoActionSheetAction(
            key: const Key('menu-remove'),
            isDestructiveAction: true,
            onPressed: () {
              Navigator.pop(context);
              _remove(scanner.id);
            },
            child: const Text('Remove'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
      ),
    );
  }

  Future<void> _addAddress() async {
    final text = _address.text.trim();
    if (text.isEmpty || addressProblem(text) != null) return;
    try {
      await _session.changeScanners(() => _controller.add(text));
      if (mounted) {
        setState(() {
          _address.clear();
          _addressError = null;
        });
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => _addressError = e.message);
    } on ScannerChangeBlocked catch (e) {
      if (mounted) setState(() => _actionError = e.reason);
    } on ScannerStoreWriteException catch (e) {
      if (mounted) {
        setState(() => _actionError = _controller.error ?? e.toString());
      }
    }
  }

  Future<void> _addFound(DiscoveryFound found) async {
    try {
      await _session.changeScanners(
        () => _controller.add(found.endpoint.toString()),
      );
      if (mounted) setState(() => _actionError = null);
    } on ScannerChangeBlocked catch (e) {
      if (mounted) setState(() => _actionError = e.reason);
    } on ScannerStoreWriteException catch (e) {
      if (mounted) {
        setState(() => _actionError = _controller.error ?? e.toString());
      }
    }
  }

  bool _isSaved(DiscoveryFound found) {
    try {
      final endpoint = scannerEndpoint(found.endpoint.toString()).toString();
      return _controller.scanners.any((s) => s.endpoint.toString() == endpoint);
    } on FormatException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_session, _controller]),
    builder: (context, _) {
      final colors = scanColors(context);
      final lock = _controller.selectLockReason();
      return Scaffold(
        resizeToAvoidBottomInset: true,
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    View.of(context).physicalSize.width /
                    View.of(context).devicePixelRatio,
              ),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                children: [
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        const Text(
                          'Scanners',
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: _renaming != null
                              ? TextButton(
                                  key: const Key('rename-cancel'),
                                  onPressed: () =>
                                      setState(() => _renaming = null),
                                  child: const Text('Cancel'),
                                )
                              : const SizedBox.shrink(),
                        ),
                        Align(
                          alignment: Alignment.centerRight,
                          child: _renaming != null
                              ? TextButton(
                                  key: const Key('rename-save'),
                                  onPressed: _saveRename,
                                  child: const Text('Save'),
                                )
                              : TextButton(
                                  key: const Key('scanners-done'),
                                  onPressed: _controller.dismissScanners,
                                  child: const Text('Done'),
                                ),
                        ),
                      ],
                    ),
                  ),
                  if (_controller.error != null) _message(_controller.error!),
                  if (_actionError != null) _message(_actionError!),
                  _heading('Saved'),
                  _group(colors, _savedRows(colors, lock)),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: Text(
                      _renaming != null
                          ? 'The name stays in this app. An empty name returns the found name.'
                          : lock ?? 'Tap a scanner to use it.',
                      key: lock != null && _renaming == null
                          ? const Key('scanner-locked')
                          : null,
                      style: TextStyle(color: colors.muted, fontSize: 12),
                    ),
                  ),
                  _heading(
                    'On This Network',
                    trailing:
                        _controller.discoveryState ==
                                DiscoveryState.searching ||
                            _controller.discoveryState ==
                                DiscoveryState.accessDenied
                        ? null
                        : TextButton(
                            key: const Key('search-again'),
                            onPressed: _controller.searchAgain,
                            child: const Text('Search Again'),
                          ),
                  ),
                  _network(colors),
                  _heading('Add by Address'),
                  _group(colors, [
                    TextField(
                      key: const Key('address-field'),
                      controller: _address,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        hintText: 'IP, host, host:port or URL',
                        errorText:
                            _addressError ?? addressProblem(_address.text),
                      ),
                      onChanged: (_) => setState(() => _addressError = null),
                      onSubmitted: (_) => _addAddress(),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        key: const Key('add-button'),
                        onPressed:
                            _address.text.trim().isNotEmpty &&
                                addressProblem(_address.text) == null
                            ? _addAddress
                            : null,
                        child: const Text('Add'),
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  List<Widget> _savedRows(ScanColors colors, String? lock) {
    if (_controller.scanners.isEmpty) {
      return [
        const Padding(
          padding: EdgeInsets.all(12),
          child: Text('No saved scanners. Add one below.'),
        ),
      ];
    }
    return [
      for (final scanner in _controller.scanners)
        _SwipeRow(
          key: Key('saved-${scanner.id}'),
          opened: _openSwipe == scanner.id,
          onOpen: () => setState(() => _openSwipe = scanner.id),
          onClose: () => setState(() => _openSwipe = null),
          actions: [
            _swipeAction(
              'Rename',
              Key('swipe-rename-${scanner.id}'),
              () => _beginRename(scanner),
            ),
            _swipeAction(
              'Remove',
              Key('swipe-remove-${scanner.id}'),
              () => _remove(scanner.id),
              destructive: true,
            ),
          ],
          child: Semantics(
            container: true,
            button: true,
            selected: scanner.id == _controller.selectedScannerId,
            enabled:
                scanner.id == _controller.selectedScannerId || lock == null,
            label: '${scanner.displayName}, ${scanner.address}',
            child: GestureDetector(
              onLongPress: () => _removeMenu(scanner),
              child: InkWell(
                onTap:
                    scanner.id != _controller.selectedScannerId && lock != null
                    ? null
                    : () => _select(scanner),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 52),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    child: Row(
                      children: [
                        if (scanner.id == _controller.selectedScannerId)
                          Icon(
                            CupertinoIcons.check_mark,
                            size: 18,
                            color: rowStateColor(
                              _controller.rowState(scanner.id),
                              colors,
                            ),
                          )
                        else
                          const SizedBox(width: 18),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _renaming == scanner.id
                              ? TextField(
                                  key: const Key('rename-field'),
                                  controller: _rename,
                                  autofocus: true,
                                  onSubmitted: (_) => _saveRename(),
                                )
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            scanner.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (scanner.trustedCertificateSha256 !=
                                            null)
                                          Semantics(
                                            label: 'Trusted certificate',
                                            child: Icon(
                                              CupertinoIcons.lock_fill,
                                              size: 14,
                                            ),
                                          ),
                                      ],
                                    ),
                                    Text(
                                      '${scanner.address} · ${_stateText(_controller.rowState(scanner.id))}',
                                      style: TextStyle(
                                        color: colors.muted,
                                        fontSize: 12,
                                      ),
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
          ),
        ),
    ];
  }

  String _stateText(ScannerRowState state) => switch (state) {
    ScannerRowState.ready => 'Ready',
    ScannerRowState.connecting => 'Connecting…',
    ScannerRowState.notReachable => 'Not reachable',
    ScannerRowState.checking => 'Checking…',
    ScannerRowState.notChecked => 'Not checked',
  };

  Widget _network(ScanColors colors) {
    if (_controller.discoveryState == DiscoveryState.accessDenied) {
      return _group(colors, [
        const Text(
          'Local network access is off',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 4),
        const Text(
          'MereScan cannot find or reach scanners. Allow it in Settings › Privacy & Security › Local Network.',
        ),
        Wrap(
          children: [
            TextButton(
              key: const Key('open-settings'),
              onPressed: () async {
                try {
                  await widget.launcher(appSettingsUri);
                } on Object {
                  // The Settings path remains available in the card text.
                }
              },
              child: const Text('Open Settings'),
            ),
            TextButton(
              key: const Key('search-again'),
              onPressed: _controller.searchAgain,
              child: const Text('Search Again'),
            ),
          ],
        ),
      ], key: const Key('permission-card'));
    }
    final found = _controller.discovered;
    if (found.isEmpty &&
        _controller.discoveryState == DiscoveryState.searching) {
      return _group(colors, [
        const Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 10),
            Text('Searching…'),
          ],
        ),
      ]);
    }
    if (found.isEmpty) {
      return _group(colors, [
        const Text('No scanners found.'),
        const SizedBox(height: 4),
        Text(
          'Some scanners do not announce themselves. Add the scanner by its address.',
          style: TextStyle(color: colors.muted),
        ),
      ], key: const Key('empty-found-card'));
    }
    return _group(colors, [
      for (final item in found)
        KeyedSubtree(
          key: Key('found-${item.endpoint}'),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.name),
                      Text(
                        '${item.endpoint} · ${item.source}',
                        style: TextStyle(color: colors.muted, fontSize: 12),
                      ),
                    ],
                  ),
                ),
                if (_isSaved(item))
                  const Text('Saved')
                else
                  TextButton(
                    key: Key('found-add-${item.endpoint}'),
                    onPressed: () => _addFound(item),
                    child: const Text('Add'),
                  ),
              ],
            ),
          ),
        ),
      if (_controller.discoveryState == DiscoveryState.searching)
        const Padding(
          padding: EdgeInsets.all(12),
          child: Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 10),
              Text('Searching…'),
            ],
          ),
        ),
    ]);
  }

  Widget _heading(String title, {Widget? trailing}) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 20, 4, 6),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
        ?trailing,
      ],
    ),
  );
  Widget _group(ScanColors colors, List<Widget> children, {Key? key}) =>
      Container(
        key: key,
        decoration: BoxDecoration(
          color: colors.paper,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          children: [for (var i = 0; i < children.length; i++) children[i]],
        ),
      );
  Widget _message(String text) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: ErrorCard(
      title: text,
      message: '',
      onDismiss: () => setState(() => _actionError = null),
    ),
  );
  Widget _swipeAction(
    String label,
    Key key,
    VoidCallback onTap, {
    bool destructive = false,
  }) => SizedBox(
    width: 76,
    child: TextButton(
      key: key,
      style: TextButton.styleFrom(
        foregroundColor: destructive ? Colors.white : null,
        backgroundColor: destructive ? dangerColor : null,
      ),
      onPressed: onTap,
      child: Text(label),
    ),
  );
}

class _SwipeRow extends StatefulWidget {
  const _SwipeRow({
    super.key,
    required this.child,
    required this.actions,
    required this.opened,
    required this.onOpen,
    required this.onClose,
  });
  final Widget child;
  final List<Widget> actions;
  final bool opened;
  final VoidCallback onOpen;
  final VoidCallback onClose;

  @override
  State<_SwipeRow> createState() => _SwipeRowState();
}

class _SwipeRowState extends State<_SwipeRow> {
  double _drag = 0;
  double get _width => widget.actions.length * 76;

  @override
  Widget build(BuildContext context) {
    final offset = widget.opened ? -_width : 0.0;
    return ClipRect(
      child: GestureDetector(
        onHorizontalDragUpdate: (details) => setState(
          () => _drag = (_drag + details.delta.dx).clamp(-_width, 0),
        ),
        onHorizontalDragEnd: (_) {
          if (_drag < -_width / 2) {
            widget.onOpen();
          } else {
            widget.onClose();
          }
          _drag = 0;
        },
        child: Stack(
          alignment: Alignment.centerRight,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: widget.actions),
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              transform: Matrix4.translationValues(offset + _drag, 0, 0),
              child: widget.child,
            ),
          ],
        ),
      ),
    );
  }
}
