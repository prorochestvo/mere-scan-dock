import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/mac/settings_app.dart';
import 'package:merescan/ui/mac/settings_relay.dart';
import 'package:merescan/ui/mac/settings_snapshot.dart';
import 'package:merescan/ui/mac/scanners_view.dart';
import 'package:merescan/ui/scanner_controller.dart';

class _Link implements RelayLink {
  _Link(this.current);
  SettingsSnapshot current;
  RelayHandler? handler;
  final commands = <(String, Map<String, Object?>)>[];
  RelayResult commandResult = const RelayResult.ok();

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? args]) async {
    if (method == 'ready') return current.toJson();
    if (method == 'command') {
      final values = Map<String, Object?>.from(args!);
      final name = values.remove('command')! as String;
      commands.add((name, values));
      return commandResult.toJson();
    }
    return null;
  }

  @override
  set onCall(RelayHandler? value) => handler = value;

  Future<void> emit(SettingsSnapshot next) async {
    await handler?.call('snapshot', next.toJson());
  }
}

SettingsSnapshot _snapshot({
  int session = 1,
  int revision = 1,
  List<SettingsRow> scanners = const [],
  String? selectedId,
  String? lockReason,
  DiscoveryState discoveryState = DiscoveryState.finished,
  List<SettingsFound> discovered = const [],
  String? error,
  SettingsTrust? trust,
  int? addAddressRequest,
}) => SettingsSnapshot(
  session: session,
  revision: revision,
  scanners: scanners,
  selectedId: selectedId,
  lockReason: lockReason,
  discoveryState: discoveryState,
  discovered: discovered,
  error: error,
  trust: trust,
  addAddressRequest: addAddressRequest,
);

SettingsTrust _trust(int id, {TrustKind kind = TrustKind.firstUse}) =>
    SettingsTrust(
      id: id,
      kind: kind,
      scannerId: 'a',
      scannerName: 'Office MFP',
      address: '192.0.2.10',
      observedDigest: List.filled(64, 'a').join(),
      storedDigest: kind == TrustKind.changed
          ? List.filled(64, 'b').join()
          : null,
    );

SettingsRow _row(
  String id,
  String address,
  String name,
  ScannerRowState state, {
  bool trusted = false,
}) => SettingsRow(
  id: id,
  address: address,
  name: name,
  userName: null,
  foundName: name,
  trusted: trusted,
  state: state,
);

Future<({SettingsRelayClient client, _Link link})> _pump(
  WidgetTester tester,
  SettingsSnapshot snapshot,
) async {
  final link = _Link(snapshot);
  final client = SettingsRelayClient(link);
  await tester.pumpWidget(
    ScannersSettingsApp(key: UniqueKey(), client: client),
  );
  await tester.pump();
  return (client: client, link: link);
}

