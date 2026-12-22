import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/document/document.dart';
import 'package:merescandock/wsd/wsd.dart';

import '../../tool/src/fake_wsd_scanner.dart';
import '../../tool/src/fake_wsd_setup.dart';

void main() {
  late FakeScanner fake;
  late Directory tmp;
  late WsdClient client;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fake_wsd_tool'));
  tearDown(() async {
    client.close();
    await fake.close();
    tmp.deleteSync(recursive: true);
  });

  Future<void> start({
    int pages = 1,
    int busyFirst = 0,
    String format = 'jpeg',
  }) async {
    fake = await startFakeWsd(
      address: InternetAddress.loopbackIPv4,
      port: 0,
      pages: pages,
      busyFirst: busyFirst,
      format: format,
    );
    client = WsdClient(
      fake.endpoint,
      busyRetryDelays: const [Duration.zero, Duration.zero],
    );
  }

  test('scanOnePage reads a synthetic JPEG page', () async {
    await start();
    final page = await scanOnePage(client, tempDir: tmp);
    expect(page.settings.format, 'jfif');
    expect(page.bytes.take(2), [0xff, 0xd8]);
  });

  test('scanOnePage reads a synthetic DIB page', () async {
    await start(format: 'raw');
    final page = await scanOnePage(client, tempDir: tmp);
    expect(page.settings.format, 'dib');
    expect(page.bytes.length, greaterThan(40));
  });

  test('an HP-like BMP page goes through processing to a PDF', () async {
    await start(format: 'bmp');
    final page = await scanOnePage(client, tempDir: tmp);
    expect(page.settings.format, 'dib');
    expect(page.bytes.take(2), [0x42, 0x4d]);
    final processed = await processPage(page, directory: tmp, index: 0);
    expect(processed.widthPx, 850);
    expect(processed.heightPx, 1100);
    expect(processed.isJpeg, isFalse);
    final pdf = await buildPdf([processed]);
    expect(String.fromCharCodes(pdf.take(5)), '%PDF-');
  });

  test('busy-first answers busy and then succeeds', () async {
    await start(busyFirst: 1);
    await scanOnePage(client, tempDir: tmp);
    expect(fake.requestsFor('CreateScanJob'), hasLength(2));
  });

  test('a job ends after the configured number of pages', () async {
    await start(pages: 2);
    final settings = ScanSettings.defaults(await client.getScannerElements());
    final job = await client.createScanJob(settings, jobName: 'j');
    Future<ScannedPage?> next() =>
        client.retrieveImage(job, settings, documentName: 'd', tempDir: tmp);
    expect(await next(), isNotNull);
    expect(await next(), isNotNull);
    expect(await next(), isNull);
  });
}
