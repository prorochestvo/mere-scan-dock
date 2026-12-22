import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:merescandock/document/document.dart';
import 'package:merescandock/wsd/wsd.dart';
import 'package:merescandock/ui/scan_session.dart';

import '../wsd/fake_scanner.dart';
import 'support.dart';

void main() {
  late FakeScanner fake;
  late Directory root;
  late SessionHarness h;
  late CapturingExporter exporter;

  setUp(() async {
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('ui-test-');
    h = SessionHarness(root);
    exporter = h.exporter as CapturingExporter;
  });

  tearDown(() async {
    h.session.dispose();
    await fake.close();
    root.deleteSync(recursive: true);
  });

  String address() => '127.0.0.1:${fake.endpoint.port}';

  Future<void> connect() async {
    // The fake listens on /scanner at its own port; a bare host:port gives it.
    await h.session.connect(address());
    expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
  }

  test('connect remembers the address and offers the HP defaults', () async {
    await connect();
    expect(h.store.value, address());
    expect(h.session.colorMode, 'Grayscale8');
    expect(h.session.resolution, 150);
  });

  test('two pages then Done export a two-page PDF in scan order and clear the '
      'session', () async {
    await connect();
    var served = 0; // The fake counts pages per job; each scan is one job.
    fake.pageImage = (_) => ++served == 1
        ? fake.jpeg
        : Uint8List.fromList(
            img.encodeJpg(img.Image(width: 400, height: 500, numChannels: 1)),
          );
    await h.session.scanNextPage();
    await h.session.scanNextPage();
    expect(h.session.pageCount, 2, reason: h.session.status);
    await h.session.done();
    final bytes = exporter.bytes!;
    expect(pdfPageCount(bytes), 2);
    final boxes = pdfMediaBoxes(bytes);
    expect(boxes, hasLength(2));
    expect(boxes[0].$1, greaterThan(boxes[1].$1), reason: '$boxes');
    expect(h.session.pageCount, 0);
    expect(h.session.status, contains('Saved to'));
    expect(h.leftovers(), isEmpty);
  });

  test('discard deletes the pages and the files', () async {
    await connect();
    await h.session.scanNextPage();
    expect(h.leftovers(), isNotEmpty);
    h.session.discard();
    expect(h.session.pageCount, 0);
    expect(h.leftovers(), isEmpty);
  });

  test('a failed export keeps the pages and reports the error', () async {
    await connect();
    await h.session.scanNextPage();
    exporter.failWith = const FileSystemException('disk full');
    await h.session.done();
    expect(h.session.pageCount, 1);
    expect(h.session.statusIsError, isTrue);
    expect(h.session.status, contains('The pages are kept'));
    expect(h.session.phase, SessionPhase.ready);
    exporter.failWith = null;
    await h.session.done();
    expect(pdfPageCount(exporter.bytes!), 1);
  });

  test('a dismissed export keeps the pages', () async {
    await connect();
    await h.session.scanNextPage();
    exporter.dismiss = true;
    await h.session.done();
    expect(h.session.pageCount, 1);
    expect(h.session.status, contains('pages are kept'));
  });

  test('cancel mid-scan keeps completed pages and removes raw files', () async {
    await connect();
    await h.session.scanNextPage();
    fake.stallAt = 1000;
    final scan = h.session.scanNextPage();
    await fake.stalled.future;
    expect(h.session.phase, SessionPhase.scanning);
    await h.session.cancel();
    await scan;
    expect(h.session.phase, SessionPhase.ready);
    expect(h.session.pageCount, 1);
    expect(h.session.statusIsError, isFalse);
    expect(h.session.status, contains('cancelled'));
    expect(fake.requestsFor('CancelJob'), hasLength(1));
    final raw = h.leftovers().where((e) => e.path.contains('raw-'));
    expect(raw, isEmpty);
  });

  test('a second tap during a scan starts no second job', () async {
    await connect();
    fake.stallAt = 1000;
    final first = h.session.scanNextPage();
    await fake.stalled.future;
    await h.session.scanNextPage();
    expect(fake.requestsFor('CreateScanJob'), hasLength(1));
    await h.session.cancel();
    await first;
  });

  test('a busy scanner gives a busy status and allows a retry', () async {
    await connect();
    fake.createFaultSubcode = 'ServerErrorNotAcceptingJobs';
    await h.session.scanNextPage();
    expect(h.session.phase, SessionPhase.ready);
    expect(h.session.statusIsError, isTrue);
    expect(h.session.status, contains('busy'));
    expect(h.session.pageCount, 0);
    fake.createFaultSubcode = null;
    await h.session.scanNextPage();
    expect(h.session.pageCount, 1);
  });

  test('a lost job reply tells the user to check the scanner', () async {
    await connect();
    fake.createMode = CreateMode.drop;
    await h.session.scanNextPage();
    expect(h.session.status, contains('Check the scanner'));
  });

  test('an invalid address sets an error and does not connect', () async {
    await h.session.connect('host:99999');
    expect(h.session.phase, SessionPhase.disconnected);
    expect(h.session.statusIsError, isTrue);
    expect(h.session.status, contains('port'));
    expect(h.store.value, isNull);
  });

  test('an unreachable endpoint differs from a non-WS-Scan endpoint', () async {
    final closed = await FakeScanner.start();
    final port = closed.endpoint.port;
    await closed.close();
    await h.session.connect('127.0.0.1:$port');
    expect(h.session.status, contains('Cannot reach the scanner'));

    final web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    web.listen((r) {
      r.response
        ..headers.contentType = ContentType.html
        ..write('<html>hello</html>')
        ..close();
    });
    await h.session.connect('127.0.0.1:${web.port}');
    await web.close(force: true);
    expect(h.session.status, contains('not look like a WS-Scan scanner'));
    expect(h.session.phase, SessionPhase.disconnected);
    expect(h.store.value, isNull);
  });

  test('disposing the session deletes its temporary files', () async {
    await connect();
    await h.session.scanNextPage();
    h.session.dispose();
    expect(h.leftovers(), isEmpty);
  });

  test('restoreAddress loads the remembered address', () async {
    final s = SessionHarness(root, store: MemoryStore('192.0.2.10'));
    await s.session.restoreAddress();
    expect(s.session.address, '192.0.2.10');
    s.session.dispose();
  });

  test('a temporary root that does not exist yet is created', () async {
    // On macOS, path_provider returns Caches/<bundle id> without creating it.
    final missing = Directory('${root.path}/not-created/yet');
    final local = SessionHarness(root, tempRoot: () async => missing);
    addTearDown(local.session.dispose);
    await local.session.connect(address());
    await local.session.scanNextPage();
    expect(local.session.pageCount, 1, reason: local.session.status);
  });

  group('cancel and dispose', () {
    test('cancel while the temp dir is created starts no scan', () async {
      final gate = Completer<void>();
      final s = SessionHarness(
        root,
        tempRoot: () async {
          await gate.future;
          return root;
        },
      );
      await s.session.connect(address());
      final scan = s.session.scanNextPage();
      await s.session.cancel();
      gate.complete();
      await scan;
      expect(fake.requestsFor('CreateScanJob'), isEmpty);
      expect(s.session.phase, SessionPhase.ready);
      expect(s.session.pageCount, 0);
      expect(s.session.status, contains('cancelled'));
      expect(s.session.statusIsError, isFalse);
      s.session.dispose();
    });

    test('cancel while the page is processed adds no page', () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      final s = SessionHarness(
        root,
        pageProcessor:
            (
              page, {
              required directory,
              required index,
              tonal = const TonalAdjustment(),
            }) async {
              final processed = await processPage(
                page,
                directory: directory,
                index: index,
                tonal: tonal,
              );
              started.complete();
              await gate.future;
              return processed;
            },
      );
      await s.session.connect(address());
      final scan = s.session.scanNextPage();
      await started.future;
      await s.session.cancel();
      gate.complete();
      await scan;
      expect(s.session.pageCount, 0);
      expect(s.session.phase, SessionPhase.ready);
      expect(s.session.status, contains('cancelled'));
      expect(s.leftovers().where((e) => e.path.endsWith('.jpg')), isEmpty);
      s.session.dispose();
    });

    test(
      'dispose while the exporter runs keeps the PDF until it returns',
      () async {
        final gated = GatedExporter();
        final s = SessionHarness(root, exporter: gated);
        await s.session.connect(address());
        await s.session.scanNextPage();
        final done = s.session.done();
        await gated.started.future;
        s.session.dispose();
        gated.release.complete();
        await done;
        expect(gated.pdfExistedWhileWaiting, isTrue);
        expect(s.leftovers(), isEmpty);
      },
    );

    test('dispose before the exporter starts skips the export', () async {
      final gated = GatedExporter();
      final s = SessionHarness(root, exporter: gated);
      await s.session.connect(address());
      await s.session.scanNextPage();
      final done = s.session.done();
      s.session.dispose();
      await done;
      expect(gated.calls, 0);
      expect(s.leftovers(), isEmpty);
    });

    test('dispose while the temp dir is pending leaves no directory', () async {
      final gate = Completer<void>();
      final s = SessionHarness(
        root,
        tempRoot: () async {
          await gate.future;
          return root;
        },
      );
      await s.session.connect(address());
      final scan = s.session.scanNextPage();
      s.session.dispose();
      gate.complete();
      await scan;
      expect(s.leftovers(), isEmpty);
      expect(fake.requestsFor('CreateScanJob'), isEmpty);
    });

    test(
      'dispose while a later page temp dir is pending starts no scan',
      () async {
        final holder = GateHolder();
        CountingClient? client;
        final s = SessionHarness(
          root,
          tempRoot: () async => GatedDirectory(root, holder),
          clientFactory: (e, t) => client = CountingClient(e),
        );
        await s.session.connect(address());
        await s.session.scanNextPage();
        expect(client!.scans, 1);
        final gate = Completer<void>();
        holder.gate = gate.future;
        final scan = s.session.scanNextPage();
        await holder.waiting.future;
        s.session.dispose();
        gate.complete();
        await scan;
        expect(client!.scans, 1);
      },
    );

    test('dispose after scanPage returned skips processing', () async {
      final gate = Completer<void>();
      var processed = 0;
      GatedClient? client;
      final s = SessionHarness(
        root,
        clientFactory: (e, t) => client = GatedClient(e, gate.future),
        pageProcessor:
            (
              page, {
              required directory,
              required index,
              tonal = const TonalAdjustment(),
            }) {
              processed++;
              return processPage(
                page,
                directory: directory,
                index: index,
                tonal: tonal,
              );
            },
      );
      await s.session.connect(address());
      final scan = s.session.scanNextPage();
      await client!.returned.future;
      s.session.dispose();
      gate.complete();
      await scan;
      expect(processed, 0);
      expect(s.leftovers(), isEmpty);
    });

    test(
      'dispose mid-scan sends one CancelJob before the client closes',
      () async {
        await connect();
        fake.stallAt = 1000;
        final scan = h.session.scanNextPage();
        await fake.stalled.future;
        h.session.dispose();
        await scan;
        for (var i = 0; i < 50; i++) {
          if (fake.requestsFor('CancelJob').isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(fake.requestsFor('CancelJob'), hasLength(1));
        expect(h.leftovers(), isEmpty);
      },
    );

    test('dispose during the trace open creates no client', () async {
      final gate = Completer<void>();
      var clients = 0;
      final s = SessionHarness(
        root,
        openTrace: () async {
          await gate.future;
          return null;
        },
        clientFactory: (e, t) {
          clients++;
          return WsdClient(e, trace: t);
        },
      );
      final connecting = s.session.connect(address());
      s.session.dispose();
      gate.complete();
      await connecting;
      expect(clients, 0);
    });
  });

  test('a failing debug trace does not block the connection', () async {
    final s = SessionHarness(
      root,
      openTrace: () async => throw const FileSystemException('no space'),
    );
    await s.session.connect(address());
    expect(s.session.phase, SessionPhase.ready, reason: s.session.status);
    s.session.dispose();
  });

  test('an unexpected reply while scanning is not the connect text', () async {
    await connect();
    fake.retrieveFaultSubcode = 'ClientErrorNoImagesAvailable';
    await h.session.scanNextPage();
    expect(h.session.statusIsError, isTrue);
    expect(
      h.session.status,
      'The scanner sent an unexpected reply. Scan the page again.',
    );
  });
}
