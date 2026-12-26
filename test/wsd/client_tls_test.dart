import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/wsd/wsd.dart';

import 'fake_scanner.dart';

const _fixtures = 'test/wsd/fixtures/tls';

SecurityContext _server(String name) => SecurityContext(withTrustedRoots: false)
  ..useCertificateChain('$_fixtures/$name.pem')
  ..usePrivateKey('$_fixtures/$name.key');

/// Stands in for platform trust: it trusts only the synthetic CA.
SecurityContext _platformTrust() => SecurityContext(withTrustedRoots: false)
  ..setTrustedCertificatesBytes(File('$_fixtures/ca.pem').readAsBytesSync());

/// SHA-256 of the DER bytes of a fixture certificate.
String _digest(String name) {
  final pem = File('$_fixtures/$name.pem').readAsStringSync();
  final body = pem
      .split('-----BEGIN CERTIFICATE-----')[1]
      .split('-----END CERTIFICATE-----')[0]
      .replaceAll(RegExp(r'\s'), '');
  return crypto.sha256.convert(base64.decode(body)).toString();
}

const _timeouts = WsdTimeouts(
  connect: Duration(seconds: 2),
  firstByte: Duration(milliseconds: 500),
  inactivity: Duration(milliseconds: 500),
  shortOperation: Duration(seconds: 5),
);

