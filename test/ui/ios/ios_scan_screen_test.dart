import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/document/document.dart';
import 'package:merescan/ui/export.dart';
import 'package:merescan/ui/ios/ios_scan_screen.dart';
import 'package:merescan/ui/messages.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/theme.dart';
import 'package:merescan/wsd/wsd.dart';

import '../../wsd/fake_scanner.dart';
import '../support.dart';

/// Records what the session exports.
class RecordingExporter implements DocumentExporter {
  final calls = <(ExportFormat, List<String>)>[];

  @override
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  }) async {
    calls.add((format, names));
    return ExportDone('/example/${names.first}');
  }
}

/// A client whose connect fails as if local network access were denied.
class DeniedClient extends WsdClient {
  DeniedClient(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannerCapabilities> getScannerElements() async =>
      throw ScanTransportFailure(
        const SocketException('denied', osError: OSError('', 65)),
      );
}

/// A client whose scan fails with a transport error that is not a denial.
class _FailingScan extends WsdClient {
  _FailingScan(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) => throw UnknownJobOutcome(
    ScanTransportFailure(const SocketException('reset')),
  );
}

class _CertificateScanFailure extends WsdClient {
  _CertificateScanFailure(super.endpoint, this.failScan)
    : super(busyRetryDelays: const []);
  final bool Function() failScan;

  @override
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) {
    if (failScan()) {
      throw CertificateUntrusted(
        host: endpoint.host,
        port: endpoint.port,
        observedDigest: List.filled(64, 'b').join(),
      );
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

/// Runs [body], then lets the HTTP keep-alive timer of the fake scanner end.
void screenTest(String name, Future<void> Function(WidgetTester t) body) =>
    testWidgets(name, (t) async {
      await body(t);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 20));
    });

void main() {
  late FakeScanner fake;
  late Directory root;
  late RecordingExporter exporter;
  late SessionHarness h;
  late List<Uri> launched;

  setUp(() async {
    HttpOverrides.global = null;
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('ios-ui-test-');
    exporter = RecordingExporter();
    h = SessionHarness(root, exporter: exporter);
    launched = [];
  });

  tearDown(() async {
    await fake.close();
    root.deleteSync(recursive: true);
  });

  Future<void> until(WidgetTester t, bool Function() done) async {
    HttpOverrides.global = null;
    for (var i = 0; i < 1000 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    expect(done(), isTrue, reason: 'timed out: ${h.session.status}');
  }

  Future<void> pumpScreen(WidgetTester t, {SessionHarness? harness}) async {
    final used = harness ?? h;
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        theme: lightTheme(),
        home: IosScanScreen(
          session: used.session,
          controller: used.controller,
          launcher: (uri) async {
            launched.add(uri);
            return true;
          },
        ),
      ),
    );
    await t.pump();
  }

  Future<void> connect(WidgetTester t) async {
    unawaited(h.connect('127.0.0.1:${fake.endpoint.port}'));
    await until(t, () => h.session.capabilities != null);
  }

  Future<void> scanPage(WidgetTester t, int expected) async {
    await t.tap(find.byKey(const Key('scan-button')));
    await until(t, () => h.session.pageCount == expected);
    await t.pump();
  }

  screenTest('the title, the pill and the bottom bar before connecting', (
    t,
  ) async {
    await pumpScreen(t);
    expect(find.text('Scan'), findsOneWidget);
    expect(find.text('No scanner'), findsOneWidget);
    expect(find.byKey(const Key('new-document')), findsNothing);
    expect(find.byKey(const Key('empty-stage')), findsOneWidget);
    // Scan, Preview and Export are disabled until a scanner is connected.
    await t.tap(find.byKey(const Key('scan-button')));
    expect(h.session.phase, SessionPhase.disconnected);
  });

