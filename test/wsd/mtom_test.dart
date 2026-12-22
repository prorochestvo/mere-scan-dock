import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/wsd/wsd.dart';

void main() {
  const type = 'multipart/related; boundary="b1"; type="application/xop+xml"';

  Uint8List body(String s) => Uint8List.fromList(latin1.encode(s));

  test('splits parts and resolves an URL-encoded cid', () {
    final parts = parseMultipart(
      body(
        '--b1\r\nContent-ID: <root>\r\n\r\n<xml/>\r\n'
        '--b1\r\nContent-ID: <a@b>\r\n\r\n\x00\r\n\xff\r\n--b1--\r\n',
      ),
      type,
    );
    expect(parts, hasLength(2));
    expect(findByCid(parts, 'cid:a%40b').body, [0, 13, 10, 255]);
  });

  test('a truncated part is rejected', () {
    expect(
      () => parseMultipart(body('--b1\r\nContent-ID: <x>\r\n\r\nabc'), type),
      throwsA(isA<WsdProtocolException>()),
    );
  });

  test('a missing boundary parameter is rejected', () {
    expect(
      () => parseMultipart(body('--b1--'), 'multipart/related'),
      throwsA(isA<WsdProtocolException>()),
    );
  });
}
