import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/ui/scan_progress.dart';

void main() {
  late DateTime clock;
  ProgressEstimator make(int? expected) =>
      ProgressEstimator(expectedBytes: expected, now: () => clock);

  setUp(() => clock = DateTime(2026, 1, 1));

  test('starting before any byte call', () {
    expect(make(1000000).snapshot(), const ScanProgress(ScanStage.starting));
  });

  test('starting up to the 4 KB threshold, transferring above it', () {
    final e = make(1000000)..onBytes(0);
    expect(e.snapshot().stage, ScanStage.starting);
    e.onBytes(4096);
    expect(e.snapshot().stage, ScanStage.starting);
    clock = clock.add(const Duration(seconds: 10));
    e.onBytes(4097);
    expect(e.snapshot().stage, ScanStage.transferring);
    expect(e.snapshot().fraction, isNotNull);
  });

  test('unknown expected size gives transferring without estimate', () {
    final e = make(null)..onBytes(0);
    e.onBytes(50000);
    expect(e.snapshot(), const ScanProgress(ScanStage.transferring));
  });

  test('fraction and remaining follow the formula', () {
    final e = make(1000000)..onBytes(0);
    clock = clock.add(const Duration(seconds: 10));
    e.onBytes(250000);
    final s = e.snapshot();
    expect(s.fraction, 0.25);
    expect(s.remaining, const Duration(seconds: 30));
  });

  test('remaining has a 1 s floor', () {
    final e = make(1000000)..onBytes(0);
    clock = clock.add(const Duration(milliseconds: 10));
    e.onBytes(999000);
    expect(e.snapshot().remaining, const Duration(seconds: 1));
  });

  test('received at or above expected is finishing', () {
    final e = make(100000)..onBytes(0);
    e.onBytes(100000);
    expect(e.snapshot(), const ScanProgress(ScanStage.finishing));
    e.onBytes(120000);
    expect(e.snapshot().stage, ScanStage.finishing);
  });

  test('transferDone gives processing', () {
    final e = make(100000)..onBytes(0);
    e.onBytes(50000);
    e.transferDone();
    expect(e.snapshot(), const ScanProgress(ScanStage.processing));
  });

  test('value equality', () {
    expect(
      const ScanProgress(ScanStage.transferring, fraction: 0.5),
      const ScanProgress(ScanStage.transferring, fraction: 0.5),
    );
    expect(
      const ScanProgress(ScanStage.transferring, fraction: 0.5),
      isNot(const ScanProgress(ScanStage.transferring, fraction: 0.6)),
    );
    expect(
      const ScanProgress(ScanStage.starting).hashCode,
      const ScanProgress(ScanStage.starting).hashCode,
    );
  });

  group('formatProgress', () {
    test('seconds', () {
      expect(
        formatProgress(
          const ScanProgress(
            ScanStage.transferring,
            fraction: 0.46,
            remaining: Duration(milliseconds: 7600),
          ),
        ),
        '46% · about 8 s left',
      );
    });

    test('below 90 s stays in seconds, 90 s becomes minutes', () {
      String f(Duration d) => formatProgress(
        ScanProgress(ScanStage.transferring, fraction: 0.5, remaining: d),
      );
      expect(f(const Duration(seconds: 89)), '50% · about 89 s left');
      expect(f(const Duration(seconds: 90)), '50% · about 2 min left');
      expect(f(const Duration(seconds: 270)), '50% · about 5 min left');
    });

    test('stages without estimate', () {
      expect(
        formatProgress(const ScanProgress(ScanStage.starting)),
        'Starting the scan',
      );
      expect(
        formatProgress(const ScanProgress(ScanStage.transferring)),
        'Scanning',
      );
      expect(
        formatProgress(const ScanProgress(ScanStage.finishing)),
        'Finishing',
      );
      expect(
        formatProgress(const ScanProgress(ScanStage.processing)),
        'Processing the page',
      );
    });
  });

  group('scanTimeHint', () {
    test('measured settings', () {
      expect(scanTimeHint('Grayscale8', 150), 'about 10 s per page');
      expect(scanTimeHint('BlackAndWhite1', 300), 'about 9 s per page');
      expect(scanTimeHint('RGB24', 300), 'about 90 s per page');
      expect(scanTimeHint('RGB24', 600), 'about 4.5 min per page');
    });

    test('other settings give null', () {
      expect(scanTimeHint('RGB24', 150), isNull);
      expect(scanTimeHint('Grayscale8', 300), isNull);
      expect(scanTimeHint('Other', 150), isNull);
    });
  });
}