  screenTest('the settings sheet links to Scanners, then the pill shows the '
      'mode', (t) async {
    final saved = '127.0.0.1:${fake.endpoint.port}';
    h = SessionHarness(root, store: MemoryStore(saved), exporter: exporter);
    await t.runAsync(h.controller.start);
    await pumpScreen(t);
    await t.tap(find.byKey(const Key('settings-button')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('address')), findsNothing);
    expect(find.byKey(const Key('scanners-row')), findsOneWidget);
    expect(find.text(saved), findsOneWidget);
    await until(t, () => h.session.capabilities != null);
    await t.tap(find.byKey(const Key('settings-done')));
    await t.pumpAndSettle();
    expect(find.text('Scan settings'), findsNothing);
    expect(find.textContaining('Ready'), findsOneWidget);
    expect(find.byKey(const Key('mode-line')), findsOneWidget);
    expect(find.textContaining('dpi'), findsWidgets);
  });

  screenTest('preview shows the dashed outline, a scan replaces it', (t) async {
    await pumpScreen(t);
    await connect(t);
    await t.tap(find.byKey(const Key('preview-button')));
    await until(t, () => h.session.previewPage != null);
    await t.pump();
    expect(find.byKey(const Key('viewer-preview')), findsOneWidget);
    expect(find.textContaining('Preview, '), findsOneWidget);
    expect(h.session.pageCount, 0);
    await scanPage(t, 1);
    expect(find.byKey(const Key('viewer-preview')), findsNothing);
    expect(find.byKey(const Key('viewer-page')), findsOneWidget);
  });

  screenTest('disconnected documents stay editable and exportable', (t) async {
    var failScan = false;
    h.session.dispose();
    h = SessionHarness(
      root,
      exporter: exporter,
      clientFactory: (e, trace, {pin}) =>
          _CertificateScanFailure(e, () => failScan),
    );
    await pumpScreen(t);
    await connect(t);
    unawaited(h.session.scanNextPage());
    await until(
      t,
      () => h.session.pageCount == 1 && h.session.phase == SessionPhase.ready,
    );
    failScan = true;
    unawaited(h.session.scanNextPage());
    await until(t, () => h.session.phase == SessionPhase.disconnected);
    await t.pump();
    expect(find.byKey(const ValueKey('page-thumb-1')), findsOneWidget);
    expect(
      t.widget<TextButton>(find.byKey(const Key('new-document'))).onPressed,
      isNotNull,
    );
    expect(
      t
          .getSemantics(find.byKey(const Key('export-button')))
          .flagsCollection
          .isEnabled,
      ui.Tristate.isTrue,
    );
    expect(
      t
          .getSemantics(find.byKey(const Key('scan-button')))
          .flagsCollection
          .isEnabled,
      ui.Tristate.isFalse,
    );
    expect(
      t
          .getSemantics(find.byKey(const Key('preview-button')))
          .flagsCollection
          .isEnabled,
      ui.Tristate.isFalse,
    );
  });

