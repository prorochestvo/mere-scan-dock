import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/scanner_controller.dart';
import 'package:merescan/wsd/wsd.dart';

import '../wsd/fake_scanner.dart';
import 'support.dart';

final _digestA = List.filled(64, 'a').join();
final _digestB = List.filled(64, 'b').join();

class _ChallengeClient extends WsdClient {
  _ChallengeClient(super.endpoint, this.pin) : super(busyRetryDelays: const []);
  final String? pin;

  @override
  Future<ScannerCapabilities> getScannerElements() {
    if (pin != _digestA) {
      throw CertificateUntrusted(
        host: endpoint.host,
        port: endpoint.port,
        observedDigest: _digestA,
      );
    }
    return super.getScannerElements();
  }
}

class _GatedPinClient extends _ChallengeClient {
  _GatedPinClient(
    super.endpoint,
    super.pin,
    this.started,
    this.release,
    this.completed,
  );
  final Completer<void> started;
  final Completer<void> release;
  final Completer<void> completed;

  @override
  Future<ScannerCapabilities> getScannerElements() async {
    if (pin == _digestA && !release.isCompleted) {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    final caps = await super.getScannerElements();
    if (pin == _digestA && !completed.isCompleted) completed.complete();
    return caps;
  }
}

class _PendingCapabilitiesClient extends WsdClient {
  _PendingCapabilitiesClient(super.endpoint, this.started, this.release)
    : super(busyRetryDelays: const []);
  final Completer<void> started;
  final Completer<void> release;

  @override
  Future<ScannerCapabilities> getScannerElements() async {
    started.complete();
    await release.future;
    return super.getScannerElements();
  }
}

class _ScanChallengeClient extends WsdClient {
  _ScanChallengeClient(super.endpoint, this.failScan)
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
        observedDigest: _digestB,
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

/// Accepts only the pin [accept]. Otherwise it reports the certificate that
/// [observed] returns for the given pin.
class _PinClient extends WsdClient {
  _PinClient(super.endpoint, this.pin, this.accept, this.observed)
    : super(busyRetryDelays: const []);
  final String? pin;
  final String accept;
  final String Function(String? pin) observed;

