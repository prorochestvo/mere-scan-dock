import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/document/document.dart';
import 'package:merescan/ui/export.dart';
import 'package:merescan/ui/mac/mac_scan_screen.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/theme.dart';
import 'package:merescan/ui/widgets/error_card.dart';
import 'package:merescan/ui/widgets/page_viewer.dart';
import 'package:merescan/ui/widgets/progress_view.dart';
import 'package:merescan/ui/widgets/scanner_chip.dart';
import 'package:merescan/wsd/wsd.dart';

import '../../wsd/fake_scanner.dart';
import '../support.dart';

class _MacScanChallenge extends WsdClient {
  _MacScanChallenge(super.endpoint, this.failScan)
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

/// Records what the session hands to the exporter.
class RecordingExporter implements DocumentExporter {
  ExportFormat? format;
  List<String> names = [];
  int calls = 0;

  @override
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  }) async {
    calls++;
    this.format = format;
    this.names = names;
    return ExportDone('/example/${names.first}');
  }
}

void main() {
  late FakeScanner fake;
  late Directory root;
  late RecordingExporter exporter;
  late SessionHarness h;

  late ScanSession s;

  setUp(() async {
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('mac-ui-test-');
    exporter = RecordingExporter();
    h = SessionHarness(root, exporter: exporter);
    s = h.session;
  });

  tearDown(() async {
    await fake.close();
    root.deleteSync(recursive: true);
  });

  /// Runs [body], then disposes the session inside the test so that the idle
  /// timer of the HTTP connection does not outlive it.
  void screenTest(String name, Future<void> Function(WidgetTester t) body) {
    testWidgets(name, (t) async {
      try {
        await body(t);
      } finally {
        await t.pumpWidget(const SizedBox());
        s.dispose();
        await t.pump();
      }
    });
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    HttpOverrides.global = null;
    for (var i = 0; i < 1000 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    expect(done(), isTrue, reason: 'timed out: ${s.status}');
  }

  Future<void> pumpScreen(WidgetTester t) async {
    HttpOverrides.global = null;
    t.view.physicalSize = const Size(1180, 740);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: lightTheme(),
        home: MacScanScreen(session: s, controller: h.controller),
      ),
    );
    await t.pump();
    await t.pump();
  }

  Future<void> connect(WidgetTester t) async {
    unawaited(h.connect('127.0.0.1:${fake.endpoint.port}'));
    await until(t, () => s.phase == SessionPhase.ready);
    await t.pump();
  }

  Future<void> scanPages(WidgetTester t, int n) async {
    for (var i = 1; i <= n; i++) {
      await t.tap(find.byKey(const Key('scan')));
      await until(t, () => s.pageCount == i && s.phase == SessionPhase.ready);
    }
    await t.pump();
  }

  Future<void> shortcut(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pump();
  }

  Future<void> saveAs(WidgetTester t, {String? format, String? scope}) async {
    await t.tap(find.byKey(const Key('saveAs')));
    await t.pump();
    if (format != null) {
      await t.tap(
        find.descendant(
          of: find.byKey(const Key('saveFormat')),
          matching: find.text(format),
        ),
      );
      await t.pump();
    }
    if (scope != null) {
      await t.tap(
        find.descendant(
          of: find.byKey(const Key('saveScope')),
          matching: find.textContaining(scope),
        ),
      );
      await t.pump();
    }
    await t.tap(find.byKey(const Key('saveConfirm')));
    await until(t, () => exporter.calls > 0 && s.phase == SessionPhase.ready);
  }

  screenTest('toolbar tooltips name the shortcuts; only Scan Page is '
      'filled', (t) async {
    h = SessionHarness(
      root,
      store: MemoryStore('192.0.2.10'),
      exporter: exporter,
    );
    s = h.session;
    await t.runAsync(h.controller.start);
    await pumpScreen(t);
    expect(find.text('⌘R'), findsNothing);
    for (final m in ['Preview (⌘R)', 'Scan Page (⌘↩)', 'Save As… (⌘S)']) {
      expect(find.byTooltip(m), findsOneWidget);
    }
    expect(find.byType(FilledButton), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(FilledButton),
        matching: find.text('Scan Page'),
      ),
      findsOneWidget,
    );
    expect(find.text('Connecting… · 192.0.2.10'), findsOneWidget);
    expect(find.byKey(const Key('address')), findsNothing);
    expect(find.byKey(const Key('connect')), findsNothing);
    expect(
      t.widget<ScannerChip>(find.byType(ScannerChip)).state,
      ScannerState.connecting,
    );
    // Not connected: nothing to scan or save.
    expect(
      t.widget<FilledButton>(find.byKey(const Key('scan'))).onPressed,
      isNull,
    );
  });

  screenTest('connect shows the chip and the inspector sections', (t) async {
    await pumpScreen(t);
    await connect(t);
    final chip = t.widget<ScannerChip>(find.byType(ScannerChip));
    expect(chip.state, ScannerState.ready);
    expect(chip.name, 'Fake Scanner');
    expect(find.text('SCAN'), findsOneWidget);
    expect(find.text('DOCUMENT'), findsOneWidget);
    expect(find.text('8.5 × 11.0 in'), findsOneWidget);
    expect(find.byKey(const Key('timeHint')), findsOneWidget);
    // Adjustments are collapsed by default.
    expect(find.byKey(const Key('brightness')), findsNothing);
    expect(t.any(find.byKey(const Key('area'))), isTrue);
    // The area is read-only text, not a field.
    expect(
      find.descendant(
        of: find.byKey(const Key('area')),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );
  });

  screenTest('color and resolution controls change the session', (t) async {
    await pumpScreen(t);
    await connect(t);
    await t.tap(find.text('Color'));
    await t.pump();
    expect(s.colorMode, 'RGB24');
    await t.tap(find.byKey(const Key('resolution')));
    await t.pump();
    final other = s.resolutions.firstWhere((r) => r != s.resolution);
    await t.tap(find.text('$other dpi').last);
    await t.pump();
    expect(s.resolution, other);
  });

  screenTest('adjustments expand, change and reset', (t) async {
    await pumpScreen(t);
    await connect(t);
    await t.tap(find.byKey(const Key('adjustmentsToggle')));
    await t.pump();
    expect(find.byKey(const Key('brightness')), findsOneWidget);
    expect(
      t.widget<TextButton>(find.byKey(const Key('reset'))).onPressed,
      isNull,
    );
    final slider = find.byKey(const Key('brightness'));
    await t.drag(slider, const Offset(40, 0));
    await t.pump();
    expect(s.tonal.brightness, greaterThan(0));
    await t.tap(find.byKey(const Key('reset')));
    await t.pump();
    expect(s.tonal.isNeutral, isTrue);
  });

  screenTest('scan, page label, fit, rotate and delete', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPages(t, 2);
    expect(find.text('Page 2 of 2'), findsOneWidget);
    expect(t.widget<Text>(find.byKey(const Key('pageCount'))).data, '2');

    await t.tap(find.byKey(const ValueKey('page-thumb-1')));
    await t.pump();
    expect(find.text('Page 1 of 2'), findsOneWidget);

    expect(t.widget<PageViewer>(find.byType(PageViewer)).actualSize, isFalse);
    await t.tap(find.byKey(const Key('fit')));
    await t.pump();
    expect(t.widget<PageViewer>(find.byType(PageViewer)).actualSize, isTrue);
    expect(find.byTooltip('Fit to window'), findsOneWidget);
    await t.tap(find.byKey(const Key('fit')));
    await t.pump();
    expect(t.widget<PageViewer>(find.byType(PageViewer)).actualSize, isFalse);

    await t.tap(find.byKey(const Key('rotate')));
    await t.pump();
    expect(s.pages[0].quarterTurns, 1);
    expect(t.widget<PageViewer>(find.byType(PageViewer)).quarterTurns, 1);

    await t.tap(find.byKey(const Key('delete')));
    await t.pump();
    expect(s.pageCount, 1);
    expect(find.text('Page 1 of 1'), findsOneWidget);
  });

  screenTest('dragging a thumbnail reorders the pages', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPages(t, 2);
    final before = [for (final p in s.pages) p.file.path];
    final gesture = await t.startGesture(
      t.getCenter(find.byKey(const ValueKey('page-thumb-1'))),
    );
    await t.pump(const Duration(milliseconds: 50));
    await gesture.moveBy(const Offset(40, 0));
    await t.pump();
    await gesture.moveBy(const Offset(400, 0));
    await t.pump();
    await gesture.up();
    await t.pump(const Duration(milliseconds: 500));
    final after = [for (final p in s.pages) p.file.path];
    expect(after, [before[1], before[0]]);
  });

  screenTest('Preview shows the panel and the viewer caption', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPages(t, 1);
    await t.tap(find.byKey(const Key('preview')));
    await until(t, () => s.previewPage != null);
    await t.pump();
    expect(find.byKey(const Key('previewPanel')), findsOneWidget);
    expect(
      find.textContaining('It is not added to the document.'),
      findsOneWidget,
    );
    final viewer = t.widget<PageViewer>(find.byType(PageViewer));
    expect(viewer.previewDpi, s.resolutions.first);
    expect(find.text('Preview, ${s.resolutions.first} dpi'), findsOneWidget);
    expect(find.byKey(const Key('pageLabel')), findsNothing);
    expect(s.pageCount, 1);

    // Selecting a page leaves the preview.
    await t.tap(find.byKey(const ValueKey('page-thumb-1')));
    await t.pump();
    expect(find.byKey(const Key('previewPanel')), findsNothing);
    expect(find.text('Page 1 of 1'), findsOneWidget);
  });

  screenTest('certificate failure clears a preview without a screen error', (
    t,
  ) async {
    var failScan = false;
    s.dispose();
    h = SessionHarness(
      root,
      exporter: exporter,
      clientFactory: (e, trace, {pin}) => _MacScanChallenge(e, () => failScan),
    );
    s = h.session;
    await pumpScreen(t);
    await connect(t);
    await t.tap(find.byKey(const Key('preview')));
    await until(t, () => s.previewPage != null);
    failScan = true;
    unawaited(s.scanNextPage());
    await until(t, () => s.phase == SessionPhase.disconnected);
    await t.pump();
    expect(t.takeException(), isNull);
    expect(s.previewPage, isNull);
  });

  screenTest('disconnected documents stay editable and exportable', (t) async {
    var failScan = false;
    s.dispose();
    h = SessionHarness(
      root,
      exporter: exporter,
      clientFactory: (e, trace, {pin}) => _MacScanChallenge(e, () => failScan),
    );
    s = h.session;
    await pumpScreen(t);
    await connect(t);
    await scanPages(t, 1);
    failScan = true;
    unawaited(s.scanNextPage());
    await until(t, () => s.phase == SessionPhase.disconnected);
    await t.pump();
    expect(find.byKey(const ValueKey('page-thumb-1')), findsOneWidget);
    expect(
      t.widget<OutlinedButton>(find.byKey(const Key('saveAs'))).onPressed,
      isNotNull,
    );
    expect(
      t.widget<OutlinedButton>(find.byKey(const Key('newDocument'))).onPressed,
      isNotNull,
    );
    expect(
      t.widget<FilledButton>(find.byKey(const Key('scan'))).onPressed,
      isNull,
    );
    expect(
      t.widget<OutlinedButton>(find.byKey(const Key('preview'))).onPressed,
      isNull,
    );
  });

  screenTest('Cancel and the progress bar show while scanning', (t) async {
    await pumpScreen(t);
    await connect(t);
    fake.stallAt = 1000;
    await t.tap(find.byKey(const Key('scan')));
    await until(t, () => fake.stalled.isCompleted);
    await t.pump();
    expect(find.byType(ProgressView), findsOneWidget);
    expect(find.byKey(const Key('cancel')), findsOneWidget);
    expect(
      t.widget<FilledButton>(find.byKey(const Key('scan'))).onPressed,
      isNull,
    );
    expect(
      t.widget<OutlinedButton>(find.byKey(const Key('preview'))).onPressed,
      isNull,
    );
    await t.tap(find.byKey(const Key('cancel')));
    await until(t, () => s.phase == SessionPhase.ready);
    await t.pump();
    expect(find.byKey(const Key('cancel')), findsNothing);
    expect(s.pageCount, 0);
  });

  screenTest('the buttons end at the right edge, the inspector at the top', (
    t,
  ) async {
    await pumpScreen(t);
    expect(t.getRect(find.byKey(const Key('saveAs'))).right, 1180 - 16);
    expect(
      t.getTopLeft(find.byKey(const Key('scanners-gear'))).dy,
      lessThan(120),
    );
  });

  screenTest('an unreachable scanner shows a card with Retry and Manage '
      'Scanners', (t) async {
    await pumpScreen(t);
    // Port 1 on loopback refuses the connection.
    unawaited(h.connect('127.0.0.1:1'));
    await until(t, () => s.statusIsError);
    await t.pump();
    expect(find.byType(ErrorCard), findsOneWidget);
    expect(find.text('Cannot connect to 127.0.0.1:1'), findsOneWidget);
    expect(find.text('Dismiss'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.byKey(const Key('error-manage')), findsOneWidget);
    expect(
      t.widget<ScannerChip>(find.byType(ScannerChip)).state,
      ScannerState.notReachable,
    );
    expect(
      t.widget<Text>(find.byKey(const Key('status'))).data,
      '127.0.0.1:1 is not reachable.',
    );
    // Manage Scanners… asks for the Scanners window.
    expect(h.controller.scannersRequested, isFalse);
    await t.tap(find.byKey(const Key('error-manage')));
    await t.pump();
    expect(h.controller.scannersRequested, isTrue);
    // Retry connects again to the same scanner.
    final serial = s.statusSerial;
    await t.tap(find.text('Retry'));
    await until(
      t,
      () => s.statusSerial > serial + 1 && s.phase == SessionPhase.disconnected,
    );
    await t.pump();
    expect(find.byType(ErrorCard), findsOneWidget);
  });

  screenTest('pages lock the other rows', (t) async {
    await pumpScreen(t);
    await connect(t);
    await t.runAsync(() => h.controller.add('192.0.2.77'));
    await t.pump();
    expect(find.byKey(const Key('scanner-locked')), findsNothing);
    await t.tap(find.byKey(const Key('scan')));
    await until(t, () => s.pageCount == 1 && s.phase == SessionPhase.ready);
    await t.pump();
    expect(find.byKey(const Key('scanner-locked')), findsOneWidget);
    expect(find.text('Start a new document to change the scanner.'), findsOne);
  });

  group('Save As', () {
    screenTest('PDF hides the quality and the pages choice', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPages(t, 2);
      await t.tap(find.byKey(const Key('saveAs')));
      await t.pump();
      expect(find.byKey(const Key('saveQuality')), findsNothing);
      expect(find.byKey(const Key('saveScope')), findsNothing);
      expect(find.text('PDF: one file with all pages.'), findsOneWidget);
      await t.tap(find.byKey(const Key('saveConfirm')));
      await until(
        t,
        () => exporter.calls == 1 && s.phase == SessionPhase.ready,
      );
      expect(exporter.format, ExportFormat.pdf);
      expect(exporter.names, ['${s.documentName}.pdf']);
      // The pages stay in the window after saving.
      expect(s.pageCount, 2);
    });

    screenTest('PNG saves one file per page', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPages(t, 2);
      await saveAs(t, format: 'PNG');
      expect(exporter.format, ExportFormat.png);
      expect(exporter.names, [
        '${s.documentName} 1.png',
        '${s.documentName} 2.png',
      ]);
    });

    screenTest('JPEG shows the quality and saves the selected page', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPages(t, 2);
      await t.tap(find.byKey(const ValueKey('page-thumb-1')));
      await t.pump();
      await t.tap(find.byKey(const Key('saveAs')));
      await t.pump();
      await t.tap(
        find.descendant(
          of: find.byKey(const Key('saveFormat')),
          matching: find.text('JPEG'),
        ),
      );
      await t.pump();
      expect(find.byKey(const Key('saveQuality')), findsOneWidget);
      expect(find.text('All (2 files)'), findsOneWidget);
      await t.tap(find.textContaining('Selected page'));
      await t.pump();
      await t.tap(find.byKey(const Key('saveConfirm')));
      await until(
        t,
        () => exporter.calls == 1 && s.phase == SessionPhase.ready,
      );
      expect(exporter.format, ExportFormat.jpeg);
      expect(exporter.names, ['${s.documentName}.jpg']);
    });

    screenTest('Cancel closes the dialog without saving', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPages(t, 1);
      await t.tap(find.byKey(const Key('saveAs')));
      await t.pump();
      await t.tap(find.byKey(const Key('saveCancel')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('saveConfirm')), findsNothing);
      expect(exporter.calls, 0);
    });

    screenTest('the typed name goes into the file name', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPages(t, 1);
      await t.tap(find.byKey(const Key('saveAs')));
      await t.pump();
      await t.enterText(find.byKey(const Key('saveName')), 'Invoice');
      await t.tap(find.byKey(const Key('saveConfirm')));
      await until(
        t,
        () => exporter.calls == 1 && s.phase == SessionPhase.ready,
      );
      expect(exporter.names, ['Invoice.pdf']);
      expect(s.documentName, 'Invoice');
      await t.pump();
      final field = t.widget<TextField>(find.byKey(const Key('docName')));
      expect(field.controller!.text, 'Invoice');
    });
  });

  group('shortcuts', () {
    screenTest('⌘R previews and ⌘↩ scans', (t) async {
      await pumpScreen(t);
      await connect(t);
      await shortcut(t, LogicalKeyboardKey.keyR);
      await until(t, () => s.previewPage != null);
      await shortcut(t, LogicalKeyboardKey.enter);
      await until(t, () => s.pageCount == 1 && s.phase == SessionPhase.ready);
    });

    screenTest('⌘S opens Save As and ⌘N starts a new document', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPages(t, 1);
      await shortcut(t, LogicalKeyboardKey.keyS);
      expect(find.byKey(const Key('saveConfirm')), findsOneWidget);
      await t.tap(find.byKey(const Key('saveCancel')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await shortcut(t, LogicalKeyboardKey.keyN);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('new-confirm')));
      await t.pumpAndSettle();
      expect(s.pageCount, 0);
    });

    screenTest('shortcuts do nothing while their button is disabled', (
      t,
    ) async {
      await pumpScreen(t);
      await shortcut(t, LogicalKeyboardKey.keyR);
      await shortcut(t, LogicalKeyboardKey.enter);
      await shortcut(t, LogicalKeyboardKey.keyS);
      expect(s.phase, SessionPhase.disconnected);
      expect(find.byKey(const Key('saveConfirm')), findsNothing);
    });

    screenTest('a text field blocks all but ⌘S', (t) async {
      await pumpScreen(t);
      await connect(t);
      await scanPages(t, 1);
      await t.tap(find.byKey(const Key('docName')));
      await t.pump();
      await shortcut(t, LogicalKeyboardKey.enter);
      await shortcut(t, LogicalKeyboardKey.keyR);
      await shortcut(t, LogicalKeyboardKey.keyN);
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump();
      expect(s.phase, SessionPhase.ready);
      expect(s.pageCount, 1);
      expect(s.previewPage, isNull);
      await shortcut(t, LogicalKeyboardKey.keyS);
      expect(find.byKey(const Key('saveConfirm')), findsOneWidget);
    });
  });

  screenTest('New Document clears the pages and resets the name', (t) async {
    await pumpScreen(t);
    await connect(t);
    await scanPages(t, 1);
    await t.enterText(find.byKey(const Key('docName')), 'Draft');
    expect(s.documentName, 'Draft');
    // Leave the field, then start over. Cancel keeps the pages.
    await t.tap(find.byKey(const Key('newDocument')));
    await t.pumpAndSettle();
    expect(find.text('Start a new document?'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(s.pageCount, 1);
    await t.tap(find.byKey(const Key('newDocument')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('new-confirm')));
    await t.pumpAndSettle();
    expect(s.pageCount, 0);
    expect(find.text('No pages yet.', findRichText: true), findsNothing);
    expect(find.textContaining('No pages yet'), findsOneWidget);
  });
}
