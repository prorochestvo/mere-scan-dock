import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../scan_session.dart';
import '../scanner_controller.dart';
import '../scanner_store.dart';
import 'settings_snapshot.dart';

/// The channel that the native host forwards between the two engines.
const settingsChannelName = 'dev.seilbekskindirov.merescan/settings';

/// Handles a call from the other engine.
typedef RelayHandler =
    Future<Object?> Function(String method, Map<String, Object?> args);

/// One end of the relay: sends calls to the native host and receives the
/// calls it forwards.
abstract interface class RelayLink {
  Future<Object?> invoke(String method, [Map<String, Object?>? args]);
  set onCall(RelayHandler? handler);
}

/// The relay end on a [MethodChannel].
class ChannelRelayLink implements RelayLink {
  ChannelRelayLink([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(settingsChannelName);

  final MethodChannel _channel;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? args]) =>
      _channel.invokeMethod<Object?>(method, args);

  @override
  set onCall(RelayHandler? handler) {
    if (handler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler(
      (call) => handler(
        call.method,
        Map<String, Object?>.from((call.arguments as Map?) ?? const {}),
      ),
    );
  }
}

/// The answer to a command from the Settings window.
class RelayResult {
  const RelayResult.ok() : ok = true, error = null, stale = false;
  const RelayResult.failed(String this.error) : ok = false, stale = false;
  const RelayResult.stale() : ok = false, error = null, stale = true;

  factory RelayResult.fromJson(Object? json) {
    if (json is! Map) return const RelayResult.stale();
    if (json['ok'] == true) return const RelayResult.ok();
    if (json['stale'] == true) return const RelayResult.stale();
    return RelayResult.failed((json['error'] as String?) ?? 'Failed.');
  }

  /// True when the command ran.
  final bool ok;

  /// The text for the user when the command was refused.
  final String? error;

  /// True when the command named a closed view or a replaced request.
  final bool stale;

  Map<String, Object?> toJson() => {'ok': ok, 'stale': stale, 'error': error};
}

/// The main engine end of the relay.
///
/// It keeps the controller and the session on the main engine. It publishes
/// revisioned snapshots to the Settings engine and runs the commands it sends
/// back. Calls from a view that is closed or replaced do nothing.
class SettingsRelayHost {
  SettingsRelayHost({
    required ScannerController controller,
    required ScanSession session,
    required RelayLink link,
  }) : _controller = controller,
       _scan = session,
       _link = link {
    _link.onCall = _onCall;
    _controller.addListener(_onChanged);
    _scan.addListener(_onChanged);
  }

  final ScannerController _controller;
  final ScanSession _scan;
  final RelayLink _link;
  final Object _owner = Object();
  final Map<TrustRequest, int> _requestIds = Map.identity();
  int _nextRequestId = 0;
  int _session = 0;
  int _revision = 0;
  bool _open = false;
  bool _disposed = false;
  String? _lastContent;
  SettingsSnapshot? _last;

  /// The owner of the trust requests that the Settings window starts.
  Object get owner => _owner;

  /// True while the Settings window is open.
  bool get isOpen => _open;

  /// The identity of the current open window.
  int get session => _session;

  /// The last snapshot published, or null.
  SettingsSnapshot? get lastSnapshot => _last;

  Future<Object?> _onCall(String method, Map<String, Object?> args) async {
    if (_disposed) return const RelayResult.stale().toJson();
    switch (method) {
      case 'opened':
        _opened();
        return null;
      case 'closed':
        _closed();
        return null;
      case 'ready':
        if (!_open) return null;
        return _snapshot().toJson();
      case 'command':
        return (await _command(args)).toJson();
    }
    throw MissingPluginException(method);
  }

  void _opened() {
    if (_open) return;
    _open = true;
    _session++;
    _revision = 0;
    _lastContent = null;
    _controller.requestScanners();
    _publish();
  }

  void _closed() {
    if (!_open) return;
    _open = false;
    _scan.releaseOwner(_owner);
    _controller.cancelTrustRequests(_owner);
    _controller.dismissScanners();
    _lastContent = null;
  }

