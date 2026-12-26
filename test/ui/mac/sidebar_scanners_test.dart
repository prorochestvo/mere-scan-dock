import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/discovery/discovery.dart';
import 'package:merescan/ui/mac/mac_scan_screen.dart';
import 'package:merescan/ui/mac/trust_sheet.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/scanner_controller.dart';
import 'package:merescan/ui/theme.dart';
import 'package:merescan/ui/widgets/scanner_chip.dart';
import 'package:merescan/wsd/wsd.dart';

import '../../wsd/fake_scanner.dart';
import '../support.dart';

class _Discovery implements ScannerDiscovery {
  int searches = 0;

  @override
  DiscoverySearch search() {
    searches++;
    return _Search();
  }
}

class _Search implements DiscoverySearch {
  final _events = StreamController<DiscoveryEvent>.broadcast();

  @override
  Stream<DiscoveryEvent> get events => _events.stream;

  @override
  Future<void> cancel() async {}
}

void main() {
  late FakeScanner fakeA;
  late FakeScanner fakeB;
  late Directory root;
  late SessionHarness h;
  late _Discovery discovery;
  late List<Uri> endpoints;
  Completer<void>? gate;
  var traces = 0;
  var gateAt = 0;
  WsdClient Function(Uri endpoint)? clientOverride;

  setUp(() async {
    fakeA = await FakeScanner.start();
    fakeB = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('sidebar-test-');
    discovery = _Discovery();
    endpoints = [];
    gate = null;
    traces = 0;
    gateAt = 0;
    clientOverride = null;
    h = SessionHarness(
      root,
      discovery: discovery,
      clientFactory: (e, t, {pin}) {
        endpoints.add(e);
        return clientOverride?.call(e) ??
            WsdClient(e, trace: t, busyRetryDelays: const []);
      },
      openTrace: () async {
        traces++;
        if (gate != null && traces == gateAt) await gate!.future;
        return null;
      },
    );
  });

  tearDown(() async {
    await fakeA.close();
    await fakeB.close();
    root.deleteSync(recursive: true);
  });

  String a() => '127.0.0.1:${fakeA.endpoint.port}';
  String b() => '127.0.0.1:${fakeB.endpoint.port}';

  void screenTest(String name, Future<void> Function(WidgetTester t) body) {
    testWidgets(name, (t) async {
      HttpOverrides.global = null;
      t.view.physicalSize = const Size(1180, 740);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      try {
        await body(t);
      } finally {
        await t.pumpWidget(const SizedBox());
        h.session.dispose();
        h.controller.dispose();
        // Let the idle timers of the HTTP connections end.
        await t.pump(const Duration(minutes: 3));
      }
    });
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 1000 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    expect(done(), isTrue, reason: 'timed out: ${h.session.status}');
    await t.pump();
  }

  Future<void> pumpScreen(WidgetTester t) async {
    await t.runAsync(h.controller.start);
    await t.pumpWidget(
      MaterialApp(
        theme: lightTheme(),
        home: MacScanScreen(session: h.session, controller: h.controller),
      ),
    );
    await t.pump();
    await t.pump();
  }

  /// Saves [address], selects it and waits until it is ready. The calls stay
  /// in the test zone; [until] pumps them.
  Future<void> save(WidgetTester t, String address) async {
    unawaited(h.session.connectAddress(address));
    await until(t, () => h.session.phase == SessionPhase.ready);
  }

  Future<void> add(WidgetTester t, String address) async {
    unawaited(h.controller.add(address));
    await until(
      t,
      () => h.controller.scanners.any((s) => s.address == address),
    );
  }

  String idOf(String address) =>
      h.controller.scanners.firstWhere((s) => s.address == address).id;

  Color? tickColor(WidgetTester t, String id) =>
      t.widget<Icon>(find.byKey(Key('scanner-tick-$id'))).color;

  group('empty state', () {
    screenTest('shows the two actions and opens nothing by itself', (t) async {
      await pumpScreen(t);
      expect(find.byKey(const Key('scanners-empty')), findsOneWidget);
      expect(find.byKey(const Key('find-scanners')), findsOneWidget);
      expect(find.byKey(const Key('add-by-address')), findsOneWidget);
      expect(find.byKey(const Key('address')), findsNothing);
      expect(find.byKey(const Key('manage-scanners')), findsNothing);
      expect(h.controller.scannersRequested, isFalse);
      expect(discovery.searches, 0);
      expect(find.text('No scanner'), findsOneWidget);
      expect(find.text('Not connected'), findsNothing);
      expect(find.text('Add a scanner to start.'), findsOneWidget);
      expect(
        find.text('No scanner. Find or add a scanner to start.'),
        findsOneWidget,
      );
    });

    screenTest('Find Scanners opens the window and starts a search', (t) async {
      await pumpScreen(t);
      await t.tap(find.byKey(const Key('find-scanners')));
      await t.pump();
      expect(h.controller.scannersRequested, isTrue);
      expect(h.controller.addAddressRequest, isNull);
      expect(discovery.searches, 1);
      // With the window open, the button starts a new search.
      await t.tap(find.byKey(const Key('find-scanners')));
      await t.pump();
      expect(discovery.searches, 2);
    });

    screenTest('Add by Address opens the window and asks for the address '
        'field', (t) async {
      await pumpScreen(t);
      await t.tap(find.byKey(const Key('add-by-address')));
      await t.pump();
      expect(h.controller.scannersRequested, isTrue);
      expect(h.controller.addAddressRequest, 1);
      // A second click on the open window asks again with a new serial.
      await t.tap(find.byKey(const Key('add-by-address')));
      await t.pump();
      expect(h.controller.addAddressRequest, 2);
      h.controller.dismissScanners();
      expect(h.controller.addAddressRequest, isNull);
    });

    screenTest('the gear opens the Scanners window', (t) async {
      await pumpScreen(t);
      await t.tap(find.byKey(const Key('scanners-gear')));
      await t.pump();
      expect(h.controller.scannersRequested, isTrue);
    });
  });

  group('list', () {
    screenTest('the selected row has a state-coloured checkmark, the others '
        'a grey dot', (t) async {
      gate = Completer<void>();
      gateAt = 1;
      await pumpScreen(t);
      unawaited(h.session.connectAddress(a()));
      await until(t, () => h.session.phase == SessionPhase.connecting);
      final id = idOf(a());
      expect(tickColor(t, id), warnColor);
      expect(find.text('Connecting… · ${a()}'), findsOneWidget);
      expect(find.byKey(Key('scanner-dot-$id')), findsNothing);
      gate!.complete();
      await until(t, () => h.session.phase == SessionPhase.ready);
      expect(tickColor(t, id), okColor);
      expect(find.textContaining('Ready · '), findsOneWidget);

      await add(t, b());
      final other = idOf(b());
      expect(find.byKey(Key('scanner-dot-$other')), findsOneWidget);
      expect(find.byKey(Key('scanner-tick-$other')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(Key('scanner-row-$other')),
          matching: find.textContaining(b()),
        ),
        findsWidgets,
      );
      expect(find.byKey(const Key('manage-scanners')), findsOneWidget);

      await add(t, '127.0.0.1:1');
      await t.tap(find.byKey(Key('scanner-row-${idOf('127.0.0.1:1')}')));
      await until(t, () => h.session.statusIsError);
      expect(tickColor(t, idOf('127.0.0.1:1')), dangerColor);
      expect(find.text('Not reachable · 127.0.0.1:1'), findsOneWidget);
    });

    screenTest('one click selects another row and connects to it', (t) async {
      await pumpScreen(t);
      await save(t, a());
      await add(t, b());
      await t.tap(find.byKey(Key('scanner-row-${idOf(b())}')));
      await until(
        t,
        () => h.session.phase == SessionPhase.ready && h.session.address == b(),
      );
      expect(h.controller.selected?.address, b());
      expect(tickColor(t, idOf(b())), okColor);
      expect(find.byKey(Key('scanner-tick-${idOf(a())}')), findsNothing);
      expect(find.byKey(Key('scanner-dot-${idOf(a())}')), findsOneWidget);
    });

    screenTest('a click while another connection runs cancels the old '
        'attempt', (t) async {
      await pumpScreen(t);
      await save(t, a());
      await add(t, b());
      gate = Completer<void>();
      gateAt = traces + 1;
      await t.tap(find.byKey(Key('scanner-row-${idOf(b())}')));
      await until(t, () => h.session.phase == SessionPhase.connecting);
      expect(h.controller.selected?.address, b());
      // The old attempt is still blocked. A click on the first row cancels
      // it and connects there.
      await t.tap(find.byKey(Key('scanner-row-${idOf(a())}')));
      await until(
        t,
        () => h.session.phase == SessionPhase.ready && h.session.address == a(),
      );
      endpoints.clear();
      gate!.complete();
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump();
      expect(endpoints, isEmpty, reason: 'the cancelled attempt never ran');
      expect(h.controller.selected?.address, a());
      expect(h.session.phase, SessionPhase.ready);
      expect(tickColor(t, idOf(a())), okColor);
    });

    screenTest('a document with pages disables the other rows and shows the '
        'lock message', (t) async {
      await pumpScreen(t);
      await save(t, a());
      await add(t, b());
      expect(find.byKey(const Key('scanner-locked')), findsNothing);
      await t.tap(find.byKey(const Key('scan')));
      await until(t, () => h.session.pageCount == 1);
      await until(t, () => h.session.phase == SessionPhase.ready);
      expect(
        find.text('Start a new document to change the scanner.'),
        findsOne,
      );
      await t.tap(find.byKey(Key('scanner-row-${idOf(b())}')));
      await t.pump();
      expect(h.controller.selected?.address, a(), reason: 'locked');
      expect(h.session.phase, SessionPhase.ready);
      h.session.newDocument();
      await t.pump();
      expect(find.byKey(const Key('scanner-locked')), findsNothing);
    });
  });

  group('trust sheet', () {
    final first = List.filled(64, 'a').join();
    final second = List.filled(64, 'b').join();

    Future<TrustRequest> request(
      WidgetTester t, {
      Object? owner,
      String? stored,
    }) async {
      final scanner = h.controller.scanners.first;
      if (stored != null) {
        unawaited(h.controller.commitPin(scanner.id, scanner.endpoint, stored));
        await until(
          t,
          () => h.controller.scanners.first.trustedCertificateSha256 == stored,
        );
      }
      final challenge = stored == null
          ? CertificateUntrusted(
              host: scanner.endpoint.host,
              port: scanner.endpoint.port,
              observedDigest: first,
            )
          : CertificateChanged(
              host: scanner.endpoint.host,
              port: scanner.endpoint.port,
              observedDigest: first,
              storedDigest: stored,
            );
      final r = h.controller.requestTrust(scanner, challenge, owner: owner);
      await t.pump();
      return r;
    }

    Future<void> saved(WidgetTester t) async {
      // The scanner answers nothing, so no socket stays open.
      clientOverride = _Offline.new;
      await pumpScreen(t);
      await add(t, a());
    }

    screenTest('a request of the main window shows the full fingerprint '
        'and Trust and Connect approves it', (t) async {
      await saved(t);
      final r = await request(t);
      expect(find.byKey(const Key('trust-sheet')), findsOneWidget);
      expect(find.textContaining('Trust the certificate of'), findsOneWidget);
      final text = t.widget<SelectableText>(
        find.byKey(const Key('trust-observed')),
      );
      expect(text.data, formatFingerprint(first));
      expect(text.data, contains('AA:AA'));
      expect(text.data!.split('\n'), hasLength(2));
      expect(find.byKey(const Key('trust-stored')), findsNothing);
      await t.tap(find.byKey(const Key('trust-approve')));
      await t.pump();
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
      expect(await r.decision, first);
      await t.pump();
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
    });

    screenTest('Cancel and Escape refuse a first-use certificate; Return '
        'trusts it', (t) async {
      await saved(t);
      var r = await request(t);
      await t.tap(find.byKey(const Key('trust-cancel')));
      await t.pump();
      expect(await r.decision, isNull);
      await t.pump();
      r = await request(t);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(await r.decision, isNull);
      await t.pump();
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
      r = await request(t);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(await r.decision, first);
    });

    screenTest('a changed certificate shows both fingerprints; Return and '
        'Escape take the safe action', (t) async {
      await saved(t);
      var r = await request(t, stored: second);
      expect(find.textContaining('changed'), findsWidgets);
      expect(
        t.widget<SelectableText>(find.byKey(const Key('trust-stored'))).data,
        formatFingerprint(second),
      );
      expect(
        t.widget<SelectableText>(find.byKey(const Key('trust-observed'))).data,
        formatFingerprint(first),
      );
      expect(find.text('Don\'t Connect'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(await r.decision, isNull);
      await t.pump();
      r = await request(t, stored: second);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(await r.decision, isNull);
      await t.pump();
      r = await request(t, stored: second);
      await t.tap(find.byKey(const Key('trust-approve')));
      await t.pump();
      expect(await r.decision, first);
    });

    screenTest('a request of the Settings window does not show here', (
      t,
    ) async {
      await saved(t);
      final r = await request(t, owner: Object());
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
      r.decline();
    });

    screenTest('closing the window declines its unanswered request', (t) async {
      await saved(t);
      final r = await request(t);
      expect(find.byKey(const Key('trust-sheet')), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      expect(await r.decision, isNull);
    });

    screenTest('a request that ends elsewhere removes the sheet', (t) async {
      await saved(t);
      final r = await request(t);
      r.decline();
      await t.pump();
      await t.pump();
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
    });

    screenTest('a refused connection leaves the scanner not reachable', (
      t,
    ) async {
      clientOverride = (e) => _Untrusted(e, first);
      await pumpScreen(t);
      unawaited(h.session.connectAddress(a()));
      await until(t, () => t.any(find.byKey(const Key('trust-sheet'))));
      await t.tap(find.byKey(const Key('trust-cancel')));
      await until(t, () => h.session.phase == SessionPhase.disconnected);
      await t.pump();
      expect(h.session.connectFailed, isTrue);
      expect(
        t.widget<ScannerChip>(find.byType(ScannerChip)).state,
        ScannerState.notReachable,
      );
      expect(h.controller.selected?.trustedCertificateSha256, isNull);
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
    });
  });
}

class _Offline extends WsdClient {
  _Offline(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannerCapabilities> getScannerElements() async =>
      throw const SocketException('offline');
}

class _Untrusted extends WsdClient {
  _Untrusted(super.endpoint, this.digest) : super(busyRetryDelays: const []);
  final String digest;

  @override
  Future<ScannerCapabilities> getScannerElements() async =>
      throw CertificateUntrusted(
        host: endpoint.host,
        port: endpoint.port,
        observedDigest: digest,
      );
}
