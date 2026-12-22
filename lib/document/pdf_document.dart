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

/// Decodes [pages] and returns a PDF with one page per scan, in order.
///
/// The page size comes from the pixel count and the effective resolution:
/// points = pixels × 72 / DPI.
Future<Uint8List> buildPdf(List<ScannedPage> pages) async {
  final doc = pw.Document();
  for (final page in pages) {
    img.Image? decoded;
    try {
      decoded = img.decodeImage(Uint8List.fromList(page.bytes));
    } on Object {
      decoded = null; // decoders throw range errors on corrupt data
    }
    if (decoded == null) {
      throw ImageDecodeException(
        'format ${page.job.format ?? page.settings.format}, '
        'content type ${page.contentType}, ${page.bytes.length} bytes',
      );
    }
    final isJpeg =
        page.bytes.length > 2 && page.bytes[0] == 0xff && page.bytes[1] == 0xd8;
    final jpeg = isJpeg
        ? Uint8List.fromList(page.bytes)
        : img.encodeJpg(decoded, quality: 90);
    final w = decoded.width * 72 / page.dpiX;
    final h = decoded.height * 72 / page.dpiY;
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(w, h),
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.Image(pw.MemoryImage(jpeg), fit: pw.BoxFit.fill),
      ),
    );
  }
  return doc.save();
}
