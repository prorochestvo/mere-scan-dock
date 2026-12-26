import 'dart:async';

import 'package:flutter/services.dart';

import '../../wsd/client.dart';
import '../scan_session.dart' show ClientFactory;
import 'discovery.dart';

const bonjourServiceTypes = <String>['_uscan._tcp', '_uscans._tcp'];
const bonjourMethodChannelName = 'dev.seilbekskindirov.merescan/bonjour';
const bonjourEventChannelName = 'dev.seilbekskindirov.merescan/bonjour/events';

/// Bonjour discovery, with HTTP WS-Scan capability validation.
class BonjourDiscovery implements ScannerDiscovery {
  BonjourDiscovery({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
    ClientFactory? clientFactory,
    this.deadline = const Duration(seconds: 10),
    this.maxConcurrentChecks = 4,
  }) : _methods =
           methodChannel ?? const MethodChannel(bonjourMethodChannelName),
       _eventChannel =
           eventChannel ?? const EventChannel(bonjourEventChannelName),
       _clientFactory =
           clientFactory ??
           ((endpoint, trace, {pin}) =>
               WsdClient(endpoint, trace: trace, pinnedDigest: pin)) {
    if (maxConcurrentChecks < 1) {
      throw ArgumentError.value(maxConcurrentChecks, 'maxConcurrentChecks');
    }
  }

  final MethodChannel _methods;
  final EventChannel _eventChannel;
  final ClientFactory _clientFactory;
  final Duration deadline;
  final int maxConcurrentChecks;
  _BonjourSearch? _active;
  int _nextId = 0;

  @override
  DiscoverySearch search() {
    _active?.cancel();
    final search = _BonjourSearch(
      id: ++_nextId,
      methods: _methods,
      eventChannel: _eventChannel,
      clientFactory: _clientFactory,
      deadline: deadline,
      maxConcurrentChecks: maxConcurrentChecks,
      isCurrent: (id) => _active?.id == id,
      onDone: (id) {
        if (_active?.id == id) _active = null;
      },
    );
    _active = search;
    search.start();
    return search;
  }
}

class _BonjourSearch implements DiscoverySearch {
  _BonjourSearch({
    required this.id,
    required this.methods,
    required this.eventChannel,
    required this.clientFactory,
    required this.deadline,
    required this.maxConcurrentChecks,
    required this.isCurrent,
    required this.onDone,
  });

  final int id;
  final MethodChannel methods;
  final EventChannel eventChannel;
  final ClientFactory clientFactory;
  final Duration deadline;
  final int maxConcurrentChecks;
  final bool Function(int) isCurrent;
  final void Function(int) onDone;
  final _events = StreamController<DiscoveryEvent>();
  final Set<String> _seen = {};
  final Set<WsdClient> _clients = {};
  final List<(Map, String, Uri)> _pending = [];
  StreamSubscription<dynamic>? _subscription;
  Timer? _timer;
  Stopwatch? _clock;
  int _running = 0;
  int _found = 0;
  bool _closed = false;
  bool _sawFailure = false;

  @override
  Stream<DiscoveryEvent> get events => _events.stream;

  Future<void> start() async {
    _clock = Stopwatch()..start();
    _timer = Timer(deadline, _finish);
    _subscription = eventChannel.receiveBroadcastStream().listen(
      _handleEvent,
      onError: (_) => _fail(),
    );
    try {
      await methods.invokeMethod<void>('start', {'search': id});
    } on Object {
      _fail();
    }
  }

  void _handleEvent(dynamic raw) {
    if (_closed || !isCurrent(id) || raw is! Map) return;
    if (raw['search'] != id) return;
    switch (raw['type']) {
      case 'denied':
        _events.add(const DiscoveryAccessDenied());
        _finish(emitFinished: false);
      case 'failed':
        _fail();
      case 'background':
        _finish(emitFinished: false);
      case 'found':
        _queueCheck(raw);
    }
  }

  void _queueCheck(Map raw) {
    final host = raw['host'];
    if (host is! String || host.isEmpty) return;
    final cleanHost = host.endsWith('.')
        ? host.substring(0, host.length - 1)
        : host;
    final Uri endpoint;
    try {
      endpoint = scannerEndpoint(cleanHost);
    } on FormatException {
      return;
    }
    final key = endpoint.toString();
    if (!_seen.add(key)) return;
    if (_running >= maxConcurrentChecks) {
      _pending.add((raw, cleanHost, endpoint));
    } else {
      _pump(raw, cleanHost, endpoint);
    }
  }

  void _pump(Map raw, String host, Uri endpoint) {
    if (_closed || _running >= maxConcurrentChecks) return;
    _running++;
    final remaining = deadline - (_clock?.elapsed ?? Duration.zero);
    if (remaining <= Duration.zero) {
      _running--;
      _finish();
      return;
    }
    final client = clientFactory(endpoint, null);
    _clients.add(client);
    unawaited(() async {
      try {
        final caps = await client.getScannerElements().timeout(remaining);
        if (!_closed && isCurrent(id)) {
          _found++;
          _events.add(
            DiscoveryFound(
              endpoint: endpoint,
              name: caps.name?.trim().isNotEmpty == true
                  ? caps.name!.trim()
                  : (raw['name'] as String? ?? host),
            ),
          );
        }
      } on Object {
        // An ordinary capability failure does not produce a candidate.
      } finally {
        client.close();
        _clients.remove(client);
        _running--;
        if (!_closed && _pending.isNotEmpty) {
          final next = _pending.removeAt(0);
          _pump(next.$1, next.$2, next.$3);
        }
      }
    }());
  }

  void _fail() {
    if (_closed) return;
    _sawFailure = true;
    _events.add(const DiscoveryFailed());
    _finish(emitFinished: false);
  }

  void _finish({bool emitFinished = true}) {
    if (_closed) return;
    if (emitFinished && !_sawFailure) {
      _events.add(DiscoveryFinished(_found));
    }
    unawaited(_closeNative());
  }

  Future<void> _closeNative() async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    await _subscription?.cancel();
    for (final client in _clients.toList()) {
      client.close();
    }
    _clients.clear();
    _pending.clear();
    onDone(id);
    try {
      await methods.invokeMethod<void>('stop', {'search': id});
    } on Object {
      // Stop is best effort after the local search has closed.
    }
    await _events.close();
  }

  @override
  Future<void> cancel() async {
    await _closeNative();
  }
}
