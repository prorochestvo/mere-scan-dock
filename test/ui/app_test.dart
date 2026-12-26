import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/app.dart';
import 'package:merescan/ui/discovery/discovery.dart';
import 'package:merescan/ui/scanner_controller.dart';

import '../wsd/fake_scanner.dart';
import 'support.dart';

class _AppDiscovery implements ScannerDiscovery {
  final searches = <_AppSearch>[];
  @override
  DiscoverySearch search() {
    final search = _AppSearch();
    searches.add(search);
    return search;
  }
}

class _AppSearch implements DiscoverySearch {
  final _events = StreamController<DiscoveryEvent>.broadcast();
  bool cancelled = false;
  @override
  Stream<DiscoveryEvent> get events => _events.stream;
  @override
  Future<void> cancel() async {
    cancelled = true;
    await _events.close();
  }
}

void main() {
  late FakeScanner fake;
  late Directory root;
  late SessionHarness h;
  late CapturingExporter exporter;

  setUp(() async {
    HttpOverrides.global = null;
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('ui-test-');
    exporter = CapturingExporter();
    h = SessionHarness(root, exporter: exporter);
  });

  tearDown(() async {
    h.session.dispose();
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
    expect(done(), isTrue, reason: 'timed out');
  }

  /// Runs [body] with the app in [layout], then lets the HTTP keep-alive
  /// timer of the fake scanner end.
  void appTest(
    String name,
    AppLayout layout,
    Future<void> Function(WidgetTester t) body, {
    String? Function()? remembered,
  }) => testWidgets('$name (${layout.name})', (t) async {
    h.session.dispose();
    h = SessionHarness(
      root,
      store: MemoryStore(remembered?.call()),
      exporter: exporter,
    );
    final controller = ScannerController(storage: h.storage, legacy: h.store);
    addTearDown(controller.dispose);
    t.view.physicalSize = layout == AppLayout.mac
        ? const Size(1180, 740)
        : const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MereScanApp(dependencies: h.deps, layout: layout, controller: controller),
    );
    await t.pump();
    await t.pump();
    await body(t);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  String addressText(WidgetTester t) =>
      t.widget<TextField>(find.byKey(const Key('address'))).controller!.text;

  int macPages(WidgetTester t) =>
      int.parse(t.widget<Text>(find.byKey(const Key('pageCount'))).data!);

  int iosPages(WidgetTester t) {
    final badge = find.byKey(const Key('page-badge'));
    return t.any(badge) ? int.parse(t.widget<Text>(badge).data!) : 0;
  }

  appTest(
    'lists the remembered scanner in the sidebar',
    AppLayout.mac,
    (t) async {
      await until(t, () => t.any(find.textContaining('192.0.2.10')));
      expect(find.byKey(const Key('address')), findsNothing);
      expect(find.byKey(const Key('find-scanners')), findsNothing);
    },
    remembered: () => '192.0.2.10',
  );

  appTest('shows the remembered address', AppLayout.ios, (t) async {
    await t.tap(find.byKey(const Key('settings-button')));
    await t.pumpAndSettle();
    await until(t, () => addressText(t) == '192.0.2.10');
  }, remembered: () => '192.0.2.10');

  testWidgets(
    'iOS empty start stays closed and pause cancels Scanners search',
    (t) async {
      final discovery = _AppDiscovery();
      final controller = ScannerController(
        storage: MemoryStorage(),
        legacy: MemoryStore(),
        discovery: discovery,
      );
      addTearDown(controller.dispose);
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MereScanApp(
          dependencies: h.deps,
          layout: AppLayout.ios,
          controller: controller,
        ),
      );
      await t.pump();
      await t.pump();
      expect(controller.scannersRequested, isFalse);
      expect(find.text('Scanners'), findsNothing);
      controller.requestScanners();
      await t.pump(const Duration(milliseconds: 400));
      await t.pump(const Duration(milliseconds: 400));
      expect(discovery.searches, hasLength(1));
      expect(find.text('Scanners'), findsOneWidget);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await until(t, () => discovery.searches.single.cancelled);
      await t.pumpWidget(const SizedBox());
    },
  );

  appTest(
    'two pages then Save As builds a two-page PDF',
    AppLayout.mac,
    (t) async {
      await until(t, () => t.any(find.textContaining('Ready')));
      for (var n = 1; n <= 2; n++) {
        await t.tap(find.byKey(const Key('scan')));
        await until(t, () => macPages(t) == n);
      }
      await t.tap(find.byKey(const Key('saveAs')));
      await t.pump();
      await t.tap(find.byKey(const Key('saveConfirm')));
      await until(t, () => exporter.bytes != null);
      expect(pdfPageCount(exporter.bytes!), 2);
      expect(macPages(t), 2);
    },
    remembered: () => '127.0.0.1:${fake.endpoint.port}',
  );

  appTest('two pages then Export builds a two-page PDF', AppLayout.ios, (
    t,
  ) async {
    await t.tap(find.byKey(const Key('settings-button')));
    await t.pumpAndSettle();
    await t.enterText(
      find.byKey(const Key('address')),
      '127.0.0.1:${fake.endpoint.port}',
    );
    await t.pump();
    await t.tap(find.byKey(const Key('connect')));
    await until(t, () => t.any(find.textContaining('Ready')));
    await t.tap(find.byKey(const Key('settings-done')));
    await t.pumpAndSettle();
    for (var n = 1; n <= 2; n++) {
      await t.tap(find.byKey(const Key('scan-button')));
      await until(t, () => iosPages(t) == n);
    }
    await t.tap(find.text('Export'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('export-confirm')));
    await until(t, () => exporter.bytes != null);
    expect(pdfPageCount(exporter.bytes!), 2);
    expect(iosPages(t), 2);
  });
}
