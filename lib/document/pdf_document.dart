import 'dart:io';
import 'dart:math' as math;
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
    this.quarterTurns = 0,
  }) : assert(quarterTurns >= 0 && quarterTurns <= 3);
  final File file;
  final int widthPx, heightPx, dpiX, dpiY;

  /// True when the file holds the scanner JPEG unchanged.
  final bool isJpeg;

  /// Clockwise quarter turns (0-3) applied on display and export. The stored
  /// JPEG does not change.
  final int quarterTurns;

  ProcessedPage copyWith({int? quarterTurns}) => ProcessedPage(
    file: file,
    widthPx: widthPx,
    heightPx: heightPx,
    dpiX: dpiX,
    dpiY: dpiY,
    isJpeg: isJpeg,
    quarterTurns: quarterTurns ?? this.quarterTurns,
  );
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
  var image = _decode(bytes, page);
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
img.Image _applyTone(img.Image source, TonalAdjustment tonal) {
  final image = source.format == img.Format.uint8 && !source.hasPalette
      ? source
      : source.convert(format: img.Format.uint8, numChannels: 3);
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

bool _starts(Uint8List b, List<int> sig) {
  if (b.length < sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (b[i] != sig[i]) return false;
  }
  return true;
}

/// Decodes an encoded payload after a header check of its dimensions.
img.Image _decodeEncoded(Uint8List data, img.Decoder decoder) {
  final info = decoder.startDecode(data);
  if (info == null) {
    throw ImageDecodeException('invalid image payload');
  }
  _guard(info.width, info.height);
  final image = decoder.decode(data);
  if (image == null) {
    throw ImageDecodeException('invalid image payload');
  }
  return image;
}

/// Sniffs the payload by its magic bytes; the advertised format is ignored.
img.Image _decode(Uint8List b, ScannedPage p) {
  if (_starts(b, const [0xff, 0xd8, 0xff])) {
    return _decodeEncoded(b, img.JpegDecoder());
  }
  if (_starts(b, const [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])) {
    return _decodeEncoded(b, img.PngDecoder());
  }
  if (_starts(b, const [0x49, 0x49, 0x2a, 0x00]) ||
      _starts(b, const [0x4d, 0x4d, 0x00, 0x2a])) {
    return _decodeEncoded(b, img.TiffDecoder());
  }
  if (_starts(b, const [0x42, 0x4d]) && b.length >= 54) {
    return _decodeEncoded(b, img.BmpDecoder());
  }
  final dib = _dibAsBmp(b);
  if (dib != null) return _decodeEncoded(dib, img.BmpDecoder());
  return _decodeRaw(b, p);
}

/// Adds a BMP file header to a bare DIB, or returns null if [b] is not one.
Uint8List? _dibAsBmp(Uint8List b) {
  if (b.length < 40) return null;
  final d = ByteData.sublistView(b);
  final h = d.getUint32(0, Endian.little);
  if (h != 40 && h != 108 && h != 124) return null;
  final planes = d.getUint16(12, Endian.little);
  final bits = d.getUint16(14, Endian.little);
  final compression = d.getUint32(16, Endian.little);
  final clrUsed = d.getUint32(32, Endian.little);
  if (planes != 1 || ![1, 4, 8, 16, 24, 32].contains(bits)) return null;
  final entries = clrUsed != 0 ? clrUsed : (bits <= 8 ? 1 << bits : 0);
  // BI_BITFIELDS (3) with a 40-byte header keeps three masks after it.
  final masks = h == 40 && compression == 3 ? 12 : 0;
  final offset = 14 + h + masks + entries * 4;
  if (offset - 14 > b.length) {
    throw ImageDecodeException('DIB header points past the payload');
  }
  final head = ByteData(14)
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, b.length + 14, Endian.little)
    ..setUint32(10, offset, Endian.little);
  return Uint8List.fromList([...head.buffer.asUint8List(), ...b]);
}

/// Reads raw rows by stride. Checks dimensions before any allocation.
img.Image _decodeRaw(Uint8List b, ScannedPage p) {
  final w = p.job.pixelsPerLine,
      h = p.job.numberOfLines,
      stride = p.job.bytesPerLine;
  if (w == null || h == null || stride == null || w <= 0 || h <= 0) {
    throw ImageDecodeException('unknown payload without raw dimensions');
  }
  _guard(w, h);
  final c = switch (p.settings.colorMode) {
    'Grayscale8' => 1,
    'RGB24' => 3,
    _ => throw ImageDecodeException(
      'unsupported raw color mode ${p.settings.colorMode}',
    ),
  };
  if (stride < w * c) {
    throw ImageDecodeException('raw stride is shorter than a row');
  }
  if (b.length < stride * h) {
    throw ImageDecodeException('raw payload is truncated');
  }
  final out = img.Image(width: w, height: h, numChannels: c);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * stride + x * c;
      if (c == 1) {
        out.setPixelR(x, y, b[i]);
      } else {
        out.setPixelRgb(x, y, b[i], b[i + 1], b[i + 2]);
      }
    }
  }
  return out;
}

/// The largest page the app decodes, in pixels.
const maxPagePixels = 100000000;

void _guard(int w, int h) {
  if (w * h > maxPagePixels) {
    throw ImageDecodeException('image exceeds 100 megapixels');
  }
}

/// Builds a PDF from processed pages in input order.
Future<Uint8List> buildPdf(List<ProcessedPage> pages) => Isolate.run(() {
  final doc = pw.Document();
  for (final p in pages) {
    final bytes = p.file.readAsBytesSync();
    final w = p.widthPx * 72 / p.dpiX;
    final h = p.heightPx * 72 / p.dpiY;
    final odd = p.quarterTurns.isOdd;
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(odd ? h : w, odd ? w : h),
        margin: pw.EdgeInsets.zero,
        build: (_) {
          final image = pw.Image(pw.MemoryImage(bytes), fit: pw.BoxFit.fill);
          if (p.quarterTurns == 0) return image;
          // PDF space is y-up, so a negative angle turns clockwise.
          return pw.Transform.rotateBox(
            angle: -p.quarterTurns * math.pi / 2,
            unconstrained: true,
            child: pw.SizedBox(width: w, height: h, child: image),
          );
        },
      ),
    );
  }
  return doc.save();
});
