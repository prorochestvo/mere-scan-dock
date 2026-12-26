import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/ios/ios_scan_screen.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/theme.dart';
import 'package:merescan/wsd/wsd.dart';

import '../../wsd/fake_scanner.dart';
import '../support.dart';

final _firstDigest = List.filled(64, 'a').join();
final _oldDigest = List.filled(64, 'b').join();

class _TrustClient extends WsdClient {
  _TrustClient(super.endpoint, this.pin, this.changed)
    : super(busyRetryDelays: const []);

  final String? pin;
  final bool changed;

  @override
  Future<ScannerCapabilities> getScannerElements() {
    if (pin != _firstDigest) {
      if (changed && pin != null) {
        throw CertificateChanged(
          host: endpoint.host,
          port: endpoint.port,
          observedDigest: _firstDigest,
          storedDigest: pin!,
        );
      }
      throw CertificateUntrusted(
        host: endpoint.host,
        port: endpoint.port,
        observedDigest: _firstDigest,
      );
    }
    return super.getScannerElements();
  }
}

class _OfflineClient extends WsdClient {
  _OfflineClient(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannerCapabilities> getScannerElements() async =>
      throw const SocketException('offline');
}

void main() {
  group('iOS scanner picker and trust prompts', () {
    late FakeScanner fake;
    late Directory root;
    late SessionHarness harness;

    setUp(() async {
      HttpOverrides.global = null;
      fake = await FakeScanner.start();
      root = await Directory.systemTemp.createTemp('ios-picker-test-');
      harness = SessionHarness(root);
    });

    tearDown(() async {
      harness.session.dispose();
      harness.controller.dispose();
      await fake.close();
      root.deleteSync(recursive: true);
    });

    Future<void> until(WidgetTester tester, bool Function() done) async {
      HttpOverrides.global = null;
      for (var i = 0; i < 1000 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(done(), isTrue, reason: 'timed out: ${harness.session.status}');
    }

    Future<void> pumpScreen(
      WidgetTester tester, {
      SessionHarness? withHarness,
      ThemeData? theme,
      TextScaler textScaler = TextScaler.noScaling,
    }) async {
      final h = withHarness ?? harness;
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: theme ?? lightTheme(),
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(390, 844),
              textScaler: textScaler,
            ),
            child: IosScanScreen(session: h.session, controller: h.controller),
          ),
        ),
      );
      await tester.pump();
    }

    SessionHarness seeded({
      String? selectedAddress,
      String? selectedName,
      String? selectedPin,
      List<(String, String)> others = const [],
      ClientFactory? clientFactory,
    }) {
      var rows = <Map<String, Object?>>[];
      if (selectedAddress != null) {
        rows.add({
          'id': 'scanner-1',
          'address': selectedAddress,
          'userName': selectedName,
          'trustedCertificateSha256': selectedPin,
        });
      }
      rows.addAll([
        for (final (id, address) in others)
          {'id': id, 'address': address, 'userName': id},
      ]);
      final storage = MemoryStorage(
        jsonEncode({
          'version': 1,
          'selectedScannerId': selectedAddress == null ? null : 'scanner-1',
          'scanners': rows,
        }),
      );
      final h = SessionHarness(
        root,
        storage: storage,
        clientFactory: clientFactory,
      );
      addTearDown(h.session.dispose);
      addTearDown(h.controller.dispose);
      return h;
    }

    Future<void> startSaved(WidgetTester tester, SessionHarness h) async {
      unawaited(h.controller.start());
      await until(tester, () => h.controller.loaded);
    }

