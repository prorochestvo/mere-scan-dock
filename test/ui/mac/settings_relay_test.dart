import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/mac/settings_relay.dart';
import 'package:merescan/ui/mac/settings_snapshot.dart';
import 'package:merescan/ui/scanner_controller.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/scanner_store.dart';
import 'package:merescan/wsd/wsd.dart';

import '../../wsd/fake_scanner.dart';
import '../support.dart';

class _GatedTrustClient extends WsdClient {
  _GatedTrustClient(super.endpoint, this.started, this.release)
    : super(busyRetryDelays: const []);
  final Completer<void> started;
  final Completer<void> release;

  @override
  Future<ScannerCapabilities> getScannerElements() async {
    if (!started.isCompleted) started.complete();
    await release.future;
    throw CertificateUntrusted(
      host: endpoint.host,
      port: endpoint.port,
      observedDigest: List.filled(64, 'a').join(),
    );
  }
}

/// Stands for the native host: it forwards calls between the two engines and
/// owns the window state.
class _Native {
  final main = _End();
  final settings = _End();
  bool windowOpen = false;
  final shown = <String>[];

  _Native() {
    main.route = (method, args) async {
      switch (method) {
        case 'show':
          shown.add(method);
          await open();
          return null;
        default:
          return settings.receive(method, args);
      }
    };
    settings.route = (method, args) => main.receive(method, args);
  }

  /// The menu action, or a `show` call.
  Future<void> open() async {
    if (windowOpen) return;
    windowOpen = true;
    await main.receive('opened', {});
  }

  Future<void> close() async {
    if (!windowOpen) return;
    windowOpen = false;
    await main.receive('closed', {});
    await settings.receive('closed', {});
  }
}

class _End implements RelayLink {
  RelayHandler? _handler;
  late Future<Object?> Function(String, Map<String, Object?>) route;

  @override
  set onCall(RelayHandler? handler) => _handler = handler;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? args]) =>
      route(method, args ?? {});

  /// A call that arrives at this end. The payload crosses as JSON.
  Future<Object?> receive(String method, Map<String, Object?> args) async {
    final handler = _handler;
    if (handler == null) throw MissingPluginException(method);
    final copy = Map<String, Object?>.from(
      jsonDecode(jsonEncode(args)) as Map<String, Object?>,
    );
    final result = await handler(method, copy);
    return result == null ? null : jsonDecode(jsonEncode(result));
  }
}

