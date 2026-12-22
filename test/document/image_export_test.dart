import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:merescandock/document/document.dart';
import 'package:merescandock/wsd/wsd.dart';

/// A 60x30 page: a red 10x10 block in the top-left corner on white.
img.Image _marked() {
  final image = img.Image(width: 60, height: 30);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  img.fillRect(
    image,
    x1: 0,
    y1: 0,
    x2: 10,
    y2: 10,
    color: img.ColorRgb8(255, 0, 0),
  );
  return image;
}

ScannedPage _scanned(List<int> bytes) => ScannedPage(
  job: const ScanJob(
    jobId: '1',
    jobToken: 't',
    resolutionX: 100,
    resolutionY: 100,
  ),
  settings: const ScanSettings(
    format: 'png',
    colorMode: 'RGB24',
    resolution: 100,
    width: 8500,
    height: 11000,
  ),
  contentType: 'image/png',
  bytes: bytes,
);

bool _isRed(img.Pixel p) => p.r > 180 && p.g < 90 && p.b < 90;

/// The corner that holds the red block: tl, tr, br or bl.
String _corner(img.Image image) {
  final w = image.width - 4, h = image.height - 4;
  final hits = {
    'tl': _isRed(image.getPixel(4, 4)),
    'tr': _isRed(image.getPixel(w, 4)),
    'br': _isRed(image.getPixel(w, h)),
    'bl': _isRed(image.getPixel(4, h)),
  };
  return hits.entries.singleWhere((e) => e.value).key;
}

/// The content stream of the first page, inflated.
String _contentStream(Uint8List pdf) {
  final text = String.fromCharCodes(pdf);
  for (final m in RegExp(r'stream\r?\n').allMatches(text)) {
    final end = text.indexOf('endstream', m.end);
    if (end < 0) continue;
    try {
      final s = String.fromCharCodes(
        ZLibCodec().decode(pdf.sublist(m.end, end)),
      );
      if (s.contains(' cm')) return s;
    } on FormatException {
      continue;
    }
  }
  fail('no content stream');
}

void main() {
  late Directory dir;
  late ProcessedPage page;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('export_test');
    final file = File('${dir.path}/src.jpg')
      ..writeAsBytesSync(img.encodeJpg(_marked(), quality: 100));
    page = ProcessedPage(
      file: file,
      widthPx: 60,
      heightPx: 30,
      dpiX: 72,
      dpiY: 72,
      isJpeg: true,
    );
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  group('ProcessedPage.copyWith', () {
    test('changes only the rotation', () {
      final turned = page.copyWith(quarterTurns: 2);
      expect(page.quarterTurns, 0);
      expect(turned.quarterTurns, 2);
      expect(turned.file, page.file);
      expect(turned.widthPx, 60);
      expect(page.copyWith().quarterTurns, 0);
    });
  });

  group('buildPdf rotation', () {
    // Where the image corner (0,0) lands on the page, clockwise turns.
    // Page 60x30 for even turns, 30x60 for odd turns.
    const expected = {
      0: (0.0, 0.0),
      1: (0.0, 60.0),
      2: (60.0, 30.0),
      3: (30.0, 0.0),
    };

    for (final turns in expected.keys) {
      test('quarterTurns $turns sizes the page and moves the corner', () async {
        final pdf = await buildPdf([page.copyWith(quarterTurns: turns)]);
        final odd = turns.isOdd;
        expect(
          RegExp(r'/MediaBox\s*\[\s*0 0 ([\d.]+) ([\d.]+)')
              .firstMatch(String.fromCharCodes(pdf))!
              .groups([1, 2])
              .map((v) => double.parse(v!)),
          odd ? [30.0, 60.0] : [60.0, 30.0],
        );
        final nums =
            RegExp(
                  r'(-?[\d.]+) (-?[\d.]+) (-?[\d.]+) (-?[\d.]+) '
                  r'(-?[\d.]+) (-?[\d.]+) cm',
                )
                .firstMatch(_contentStream(pdf))!
                .groups([1, 2, 3, 4, 5, 6])
                .map((v) => double.parse(v!))
                .toList();
        // The outer matrix maps the unrotated image box to the page.
        final (ex, ey) = expected[turns]!;
        expect(nums[4], closeTo(ex, 1e-6));
        expect(nums[5], closeTo(ey, 1e-6));
        // Turns 1 and 3: the x axis of the image points down / up.
        if (turns == 1) expect([nums[0], nums[1]], [0, -1]);
        if (turns == 3) expect([nums[0], nums[1]], [0, 1]);
      });
    }
  });

  group('encodePages', () {
    test('rejects PDF', () {
      expect(
        encodePages(
          [page],
          format: ExportFormat.pdf,
          directory: dir,
          baseName: 'x',
        ),
        throwsArgumentError,
      );
    });

    test('format getters', () {
      expect(ExportFormat.png.extension, 'png');
      expect(ExportFormat.jpeg.extension, 'jpg');
      expect(ExportFormat.pdf.mimeType, 'application/pdf');
      expect(ExportFormat.png.mimeType, 'image/png');
      expect(ExportFormat.jpeg.mimeType, 'image/jpeg');
    });

    for (final format in [ExportFormat.png, ExportFormat.jpeg]) {
      test('${format.name}: size and orientation per quarter turn', () async {
        const corners = ['tl', 'tr', 'br', 'bl'];
        for (var turns = 0; turns < 4; turns++) {
          final out = await encodePages(
            [page.copyWith(quarterTurns: turns)],
            format: format,
            directory: dir,
            baseName: 'p$turns',
          );
          expect(out.single.path, '${dir.path}/p$turns.${format.extension}');
          final image = img.decodeImage(out.single.readAsBytesSync())!;
          expect([
            image.width,
            image.height,
          ], turns.isOdd ? [30, 60] : [60, 30]);
          expect(_corner(image), corners[turns]);
        }
      });
    }

    test('names several pages from 1', () async {
      final out = await encodePages(
        [page, page.copyWith(quarterTurns: 1)],
        format: ExportFormat.png,
        directory: dir,
        baseName: 'Scan',
      );
      expect(out.map((f) => f.uri.pathSegments.last), [
        'Scan 1.png',
        'Scan 2.png',
      ]);
      expect(out.every((f) => f.existsSync()), isTrue);
    });

    test('quality changes the JPEG size and is clamped', () async {
      Future<int> size(int q) async {
        final out = await encodePages(
          [page],
          format: ExportFormat.jpeg,
          jpegQuality: q,
          directory: dir,
          baseName: 'q$q',
        );
        return out.single.lengthSync();
      }

      expect(await size(20), lessThan(await size(95)));
      expect(await size(-5), await size(1));
      expect(await size(500), await size(100));
    });

    test('accepts a page that processPage accepted', () async {
      final raw = img.encodePng(img.Image(width: 40, height: 20));
      final processed = await processPage(
        _scanned(raw),
        directory: dir,
        index: 0,
      );
      final out = await encodePages(
        [processed],
        format: ExportFormat.png,
        directory: dir,
        baseName: 'ok',
      );
      expect(img.decodePng(out.single.readAsBytesSync())!.width, 40);
    });
  });
}
