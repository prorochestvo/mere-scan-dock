import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:merescandock/document/document.dart';
import 'package:merescandock/wsd/wsd.dart';

ScannedPage _page(
  List<int> bytes, {
  int dpiX = 100,
  int dpiY = 100,
  int resolution = 150,
  String format = 'png',
  String colorMode = 'Grayscale8',
  int? width,
  int? lines,
  int? stride,
}) => ScannedPage(
  job: ScanJob(
    jobId: '1',
    jobToken: 't',
    resolutionX: dpiX,
    resolutionY: dpiY,
    pixelsPerLine: width,
    numberOfLines: lines,
    bytesPerLine: stride,
  ),
  settings: ScanSettings(
    format: format,
    colorMode: colorMode,
    resolution: resolution,
    width: 8500,
    height: 11000,
  ),
  contentType: 'application/octet-stream',
  bytes: bytes,
);

img.Image _gradient(int w, int h) {
  final image = img.Image(width: w, height: h);
  for (final p in image) {
    final v = (p.x * 255 ~/ (w - 1));
    p.setRgb(v, v, v);
  }
  return image;
}

/// Page sizes in display order: follows `/Kids` of the page tree.
List<double> _mediaBoxSizes(Uint8List pdf) {
  final text = String.fromCharCodes(pdf);
  final kids = RegExp(
    r'/Type\s*/Pages.*?/Kids\s*\[([^\]]*)\]',
    dotAll: true,
  ).firstMatch(text)!;
  final refs = RegExp(r'(\d+) 0 R').allMatches(kids[1]!).map((m) => m[1]!);
  return [
    for (final id in refs)
      ...() {
        final obj = RegExp(
          '(?:^|\\s)$id 0 obj(.*?)endobj',
          dotAll: true,
        ).firstMatch(text)!;
        final m = RegExp(
          r'/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]',
        ).firstMatch(obj[1]!)!;
        return [double.parse(m[1]!), double.parse(m[2]!)];
      }(),
  ];
}

double _mean(img.Image image) {
  var sum = 0.0;
  for (final p in image) {
    sum += p.luminance;
  }
  return sum / (image.width * image.height);
}

/// Bare DIB: a BMP without the 14-byte file header.
Uint8List _dib(img.Image image) =>
    Uint8List.fromList(img.encodeBmp(image).sublist(14));

/// A PNG whose IHDR claims [w] x [h], with a valid IHDR checksum, so that
/// only the pixel limit can reject it.
Uint8List _pngHeader(int w, int h) {
  final real = img.encodePng(img.Image(width: 2, height: 2));
  final out = Uint8List.fromList(real);
  final d = ByteData.sublistView(out)
    ..setUint32(16, w)
    ..setUint32(20, h);
  // The IHDR CRC covers the chunk type and data: bytes 12..28.
  d.setUint32(29, _crc32(out.sublist(12, 29)));
  return out;
}

int _crc32(List<int> data) {
  var c = 0xffffffff;
  for (final b in data) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
  }
  return c ^ 0xffffffff;
}

