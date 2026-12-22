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
    resolution: 150,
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

List<double> _mediaBoxSizes(Uint8List pdf) => [
  for (final m in RegExp(
    r'/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)\s*\]',
  ).allMatches(String.fromCharCodes(pdf))) ...[
    double.parse(m[1]!),
    double.parse(m[2]!),
  ],
];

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

Uint8List _pngHeader(int w, int h) {
  final real = img.encodePng(img.Image(width: 2, height: 2));
  final out = Uint8List.fromList(real);
  ByteData.sublistView(out)
    ..setUint32(16, w)
    ..setUint32(20, h);
  return out;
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
      'zero dpiX': _page(png, dpiX: 0),
      'negative dpiX': _page(png, dpiX: -100),
      'zero dpiY': _page(png, dpiY: 0),
      'negative dpiY': _page(png, dpiY: -100),
      'over 100 megapixels': _page(_pngHeader(20000, 20000)),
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
