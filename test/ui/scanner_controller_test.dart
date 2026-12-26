import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/discovery/discovery.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/scanner_controller.dart';
import 'package:merescan/ui/scanner_store.dart';
import 'package:merescan/wsd/wsd.dart';

import '../wsd/fake_scanner.dart';
import 'support.dart';

void main() {
  late FakeScanner fakeA;
  late FakeScanner fakeB;
  late Directory root;
  late List<Uri> endpoints;
  late List<WsdClient> clients;

  setUp(() async {
    fakeA = await FakeScanner.start();
    fakeB = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('controller-test-');
    endpoints = [];
    clients = [];
  });

  tearDown(() async {
    await fakeA.close();
    await fakeB.close();
    root.deleteSync(recursive: true);
  });

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 50));

  String a() => '127.0.0.1:${fakeA.endpoint.port}';
  String b() => '127.0.0.1:${fakeB.endpoint.port}';

  ClientFactory recording() => (e, t, {pin}) {
    endpoints.add(e);
    final client = WsdClient(e, trace: t, busyRetryDelays: const []);
    clients.add(client);
    return client;
  };

  SessionHarness harness({
    MemoryStore? store,
    MemoryStorage? storage,
    ClientFactory? clientFactory,
    Future<dynamic> Function()? openTrace,
    ClientFactory? rowClientFactory,
    ScannerDiscovery? discovery,
    Duration rowTimeout = const Duration(seconds: 5),
  }) {
    final h = SessionHarness(
      root,
      rowClientFactory: rowClientFactory,
      discovery: discovery,
      rowTimeout: rowTimeout,
      store: store,
      storage: storage,
      clientFactory: clientFactory ?? recording(),
      openTrace: openTrace == null ? null : () async => await openTrace(),
    );
    addTearDown(h.session.dispose);
    return h;
  }

  String snapshotWith(List<Map<String, Object?>> scanners, String? selected) =>
      jsonEncode({
        'version': 1,
        'selectedScannerId': selected,
        'scanners': scanners,
      });

  group('startup', () {
    test(
      'loads and migrates once, then connects to the selection once',
      () async {
        final h = harness(store: MemoryStore(a()));
        await h.controller.start();
        await h.controller.start();
        await h.session.connect(); // Joins the attempt that already runs.
        expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
        expect(h.controller.scanners, hasLength(1));
        expect(h.controller.selected?.address, a());
        expect(endpoints, hasLength(1));
      },
    );

    test('dismissing leaves the session usable', () async {
      final h = harness();
      await h.controller.start();
      expect(h.controller.scannersRequested, isFalse);
      h.controller.requestScanners();
      h.controller.dismissScanners();
      expect(h.session.phase, SessionPhase.disconnected);
      await h.connect(a());
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
    });

    test('start never requests the Scanners surface', () async {
      final h = harness();
      await h.controller.start();
      expect(h.controller.scannersRequested, isFalse);
    });

    test(
      'cancelSearch cancels the active search and leaves searching state',
      () async {
        final discovery = _FakeDiscovery();
        final h = harness(discovery: discovery);
        await h.controller.start();
        h.controller.requestScanners();
        expect(h.controller.discoveryState, DiscoveryState.searching);
        expect(discovery.searches.single.cancelled, isFalse);
        await h.controller.cancelSearch();
        expect(discovery.searches.single.cancelled, isTrue);
        expect(h.controller.discoveryState, isNot(DiscoveryState.searching));
      },
    );

    test('Find Scanners opens the window; an open window searches again; '
        'Add by Address keeps a serial until dismissed', () async {
      final discovery = _FakeDiscovery();
      final h = harness(discovery: discovery);
      await h.controller.start();
      h.controller.findScanners();
      expect(h.controller.scannersRequested, isTrue);
      expect(discovery.searches, hasLength(1));
      h.controller.findScanners();
      expect(discovery.searches, hasLength(2));
      expect(h.controller.addAddressRequest, isNull);
      h.controller.requestAddAddress();
      expect(h.controller.addAddressRequest, 1);
      expect(discovery.searches, hasLength(2));
      h.controller.dismissScanners();
      expect(h.controller.addAddressRequest, isNull);
      h.controller.requestAddAddress();
      expect(h.controller.addAddressRequest, 2);
      expect(h.controller.scannersRequested, isTrue);
      expect(discovery.searches, hasLength(3));
    });
  });

  group('add', () {
    test('the first saved scanner is selected and gets one attempt', () async {
      final h = harness();
      await h.connect(a());
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      expect(h.controller.selected?.address, a());
      expect(endpoints, hasLength(1));
    });

    test('a scanner is saved before it is checked', () async {
      final h = harness();
      final closed = b();
      await fakeB.close();
      await h.connect(closed);
      expect(h.session.phase, SessionPhase.disconnected);
      expect(h.controller.scanners.single.address, closed);
      expect(h.controller.selected?.address, closed);
      fakeB = await FakeScanner.start();
    });

    test('another scanner added through add keeps the selection', () async {
      final h = harness();
      await h.connect(a());
      final firstId = h.controller.selectedScannerId;
      await h.controller.add(b());
      expect(h.controller.scanners, hasLength(2));
      expect(h.controller.selectedScannerId, firstId);
      expect(endpoints, hasLength(1));
      expect(h.session.phase, SessionPhase.ready);
    });

    test('a duplicate Add keeps the name and the pin', () async {
      final pin = 'cd' * 32;
      final storage = MemoryStorage(
        snapshotWith([
          {
            'id': 'x1',
            'address': a(),
            'userName': 'Office',
            'foundName': null,
            'trustedCertificateSha256': pin,
          },
        ], 'x1'),
      );
      final h = harness(storage: storage);
      await h.connect('  ${a()}  ');
      final s = h.controller.scanners.single;
      expect(s.id, 'x1');
      expect(s.userName, 'Office');
      expect(s.trustedCertificateSha256, pin);
    });

    test('a failed write reports the failure and changes nothing', () async {
      final h = harness();
      h.storage.failWrite = true;
      await expectLater(
        h.connect(a()),
        throwsA(isA<ScannerStoreWriteException>()),
      );
      expect(h.controller.scanners, isEmpty);
      expect(endpoints, isEmpty);
      expect(h.session.phase, SessionPhase.disconnected);
    });
  });

  group('selection', () {
    test(
      'selection write blocks a scan until the new selection connects',
      () async {
        final storage = BlockableStorage();
        final h = harness(storage: storage);
        await h.connect(a());
        await h.controller.add(b());
        final second = h.controller.scanners.last.id;
        storage.blockNextWrite();
        final selection = h.controller.select(second);
        await storage.writeStarted;
        await h.session.scanNextPage();
        expect(fakeA.requestsFor('CreateScanJob'), isEmpty);
        expect(h.session.phase, SessionPhase.ready);
        storage.releaseWrite();
        await selection;
        await h.session.connect();
        expect(h.session.address, b());
        expect(h.session.phase, SessionPhase.ready);
      },
    );

    test('selected removal write blocks a scan', () async {
      final storage = BlockableStorage();
      final h = harness(storage: storage);
      await h.connect(a());
      await h.controller.add(b());
      final selected = h.controller.selectedScannerId!;
      storage.blockNextWrite();
      final removal = h.controller.remove(selected);
      await storage.writeStarted;
      await h.session.scanNextPage();
      expect(fakeA.requestsFor('CreateScanJob'), isEmpty);
      storage.releaseWrite();
      await removal;
    });

    test('a new selection closes the old client, clears the preview and '
        'connects to the new scanner', () async {
      final h = harness();
      await h.connect(a());
      await h.controller.add(b());
      await h.session.preview();
      expect(h.session.previewPage, isNotNull);
      final other = h.controller.scanners.last.id;
      await h.controller.select(other);
      expect(h.session.previewPage, isNull);
      expect(h.session.capabilities, isNull);
      await h.session.connect();
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      expect(h.session.address, b());
      expect(endpoints.map((e) => e.port), [
        fakeA.endpoint.port,
        fakeB.endpoint.port,
      ]);
      expect(h.leftovers().whereType<File>(), isEmpty);
    });

    test('pages lock the selection and the removal of the selected scanner; '
        'rename, add and removal of another stay open', () async {
      final h = harness();
      await h.connect(a());
      await h.controller.add(b());
      await h.session.scanNextPage();
      expect(h.session.pageCount, 1);
      final first = h.controller.scanners.first.id;
      final second = h.controller.scanners.last.id;
      await expectLater(
        h.controller.select(second),
        throwsA(isA<ScannerChangeBlocked>()),
      );
      await expectLater(
        h.controller.remove(first),
        throwsA(isA<ScannerChangeBlocked>()),
      );
      await expectLater(h.connect(b()), throwsA(isA<ScannerChangeBlocked>()));
      expect(h.controller.selectedScannerId, first);
      await h.controller.rename(second, 'Spare');
      await h.controller.remove(second);
      expect(h.controller.scanners.single.id, first);
      expect(h.session.pageCount, 1);
      expect(h.session.phase, SessionPhase.ready);
    });

    test('a connection in progress locks the selection', () async {
      final gate = Completer<void>();
      final h = harness(
        openTrace: () async {
          await gate.future;
          return null;
        },
      );
      final connecting = h.connect(a());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(h.session.phase, SessionPhase.connecting);
      await expectLater(
        h.controller.select('other'),
        completes,
      ); // An unknown id changes nothing and needs no lock.
      final id = h.controller.selectedScannerId!;
      await expectLater(
        h.controller.remove(id),
        throwsA(isA<ScannerChangeBlocked>()),
      );
      gate.complete();
      await connecting;
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
    });

    test('a connection in progress does not block a click on another '
        'scanner; it cancels the attempt', () async {
      final gate = Completer<void>();
      var traces = 0;
      final h = harness(
        openTrace: () async {
          if (++traces == 2) await gate.future;
          return null;
        },
      );
      await h.connect(a());
      await h.controller.add(b());
      final first = h.controller.selectedScannerId!;
      final second = h.controller.scanners.last.id;
      await h.controller.select(second); // The second attempt waits.
      expect(h.session.phase, SessionPhase.connecting);
      expect(h.controller.selectLockReason(), isNull);
      expect(h.controller.lockReason(), isNotNull);
      await h.controller.select(first);
      await h.session.connect();
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      expect(h.session.address, a());
      endpoints.clear();
      gate.complete();
      await settle();
      expect(endpoints, isEmpty, reason: 'the cancelled attempt never runs');
      expect(h.controller.selectedScannerId, first);
      expect(h.session.phase, SessionPhase.ready);
    });

    test('a running scan locks the selection', () async {
      final h = harness();
      await h.connect(a());
      await h.controller.add(b());
      fakeA.stallAt = 1000;
      final scan = h.session.scanNextPage();
      await fakeA.stalled.future;
      await expectLater(
        h.controller.select(h.controller.scanners.last.id),
        throwsA(isA<ScannerChangeBlocked>()),
      );
      await h.session.cancel();
      await scan;
    });

    test('removing the selected scanner selects the first remaining one and '
        'connects; removing the last shows No Scanner', () async {
      final h = harness();
      await h.connect(a());
      await h.controller.add(b());
      final first = h.controller.selectedScannerId!;
      await h.controller.remove(first);
      expect(h.controller.selected?.address, b());
      await h.session.connect();
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      expect(h.session.address, b());
      await h.controller.remove(h.controller.selectedScannerId!);
      expect(h.controller.selected, isNull);
      expect(h.session.phase, SessionPhase.disconnected);
      expect(h.session.capabilities, isNull);
      expect(h.session.status, 'No scanner. Add a scanner to start.');
    });

    test('a failed connection keeps the selection and Retry reconnects to '
        'the same scanner', () async {
      var calls = 0;
      final h = harness(
        clientFactory: (e, t, {pin}) {
          endpoints.add(e);
          return ++calls == 1
              ? _Denied(e)
              : WsdClient(e, trace: t, busyRetryDelays: const []);
        },
      );
      await h.connect(a());
      final id = h.controller.selectedScannerId;
      expect(h.session.canRetry, isTrue);
      expect(h.controller.selectedScannerId, id);
      await h.session.retry();
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      expect(h.controller.selectedScannerId, id);
      expect(endpoints, [endpoints.first, endpoints.first]);
    });
  });

  group('stale results', () {
    test('a result after removal is ignored', () async {
      final gate = Completer<void>();
      final h = harness(
        openTrace: () async {
          await gate.future;
          return null;
        },
      );
      final connecting = h.connect(a());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      h.controller.lockReason = () => null; // Simulate a racing removal.
      await h.controller.remove(h.controller.selectedScannerId!);
      gate.complete();
      await connecting;
      expect(endpoints, isEmpty);
      expect(h.session.capabilities, isNull);
      expect(h.session.phase, SessionPhase.disconnected);
      expect(h.session.status, 'No scanner. Add a scanner to start.');
    });

    test('a result of a superseded attempt is ignored', () async {
      final gate = Completer<void>();
      var traces = 0;
      final h = harness(
        openTrace: () async {
          if (++traces == 1) await gate.future;
          return null;
        },
      );
      final first = h.connect(a());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      h.controller.lockReason = () => null; // Simulate a racing selection.
      await h.controller.addAndSelect(b());
      await h.session.connect();
      expect(h.session.address, b());
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      gate.complete();
      await first;
      expect(h.session.address, b());
      expect(h.session.phase, SessionPhase.ready);
      expect(endpoints.map((e) => e.port), [fakeB.endpoint.port]);
    });

    test('a result after disposal is ignored', () async {
      final gate = Completer<void>();
      final h = harness(
        openTrace: () async {
          await gate.future;
          return null;
        },
      );
      final connecting = h.connect(a());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      h.session.dispose();
      gate.complete();
      await connecting;
      expect(endpoints, isEmpty);
    });
  });

  group('row checks', () {
    final pinA = 'ab' * 32;

    test('opening Scanners checks every saved scanner except the selected '
        'one', () async {
      final rows = <Uri>[];
      final h = harness(
        rowClientFactory: (e, t, {pin}) {
          rows.add(e);
          return WsdClient(e, trace: t, busyRetryDelays: const []);
        },
      );
      await h.connect(a());
      await h.controller.add(b());
      rows.clear(); // Ignore the check that Add started.
      final second = h.controller.scanners.last.id;
      h.controller.requestScanners();
      expect(h.controller.rowState(second), ScannerRowState.checking);
      await settle();
      expect(rows.map((e) => e.port), [fakeB.endpoint.port]);
      expect(h.controller.rowState(second), ScannerRowState.ready);
    });

    test('the selected row shows the session state', () async {
      final gate = Completer<void>();
      final h = harness(
        openTrace: () async {
          await gate.future;
          return null;
        },
      );
      final connecting = h.connect(a());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final id = h.controller.selectedScannerId!;
      expect(h.controller.rowState(id), ScannerRowState.connecting);
      h.controller.checkSavedScanners();
      expect(h.controller.rowState(id), ScannerRowState.connecting);
      gate.complete();
      await connecting;
      expect(h.controller.rowState(id), ScannerRowState.ready);
    });

    test(
      'a failed connection shows Not reachable on the selected row',
      () async {
        final closed = b();
        await fakeB.close();
        final h = harness();
        await h.connect(closed);
        expect(
          h.controller.rowState(h.controller.selectedScannerId!),
          ScannerRowState.notReachable,
        );
        fakeB = await FakeScanner.start();
      },
    );

    test('an offline manual scanner stays saved as Not reachable and gets '
        'its name on a later check', () async {
      final closed = b();
      final port = fakeB.endpoint.port;
      await fakeB.close();
      var online = false;
      final h = harness(
        rowClientFactory: (e, t, {pin}) => online
            ? _Named(e, 'Hall Scanner')
            : WsdClient(e, trace: t, busyRetryDelays: const []),
      );
      await h.connect(a());
      await h.controller.add(closed);
      await settle();
      final saved = h.controller.scanners.last;
      expect(saved.endpoint.port, port);
      expect(h.controller.rowState(saved.id), ScannerRowState.notReachable);
      expect(saved.foundName, isNull);
      online = true;
      h.controller.checkSavedScanners();
      await settle();
      expect(h.controller.rowState(saved.id), ScannerRowState.ready);
      expect(h.controller.scanners.last.foundName, 'Hall Scanner');
      expect(h.controller.scanners.last.displayName, 'Hall Scanner');
      fakeB = await FakeScanner.start();
    });

    test('a successful connection records the found name', () async {
      final h = harness(
        clientFactory: (e, t, {pin}) => _Named(e, 'Desk Scanner'),
      );
      await h.connect(a());
      await settle();
      expect(h.controller.selected?.foundName, 'Desk Scanner');
    });

    test('a TLS failure in a row check shows Not reachable and starts no '
        'job', () async {
      final clients = <_Tls>[];
      final h = harness(
        rowClientFactory: (e, t, {pin}) {
          final c = _Tls(e);
          clients.add(c);
          return c;
        },
      );
      await h.connect(a());
      await h.controller.add(b());
      await settle();
      expect(
        h.controller.rowState(h.controller.scanners.last.id),
        ScannerRowState.notReachable,
      );
      expect(clients.single.calls, ['getScannerElements']);
      expect(clients.single.closed, isTrue);
    });

    test('a check is bounded by the timeout', () async {
      final h = harness(
        rowClientFactory: (e, t, {pin}) => _Hung(e),
        rowTimeout: const Duration(milliseconds: 30),
      );
      await h.connect(a());
      await h.controller.add(b());
      await settle();
      expect(
        h.controller.rowState(h.controller.scanners.last.id),
        ScannerRowState.notReachable,
      );
    });

    test('a pin and a user name survive a check', () async {
      final storage = MemoryStorage(
        snapshotWith([
          {
            'id': 'x1',
            'address': a(),
            'userName': null,
            'foundName': null,
            'trustedCertificateSha256': null,
          },
          {
            'id': 'x2',
            'address': b(),
            'userName': 'Office',
            'foundName': null,
            'trustedCertificateSha256': pinA,
          },
        ], 'x1'),
      );
      final h = harness(
        storage: storage,
        rowClientFactory: (e, t, {pin}) => _Named(e, 'Found'),
      );
      await h.controller.start();
      h.controller.checkSavedScanners();
      await settle();
      final s = h.controller.scanners.last;
      expect(s.userName, 'Office');
      expect(s.foundName, 'Found');
      expect(s.trustedCertificateSha256, pinA);
    });

    test('a result after removal is ignored', () async {
      final gate = Completer<void>();
      final h = harness(
        rowClientFactory: (e, t, {pin}) => _Gated(e, gate.future),
      );
      await h.connect(a());
      await h.controller.add(b());
      final id = h.controller.scanners.last.id;
      await h.controller.remove(id);
      gate.complete();
      await settle();
      expect(h.controller.rowState(id), ScannerRowState.notChecked);
      expect(h.controller.scanners, hasLength(1));
      expect(h.storage.text, isNot(contains('Gated')));
    });

    test('a result after the scanner became selected is ignored', () async {
      final gate = Completer<void>();
      final h = harness(
        rowClientFactory: (e, t, {pin}) => _Gated(e, gate.future),
      );
      await h.connect(a());
      await h.controller.add(b());
      final id = h.controller.scanners.last.id;
      await h.controller.select(id);
      gate.complete();
      await settle();
      expect(h.controller.scanners.last.foundName, isNot('Gated'));
      expect(h.controller.rowState(id), ScannerRowState.ready);
    });

    test('a superseded check is ignored', () async {
      final gates = <Completer<void>>[];
      final h = harness(
        rowClientFactory: (e, t, {pin}) {
          final g = Completer<void>();
          gates.add(g);
          return _Gated(e, g.future, fail: gates.length == 1);
        },
      );
      await h.connect(a());
      await h.controller.add(b());
      h.controller.checkSavedScanners();
      expect(gates, hasLength(2));
      final id = h.controller.scanners.last.id;
      gates[0].complete(); // The old check fails; its result must not count.
      await settle();
      expect(h.controller.rowState(id), ScannerRowState.checking);
      gates[1].complete();
      await settle();
      expect(h.controller.rowState(id), ScannerRowState.ready);
    });

    test('a result after disposal is ignored', () async {
      final gate = Completer<void>();
      final h = harness(
        rowClientFactory: (e, t, {pin}) => _Gated(e, gate.future),
      );
      await h.connect(a());
      await h.controller.add(b());
      var notified = 0;
      h.controller.addListener(() => notified++);
      h.controller.dispose();
      gate.complete();
      await settle();
      expect(notified, 0);
    });
  });

  group('discovery', () {
    test('opening Scanners starts a pass; Search Again starts a new one and '
        'drops the old results', () async {
      final discovery = _FakeDiscovery();
      final h = harness(discovery: discovery);
      await h.controller.start();
      h.controller.requestScanners();
      expect(discovery.searches, hasLength(1));
      expect(h.controller.discoveryState, DiscoveryState.searching);
      discovery.searches[0].emit(
        DiscoveryFound(
          endpoint: Uri.parse('http://192.0.2.7:5357'),
          name: 'One',
        ),
      );
      await settle();
      expect(h.controller.discovered.single.name, 'One');
      h.controller.searchAgain();
      await settle();
      expect(discovery.searches, hasLength(2));
      expect(discovery.searches[0].cancelled, isTrue);
      expect(h.controller.discovered, isEmpty);
      // The old pass is over; its late event changes nothing.
      discovery.searches[0].emit(
        DiscoveryFound(
          endpoint: Uri.parse('http://192.0.2.8:5357'),
          name: 'Old',
        ),
      );
      discovery.searches[1].emit(const DiscoveryFinished(0));
      await settle();
      expect(h.controller.discovered, isEmpty);
      expect(h.controller.discoveryState, DiscoveryState.finished);
    });

    test('Local Network denial differs from a search failure', () async {
      final discovery = _FakeDiscovery();
      final h = harness(discovery: discovery);
      await h.controller.start();
      h.controller.searchAgain();
      discovery.searches[0].emit(const DiscoveryAccessDenied());
      await settle();
      expect(h.controller.discoveryState, DiscoveryState.accessDenied);
      h.controller.searchAgain();
      discovery.searches[1].emit(const DiscoveryFailed());
      await settle();
      expect(h.controller.discoveryState, DiscoveryState.failed);
    });

    test('a found scanner with the same endpoint replaces its row', () async {
      final discovery = _FakeDiscovery();
      final h = harness(discovery: discovery);
      await h.controller.start();
      h.controller.searchAgain();
      final endpoint = Uri.parse('http://192.0.2.7:5357');
      discovery.searches[0]
        ..emit(DiscoveryFound(endpoint: endpoint, name: 'A'))
        ..emit(DiscoveryFound(endpoint: endpoint, name: 'B'));
      await settle();
      expect(h.controller.discovered.single.name, 'B');
    });

    test('closing Scanners cancels the search', () async {
      final discovery = _FakeDiscovery();
      final h = harness(discovery: discovery);
      await h.controller.start();
      h.controller.requestScanners();
      h.controller.dismissScanners();
      await settle();
      expect(discovery.searches.single.cancelled, isTrue);
      expect(h.controller.discoveryState, DiscoveryState.idle);
    });
  });
}

