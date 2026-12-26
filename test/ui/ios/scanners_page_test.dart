import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/discovery/discovery.dart';
import 'package:merescan/ui/ios/ios_scan_screen.dart';
import 'package:merescan/ui/ios/scanners_page.dart';
import 'package:merescan/ui/scanner_controller.dart';
import 'package:merescan/ui/theme.dart';
import 'package:merescan/wsd/wsd.dart';

import '../support.dart';

class _Discovery implements ScannerDiscovery {
  final searches = <_Search>[];
  @override
  DiscoverySearch search() {
    final value = _Search();
    searches.add(value);
    return value;
  }
}

class _Search implements DiscoverySearch {
  final _events = StreamController<DiscoveryEvent>.broadcast();
  bool cancelled = false;
  @override
  Stream<DiscoveryEvent> get events => _events.stream;
  @override
  Future<void> cancel() async {
    cancelled = true;
    await _events.close();
  }

  void emit(DiscoveryEvent event) => _events.add(event);
}

class _NoNetworkClient extends WsdClient {
  _NoNetworkClient(super.endpoint) : super(busyRetryDelays: const []);

  @override
  Future<ScannerCapabilities> getScannerElements() async =>
      const ScannerCapabilities(
        formats: ['image/jpeg'],
        colorModes: ['Grayscale8'],
        resolutions: [75],
        maxWidth: 1000,
        maxHeight: 1000,
      );
}

