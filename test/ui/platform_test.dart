import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/document/document.dart';
import 'package:merescan/ui/app.dart';
import 'package:merescan/ui/export.dart';
import 'package:merescan/ui/messages.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/wsd/wsd.dart';
import 'package:share_plus/share_plus.dart';

import '../wsd/fake_scanner.dart';
import 'support.dart';

SocketException _socket(int code) => SocketException(
  'unreachable',
  osError: OSError('No route', code),
  address: InternetAddress('192.0.2.10'),
);

/// A factory whose first client fails its first request with [error].
ClientFactory _failFirst(Object error) {
  var made = 0;
  return (e, t, {pin}) => FlakyClient(e, error, failures: made++ == 0 ? 1 : 0);
}

/// A client that fails the first [failures] requests with [error].
class FlakyClient extends WsdClient {
  FlakyClient(
    super.endpoint,
    this.error, {
    this.failures = 1,
    this.asUnknownJob = false,
  }) : super(busyRetryDelays: const []);
  final Object error;

  /// Wraps a scan failure like `createScanJob` does for a failed connect.
  final bool asUnknownJob;
  int failures;

  @override
  Future<ScannerCapabilities> getScannerElements() async {
    if (failures > 0) {
      failures--;
      throw ScanTransportFailure(error);
    }
    return super.getScannerElements();
  }

  @override
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) async {
    if (failures > 0) {
      failures--;
      final failure = ScanTransportFailure(error);
      throw asUnknownJob ? UnknownJobOutcome(failure) : failure;
    }
    return super.scanPage(
      settings,
      jobName: jobName,
      tempDir: tempDir,
      onJob: onJob,
      onProgress: onProgress,
    );
  }
}