/// A client whose request fails as a local network denial.
class _Denied extends WsdClient {
  _Denied(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannerCapabilities> getScannerElements() =>
      Future.error(const SocketException('x', osError: OSError('', 65)));
}

/// A client that reports a scanner name.
class _Named extends WsdClient {
  _Named(super.endpoint, this.scannerName) : super(busyRetryDelays: const []);

  final String scannerName;

  @override
  Future<ScannerCapabilities> getScannerElements() async => _caps(scannerName);
}

ScannerCapabilities _caps(String? name) => ScannerCapabilities(
  formats: const ['jfif'],
  colorModes: const ['RGB24'],
  resolutions: const [300],
  maxWidth: 8500,
  maxHeight: 11700,
  name: name,
);

/// A client whose TLS handshake is rejected. It records the calls.
class _Tls extends WsdClient {
  _Tls(super.endpoint) : super(busyRetryDelays: const []);

  final calls = <String>[];
  bool closed = false;

  @override
  Future<ScannerCapabilities> getScannerElements() {
    calls.add('getScannerElements');
    return Future.error(
      CertificateUntrusted(
        host: endpoint.host,
        port: endpoint.port,
        observedDigest: 'ab' * 32,
      ),
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

/// A client that never answers.
class _Hung extends WsdClient {
  _Hung(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannerCapabilities> getScannerElements() =>
      Completer<ScannerCapabilities>().future;
}

/// A client that answers when [gate] completes, with the name `Gated` or a
/// failure.
class _Gated extends WsdClient {
  _Gated(super.endpoint, this.gate, {this.fail = false})
    : super(busyRetryDelays: const []);

  final Future<void> gate;
  final bool fail;

  @override
  Future<ScannerCapabilities> getScannerElements() async {
    await gate;
    if (fail) throw const SocketException('x');
    return _caps('Gated');
  }
}

class _FakeDiscovery implements ScannerDiscovery {
  final searches = <_FakeSearch>[];

  @override
  DiscoverySearch search() {
    final s = _FakeSearch();
    searches.add(s);
    return s;
  }
}

class _FakeSearch implements DiscoverySearch {
  final _events = StreamController<DiscoveryEvent>.broadcast();
  bool cancelled = false;

  void emit(DiscoveryEvent event) => _events.add(event);

  @override
  Stream<DiscoveryEvent> get events => _events.stream;

  @override
  Future<void> cancel() async => cancelled = true;
}
