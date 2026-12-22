import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/ui/app.dart';

import '../wsd/fake_scanner.dart';
import 'support.dart';

void main() {
  late FakeScanner fake;
  late Directory root;
  late SessionHarness h;

  setUp(() async {
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('ui-test-');
    h = SessionHarness(root, store: MemoryStore('192.0.2.10'));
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
    expect(done(), isTrue, reason: 'timed out: ${_status(t)}');
  }

  Future<void> pumpApp(WidgetTester t) async {
    await t.pumpWidget(MereScanDockApp(dependencies: h.deps));
    await t.pump();
  }

  Future<void> connect(WidgetTester t) async {
    await t.enterText(
      find.byKey(const Key('address')),
      '127.0.0.1:${fake.endpoint.port}',
    );
    await t.tap(find.text('Connect'));
    await until(t, () => t.any(find.byKey(const Key('areaLimit'))));
  }

  testWidgets('shows the remembered address and the connect button', (t) async {
    await pumpApp(t);
    await until(t, () => true);
    final field = t.widget<TextField>(find.byKey(const Key('address')));
    expect(field.controller!.text, '192.0.2.10');
    expect(find.text('Scan next page'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
  });

  testWidgets('two pages then Done builds a two-page PDF', (t) async {
    await pumpApp(t);
    await connect(t);
    expect(find.byKey(const Key('areaLimit')), findsOneWidget);
    expect(find.textContaining('8.5 x 11.0 in'), findsOneWidget);

    for (var n = 1; n <= 2; n++) {
      await t.tap(find.text('Scan next page'));
      await until(t, () => _pages(t) == n);
      expect(find.text('Pages: $n'), findsOneWidget);
    }
    await t.tap(find.text('Done'));
    await until(t, () => h.captured.bytes != null);
    expect(pdfPageCount(h.captured.bytes!), 2);
    await until(t, () => _status(t).contains('Saved to'));
    expect(_pages(t), 2);
    expect(h.leftovers().where((e) => e.path.contains('export-')), isEmpty);
    await t.tap(find.text('Discard'));
    await t.pump();
    expect(_pages(t), 0);
    expect(h.leftovers(), isEmpty);
  });

  testWidgets('Cancel stops a stalled scan and keeps earlier pages', (t) async {
    await pumpApp(t);
    await connect(t);
    await t.tap(find.text('Scan next page'));
    await until(t, () => _pages(t) == 1);

    fake.stallAt = 1000;
    await t.tap(find.text('Scan next page'));
    await until(t, () => fake.stalled.isCompleted);
    // Duplicate starts are blocked while the scan runs.
    final scan = t.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Scan next page'),
    );
    expect(scan.onPressed, isNull);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await t.tap(find.text('Cancel'));
    await until(t, () => _status(t).contains('cancelled'));
    expect(find.text('Pages: 1'), findsOneWidget);
    expect(find.textContaining('cancelled'), findsOneWidget);
  });

  testWidgets('a busy scanner shows the busy status', (t) async {
    await pumpApp(t);
    await connect(t);
    fake.createFaultSubcode = 'ServerErrorNotAcceptingJobs';
    await t.tap(find.text('Scan next page'));
    await until(t, () => _status(t).contains('busy'));
    expect(find.textContaining('The scanner is busy'), findsOneWidget);
    expect(find.text('Pages: 0'), findsOneWidget);
  });

  testWidgets('a bad address shows the parse error', (t) async {
    await pumpApp(t);
    await t.enterText(find.byKey(const Key('address')), 'host:99999');
    await t.tap(find.text('Connect'));
    await t.pump();
    expect(find.textContaining('port must be from 1 to 65535'), findsOneWidget);
  });
}

String _status(WidgetTester t) =>
    t.widget<SelectableText>(find.byKey(const Key('status'))).data!;

int _pages(WidgetTester t) {
  final text = t.widget<Text>(find.byKey(const Key('pageCount'))).data!;
  return int.parse(text.split(': ').last);
}