  void _onChanged() {
    if (_disposed) return;
    if (_open) {
      _publish();
    } else if (_controller.scannersRequested) {
      unawaited(
        _link
            .invoke('show')
            .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
    }
  }

  SettingsSnapshot _snapshot([int? revision]) {
    final trust = _controller.trustRequest;
    final owned = trust != null && identical(trust.owner, _owner);
    return SettingsSnapshot(
      session: _session,
      revision: revision ?? _revision,
      scanners: [
        for (final s in _controller.scanners)
          SettingsRow(
            id: s.id,
            address: s.address,
            name: s.displayName,
            userName: s.userName,
            foundName: s.foundName,
            trusted: s.trustedCertificateSha256 != null,
            state: _controller.rowState(s.id),
          ),
      ],
      selectedId: _controller.selectedScannerId,
      lockReason: _controller.lockReason(),
      discoveryState: _controller.discoveryState,
      discovered: [
        for (final f in _controller.discovered)
          SettingsFound(
            endpoint: f.endpoint.toString(),
            name: f.name,
            source: f.source,
          ),
      ],
      error: _controller.error,
      addAddressRequest: _controller.addAddressRequest,
      trust: owned ? _trust(trust) : null,
    );
  }

  SettingsTrust _trust(TrustRequest r) => SettingsTrust(
    id: _requestIds.putIfAbsent(r, () => ++_nextRequestId),
    kind: r.kind,
    scannerId: r.scannerId,
    scannerName: r.scannerName,
    address: r.address,
    observedDigest: r.observedDigest,
    storedDigest: r.storedDigest,
  );

  /// Pushes a snapshot when the content changed since the last one.
  void _publish() {
    final content = jsonEncode(_snapshot().toJson()..remove('revision'));
    if (content == _lastContent) return;
    _lastContent = content;
    final snapshot = _last = _snapshot(++_revision);
    unawaited(
      _link
          .invoke('snapshot', snapshot.toJson())
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  Future<RelayResult> _command(Map<String, Object?> args) async {
    if (!_open || args['session'] != _session) {
      return const RelayResult.stale();
    }
    final command = args['command'];
    try {
      switch (command) {
        case 'add':
          await _scan.changeScanners(
            () => _controller.add(args['address']! as String),
            owner: _owner,
          );
        case 'select':
          await _scan.changeScanners(
            () => _controller.select(args['id']! as String),
            owner: _owner,
          );
        case 'rename':
          await _controller.rename(
            args['id']! as String,
            args['name']! as String,
          );
        case 'remove':
          await _controller.remove(args['id']! as String);
        case 'searchAgain':
          _controller.searchAgain();
        case 'trust':
          return _decide(args['id']! as int, args['approve']! as bool);
        default:
          return RelayResult.failed('Unknown command.');
      }
    } on FormatException catch (e) {
      return RelayResult.failed(e.message);
    } on ScannerChangeBlocked catch (e) {
      return RelayResult.failed(e.reason);
    } on ScannerStoreWriteException catch (e) {
      return RelayResult.failed(e.toString());
    }
    return const RelayResult.ok();
  }

  RelayResult _decide(int id, bool approve) {
    final head = _controller.trustRequest;
    if (head == null ||
        !identical(head.owner, _owner) ||
        _requestIds[head] != id) {
      return const RelayResult.stale();
    }
    if (approve) {
      head.approve();
    } else {
      head.decline();
    }
    return const RelayResult.ok();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _scan.releaseOwner(_owner);
    _controller.cancelTrustRequests(_owner);
    _controller.removeListener(_onChanged);
    _scan.removeListener(_onChanged);
    _link.onCall = null;
  }
}

/// The Settings engine end of the relay.
///
/// It holds the newest snapshot and sends commands to the main engine. Local
/// form edits stay in the Settings engine.
class SettingsRelayClient extends ChangeNotifier {
  SettingsRelayClient(this._link);

  final RelayLink _link;
  SettingsSnapshot? _snapshot;
  bool _closed = false;
  bool _disposed = false;

  /// The newest snapshot, or null before the first one arrives.
  SettingsSnapshot? get snapshot => _snapshot;

  /// True after the window closed and before the next snapshot.
  bool get closed => _closed;

  /// Starts listening and asks the main engine for the current snapshot.
  Future<void> start() async {
    _link.onCall = _onCall;
    try {
      _apply(await _link.invoke('ready'));
    } on PlatformException {
      // The main engine pushes a snapshot when it is ready.
    }
  }

  Future<Object?> _onCall(String method, Map<String, Object?> args) async {
    switch (method) {
      case 'snapshot':
        _apply(args);
        return null;
      case 'closed':
        _closed = true;
        _notify();
        return null;
    }
    throw MissingPluginException(method);
  }

  void _apply(Object? json) {
    if (json is! Map) return;
    final next = SettingsSnapshot.fromJson(Map<String, Object?>.from(json));
    final current = _snapshot;
    if (!next.isNewerThan(current)) return;
    // A closed view takes only the snapshot of a new session.
    if (_closed && current != null && next.session <= current.session) return;
    _snapshot = next;
    _closed = false;
    _notify();
  }

  /// Sends a command for the current view. Returns a stale result when no
  /// snapshot has arrived or the view is closed.
  Future<RelayResult> command(
    String command, [
    Map<String, Object?>? args,
  ]) async {
    final current = _snapshot;
    if (current == null || _closed) return const RelayResult.stale();
    try {
      return RelayResult.fromJson(
        await _link.invoke('command', {
          ...?args,
          'command': command,
          'session': current.session,
        }),
      );
    } on PlatformException catch (e) {
      return RelayResult.failed(e.message ?? 'Failed.');
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _link.onCall = null;
    super.dispose();
  }
}