void main() {
  late FakeScanner fake;
  late Directory root;
  late SessionHarness h;
  late _Native native;
  late SettingsRelayHost host;
  late SettingsRelayClient client;

  setUp(() async {
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('relay-test-');
    h = SessionHarness(root);
    native = _Native();
    host = SettingsRelayHost(
      controller: h.controller,
      session: h.session,
      link: native.main,
    );
    client = SettingsRelayClient(native.settings);
    await h.controller.start();
  });

  tearDown(() async {
    client.dispose();
    host.dispose();
    h.session.dispose();
    await fake.close();
    root.deleteSync(recursive: true);
  });

  String address() => '127.0.0.1:${fake.endpoint.port}';

  Future<void> openWindow() async {
    await native.open();
    await client.start();
    await pumpEventQueue();
  }

  Future<RelayResult> command(String name, [Map<String, Object?>? args]) async {
    final result = await client.command(name, args);
    await pumpEventQueue();
    return result;
  }

  group('readiness', () {
    test('ready returns nothing while the window is closed', () async {
      await client.start();
      expect(client.snapshot, isNull);
      expect(host.isOpen, isFalse);
      expect((await client.command('searchAgain')).stale, isTrue);
    });

    test('opening pushes a snapshot, and ready returns the same one', () async {
      await h.controller.add(address());
      await native.open();
      await pumpEventQueue();
      expect(client.snapshot, isNull, reason: 'the engine is not listening');
      await client.start();
      final snapshot = client.snapshot!;
      expect(snapshot.session, 1);
      expect(snapshot.scanners.single.address, address());
      expect(snapshot.selectedId, snapshot.scanners.single.id);
      expect(h.controller.scannersRequested, isTrue);
    });

    test('a controller request for the window opens it once', () async {
      h.controller.requestScanners();
      await pumpEventQueue();
      expect(native.shown, hasLength(1));
      expect(native.windowOpen, isTrue);
      expect(host.isOpen, isTrue);
      expect(host.session, 1);
    });
  });

  group('Add by Address request', () {
    test(
      'opens the window and reaches the snapshot of the new session',
      () async {
        h.controller.requestAddAddress();
        await pumpEventQueue();
        expect(native.shown, hasLength(1));
        await client.start();
        expect(client.snapshot!.addAddressRequest, 1);
      },
    );

    test('an open window gets a newer snapshot with a new serial', () async {
      await openWindow();
      expect(client.snapshot!.addAddressRequest, isNull);
      final before = client.snapshot!;
      h.controller.requestAddAddress();
      await pumpEventQueue();
      expect(client.snapshot!.addAddressRequest, 1);
      expect(client.snapshot!.revision, greaterThan(before.revision));
      h.controller.requestAddAddress();
      await pumpEventQueue();
      expect(client.snapshot!.addAddressRequest, 2);
    });

    test(
      'closing clears the request, so a reopen does not repeat it',
      () async {
        h.controller.requestAddAddress();
        await pumpEventQueue();
        await client.start();
        expect(client.snapshot!.addAddressRequest, 1);
        await native.close();
        await pumpEventQueue();
        expect(h.controller.addAddressRequest, isNull);
        await openWindow();
        expect(client.snapshot!.addAddressRequest, isNull);
      },
    );
  });

  group('revision order', () {
    test('a change publishes a higher revision and no change publishes '
        'nothing', () async {
      await openWindow();
      final first = client.snapshot!;
      h.controller.requestScanners();
      await pumpEventQueue();
      expect(client.snapshot!.revision, first.revision);
      await h.controller.add(address());
      await pumpEventQueue();
      expect(client.snapshot!.revision, greaterThan(first.revision));
      expect(client.snapshot!.scanners, hasLength(1));
    });

    test('the client ignores an older snapshot', () async {
      await openWindow();
      await h.controller.add(address());
      await pumpEventQueue();
      final newest = client.snapshot!;
      final older = SettingsSnapshot.fromJson(
        (jsonDecode(jsonEncode(newest.toJson())) as Map<String, Object?>)
          ..['revision'] = newest.revision - 1
          ..['scanners'] = <Object?>[],
      );
      await native.settings.receive('snapshot', older.toJson());
      expect(client.snapshot!.revision, newest.revision);
      expect(client.snapshot!.scanners, hasLength(1));
    });

    test('isNewerThan orders by session, then revision', () {
      SettingsSnapshot at(int session, int revision) => SettingsSnapshot(
        session: session,
        revision: revision,
        scanners: const [],
        selectedId: null,
        lockReason: null,
        discoveryState: DiscoveryState.idle,
        discovered: const [],
        error: null,
        trust: null,
      );
      expect(at(1, 5).isNewerThan(at(1, 4)), isTrue);
      expect(at(1, 4).isNewerThan(at(1, 4)), isFalse);
      expect(at(2, 0).isNewerThan(at(1, 9)), isTrue);
      expect(at(1, 9).isNewerThan(at(2, 0)), isFalse);
      expect(at(1, 0).isNewerThan(null), isTrue);
    });
  });

  group('close and reopen', () {
    test('close stops the search, stops publishing, and refuses commands '
        'of the closed view', () async {
      await openWindow();
      final before = client.snapshot!;
      await native.close();
      await pumpEventQueue();
      expect(h.controller.scannersRequested, isFalse);
      expect(host.isOpen, isFalse);
      expect(client.closed, isTrue);
      await h.controller.add(address());
      await pumpEventQueue();
      expect(client.snapshot!.revision, before.revision);
      expect((await client.command('searchAgain')).stale, isTrue);
      final direct = await native.main.receive('command', {
        'command': 'add',
        'address': '127.0.0.1:1',
        'session': before.session,
      });
      expect(RelayResult.fromJson(direct).stale, isTrue);
      expect(h.controller.scanners, hasLength(1));
    });

    test(
      'close declines a trust request of the Settings window only',
      () async {
        await h.controller.start();
        final scanner = await h.controller.add(address());
        await openWindow();
        final owned = h.controller.requestTrust(
          scanner,
          CertificateUntrusted(
            host: '127.0.0.1',
            port: fake.endpoint.port,
            observedDigest: List.filled(64, 'a').join(),
          ),
          owner: host.owner,
        );
        final main = h.controller.requestTrust(
          scanner,
          CertificateUntrusted(
            host: '127.0.0.1',
            port: fake.endpoint.port,
            observedDigest: List.filled(64, 'b').join(),
          ),
        );
        await native.close();
        expect(await owned.decision, isNull);
        expect(h.controller.trustRequest, same(main));
        main.decline();
      },
    );

    test('reopen starts a newer session and ignores the old one', () async {
      await openWindow();
      final first = client.snapshot!;
      await native.close();
      await openWindow();
      final second = client.snapshot!;
      expect(second.session, greaterThan(first.session));
      expect(client.closed, isFalse);
      expect(h.controller.scannersRequested, isTrue);
      final stale = await native.main.receive('command', {
        'command': 'add',
        'address': '127.0.0.1:1',
        'session': first.session,
      });
      expect(RelayResult.fromJson(stale).stale, isTrue);
      expect(h.controller.scanners, isEmpty);
      expect((await command('add', {'address': address()})).ok, isTrue);
      expect(h.controller.scanners, hasLength(1));
    });

    test('a delayed snapshot of the closed session does not reopen the '
        'view', () async {
      await openWindow();
      final before = client.snapshot!;
      await native.close();
      final delayed = SettingsSnapshot.fromJson(
        (jsonDecode(jsonEncode(before.toJson())) as Map<String, Object?>)
          ..['revision'] = before.revision + 5,
      );
      await native.settings.receive('snapshot', delayed.toJson());
      expect(client.closed, isTrue);
      expect(client.snapshot!.revision, before.revision);
    });
  });

  group('commands', () {
    test(
      'add, select, rename, remove and search reach the controller',
      () async {
        await openWindow();
        expect((await command('add', {'address': address()})).ok, isTrue);
        expect((await command('add', {'address': '127.0.0.1:1'})).ok, isTrue);
        final ids = [for (final s in h.controller.scanners) s.id];
        await h.session.connect();
        expect((await command('select', {'id': ids.last})).ok, isTrue);
        expect(h.controller.selectedScannerId, ids.last);
        expect(
          (await command('rename', {'id': ids.last, 'name': 'Hall'})).ok,
          isTrue,
        );
        expect(client.snapshot!.scanners.last.name, 'Hall');
        expect((await command('searchAgain')).ok, isTrue);
        expect((await command('remove', {'id': ids.last})).ok, isTrue);
        expect(client.snapshot!.scanners, hasLength(1));
      },
    );

    test('a refused command returns the reason', () async {
      await openWindow();
      final bad = await command('add', {'address': 'not a host!'});
      expect(bad.ok, isFalse);
      expect(bad.error, isNotEmpty);
      expect((await command('nope')).ok, isFalse);
    });
  });

  group('trust decisions', () {
    test(
      'closing Settings releases a late certificate prompt to the main window',
      () async {
        final challengeStarted = Completer<void>();
        final releaseChallenge = Completer<void>();
        client.dispose();
        host.dispose();
        h.session.dispose();
        h = SessionHarness(
          root,
          clientFactory: (e, t, {pin}) => e.port == 3911
              ? _GatedTrustClient(e, challengeStarted, releaseChallenge)
              : WsdClient(e, trace: t, busyRetryDelays: const []),
        );
        native = _Native();
        host = SettingsRelayHost(
          controller: h.controller,
          session: h.session,
          link: native.main,
        );
        client = SettingsRelayClient(native.settings);
        await openWindow();
        await command('add', {'address': address()});
        await h.session.connect();
        await command('add', {'address': '192.0.2.20:3911'});
        final selected = h.controller.scanners.last.id;
        final selecting = command('select', {'id': selected});
        await challengeStarted.future;
        await native.close();
        releaseChallenge.complete();
        await selecting;
        await pumpEventQueue();
        expect(h.controller.trustRequest, isNotNull);
        expect(h.controller.trustRequest!.owner, isNull);
        expect(h.session.phase, SessionPhase.connecting);
      },
    );

    TrustRequest request(SavedScanner scanner, {Object? owner}) =>
        h.controller.requestTrust(
          scanner,
          CertificateUntrusted(
            host: '127.0.0.1',
            port: fake.endpoint.port,
            observedDigest: List.filled(64, 'c').join(),
          ),
          owner: owner,
        );

    test('a request of the Settings window shows in the snapshot and takes '
        'the decision', () async {
      final scanner = await h.controller.add(address());
      await openWindow();
      final r = request(scanner, owner: host.owner);
      await pumpEventQueue();
      final trust = client.snapshot!.trust!;
      expect(trust.kind, TrustKind.firstUse);
      expect(trust.observedDigest, r.observedDigest);
      final result = await command('trust', {'id': trust.id, 'approve': true});
      expect(result.ok, isTrue);
      expect(await r.decision, r.observedDigest);
      expect(client.snapshot!.trust, isNull);
    });

    test('a request of the main window stays out of the snapshot', () async {
      final scanner = await h.controller.add(address());
      await openWindow();
      final r = request(scanner);
      await pumpEventQueue();
      expect(client.snapshot!.trust, isNull);
      final result = await command('trust', {'id': 1, 'approve': true});
      expect(result.stale, isTrue);
      expect(h.controller.trustRequest, same(r));
      r.decline();
    });

    test('a decision for a replaced request is stale', () async {
      final scanner = await h.controller.add(address());
      await openWindow();
      final first = request(scanner, owner: host.owner);
      await pumpEventQueue();
      final oldId = client.snapshot!.trust!.id;
      first.decline();
      await pumpEventQueue();
      final second = request(scanner, owner: host.owner);
      await pumpEventQueue();
      expect(client.snapshot!.trust!.id, isNot(oldId));
      final stale = await command('trust', {'id': oldId, 'approve': true});
      expect(stale.stale, isTrue);
      expect(h.controller.trustRequest, same(second));
      second.decline();
    });
  });
}
