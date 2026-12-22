import 'dart:io';
import 'dart:isolate';

import 'package:image/image.dart' as img;

import 'pdf_document.dart';

/// The file formats the app exports.
enum ExportFormat {
  pdf('pdf', 'application/pdf'),
  png('png', 'image/png'),
  jpeg('jpg', 'image/jpeg');

  const ExportFormat(this.extension, this.mimeType);

  /// The file extension without a dot.
  final String extension;
  final String mimeType;
}

/// Writes one image file per page into [directory] and returns the files.
///
/// One page gets `<baseName>.<ext>`; several pages get `<baseName> <n>.<ext>`
/// with n from 1. Each page is rotated by its `quarterTurns`. Pages are
/// encoded one by one in a single isolate to bound memory.
Future<List<File>> encodePages(
  List<ProcessedPage> pages, {
  required ExportFormat format,
  int jpegQuality = 90,
  required Directory directory,
  required String baseName,
}) async {
  if (format == ExportFormat.pdf) {
    throw ArgumentError.value(format, 'format', 'PDF is not an image format');
  }
  final quality = jpegQuality.clamp(1, 100);
  final inputs = [for (final p in pages) (p.file.path, p.quarterTurns)];
  final dir = directory.path;
  final ext = format.extension;
  final jpeg = format == ExportFormat.jpeg;
  return await Isolate.run(() {
    final out = <File>[];
    for (var i = 0; i < inputs.length; i++) {
      var image = img.decodeJpg(File(inputs[i].$1).readAsBytesSync());
      if (image == null) {
        throw ImageDecodeException('invalid stored page');
      }
      if (inputs[i].$2 != 0) {
        image = img.copyRotate(image, angle: inputs[i].$2 * 90);
      }
      final bytes = jpeg
          ? img.encodeJpg(image, quality: quality)
          : img.encodePng(image);
      final name = inputs.length == 1 ? baseName : '$baseName ${i + 1}';
      out.add(File('$dir/$name.$ext')..writeAsBytesSync(bytes));
    }
    return out;
  });
}
