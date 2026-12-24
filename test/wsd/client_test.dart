import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/wsd/wsd.dart';
import 'package:xml/xml.dart';

import 'fake_scanner.dart';

void main() {
  group('scannerEndpoint', () {
    test('bare IPv4 host uses port 3911 and /scanner', () {
      expect(
        scannerEndpoint('192.0.2.10').toString(),
        'http://192.0.2.10:3911/scanner',
      );
    });
    test('bare IPv6 host is bracketed', () {
      expect(
        scannerEndpoint('2001:db8::10').toString(),
        'http://[2001:db8::10]:3911/scanner',
      );
    });
    test('host:port keeps the port', () {
      expect(
        scannerEndpoint('192.0.2.10:8080').toString(),
        'http://192.0.2.10:8080/scanner',
      );
      expect(
        scannerEndpoint('printer.example.invalid:8080').toString(),
        'http://printer.example.invalid:8080/scanner',
      );
    });
    test('bracketed IPv6 with and without a port', () {
      expect(
        scannerEndpoint('[2001:db8::10]').toString(),
        'http://[2001:db8::10]:3911/scanner',
      );
      expect(
        scannerEndpoint('[2001:db8::10]:8080').toString(),
        'http://[2001:db8::10]:8080/scanner',
      );
    });
    test(
      'IPv6 zone id is escaped as %25 (dart:io decodes it when connecting)',
      () {
        for (final input in ['2001:db8::10%en0', '[2001:db8::10%en0]']) {
          final uri = scannerEndpoint(input);
          expect(uri.toString(), 'http://[2001:db8::10%25en0]:3911/scanner');
          expect(uri.host, '2001:db8::10%25en0');
        }
        expect(
          scannerEndpoint('http://[2001:db8::10%en0]:8080/wsd').host,
          '2001:db8::10%25en0',
        );
      },
    );
    test('a zone id is escaped once, raw or already escaped', () {
      for (final input in [
        'fe80::1%en0',
        'fe80::1%25en0',
        '[fe80::1%en0]',
        '[fe80::1%25en0]:3911',
        'http://[fe80::1%en0]:3911/scanner',
        'http://[fe80::1%25en0]:3911/scanner',
      ]) {
        final uri = scannerEndpoint(input);
        expect(uri.host, 'fe80::1%25en0', reason: input);
        expect(uri.port, 3911, reason: input);
        expect(uri.toString(), 'http://[fe80::1%25en0]:3911/scanner');
      }
    });
    test('loopback addresses', () {
      expect(scannerEndpoint('::1').toString(), 'http://[::1]:3911/scanner');
      expect(
        scannerEndpoint('127.0.0.1:9').toString(),
        'http://127.0.0.1:9/scanner',
      );
    });
    test('invalid input throws FormatException', () {
      for (final bad in [
        '',
        '  ',
        ':3911',
        'host:0',
        'host:70000',
        'http://host:70000/x',
        'https://host:70000',
        'http://host:0/x',
        'http://[2001:db8::10]:70000/x',
        '[2001:db8::10]:70000',
        'printer?x',
        'printer/x',
        'printer#x',
        'printer@x',
        'printer?x:80',
        'printer\\x',
        'fe80::1%',
        'fe80::1%en 0',
        'fe80::1%en0/x',
        'printer%en0',
        'host:abc',
        '[2001:db8::10',
        '[2001:db8::10]x',
        'ftp://192.0.2.10/scanner',
        'a b',
      ]) {
        expect(() => scannerEndpoint(bad), throwsFormatException, reason: bad);
      }
    });
    test('host is lowercase and loses one trailing dot', () {
      expect(
        scannerEndpoint('Printer.Example.Invalid.').toString(),
        'http://printer.example.invalid:3911/scanner',
      );
      expect(
        scannerEndpoint('HTTPS://Printer.Example.Invalid.:8443/x').toString(),
        'https://printer.example.invalid:8443/x',
      );
      expect(
        scannerEndpoint('printer.example.invalid..').host,
        'printer.example.invalid.',
      );
    });
    test('user information and fragments are rejected', () {
      for (final bad in [
        'http://user@192.0.2.10/scanner',
        'http://user:pw@192.0.2.10/scanner',
        'http://192.0.2.10/scanner#frag',
        'http://./scanner',
      ]) {
        expect(() => scannerEndpoint(bad), throwsFormatException, reason: bad);
      }
    });
    test('explicit URL overrides port and path', () {
      expect(
        scannerEndpoint('http://192.0.2.10:8080/wsd').toString(),
        'http://192.0.2.10:8080/wsd',
      );
    });
  });

  test('envelope has SOAP 1.2 and WS-Addressing headers', () {
    final text = buildEnvelope(
      to: 'http://192.0.2.10:3911/scanner',
      action: ScanAction.getScannerElements,
      messageId: 'urn:uuid:00000000-0000-4000-8000-000000000000',
      body: (b) => b.element('sca:GetScannerElementsRequest'),
    );
    final header = XmlDocument.parse(
      text,
    ).rootElement.findElements('Header', namespace: Ns.soap).single;
    String h(String name) =>
        header.findElements(name, namespace: Ns.wsa).single.innerText;
    expect(h('To'), 'http://192.0.2.10:3911/scanner');
    expect(h('Action'), ScanAction.getScannerElements);
    expect(h('MessageID'), startsWith('urn:uuid:'));
    expect(h('ReplyTo'), Ns.wsaAnonymous);
  });

  test('newMessageId is a version 4 urn:uuid', () {
    expect(
      newMessageId(),
      matches(
        RegExp(
          r'^urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-'
          r'[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
  });

  test('capabilities parse and defaults pick jfif, Gray, 150 DPI', () {
    final caps = ScannerCapabilities.parse(parseBody(envelope(capabilities)));
    expect(caps.formats, ['dib', 'jfif']);
    expect(caps.resolutions, [75, 150, 300]);
    expect((caps.maxWidth, caps.maxHeight), (8500, 11000));
    final s = ScanSettings.defaults(caps);
    expect(s.format, 'jfif');
    expect(s.colorMode, 'Grayscale8');
    expect(s.resolution, 150);
  });

  test('capabilities carry the trimmed scanner name, or null', () {
    final caps = ScannerCapabilities.parse(parseBody(envelope(capabilities)));
    expect(caps.name, 'Fake Scanner');
    final padded = capabilities.replaceFirst(
      '>Fake Scanner<',
      '>\n  Fake Scanner  \n<',
    );
    expect(
      ScannerCapabilities.parse(parseBody(envelope(padded))).name,
      'Fake Scanner',
    );
    final empty = capabilities.replaceFirst('>Fake Scanner<', '>  <');
    expect(ScannerCapabilities.parse(parseBody(envelope(empty))).name, isNull);
    final absent = capabilities.replaceFirst(
      RegExp(r'<sca:ScannerName>.*</sca:ScannerName>'),
      '',
    );
    expect(ScannerCapabilities.parse(parseBody(envelope(absent))).name, isNull);
  });

  test('expectedImageBytes is bytesPerLine x numberOfLines when positive', () {
    const base = ScanJob(jobId: '1', jobToken: 't');
    expect(base.expectedImageBytes, isNull);
    expect(
      const ScanJob(
        jobId: '1',
        jobToken: 't',
        bytesPerLine: 10,
        numberOfLines: 20,
      ).expectedImageBytes,
      200,
    );
    expect(
      const ScanJob(
        jobId: '1',
        jobToken: 't',
        bytesPerLine: 10,
      ).expectedImageBytes,
      isNull,
    );
    expect(
      const ScanJob(
        jobId: '1',
        jobToken: 't',
        bytesPerLine: 0,
        numberOfLines: 20,
      ).expectedImageBytes,
      isNull,
    );
  });

  test('SOAP fault maps to WsdFault with subcode', () {
    expect(
      () => parseBody(envelope(fault('ServerErrorNotAcceptingJobs'))),
      throwsA(
        isA<WsdFault>().having(
          (f) => f.subcode,
          'subcode',
          'sca:ServerErrorNotAcceptingJobs',
        ),
      ),
    );
  });

  group('against the fake scanner', () {
    late FakeScanner fake;
    late Directory tmp;
    setUp(() async {
      fake = await FakeScanner.start();
      tmp = Directory.systemTemp.createTempSync('wsd_test');
    });
    tearDown(() async {
      await fake.close();
      tmp.deleteSync(recursive: true);
    });

    test('scanOnePage returns the image and final parameters', () async {
      final client = WsdClient(fake.endpoint);
      final page = await scanOnePage(client, tempDir: tmp);
      client.close();
      expect(page.bytes, fake.jpeg);
      expect(page.file!.existsSync(), isTrue);
      expect(tmp.listSync(), hasLength(1));
      expect(page.job.jobId, '7');
      expect(page.job.pixelsPerLine, 850);
      expect((page.dpiX, page.dpiY), (100, 100));
      final create = fake.requests[1];
      expect(create, contains('<sca:ImagesToTransfer>1<'));
      expect(create, contains('<sca:InputSource>Platen<'));
      expect(create, contains('<sca:Format>jfif<'));
      expect(create, isNot(contains('MustHonor')));
      _inOrder(create, [
        'sca:Format',
        'sca:ImagesToTransfer',
        'sca:InputSize',
        'sca:InputSource',
        'sca:MediaSides',
      ]);
      _inOrder(create, [
        'sca:ColorProcessing',
        'sca:Resolution',
        'sca:ScanRegion',
      ]);
      _inOrder(fake.requests[2], [
        'sca:DocumentDescription',
        'sca:JobId',
        'sca:JobToken',
      ]);
      expect(fake.requests[2], contains('<sca:JobToken>token-7<'));
    });

    test('the trace records the image envelope and MIME headers', () async {
      final events = <String, String?>{};
      final client = WsdClient(
        fake.endpoint,
        trace: (event, [detail]) => events[event] = detail,
      );
      await scanOnePage(client, tempDir: tmp);
      client.close();
      expect(
        events['response RetrieveImage envelope'],
        contains('xop:Include'),
      );
      expect(events['mime part'], contains('content-id'));
    });

    test('a fault on an HTTP error response is reported', () async {
      fake.createFaultSubcode = 'ClientErrorInvalidArgs';
      final client = WsdClient(fake.endpoint);
      await expectLater(
        scanOnePage(client, tempDir: tmp),
        throwsA(
          isA<InvalidScanArguments>().having(
            (f) => (f.cause as WsdFault).httpStatus,
            'status',
            400,
          ),
        ),
      );
      client.close();
    });
  });
}

/// Checks that each element in [tags] occurs in [xml], in the given order.
void _inOrder(String xml, List<String> tags) {
  final at = [for (final t in tags) xml.indexOf('<$t')];
  expect(at, everyElement(isNonNegative), reason: '$tags');
  expect(at, orderedEquals([...at]..sort()), reason: '$tags');
}
