// Dev-only fake WS-Scan scanner for testing the app without a printer.
// Serves synthetic pages on /scanner. Not part of the shipped app.
//
//   dart run tool/fake_wsd_server.dart [--port 3911] [--pages N]
//       [--busy-first K] [--delay-ms D] [--format bmp|jpeg|raw]
//       [--advertise NAME]
import 'dart:async';
import 'dart:io';

import 'src/fake_wsd_scanner.dart';
import 'src/fake_wsd_setup.dart';
import 'src/bonjour_advertisement.dart';

const _usage = '''
Usage: dart run tool/fake_wsd_server.dart [options]
  --port N         TCP port (default 3911)
  --pages N        images per job before "no images" (default 1)
  --busy-first K   answer the first K CreateScanJob calls with the busy fault
  --delay-ms D     wait D ms before every answer
  --format F       bmp (default), jpeg, or raw (bare DIB)
  --advertise NAME advertise _uscan._tcp with dns-sd on macOS''';

Never _fail(String message) {
  stderr
    ..writeln(message)
    ..writeln(_usage);
  exit(64);
}

Future<void> main(List<String> args) async {
  var port = 3911, pages = 1, busyFirst = 0, delayMs = 0;
  var format = 'bmp';
  String? advertiseName;
  int number(String name, String? v, {int min = 0}) {
    final n = int.tryParse(v ?? '');
    if (n == null || n < min) _fail('$name needs an integer >= $min');
    return n;
  }

  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    String? value() => i + 1 < args.length ? args[++i] : null;
    switch (a) {
      case '--help' || '-h':
        stdout.writeln(_usage);
        return;
      case '--port':
        port = number(a, value());
        if (port > 65535) _fail('--port is out of range');
      case '--pages':
        pages = number(a, value(), min: 1);
      case '--busy-first':
        busyFirst = number(a, value());
      case '--delay-ms':
        delayMs = number(a, value());
      case '--format':
        format = value() ?? '';
        if (!const {'bmp', 'jpeg', 'raw'}.contains(format)) {
          _fail('bad --format');
        }
      case '--advertise':
        advertiseName = value();
        if (advertiseName == null || advertiseName.trim().isEmpty) {
          _fail('--advertise needs a name');
        }
      default:
        _fail('unknown argument: $a');
    }
  }

  final servers = <FakeScanner>[
    await startFakeWsd(
      address: InternetAddress.anyIPv4,
      port: port,
      pages: pages,
      busyFirst: busyFirst,
      delay: Duration(milliseconds: delayMs),
      format: format,
    ),
  ];
  try {
    servers.add(
      await startFakeWsd(
        address: InternetAddress.anyIPv6,
        port: servers.first.port,
        pages: pages,
        busyFirst: busyFirst,
        delay: Duration(milliseconds: delayMs),
        format: format,
      ),
    );
  } on SocketException {
    // No IPv6, or the dual-stack bind already covers it.
  }

  final listening = servers.first.port;
  Process? advertisement;
  try {
    if (advertiseName != null) {
      if (!Platform.isMacOS) _fail('--advertise is available on macOS only');
      advertisement = await Process.start(
        'dns-sd',
        bonjourAdvertisementArguments(advertiseName, listening),
        mode: ProcessStartMode.inheritStdio,
      );
    }
    stdout.writeln(
      'Fake WSD scanner (dev tool, synthetic pages, format $format, '
      '$pages page(s) per job). Enter one of these in the app:',
    );
    for (final nic in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )) {
      for (final addr in nic.addresses) {
        stdout.writeln(
          '  http://${addr.address}:$listening/scanner  (${nic.name})',
        );
      }
    }
    stdout.writeln('Press Ctrl+C to stop.');
    await ProcessSignal.sigint.watch().first;
  } finally {
    advertisement?.kill();
    for (final s in servers) {
      await s.close();
    }
  }
}