  @override
  Future<ScannerCapabilities> getScannerElements() {
    if (pin != accept) {
      final seen = observed(pin);
      throw pin == null
          ? CertificateUntrusted(
              host: endpoint.host,
              port: endpoint.port,
              observedDigest: seen,
            )
          : CertificateChanged(
              host: endpoint.host,
              port: endpoint.port,
              observedDigest: seen,
              storedDigest: pin!,
            );
    }
    return super.getScannerElements();
  }
}

void main() {
  late FakeScanner fake;
  late Directory root;

  setUp(() async {
    fake = await FakeScanner.start();
    root = await Directory.systemTemp.createTemp('trust-test-');
  });

  tearDown(() async {
    await fake.close();
    root.deleteSync(recursive: true);
  });

  String address() => '127.0.0.1:${fake.endpoint.port}';

  group('TrustRequest', () {
    test(
      'routes owner, cancels only that owner, and exposes FIFO head',
      () async {
        final h = SessionHarness(root);
        addTearDown(h.session.dispose);
        await h.controller.start();
        final firstOwner = Object();
        final secondOwner = Object();
        final scanner = await h.controller.add(address());
        final first = h.controller.requestTrust(
          scanner,
          CertificateUntrusted(
            host: '127.0.0.1',
            port: fake.endpoint.port,
            observedDigest: _digestA,
          ),
          owner: firstOwner,
        );
        final second = h.controller.requestTrust(
          scanner,
          CertificateUntrusted(
            host: '127.0.0.1',
            port: fake.endpoint.port,
            observedDigest: _digestB,
          ),
          owner: secondOwner,
        );
        expect(h.controller.trustRequest, same(first));
        h.controller.cancelTrustRequests(firstOwner);
        expect(await first.decision, isNull);
        expect(h.controller.trustRequest, same(second));
        second.approve();
        expect(await second.decision, _digestB);
        expect(h.controller.trustRequest, isNull);
      },
    );
  });

  group('ScanSession trust', () {
    test('a pin commit queued behind selection is stale', () async {
      final storage = BlockableStorage();
      final retryStarted = Completer<void>();
      final releaseRetry = Completer<void>();
      final retryCompleted = Completer<void>();
      final bStarted = Completer<void>();
      final releaseB = Completer<void>();
      final prompt = Completer<TrustRequest>();
      final h = SessionHarness(
        root,
        storage: storage,
        clientFactory: (e, t, {pin}) => e.port == fake.endpoint.port
            ? _GatedPinClient(
                e,
                pin,
                retryStarted,
                releaseRetry,
                retryCompleted,
              )
            : _PendingCapabilitiesClient(e, bStarted, releaseB),
      );
      addTearDown(h.session.dispose);
      h.controller.addListener(() {
        final request = h.controller.trustRequest;
        if (request != null && !prompt.isCompleted) prompt.complete(request);
      });
      final connecting = h.connect(address());
      final request = await prompt.future;
      final other = await h.controller.add('192.0.2.20:3911');
      request.approve();
      await retryStarted.future;
      storage.blockNextWrite();
      final selection = h.controller.select(other.id);
      await storage.writeStarted;
      releaseRetry.complete();
      await retryCompleted.future;
      for (var i = 0; i < 8; i++) {
        await Future<void>.value();
      }
      expect(h.controller.selected?.id, isNot(other.id));
      expect(h.session.phase, SessionPhase.connecting);
      storage.releaseWrite();
      await selection;
      await bStarted.future;
      await connecting;
      expect(h.session.phase, SessionPhase.connecting);
      expect(h.session.capabilities, isNull);
      expect(h.controller.scanners.first.trustedCertificateSha256, isNull);
      releaseB.complete();
    });

    test('approval commits the pin before ready', () async {
      final prompt = Completer<TrustRequest>();
      final h = SessionHarness(
        root,
        clientFactory: (e, t, {pin}) => _ChallengeClient(e, pin),
      );
      addTearDown(h.session.dispose);
      h.controller.addListener(() {
        final request = h.controller.trustRequest;
        if (request != null && !prompt.isCompleted) prompt.complete(request);
      });
      var pinAtReady = '';
      h.session.addListener(() {
        if (h.session.phase == SessionPhase.ready) {
          pinAtReady = h.controller.selected!.trustedCertificateSha256 ?? '';
        }
      });
      final connecting = h.connect(address());
      final request = await prompt.future;
      request.approve();
      await connecting;
      expect(pinAtReady, _digestA);
      expect(h.session.phase, SessionPhase.ready);
    });

    test(
      'decline leaves the scanner not reachable and stores no pin',
      () async {
        final prompt = Completer<TrustRequest>();
        final h = SessionHarness(
          root,
          clientFactory: (e, t, {pin}) => _ChallengeClient(e, pin),
        );
        addTearDown(h.session.dispose);
        h.controller.addListener(() {
          final request = h.controller.trustRequest;
          if (request != null && !prompt.isCompleted) prompt.complete(request);
        });
        final connecting = h.connect(address());
        (await prompt.future).decline();
        await connecting;
        expect(h.session.phase, SessionPhase.disconnected);
        expect(h.session.status, contains('not trusted'));
        expect(h.controller.selected!.trustedCertificateSha256, isNull);
      },
    );

    test(
      'scan certificate failure keeps pages and disconnects until connect',
      () async {
        var failScan = false;
        final h = SessionHarness(
          root,
          clientFactory: (e, t, {pin}) =>
              _ScanChallengeClient(e, () => failScan),
        );
        addTearDown(h.session.dispose);
        await h.connect(address());
        await h.session.scanNextPage();
        expect(h.session.pageCount, 1);
        await h.session.preview();
        expect(h.session.previewPage, isNotNull);
        failScan = true;
        await h.session.scanNextPage();
        expect(h.session.phase, SessionPhase.disconnected);
        expect(h.session.pageCount, 1);
        expect(h.session.statusIsError, isTrue);
        expect(h.session.capabilities, isNull);
        expect(h.session.previewPage, isNull);
        await h.session.exportPdf();
        expect(h.captured.bytes, isNotNull);
        h.session.newDocument();
        expect(h.session.pageCount, 0);
        failScan = false;
        await h.session.connect();
        expect(h.session.phase, SessionPhase.ready, reason: h.session.status);
      },
    );
  });

  group('ScanSession trust decisions', () {
    final digestC = List.filled(64, 'c').join();

    Future<TrustRequest> nextRequest(SessionHarness h) {
      final prompt = Completer<TrustRequest>();
      void listen() {
        final request = h.controller.trustRequest;
        if (request != null && !prompt.isCompleted) prompt.complete(request);
      }

      h.controller.addListener(listen);
      return prompt.future;
    }

    /// A harness whose saved scanner already has [stored] as its pin. The
    /// session connects when the controller starts.
    SessionHarness pinned(String stored, ClientFactory factory) {
      final storage = MemoryStorage(
        jsonEncode({
          'version': 1,
          'selectedScannerId': 's1',
          'scanners': [
            {
              'id': 's1',
              'address': address(),
              'trustedCertificateSha256': stored,
            },
          ],
        }),
      );
      final h = SessionHarness(root, storage: storage, clientFactory: factory);
      addTearDown(h.session.dispose);
      return h;
    }

    test('a changed certificate shows both digests and approval replaces '
        'the pin', () async {
      final h = pinned(
        _digestA,
        (e, t, {pin}) => _PinClient(e, pin, _digestB, (_) => _digestB),
      );
      final prompt = nextRequest(h);
      await h.controller.start();
      final connecting = h.session.connect();
      final request = await prompt;
      expect(request.kind, TrustKind.changed);
      expect(request.storedDigest, _digestA);
      expect(request.observedDigest, _digestB);
      request.approve();
      await connecting;
      expect(h.session.phase, SessionPhase.ready);
      expect(h.controller.scanners.single.trustedCertificateSha256, _digestB);
    });

    test('refusing a changed certificate keeps the old pin', () async {
      final h = pinned(
        _digestA,
        (e, t, {pin}) => _PinClient(e, pin, _digestB, (_) => _digestB),
      );
      final prompt = nextRequest(h);
      await h.controller.start();
      final connecting = h.session.connect();
      (await prompt).decline();
      await connecting;
      expect(h.session.phase, SessionPhase.disconnected);
      expect(h.session.status, contains('saved certificate is kept'));
      expect(h.controller.scanners.single.trustedCertificateSha256, _digestA);
      expect(
        h.controller.rowState(h.controller.scanners.single.id),
        ScannerRowState.notReachable,
      );
    });

    test('a different fingerprint on retry needs a new decision', () async {
      final h = SessionHarness(
        root,
        clientFactory: (e, t, {pin}) =>
            _PinClient(e, pin, digestC, (p) => p == null ? _digestA : _digestB),
      );
      addTearDown(h.session.dispose);
      final seen = <TrustRequest>[];
      h.controller.addListener(() {
        final request = h.controller.trustRequest;
        if (request != null && !seen.contains(request)) {
          seen.add(request);
          if (seen.length == 1) {
            request.approve();
          } else {
            // Nothing is saved before the second decision.
            expect(h.controller.selected!.trustedCertificateSha256, isNull);
            request.decline();
          }
        }
      });
      await h.connect(address());
      expect(seen.map((r) => r.observedDigest), [_digestA, _digestB]);
      expect(seen.last.kind, TrustKind.firstUse);
      expect(h.session.phase, SessionPhase.disconnected);
      expect(h.controller.selected!.trustedCertificateSha256, isNull);
    });

    test('a failed pin write leaves the session not ready', () async {
      final h = SessionHarness(
        root,
        clientFactory: (e, t, {pin}) =>
            _PinClient(e, pin, _digestA, (_) => _digestA),
      );
      addTearDown(h.session.dispose);
      final prompt = nextRequest(h);
      final connecting = h.connect(address());
      final request = await prompt;
      h.storage.failWrite = true;
      request.approve();
      await connecting;
      expect(h.session.phase, SessionPhase.disconnected);
      expect(h.session.statusIsError, isTrue);
      expect(h.controller.selected!.trustedCertificateSha256, isNull);
    });

    test('a request for a removed scanner is declined and no pin is '
        'written', () async {
      final h = SessionHarness(root);
      addTearDown(h.session.dispose);
      await h.controller.start();
      await h.controller.add(address());
      final other = await h.controller.add('127.0.0.1:1');
      final request = h.controller.requestTrust(
        other,
        CertificateUntrusted(
          host: '127.0.0.1',
          port: 1,
          observedDigest: _digestA,
        ),
      );
      await h.controller.remove(other.id);
      expect(await request.decision, isNull);
      final writes = h.storage.writes;
      expect(
        await h.controller.commitPin(other.id, other.endpoint, _digestA),
        isFalse,
      );
      expect(h.storage.writes, writes);
    });

    test('a decision after the selection changed is ignored', () async {
      final h = SessionHarness(
        root,
        clientFactory: (e, t, {pin}) =>
            _PinClient(e, pin, _digestA, (_) => _digestA),
      );
      addTearDown(h.session.dispose);
      final prompt = nextRequest(h);
      final connecting = h.connect(address());
      final request = await prompt;
      final id = h.controller.selected!.id;
      h.session.dispose();
      request.approve();
      await connecting;
      expect(h.controller.scanners.single.trustedCertificateSha256, isNull);
      expect(h.controller.selected!.id, id);
    });

    test('the session and the row checks receive the saved pin', () async {
      final session = <String?>[];
      final rows = <String?>[];
      final storage = MemoryStorage(
        jsonEncode({
          'version': 1,
          'selectedScannerId': 's1',
          'scanners': [
            {
              'id': 's1',
              'address': address(),
              'trustedCertificateSha256': _digestA,
            },
            {
              'id': 's2',
              'address': '127.0.0.1:1',
              'trustedCertificateSha256': _digestB,
            },
          ],
        }),
      );
      final h = SessionHarness(
        root,
        storage: storage,
        clientFactory: (e, t, {pin}) {
          session.add(pin);
          return WsdClient(e, trace: t, busyRetryDelays: const []);
        },
        rowClientFactory: (e, t, {pin}) {
          rows.add(pin);
          return WsdClient(e, trace: t, busyRetryDelays: const []);
        },
      );
      addTearDown(h.session.dispose);
      await h.controller.start();
      await h.session.connect();
      expect(session.last, _digestA);
      h.controller.checkSavedScanners();
      expect(rows.last, _digestB);
    });
  });
}
