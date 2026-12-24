import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:merescandock/document/document.dart';
import 'package:merescandock/ui/export.dart';
import 'package:merescandock/ui/scan_progress.dart';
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

  test('two pages then Done export a two-page PDF in scan order and keep the '
      'pages', () async {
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
    await h.session.exportPdf();
    final bytes = exporter.bytes!;
    expect(pdfPageCount(bytes), 2);
    final boxes = pdfMediaBoxes(bytes);
    expect(boxes, hasLength(2));
    expect(boxes[0].$1, greaterThan(boxes[1].$1), reason: '$boxes');
    expect(h.session.pageCount, 2);
    expect(h.session.status, contains('Saved to'));
    expect(_exportDirs(h), isEmpty);
  });

  test('new document deletes the pages and the files', () async {
    await connect();
    await h.session.scanNextPage();
    expect(h.leftovers(), isNotEmpty);
    h.session.newDocument();
    expect(h.session.pageCount, 0);
    expect(h.leftovers(), isEmpty);
  });

  test('page file paths never repeat across deletes, previews and a new '
      'document', () async {
    await connect();
    final paths = <String>{};
    void take(String path) {
      expect(paths.add(path), isTrue, reason: 'reused: $path');
    }

    await h.session.scanNextPage();
    take(h.session.pages.last.file.path);
    await h.session.preview();
    take(h.session.previewPage!.file.path);
    h.session.removePage(0);
    await h.session.scanNextPage();
    take(h.session.pages.last.file.path);
    h.session.newDocument();
    await h.session.scanNextPage();
    take(h.session.pages.last.file.path);
  });

  test('a failed export keeps the pages and reports the error', () async {
    await connect();
    await h.session.scanNextPage();
    exporter.failWith = const FileSystemException('disk full');
    await h.session.exportPdf();
    expect(h.session.pageCount, 1);
    expect(h.session.statusIsError, isTrue);
    expect(h.session.status, contains('The pages are kept'));
    expect(h.session.phase, SessionPhase.ready);
    exporter.failWith = null;
    await h.session.exportPdf();
    expect(pdfPageCount(exporter.bytes!), 1);
  });

  test('a dismissed export keeps the pages', () async {
    await connect();
    await h.session.scanNextPage();
    exporter.dismiss = true;
    await h.session.exportPdf();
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

  test('a scan started on the ready notification keeps its progress', () async {
    await connect();
    Future<void>? second;
    void startNext() {
      if (second == null && h.session.phase == SessionPhase.ready) {
        fake.stallAt = 1000;
        second = h.session.scanNextPage();
      }
    }

    final first = h.session.preview();
    h.session.addListener(startNext);
    await first;
    h.session.removeListener(startNext);
    expect(second, isNotNull);
    await fake.stalled.future;
    expect(h.session.phase, SessionPhase.scanning);
    expect(h.session.progress, isNotNull);
    expect(h.session.progressTimerActive, isTrue);
    await h.session.cancel();
    await second;
  });

  test('addressProblem accepts hosts and http or https URLs', () {
    expect(addressProblem(''), isNull);
    expect(addressProblem('192.0.2.10'), isNull);
    expect(addressProblem('https://192.0.2.10:8443/scanner'), isNull);
    expect(addressProblem('host:99999'), contains('port'));
    expect(addressProblem('ftp://192.0.2.10'), contains('http'));
  });

  test('disconnect is refused with pages and allowed without', () async {
    await connect();
    await h.session.scanNextPage();
    expect(h.session.canDisconnect, isFalse);
    h.session.disconnect();
    expect(h.session.phase, SessionPhase.ready);
    h.session.newDocument();
    h.session.disconnect();
    expect(h.session.phase, SessionPhase.disconnected);
    expect(h.session.capabilities, isNull);
  });

  test('disconnect after a denied scan clears the retry', () async {
    final failing = SessionHarness(
      root,
      clientFactory: (e, t) =>
          FlakyScan(e, const SocketException('x', osError: OSError('', 65))),
    );
    addTearDown(failing.session.dispose);
    await failing.session.connect(address());
    await failing.session.scanNextPage();
    expect(failing.session.canRetry, isTrue);
    expect(failing.session.localNetworkDenied, isTrue);
    failing.session.disconnect();
    expect(failing.session.phase, SessionPhase.disconnected);
    expect(failing.session.canRetry, isFalse);
    expect(failing.session.localNetworkDenied, isFalse);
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
        final done = s.session.exportPdf();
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
      final done = s.session.exportPdf();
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

  group('preview', () {
    test('scans at the lowest resolution and is not a document page', () async {
      fake.resolutions = [75, 150, 300];
      await connect();
      h.session.setTonal(const TonalAdjustment(brightness: 0.2));
      final kinds = <ScanKind?>[];
      h.session.addListener(() => kinds.add(h.session.scanKind));
      await h.session.preview();
      expect(h.session.previewPage, isNotNull, reason: h.session.status);
      expect(h.session.pageCount, 0);
      expect(kinds, contains(ScanKind.preview));
      expect(h.session.scanKind, isNull);
      final create = fake.requestsFor('CreateScanJob').single;
      expect(create, contains('>75<'));
      expect(create, contains('Grayscale8'));
    });

    test('a second preview deletes the first file', () async {
      await connect();
      await h.session.preview();
      final first = h.session.previewPage!.file;
      await h.session.preview();
      expect(first.existsSync(), isFalse);
      expect(h.session.previewPage!.file.existsSync(), isTrue);
    });

    test('a real page, a selection and a new document clear it', () async {
      await connect();
      await h.session.scanNextPage();
      await h.session.preview();
      final file = h.session.previewPage!.file;
      h.session.select(0);
      expect(h.session.previewPage, isNull);
      expect(file.existsSync(), isFalse);
      await h.session.preview();
      await h.session.scanNextPage();
      expect(h.session.previewPage, isNull);
      expect(h.session.pageCount, 2);
      await h.session.preview();
      h.session.newDocument();
      expect(h.session.previewPage, isNull);
      expect(h.leftovers(), isEmpty);
    });

    test('Retry after a failed preview scans a preview', () async {
      final failing = SessionHarness(
        root,
        clientFactory: (e, t) =>
            FlakyScan(e, const SocketException('x', osError: OSError('', 65))),
      );
      addTearDown(failing.session.dispose);
      await failing.session.connect(address());
      await failing.session.preview();
      expect(failing.session.canRetry, isTrue);
      expect(failing.session.localNetworkDenied, isTrue);
      await failing.session.retry();
      expect(failing.session.previewPage, isNotNull);
      expect(failing.session.pageCount, 0);
    });

    test('dispose during a preview leaves no files', () async {
      await connect();
      fake.stallAt = 1000;
      final scan = h.session.preview();
      await fake.stalled.future;
      h.session.dispose();
      await scan;
      expect(h.leftovers(), isEmpty);
    });
  });

  group('progress', () {
    late DateTime clock;
    late StagedClient client;
    late SessionHarness p;

    setUp(() async {
      clock = DateTime.utc(2026, 12, 22);
      p = SessionHarness(
        root,
        now: () => clock,
        clientFactory: (e, t) => client = StagedClient(e),
      );
      addTearDown(p.session.dispose);
      await p.session.connect(address());
    });

    Future<void> ticks() => Future<void>.delayed(
      progressInterval * 2 + const Duration(milliseconds: 50),
    );

    test('goes through the stages and notifies only on change', () async {
      var notified = 0;
      p.session.addListener(() => notified++);
      final scan = p.session.scanNextPage();
      await client.jobCreated.future;
      expect(p.session.progress!.stage, ScanStage.starting);
      expect(p.session.progressTimerActive, isTrue);
      client.send(0);
      await ticks();
      expect(p.session.progress!.stage, ScanStage.starting);
      // Nothing changed: the timer stays silent.
      final before = notified;
      await ticks();
      expect(notified, before);
      clock = clock.add(const Duration(seconds: 10));
      client.send(5000);
      await ticks();
      final mid = p.session.progress!;
      expect(mid.stage, ScanStage.transferring);
      expect(mid.fraction, closeTo(0.5, 0.001));
      expect(notified, greaterThan(before));
      client.send(10000);
      await ticks();
      expect(p.session.progress!.stage, ScanStage.finishing);
      client.finish.complete();
      await scan;
      expect(p.session.progress, isNull);
      expect(p.session.progressTimerActive, isFalse);
      final after = notified;
      await ticks();
      expect(notified, after);
    });

    test('dispose cancels the timer', () async {
      final scan = p.session.scanNextPage();
      await client.jobCreated.future;
      expect(p.session.progressTimerActive, isTrue);
      p.session.dispose();
      expect(p.session.progressTimerActive, isFalse);
      client.finish.complete();
      await scan;
    });
  });

  group('edits', () {
    test('run in ready and scanning, not while saving', () async {
      await connect();
      await h.session.scanNextPage();
      await h.session.scanNextPage();
      h.session.rotate(0);
      expect(h.session.pages[0].quarterTurns, 1);
      h.session.reorder(0, 1);
      expect(h.session.pages[1].quarterTurns, 1);
      fake.stallAt = 1000;
      final scan = h.session.scanNextPage();
      await fake.stalled.future;
      h.session.removePage(0);
      expect(h.session.pageCount, 1);
      await h.session.cancel();
      await scan;
      expect(h.session.pageCount, 1);
      fake.stallAt = null;

      final gated = GatedExporter();
      final s = SessionHarness(root, exporter: gated);
      addTearDown(s.session.dispose);
      await s.session.connect(address());
      await s.session.scanNextPage();
      final done = s.session.exportPdf();
      await gated.started.future;
      s.session.removePage(0);
      s.session.rotate(0);
      expect(s.session.pageCount, 1);
      expect(s.session.pages.single.quarterTurns, 0);
      gated.release.complete();
      await done;
    });

    test(
      'a page that completes during a scan is appended at the end',
      () async {
        await connect();
        await h.session.scanNextPage();
        await h.session.scanNextPage();
        h.session.reorder(0, 1);
        await h.session.scanNextPage();
        expect(h.session.pageCount, 3);
        expect(h.session.selectedPage, 2);
      },
    );
  });

  group('export', () {
    late RecordingExporter rec;
    late SessionHarness e;

    setUp(() async {
      rec = RecordingExporter();
      e = SessionHarness(root, exporter: rec);
      addTearDown(e.session.dispose);
      await e.session.connect(address());
      await e.session.scanNextPage();
      await e.session.scanNextPage();
    });

    test('PNG all pages gives numbered names', () async {
      await e.session.export(
        const ExportOptions(format: ExportFormat.png, baseName: 'Doc'),
      );
      expect(rec.names, ['Doc 1.png', 'Doc 2.png']);
      expect(rec.sizes.every((n) => n > 0), isTrue);
      expect(e.session.pageCount, 2);
      expect(e.leftovers().where((f) => f.path.contains('export-')), isEmpty);
    });

    test('JPEG selected page gives one file', () async {
      e.session.select(1);
      await e.session.export(
        const ExportOptions(
          format: ExportFormat.jpeg,
          scope: ExportScope.selected,
          baseName: 'Doc',
        ),
      );
      expect(rec.names, ['Doc.jpg']);
    });

    test('PDF uses all pages even with the selected scope', () async {
      e.session.select(0);
      await e.session.export(
        const ExportOptions(
          format: ExportFormat.pdf,
          scope: ExportScope.selected,
          baseName: 'a/b:c\\d ',
        ),
      );
      expect(rec.names, ['a-b-c-d.pdf']);
      expect(rec.pdfPages, 2);
    });

    test('an empty name falls back to the dated default', () async {
      await e.session.export(
        const ExportOptions(format: ExportFormat.pdf, baseName: '  '),
      );
      expect(rec.names.single, '${e.session.documentName}.pdf');
      expect(e.session.documentName, matches(r'^Scan \d{4}-\d{2}-\d{2}$'));
    });

    test('ExportFailure gives one message and keeps the pages', () async {
      rec.failWith = const ExportFailure(
        failedName: 'Doc 2.png',
        savedCount: 1,
        cause: FileSystemException('disk full'),
      );
      await e.session.export(
        const ExportOptions(format: ExportFormat.png, baseName: 'Doc'),
      );
      expect(e.session.statusIsError, isTrue);
      expect(
        e.session.status,
        startsWith('Saved 1 of 2 files. Doc 2.png was not saved.'),
      );
      expect(e.session.status, contains('disk full'));
      expect(e.session.pageCount, 2);
      expect(e.session.phase, SessionPhase.ready);
    });

    test('ExportFailure for one file names it without a count', () async {
      rec.failWith = const ExportFailure(
        failedName: 'Doc.pdf',
        savedCount: 0,
        cause: FileSystemException('disk full'),
      );
      await e.session.export(
        const ExportOptions(format: ExportFormat.pdf, baseName: 'Doc'),
      );
      expect(e.session.statusIsError, isTrue);
      expect(e.session.status, startsWith('Doc.pdf was not saved.'));
      expect(e.session.status, contains('disk full'));
      expect(e.session.pageCount, 2);
    });
  });

  test('a new document clears pages and name', () async {
    await connect();
    h.session.documentName = 'Taxes';
    await h.session.scanNextPage();
    h.session.newDocument();
    expect(h.session.pageCount, 0);
    expect(h.session.documentName, startsWith('Scan '));
    expect(h.leftovers(), isEmpty);
  });

  test('scannerName is the device name, else the host', () async {
    expect(h.session.scannerName, isNull);
    await connect();
    expect(h.session.scannerName, 'Fake Scanner');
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

List<FileSystemEntity> _exportDirs(SessionHarness h) =>
    h.leftovers().where((e) => e.path.contains('export-')).toList();

/// Fails the first scan with [error], then scans normally.
class FlakyScan extends WsdClient {
  FlakyScan(super.endpoint, this.error) : super(busyRetryDelays: const []);
  final Object error;
  bool failed = false;

  @override
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) {
    if (!failed) {
      failed = true;
      throw UnknownJobOutcome(ScanTransportFailure(error));
    }
    return super.scanPage(settings, jobName: jobName, tempDir: tempDir);
  }
}

/// Reports a job of 10000 expected bytes, then the bytes that the test sends.
class StagedClient extends WsdClient {
  StagedClient(super.endpoint) : super(busyRetryDelays: const []);
  final jobCreated = Completer<void>();
  final finish = Completer<void>();
  void Function(int)? _onProgress;

  void send(int bytes) => _onProgress!(bytes);

  @override
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) async {
    _onProgress = onProgress;
    onJob?.call(
      const ScanJob(
        jobId: '1',
        jobToken: 't',
        numberOfLines: 100,
        bytesPerLine: 100,
      ),
    );
    jobCreated.complete();
    onProgress?.call(0);
    await finish.future;
    return super.scanPage(settings, jobName: jobName, tempDir: tempDir);
  }
}

/// Records the names and sizes of exported files.
class RecordingExporter implements DocumentExporter {
  List<String> names = [];
  List<int> sizes = [];
  int pdfPages = 0;
  Object? failWith;

  @override
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  }) async {
    if (failWith != null) throw failWith!;
    this.names = names;
    sizes = [for (final f in files) f.lengthSync()];
    if (format == ExportFormat.pdf) {
      pdfPages = pdfPageCount(files.single.readAsBytesSync());
    }
    return ExportDone('/example');
  }
}