  screenTest('scan, select, remove and the page badge', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPage(t, 1);
    await scanPage(t, 2);
    expect(t.widget<Text>(find.byKey(const Key('page-badge'))).data, '2');
    expect(find.byKey(const Key('new-document')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('page-thumb-1')));
    await t.pump();
    expect(h.session.selectedPage, 0);
    await t.tap(find.byTooltip('Remove page 1'));
    await t.pump();
    expect(h.session.pageCount, 1);
    expect(t.widget<Text>(find.byKey(const Key('page-badge'))).data, '1');
  });

  screenTest('the rotate button turns the selected page', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPage(t, 1);
    await t.tap(find.byKey(const Key('rotate')));
    await t.pump();
    expect(h.session.pages.single.quarterTurns, 1);
  });

  screenTest('a dismissed error shows again when it repeats', (t) async {
    final failing = SessionHarness(
      root,
      clientFactory: (e, _, {pin}) => _FailingScan(e),
    );
    await pumpScreen(t, harness: failing);
    unawaited(failing.connect('127.0.0.1:${fake.endpoint.port}'));
    await until(t, () => failing.session.capabilities != null);
    for (var attempt = 0; attempt < 2; attempt++) {
      await t.tap(find.byKey(const Key('scan-button')));
      await until(
        t,
        () =>
            failing.session.statusIsError &&
            failing.session.phase == SessionPhase.ready,
      );
      await t.pump();
      expect(find.byKey(const Key('error-card')), findsOneWidget);
      await t.tap(find.text('Dismiss'));
      await t.pump();
      expect(find.byKey(const Key('error-card')), findsNothing);
    }
  });

  screenTest('the scanner controls are in Scanners, not the settings sheet', (
    t,
  ) async {
    await pumpScreen(t);
    await t.tap(find.byKey(const Key('settings-button')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('scanners-row')), findsOneWidget);
    expect(find.byKey(const Key('address')), findsNothing);
    await t.tap(find.byKey(const Key('scanners-row')));
    await t.pumpAndSettle();
    expect(find.text('Scanners'), findsOneWidget);
    expect(find.text('Scan settings'), findsNothing);
    expect(h.controller.scannersRequested, isTrue);
  });

  screenTest('a long press then a drag reorders the pages', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPage(t, 1);
    await scanPage(t, 2);
    final first = h.session.pages.first.file.path;
    final g = await t.startGesture(
      t.getCenter(find.byKey(const ValueKey('page-thumb-1'))),
    );
    await t.pump(const Duration(milliseconds: 700));
    for (var i = 0; i < 12; i++) {
      await g.moveBy(const Offset(20, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await t.pumpAndSettle();
    expect(h.session.pages.last.file.path, first);
  });

  screenTest('while scanning: ring, the keep-open text, Cancel, disabled', (
    t,
  ) async {
    await pumpScreen(t);
    await connect(t);
    await scanPage(t, 1);
    fake.stallAt = 1000;
    await t.tap(find.byKey(const Key('scan-button')));
    await until(t, () => fake.stalled.isCompleted);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(find.text(keepAppOpenText), findsOneWidget);
    expect(find.text('Scanning page 2'), findsOneWidget);
    expect(find.byKey(const Key('busy-tile')), findsOneWidget);
    // The disabled bottom bar ignores taps.
    await t.tap(find.byKey(const Key('preview-button')));
    await t.tap(find.byKey(const Key('export-button')));
    await t.pump();
    expect(find.text('Export'), findsOneWidget);
    expect(h.session.scanKind, ScanKind.page);

    await t.tap(find.byKey(const Key('cancel-scan')));
    await until(t, () => h.session.status.contains('cancelled'));
    await t.pump();
    expect(h.session.pageCount, 1);
    expect(find.text(keepAppOpenText), findsNothing);
  });

  screenTest('settings: mode, resolution, adjustments with Reset', (t) async {
    await pumpScreen(t);
    await connect(t);
    await t.tap(find.byKey(const Key('settings-button')));
    await t.pumpAndSettle();
    final mode = h.session.capabilities!.colorModes.last;
    await t.tap(find.text(colorModeLabelForTest(mode)));
    await t.pumpAndSettle();
    expect(h.session.colorMode, mode);

    final dpi = h.session.resolutions.last;
    await t.tap(find.byKey(ValueKey('resolution-$dpi')));
    await t.pump();
    expect(h.session.resolution, dpi);

    // Adjustments are collapsed by default.
    expect(find.byKey(const Key('brightness')), findsNothing);
    await t.ensureVisible(find.byKey(const Key('adjustments-toggle')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('adjustments-toggle')));
    await t.pumpAndSettle();
    h.session.setTonal(const TonalAdjustment(brightness: 0.5, contrast: 2));
    await t.pump();
    await t.ensureVisible(find.byKey(const Key('adjustments-reset')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('adjustments-reset')));
    await t.pump();
    expect(h.session.tonal.isNeutral, isTrue);
  });

  group('export sheet', () {
    Future<void> openExport(WidgetTester t) async {
      await t.tap(find.byKey(const Key('export-button')));
      await t.pumpAndSettle();
    }

    screenTest('PDF hides quality and pages', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPage(t, 1);
      await openExport(t);
      expect(find.byKey(const Key('export-quality')), findsNothing);
      expect(find.byKey(const Key('export-scope')), findsNothing);
      await t.tap(find.byKey(const Key('export-confirm')));
      await until(t, () => exporter.calls.isNotEmpty);
      expect(exporter.calls.single.$1, ExportFormat.pdf);
      expect(exporter.calls.single.$2.single, endsWith('.pdf'));
      await until(t, () => h.session.status.contains('Saved to'));
      expect(h.session.pageCount, 1);
    });

    screenTest('PNG exports all pages, quality stays hidden', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPage(t, 1);
      await scanPage(t, 2);
      await openExport(t);
      await t.tap(find.text('PNG'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('export-quality')), findsNothing);
      expect(find.byKey(const Key('export-scope')), findsOneWidget);
      await t.tap(find.byKey(const Key('export-confirm')));
      await until(t, () => exporter.calls.isNotEmpty);
      expect(exporter.calls.single.$1, ExportFormat.png);
      expect(exporter.calls.single.$2, hasLength(2));
    });

    screenTest('JPEG with the selected page and a name', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPage(t, 1);
      await scanPage(t, 2);
      await t.tap(find.byKey(const ValueKey('page-thumb-1')));
      await t.pump();
      await openExport(t);
      await t.tap(find.text('JPEG'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('export-quality')), findsOneWidget);
      await t.tap(find.text('Selected page'));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('export-name')), 'Invoice');
      await t.tap(find.byKey(const Key('export-confirm')));
      await until(t, () => exporter.calls.isNotEmpty);
      expect(exporter.calls.single.$1, ExportFormat.jpeg);
      expect(exporter.calls.single.$2, ['Invoice.jpg']);
    });

    screenTest('Cancel closes the sheet without exporting', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPage(t, 1);
      await openExport(t);
      await t.tap(find.byKey(const Key('export-cancel')));
      await t.pumpAndSettle();
      expect(exporter.calls, isEmpty);
      expect(find.byKey(const Key('export-confirm')), findsNothing);
    });
  });

  screenTest('New asks first, then clears the pages', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPage(t, 1);
    await t.tap(find.byKey(const Key('new-document')));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(h.session.pageCount, 1);

    await t.tap(find.byKey(const Key('new-document')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('new-confirm')));
    await t.pumpAndSettle();
    expect(h.session.pageCount, 0);
    expect(find.byKey(const Key('new-document')), findsNothing);
  });

  screenTest('an error shows a card with Retry and no Open Settings', (
    t,
  ) async {
    await pumpScreen(t);
    unawaited(h.connect('127.0.0.1:1'));
    await until(t, () => h.session.statusIsError);
    expect(find.byKey(const Key('error-card')), findsOneWidget);
    expect(find.text('Cannot reach the scanner'), findsOneWidget);
    expect(find.text('Open Settings'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.byKey(const Key('choose-scanner')), findsOneWidget);
    expect(find.text('Dismiss'), findsNothing);
  });

  screenTest('a local network denial offers Retry and Open Settings', (
    t,
  ) async {
    final denied = SessionHarness(
      root,
      clientFactory: (e, _, {pin}) => DeniedClient(e),
    );
    await pumpScreen(t, harness: denied);
    await t.runAsync(() => denied.connect('192.0.2.10'));
    await t.pump();
    expect(find.text('Local network access may be denied'), findsOneWidget);
    expect(find.text('Cannot reach the scanner'), findsNothing);
    expect(find.textContaining('Settings > Privacy'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await t.tap(find.text('Open Settings'));
    await t.pump();
    expect(launched, [Uri.parse('app-settings:')]);
    expect(denied.session.localNetworkDenied, isTrue);
    expect(localNetworkDeniedMessage, contains('Local Network'));
  });

  screenTest('a failing launcher is ignored', (t) async {
    final denied = SessionHarness(
      root,
      clientFactory: (e, _, {pin}) => DeniedClient(e),
    );
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        theme: lightTheme(),
        home: IosScanScreen(
          session: denied.session,
          controller: denied.controller,
          launcher: (_) async => throw StateError('no handler'),
        ),
      ),
    );
    await t.runAsync(() => denied.connect('192.0.2.10'));
    await t.pump();
    await t.tap(find.text('Open Settings'));
    await t.pump();
    expect(t.takeException(), isNull);
  });
}

String colorModeLabelForTest(String mode) => switch (mode) {
  'Grayscale8' => 'Gray',
  'RGB24' => 'Color',
  _ => 'B&W',
};
