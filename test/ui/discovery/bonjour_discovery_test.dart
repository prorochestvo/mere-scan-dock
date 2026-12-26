import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/discovery/bonjour_discovery.dart';
import 'package:merescan/ui/discovery/discovery.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/wsd/client.dart';
import 'package:merescan/wsd/model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel(bonjourMethodChannelName);
  const events = EventChannel(bonjourEventChannelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  MockStreamHandlerEventSink? sink;

  setUp(() {
    calls.clear();
    sink = null;
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(onListen: (_, eventSink) => sink = eventSink),
    );
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockStreamHandler(events, null);
  });

  test('browses both service types and maps the resolved host only', () async {
    expect(bonjourServiceTypes, ['_uscan._tcp', '_uscans._tcp']);
    final clients = <_TestClient>[];
    final discovery = BonjourDiscovery(
      methodChannel: methods,
      eventChannel: events,
      clientFactory: (endpoint, trace, {pin}) {
        final client = _TestClient(endpoint);
        clients.add(client);
        return client;
      },
      deadline: const Duration(seconds: 1),
    );
    final search = discovery.search();
    final result = search.events.toList();
    await Future<void>.delayed(Duration.zero);
    sink!.success(_found(1, service: '_uscans._tcp', port: 9443));
    final received = await result;
    final found = received.whereType<DiscoveryFound>().single;
    expect(found.endpoint.toString(), 'http://unit-scanner.local:3911/scanner');
    expect(found.name, 'Scanner name');
    expect(clients.single.endpoint.port, 3911);
    expect(calls.first.method, 'start');
    expect(calls.last.method, 'stop');
  });

  test('drops eSCL candidates that fail WS-Scan capabilities', () async {
    final discovery = _discovery(
      (endpoint, trace, {pin}) => _TestClient(endpoint, fail: true),
    );
    final search = discovery.search();
    final result = search.events.toList();
    await Future<void>.delayed(Duration.zero);
    sink!.success(_found(1));
    final received = await result;
    expect(received.whereType<DiscoveryFound>(), isEmpty);
    expect(received.whereType<DiscoveryFinished>().single.found, 0);
  });

  test(
    'publishes an endpoint once and keeps different hosts with equal names',
    () async {
      final clients = <_TestClient>[];
      final discovery = _discovery((endpoint, trace, {pin}) {
        final client = _TestClient(endpoint);
        clients.add(client);
        return client;
      });
      final search = discovery.search();
      final result = search.events.toList();
      await Future<void>.delayed(Duration.zero);
      sink!
        ..success(_found(1))
        ..success(_found(1, service: '_uscans._tcp', port: 8443))
        ..success(_found(1, host: 'other.local.'));
      final received = await result;
      expect(received.whereType<DiscoveryFound>().map((e) => e.endpoint.host), [
        'unit-scanner.local',
        'other.local',
      ]);
      expect(clients, hasLength(2));
    },
  );

  test('deadline closes the stream and emits zero results', () async {
    final discovery = BonjourDiscovery(
      methodChannel: methods,
      eventChannel: events,
      deadline: const Duration(milliseconds: 10),
      clientFactory: (endpoint, trace, {pin}) => _TestClient(endpoint),
    );
    final search = discovery.search();
    final received = await search.events.toList();
    expect(received, [
      isA<DiscoveryFinished>().having((e) => e.found, 'found', 0),
    ]);
  });

  test('browser failure is distinct from an empty search', () async {
    final search = _discovery(
      (endpoint, trace, {pin}) => _TestClient(endpoint),
    ).search();
    final result = search.events.toList();
    await Future<void>.delayed(Duration.zero);
    sink!.success({'search': 1, 'type': 'failed'});
    final received = await result;
    expect(received, [isA<DiscoveryFailed>()]);
  });

  test(
    'permission denial ends one search and a new search can find scanners',
    () async {
      final discovery = _discovery(
        (endpoint, trace, {pin}) => _TestClient(endpoint),
      );
      final deniedSearch = discovery.search();
      final deniedResult = deniedSearch.events.toList();
      await Future<void>.delayed(Duration.zero);
      sink!.success({'search': 1, 'type': 'denied'});
      expect(await deniedResult, [isA<DiscoveryAccessDenied>()]);
      final permittedSearch = discovery.search();
      final permittedResult = permittedSearch.events.toList();
      await Future<void>.delayed(Duration.zero);
      sink!.success(_found(2));
      expect((await permittedResult).whereType<DiscoveryFound>(), hasLength(1));
    },
  );

  test('ignores callbacks from a cancelled search', () async {
    final discovery = _discovery(
      (endpoint, trace, {pin}) => _TestClient(endpoint),
    );
    final old = discovery.search();
    final oldEvents = <DiscoveryEvent>[];
    final oldSub = old.events.listen(oldEvents.add);
    await Future<void>.delayed(Duration.zero);
    await old.cancel();
    final current = discovery.search();
    final currentEvents = current.events.toList();
    await Future<void>.delayed(Duration.zero);
    sink!
      ..success(_found(1))
      ..success(_found(2));
    final received = await currentEvents;
    await oldSub.cancel();
    expect(oldEvents, isEmpty);
    expect(received.whereType<DiscoveryFound>(), hasLength(1));
  });
}

BonjourDiscovery _discovery(ClientFactory factory) => BonjourDiscovery(
  methodChannel: const MethodChannel(bonjourMethodChannelName),
  eventChannel: const EventChannel(bonjourEventChannelName),
  clientFactory: factory,
  deadline: const Duration(seconds: 1),
);

Map<String, Object> _found(
  int id, {
  String host = 'unit-scanner.local.',
  String service = '_uscan._tcp',
  int port = 6200,
}) => {
  'search': id,
  'type': 'found',
  'name': 'Bonjour name',
  'host': host,
  'port': port,
  'service': service,
  'interface': 1,
};

class _TestClient extends WsdClient {
  _TestClient(super.endpoint, {this.fail = false});
  final bool fail;
  bool closed = false;

  @override
  Future<ScannerCapabilities> getScannerElements() async {
    if (fail) throw const FormatException('not WS-Scan');
    return const ScannerCapabilities(
      formats: ['jfif'],
      colorModes: ['Grayscale8'],
      resolutions: [75],
      maxWidth: 8500,
      maxHeight: 11000,
      name: 'Scanner name',
    );
  }

  @override
  void close() => closed = true;
}
