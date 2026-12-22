import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/document/document.dart';
import 'package:merescandock/ui/page_list.dart';

void main() {
  late Directory dir;
  late PageList list;
  var n = 0;

  ProcessedPage page() {
    final f = File('${dir.path}/p${n++}.jpg')..writeAsBytesSync([1]);
    return ProcessedPage(
      file: f,
      widthPx: 1,
      heightPx: 1,
      dpiX: 150,
      dpiY: 150,
      isJpeg: true,
    );
  }

  List<String> names() => [
    for (final p in list.snapshot()) p.file.uri.pathSegments.last,
  ];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('page-list-');
    list = PageList();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('add selects the new page', () {
    list
      ..add(page())
      ..add(page());
    expect(list.length, 2);
    expect(list.selected, 1);
  });

  test('select sets the index and ignores out-of-range values', () {
    list
      ..add(page())
      ..add(page())
      ..select(0);
    expect(list.selected, 0);
    list
      ..select(5)
      ..select(-1);
    expect(list.selected, 0);
  });

  test('reorder puts the page at the final index', () {
    for (var i = 0; i < 4; i++) {
      list.add(page());
    }
    final before = names();
    list.reorder(0, 2);
    expect(names(), [before[1], before[2], before[0], before[3]]);
    list.reorder(3, 0);
    expect(names(), [before[3], before[1], before[2], before[0]]);
    list.reorder(1, 1); // no-op
    expect(names(), [before[3], before[1], before[2], before[0]]);
    list.reorder(0, 3); // to the end
    expect(names(), [before[1], before[2], before[0], before[3]]);
  });

  test('selection follows the moved page and shifted pages', () {
    for (var i = 0; i < 4; i++) {
      list.add(page());
    }
    list.select(0);
    list.reorder(0, 2);
    expect(list.selected, 2);
    list.select(1);
    list.reorder(0, 3); // page at 0 goes to 3; selected page shifts to 0
    expect(list.selected, 0);
    list.reorder(3, 0); // selected page shifts to 1
    expect(list.selected, 1);
  });

  test('reorder ignores out-of-range indexes', () {
    list
      ..add(page())
      ..add(page());
    final before = names();
    list
      ..reorder(5, 0)
      ..reorder(0, 9)
      ..reorder(0, 2)
      ..reorder(-1, 0)
      ..reorder(0, -1);
    expect(names(), before);
  });

  test('rotate adds a quarter turn modulo 4', () {
    list.add(page());
    for (var i = 1; i <= 4; i++) {
      list.rotate(0);
      expect(list.snapshot().single.quarterTurns, i % 4);
    }
    list.rotate(3);
    expect(list.snapshot().single.quarterTurns, 0);
  });

  test('remove deletes the file and selects the next page', () {
    for (var i = 0; i < 3; i++) {
      list.add(page());
    }
    final removed = list.snapshot()[1].file;
    list
      ..select(1)
      ..remove(1);
    expect(removed.existsSync(), isFalse);
    expect(list.length, 2);
    expect(list.selected, 1);
  });

  test('remove of the last selected page selects the previous one', () {
    list
      ..add(page())
      ..add(page())
      ..remove(1);
    expect(list.selected, 0);
  });

  test('remove of the only page clears the selection', () {
    list
      ..add(page())
      ..remove(0);
    expect(list.selected, isNull);
    expect(list.isEmpty, isTrue);
  });

  test('remove before the selection keeps the same page selected', () {
    for (var i = 0; i < 3; i++) {
      list.add(page());
    }
    final keep = list.snapshot()[2].file;
    list.remove(0);
    expect(list.snapshot()[list.selected!].file, keep);
    list.select(0);
    list.remove(1);
    expect(list.selected, 0);
  });

  test('remove ignores out-of-range indexes', () {
    list.add(page());
    list
      ..remove(1)
      ..remove(-1);
    expect(list.length, 1);
  });

  test('remove ignores a file that is already gone', () {
    list.add(page());
    list.snapshot().single.file.deleteSync();
    list.remove(0);
    expect(list.isEmpty, isTrue);
  });

  test('clear deletes all files and the selection', () {
    list
      ..add(page())
      ..add(page());
    final files = [for (final p in list.snapshot()) p.file];
    list.clear();
    expect(list.isEmpty, isTrue);
    expect(list.selected, isNull);
    expect(files.any((f) => f.existsSync()), isFalse);
  });

  test('snapshot is unmodifiable and detached', () {
    list.add(page());
    final s = list.snapshot();
    expect(() => s.add(s.first), throwsUnsupportedError);
    list.add(page());
    expect(s.length, 1);
  });

  test('notifies on changes only', () {
    var calls = 0;
    list.addListener(() => calls++);
    list.add(page());
    expect(calls, 1);
    list.select(0); // already selected
    list.remove(9);
    expect(calls, 1);
    list.rotate(0);
    expect(calls, 2);
  });
}