void main() {
  FakeScanner? server;
  FakeScanner scannerOf() => server!;
  final traces = <String>[];

  Future<void> serve(String cert) async {
    server = await FakeScanner.start(tls: _server(cert));
  }

  WsdClient client({String? pin, SecurityContext? context}) => WsdClient(
    scannerOf().endpoint,
    securityContext: context ?? _platformTrust(),
    pinnedDigest: pin,
    timeouts: _timeouts,
    busyRetryDelays: const [],
    trace: (e, [d]) => traces.add('$e ${d ?? ''}'),
  );

  setUp(traces.clear);
  tearDown(() async {
    await server?.close();
    server = null;
  });

  test('the CA-signed fixture is still valid', () {
    final result = Process.runSync('openssl', [
      'x509',
      '-checkend',
      '86400',
      '-noout',
      '-in',
      '$_fixtures/trusted.pem',
    ]);
    expect(
      result.exitCode,
      0,
      reason: 'trusted.pem expired: run $_fixtures/regenerate_trusted.sh',
    );
  });

  test('fixture digests are distinct', () {
    expect({_digest('selfsigned_a'), _digest('selfsigned_b')}.length, 2);
  });

  group('first use', () {
    test(
      'an untrusted certificate is rejected before any SOAP arrives',
      () async {
        await serve('selfsigned_a');
        final c = client();
        addTearDown(c.close);
        await expectLater(
          c.getScannerElements(),
          throwsA(
            isA<CertificateUntrusted>()
                .having(
                  (e) => e.observedDigest,
                  'digest',
                  _digest('selfsigned_a'),
                )
                .having((e) => e.host, 'host', '127.0.0.1')
                .having((e) => e.port, 'port', scannerOf().port),
          ),
        );
        expect(scannerOf().requests, isEmpty);
        expect(traces.join('\n'), isNot(contains(_digest('selfsigned_a'))));
      },
    );

    test(
      'the unpinned default context also rejects a self-signed certificate',
      () async {
        await serve('selfsigned_a');
        final c = WsdClient(scannerOf().endpoint, timeouts: _timeouts);
        addTearDown(c.close);
        await expectLater(
          c.getScannerElements(),
          throwsA(isA<CertificateUntrusted>()),
        );
        expect(scannerOf().requests, isEmpty);
      },
    );

    test('a platform-trusted certificate needs no challenge', () async {
      await serve('trusted');
      final c = client();
      addTearDown(c.close);
      final caps = await c.getScannerElements();
      expect(caps, isNotNull);
      expect(scannerOf().requests, isNotEmpty);
    });

    test(
      'a failed scan creation keeps the challenge, not UnknownJobOutcome',
      () async {
        await serve('selfsigned_a');
        final c = client();
        addTearDown(c.close);
        final tmp = Directory.systemTemp.createTempSync('tls_scan_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        await expectLater(
          c.scanPage(
            const ScanSettings(
              format: 'jfif',
              colorMode: 'Grayscale8',
              resolution: 100,
              width: 850,
              height: 1100,
            ),
            jobName: 'x',
            tempDir: tmp,
          ),
          throwsA(isA<CertificateUntrusted>()),
        );
        expect(scannerOf().requests, isEmpty);
      },
    );
  });

  group('pinned', () {
    test('a matching pin connects, whatever the platform trust says', () async {
      await serve('selfsigned_a');
      final c = client(pin: _digest('selfsigned_a'));
      addTearDown(c.close);
      expect(await c.getScannerElements(), isNotNull);
      expect(scannerOf().requests, isNotEmpty);
    });

    test('a changed certificate is rejected with both digests', () async {
      await serve('selfsigned_b');
      final c = client(pin: _digest('selfsigned_a'));
      addTearDown(c.close);
      await expectLater(
        c.getScannerElements(),
        throwsA(
          isA<CertificateChanged>()
              .having((e) => e.storedDigest, 'stored', _digest('selfsigned_a'))
              .having(
                (e) => e.observedDigest,
                'observed',
                _digest('selfsigned_b'),
              ),
        ),
      );
      expect(scannerOf().requests, isEmpty);
    });

    test('an approved retry meets a third certificate', () async {
      // First use meets A, the owner approves A, the peer now presents C.
      await serve('selfsigned_a');
      final first = client();
      Object? challenge;
      try {
        await first.getScannerElements();
      } on CertificateChallenge catch (e) {
        challenge = e;
      }
      first.close();
      await scannerOf().close();
      expect(challenge, isA<CertificateUntrusted>());
      final approved = (challenge! as CertificateUntrusted).observedDigest;

      await serve('trusted');
      final retry = client(pin: approved);
      addTearDown(retry.close);
      await expectLater(
        retry.getScannerElements(),
        throwsA(
          isA<CertificateChanged>()
              .having((e) => e.storedDigest, 'stored', approved)
              .having((e) => e.observedDigest, 'observed', _digest('trusted')),
        ),
      );
      expect(scannerOf().requests, isEmpty);
    });

    test(
      'a platform-trusted replacement under a stale pin is rejected',
      () async {
        await serve('trusted');
        final c = client(pin: _digest('selfsigned_a'));
        addTearDown(c.close);
        await expectLater(
          c.getScannerElements(),
          throwsA(isA<CertificateChanged>()),
        );
        expect(scannerOf().requests, isEmpty);
      },
    );

    test('a pin applies to the endpoint host name', () async {
      await serve('selfsigned_a');
      final other = WsdClient(
        scannerOf().endpoint.replace(host: 'localhost'),
        pinnedDigest: _digest('selfsigned_a'),
        timeouts: _timeouts,
      );
      addTearDown(other.close);
      expect(await other.getScannerElements(), isNotNull);
    });

    test('an invalid pin is rejected', () {
      for (final bad in ['', 'ab', _digest('selfsigned_a').toUpperCase()]) {
        expect(
          () => WsdClient(
            Uri.parse('https://127.0.0.1:1/scanner'),
            pinnedDigest: bad,
          ),
          throwsArgumentError,
          reason: bad,
        );
      }
    });
  });

  group('certificate chain', () {
    // The scanner sends [leaf, intermediate]. The digest that the client
    // observes and pins must be the leaf digest, not the digest of a CA.
    Future<void> serveChain() async {
      server = await FakeScanner.start(
        tls: SecurityContext(withTrustedRoots: false)
          ..useCertificateChain('$_fixtures/chain_leaf.pem')
          ..usePrivateKey('$_fixtures/chain_leaf.key'),
      );
    }

    test('the observed digest is the leaf digest', () async {
      await serveChain();
      final c = client();
      addTearDown(c.close);
      await expectLater(
        c.getScannerElements(),
        throwsA(
          isA<CertificateUntrusted>().having(
            (e) => e.observedDigest,
            'digest',
            _digest('chain_leaf_only'),
          ),
        ),
      );
      expect(scannerOf().requests, isEmpty);
    });

    test('a pin on the leaf digest connects through the chain', () async {
      await serveChain();
      final c = client(pin: _digest('chain_leaf_only'));
      addTearDown(c.close);
      expect(await c.getScannerElements(), isNotNull);
    });
  });

  group('redirects', () {
    test(
      'a redirect from HTTPS to HTTP is an error and is not followed',
      () async {
        final plain = await FakeScanner.start();
        addTearDown(plain.close);
        await serve('selfsigned_a');
        scannerOf().redirects['GetScannerElements'] = plain.endpoint;
        final c = client(pin: _digest('selfsigned_a'));
        addTearDown(c.close);
        await expectLater(
          c.getScannerElements(),
          throwsA(isA<WsdProtocolException>()),
        );
        expect(plain.requests, isEmpty);
      },
    );

    test('CancelJob does not follow a redirect from HTTPS to HTTP', () async {
      final plain = await FakeScanner.start();
      addTearDown(plain.close);
      await serve('selfsigned_a');
      scannerOf().redirects['CancelJob'] = plain.endpoint;
      scannerOf().stallAt = 1000;
      final c = client(pin: _digest('selfsigned_a'));
      addTearDown(c.close);
      final tmp = Directory.systemTemp.createTempSync('tls_cancel_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final scan = c.scanPage(
        const ScanSettings(
          format: 'jfif',
          colorMode: 'Grayscale8',
          resolution: 100,
          width: 850,
          height: 1100,
        ),
        jobName: 'x',
        tempDir: tmp,
      );
      final outcome = expectLater(scan, throwsA(isA<ScanCancelled>()));
      await scannerOf().stalled.future;
      await c.cancel();
      await outcome;
      expect(plain.requests, isEmpty);
      expect(traces.join('\n'), contains('status=303'));
    });
  });

  group('failures without a certificate', () {
    test('a closed port stays a transport failure', () async {
      await serve('selfsigned_a');
      final endpoint = scannerOf().endpoint;
      await scannerOf().close();
      final c = WsdClient(
        endpoint,
        securityContext: _platformTrust(),
        timeouts: _timeouts,
      );
      addTearDown(c.close);
      await expectLater(
        c.getScannerElements(),
        throwsA(isA<ScanTransportFailure>()),
      );
    });

    test('a cancel during the handshake wins over the challenge', () async {
      await serve('selfsigned_a');
      final c = client();
      addTearDown(c.close);
      final call = c.getScannerElements();
      final result = expectLater(call, throwsA(isA<ScanFailure>()));
      await c.cancel();
      await result;
    });

    test(
      'a cancelled request does not leak its challenge into the next one',
      () async {
        await serve('selfsigned_a');
        final c = client();
        addTearDown(c.close);
        final first = c.getScannerElements();
        final firstResult = expectLater(first, throwsA(isA<ScanFailure>()));
        await c.cancel();
        await firstResult;
        // Same client, new request: it reports its own certificate.
        await expectLater(
          c.getScannerElements(),
          throwsA(
            isA<CertificateUntrusted>().having(
              (e) => e.observedDigest,
              'digest',
              _digest('selfsigned_a'),
            ),
          ),
        );
      },
    );

    test('overlapping requests each report their own challenge', () async {
      await serve('selfsigned_a');
      final c = client();
      addTearDown(c.close);
      final results = await Future.wait([
        for (var i = 0; i < 3; i++)
          c.getScannerElements().then<Object>(
            (_) => 'ok',
            onError: (Object e) => e,
          ),
      ]);
      expect(results, everyElement(isA<CertificateUntrusted>()));
    });

    test('a slow pinned peer times out', () async {
      await serve('selfsigned_a');
      scannerOf().responseDelay = const Duration(seconds: 2);
      final c = client(pin: _digest('selfsigned_a'));
      addTearDown(c.close);
      await expectLater(c.getScannerElements(), throwsA(isA<ScanTimeout>()));
    });

    test('plain HTTP is unchanged', () async {
      final http = await FakeScanner.start();
      addTearDown(http.close);
      final c = WsdClient(
        http.endpoint,
        pinnedDigest: _digest('selfsigned_a'),
        timeouts: _timeouts,
      );
      addTearDown(c.close);
      expect(await c.getScannerElements(), isNotNull);
    });
  });

  group('formatCertificateDigest', () {
    test('uses uppercase colon-separated bytes', () {
      expect(
        formatCertificateDigest('00ff1a' * 10 + 'abcd'),
        startsWith('00:FF:1A:00:FF:1A'),
      );
      expect(formatCertificateDigest('a' * 64).split(':'), hasLength(32));
    });
  });
}
