// Hardware probe: runs a fixed series of WS-Scan checks against a real
// scanner and writes traces, payloads, and PDFs to an output directory.
//
// Usage: dart run tool/hw_probe.dart <host> <output-dir>
//
// The output holds device identifiers and full SOAP traffic. Keep it outside
// the repository and do not commit it.
import 'dart:io';

import 'package:merescandock/document/document.dart';
import 'package:merescandock/wsd/wsd.dart';

late Directory out;
late IOSink log;

void note(String s) {
  final line = '[${DateTime.now().toIso8601String()}] $s';
  stdout.writeln(line);
  log.writeln(line);
}

WsdClient client(Uri endpoint, String name) {
  final trace = File('${out.path}/$name.trace.log').openWrite();
  return WsdClient(
    endpoint,
    trace: (event, [detail]) {
      trace.writeln('=== ${DateTime.now().toIso8601String()} $event');
      if (detail != null) trace.writeln(detail);
    },
  );
}

Set<String>? only;

Future<void> step(String name, Future<void> Function() body) async {
  if (only != null && !only!.contains(name.split(' ').first)) return;
  note('--- $name');
  final watch = Stopwatch()..start();
  try {
    await body();
    note('OK $name in ${watch.elapsedMilliseconds} ms');
  } on Object catch (e) {
    note(
      'FAIL $name in ${watch.elapsedMilliseconds} ms: '
      '${e.runtimeType}: $e',
    );
  }
}

Future<void> scanAndSave(
  Uri endpoint,
  String name,
  ScanSettings Function(ScannerCapabilities caps) settingsFor, {
  TonalAdjustment tonal = const TonalAdjustment(),
}) async {
  final c = client(endpoint, name);
  try {
    final caps = await c.getScannerElements();
    final settings = settingsFor(caps);
    note(
      '$name settings: format=${settings.format} '
      'color=${settings.colorMode} dpi=${settings.resolution} '
      'area=${settings.width}x${settings.height} '
      'brightness=${settings.brightness} contrast=${settings.contrast}',
    );
    final tmp = Directory('${out.path}/$name.tmp')..createSync();
    final page = await c.scanPage(settings, jobName: name, tempDir: tmp);
    if (page == null) {
      note('$name: no image (ClientErrorNoImagesAvailable)');
      return;
    }
    final raw = File('${out.path}/$name.payload');
    page.file!.copySync(raw.path);
    note(
      '$name payload: ${raw.lengthSync()} bytes '
      'contentType=${page.contentType} dpi=${page.dpiX}x${page.dpiY} '
      'job=${page.job.pixelsPerLine}x${page.job.numberOfLines} '
      'stride=${page.job.bytesPerLine}',
    );
    final processed = await processPage(
      page,
      directory: tmp,
      index: 0,
      tonal: tonal,
    );
    final pdf = await buildPdf([processed]);
    File('${out.path}/$name.pdf').writeAsBytesSync(pdf);
    note(
      '$name pdf: ${pdf.length} bytes, '
      '${processed.widthPx}x${processed.heightPx} px, '
      'passthrough=${processed.isJpeg}',
    );
  } finally {
    c.close();
  }
}

