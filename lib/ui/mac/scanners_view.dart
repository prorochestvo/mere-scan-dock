import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../wsd/client.dart';
import '../scanner_controller.dart';
import '../theme.dart';
import 'settings_relay.dart';
import 'settings_snapshot.dart';
import 'trust_sheet.dart';

const _permissionUri =
    'x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork';
const _addressHint =
    'Examples: 192.0.2.10 · scanner.local · 192.0.2.10:8018 · '
    'https://192.0.2.20:8443/wsd · [2001:db8::40]';

typedef UriLauncher = Future<bool> Function(Uri uri);

class ScannersView extends StatefulWidget {
  const ScannersView({super.key, required this.client, required this.launcher});

  final SettingsRelayClient client;
  final UriLauncher launcher;

  @override
  State<ScannersView> createState() => _ScannersViewState();
}

class _ScannersViewState extends State<ScannersView> {
  final _address = TextEditingController();
  final _addressFocus = FocusNode();
  final _rowFocus = <String, FocusNode>{};
  final _rename = TextEditingController();
  final _renameFocus = FocusNode();
  String? _cursorId;
  String? _renamingId;
  String? _fieldError;
  String? _commandError;
  int? _lastSession;
  DiscoveryState? _lastDiscovery;
  bool _interacted = false;
  bool _autoFocusScheduled = false;
  bool _savingRename = false;

  /// The highest address focus request this view handled.
  int _handledAddressRequest = 0;

  /// The id of the newest trust request the user answered. Ids grow, so a
  /// late snapshot of an answered request never shows its sheet again.
  int _decidedTrust = 0;

  @override
  void initState() {
    super.initState();
    _renameFocus.addListener(_renameFocusChanged);
  }

  void _renameFocusChanged() {
    if (!_renameFocus.hasFocus && _renamingId != null) {
      _finishRename(save: true);
    }
  }

  SettingsSnapshot? get _snapshot => widget.client.snapshot;

  @override
  void dispose() {
    _address.dispose();
    _addressFocus.dispose();
    _rename.dispose();
    _renameFocus.dispose();
    for (final node in _rowFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _updateAddress(String value) {
    _interacted = true;
    _fieldError = null;
    if (value.isNotEmpty) {
      try {
        scannerEndpoint(value);
      } on FormatException catch (e) {
        _fieldError = e.message;
      }
    }
    setState(() {});
  }

  bool get _addressValid {
    if (_address.text.trim().isEmpty) return false;
    try {
      scannerEndpoint(_address.text);
      return true;
    } on FormatException {
      return false;
    }
  }

  Future<void> _command(
    String name, [
    Map<String, Object?> args = const {},
  ]) async {
    _interacted = true;
    final result = await widget.client.command(name, args);
    if (!mounted || result.stale) return;
    setState(() => _commandError = result.ok ? null : result.error);
  }

  void _addAddress() async {
    if (!_addressValid) return;
    final value = _address.text.trim();
    final result = await widget.client.command('add', {'address': value});
    if (!mounted || result.stale) return;
    setState(() {
      _commandError = null;
      _fieldError = result.ok ? null : result.error;
      if (result.ok) {
        _address.clear();
        _fieldError = null;
      }
    });
  }

  void _selectCursor(String id) {
    _interacted = true;
    setState(() => _cursorId = id);
    _rowFocus[id]?.requestFocus();
    final snapshot = _snapshot;
    if (snapshot != null &&
        snapshot.lockReason == null &&
        snapshot.selectedId != id) {
      _command('select', {'id': id});
    }
  }

  void _removeCursor() {
    final snapshot = _snapshot;
    final id = _cursorId ?? snapshot?.selectedId;
    if (snapshot == null || id == null) return;
    final row = snapshot.scanners.where((s) => s.id == id).firstOrNull;
    if (row == null ||
        (snapshot.lockReason != null && id == snapshot.selectedId)) {
      return;
    }
    _interacted = true;
    _command('remove', {'id': id});
  }

  void _startRename(SettingsRow row) {
    _interacted = true;
    setState(() {
      _cursorId = row.id;
      _renamingId = row.id;
      _rename.text = row.name;
      _savingRename = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _renamingId != row.id) return;
      _renameFocus.requestFocus();
      _rename.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _rename.text.length,
      );
    });
  }

  void _finishRename({required bool save}) {
    final id = _renamingId;
    if (id == null || _savingRename) return;
    _savingRename = true;
    final text = _rename.text;
    final prior = _snapshot?.scanners
        .where((s) => s.id == id)
        .firstOrNull
        ?.name;
    setState(() => _renamingId = null);
    if (save && text != prior) _command('rename', {'id': id, 'name': text});
  }

