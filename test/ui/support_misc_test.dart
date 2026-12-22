import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/document/document.dart';
import 'package:share_plus/share_plus.dart';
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

  group('saveFileAtomically', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('export-test-'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('writes the file and leaves no temporary file', () async {
      final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
      final dst = '${dir.path}/out.pdf';
      File(dst).writeAsStringSync('old');
      await saveFileAtomically(src, dst);
      expect(File(dst).readAsStringSync(), 'new');
      expect(File('$dst.part').existsSync(), isFalse);
    });

    test('a failed copy keeps the existing file', () async {
      final dst = '${dir.path}/out.pdf';
      File(dst).writeAsStringSync('old');
      await expectLater(
        saveFileAtomically(File('${dir.path}/missing.pdf'), dst),
        throwsA(isA<FileSystemException>()),
      );
      expect(File(dst).readAsStringSync(), 'old');
      expect(File('$dst.part').existsSync(), isFalse);
    });

    test('never touches a .part file that belongs to the user', () async {
      final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
      final dst = '${dir.path}/out.pdf';
      final mine = File('$dst.part')..writeAsStringSync('mine');
      await saveFileAtomically(src, dst);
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
        await saveFileAtomically(src, dst.path, backupRoot: backups);
        expect(dst.readAsStringSync(), 'new');
        expect(locked.listSync(), hasLength(1));
        expect(backups.listSync(), isEmpty);
      }, skip: root);

      test('a new target fails and leaves nothing behind', () async {
        final src = File('${dir.path}/src.pdf')..writeAsStringSync('new');
        lock();
        await expectLater(
          saveFileAtomically(
            src,
            '${locked.path}/out.pdf',
            backupRoot: backups,
          ),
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
          saveFileAtomically(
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
          await saveFileAtomically(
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
      final exporter = SaveDialogExporter(pickPath: (_, _) async => null);
      final result = await exporter.export(
        [File('${dir.path}/none')],
        format: ExportFormat.pdf,
        names: const ['scan.pdf'],
      );
      expect(result, isA<ExportDismissed>());
    });

    group('dialog exporter', () {
      File made(String name, String text) =>
          File('${dir.path}/$name')..writeAsStringSync(text);

      test(
        'one file goes to the chosen path with the name and format',
        () async {
          final src = made('src.png', 'png-bytes');
          final out = '${dir.path}/chosen.png';
          String? askedName;
          ExportFormat? askedFormat;
          final exporter = SaveDialogExporter(
            pickPath: (name, format) async {
              askedName = name;
              askedFormat = format;
              return out;
            },
          );
          final result = await exporter.export(
            [src],
            format: ExportFormat.png,
            names: const ['scan.png'],
          );
          expect(askedName, 'scan.png');
          expect(askedFormat, ExportFormat.png);
          expect((result as ExportDone).where, out);
          expect(File(out).readAsStringSync(), 'png-bytes');
        },
      );

      test('several files go into the folder and never overwrite', () async {
        final out = Directory('${dir.path}/out')..createSync();
        File('${out.path}/scan 1.png').writeAsStringSync('old');
        File('${out.path}/scan 1 (2).png').writeAsStringSync('old2');
        final a = made('a', 'A');
        final b = made('b', 'B');
        final exporter = SaveDialogExporter(
          pickDirectory: () async => out.path,
        );
        final result = await exporter.export(
          [a, b],
          format: ExportFormat.png,
          names: const ['scan 1.png', 'scan 2.png'],
        );
        expect((result as ExportDone).where, out.path);
        expect(File('${out.path}/scan 1.png').readAsStringSync(), 'old');
        expect(File('${out.path}/scan 1 (2).png').readAsStringSync(), 'old2');
        expect(File('${out.path}/scan 1 (3).png').readAsStringSync(), 'A');
        expect(File('${out.path}/scan 2.png').readAsStringSync(), 'B');
        expect(
          out.listSync().map((e) => e.path).where((p) => p.endsWith('.part')),
          isEmpty,
        );
      });

      test('a dismissed folder panel saves nothing', () async {
        final exporter = SaveDialogExporter(pickDirectory: () async => null);
        final result = await exporter.export(
          [made('a', 'A'), made('b', 'B')],
          format: ExportFormat.jpeg,
          names: const ['a.jpg', 'b.jpg'],
        );
        expect(result, isA<ExportDismissed>());
      });

      test('a dismissed save panel returns dismissed', () async {
        final exporter = SaveDialogExporter(pickPath: (_, _) async => null);
        final result = await exporter.export(
          [made('a', 'A')],
          format: ExportFormat.jpeg,
          names: const ['a.jpg'],
        );
        expect(result, isA<ExportDismissed>());
      });

      test(
        'a partial failure reports the failed name and saved count',
        () async {
          final out = Directory('${dir.path}/out2')..createSync();
          final exporter = SaveDialogExporter(
            pickDirectory: () async => out.path,
          );
          final a = made('a', 'A');
          final missing = File('${dir.path}/missing');
          try {
            await exporter.export(
              [a, missing, a],
              format: ExportFormat.png,
              names: const ['one.png', 'two.png', 'three.png'],
            );
            fail('expected ExportFailure');
          } on ExportFailure catch (e) {
            expect(e.failedName, 'two.png');
            expect(e.savedCount, 1);
            expect(e.cause, isA<FileSystemException>());
          }
          expect(File('${out.path}/one.png').existsSync(), isTrue);
          expect(File('${out.path}/two.png').existsSync(), isFalse);
        },
      );

      test(
        'a single-file failure is an ExportFailure with zero saved',
        () async {
          final exporter = SaveDialogExporter(
            pickPath: (_, _) async => '${dir.path}/out.pdf',
          );
          await expectLater(
            exporter.export(
              [File('${dir.path}/missing')],
              format: ExportFormat.pdf,
              names: const ['scan.pdf'],
            ),
            throwsA(
              isA<ExportFailure>()
                  .having((e) => e.savedCount, 'savedCount', 0)
                  .having((e) => e.failedName, 'failedName', 'scan.pdf'),
            ),
          );
        },
      );
    });

    group('share exporter files', () {
      test(
        'shares all files with names and the MIME type of the format',
        () async {
          final params = <ShareParams>[];
          final exporter = ShareSheetExporter(
            share: (p) async {
              params.add(p);
              return ShareResult('x', ShareResultStatus.success);
            },
          );
          final result = await exporter.export(
            [File('${dir.path}/a'), File('${dir.path}/b')],
            format: ExportFormat.jpeg,
            names: const ['s 1.jpg', 's 2.jpg'],
          );
          expect(result, isA<ExportDone>());
          expect(params.single.files!.map((f) => f.mimeType), [
            'image/jpeg',
            'image/jpeg',
          ]);
          expect(params.single.fileNameOverrides, ['s 1.jpg', 's 2.jpg']);
        },
      );

      test('a share error becomes an ExportFailure', () async {
        final exporter = ShareSheetExporter(share: (_) async => throw 'boom');
        await expectLater(
          exporter.export(
            [File('${dir.path}/a')],
            format: ExportFormat.png,
            names: const ['a.png'],
          ),
          throwsA(isA<ExportFailure>()),
        );
      });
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
