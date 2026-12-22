import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/ui/scan_session.dart';

import '../wsd/fake_scanner.dart';
import 'support.dart';

void main() {
  late FakeScanner fake;
  late Directory root;
  late SessionHarness h;

  setUp(() async {
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('ui-test-');
    h = SessionHarness(root);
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

  test(
    'two pages then Done export a two-page PDF and clear the session',
    () async {
      await connect();
      await h.session.scanNextPage();
      await h.session.scanNextPage();
      expect(h.session.pageCount, 2, reason: h.session.status);
      await h.session.done();
      expect(pdfPageCount(h.exporter.bytes!), 2);
      expect(h.session.pageCount, 0);
      expect(h.session.status, contains('Saved to'));
      expect(h.leftovers(), isEmpty);
    },
  );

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
    h.exporter.failWith = const FileSystemException('disk full');
    await h.session.done();
    expect(h.session.pageCount, 1);
    expect(h.session.statusIsError, isTrue);
    expect(h.session.status, contains('The pages are kept'));
    expect(h.session.phase, SessionPhase.ready);
    h.exporter.failWith = null;
    await h.session.done();
    expect(pdfPageCount(h.exporter.bytes!), 1);
  });

  test('a dismissed export keeps the pages', () async {
    await connect();
    await h.session.scanNextPage();
    h.exporter.dismiss = true;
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
}