  KeyEventResult _rowKey(String id, KeyEvent event, SettingsSnapshot snapshot) {
    if (!identical(FocusManager.instance.primaryFocus, _rowFocus[id])) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final index = snapshot.scanners.indexWhere((r) => r.id == id);
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (index + 1 < snapshot.scanners.length) {
        final next = snapshot.scanners[index + 1];
        _selectCursor(next.id);
        _rowFocus[next.id]?.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (index > 0) {
        final next = snapshot.scanners[index - 1];
        _selectCursor(next.id);
        _rowFocus[next.id]?.requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _startRename(snapshot.scanners[index]);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.delete ||
        event.logicalKey == LogicalKeyboardKey.backspace) {
      _removeCursor();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _decideTrust(SettingsTrust trust, bool approve) {
    if (trust.id <= _decidedTrust) return;
    setState(() => _decidedTrust = trust.id);
    _command('trust', {'id': trust.id, 'approve': approve});
  }

  void _maybeFocusAddress(SettingsSnapshot? snapshot) {
    if (snapshot == null) return;
    final request = snapshot.addAddressRequest;
    if (request != null && request > _handledAddressRequest) {
      _handledAddressRequest = request;
      _interacted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addressFocus.requestFocus();
      });
    }
    final newSession = _lastSession != snapshot.session;
    if (newSession) {
      _interacted = false;
      _lastSession = snapshot.session;
      _lastDiscovery = null;
      _autoFocusScheduled = false;
    }
    final finishedEmpty =
        snapshot.scanners.isEmpty &&
        snapshot.discovered.isEmpty &&
        (snapshot.discoveryState == DiscoveryState.finished ||
            snapshot.discoveryState == DiscoveryState.failed);
    final justFinished =
        _lastDiscovery == DiscoveryState.searching && finishedEmpty;
    final initialFinished = newSession && finishedEmpty;
    _lastDiscovery = snapshot.discoveryState;
    if ((justFinished || initialFinished) &&
        !_interacted &&
        _address.text.isEmpty &&
        !_autoFocusScheduled) {
      _autoFocusScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_interacted && _address.text.isEmpty) {
          _addressFocus.requestFocus();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    _maybeFocusAddress(snapshot);
    if (snapshot == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final colors = scanColors(context);
    final selected = snapshot.scanners
        .where((r) => r.id == _cursorId)
        .firstOrNull;
    final cursor =
        selected ??
        snapshot.scanners.where((r) => r.id == snapshot.selectedId).firstOrNull;
    final removeDisabled =
        cursor == null ||
        (snapshot.lockReason != null && cursor.id == snapshot.selectedId);
    final savedError = snapshot.error;
    final trust = snapshot.trust;
    final page = Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 20, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (savedError != null) _messageBox(savedError, colors),
            _heading('Saved Scanners'),
            _savedTable(snapshot, colors),
            Row(
              children: [
                _smallButton(
                  '+',
                  label: 'Add scanner',
                  key: const Key('plus-button'),
                  onPressed: () {
                    _interacted = true;
                    _addressFocus.requestFocus();
                  },
                ),
                _smallButton(
                  '−',
                  label: 'Remove scanner',
                  key: const Key('minus-button'),
                  onPressed: removeDisabled ? null : _removeCursor,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    snapshot.lockReason ??
                        (_renamingId != null
                            ? 'Return saves the name. Esc cancels. An empty name returns the found name.'
                            : 'Double-click a name to rename it. Click a scanner to use it.'),
                    style: TextStyle(fontSize: 12, color: colors.muted),
                  ),
                ),
              ],
            ),
            if (_commandError != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _commandError!,
                  style: TextStyle(color: colors.errorText, fontSize: 12),
                ),
              ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(child: _heading('On This Network')),
                if (snapshot.discoveryState == DiscoveryState.searching)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Searching…',
                        style: TextStyle(color: colors.muted, fontSize: 12),
                      ),
                      const SizedBox(width: 8),
                      const SizedBox(
                        width: 120,
                        height: 4,
                        child: LinearProgressIndicator(),
                      ),
                    ],
                  )
                else
                  TextButton(
                    key: const Key('search-again'),
                    onPressed: () => _command('searchAgain'),
                    child: const Text('Search Again'),
                  ),
              ],
            ),
            if (snapshot.discoveryState == DiscoveryState.accessDenied)
              _permissionCard(colors)
            else
              _foundTable(snapshot, colors),
            const SizedBox(height: 18),
            _heading('Add by Address'),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Semantics(
                    label: 'Scanner address',
                    textField: true,
                    child: Focus(
                      onFocusChange: (focused) {
                        if (focused) _interacted = true;
                      },
                      child: TextField(
                        key: const Key('address-field'),
                        controller: _address,
                        focusNode: _addressFocus,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 13,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'IP address, host, host:port or URL',
                          errorText: _fieldError,
                          errorStyle: TextStyle(
                            color: colors.errorText,
                            fontSize: 12,
                          ),
                          border: const OutlineInputBorder(),
                          focusedBorder: OutlineInputBorder(
                            borderSide: BorderSide(
                              color: _fieldError == null
                                  ? accentColor
                                  : dangerColor,
                            ),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderSide: BorderSide(
                              color: _fieldError == null
                                  ? colors.line
                                  : dangerColor,
                            ),
                          ),
                        ),
                        onChanged: _updateAddress,
                        onSubmitted: (_) {
                          if (_addressValid) _addAddress();
                        },
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('add-button'),
                  onPressed: _addressValid ? _addAddress : null,
                  child: const Text('Add'),
                ),
              ],
            ),
            if (_fieldError == null)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  _addressHint,
                  style: TextStyle(color: colors.muted, fontSize: 11),
                ),
              ),
          ],
        ),
      ),
    );
    if (trust == null || trust.id <= _decidedTrust) return page;
    return Stack(
      children: [
        ExcludeFocus(child: page),
        Positioned.fill(
          child: TrustSheet(
            key: ValueKey(trust.id),
            prompt: TrustPrompt.fromSnapshot(trust),
            onDecision: (approve) => _decideTrust(trust, approve),
          ),
        ),
      ],
    );
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11,
        letterSpacing: .55,
        fontWeight: FontWeight.w600,
        color: scanColors(context).muted,
      ),
    ),
  );

  Widget _savedTable(SettingsSnapshot snapshot, ScanColors colors) {
    if (snapshot.scanners.isEmpty) {
      return _table([
        _blank(
          'No saved scanners. Add one from the network or by its address.',
        ),
      ]);
    }
    _rowFocus.removeWhere((id, node) {
      if (snapshot.scanners.any((r) => r.id == id)) return false;
      node.dispose();
      return true;
    });
    return _table(
      List.generate(snapshot.scanners.length, (index) {
        final row = snapshot.scanners[index];
        final focused = _cursorId == row.id;
        final inUse = snapshot.selectedId == row.id;
        final label =
            '${row.name}, ${_stateText(row.state)}${inUse ? ', In use' : ''}, ${row.address}';
        return Focus(
          focusNode: _rowFocus.putIfAbsent(row.id, FocusNode.new),
          onFocusChange: (hasFocus) {
            if (hasFocus) {
              _interacted = true;
              setState(() => _cursorId = row.id);
            }
          },
          onKeyEvent: (_, event) => _rowKey(row.id, event, snapshot),
          child: Semantics(
            key: Key('saved-row-${row.id}'),
            label: label,
            button: true,
            selected: inUse,
            child: InkWell(
              onTap: () => _selectCursor(row.id),
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: focused
                      ? accentColor.withValues(alpha: .12)
                      : (index.isOdd
                            ? colors.sidebar.withValues(alpha: .6)
                            : null),
                  border: Border(
                    bottom: index == snapshot.scanners.length - 1
                        ? BorderSide.none
                        : BorderSide(color: colors.line),
                  ),
                ),
                child: Row(
                  children: [
                    _dot(row.state),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: GestureDetector(
                                  onDoubleTap: () => _startRename(row),
                                  child: _renamingId == row.id
                                      ? Focus(
                                          onKeyEvent: (_, event) {
                                            if (event is KeyDownEvent &&
                                                event.logicalKey ==
                                                    LogicalKeyboardKey.escape) {
                                              _finishRename(save: false);
                                              return KeyEventResult.handled;
                                            }
                                            return KeyEventResult.ignored;
                                          },
                                          child: TextField(
                                            key: const Key('rename-field'),
                                            controller: _rename,
                                            focusNode: _renameFocus,
                                            autofocus: true,
                                            decoration: const InputDecoration(
                                              isDense: true,
                                              border: InputBorder.none,
                                              contentPadding: EdgeInsets.zero,
                                            ),
                                            onSubmitted: (_) =>
                                                _finishRename(save: true),
                                            onEditingComplete: () =>
                                                _finishRename(save: true),
                                            onTapOutside: (_) =>
                                                _finishRename(save: true),
                                          ),
                                        )
                                      : Text(
                                          row.name,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                ),
                              ),
                              if (row.trusted) ...[
                                const SizedBox(width: 5),
                                Icon(
                                  Icons.lock_outline,
                                  size: 13,
                                  color: colors.muted,
                                ),
                              ],
                            ],
                          ),
                          Text(
                            row.address,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontFamily: 'monospace',
                              color: colors.muted,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    if (inUse)
                      const Padding(
                        padding: EdgeInsets.only(right: 12),
                        child: Text(
                          'In use',
                          style: TextStyle(
                            color: accentColor,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    Text(
                      _stateText(row.state),
                      style: TextStyle(fontSize: 12, color: colors.muted),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _foundTable(SettingsSnapshot snapshot, ScanColors colors) {
    if (snapshot.discovered.isEmpty) {
      if (snapshot.discoveryState == DiscoveryState.searching) {
        return _table([_blank('Searching…')]);
      }
      return Container(
        key: const Key('empty-found-card'),
        padding: const EdgeInsets.all(12),
        decoration: _box(colors),
        child: Text.rich(
          TextSpan(
            style: TextStyle(fontSize: 12.5, color: colors.muted, height: 1.4),
            children: const [
              TextSpan(
                text: 'No scanners found.\n',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              TextSpan(
                text:
                    'Some scanners do not announce themselves on the network. Check that the scanner is on, then add it by its address below.',
              ),
            ],
          ),
        ),
      );
    }
    return _table(
      snapshot.discovered.map((found) {
        final saved = snapshot.scanners.any((row) {
          try {
            return scannerEndpoint(row.address).toString() ==
                scannerEndpoint(found.endpoint).toString();
          } on FormatException {
            return false;
          }
        });
        return Container(
          key: Key('found-row-${found.endpoint}'),
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      found.name,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    Text(
                      found.endpoint,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontFamily: 'monospace',
                        color: colors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                decoration: BoxDecoration(
                  border: Border.all(color: colors.line),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  found.source,
                  style: TextStyle(color: colors.muted, fontSize: 11),
                ),
              ),
              const SizedBox(width: 9),
              if (saved)
                Text(
                  'Saved',
                  style: TextStyle(color: colors.muted, fontSize: 12),
                )
              else
                TextButton(
                  onPressed: () => _command('add', {'address': found.endpoint}),
                  child: const Text('Add'),
                ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _permissionCard(ScanColors colors) => Container(
    key: const Key('permission-card'),
    padding: const EdgeInsets.all(12),
    decoration: _box(colors, error: true),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Local network access is off',
          style: TextStyle(
            color: colors.errorText,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          'MereScan cannot search or reach scanners. Turn it on in System Settings › Privacy & Security › Local Network, then search again.',
          style: TextStyle(
            color: colors.errorText,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 7),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              key: const Key('open-system-settings'),
              onPressed: () async {
                try {
                  await widget.launcher(Uri.parse(_permissionUri));
                } on Object {
                  /* System Settings may refuse the request. */
                }
              },
              child: const Text('Open System Settings'),
            ),
            TextButton(
              onPressed: () => _command('searchAgain'),
              child: const Text('Search Again'),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _table(List<Widget> rows) => Container(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: Border.all(color: scanColors(context).line),
      borderRadius: BorderRadius.circular(8),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(children: rows),
  );
  Widget _blank(String text) => Container(
    constraints: const BoxConstraints(minHeight: 64),
    alignment: Alignment.center,
    padding: const EdgeInsets.all(12),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: 12.5, color: scanColors(context).muted),
    ),
  );
  BoxDecoration _box(ScanColors colors, {bool error = false}) => BoxDecoration(
    color: error ? colors.errorFill : colors.sidebar,
    border: Border.all(color: error ? colors.errorLine : colors.line),
    borderRadius: BorderRadius.circular(8),
  );

  Widget _smallButton(
    String text, {
    required String label,
    required Key key,
    required VoidCallback? onPressed,
  }) => Semantics(
    label: label,
    button: true,
    enabled: onPressed != null,
    child: Tooltip(
      message: label,
      child: SizedBox(
        width: 27,
        height: 24,
        child: OutlinedButton(
          key: key,
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(5),
            ),
          ),
          child: Text(text, style: const TextStyle(fontSize: 14)),
        ),
      ),
    ),
  );

  Widget _dot(ScannerRowState state) {
    final color = switch (state) {
      ScannerRowState.ready => okColor,
      ScannerRowState.connecting => warnColor,
      ScannerRowState.notReachable => dangerColor,
      _ => scanColors(context).muted,
    };
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }

  String _stateText(ScannerRowState state) => switch (state) {
    ScannerRowState.ready => 'Ready',
    ScannerRowState.connecting => 'Connecting…',
    ScannerRowState.notReachable => 'Not reachable',
    ScannerRowState.checking => 'Checking…',
    ScannerRowState.notChecked => 'Not checked',
  };
  Widget _messageBox(String message, ScanColors colors) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(9),
    decoration: _box(colors, error: true),
    child: Text(
      message,
      style: TextStyle(color: colors.errorText, fontSize: 12),
    ),
  );
}