void main() {
  late FakeScanner fake;
  late Directory root;

  setUp(() async {
    // The widget test binding fakes HTTP; the fake scanner needs real sockets.
    HttpOverrides.global = null;
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('ui-test-');
  });

  tearDown(() async {
    await fake.close();
    root.deleteSync(recursive: true);
  });

  String address() => '127.0.0.1:${fake.endpoint.port}';

  Future<SessionHarness> connected({
    DocumentExporter? exporter,
    ClientFactory? clientFactory,
  }) async {
    final h = SessionHarness(
      root,
      exporter: exporter,
      clientFactory: clientFactory,
    );
    addTearDown(h.session.dispose);
    await h.connect(address());
    return h;
  }

  group('local network error mapping', () {
    test('EHOSTUNREACH and ENETUNREACH map to the permission text', () {
      for (final code in [65, 51]) {
        expect(describeError(_socket(code)), localNetworkDeniedMessage);
        expect(
          describeError(ScanTransportFailure(_socket(code))),
          contains('Settings > Privacy & Security > Local Network'),
        );
      }
    });

    test('other socket errors keep the generic text', () {
      expect(isLocalNetworkDenied(_socket(61)), isFalse);
      expect(isLocalNetworkDenied(const SocketException('x')), isFalse);
      expect(
        describeError(ScanTransportFailure(_socket(61))),
        contains('Cannot reach the scanner'),
      );
    });

    test('connect keeps a Retry that connects again', () async {
      final h = SessionHarness(root, clientFactory: _failFirst(_socket(65)));
      addTearDown(h.session.dispose);
      await h.connect(address());
      expect(h.session.phase, SessionPhase.disconnected);
      expect(h.session.status, localNetworkDeniedMessage);
      expect(h.session.canRetry, isTrue);
      await h.session.retry();
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      expect(h.session.canRetry, isFalse);
    });

    test('a failed CreateScanJob connect maps to the permission text', () {
      for (final code in [65, 51]) {
        final error = UnknownJobOutcome(ScanTransportFailure(_socket(code)));
        expect(isLocalNetworkDenied(error), isTrue);
        expect(describeError(error), localNetworkDeniedMessage);
      }
      expect(
        isLocalNetworkDenied(
          UnknownJobOutcome(ScanTransportFailure(_socket(61))),
        ),
        isFalse,
      );
    });

    test('a scan that failed in CreateScanJob keeps a Retry', () async {
      FlakyClient? client;
      final h = SessionHarness(
        root,
        clientFactory: (e, t, {pin}) => client = FlakyClient(
          e,
          _socket(65),
          failures: 0,
          asUnknownJob: true,
        ),
      );
      addTearDown(h.session.dispose);
      await h.connect(address());
      client!.failures = 1;
      await h.session.scanNextPage();
      expect(h.session.status, localNetworkDeniedMessage);
      expect(h.session.canRetry, isTrue);
      await h.session.retry();
      expect(h.session.pageCount, 1, reason: h.session.status);
    });

    test('a connect retry reconnects to the selected scanner', () async {
      final h = SessionHarness(root, clientFactory: _failFirst(_socket(65)));
      addTearDown(h.session.dispose);
      await h.connect(address());
      expect(h.session.canRetry, isTrue);
      final id = h.controller.selectedScannerId;
      await h.session.retry();
      expect(h.controller.selectedScannerId, id);
      expect(h.session.address, address());
      expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
    });

    test('a scan keeps a Retry that scans again', () async {
      FlakyClient? client;
      final h = SessionHarness(
        root,
        clientFactory: (e, t, {pin}) =>
            client = FlakyClient(e, _socket(51), failures: 0),
      );
      addTearDown(h.session.dispose);
      await h.connect(address());
      client!.failures = 1;
      await h.session.scanNextPage();
      expect(h.session.status, localNetworkDeniedMessage);
      expect(h.session.canRetry, isTrue);
      await h.session.retry();
      expect(h.session.pageCount, 1, reason: h.session.status);
      expect(h.session.canRetry, isFalse);
    });
  });

  group('resolutions and the slow hint', () {
    test('hides resolutions whose Letter page exceeds the pixel cap', () {
      const caps = ScannerCapabilities(
        formats: ['jfif'],
        colorModes: ['RGB24'],
        resolutions: [150, 300, 600, 1200, 2400],
        maxWidth: 8500,
        maxHeight: 11000,
      );
      expect(usableResolutions(caps), [150, 300, 600]);
    });

    test('rounds page pixels up before the cap check', () {
      // 7650 x 13071.6 px: the rounded-down page fits, the real one does not.
      const caps = ScannerCapabilities(
        formats: ['jfif'],
        colorModes: ['RGB24'],
        resolutions: [300, 900],
        maxWidth: 8500,
        maxHeight: 14524,
      );
      expect(usableResolutions(caps), [300]);
    });

    test('keeps the lowest resolution when none fits', () {
      const caps = ScannerCapabilities(
        formats: ['jfif'],
        colorModes: ['RGB24'],
        resolutions: [2400, 4800],
        maxWidth: 8500,
        maxHeight: 11000,
      );
      expect(usableResolutions(caps), [2400]);
    });

    test('the time hint follows the measured settings', () async {
      fake.resolutions = [150, 600, 1200];
      final h = await connected();
      expect(h.session.resolutions, [150, 600]);
      expect(h.session.timeHint, 'about 10 s per page');
      h.session.setColorMode('RGB24');
      h.session.setResolution(1200); // Hidden: ignored.
      expect(h.session.resolution, 150);
      expect(h.session.timeHint, isNull);
      h.session.setResolution(600);
      expect(h.session.timeHint, 'about 4.5 min per page');
      h.session.setColorMode('Grayscale8');
      expect(h.session.timeHint, isNull);
    });
  });

  group('share anchor', () {
    const window = Size(800, 600);
    const centre = Rect.fromLTWH(399.5, 299.5, 1, 1);

    test('keeps a button that lies inside the window', () {
      const button = Rect.fromLTWH(10, 20, 80, 40);
      expect(shareAnchor(button, window), button);
    });

    test('falls back for a null, empty or off-screen button', () {
      expect(shareAnchor(null, window), centre);
      expect(shareAnchor(Rect.zero, window), centre);
      expect(shareAnchor(const Rect.fromLTWH(10, 700, 80, 40), window), centre);
      expect(shareAnchor(const Rect.fromLTWH(760, 20, 80, 40), window), centre);
      expect(shareAnchor(const Rect.fromLTWH(10, -30, 80, 40), window), centre);
    });
  });

  group('wakelock', () {
    test('is held during a scan and released after', () async {
      final h = await connected();
      final scan = h.session.scanNextPage();
      expect(h.wakelock.held, isTrue);
      await scan;
      expect(h.wakelock.held, isFalse);
      expect(h.wakelock.events, ['acquire', 'release']);
    });

    test('is released after a failed scan', () async {
      final h = await connected();
      fake.createFaultSubcode = 'ServerErrorNotAcceptingJobs';
      await h.session.scanNextPage();
      expect(h.wakelock.events, ['acquire', 'release']);
    });

    test('is released after a cancelled scan', () async {
      final h = await connected();
      fake.stallAt = 1000;
      final scan = h.session.scanNextPage();
      await fake.stalled.future;
      expect(h.wakelock.held, isTrue);
      await h.session.cancel();
      await scan;
      expect(h.wakelock.events, ['acquire', 'release']);
    });

    test('is released when the session is disposed during a scan', () async {
      final h = await connected();
      fake.stallAt = 1000;
      final scan = h.session.scanNextPage();
      await fake.stalled.future;
      h.session.dispose();
      await scan;
      expect(h.wakelock.events, ['acquire', 'release']);
    });

    test('covers the PDF build and the export', () async {
      final gated = GatedExporter();
      final h = await connected(exporter: gated);
      await h.session.scanNextPage();
      h.wakelock.events.clear();
      final done = h.session.exportPdf();
      await gated.started.future;
      expect(h.wakelock.held, isTrue);
      gated.release.complete();
      await done;
      expect(h.wakelock.events, ['acquire', 'release']);
    });

    test('is released when the export fails', () async {
      final failing = CapturingExporter()
        ..failWith = const FileSystemException('no');
      final h = await connected(exporter: failing);
      await h.session.scanNextPage();
      h.wakelock.events.clear();
      await h.session.exportPdf();
      expect(h.wakelock.events, ['acquire', 'release']);
    });
  });

  group('app lifecycle', () {
    test(
      'stopping for the background aborts the scan and keeps pages',
      () async {
        final h = await connected();
        await h.session.scanNextPage();
        fake.stallAt = 1000;
        final scan = h.session.scanNextPage();
        await fake.stalled.future;
        await h.session.stopForBackground();
        await scan;
        expect(h.session.phase, SessionPhase.ready);
        expect(h.session.pageCount, 1);
        expect(h.session.statusIsError, isFalse);
        expect(h.session.status, contains('background'));
        expect(fake.requestsFor('CancelJob'), hasLength(1));
        expect(h.leftovers().where((e) => e.path.contains('raw-')), isEmpty);
        fake.stallAt = null;
        await h.session.scanNextPage();
        expect(h.session.pageCount, 2, reason: h.session.status);
      },
    );

    test('does nothing while no scan runs', () async {
      final h = await connected();
      await h.session.stopForBackground();
      expect(h.session.status, startsWith('Connected'));
      expect(fake.requestsFor('CancelJob'), isEmpty);
    });

    test('does not wait longer than the bound for CancelJob', () async {
      final h = await connected();
      fake.stallAt = 1000;
      final scan = h.session.scanNextPage();
      await fake.stalled.future;
      fake.responseDelay = const Duration(seconds: 30);
      final watch = Stopwatch()..start();
      await h.session.cancel(bound: const Duration(milliseconds: 100));
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      await scan;
      // The scan call, and so the wakelock release, ends within the bound
      // and not after the 5 s CancelJob timeout.
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(h.session.phase, SessionPhase.ready);
    });

    test(
      'a page in processing is kept when the app goes to background',
      () async {
        final started = Completer<void>();
        final gate = Completer<void>();
        final h = SessionHarness(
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
        addTearDown(h.session.dispose);
        await h.connect(address());
        final scan = h.session.scanNextPage();
        await started.future;
        await h.session.stopForBackground();
        gate.complete();
        await scan;
        expect(h.session.pageCount, 1, reason: h.session.status);
        expect(h.session.statusIsError, isFalse);
        expect(fake.requestsFor('CancelJob'), isEmpty);
      },
    );
  });

  group('share exporter', () {
    ShareResult shared(ShareResultStatus status) => ShareResult('x', status);

    test('keeps the PDF until the share returns, then deletes it', () async {
      final gate = Completer<void>();
      final sawFile = <bool>[];
      final params = <ShareParams>[];
      const origin = Rect.fromLTWH(10, 20, 30, 40);
      final exporter = ShareSheetExporter(
        origin: () => origin,
        share: (p) async {
          params.add(p);
          final path = p.files!.single.path;
          sawFile.add(File(path).existsSync());
          await gate.future;
          sawFile.add(File(path).existsSync());
          return shared(ShareResultStatus.success);
        },
      );
      final h = await connected(exporter: exporter);
      await h.session.scanNextPage();
      final done = h.session.exportPdf();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(sawFile, [true]);
      gate.complete();
      await done;
      expect(sawFile, [true, true]);
      expect(params.single.sharePositionOrigin, origin);
      expect(params.single.files!.single.mimeType, 'application/pdf');
      expect(h.session.pageCount, 1);
      expect(
        h.session.status,
        'The document was exported. The pages are kept.',
      );
      expect(h.leftovers().where((e) => e.path.contains('export-')), isEmpty);
    });

    test('a dismissed sheet keeps the pages', () async {
      final exporter = ShareSheetExporter(
        share: (_) async => shared(ShareResultStatus.dismissed),
      );
      final h = await connected(exporter: exporter);
      await h.session.scanNextPage();
      await h.session.exportPdf();
      expect(h.session.pageCount, 1);
      expect(h.session.status, contains('pages are kept'));
      expect(h.leftovers().where((e) => e.path.endsWith('.pdf')), isEmpty);
    });

    test('a share failure keeps the pages and reports it', () async {
      final exporter = ShareSheetExporter(
        share: (_) async => throw const FileSystemException('denied'),
      );
      final h = await connected(exporter: exporter);
      await h.session.scanNextPage();
      await h.session.exportPdf();
      expect(h.session.pageCount, 1);
      expect(h.session.statusIsError, isTrue);
    });
  });

  group('screen', () {
    Future<void> until(WidgetTester t, bool Function() done) async {
      HttpOverrides.global = null;
      for (var i = 0; i < 1000 && !done(); i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await t.pump();
      }
      expect(done(), isTrue);
    }

    bool connected(WidgetTester t) => t.any(find.byKey(const Key('area')));
    bool hasRetry(WidgetTester t) => t.any(find.text('Retry'));
    int pages(WidgetTester t) =>
        int.parse(t.widget<Text>(find.byKey(const Key('pageCount'))).data!);

    /// Runs [body] in the macOS layout, then lets the HTTP keep-alive timer
    /// of the fake scanner end.
    void screenTest(String name, Future<void> Function(WidgetTester t) body) =>
        testWidgets(name, (t) async {
          t.view.physicalSize = const Size(1180, 740);
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          await body(t);
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(seconds: 20));
        });

    Future<SessionHarness> pump(
      WidgetTester t, {
      ClientFactory? clientFactory,
    }) async {
      final h = SessionHarness(root, clientFactory: clientFactory);
      h.session.dispose(); // The app builds its own session.
      await t.pumpWidget(
        MereScanApp(
          dependencies: h.deps,
          layout: AppLayout.mac,
          controller: h.controller,
        ),
      );
      await t.pump();
      await t.enterText(find.byKey(const Key('address')), address());
      await t.pump();
      await t.tap(find.byKey(const Key('connect')));
      await until(t, () => connected(t) || hasRetry(t));
      return h;
    }

    screenTest('shows the time hint and hides oversize resolutions', (t) async {
      fake.resolutions = [150, 600, 1200];
      await pump(t);
      expect(
        find.text('This setting takes about 10 s per page.'),
        findsOneWidget,
      );
      await t.tap(find.text('Color'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('resolution')));
      await t.pumpAndSettle();
      expect(find.text('1200 dpi'), findsNothing);
      await t.tap(find.text('600 dpi').last);
      await t.pumpAndSettle();
      expect(
        find.text('This setting takes about 4.5 min per page.'),
        findsOneWidget,
      );
    });

    screenTest('shows Retry after a local network error', (t) async {
      await pump(t, clientFactory: _failFirst(_socket(65)));
      expect(find.text('Retry'), findsOneWidget);
      expect(find.textContaining('Local network access'), findsWidgets);
      await t.tap(find.text('Retry'));
      await until(t, () => connected(t));
      expect(find.text('Retry'), findsNothing);
    });

    screenTest('Retry reconnects to the selected scanner, not the field', (
      t,
    ) async {
      await pump(t, clientFactory: _failFirst(_socket(65)));
      await t.enterText(find.byKey(const Key('address')), '127.0.0.1:1');
      await t.tap(find.text('Retry'));
      await until(t, () => connected(t));
      expect(find.textContaining('Cannot reach the scanner'), findsNothing);
    });

    screenTest('pausing the app stops the scan', (t) async {
      await pump(t);
      await t.tap(find.byKey(const Key('scan')));
      await until(t, () => pages(t) == 1);
      fake.stallAt = 1000;
      await t.tap(find.byKey(const Key('scan')));
      await until(t, () => fake.stalled.isCompleted);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      // A paused binding builds no frames; resume it to read the screen.
      await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await until(t, () => t.any(find.textContaining('background')));
      expect(fake.requestsFor('CancelJob'), hasLength(1));
    });
  });
}