Future<void> main(List<String> args) async {
  if (args.length == 3) only = args[2].split(',').toSet();
  if (args.length < 2 || args.length > 3) {
    stderr.writeln(
      'usage: dart run tool/hw_probe.dart <host> <output-dir> [steps]',
    );
    exit(64);
  }
  final endpoint = scannerEndpoint(args[0]);
  out = Directory(args[1])..createSync(recursive: true);
  log = File('${out.path}/summary.log').openWrite();

  await step('1 capabilities', () async {
    final c = client(endpoint, '1-capabilities');
    try {
      final caps = await c.getScannerElements();
      note(
        'formats=${caps.formats} colors=${caps.colorModes} '
        'resolutions=${caps.resolutions} '
        'max=${caps.maxWidth}x${caps.maxHeight} '
        'brightness=${caps.brightnessSupported} '
        'contrast=${caps.contrastSupported}',
      );
      note('status=${await c.getScannerStatus()}');
    } finally {
      c.close();
    }
  });

  await step('2 default scan (gray 150)', () {
    return scanAndSave(endpoint, '2-default', ScanSettings.defaults);
  });

  await step('3 color 300', () {
    return scanAndSave(
      endpoint,
      '3-color300',
      (caps) => ScanSettings.checked(caps, colorMode: 'RGB24', resolution: 300),
    );
  });

  await step('4 scanner exposure (only if supported)', () {
    return scanAndSave(
      endpoint,
      '4-exposure',
      (caps) => ScanSettings.checked(
        caps,
        colorMode: 'Grayscale8',
        resolution: 150,
        brightness: -600,
        contrast: 600,
      ),
    );
  });

  await step('5 client tone (contrast 1.4, brightness -0.1)', () {
    return scanAndSave(
      endpoint,
      '5-tone',
      ScanSettings.defaults,
      tonal: const TonalAdjustment(brightness: -0.1, contrast: 1.4),
    );
  });

  await step('6 busy: second CreateScanJob while one is open', () async {
    final c = client(endpoint, '6-busy');
    final other = WsdClient(endpoint, busyRetryDelays: const []);
    final tmp = Directory('${out.path}/6-busy.tmp')..createSync();
    final open = <ScanJob>[];
    late ScanSettings s;
    try {
      final caps = await c.getScannerElements();
      s = ScanSettings.defaults(caps);
      final first = await c.createScanJob(s, jobName: '6-first');
      open.add(first);
      note('first job ${first.jobId}');
      try {
        final second = await other.createScanJob(s, jobName: '6-second');
        open.add(second);
        note('second job accepted: ${second.jobId}');
      } on ScanFailure catch (e) {
        note('second job: ${e.runtimeType}: $e');
      }
      note('status=${await c.getScannerStatus()}');
    } finally {
      // A job that is never retrieved stays open on the scanner, so drain
      // every job this step opened before the next step runs.
      for (final job in open) {
        try {
          final page = await c.retrieveImage(
            job,
            s,
            documentName: '6-drain',
            tempDir: tmp,
          );
          note('drained job ${job.jobId}: ${page == null ? 'no image' : 'ok'}');
        } on Object catch (e) {
          note('drain of job ${job.jobId} failed: $e');
        }
      }
      other.close();
      c.close();
    }
  });

  await step('7 cancel mid-transfer, then scan again', () async {
    final c = client(endpoint, '7-cancel');
    final tmp = Directory('${out.path}/7-cancel.tmp')..createSync();
    try {
      final caps = await c.getScannerElements();
      final s = ScanSettings.checked(caps, colorMode: 'RGB24', resolution: 300);
      final run = c.scanPage(s, jobName: '7-cancel', tempDir: tmp);
      await Future<void>.delayed(const Duration(seconds: 8));
      await c.cancel();
      try {
        await run;
        note('scan finished before the cancel');
      } on ScanFailure catch (e) {
        note('cancelled scan: ${e.runtimeType}');
      }
      note('status after cancel=${await c.getScannerStatus()}');
    } finally {
      c.close();
    }
    await scanAndSave(endpoint, '7-after-cancel', ScanSettings.defaults);
  });

  await step('8 black and white 300', () {
    return scanAndSave(
      endpoint,
      '8-bw300',
      (caps) => ScanSettings.checked(
        caps,
        colorMode: 'BlackAndWhite1',
        resolution: 300,
      ),
    );
  });

  await step('9 color 600', () {
    return scanAndSave(
      endpoint,
      '9-color600',
      (caps) => ScanSettings.checked(caps, colorMode: 'RGB24', resolution: 600),
    );
  });

  await log.close();
}