    testWidgets(
      'picker lists names, row states, the checkmark and Manage last',
      (tester) async {
        final h = seeded(
          selectedAddress: fake.endpoint.toString(),
          selectedName: 'Office MFP',
          others: const [('scanner-2', '192.0.2.20')],
          clientFactory: (e, t, {pin}) => _OfflineClient(e),
        );
        await pumpScreen(tester, withHarness: h);
        await startSaved(tester, h);
        await until(tester, () => h.session.connectFailed);
        await tester.tap(find.byKey(const Key('scanner-pill')));
        await tester.pumpAndSettle();
        expect(find.text('Office MFP'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('picker-scanner-1')),
            matching: find.text('Not reachable'),
          ),
          findsOneWidget,
        );
        expect(find.text('scanner-2'), findsOneWidget);
        expect(find.text('Not checked'), findsOneWidget);
        expect(find.byKey(const Key('picker-scanner-1')), findsOneWidget);
        expect(find.byIcon(CupertinoIcons.check_mark), findsOneWidget);
        expect(find.byKey(const Key('manage-scanners')), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('Manage Scanners…')).dy,
          greaterThan(tester.getTopLeft(find.text('scanner-2')).dy),
        );
      },
    );

    testWidgets('selecting another item changes the selected scanner', (
      tester,
    ) async {
      final h = seeded(
        selectedAddress: fake.endpoint.toString(),
        selectedName: 'Office MFP',
        others: const [('scanner-2', '192.0.2.20')],
        clientFactory: (e, t, {pin}) => _OfflineClient(e),
      );
      await pumpScreen(tester, withHarness: h);
      await startSaved(tester, h);
      await until(tester, () => h.session.connectFailed);
      await tester.tap(find.byKey(const Key('scanner-pill')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('picker-scanner-2')));
      await until(tester, () => h.controller.selectedScannerId == 'scanner-2');
      expect(h.controller.selected?.displayName, 'scanner-2');
    });

    testWidgets('document lock disables other items but keeps Manage enabled', (
      tester,
    ) async {
      final h = seeded(
        selectedAddress: '127.0.0.1:${fake.endpoint.port}',
        selectedName: 'Office MFP',
        others: const [('scanner-2', '192.0.2.20')],
      );
      await pumpScreen(tester, withHarness: h);
      await startSaved(tester, h);
      await until(tester, () => h.session.phase == SessionPhase.ready);
      await tester.tap(find.byKey(const Key('scan-button')));
      await until(tester, () => h.session.pageCount == 1);
      await tester.tap(find.byKey(const Key('scanner-pill')));
      await tester.pumpAndSettle();
      final blocked = tester.widget<PopupMenuItem<String>>(
        find.byKey(const Key('picker-scanner-2')),
      );
      expect(blocked.enabled, isFalse);
      expect(find.byKey(const Key('picker-lock')), findsOneWidget);
      expect(
        find.text('Start a new document to change the scanner.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<PopupMenuItem<String>>(
              find.byKey(const Key('manage-scanners')),
            )
            .enabled,
        isTrue,
      );
      await tester.tap(find.byKey(const Key('manage-scanners')));
      await tester.pumpAndSettle();
      expect(find.text('Scanners'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    });

    testWidgets('unreachable card retries the same scanner and opens picker', (
      tester,
    ) async {
      var attempts = 0;
      final h = seeded(
        selectedAddress: '127.0.0.1:1',
        selectedName: 'Office MFP',
        others: const [('scanner-2', '192.0.2.20')],
        clientFactory: (e, t, {pin}) {
          attempts++;
          return _OfflineClient(e);
        },
      );
      await pumpScreen(tester, withHarness: h);
      await startSaved(tester, h);
      await until(tester, () => h.session.connectFailed);
      expect(find.text('Cannot reach the scanner'), findsOneWidget);
      expect(
        find.text(
          '"Office MFP" does not answer. Check that it is on and on the same Wi-Fi network.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('choose-scanner')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('picker-scanner-2')), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      final selectedId = h.controller.selectedScannerId;
      await tester.tap(find.text('Retry'));
      await until(tester, () => attempts > 1);
      await until(tester, () => h.session.connectFailed);
      expect(h.controller.selectedScannerId, selectedId);
    });

    testWidgets('empty pill opens Scanners and gear row closes settings', (
      tester,
    ) async {
      await pumpScreen(tester);
      await tester.tap(find.byKey(const Key('scanner-pill')));
      await tester.pumpAndSettle();
      expect(find.text('Scanners'), findsOneWidget);
      await tester.tap(find.byKey(const Key('scanners-done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('scanners-row')), findsOneWidget);
      expect(find.byKey(const Key('address')), findsNothing);
      await tester.tap(find.byKey(const Key('scanners-row')));
      await tester.pumpAndSettle();
      expect(find.text('Scanners'), findsOneWidget);
      expect(find.text('Scan settings'), findsNothing);
    });

    testWidgets('first use shows full fingerprint and approval saves pin', (
      tester,
    ) async {
      final h = seeded(
        selectedAddress: '127.0.0.1:${fake.endpoint.port}',
        selectedName: 'Office MFP',
        clientFactory: (e, t, {pin}) => _TrustClient(e, pin, false),
      );
      await pumpScreen(tester, withHarness: h);
      unawaited(h.controller.start());
      await until(tester, () => h.controller.trustRequest != null);
      expect(find.text('Trust "Office MFP"?'), findsOneWidget);
      expect(find.textContaining('Compare the fingerprint'), findsOneWidget);
      expect(
        tester
            .widget<SelectableText>(find.byKey(const Key('trust-observed')))
            .data,
        startsWith('AA:AA:AA:AA'),
      );
      await tester.tap(find.byKey(const Key('trust-approve')));
      await until(tester, () => h.session.phase == SessionPhase.ready);
      expect(h.controller.selected?.trustedCertificateSha256, _firstDigest);
      expect(find.text('Scan settings'), findsNothing);
    });

    testWidgets(
      'first-use Cancel and barrier dismissal decline without leaving main',
      (tester) async {
        final h = seeded(
          selectedAddress: '127.0.0.1:${fake.endpoint.port}',
          selectedName: 'Office MFP',
          clientFactory: (e, t, {pin}) => _TrustClient(e, pin, false),
        );
        await pumpScreen(tester, withHarness: h);
        unawaited(h.controller.start());
        await until(tester, () => h.controller.trustRequest != null);
        await tester.tap(find.byKey(const Key('trust-cancel')));
        await until(tester, () => h.session.connectFailed);
        expect(h.controller.selected?.trustedCertificateSha256, isNull);
        expect(find.text('Scan'), findsOneWidget);
        unawaited(h.session.connect());
        await until(tester, () => h.controller.trustRequest != null);
        await tester.tapAt(const Offset(5, 5));
        await until(tester, () => h.session.connectFailed);
        expect(h.controller.selected?.trustedCertificateSha256, isNull);
        expect(find.text('Scan'), findsOneWidget);
      },
    );

    testWidgets(
      'changed prompt shortens old pin and refusal shows Not reachable',
      (tester) async {
        final h = seeded(
          selectedAddress: '127.0.0.1:${fake.endpoint.port}',
          selectedName: 'Office MFP',
          selectedPin: _oldDigest,
          clientFactory: (e, t, {pin}) => _TrustClient(e, pin, true),
        );
        await pumpScreen(tester, withHarness: h);
        unawaited(h.controller.start());
        await until(tester, () => h.controller.trustRequest != null);
        expect(find.text('Certificate changed'), findsOneWidget);
        expect(
          tester
              .widget<SelectableText>(find.byKey(const Key('trust-stored')))
              .data,
          'BB:BB:BB:BB:BB:BB:BB:BB:…:BB:BB:BB',
        );
        expect(
          tester
              .widget<SelectableText>(find.byKey(const Key('trust-observed')))
              .data,
          startsWith('AA:AA:AA:AA'),
        );
        await tester.tap(find.byKey(const Key('trust-cancel')));
        await until(tester, () => h.session.connectFailed);
        await tester.pumpAndSettle();
        expect(h.controller.selected?.trustedCertificateSha256, _oldDigest);
        expect(find.text('Not reachable'), findsWidgets);
        expect(
          find.text(
            '"Office MFP" does not answer. Check that it is on and on the same Wi-Fi network.',
          ),
          findsNothing,
        );
      },
    );

    testWidgets('changed prompt approval trusts the new certificate', (
      tester,
    ) async {
      final h = seeded(
        selectedAddress: '127.0.0.1:${fake.endpoint.port}',
        selectedName: 'Office MFP',
        selectedPin: _oldDigest,
        clientFactory: (e, t, {pin}) => _TrustClient(e, pin, true),
      );
      await pumpScreen(tester, withHarness: h);
      unawaited(h.controller.start());
      await until(tester, () => h.controller.trustRequest != null);
      await tester.tap(find.byKey(const Key('trust-approve')));
      await until(tester, () => h.session.phase == SessionPhase.ready);
      expect(h.controller.selected?.trustedCertificateSha256, _firstDigest);
    });

    testWidgets(
      'trust appears over Scanners and the same request appears once',
      (tester) async {
        final h = seeded(
          selectedAddress: '127.0.0.1:${fake.endpoint.port}',
          selectedName: 'Office MFP',
          clientFactory: (e, t, {pin}) => _TrustClient(e, pin, false),
        );
        await pumpScreen(tester, withHarness: h);
        await tester.tap(find.byKey(const Key('scanner-pill')));
        await tester.pumpAndSettle();
        expect(find.text('Scanners'), findsOneWidget);
        unawaited(h.controller.start());
        await until(tester, () => h.controller.trustRequest != null);
        await h.controller.rename('scanner-1', 'Renamed MFP');
        await tester.pump();
        expect(find.text('Trust "Office MFP"?'), findsOneWidget);
        expect(find.byKey(const Key('trust-observed')), findsOneWidget);
        await tester.tap(find.byKey(const Key('trust-cancel')));
        await until(tester, () => h.session.connectFailed);
        expect(find.text('Scanners'), findsOneWidget);
      },
    );

    testWidgets('large text and dark theme render the trust prompt', (
      tester,
    ) async {
      final h = seeded(
        selectedAddress: '127.0.0.1:${fake.endpoint.port}',
        selectedName: 'Office MFP',
        clientFactory: (e, t, {pin}) => _TrustClient(e, pin, false),
      );
      await pumpScreen(
        tester,
        withHarness: h,
        theme: darkTheme(),
        textScaler: TextScaler.linear(2),
      );
      unawaited(h.controller.start());
      await until(tester, () => h.controller.trustRequest != null);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Trust and Connect'), findsOneWidget);
    });
  });
}
