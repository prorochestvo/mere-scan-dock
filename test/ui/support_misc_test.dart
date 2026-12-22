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
    test('the text depends on the operation', () {
      final protocol = WsdProtocolException('x');
      expect(describeError(protocol), contains('does not look like'));
      for (final c in [ErrorContext.scan, ErrorContext.save]) {
        expect(
          describeError(protocol, context: c),
          'The scanner sent an unexpected reply. Scan the page again.',
        );
      }
      const fs = FileSystemException('disk full');
      expect(
        describeError(fs, context: ErrorContext.save),
        contains('Choose another place'),
      );
      final scanText = describeError(fs, context: ErrorContext.scan);
      expect(scanText, contains('scanned page'));
      expect(scanText, isNot(contains('Choose')));
      expect(scanText, isNot(contains('save')));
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

    test('never touches a .part file that belongs to the user', () async {
      final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
      final dst = '${dir.path}/out.pdf';
      final mine = File('$dst.part')..writeAsStringSync('mine');
      await savePdfAtomically(src, dst);
      expect(File(dst).readAsStringSync(), 'new');
      expect(mine.readAsStringSync(), 'mine');
      expect(dir.listSync().map((e) => e.path), hasLength(3));
    });

    group('with a read-only directory', () {
      final root =
          Process.runSync('id', ['-u']).stdout.toString().trim() == '0';
      late Directory locked;
      late Directory backups;
      setUp(() {
        locked = Directory('${dir.path}/locked')..createSync();
        backups = Directory('${dir.path}/backups')..createSync();
      });
      void lock() {
        Process.runSync('chmod', ['0555', locked.path]);
        addTearDown(() => Process.runSync('chmod', ['0755', locked.path]));
      }

      test('an existing target is replaced by the direct copy', () async {
        final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
        final dst = File('${locked.path}/out.pdf')..writeAsStringSync('old');
        lock();
        await savePdfAtomically(src, dst.path, backupRoot: backups);
        expect(dst.readAsStringSync(), 'new');
        expect(locked.listSync(), hasLength(1));
        expect(backups.listSync(), isEmpty);
      }, skip: root);

      test('a new target fails and leaves nothing behind', () async {
        final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
        lock();
        await expectLater(
          savePdfAtomically(src, '${locked.path}/out.pdf', backupRoot: backups),
          throwsA(isA<FileSystemException>()),
        );
        expect(locked.listSync(), isEmpty);
        expect(backups.listSync(), isEmpty);
      }, skip: root);

      test('a mid-copy failure restores the original bytes', () async {
        final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
        final dst = File('${locked.path}/out.pdf')..writeAsStringSync('old');
        lock();
        await expectLater(
          savePdfAtomically(
            src,
            dst.path,
            backupRoot: backups,
            copy: (from, to) async {
              File(to).writeAsStringSync('ne'); // Half of the new bytes.
              throw const FileSystemException('disk full');
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(dst.readAsStringSync(), 'old');
        expect(locked.listSync(), hasLength(1));
        expect(backups.listSync(), isEmpty);
      }, skip: root);

      test('a failed restore keeps the backup and names it', () async {
        final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
        final dst = File('${locked.path}/out.pdf')..writeAsStringSync('old');
        lock();
        Object? error;
        try {
          await savePdfAtomically(
            src,
            dst.path,
            backupRoot: backups,
            copy: (from, to) async {
              File(to).writeAsStringSync('ne'); // Half of the new bytes.
              // Make the backup unreadable so the restore fails.
              Process.runSync('chmod', ['-R', '0000', backups.path]);
              throw const FileSystemException('disk full');
            },
          );
        } on FileSystemException catch (e) {
          error = e;
        }
        Process.runSync('chmod', ['-R', 'u+rwX', backups.path]);
        final kept = backups.listSync(recursive: true).whereType<File>();
        expect(kept, hasLength(1));
        expect(kept.single.readAsStringSync(), 'old');
        expect(error.toString(), contains(kept.single.path));
      }, skip: root);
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

    test('writes nothing when disabled', () async {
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
