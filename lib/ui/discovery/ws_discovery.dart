import 'dart:async';
import 'dart:io';

import '../../wsd/client.dart';
import '../../wsd/envelope.dart';
import '../../wsd/ws_discovery.dart' as wire;
import '../scan_session.dart' show ClientFactory;
import 'discovery.dart';

/// WS-Discovery search with HTTP WS-Scan capability validation.
class WsDiscovery implements ScannerDiscovery {
  WsDiscovery({
    ClientFactory? clientFactory,
    wire.WsDiscoveryProbe? probe,
    this.deadline = const Duration(seconds: 10),
    this.maxConcurrentChecks = 4,
    String Function()? messageIdFactory,
  }) : _clientFactory =
           clientFactory ??
           ((endpoint, trace, {pin}) =>
               WsdClient(endpoint, trace: trace, pinnedDigest: pin)),
       _probe = probe ?? wire.WsDiscoveryProbe(deadline: deadline),
       _messageIdFactory = messageIdFactory ?? newMessageId {
    if (maxConcurrentChecks < 1) {
      throw ArgumentError.value(maxConcurrentChecks, 'maxConcurrentChecks');
    }
  }

  final ClientFactory _clientFactory;
  final wire.WsDiscoveryProbe _probe;
  final String Function() _messageIdFactory;
  final Duration deadline;
  final int maxConcurrentChecks;
  _WsSearch? _active;
  int _nextId = 0;

  @override
  DiscoverySearch search() {
    _active?.cancel();
    final current = _WsSearch(
      id: ++_nextId,
      probe: _probe,
      messageId: _messageIdFactory(),
      clientFactory: _clientFactory,
      deadline: deadline,
      maxConcurrentChecks: maxConcurrentChecks,
      isCurrent: (id) => _active?.id == id,
      onDone: (id) {
        if (_active?.id == id) _active = null;
      },
    );
    _active = current;
    current.start();
    return current;
  }
}

class _WsSearch implements DiscoverySearch {
  _WsSearch({
    required this.id,
    required this.probe,
    required this.messageId,
    required this.clientFactory,
    required this.deadline,
    required this.maxConcurrentChecks,
    required this.isCurrent,
    required this.onDone,
  });
  final int id;
  final wire.WsDiscoveryProbe probe;
  final String messageId;
  final ClientFactory clientFactory;
  final Duration deadline;
  final int maxConcurrentChecks;
  final bool Function(int) isCurrent;
  final void Function(int) onDone;
  final _events = StreamController<DiscoveryEvent>();
  final Set<String> _seen = {};
  final Set<WsdClient> _clients = {};
  final List<InternetAddress> _pending = [];
  StreamSubscription<InternetAddress>? _subscription;
  Timer? _timer;
  Stopwatch? _clock;
  int _running = 0;
  int _found = 0;
  bool _closed = false;

  @override
  Stream<DiscoveryEvent> get events => _events.stream;

  void start() {
    _clock = Stopwatch()..start();
    _timer = Timer(deadline, _finish);
    _subscription = probe
        .start(messageId)
        .listen(
          _queue,
          onError: (_) {},
          onDone: () {
            if (!_closed && (_clock?.elapsed ?? Duration.zero) >= deadline) {
              _finish();
            }
          },
        );
  }

  void _queue(InternetAddress address) {
    if (_closed || !isCurrent(id)) return;
    final Uri endpoint;
    try {
      endpoint = scannerEndpoint(address.address);
    } on FormatException {
      return;
    }
    if (!_seen.add(endpoint.toString())) return;
    if (_running >= maxConcurrentChecks) {
      _pending.add(address);
      return;
    }
    _check(address, endpoint);
  }

  void _check(InternetAddress address, Uri endpoint) {
    final remaining = deadline - (_clock?.elapsed ?? Duration.zero);
    if (remaining <= Duration.zero) return;
    _running++;
    final client = clientFactory(endpoint, null);
    _clients.add(client);
    unawaited(() async {
      try {
        final caps = await client.getScannerElements().timeout(remaining);
        if (!_closed && isCurrent(id)) {
          _found++;
          final name = caps.name?.trim();
          _events.add(
            DiscoveryFound(
              endpoint: endpoint,
              name: name?.isNotEmpty == true ? name! : address.address,
              source: 'WS-Discovery',
            ),
          );
        }
      } on Object {
        // A candidate without WS-Scan capabilities is ignored.
      } finally {
        client.close();
        _clients.remove(client);
        _running--;
        if (!_closed && _pending.isNotEmpty) {
          final next = _pending.removeAt(0);
          try {
            _check(next, scannerEndpoint(next.address));
          } on FormatException {
            // Invalid source addresses cannot produce scanner endpoints.
          }
        }
      }
    }());
  }

  void _finish() {
    _close(emitFinished: true);
  }

  void _close({required bool emitFinished}) {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    probe.stop();
    unawaited(_subscription?.cancel());
    for (final client in _clients.toList()) {
      client.close();
    }
    _clients.clear();
    _pending.clear();
    if (emitFinished && isCurrent(id)) _events.add(DiscoveryFinished(_found));
    onDone(id);
    unawaited(_events.close());
  }

  @override
  Future<void> cancel() async {
    if (_closed) return;
    _close(emitFinished: false);
  }
}
