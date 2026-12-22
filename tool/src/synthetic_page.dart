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

/// A full 8-bit grayscale BMP file, the shape the HP M125nw returns for
/// the `dib` format.
Uint8List syntheticBmp(int page) => Uint8List.fromList(
  img.encodeBmp(
    img
        .grayscale(_page(page))
        .convert(format: img.Format.uint8, numChannels: 1),
  ),
);

/// A bare 24-bit DIB: a BMP file without its 14-byte file header.
Uint8List syntheticDib(int page) =>
    Uint8List.fromList(img.encodeBmp(_page(page)).sublist(14));