void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('scan_test'));
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<img.Image> process(ScannedPage page) async {
    final out = await processPage(page, directory: dir, index: 0);
    return img.decodeJpg(await out.file.readAsBytes())!;
  }

  group('PDF page size and order', () {
    test(
      'sizes each page per axis from pixels and DPI, in input order',
      () async {
        final pages = [
          _page(img.encodePng(img.Image(width: 850, height: 1100)), dpiY: 200),
          _page(img.encodePng(img.Image(width: 600, height: 300))),
          _page(img.encodePng(img.Image(width: 300, height: 600)), dpiX: 300),
        ];
        final processed = [
          for (var i = 0; i < pages.length; i++)
            await processPage(pages[i], directory: dir, index: i),
        ];
        final pdf = await buildPdf(processed);
        expect(String.fromCharCodes(pdf), startsWith('%PDF'));
        // points = pixels * 72 / DPI: 850@100 = 612, 1100@200 = 396.
        expect(_mediaBoxSizes(pdf), [612, 396, 432, 216, 72, 432]);
      },
    );
  });

  group('supported payloads', () {
    final source = _gradient(64, 32);

    for (final entry in {
      'jpeg': img.encodeJpg(source, quality: 100),
      'png': img.encodePng(source),
      'tiff': img.encodeTiff(source),
      'bmp': img.encodeBmp(source),
      'dib': _dib(source),
    }.entries) {
      test('${entry.key} decodes even when the format says jfif', () async {
        final out = await process(_page(entry.value, format: 'jfif'));
        expect(out.width, 64);
        expect(out.height, 32);
        expect(out.getPixel(0, 5).r, lessThan(20));
        expect(out.getPixel(63, 5).r, greaterThan(235));
      });
    }

    test('raw gray uses the stride and ignores row padding', () async {
      final raw = Uint8List(12 * 3)..fillRange(0, 36, 255);
      for (var y = 0; y < 3; y++) {
        raw.fillRange(y * 12, y * 12 + 10, y == 1 ? 0 : 255);
        raw.fillRange(y * 12 + 10, y * 12 + 12, 128);
      }
      final out = await process(_page(raw, width: 10, lines: 3, stride: 12));
      expect([out.width, out.height], [10, 3]);
      expect(out.getPixel(9, 1).r, lessThan(10));
      expect(out.getPixel(9, 0).r, greaterThan(245));
    });

    test('raw RGB keeps the R, G, B channel order', () async {
      final raw = Uint8List(4 * 2 * 3);
      for (var i = 0; i < 8; i++) {
        raw[i * 3] = 255; // red
      }
      final out = await process(
        _page(raw, colorMode: 'RGB24', width: 4, lines: 2, stride: 12),
      );
      final p = out.getPixel(1, 1);
      expect(p.r, greaterThan(200));
      expect(p.g, lessThan(60));
      expect(p.b, lessThan(60));
    });
  });

  group('corrupt payloads', () {
    final png = img.encodePng(_gradient(64, 32));
    final cases = <String, ScannedPage>{
      'truncated png': _page(png.sublist(0, png.length ~/ 2)),
      'random bytes': _page(List.generate(200, (i) => (i * 37 + 11) & 0xff)),
      'empty': _page(const <int>[]),
      'truncated jpeg': _page(img.encodeJpg(_gradient(64, 32)).sublist(0, 100)),
      'raw too short': _page(Uint8List(10), width: 10, lines: 3, stride: 12),
      'raw stride too small': _page(
        Uint8List(100),
        width: 10,
        lines: 3,
        stride: 8,
      ),
      'raw unsupported mode': _page(
        Uint8List(100),
        colorMode: 'BlackAndWhite1',
        width: 10,
        lines: 3,
        stride: 12,
      ),
      'zero requested DPI': _page(png, dpiX: 0, dpiY: 0, resolution: 0),
      'negative requested DPI': _page(
        png,
        dpiX: -1,
        dpiY: -1,
        resolution: -100,
      ),
    };
    for (final entry in cases.entries) {
      test(entry.key, () {
        expect(
          processPage(entry.value, directory: dir, index: 0),
          throwsA(isA<ImageDecodeException>()),
        );
      });
    }
  });

  test('the pixel limit rejects a well-formed oversized PNG', () {
    expect(
      processPage(_page(_pngHeader(20000, 20000)), directory: dir, index: 0),
      throwsA(
        isA<ImageDecodeException>().having(
          (e) => e.message,
          'message',
          contains('megapixels'),
        ),
      ),
    );
  });

  test('a nonpositive final DPI falls back to the requested DPI', () {
    final zero = _page(const [0], dpiX: 0, dpiY: 0);
    final negative = _page(const [0], dpiX: -100, dpiY: 200);
    expect([zero.dpiX, zero.dpiY], [150, 150]);
    expect([negative.dpiX, negative.dpiY], [150, 200]);
  });

  test(
    'raw gray that starts like a TIFF byte order uses the raw path',
    () async {
      final raw = Uint8List(12 * 3)..fillRange(0, 36, 0x49);
      final out = await process(_page(raw, width: 10, lines: 3, stride: 12));
      expect([out.width, out.height], [10, 3]);
    },
  );

  test('a bare DIB with a short palette keeps its pixel offset', () async {
    // An 8-bit DIB with a 2-entry palette, written by hand.
    final w = 4, h = 2, stride = 4;
    final d = ByteData(40 + 2 * 4 + stride * h)
      ..setUint32(0, 40, Endian.little)
      ..setInt32(4, w, Endian.little)
      ..setInt32(8, h, Endian.little)
      ..setUint16(12, 1, Endian.little)
      ..setUint16(14, 8, Endian.little)
      ..setUint32(20, stride * h, Endian.little)
      ..setUint32(32, 2, Endian.little)
      // Palette: index 0 black, index 1 white (B, G, R, 0).
      ..setUint32(44, 0x00ffffff, Endian.little);
    final pixels = d.buffer.asUint8List(48);
    pixels.fillRange(0, stride * h, 1);
    final out = await process(_page(d.buffer.asUint8List()));
    expect([out.width, out.height], [4, 2]);
    expect(_mean(out), greaterThan(250));
  });

  group('tonal controls', () {
    test('neutral defaults pass a JPEG through unchanged', () async {
      final jpeg = Uint8List.fromList(img.encodeJpg(_gradient(64, 32)));
      final out = await processPage(
        _page(jpeg, format: 'jfif'),
        directory: dir,
        index: 0,
      );
      expect(out.isJpeg, isTrue);
      expect(await out.file.readAsBytes(), jpeg);
    });

    test('a non-neutral adjustment re-encodes the JPEG', () async {
      final jpeg = Uint8List.fromList(img.encodeJpg(_gradient(64, 32)));
      final out = await processPage(
        _page(jpeg),
        directory: dir,
        index: 0,
        tonal: const TonalAdjustment(contrast: 1.5),
      );
      expect(out.isJpeg, isFalse);
      expect(await out.file.readAsBytes(), isNot(jpeg));
    });

    test('brightness raises and lowers the mean luminance', () async {
      final png = img.encodePng(_gradient(64, 32));
      final base = _mean(await process(_page(png)));
      Future<double> mean(double b) async {
        final out = await processPage(
          _page(png),
          directory: dir,
          index: 1,
          tonal: TonalAdjustment(brightness: b),
        );
        return _mean(img.decodeJpg(await out.file.readAsBytes())!);
      }

      expect(await mean(0.2), greaterThan(base + 10));
      expect(await mean(-0.2), lessThan(base - 10));
    });

    test('higher contrast separates the text and background peaks', () async {
      // Synthetic text: dark strokes (90) on a light background (170).
      final text = img.Image(width: 120, height: 60);
      img.fill(text, color: img.ColorRgb8(170, 170, 170));
      for (var y = 10; y < 50; y += 8) {
        img.fillRect(
          text,
          x1: 10,
          y1: y,
          x2: 110,
          y2: y + 3,
          color: img.ColorRgb8(90, 90, 90),
        );
      }
      final png = img.encodePng(text);

      Future<int> separation(double contrast) async {
        final out = await processPage(
          _page(png),
          directory: dir,
          index: 2,
          tonal: TonalAdjustment(contrast: contrast),
        );
        final image = img.decodeJpg(await out.file.readAsBytes())!;
        final hist = List.filled(256, 0);
        for (final p in image) {
          hist[p.r.toInt()]++;
        }
        var dark = 0;
        var light = 0;
        for (var i = 0; i < 256; i++) {
          if (i < 130 && hist[i] > hist[dark]) dark = i;
          if (i >= 130 && hist[i] > hist[light]) light = i;
        }
        return light - dark;
      }

      final neutral = await separation(1);
      final stronger = await separation(1.5);
      expect(neutral, closeTo(80, 8));
      expect(stronger, greaterThan(neutral + 20));
    });

    test('a 16-bit PNG accepts a tonal adjustment', () async {
      final wide = img.Image(width: 8, height: 8, format: img.Format.uint16);
      for (final p in wide) {
        p.setRgb(40000, 40000, 40000);
      }
      final out = await processPage(
        _page(img.encodePng(wide)),
        directory: dir,
        index: 0,
        tonal: const TonalAdjustment(contrast: 1.5),
      );
      expect(out.isJpeg, isFalse);
    });

    test('out-of-range values are rejected', () {
      final png = img.encodePng(_gradient(8, 8));
      for (final t in const [
        TonalAdjustment(brightness: 1.5),
        TonalAdjustment(brightness: -1.5),
        TonalAdjustment(contrast: -1),
        TonalAdjustment(contrast: 5),
      ]) {
        expect(
          processPage(_page(png), directory: dir, index: 0, tonal: t),
          throwsA(isA<ArgumentError>()),
        );
      }
    });
  });

  test('pages are written into the given directory', () async {
    final out = await processPage(
      _page(img.encodePng(_gradient(8, 8))),
      directory: dir,
      index: 7,
    );
    expect(out.file.parent.path, dir.path);
    expect(out.widthPx, 8);
  });
}
