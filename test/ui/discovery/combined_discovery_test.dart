import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/ui/discovery/combined_discovery.dart';
import 'package:merescandock/ui/discovery/discovery.dart';

void main() {
  test(
    'merges labels, emits an update, keeps first name and counts unique endpoints',
    () async {
      final bonjour = _Source(), ws = _Source();
      final search = CombinedDiscovery(sources: [bonjour, ws]).search();
      final results = search.events.toList();
      bonjour.emit(
        DiscoveryFound(
          endpoint: Uri.parse('http://192.0.2.1:3911/scanner'),
          name: 'Bonjour name',
        ),
      );
      ws.emit(
        DiscoveryFound(
          endpoint: Uri.parse('http://192.0.2.1:3911/scanner'),
          name: 'WS name',
          source: 'WS-Discovery',
        ),
      );
      bonjour.finish();
      ws.finish();
      final received = await results;
      final found = received.whereType<DiscoveryFound>().toList();
      expect(found, hasLength(2));
      expect(found.last.source, 'Bonjour, WS-Discovery');
      expect(found.last.name, 'Bonjour name');
      expect(received.whereType<DiscoveryFinished>().single.found, 1);
    },
  );

  test(
    'forwards Bonjour denial and failure while preserving WSD results',
    () async {
      final bonjour = _Source(), ws = _Source();
      final search = CombinedDiscovery(sources: [bonjour, ws]).search();
      final results = search.events.toList();
      bonjour.emit(const DiscoveryAccessDenied());
      bonjour.emit(const DiscoveryFailed());
      ws.emit(
        DiscoveryFound(
          endpoint: Uri.parse('http://192.0.2.2:3911/scanner'),
          name: 'Scan',
          source: 'WS-Discovery',
        ),
      );
      bonjour.finish();
      ws.finish();
      final received = await results;
      expect(received.whereType<DiscoveryAccessDenied>(), hasLength(1));
      expect(received.whereType<DiscoveryFailed>(), hasLength(1));
      expect(received.whereType<DiscoveryFound>(), hasLength(1));
      expect(received.whereType<DiscoveryFinished>(), isEmpty);
    },
  );

  test(
    'cancel cancels every source and replacement search cancels prior work',
    () async {
      final first = _Source(), second = _Source();
      final discovery = CombinedDiscovery(sources: [first, second]);
      final old = discovery.search();
      final oldEvents = old.events.toList();
      final current = discovery.search();
      await oldEvents;
      await current.cancel();
      expect(first.searches, 2);
      expect(second.searches, 2);
      expect(first.cancels, 2);
      expect(second.cancels, 2);
    },
  );

  test('platform factory excludes WS-Discovery on iOS', () {
    final bonjour = _Source(), ws = _Source();
    final search = CombinedDiscovery.platform(
      isMacOS: false,
      bonjour: bonjour,
      wsDiscovery: ws,
    ).search();
    expect(bonjour.searches, 1);
    expect(ws.searches, 0);
    search.cancel();
  });
}

class _Source implements ScannerDiscovery {
  int searches = 0, cancels = 0;
  _FakeSearch? last;
  @override
  DiscoverySearch search() {
    searches++;
    return last = _FakeSearch(() => cancels++);
  }

  void emit(DiscoveryEvent event) => last!.controller.add(event);
  void finish() => last!.controller.close();
}

class _FakeSearch implements DiscoverySearch {
  _FakeSearch(this.onCancel);
  final void Function() onCancel;
  final controller = StreamController<DiscoveryEvent>();
  bool cancelled = false;
  @override
  Stream<DiscoveryEvent> get events => controller.stream;
  @override
  Future<void> cancel() async {
    if (cancelled) return;
    cancelled = true;
    onCancel();
    unawaited(controller.close());
  }
}
