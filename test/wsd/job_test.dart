import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:merescandock/wsd/wsd.dart';

import 'fake_scanner.dart';

const _fast = WsdTimeouts(
  firstByte: Duration(milliseconds: 300),
  inactivity: Duration(milliseconds: 300),
  transfer: Duration(seconds: 10),
  shortOperation: Duration(seconds: 5),
  cancel: Duration(seconds: 2),
);

void main() {
  late FakeScanner fake;
  late Directory tmp;
  late ScanSettings settings;

  setUp(() async {
    fake = await FakeScanner.start();
    tmp = Directory.systemTemp.createTempSync('wsd_job');
    settings = const ScanSettings(
      format: 'jfif',
      colorMode: 'Grayscale8',
      resolution: 150,
      width: 8500,
      height: 11000,
    );
  });
  tearDown(() async {
    await fake.close();
    tmp.deleteSync(recursive: true);
  });

  WsdClient make({
    WsdTimeouts timeouts = const WsdTimeouts(),
    WsdTrace? trace,
    List<Duration> busy = const [Duration.zero, Duration.zero],
  }) => WsdClient(
    fake.endpoint,
    timeouts: timeouts,
    trace: trace,
    busyRetryDelays: busy,
  );

  Future<ScannedPage?> scan(WsdClient c) =>
      c.scanPage(settings, jobName: 'job-1', tempDir: tmp);

  String normalize(String xml) => xml
      .replaceAll(RegExp(r'urn:uuid:[0-9a-f-]+'), 'urn:uuid:ID')
      .replaceAll(RegExp(r'http://127\.0\.0\.1:\d+/scanner'), 'ENDPOINT');

  group('golden envelopes', () {
    test('GetScannerElements', () async {
      final c = make();
      await c.getScannerElements();
      c.close();
      expect(
        normalize(fake.requests.single),
        '<?xml version="1.0" encoding="utf-8"?>'
        '<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope" '
        'xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing" '
        'xmlns:sca="http://schemas.microsoft.com/windows/2006/08/wdp/scan">'
        '<soap:Header><wsa:To>ENDPOINT</wsa:To>'
        '<wsa:Action>http://schemas.microsoft.com/windows/2006/08/wdp/scan/'
        'GetScannerElements</wsa:Action>'
        '<wsa:MessageID>urn:uuid:ID</wsa:MessageID>'
        '<wsa:ReplyTo><wsa:Address>http://schemas.xmlsoap.org/ws/2004/08/'
        'addressing/role/anonymous</wsa:Address></wsa:ReplyTo></soap:Header>'
        '<soap:Body><sca:GetScannerElementsRequest><sca:RequestedElements>'
        '<sca:Name>sca:ScannerDescription</sca:Name>'
        '<sca:Name>sca:ScannerConfiguration</sca:Name>'
        '<sca:Name>sca:ScannerStatus</sca:Name>'
        '<sca:Name>sca:DefaultScanTicket</sca:Name>'
        '</sca:RequestedElements></sca:GetScannerElementsRequest>'
        '</soap:Body></soap:Envelope>',
      );
    });

    test('CreateScanJob', () async {
      final c = make();
      await c.createScanJob(settings, jobName: 'job-1');
      c.close();
      final body = normalize(fake.requests.single);
      expect(body, contains('<wsa:To>ENDPOINT</wsa:To>'));
      expect(
        body,
        contains(
          '<soap:Body><sca:CreateScanJobRequest><sca:ScanTicket>'
          '<sca:JobDescription><sca:JobName>job-1</sca:JobName>'
          '<sca:JobOriginatingUserName>Mere Scan Dock'
          '</sca:JobOriginatingUserName></sca:JobDescription>'
          '<sca:DocumentParameters><sca:Format>jfif</sca:Format>'
          '<sca:ImagesToTransfer>1</sca:ImagesToTransfer>'
          '<sca:InputSize><sca:InputMediaSize><sca:Width>8500</sca:Width>'
          '<sca:Height>11000</sca:Height></sca:InputMediaSize></sca:InputSize>'
          '<sca:InputSource>Platen</sca:InputSource>'
          '<sca:MediaSides><sca:MediaFront>'
          '<sca:ColorProcessing>Grayscale8</sca:ColorProcessing>'
          '<sca:Resolution><sca:Width>150</sca:Width>'
          '<sca:Height>150</sca:Height></sca:Resolution>'
          '<sca:ScanRegion><sca:ScanRegionXOffset>0</sca:ScanRegionXOffset>'
          '<sca:ScanRegionYOffset>0</sca:ScanRegionYOffset>'
          '<sca:ScanRegionWidth>8500</sca:ScanRegionWidth>'
          '<sca:ScanRegionHeight>11000</sca:ScanRegionHeight>'
          '</sca:ScanRegion></sca:MediaFront></sca:MediaSides>'
          '</sca:DocumentParameters></sca:ScanTicket>'
          '</sca:CreateScanJobRequest></soap:Body>',
        ),
      );
      expect(body, isNot(contains('Exposure')));
      expect(body, isNot(contains('MustHonor')));
    });

    test('RetrieveImage', () async {
      final c = make();
      final job = await c.createScanJob(settings, jobName: 'job-1');
      await c.retrieveImage(job, settings, documentName: 'doc', tempDir: tmp);
      c.close();
      expect(
        normalize(fake.requests.last),
        contains(
          '<soap:Body><sca:RetrieveImageRequest><sca:DocumentDescription>'
          '<sca:DocumentName>doc</sca:DocumentName></sca:DocumentDescription>'
          '<sca:JobId>7</sca:JobId><sca:JobToken>token-7</sca:JobToken>'
          '</sca:RetrieveImageRequest></soap:Body>',
        ),
      );
    });

    test('CancelJob', () async {
      fake.stallAt = 100;
      final c = make();
      final done = scan(c);
      await fake.stalled.future;
      final cancelled = expectLater(done, throwsA(isA<ScanCancelled>()));
      await c.cancel();
      await cancelled;
      c.close();
      expect(
        normalize(fake.requestsFor('CancelJob').single),
        contains(
          '<soap:Body><sca:CancelJobRequest><sca:JobId>7</sca:JobId>'
          '</sca:CancelJobRequest></soap:Body>',
        ),
      );
    });
  });

  test('brightness and contrast are sent only when supported', () async {
    final caps = ScannerCapabilities.parse(parseBody(envelope(capabilities)));
    final on = ScanSettings.checked(caps, brightness: 5000, contrast: -20);
    expect((on.brightness, on.contrast), (1000, -20));
    final off = ScanSettings.checked(
      ScannerCapabilities(
        formats: caps.formats,
        colorModes: caps.colorModes,
        resolutions: caps.resolutions,
        maxWidth: caps.maxWidth,
        maxHeight: caps.maxHeight,
      ),
      brightness: 10,
      contrast: 10,
    );
    expect((off.brightness, off.contrast), (null, null));
    final c = make();
    await c.createScanJob(on, jobName: 'j');
    c.close();
    final xml = fake.requests.single;
    expect(
      xml,
      contains(
        '<sca:Exposure><sca:ExposureSettings><sca:Brightness>1000'
        '</sca:Brightness><sca:Contrast>-20</sca:Contrast>'
        '</sca:ExposureSettings></sca:Exposure><sca:MediaSides>',
      ),
    );
    expect(xml, isNot(contains('MustHonor')));
  });

  test('checked clamps the area and rejects unsupported values', () {
    final caps = ScannerCapabilities.parse(parseBody(envelope(capabilities)));
    final s = ScanSettings.checked(caps, width: 99999, height: 0);
    expect((s.width, s.height), (8500, 1));
    expect(
      () => ScanSettings.checked(caps, resolution: 600),
      throwsA(isA<InvalidScanArguments>()),
    );
    expect(
      () => ScanSettings.checked(caps, colorMode: 'Sepia'),
      throwsA(isA<InvalidScanArguments>()),
    );
  });

  group('fault mapping', () {
    final cases = <String, Matcher>{
      'ClientErrorInvalidArgs': isA<InvalidScanArguments>(),
      'ClientErrorFormatNotSupported': isA<FormatNotSupported>(),
      'ClientErrorJobIdNotFound': isA<JobNotFound>(),
      'ServerErrorTemporaryError': isA<ScannerTemporaryError>(),
      'SomethingElse': isA<ScannerFault>(),
    };
    for (final e in cases.entries) {
      for (final status in [400, 500, 200]) {
        test('${e.key} over HTTP $status', () async {
          fake.createFaultSubcode = e.key;
          fake.createFaultStatus = status;
          final c = make();
          await expectLater(scan(c), throwsA(e.value));
          c.close();
          expect(fake.requestsFor('CreateScanJob'), hasLength(1));
        });
      }
    }

    test('the messages differ', () {
      final messages = {
        const InvalidScanArguments('x').message,
        const FormatNotSupported('x').message,
        const JobNotFound('x').message,
        const ScannerTemporaryError('x').message,
        const ScannerBusy().message,
        const UnknownJobOutcome('x').message,
      };
      expect(messages, hasLength(6));
    });
  });

  group('busy scanner', () {
    test('retries and succeeds', () async {
      fake.createFaultSubcode = 'ServerErrorNotAcceptingJobs';
      fake.createFaultCount = 2;
      final c = make();
      final page = await scan(c);
      c.close();
      expect(page!.job.jobId, '7');
      expect(fake.requestsFor('CreateScanJob'), hasLength(3));
    });

    test('gives up with the scanner status', () async {
      fake.createFaultSubcode = 'ServerErrorNotAcceptingJobs';
      final c = make();
      await expectLater(
        scan(c),
        throwsA(
          isA<ScannerBusy>().having(
            (b) => b.status?.state,
            'state',
            'Processing',
          ),
        ),
      );
      c.close();
      expect(fake.requestsFor('CreateScanJob'), hasLength(3));
    });
  });

  test('a cancel during the busy backoff ends the wait at once', () async {
    fake.createFaultSubcode = 'ServerErrorNotAcceptingJobs';
    // The client traces the status right before it enters the backoff.
    final probed = Completer<void>();
    final c = make(
      busy: const [Duration(seconds: 5)],
      trace: (event, [_]) {
        if (event == 'scanner status' && !probed.isCompleted) {
          probed.complete();
        }
      },
    );
    final done = scan(c);
    await probed.future;
    final watch = Stopwatch()..start();
    final cancelled = expectLater(done, throwsA(isA<ScanCancelled>()));
    await c.cancel();
    await cancelled;
    c.close();
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    expect(fake.requestsFor('CreateScanJob'), hasLength(1));
  });

  test('a fault over HTTP 200 for GetScannerElements is typed', () async {
    fake.elementsFaultSubcode = 'ServerErrorTemporaryError';
    final c = make();
    await expectLater(
      c.getScannerElements(),
      throwsA(isA<ScannerTemporaryError>()),
    );
    c.close();
  });

  test('NoImagesAvailable is a normal completion', () async {
    fake.retrieveFaultSubcode = 'ClientErrorNoImagesAvailable';
    final c = make();
    expect(await scan(c), isNull);
    c.close();
    expect(tmp.listSync(), isEmpty);
  });

  group('lost CreateScanJob response', () {
    test('a dropped connection is an unknown outcome, sent once', () async {
      fake.createMode = CreateMode.drop;
      final c = make();
      await expectLater(scan(c), throwsA(isA<UnknownJobOutcome>()));
      c.close();
      expect(fake.requestsFor('CreateScanJob'), hasLength(1));
    });

    test('a silent scanner is an unknown outcome, sent once', () async {
      fake.createMode = CreateMode.hang;
      final c = make(timeouts: _fast);
      await expectLater(scan(c), throwsA(isA<UnknownJobOutcome>()));
      c.close();
      expect(fake.requestsFor('CreateScanJob'), hasLength(1));
    });

    test('an unreadable response is an unknown outcome', () async {
      fake.createMode = CreateMode.malformed;
      final c = make();
      await expectLater(scan(c), throwsA(isA<UnknownJobOutcome>()));
      c.close();
      expect(fake.requestsFor('CreateScanJob'), hasLength(1));
    });
  });

  group('image transfer', () {
    test('a boundary split across 1-byte chunks', () async {
      fake.chunkSize = 1;
      final c = make();
      final page = await scan(c);
      c.close();
      expect(page!.bytes, fake.jpeg);
    });

    test('chunked delivery in odd sizes', () async {
      fake.chunkSize = 977;
      final c = make();
      final page = await scan(c);
      c.close();
      expect(page!.bytes, fake.jpeg);
      expect(tmp.listSync(), hasLength(1));
    });

    test(
      'progress: one 0 call, then increasing counts to the body size',
      () async {
        fake.chunkSize = 1000;
        final calls = <int>[];
        final c = make();
        final page = await c.scanPage(
          settings,
          jobName: 'job-1',
          tempDir: tmp,
          onProgress: calls.add,
        );
        c.close();
        expect(page, isNotNull);
        expect(calls.first, 0);
        expect(calls.where((n) => n == 0), hasLength(1));
        expect(calls.length, greaterThan(2));
        for (var i = 1; i < calls.length; i++) {
          expect(calls[i], greaterThan(calls[i - 1]));
        }
        expect(calls.last, greaterThan(fake.jpeg.length));
        expect(calls.last, lessThan(fake.jpeg.length + 2000));
      },
    );

    test('progress: busy retries do not trigger the 0 call early', () async {
      fake.createFaultSubcode = 'ServerErrorNotAcceptingJobs';
      fake.createFaultCount = 1;
      final calls = <int>[];
      final c = make();
      await c.scanPage(
        settings,
        jobName: 'job-1',
        tempDir: tmp,
        onProgress: (n) {
          calls.add(n);
          if (calls.length == 1) {
            expect(fake.requestsFor('CreateScanJob'), hasLength(2));
          }
        },
      );
      c.close();
      expect(calls.first, 0);
    });

    test('slow delivery within the inactivity timeout succeeds', () async {
      fake.chunkSize = 2000;
      fake.chunkDelay = const Duration(milliseconds: 20);
      final c = make(timeouts: _fast);
      final page = await scan(c);
      c.close();
      expect(page!.bytes, fake.jpeg);
    });

    test('a stalled transfer times out, cancels the job, and leaves no '
        'file', () async {
      fake.stallAt = 3000;
      final c = make(timeouts: _fast);
      await expectLater(scan(c), throwsA(isA<ScanTimeout>()));
      c.close();
      expect(tmp.listSync(), isEmpty);
      expect(fake.requestsFor('CancelJob'), hasLength(1));
    });

    test('an active transfer past the overall limit times out', () async {
      fake
        ..chunkSize = 64
        ..chunkDelay = const Duration(milliseconds: 20);
      // The transport ignores the abort, so only the stream deadline can
      // end the transfer.
      final c = WsdClient(
        fake.endpoint,
        client: _IgnoresAbort(),
        timeouts: const WsdTimeouts(
          inactivity: Duration(seconds: 10),
          transfer: Duration(milliseconds: 300),
        ),
      );
      await expectLater(
        scan(c),
        throwsA(
          isA<ScanTimeout>().having(
            (t) => t.which,
            'which',
            'the overall time limit',
          ),
        ),
      );
      c.close();
      expect(tmp.listSync(), isEmpty);
    });

    test('a preamble that mentions the boundary is skipped', () async {
      fake.preamble =
          'see --uuid:00000000-0000-4000-8000-000000000001 below\r\n';
      final c = make();
      final page = await scan(c);
      c.close();
      expect(page!.bytes, fake.jpeg);
    });

    test('a stall after the closing delimiter keeps the image', () async {
      fake
        ..epilogue = 'epilogue'
        ..stallAt = fake.mtomLength;
      final c = make(timeouts: _fast);
      final page = await scan(c);
      c.close();
      expect(page!.bytes, fake.jpeg);
    });

    test('a malformed cid escape is a protocol error', () async {
      fake.includeHref = 'cid:image%4';
      final c = make();
      await expectLater(scan(c), throwsA(isA<WsdProtocolException>()));
      c.close();
      expect(tmp.listSync(), isEmpty);
    });

    test('a disconnect mid-image fails and leaves no file', () async {
      fake.truncateAt = 5000;
      final c = make();
      await expectLater(scan(c), throwsA(isA<ScanFailure>()));
      c.close();
      expect(tmp.listSync(), isEmpty);
    });

    test('a missing image part is rejected', () async {
      fake.includeHref = 'cid:nothing%40example.invalid';
      final c = make();
      await expectLater(scan(c), throwsA(isA<WsdProtocolException>()));
      c.close();
      expect(tmp.listSync(), isEmpty);
    });

    test('a malformed root envelope is rejected', () async {
      fake.malformedRoot = true;
      final c = make();
      await expectLater(scan(c), throwsA(isA<WsdProtocolException>()));
      c.close();
      expect(tmp.listSync(), isEmpty);
    });

    test('a folded MIME header is unfolded', () async {
      fake.foldHeaders = true;
      final c = make();
      final page = await scan(c);
      c.close();
      expect(page!.bytes, fake.jpeg);
    });
  });

  test('a huge trace detail is truncated', () async {
    fake.capabilitiesPadding = 200 * 1024;
    final seen = <String>[];
    final c = make(trace: (e, [d]) => seen.add(d ?? ''));
    await c.getScannerElements();
    c.close();
    expect(
      seen.map((d) => d.length).reduce((a, b) => a > b ? a : b),
      lessThan(WsdClient.maxTraceDetail + 100),
    );
    expect(seen.any((d) => d.contains('[truncated')), isTrue);
  });

  group('cancellation', () {
    test('mid-transfer aborts, cancels the job, and drops the part', () async {
      fake.stallAt = 3000;
      final c = make();
      final done = scan(c);
      await fake.stalled.future;
      final cancelled = expectLater(done, throwsA(isA<ScanCancelled>()));
      await c.cancel();
      await cancelled;
      c.close();
      expect(fake.requestsFor('CancelJob'), hasLength(1));
      expect(fake.requestsFor('CancelJob').single, contains('<sca:JobId>7<'));
      expect(tmp.listSync(), isEmpty);
    });

    test('before the job id is known sends no CancelJob', () async {
      fake.createMode = CreateMode.hang;
      final c = make();
      final done = scan(c);
      while (fake.requestsFor('CreateScanJob').isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final cancelled = expectLater(done, throwsA(isA<ScanCancelled>()));
      await c.cancel();
      await cancelled;
      c.close();
      expect(fake.requestsFor('CancelJob'), isEmpty);
    });

    test('cancel is a no-op when idle', () async {
      final c = make();
      await c.cancel();
      c.close();
      expect(fake.requests, isEmpty);
    });

    test('a second page job is refused while one is active', () async {
      fake.stallAt = 3000;
      final c = make();
      final first = scan(c);
      await fake.stalled.future;
      final cancelled = expectLater(first, throwsA(isA<ScanCancelled>()));
      await expectLater(scan(c), throwsStateError);
      await c.cancel();
      await cancelled;
      c.close();
    });
  });
}

/// Sends each request without its abort trigger.
class _IgnoresAbort extends http.BaseClient {
  final _inner = IOClient();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final plain = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = (request as http.Request).bodyBytes;
    return _inner.send(plain);
  }

  @override
  void close() => _inner.close();
}
