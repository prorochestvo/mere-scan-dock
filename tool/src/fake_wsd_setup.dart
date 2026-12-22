import 'dart:io';

import 'fake_wsd_scanner.dart';
import 'synthetic_page.dart';

/// Starts a fake WS-Scan scanner with synthetic pages.
///
/// [format] is `bmp` (a full grayscale BMP, as the HP M125nw sends), `jpeg`
/// (JFIF), or `raw` (a bare DIB). The first [busyFirst]
/// `CreateScanJob` calls get the busy fault. After [pages] images a job ends
/// with `ClientErrorNoImagesAvailable`.
Future<FakeScanner> startFakeWsd({
  required InternetAddress address,
  required int port,
  int pages = 1,
  int busyFirst = 0,
  Duration delay = Duration.zero,
  String format = 'bmp',
}) async {
  if (!const {'bmp', 'jpeg', 'raw'}.contains(format)) {
    throw ArgumentError.value(format, 'format', 'expected bmp, jpeg or raw');
  }
  final fake = await FakeScanner.start(address: address, port: port);
  fake
    ..maxPages = pages
    ..responseDelay = delay
    ..imageFormat = format == 'jpeg' ? 'jfif' : 'dib'
    ..pageImage = switch (format) {
      'jpeg' => syntheticJpeg,
      'raw' => syntheticDib,
      _ => (int page) => syntheticBmp(page, colorMode: fake.colorMode),
    };
  if (busyFirst > 0) {
    fake
      ..createFaultSubcode = 'ServerErrorNotAcceptingJobs'
      ..createFaultCount = busyFirst;
  }
  return fake;
}
