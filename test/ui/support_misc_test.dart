import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/document/document.dart';
import 'package:merescandock/trace.dart';
import 'package:merescandock/ui/export.dart';
import 'package:merescandock/ui/messages.dart';
import 'package:merescandock/wsd/wsd.dart';

void main() {
  group('describeError', () {
    test('every ScanFailure has its own non-empty message', () {
      final failures = <ScanFailure>[
        const ScannerBusy(),
        const InvalidScanArguments('x'),
        const FormatNotSupported('x'),
        const JobNotFound('x'),
        const ScannerTemporaryError('x'),
        const ScannerFault('x'),
        const UnknownJobOutcome('x'),
        const ScanCancelled(),
        const ScanTimeout('a wait'),
        const ScanTransportFailure('x'),
      ];
      final texts = failures.map(describeError).toSet();
      expect(texts, hasLength(failures.length));
      expect(describeError(const UnknownJobOutcome('x')), contains('Check'));
    });
    test('other errors', () {
      expect(describeError(WsdProtocolException('x')), contains('WS-Scan'));
      expect(describeError(ImageDecodeException('x')), contains('Scan it'));
      expect(describeError(const FormatException('bad')), 'bad');
    });
  });

  group('savePdfAtomically', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('export-test-'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('writes the file and leaves no temporary file', () async {
      final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
      final dst = '${dir.path}/out.pdf';
      File(dst).writeAsStringSync('old');
      await savePdfAtomically(src, dst);
      expect(File(dst).readAsStringSync(), 'new');
      expect(File('$dst.part').existsSync(), isFalse);
    });

    test('a failed copy keeps the existing file', () async {
      final dst = '${dir.path}/out.pdf';
      File(dst).writeAsStringSync('old');
      await expectLater(
        savePdfAtomically(File('${dir.path}/missing.pdf'), dst),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(dst).readAsStringSync(), 'old');
      expect(File('$dst.part').existsSync(), isFalse);
    });

    test('the dialog exporter returns dismissed without a path', () async {
      final exporter = SaveDialogExporter(pickPath: (_) async => null);
      final result = await exporter.export(
        File('${dir.path}/none'),
        suggestedName: 'scan.pdf',
      );
      expect(result, isA<ExportDismissed>());
    });
  });

  group('DebugTrace', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('trace-test-'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('writes nothing when disabled (release build)', () async {
      expect(await DebugTrace.open(directory: dir, enabled: false), isNull);
      expect(dir.listSync(), isEmpty);
    });

    test('prunes the oldest files and keeps the new one', () async {
      final traces = Directory('${dir.path}/traces')..createSync();
      for (var i = 0; i < 15; i++) {
        File(
          '${traces.path}/wsd-2020-01-${(i + 10)}.log',
        ).writeAsStringSync('');
      }
      File('${traces.path}/other.txt').writeAsStringSync('');
      final trace = await DebugTrace.open(directory: dir, enabled: true);
      trace!('event', 'detail');
      final names = traces.listSync().map((e) => e.uri.pathSegments.last);
      expect(names.where((n) => n.startsWith('wsd-')), hasLength(10));
      expect(names, contains('other.txt'));
      expect(names, isNot(contains('wsd-2020-01-10.log')));
      expect(trace.file.readAsStringSync(), contains('event'));
    });
  });
}
