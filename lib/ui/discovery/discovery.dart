import 'dart:async';

/// Finds scanners on the local network.
abstract interface class ScannerDiscovery {
  DiscoverySearch search();
}

/// One cancellable discovery search.
abstract interface class DiscoverySearch {
  Stream<DiscoveryEvent> get events;
  Future<void> cancel();
}

sealed class DiscoveryEvent {
  const DiscoveryEvent();
}

class DiscoveryFound extends DiscoveryEvent {
  const DiscoveryFound({
    required this.endpoint,
    required this.name,
    this.source = 'Bonjour',
  });

  final Uri endpoint;
  final String name;
  final String source;
}

class DiscoveryAccessDenied extends DiscoveryEvent {
  const DiscoveryAccessDenied();
}

class DiscoveryFailed extends DiscoveryEvent {
  const DiscoveryFailed();
}

class DiscoveryFinished extends DiscoveryEvent {
  const DiscoveryFinished(this.found);

  final int found;
}
