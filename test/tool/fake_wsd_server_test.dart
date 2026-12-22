import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:merescandock/document/document.dart';
import 'package:merescandock/wsd/wsd.dart';

import '../../tool/src/fake_wsd_scanner.dart';
import '../../tool/src/fake_wsd_setup.dart';
import '../../tool/src/synthetic_page.dart';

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

  Future<void> cancelOnFake(String jobId) async {
    final http = HttpClient();
    try {
      final req = await http.postUrl(fake.endpoint);
      req.write(
        '<sca:CancelJobRequest><sca:JobId>$jobId</sca:JobId>'
        '</sca:CancelJobRequest>',
      );
      await (await req.close()).drain<void>();
    } finally {
      http.close();
    }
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

  test('the BMP is top-down and 8-bit gray, or 24-bit for RGB24', () {
    final gray = ByteData.sublistView(syntheticBmp(1));
    expect(gray.getInt32(22, Endian.little), lessThan(0));
    expect(gray.getUint16(28, Endian.little), 8);
    expect(gray.getUint32(46, Endian.little), 256);
    final rgb = ByteData.sublistView(syntheticBmp(1, colorMode: 'RGB24'));
    expect(rgb.getInt32(22, Endian.little), lessThan(0));
    expect(rgb.getUint16(28, Endian.little), 24);
  });

  test('a dark band at the top of the BMP stays at the top', () async {
    await start(format: 'bmp');
    fake.pageImage = (page) {
      final bmp = syntheticBmp(page);
      final data = ByteData.sublistView(bmp);
      final offset = data.getUint32(10, Endian.little);
      const stride = 852; // 850 bytes padded to 4
      bmp.fillRange(offset, offset + stride * 1100, 255);
      bmp.fillRange(offset, offset + stride * 100, 0);
      return bmp;
    };
    final page = await scanOnePage(client, tempDir: tmp);
    final processed = await processPage(page, directory: tmp, index: 0);
    final decoded = img.decodeImage(await processed.file.readAsBytes())!;
    expect(decoded.getPixel(400, 50).luminance, lessThan(30));
    expect(decoded.getPixel(400, 1050).luminance, greaterThan(225));
  });

  test('the colour mode of the job picks the BMP depth', () async {
    await start(format: 'bmp');
    final settings = ScanSettings.checked(
      await client.getScannerElements(),
      colorMode: 'RGB24',
    );
    final job = await client.createScanJob(settings, jobName: 'j');
    final page = await client.retrieveImage(
      job,
      settings,
      documentName: 'd',
      tempDir: tmp,
    );
    expect(
      ByteData.sublistView(
        Uint8List.fromList(page!.bytes),
      ).getUint16(28, Endian.little),
      24,
    );
  });

  test('retrieval fails with JobNotFound after CancelJob', () async {
    await start(pages: 2);
    final settings = ScanSettings.defaults(await client.getScannerElements());
    final job = await client.createScanJob(settings, jobName: 'j');
    expect(
      await client.retrieveImage(
        job,
        settings,
        documentName: 'd',
        tempDir: tmp,
      ),
      isNotNull,
    );
    await cancelOnFake(job.jobId);
    expect(
      client.retrieveImage(job, settings, documentName: 'd', tempDir: tmp),
      throwsA(isA<JobNotFound>()),
    );
  });

  test('retrieval of an unknown job id fails with JobNotFound', () async {
    await start();
    final settings = ScanSettings.defaults(await client.getScannerElements());
    await client.createScanJob(settings, jobName: 'j');
    final unknown = ScanJob(jobId: '999', jobToken: 't');
    expect(
      client.retrieveImage(unknown, settings, documentName: 'd', tempDir: tmp),
      throwsA(isA<JobNotFound>()),
    );
  });

  test('a second job opens while the first is open', () async {
    await start();
    final settings = ScanSettings.defaults(await client.getScannerElements());
    final first = await client.createScanJob(settings, jobName: 'a');
    final second = await client.createScanJob(settings, jobName: 'b');
    expect(second.jobId, isNot(first.jobId));
  });

  test(
    'a paced larger payload completes through the streaming reader',
    () async {
      await start(format: 'bmp');
      fake.bytesPerSecond = 700 * 1024;
      final watch = Stopwatch()..start();
      final page = await scanOnePage(client, tempDir: tmp);
      watch.stop();
      expect(page.bytes.length, greaterThan(900 * 1024));
      expect(watch.elapsedMilliseconds, greaterThan(900));
      expect(watch.elapsedMilliseconds, lessThan(3000));
    },
  );
}
