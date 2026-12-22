import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:merescandock/document/pdf_document.dart';
import 'package:merescandock/wsd/wsd.dart';

ScannedPage _page(List<int> bytes, {int dpi = 100}) => ScannedPage(
  job: ScanJob(jobId: '1', jobToken: 't', resolutionX: dpi, resolutionY: dpi),
  settings: const ScanSettings(
    format: 'png',
    colorMode: 'Grayscale8',
    resolution: 150,
    width: 8500,
    height: 11000,
  ),
  contentType: 'application/octet-stream',
  bytes: bytes,
);

void main() {
  test('builds a PDF page sized from pixels and DPI', () async {
    final png = img.encodePng(img.Image(width: 850, height: 1100));
    final pdf = await buildPdf([_page(png)]);
    final text = String.fromCharCodes(pdf);
    expect(text, startsWith('%PDF'));
    // 850 px at 100 DPI = 612 pt; 1100 px = 792 pt.
    expect(text, matches(RegExp(r'/MediaBox\s*\[\s*0 0 612 792\s*\]')));
  });

  test('a corrupt payload raises ImageDecodeException', () {
    expect(
      () => buildPdf([
        _page(Uint8List.fromList([1, 2, 3])),
      ]),
      throwsA(isA<ImageDecodeException>()),
    );
  });
}
