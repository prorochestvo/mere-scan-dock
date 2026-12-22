import 'dart:typed_data';

import 'package:image/image.dart' as img;

const _width = 850;
const _height = 1100;

/// A synthetic page: gradient, border, and the page number. No real content.
img.Image _page(int page) {
  final image = img.Image(width: _width, height: _height);
  for (var y = 0; y < _height; y++) {
    final v = 255 - (y * 160 ~/ _height);
    for (var x = 0; x < _width; x++) {
      image.setPixelRgb(x, y, v, v, 255 - (x * 80 ~/ _width));
    }
  }
  img.drawRect(
    image,
    x1: 20,
    y1: 20,
    x2: _width - 21,
    y2: _height - 21,
    color: img.ColorRgb8(0, 0, 0),
    thickness: 6,
  );
  img.drawString(
    image,
    'PAGE $page',
    font: img.arial48,
    x: 60,
    y: 60,
    color: img.ColorRgb8(0, 0, 0),
  );
  return image;
}

Uint8List syntheticJpeg(int page) =>
    Uint8List.fromList(img.encodeJpg(_page(page)));

/// A full top-down BMP file, the shape the HP M125nw returns for the `dib`
/// format: negative `biHeight`, 8-bit with a 256-entry gray palette for
/// `Grayscale8`, 24-bit for `RGB24`.
Uint8List syntheticBmp(int page, {String colorMode = 'Grayscale8'}) {
  final image = _page(page);
  final gray = colorMode != 'RGB24';
  final bpp = gray ? 8 : 24;
  final paletteSize = gray ? 1024 : 0;
  final stride = ((_width * bpp + 31) ~/ 32) * 4;
  final offset = 14 + 40 + paletteSize;
  final out = ByteData(offset + stride * _height);
  out
    ..setUint8(0, 0x42)
    ..setUint8(1, 0x4d)
    ..setUint32(2, out.lengthInBytes, Endian.little)
    ..setUint32(10, offset, Endian.little)
    ..setUint32(14, 40, Endian.little)
    ..setInt32(18, _width, Endian.little)
    ..setInt32(22, -_height, Endian.little)
    ..setUint16(26, 1, Endian.little)
    ..setUint16(28, bpp, Endian.little)
    ..setUint32(34, stride * _height, Endian.little)
    ..setUint32(46, gray ? 256 : 0, Endian.little);
  if (gray) {
    for (var i = 0; i < 256; i++) {
      out.setUint32(54 + i * 4, (i << 16) | (i << 8) | i, Endian.little);
    }
  }
  for (var y = 0; y < _height; y++) {
    var o = offset + y * stride;
    for (var x = 0; x < _width; x++) {
      final p = image.getPixel(x, y);
      if (gray) {
        out.setUint8(o++, p.luminance.round());
      } else {
        out
          ..setUint8(o++, p.b.toInt())
          ..setUint8(o++, p.g.toInt())
          ..setUint8(o++, p.r.toInt());
      }
    }
  }
  return out.buffer.asUint8List();
}

/// A bare 24-bit DIB: a BMP file without its 14-byte file header.
Uint8List syntheticDib(int page) =>
    Uint8List.fromList(img.encodeBmp(_page(page)).sublist(14));
