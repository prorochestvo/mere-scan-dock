import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/scanner_controller.dart';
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

  String a() => '127.0.0.1:${fakeA.endpoint.port}';
  String b() => '127.0.0.1:${fakeB.endpoint.port}';

  ClientFactory recording() => (e, t) {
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
  }) {
    final h = SessionHarness(
      root,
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

    test('an empty store requests the Scanners surface; dismissing leaves '
        'the session usable', () async {
      final h = harness();
      await h.controller.start();
      expect(h.controller.scannersRequested, isFalse);
      h.controller.requestScannersIfEmpty();
      expect(h.controller.scannersRequested, isTrue);
      h.controller.dismissScanners();
      expect(h.controller.scannersRequested, isFalse);
      expect(h.session.phase, SessionPhase.disconnected);
      await h.connect(a());
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
    });

    test('a saved selection requests no surface', () async {
      final h = harness(store: MemoryStore(a()));
      await h.controller.start();
      h.controller.requestScannersIfEmpty();
      expect(h.controller.scannersRequested, isFalse);
      await h.session.connect();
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
      await h.connect(a());
      expect(h.session.statusIsError, isTrue);
      expect(h.session.status, contains('cannot be written'));
      expect(h.controller.scanners, isEmpty);
      expect(endpoints, isEmpty);
      expect(h.session.phase, SessionPhase.disconnected);
    });
  });

  group('selection', () {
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
      await expectLater(
        h.connect(b()),
        completes,
      ); // The session shows the lock as a status.
      expect(h.session.statusIsError, isTrue);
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
        clientFactory: (e, t) {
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
}

/// A client whose request fails as a local network denial.
class _Denied extends WsdClient {
  _Denied(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannerCapabilities> getScannerElements() =>
      Future.error(const SocketException('x', osError: OSError('', 65)));
}
