import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../wsd/model.dart';

/// The payload cannot be decoded as an image.
class ImageDecodeException implements Exception {
  ImageDecodeException(this.message);
  final String message;
  @override
  String toString() => 'Cannot decode the scanned image: $message';
}

/// Client-side brightness and contrast values.
class TonalAdjustment {
  const TonalAdjustment({this.brightness = 0, this.contrast = 1});
  final double brightness;
  final double contrast;
  bool get isNeutral => brightness == 0 && contrast == 1;
}

/// A processed page stored in a temporary JPEG file.
class ProcessedPage {
  const ProcessedPage({
    required this.file,
    required this.widthPx,
    required this.heightPx,
    required this.dpiX,
    required this.dpiY,
    required this.isJpeg,
  });
  final File file;
  final int widthPx, heightPx, dpiX, dpiY;

  /// True when the file holds the scanner JPEG unchanged.
  final bool isJpeg;
}

/// Decodes and stores a page in [directory].
Future<ProcessedPage> processPage(
  ScannedPage page, {
  required Directory directory,
  required int index,
  TonalAdjustment tonal = const TonalAdjustment(),
}) async {
  if (tonal.brightness < -1 ||
      tonal.brightness > 1 ||
      tonal.contrast < 0 ||
      tonal.contrast > 4) {
    throw ArgumentError('Tonal values are outside their supported ranges');
  }
  if (page.dpiX <= 0 || page.dpiY <= 0) {
    throw ImageDecodeException('DPI must be positive');
  }
  await directory.create(recursive: true);
  try {
    return await Isolate.run(
      () => _process(page, directory.path, index, tonal),
    );
  } on ImageDecodeException {
    rethrow;
  } on Object catch (e) {
    throw ImageDecodeException('$e');
  }
}

ProcessedPage _process(
  ScannedPage page,
  String path,
  int index,
  TonalAdjustment tonal,
) {
  final bytes = Uint8List.fromList(page.bytes);
  final jpeg =
      bytes.length >= 3 &&
      bytes[0] == 255 &&
      bytes[1] == 216 &&
      bytes[2] == 255;
  if (jpeg && tonal.isNeutral) {
    final decoder = img.JpegDecoder();
    final info = decoder.startDecode(bytes);
    if (info == null) {
      throw ImageDecodeException('invalid JPEG');
    }
    _guard(info.width, info.height);
    if (decoder.decode(bytes) == null) {
      throw ImageDecodeException('invalid JPEG');
    }
    File('$path/page-$index.jpg').writeAsBytesSync(bytes);
    return ProcessedPage(
      file: File('$path/page-$index.jpg'),
      widthPx: info.width,
      heightPx: info.height,
      dpiX: page.dpiX,
      dpiY: page.dpiY,
      isJpeg: true,
    );
  }
  final data = _normalize(bytes, page);
  final decoder = img.findDecoderForData(data);
  if (decoder == null) {
    throw ImageDecodeException('unknown image payload');
  }
  final info = decoder.startDecode(data);
  if (info == null) {
    throw ImageDecodeException('invalid image payload');
  }
  _guard(info.width, info.height);
  var image = decoder.decode(data);
  if (image == null) {
    throw ImageDecodeException('invalid image payload');
  }
  if (!tonal.isNeutral) {
    image = _applyTone(image, tonal);
  }
  final out = Uint8List.fromList(img.encodeJpg(image, quality: 90));
  final file = File('$path/page-$index.jpg')..writeAsBytesSync(out);
  return ProcessedPage(
    file: file,
    widthPx: image.width,
    heightPx: image.height,
    dpiX: page.dpiX,
    dpiY: page.dpiY,
    isJpeg: false,
  );
}

/// Contrast pivots on mid-grey; brightness shifts by a fraction of full scale.
img.Image _applyTone(img.Image image, TonalAdjustment tonal) {
  final table = List<int>.generate(256, (v) {
    final x = (v - 128) * tonal.contrast + 128 + tonal.brightness * 255;
    return x.round().clamp(0, 255);
  });
  for (final p in image) {
    p
      ..r = table[p.r.toInt()]
      ..g = table[p.g.toInt()]
      ..b = table[p.b.toInt()];
  }
  return image;
}

Uint8List _normalize(Uint8List b, ScannedPage p) {
  if (b.length >= 2 && b[0] == 0x49 && b[1] == 0x49 ||
      b.length >= 2 && b[0] == 0x4d && b[1] == 0x4d) {
    return b;
  }
  if (b.length >= 2 && b[0] == 0x42 && b[1] == 0x4d) return b;
  if (b.length >= 4 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4e &&
      b[3] == 0x47) {
    return b;
  }
  if (b.length >= 3 && b[0] == 255 && b[1] == 216 && b[2] == 255) return b;
  if (b.length >= 40) {
    final h = ByteData.sublistView(b).getUint32(0, Endian.little);
    if ([40, 108, 124].contains(h)) {
      final bits = ByteData.sublistView(b).getUint16(14, Endian.little);
      final palette = bits <= 8 ? (1 << bits) * 4 : 0;
      final head = ByteData(14)
        ..setUint16(0, 0x4d42, Endian.little)
        ..setUint32(2, b.length + 14, Endian.little)
        ..setUint32(10, 14 + h + palette, Endian.little);
      return Uint8List.fromList([...head.buffer.asUint8List(), ...b]);
    }
  }
  final w = p.job.pixelsPerLine,
      h = p.job.numberOfLines,
      stride = p.job.bytesPerLine;
  if (w != null && h != null && stride != null && b.length >= stride * h) {
    final c = p.settings.colorMode == 'Grayscale8'
        ? 1
        : p.settings.colorMode == 'RGB24'
        ? 3
        : 0;
    if (c == 0) {
      throw ImageDecodeException(
        'unsupported raw color mode ${p.settings.colorMode}',
      );
    }
    if (stride < w * c) {
      throw ImageDecodeException('raw stride is shorter than a row');
    }
    final out = img.Image(width: w, height: h, numChannels: c);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = y * stride + x * c;
        if (c == 1) {
          out.setPixelRgb(x, y, b[i], b[i], b[i]);
        } else {
          out.setPixelRgb(x, y, b[i], b[i + 1], b[i + 2]);
        }
      }
    }
    return Uint8List.fromList(img.encodePng(out));
  }
  throw ImageDecodeException('unknown or truncated payload');
}

void _guard(int w, int h) {
  if (w * h > 100000000) {
    throw ImageDecodeException('image exceeds 100 megapixels');
  }
}

/// Builds a PDF from processed pages in input order.
Future<Uint8List> buildPdf(List<ProcessedPage> pages) => Isolate.run(() {
  final doc = pw.Document();
  for (final p in pages) {
    final bytes = p.file.readAsBytesSync();
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(
          p.widthPx * 72 / p.dpiX,
          p.heightPx * 72 / p.dpiY,
        ),
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Image(pw.MemoryImage(bytes), fit: pw.BoxFit.fill),
      ),
    );
  }
  return doc.save();
});