void main() {
  late Directory root;
  late SessionHarness h;
  late _Discovery discovery;
  late List<Uri> launched;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ios-scanners-test-');
    discovery = _Discovery();
    launched = [];
    h = SessionHarness(
      root,
      discovery: discovery,
      clientFactory: (endpoint, _, {pin}) => _NoNetworkClient(endpoint),
      rowClientFactory: (endpoint, _, {pin}) => _NoNetworkClient(endpoint),
    );
  });

  tearDown(() async {
    h.session.dispose();
    h.controller.dispose();
    root.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.runAsync(h.controller.start);
    await t.pumpWidget(
      MaterialApp(
        theme: lightTheme(),
        home: IosScanScreen(
          session: h.session,
          controller: h.controller,
          launcher: (uri) async {
            launched.add(uri);
            return true;
          },
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 1000 && !done(); i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await t.pump();
    }
    expect(done(), isTrue);
  }

  testWidgets('empty start stays closed and both entry points open one route', (
    t,
  ) async {
    await pump(t);
    expect(h.controller.scannersRequested, isFalse);
    expect(find.text('Scanners'), findsNothing);
    expect(find.text('No scanner'), findsOneWidget);
    expect(find.byKey(const Key('empty-stage')), findsOneWidget);
    await t.tap(find.byKey(const Key('add-scanner')));
    expect(h.controller.scannersRequested, isTrue);
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Scanners'), findsOneWidget);
    expect(discovery.searches, hasLength(1));
    expect(find.byType(ScannersPage), findsOneWidget);
    await t.tap(find.byKey(const Key('scanners-done')));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Scanners'), findsNothing);
    expect(h.controller.scannersRequested, isFalse);
    await t.tap(find.byKey(const Key('scanner-pill')));
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.byType(ScannersPage), findsOneWidget);
    expect(discovery.searches, hasLength(2));
  });

  testWidgets('saves address and validates URL keyboard settings', (t) async {
    await pump(t);
    h.controller.requestScanners();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    await t.scrollUntilVisible(
      find.byKey(const Key('address-field')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    final field = t.widget<TextField>(find.byKey(const Key('address-field')));
    expect(field.keyboardType, TextInputType.url);
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
    await t.enterText(
      find.byKey(const Key('address-field')),
      '192.0.2.50:70000',
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('The port must be from 1 to 65535.'), findsOneWidget);
    await t.enterText(
      find.byKey(const Key('address-field')),
      'scanner.example',
    );
    await t.pump(const Duration(milliseconds: 400));
    await t.scrollUntilVisible(
      find.byKey(const Key('add-button')),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      t.widget<TextButton>(find.byKey(const Key('add-button'))).onPressed,
      isNotNull,
    );
    await t.tap(find.byKey(const Key('add-button')));
    await until(t, () => h.controller.scanners.isNotEmpty);
    expect(h.controller.scanners.single.address, 'scanner.example');
    expect(find.textContaining('scanner.example ·'), findsOneWidget);
  });

  testWidgets('found row adds and then shows Saved; search shows progress', (
    t,
  ) async {
    await pump(t);
    h.controller.requestScanners();
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    await t.scrollUntilVisible(
      find.text('Searching…'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Searching…'), findsOneWidget);
    discovery.searches.single.emit(
      DiscoveryFound(
        endpoint: Uri(
          scheme: 'http',
          host: '192.0.2.10',
          port: 3911,
          path: '/scanner',
        ),
        name: 'Office MFP',
      ),
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const Key('found-http://192.0.2.10:3911/scanner')),
      findsOneWidget,
    );
    await t.tap(
      find.byKey(const Key('found-add-http://192.0.2.10:3911/scanner')),
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Saved'), findsOneWidget);
    h.controller.searchAgain();
    await t.pump();
    expect(find.text('Searching…'), findsOneWidget);
  });

  testWidgets('permission card opens settings and starts another search', (
    t,
  ) async {
    await pump(t);
    h.controller.requestScanners();
    await t.pump();
    await t.pump();
    discovery.searches.single.emit(const DiscoveryAccessDenied());
    await t.pump();
    expect(find.byKey(const Key('permission-card')), findsOneWidget);
    await t.tap(find.byKey(const Key('open-settings')));
    await t.pump();
    expect(launched, [appSettingsUri]);
    await t.tap(
      find.descendant(
        of: find.byKey(const Key('permission-card')),
        matching: find.byKey(const Key('search-again')),
      ),
    );
    await t.pump();
    expect(discovery.searches, hasLength(2));
    expect(find.byType(ScannersPage), findsOneWidget);
  });

  Future<void> settle(WidgetTester t) async {
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
  }

  /// Opens Scanners with two saved scanners; `scanner-1` is selected.
  Future<void> openWithTwo(WidgetTester t) async {
    await pump(t);
    await t.runAsync(() => h.controller.add('192.0.2.10'));
    await t.runAsync(() => h.controller.add('192.0.2.20'));
    h.controller.requestScanners();
    await settle(t);
    await until(
      t,
      () => h.controller.rowState('scanner-2') == ScannerRowState.ready,
    );
  }

  const digest =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

  testWidgets('saved rows show the checkmark, the state and the lock', (
    t,
  ) async {
    await openWithTwo(t);
    await t.runAsync(
      () => h.controller.commitPin(
        'scanner-2',
        h.controller.scanners[1].endpoint,
        digest,
      ),
    );
    await t.pump();
    final first = find.byKey(const Key('saved-scanner-1'));
    final second = find.byKey(const Key('saved-scanner-2'));
    expect(
      find.descendant(
        of: first,
        matching: find.byIcon(CupertinoIcons.check_mark),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: second,
        matching: find.byIcon(CupertinoIcons.check_mark),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: second,
        matching: find.byIcon(CupertinoIcons.lock_fill),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: first,
        matching: find.byIcon(CupertinoIcons.lock_fill),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: second, matching: find.text('192.0.2.20 · Ready')),
      findsOneWidget,
    );
    expect(find.text('Tap a scanner to use it.'), findsOneWidget);
  });

  testWidgets('a tap selects another scanner when the choice is free', (
    t,
  ) async {
    await openWithTwo(t);
    await t.tap(find.byKey(const Key('saved-scanner-2')));
    await until(t, () => h.controller.selectedScannerId == 'scanner-2');
  });

  testWidgets('the document lock disables the other rows and shows why', (
    t,
  ) async {
    await openWithTwo(t);
    h.controller.selectLockReason = () =>
        'Start a new document to change the scanner.';
    h.controller.requestScanners();
    h.controller.searchAgain();
    await t.pump();
    expect(find.byKey(const Key('scanner-locked')), findsOneWidget);
    await t.tap(find.byKey(const Key('saved-scanner-2')));
    await t.pump();
    expect(h.controller.selectedScannerId, 'scanner-1');
  });

  testWidgets('swipe reveals Rename and Remove; Remove deletes the row', (
    t,
  ) async {
    await openWithTwo(t);
    await t.drag(
      find.byKey(const Key('saved-scanner-2')),
      const Offset(-200, 0),
    );
    await settle(t);
    expect(find.byKey(const Key('swipe-rename-scanner-2')), findsOneWidget);
    await t.tap(find.byKey(const Key('swipe-remove-scanner-2')));
    await until(t, () => h.controller.scanners.length == 1);
    await settle(t);
    expect(find.byKey(const Key('saved-scanner-2')), findsNothing);
  });

  testWidgets('long press offers Rename and Remove; Return saves the name', (
    t,
  ) async {
    await openWithTwo(t);
    await t.longPress(find.byKey(const Key('saved-scanner-2')));
    await settle(t);
    expect(find.byKey(const Key('menu-remove')), findsOneWidget);
    await t.tap(find.byKey(const Key('menu-rename')));
    await settle(t);
    expect(find.byKey(const Key('rename-cancel')), findsOneWidget);
    await t.enterText(find.byKey(const Key('rename-field')), 'Studio');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await until(t, () => h.controller.scanners[1].userName == 'Studio');
    await settle(t);
    expect(find.byKey(const Key('rename-field')), findsNothing);
    expect(find.text('Studio'), findsOneWidget);
  });

  testWidgets('Save keeps the name; Cancel restores it', (t) async {
    await openWithTwo(t);
    await t.longPress(find.byKey(const Key('saved-scanner-2')));
    await settle(t);
    await t.tap(find.byKey(const Key('menu-rename')));
    await settle(t);
    await t.enterText(find.byKey(const Key('rename-field')), 'Archive');
    await t.tap(find.byKey(const Key('rename-cancel')));
    await settle(t);
    expect(h.controller.scanners[1].userName, isNull);
    expect(find.text('Archive'), findsNothing);
    await t.longPress(find.byKey(const Key('saved-scanner-2')));
    await settle(t);
    await t.tap(find.byKey(const Key('menu-rename')));
    await settle(t);
    await t.enterText(find.byKey(const Key('rename-field')), 'Archive');
    await t.tap(find.byKey(const Key('rename-save')));
    await until(t, () => h.controller.scanners[1].userName == 'Archive');
  });

  testWidgets('a finished search without results shows the empty card', (
    t,
  ) async {
    await pump(t);
    h.controller.requestScanners();
    await settle(t);
    discovery.searches.single.emit(const DiscoveryFinished(0));
    await t.pump();
    await t.pump();
    await t.scrollUntilVisible(
      find.byKey(const Key('empty-found-card')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('No scanners found.'), findsOneWidget);
    expect(find.text('No saved scanners. Add one below.'), findsOneWidget);
  });
}
