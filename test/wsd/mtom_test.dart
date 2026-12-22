import 'dart:convert';
import 'dart:io';
import 'dart:math';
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

  test('folded headers are unfolded', () {
    final parts = parseMultipart(
      body(
        '--b1\r\nContent-ID:\r\n <a@b>\r\nContent-Type: text/plain;\r\n'
        '\tcharset=utf-8\r\n\r\nx\r\n--b1--\r\n',
      ),
      type,
    );
    expect(parts.single.contentId, 'a@b');
    expect(parts.single.contentType, 'text/plain; charset=utf-8');
  });

  group('readMtom', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('mtom_test'));
    tearDown(() => tmp.deleteSync(recursive: true));

    final payload = Uint8List.fromList([
      for (var i = 0; i < 5000; i++) (i * 7) % 256,
      ...latin1.encode('\r\n--b'),
    ]);
    final wire = BytesBuilder()
      ..add(body('preamble\r\n--b1\r\nContent-ID: <root>\r\n\r\n<xml/>'))
      ..add(body('\r\n--b1\r\nContent-ID: <img>\r\n\r\n'))
      ..add(payload)
      ..add(body('\r\n--b1--\r\n'));
    final bytes = wire.takeBytes();

    Stream<List<int>> chunks(int Function() size) async* {
      var i = 0;
      while (i < bytes.length) {
        final n = min(size(), bytes.length - i);
        yield bytes.sublist(i, i + n);
        i += n;
      }
    }

    test('1-byte chunks split every boundary', () async {
      final r = await readMtom(chunks(() => 1), type, tempDir: tmp);
      expect(latin1.decode(r.root), '<xml/>');
      expect(r.takeByCid('cid:img').file.readAsBytesSync(), payload);
      expect(tmp.listSync(), hasLength(1));
    });

    test('random chunk sizes', () async {
      final rnd = Random(3);
      for (var k = 0; k < 20; k++) {
        final r = await readMtom(
          chunks(() => 1 + rnd.nextInt(300)),
          type,
          tempDir: tmp,
        );
        expect(r.takeByCid('img').file.readAsBytesSync(), payload);
        r.dispose();
      }
      expect(tmp.listSync(), isEmpty);
    });

    test('a stream cut anywhere is rejected and leaves no file', () async {
      for (final cut in [10, 60, 200, 3000, bytes.length - 3]) {
        await expectLater(
          readMtom(Stream.value(bytes.sublist(0, cut)), type, tempDir: tmp),
          throwsA(isA<WsdProtocolException>()),
        );
        expect(tmp.listSync(), isEmpty);
      }
    });

    test('an oversized root part is rejected', () async {
      await expectLater(
        readMtom(Stream.value(bytes), type, tempDir: tmp, maxRootBytes: 3),
        throwsA(isA<WsdProtocolException>()),
      );
    });
  });
}
