import 'dart:async';
import 'dart:io';

import 'bonjour_discovery.dart';
import 'discovery.dart';
import 'ws_discovery.dart';

/// Merges results from several sources. Consumers replace rows by endpoint.
class CombinedDiscovery implements ScannerDiscovery {
  CombinedDiscovery({required List<ScannerDiscovery> sources})
    : _sources = List.unmodifiable(sources);

  factory CombinedDiscovery.platform({
    bool? isMacOS,
    ScannerDiscovery? bonjour,
    ScannerDiscovery? wsDiscovery,
  }) {
    final mac = isMacOS ?? Platform.isMacOS;
    return CombinedDiscovery(
      sources: [
        bonjour ?? BonjourDiscovery(),
        if (mac) wsDiscovery ?? WsDiscovery(),
      ],
    );
  }

  final List<ScannerDiscovery> _sources;
  _CombinedSearch? _active;
  int _id = 0;

  @override
  DiscoverySearch search() {
    _active?.cancel();
    final value = _CombinedSearch(++_id, _sources);
    _active = value;
    value.start();
    return value;
  }
}

class _CombinedSearch implements DiscoverySearch {
  _CombinedSearch(this.id, this.sources)
    : _events = StreamController<DiscoveryEvent>();
  final int id;
  final List<ScannerDiscovery> sources;
  final StreamController<DiscoveryEvent> _events;
  final List<DiscoverySearch> _searches = [];
  final List<StreamSubscription<DiscoveryEvent>> _subscriptions = [];
  final Map<String, DiscoveryFound> _found = {};
  final Map<String, Set<String>> _labels = {};
  int _done = 0;
  int _openSources = 0;
  bool _closed = false;
  bool _failed = false;

  @override
  Stream<DiscoveryEvent> get events => _events.stream;

  void start() {
    _openSources = sources.length;
    if (_openSources == 0) {
      _finish();
      return;
    }
    for (var i = 0; i < sources.length; i++) {
      final source = sources[i].search();
      _searches.add(source);
      final isBonjour = i == 0;
      _subscriptions.add(
        source.events.listen(
          (event) {
            if (_closed) return;
            if (event is DiscoveryFound) {
              _merge(event);
            }
            if (isBonjour &&
                (event is DiscoveryAccessDenied || event is DiscoveryFailed)) {
              _failed = true;
              _events.add(event);
            }
          },
          onError: (_) {
            if (isBonjour && !_closed) {
              _failed = true;
              _events.add(const DiscoveryFailed());
            }
          },
          onDone: () {
            _done++;
            if (_done == _openSources) _finish();
          },
        ),
      );
    }
  }

  void _merge(DiscoveryFound result) {
    final key = result.endpoint.toString();
    final labels = _labels.putIfAbsent(key, () => <String>{});
    for (final label in result.source.split(', ')) {
      if (label.isNotEmpty) labels.add(label);
    }
    final prior = _found[key];
    final name = prior?.name.trim().isNotEmpty == true
        ? prior!.name
        : result.name;
    final merged = DiscoveryFound(
      endpoint: result.endpoint,
      name: name,
      source: labels.join(', '),
    );
    _found[key] = merged;
    _events.add(merged);
  }

  void _finish() {
    if (_closed) return;
    _closed = true;
    if (!_failed) _events.add(DiscoveryFinished(_found.length));
    unawaited(_events.close());
  }

  @override
  Future<void> cancel() async {
    if (_closed) return;
    _closed = true;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    for (final search in _searches) {
      await search.cancel();
    }
    unawaited(_events.close());
  }
}