void main() {
  group('Saved scanners', () {
    testWidgets('shows the first launch empty state', (tester) async {
      final app = await _pump(tester, _snapshot());
      addTearDown(app.client.dispose);
      expect(
        find.text(
          'No saved scanners. Add one from the network or by its address.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('address-field')), findsOneWidget);
      expect(find.byKey(const Key('plus-button')), findsOneWidget);
      expect(find.byKey(const Key('minus-button')), findsOneWidget);
    });

    testWidgets('shows In use, row states, and trusted lock', (tester) async {
      final app = await _pump(
        tester,
        _snapshot(
          scanners: [
            _row('a', '192.0.2.10', 'Office MFP', ScannerRowState.ready),
            _row(
              'b',
              'https://192.0.2.20:8443/wsd',
              'Studio',
              ScannerRowState.notReachable,
              trusted: true,
            ),
            _row(
              'c',
              '[2001:db8::40]:5357',
              'Archive',
              ScannerRowState.checking,
            ),
            _row('d', 'scanner.local', 'Other', ScannerRowState.connecting),
            _row('e', '192.0.2.41', 'Unused', ScannerRowState.notChecked),
          ],
          selectedId: 'a',
        ),
      );
      addTearDown(app.client.dispose);
      expect(find.text('In use'), findsOneWidget);
      for (final text in [
        'Ready',
        'Not reachable',
        'Checking…',
        'Connecting…',
        'Not checked',
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    });

    testWidgets('selects a clicked row only when selection is free', (
      tester,
    ) async {
      final rows = [
        _row('a', '192.0.2.10', 'A', ScannerRowState.ready),
        _row('b', '192.0.2.11', 'B', ScannerRowState.notChecked),
      ];
      final free = await _pump(
        tester,
        _snapshot(scanners: rows, selectedId: 'a'),
      );
      addTearDown(free.client.dispose);
      await tester.tap(find.byKey(const Key('saved-row-b')));
      await tester.pump();
      expect(free.link.commands.single.$1, 'select');
      expect(free.link.commands.single.$2['id'], 'b');

      final locked = await _pump(
        tester,
        _snapshot(
          session: 2,
          scanners: rows,
          selectedId: 'a',
          lockReason: 'Scanning is active.',
        ),
      );
      addTearDown(locked.client.dispose);
      await tester.tap(find.byKey(const Key('saved-row-b')));
      await tester.pump();
      expect(locked.link.commands, isEmpty);
    });

    testWidgets('minus and Delete remove the cursor row; lock disables minus', (
      tester,
    ) async {
      final rows = [
        _row('a', '192.0.2.10', 'A', ScannerRowState.ready),
        _row('b', '192.0.2.11', 'B', ScannerRowState.notChecked),
      ];
      final app = await _pump(
        tester,
        _snapshot(scanners: rows, selectedId: 'a'),
      );
      addTearDown(app.client.dispose);
      await tester.tap(find.byKey(const Key('saved-row-b')));
      await tester.tap(find.byKey(const Key('minus-button')));
      await tester.pump();
      expect(app.link.commands.last.$1, 'remove');
      expect(app.link.commands.last.$2['id'], 'b');
      await tester.tap(find.byKey(const Key('saved-row-b')));
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(app.link.commands.last.$1, 'remove');

      final locked = await _pump(
        tester,
        _snapshot(
          session: 2,
          scanners: rows,
          selectedId: 'a',
          lockReason: 'Busy',
        ),
      );
      addTearDown(locked.client.dispose);
      final button = tester.widget<OutlinedButton>(
        find.byKey(const Key('minus-button')),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('renames on double click, Return saves, and Escape cancels', (
      tester,
    ) async {
      final app = await _pump(
        tester,
        _snapshot(
          scanners: [_row('a', '192.0.2.10', 'Office', ScannerRowState.ready)],
          selectedId: 'a',
        ),
      );
      addTearDown(app.client.dispose);
      await tester.tap(find.text('Office'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Office'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('rename-field')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('rename-field')),
        'Office East',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(
        app.link.commands.any(
          (c) => c.$1 == 'rename' && c.$2['name'] == 'Office East',
        ),
        isTrue,
      );
      await tester.tap(find.text('Office'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Office'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(app.link.commands.where((c) => c.$1 == 'rename').length, 1);
    });

    testWidgets('Delete in address and rename fields does not remove a row', (
      tester,
    ) async {
      final app = await _pump(
        tester,
        _snapshot(
          scanners: [_row('a', '192.0.2.10', 'Office', ScannerRowState.ready)],
          selectedId: 'a',
        ),
      );
      addTearDown(app.client.dispose);
      await tester.tap(find.byKey(const Key('address-field')));
      await tester.enterText(
        find.byKey(const Key('address-field')),
        '192.0.2.10',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(app.link.commands.where((c) => c.$1 == 'remove'), isEmpty);
      await tester.tap(find.text('Office'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Office'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(find.byKey(const Key('rename-field')), 'Office 2');
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();
      expect(app.link.commands.where((c) => c.$1 == 'remove'), isEmpty);
    });
  });

  group('Network discovery', () {
    testWidgets('shows progress, sources, Add, and Saved', (tester) async {
      final app = await _pump(
        tester,
        _snapshot(
          discoveryState: DiscoveryState.searching,
          scanners: [_row('a', '192.0.2.10', 'Office', ScannerRowState.ready)],
          selectedId: 'a',
          discovered: const [
            SettingsFound(
              endpoint: 'http://192.0.2.10:3911/scanner',
              name: 'Office',
              source: 'Bonjour',
            ),
            SettingsFound(
              endpoint: 'http://192.0.2.31:3911/scanner',
              name: 'Front Desk',
              source: 'WS-Discovery',
            ),
          ],
        ),
      );
      addTearDown(app.client.dispose);
      expect(find.text('Searching…'), findsWidgets);
      expect(find.text('Bonjour'), findsOneWidget);
      expect(find.text('WS-Discovery'), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Add'), findsNWidgets(2));
      await tester.tap(find.text('Add').first);
      await tester.pump();
      expect(app.link.commands.last.$1, 'add');
      expect(
        app.link.commands.last.$2['address'],
        'http://192.0.2.31:3911/scanner',
      );
    });

    testWidgets('shows empty result after search completes', (tester) async {
      final app = await _pump(tester, _snapshot());
      addTearDown(app.client.dispose);
      expect(find.byKey(const Key('empty-found-card')), findsOneWidget);
      expect(
        find.textContaining('No scanners found.', findRichText: true),
        findsOneWidget,
      );
      expect(find.byKey(const Key('search-again')), findsOneWidget);
    });

    testWidgets('opens System Settings and retries after permission denial', (
      tester,
    ) async {
      Uri? launched;
      final link = _Link(
        _snapshot(discoveryState: DiscoveryState.accessDenied),
      );
      final client = SettingsRelayClient(link);
      await client.start();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: ScannersView(
            client: client,
            launcher: (uri) async {
              launched = uri;
              return true;
            },
          ),
        ),
      );
      await tester.pump();
      addTearDown(client.dispose);
      expect(find.byKey(const Key('permission-card')), findsOneWidget);
      await tester.tap(find.byKey(const Key('open-system-settings')));
      await tester.pump();
      expect(
        launched.toString(),
        'x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork',
      );
      await tester.tap(find.text('Search Again').last);
      await tester.pump();
      expect(link.commands.last.$1, 'searchAgain');
    });

    testWidgets('shows light and dark themes', (tester) async {
      final app = await _pump(tester, _snapshot());
      addTearDown(app.client.dispose);
      expect(
        Theme.of(tester.element(find.byType(Scaffold))).brightness,
        Brightness.light,
      );
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(ScannersSettingsApp(client: app.client));
      await tester.pump();
      expect(
        Theme.of(tester.element(find.byType(Scaffold))).brightness,
        Brightness.dark,
      );
      expect(find.byKey(const Key('address-field')), findsOneWidget);
    });
  });

  group('Address entry and focus', () {
    testWidgets('validates input and submits with Return', (tester) async {
      final app = await _pump(tester, _snapshot());
      addTearDown(app.client.dispose);
      final button = find.byKey(const Key('add-button'));
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(
        find.byKey(const Key('address-field')),
        '192.0.2.10:70000',
      );
      await tester.pump();
      expect(find.text('The port must be from 1 to 65535.'), findsOneWidget);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(
        find.byKey(const Key('address-field')),
        'scanner.local',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(app.link.commands.single.$1, 'add');
      expect(app.link.commands.single.$2['address'], 'scanner.local');
    });

    testWidgets('keeps a rejected address and shows the relay error', (
      tester,
    ) async {
      final app = await _pump(tester, _snapshot());
      addTearDown(app.client.dispose);
      app.link.commandResult = const RelayResult.failed('Scanner is busy.');
      await tester.enterText(
        find.byKey(const Key('address-field')),
        '192.0.2.10',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('add-button')));
      await tester.pump();
      expect(find.text('Scanner is busy.'), findsOneWidget);
      expect(find.text('192.0.2.10'), findsOneWidget);
    });

    testWidgets('plus focuses the address field', (tester) async {
      final app = await _pump(
        tester,
        _snapshot(
          scanners: [_row('a', '192.0.2.10', 'A', ScannerRowState.ready)],
          selectedId: 'a',
        ),
      );
      addTearDown(app.client.dispose);
      await tester.tap(find.byKey(const Key('plus-button')));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('address-field')))
            .focusNode!
            .hasFocus,
        isTrue,
      );
    });

    testWidgets(
      'focuses address after an empty search unless the user interacted',
      (tester) async {
        final empty = await _pump(tester, _snapshot());
        addTearDown(empty.client.dispose);
        await tester.pump();
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('address-field')))
              .focusNode!
              .hasFocus,
          isTrue,
        );

        final interacted = await _pump(
          tester,
          _snapshot(
            session: 2,
            scanners: [_row('a', '192.0.2.10', 'A', ScannerRowState.ready)],
            selectedId: 'a',
          ),
        );
        addTearDown(interacted.client.dispose);
        await tester.enterText(
          find.byKey(const Key('address-field')),
          'scanner.local',
        );
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('address-field')))
              .focusNode!
              .hasFocus,
          isTrue,
        );
      },
    );

    testWidgets('does not focus address after a row click during search', (
      tester,
    ) async {
      final link = _Link(
        _snapshot(
          discoveryState: DiscoveryState.searching,
          scanners: [_row('a', '192.0.2.10', 'A', ScannerRowState.ready)],
          selectedId: 'a',
        ),
      );
      final client = SettingsRelayClient(link);
      await tester.pumpWidget(ScannersSettingsApp(client: client));
      await tester.pump();
      addTearDown(client.dispose);
      await tester.tap(find.byKey(const Key('saved-row-a')));
      await link.emit(_snapshot(session: 1, revision: 2));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('address-field')))
            .focusNode!
            .hasFocus,
        isFalse,
      );
    });

    testWidgets('does not focus address after the user typed during search', (
      tester,
    ) async {
      final link = _Link(_snapshot(discoveryState: DiscoveryState.searching));
      final client = SettingsRelayClient(link);
      await tester.pumpWidget(ScannersSettingsApp(client: client));
      await tester.pump();
      addTearDown(client.dispose);
      await tester.enterText(
        find.byKey(const Key('address-field')),
        'scanner.local',
      );
      await tester.tap(find.text('SAVED SCANNERS'));
      FocusManager.instance.primaryFocus?.unfocus();
      await link.emit(_snapshot(session: 1, revision: 2));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('address-field')))
            .focusNode!
            .hasFocus,
        isFalse,
      );
    });
  });

  group('Trust sheet', () {
    Future<({SettingsRelayClient client, _Link link})> pumpWith(
      WidgetTester tester,
      SettingsSnapshot snapshot,
    ) async {
      final app = await _pump(tester, snapshot);
      addTearDown(app.client.dispose);
      return app;
    }

    testWidgets('shows the sheet of the snapshot and sends the decision', (
      tester,
    ) async {
      final app = await pumpWith(
        tester,
        _snapshot(
          scanners: [
            _row('a', '192.0.2.10', 'Office MFP', ScannerRowState.ready),
          ],
          trust: _trust(7),
        ),
      );
      expect(find.byKey(const Key('trust-sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('trust-approve')));
      await tester.pump();
      expect(app.link.commands.single.$1, 'trust');
      expect(app.link.commands.single.$2, {
        'id': 7,
        'approve': true,
        'session': 1,
      });
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
    });

    testWidgets('a late snapshot of an answered request does not reopen the '
        'sheet; the next request shows', (tester) async {
      final app = await pumpWith(tester, _snapshot(trust: _trust(7)));
      await tester.tap(find.byKey(const Key('trust-cancel')));
      await tester.pump();
      expect(app.link.commands.single.$2['approve'], isFalse);
      await app.link.emit(_snapshot(revision: 2, trust: _trust(7)));
      await tester.pump();
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
      await app.link.emit(_snapshot(revision: 3, trust: _trust(8)));
      await tester.pump();
      expect(find.byKey(const Key('trust-sheet')), findsOneWidget);
    });

    testWidgets('Return and Escape take the safe action on a changed '
        'certificate', (tester) async {
      final app = await pumpWith(
        tester,
        _snapshot(trust: _trust(3, kind: TrustKind.changed)),
      );
      expect(find.byKey(const Key('trust-stored')), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(app.link.commands.single.$2['approve'], isFalse);
      await app.link.emit(
        _snapshot(revision: 2, trust: _trust(4, kind: TrustKind.changed)),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(app.link.commands, hasLength(2));
      expect(app.link.commands.last.$2, {
        'id': 4,
        'approve': false,
        'session': 1,
      });
    });

    testWidgets('a snapshot without the request removes the sheet', (
      tester,
    ) async {
      final app = await pumpWith(tester, _snapshot(trust: _trust(7)));
      await app.link.emit(_snapshot(revision: 2));
      await tester.pump();
      expect(find.byKey(const Key('trust-sheet')), findsNothing);
      expect(app.link.commands, isEmpty);
    });
  });

  group('Add by Address request', () {
    bool focused(WidgetTester tester) => tester
        .widget<TextField>(find.byKey(const Key('address-field')))
        .focusNode!
        .hasFocus;

    testWidgets('focuses the address field once per request', (tester) async {
      final link = _Link(
        _snapshot(
          scanners: [_row('a', '192.0.2.10', 'A', ScannerRowState.ready)],
          selectedId: 'a',
          addAddressRequest: 1,
        ),
      );
      final client = SettingsRelayClient(link);
      await tester.pumpWidget(ScannersSettingsApp(client: client));
      await tester.pump();
      await tester.pump();
      addTearDown(client.dispose);
      expect(focused(tester), isTrue);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      // A later snapshot with the same serial does not focus again.
      await link.emit(
        _snapshot(
          revision: 2,
          scanners: [_row('a', '192.0.2.10', 'A', ScannerRowState.ready)],
          addAddressRequest: 1,
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(focused(tester), isFalse);
      // A new serial focuses it again.
      await link.emit(_snapshot(revision: 3, addAddressRequest: 2));
      await tester.pump();
      await tester.pump();
      expect(focused(tester), isTrue);
    });
  });
}
