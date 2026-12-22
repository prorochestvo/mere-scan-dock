/// Stage of one scan, from the job creation to the stored page.
enum ScanStage { starting, transferring, finishing, processing }

/// The progress of one scan. [fraction] is in 0..1 and [remaining] is the
/// estimated time left. Both are null when the estimate is not known.
class ScanProgress {
  const ScanProgress(this.stage, {this.fraction, this.remaining});

  final ScanStage stage;
  final double? fraction;
  final Duration? remaining;

  @override
  bool operator ==(Object other) =>
      other is ScanProgress &&
      other.stage == stage &&
      other.fraction == fraction &&
      other.remaining == remaining;

  @override
  int get hashCode => Object.hash(stage, fraction, remaining);

  @override
  String toString() => 'ScanProgress($stage, $fraction, $remaining)';
}

/// Below this size the scanner has only sent the image header.
const int _headerBytes = 4096;

/// Turns byte counts and time into a [ScanProgress].
class ProgressEstimator {
  ProgressEstimator({required this.expectedBytes, required this.now});

  final int? expectedBytes;
  final DateTime Function() now;

  DateTime? _start;
  int _received = 0;
  bool _transferDone = false;

  /// Records the bytes received so far. The first call starts the clock.
  void onBytes(int received) {
    _start ??= now();
    _received = received;
  }

  /// Marks the end of the transfer. The page is processed after it.
  void transferDone() => _transferDone = true;

  ScanProgress snapshot() {
    if (_transferDone) return const ScanProgress(ScanStage.processing);
    final start = _start;
    if (start == null || _received <= _headerBytes) {
      return const ScanProgress(ScanStage.starting);
    }
    final expected = expectedBytes;
    if (expected == null || expected <= 0) {
      return const ScanProgress(ScanStage.transferring);
    }
    if (_received >= expected) return const ScanProgress(ScanStage.finishing);
    final elapsed = now().difference(start);
    var remaining = elapsed * ((expected - _received) / _received);
    if (remaining < const Duration(seconds: 1)) {
      remaining = const Duration(seconds: 1);
    }
    return ScanProgress(
      ScanStage.transferring,
      fraction: _received / expected,
      remaining: remaining,
    );
  }
}

/// Returns the status text for [progress].
String formatProgress(ScanProgress progress) {
  final fraction = progress.fraction;
  final remaining = progress.remaining;
  if (progress.stage == ScanStage.transferring &&
      fraction != null &&
      remaining != null) {
    final percent = (fraction * 100).floor();
    return '$percent% · about ${_formatRemaining(remaining)} left';
  }
  return switch (progress.stage) {
    ScanStage.starting => 'Starting the scan',
    ScanStage.transferring => 'Scanning',
    ScanStage.finishing => 'Finishing',
    ScanStage.processing => 'Processing the page',
  };
}

String _formatRemaining(Duration d) {
  final seconds = d.inMilliseconds / 1000;
  if (seconds < 90) return '${seconds.round()} s';
  return '${(seconds / 60).round()} min';
}

/// Returns the measured time per page for a setting, or null when unknown.
String? scanTimeHint(String colorMode, int dpi) {
  return switch ((colorMode, dpi)) {
    ('Grayscale8', 150) => 'about 10 s per page',
    ('BlackAndWhite1', 300) => 'about 9 s per page',
    ('RGB24', 300) => 'about 90 s per page',
    ('RGB24', 600) => 'about 4.5 min per page',
    _ => null,
  };
}
