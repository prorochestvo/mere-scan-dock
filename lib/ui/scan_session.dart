import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../document/document.dart';
import '../trace.dart';
import '../wsd/wsd.dart';
import 'export.dart';
import 'messages.dart';
import 'page_list.dart';
import 'scan_progress.dart';
import 'scanner_controller.dart';
import 'scanner_store.dart';
import 'wakelock.dart';

/// What the session does now. Scan, Preview, Export and New Document run only
/// in `ready`;
/// Cancel runs only in `scanning`; Connect runs when no operation is busy.
enum SessionPhase { disconnected, connecting, ready, scanning, saving }

/// How often the session reads the progress estimate during a scan.
const progressInterval = Duration(milliseconds: 250);

/// The longest wait for `CancelJob` when the app leaves the foreground. iOS
/// can suspend the app at any moment.
const backgroundCancelBound = Duration(seconds: 2);

/// The platen resolutions whose full-size page the app can decode, ascending.
///
/// A resolution whose page exceeds [maxPagePixels] is hidden. When no
/// resolution fits, the lowest one stays so the user can still scan.
List<int> usableResolutions(ScannerCapabilities caps) {
  final fits = [
    for (final r in caps.resolutions)
      if (((caps.maxWidth * r + 999) ~/ 1000) *
              ((caps.maxHeight * r + 999) ~/ 1000) <=
          maxPagePixels)
        r,
  ];
  return fits.isEmpty ? [caps.resolutions.first] : fits;
}

/// The kind of scan that runs: a page for the document or a preview.
enum ScanKind { page, preview }

/// Which pages an image export writes. A PDF always holds all pages.
enum ExportScope { all, selected }

/// What the user chose in the export dialog.
class ExportOptions {
  const ExportOptions({
    required this.format,
    this.jpegQuality = 90,
    this.scope = ExportScope.all,
    required this.baseName,
  });

  final ExportFormat format;
  final int jpegQuality;
  final ExportScope scope;

  /// The file name without extension. The session removes path separators.
  final String baseName;
}

/// The problem with the scanner address [input], or null when it is valid
/// or empty. Accepts what [scannerEndpoint] accepts: `host`, `host:port`,
/// an IPv6 address, or an `http://` or `https://` URL.
String? addressProblem(String input) {
  if (input.trim().isEmpty) return null;
  try {
    scannerEndpoint(input);
    return null;
  } on FormatException catch (e) {
    return e.message;
  }
}

/// Returns [name] without `/`, `:` and `\`, trimmed. Empty becomes null.
String? sanitizeBaseName(String name) {
  final clean = name.replaceAll(RegExp(r'[/:\\]'), '-').trim();
  return clean.isEmpty ? null : clean;
}

/// Creates the client for a confirmed endpoint.
typedef ClientFactory =
    WsdClient Function(Uri endpoint, WsdTrace? trace, {String? pin});

/// Turns a scanned page into a stored page.
typedef PageProcessor =
    Future<ProcessedPage> Function(
      ScannedPage page, {
      required Directory directory,
      required int index,
      TonalAdjustment tonal,
    });

/// Everything the session takes from the platform.
class SessionDependencies {
  SessionDependencies({
    required this.exporter,
    ClientFactory? clientFactory,
    Future<Directory> Function()? tempRoot,
    Future<DebugTrace?> Function()? openTrace,
    PageProcessor? pageProcessor,
    ScreenWakelock? wakelock,
    DateTime Function()? now,
  }) : wakelock = wakelock ?? const PluginWakelock(),
       pageProcessor = pageProcessor ?? processPage,
       now = now ?? DateTime.now,
       clientFactory =
           clientFactory ??
           ((e, t, {pin}) => WsdClient(e, trace: t, pinnedDigest: pin)),
       tempRoot = tempRoot ?? getTemporaryDirectory,
       openTrace = openTrace ?? DebugTrace.open;

  final DocumentExporter exporter;
  final ClientFactory clientFactory;
  final Future<Directory> Function() tempRoot;
  final Future<DebugTrace?> Function() openTrace;
  final PageProcessor pageProcessor;
  final ScreenWakelock wakelock;
  final DateTime Function() now;
}

/// One document session: a connected scanner and the pages scanned so far.
///
/// Scanned pages live in a session directory under the temporary root. The
/// directory is deleted when a new document starts or the session is disposed.
class ScanSession extends ChangeNotifier {
  ScanSession(this._deps, this._controller) {
    _pages.addListener(_notify);
    _controller.lockReason = _lockReason;
    _controller.selectLockReason = _selectLockReason;
    _controller.sessionRowState = _rowState;
    _controller.addListener(_onControllerChanged);
    _boundId = _controller.selected?.id;
  }

  final SessionDependencies _deps;
  final ScannerController _controller;

  /// The id of the scanner this session is connected or connecting to.
  String? _boundId;

  /// Identifies the latest connection attempt. A result of an older attempt
  /// is ignored.
  int _connectToken = 0;

  /// The controller failure the status already shows.
  String? _reportedError;

  Future<void> _pendingConnect = Future.value();

  /// True after a connection attempt failed and until the next one starts.
  bool _connectFailed = false;

  SessionPhase _phase = SessionPhase.disconnected;
  String _status = 'Enter the scanner address, then connect.';
  bool _statusIsError = false;
  int _statusSerial = 0;
  ScannerCapabilities? _caps;
  String? _colorMode;
  int? _resolution;
  TonalAdjustment _tonal = const TonalAdjustment();
  final PageList _pages = PageList();
  ProcessedPage? _previewPage;
  ScanKind? _scanKind;
  ScanProgress? _progress;
  Timer? _progressTimer;
  String? _documentName;
  String? _host;

  WsdClient? _client;
  DebugTrace? _trace;
  Directory? _dir;

  /// The index of the next stored page. It never goes back, so no page file
  /// path repeats in one run (the image cache keys on the path).
  int _nextIndex = 0;
  bool _disposed = false;

  /// True while a scan or an export owns files under [_dir].
  bool _fileOperation = false;

  /// Set by [cancel]; covers the whole page operation, not only the request.
  bool _cancelRequested = false;

  /// True from the end of the transfer until the page is stored.
  bool _processing = false;
  TrustRequest? _trust;
  Object? _selectionOwner;
  Object? _pendingOwner;

  /// True when the current cancel came from the app leaving the foreground.
  bool _stoppedInBackground = false;

  /// The action that follows a local network error; null otherwise.
  _Retry? _retry;

  SessionPhase get phase => _phase;
  String get status => _status;
  bool get statusIsError => _statusIsError;

  /// Changes each time the status is set, also to the same text. A screen
  /// keys an error dismissal to it, so a repeated error shows again.
  int get statusSerial => _statusSerial;

  /// The address of the selected scanner as the user entered it; empty
  /// without a selection.
  String get address => _controller.selected?.address ?? '';
  ScannerCapabilities? get capabilities => _caps;
  String? get colorMode => _colorMode;
  int? get resolution => _resolution;

  /// The resolutions to offer: those with a page the app can decode.
  List<int> get resolutions {
    final caps = _caps;
    return caps == null ? const [] : usableResolutions(caps);
  }

  /// The measured time per page for the selected setting, or null.
  String? get timeHint {
    final mode = _colorMode;
    final dpi = _resolution;
    return mode == null || dpi == null ? null : scanTimeHint(mode, dpi);
  }

  /// The scanner name, else the host of the endpoint; null before connect.
  String? get scannerName => _caps?.name ?? (_caps == null ? null : _host);

  /// True when the last error was a probable local network denial.
  bool get localNetworkDenied => _retry != null;

  /// The kind of the running scan; null when no scan runs.
  ScanKind? get scanKind => _scanKind;

  /// The progress of the running scan; null when no scan runs.
  ScanProgress? get progress => _progress;

  /// The last preview, or null. It is not part of the document.
  ProcessedPage? get previewPage => _previewPage;

  /// The pages of the document in order.
  List<ProcessedPage> get pages => _pages.snapshot();

  /// The selected page index, or null.
  int? get selectedPage => _pages.selected;

  /// True while a page edit is allowed.
  bool get _canEdit =>
      _phase == SessionPhase.ready ||
      _phase == SessionPhase.scanning ||
      _phase == SessionPhase.disconnected;

  /// The document name. It defaults to `Scan YYYY-MM-DD` (local date).
  String get documentName => _documentName ?? _defaultName();

  set documentName(String value) {
    _documentName = value;
    _notify();
  }

  String _defaultName() {
    final d = _deps.now().toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Scan ${d.year.toString().padLeft(4, '0')}-${two(d.month)}-'
        '${two(d.day)}';
  }

  /// Selects page [i]. The preview goes away.
  void select(int i) {
    if (!_canEdit) return;
    _clearPreview();
    _pages.select(i);
    _notify();
  }

  /// Moves a page so that it ends at [newIndex] in the new order.
  void reorder(int oldIndex, int newIndex) {
    if (_canEdit) _pages.reorder(oldIndex, newIndex);
  }

  /// Turns page [i] one quarter turn clockwise.
  void rotate(int i) {
    if (_canEdit) _pages.rotate(i);
  }

  /// Removes page [i] and its file.
  void removePage(int i) {
    if (_canEdit) _pages.remove(i);
  }

  /// True when the last error was a probable local network denial and
  /// [retry] can repeat the failed action.
  bool get canRetry => _retry != null && !busy;

  /// Repeats the action that failed with a local network error.
  ///
  /// A connect retry reconnects to the selected scanner.
  Future<void> retry({Object? owner}) {
    final action = _retry;
    if (busy || action == null) return Future.value();
    return switch (action) {
      _Retry.connect => connect(owner: owner),
      _Retry.scan => scanNextPage(),
      _Retry.preview => preview(),
    };
  }

  TonalAdjustment get tonal => _tonal;
  int get pageCount => _pages.length;
  bool get busy =>
      _phase == SessionPhase.connecting ||
      _phase == SessionPhase.scanning ||
      _phase == SessionPhase.saving;

  void setColorMode(String value) {
    if (_caps?.colorModes.contains(value) ?? false) {
      _colorMode = value;
      _notify();
    }
  }

  void setResolution(int value) {
    if (resolutions.contains(value)) {
      _resolution = value;
      _notify();
    }
  }

  void setTonal(TonalAdjustment value) {
    _tonal = value;
    _notify();
  }

  /// The state of the selected scanner row, from the connection.
  ScannerRowState _rowState() => switch (_phase) {
    SessionPhase.connecting => ScannerRowState.connecting,
    SessionPhase.ready ||
    SessionPhase.scanning ||
    SessionPhase.saving => ScannerRowState.ready,
    SessionPhase.disconnected =>
      _connectFailed
          ? ScannerRowState.notReachable
          : ScannerRowState.notChecked,
  };

  /// Why the selected scanner cannot change now, or null when it can.
  String? _lockReason() {
    if (!_pages.isEmpty) return 'Start a new document to change the scanner.';
    if (busy) return 'Wait until the scanner is idle to change it.';
    return null;
  }

  /// Why the selection cannot move to another scanner now. A connection in
  /// progress does not block it: the new selection cancels the attempt.
  String? _selectLockReason() {
    if (!_pages.isEmpty) return 'Start a new document to change the scanner.';
    if (busy && _phase != SessionPhase.connecting) {
      return 'Wait until the scanner is idle to change it.';
    }
    return null;
  }

  /// True after a connection attempt failed and until the next one starts.
  bool get connectFailed =>
      _connectFailed && _phase == SessionPhase.disconnected;

  /// Saves [input], selects it and connects to it. A problem with the address,
  /// the selection lock or the write shows as an error status.
  Future<void> connectAddress(String input, {Object? owner}) async {
    _selectionOwner = owner;
    try {
      await _controller.addAndSelect(input);
    } on FormatException catch (e) {
      _setStatus(e.message, error: true);
      return;
    } on ScannerChangeBlocked catch (e) {
      _setStatus(e.reason, error: true);
      return;
    } on ScannerStoreWriteException catch (e) {
      _setStatus(e.toString(), error: true);
      return;
    } finally {
      _selectionOwner = null;
    }
    await connect(owner: owner);
  }

  /// Runs [change] on the saved scanners. A connection that the change
  /// starts shows its trust prompt on the surface of [owner].
  Future<T> changeScanners<T>(
    Future<T> Function() change, {
    Object? owner,
  }) async {
    _selectionOwner = owner;
    try {
      return await change();
    } finally {
      _selectionOwner = null;
    }
  }

  /// The selection changed: drop the old connection and connect to the new
  /// scanner, or show that none is selected.
  void _onControllerChanged() {
    if (_disposed) return;
    final selected = _controller.selected;
    if (selected?.id == _boundId) {
      final error = _controller.error;
      if (error != null && error != _reportedError) {
        _setStatus(error, error: true);
      } else {
        _notify();
      }
      _reportedError = error;
      return;
    }
    _cancelTrust();
    _boundId = selected?.id;
    _connectFailed = false;
    _connectToken++;
    _clearPreview();
    _closeClient();
    _caps = null;
    _retry = null;
    _phase = SessionPhase.disconnected;
    if (selected == null) {
      _setStatus('No scanner. Add a scanner to start.');
      return;
    }
    unawaited(_connectTo(selected, owner: _selectionOwner));
  }

  /// Probes the selected scanner with `GetScannerElements`. Waits for the
  /// attempt that already runs.
  Future<void> connect({Object? owner}) {
    if (_phase == SessionPhase.connecting) {
      if (owner != null) _pendingOwner = owner;
      return _pendingConnect;
    }
    if (busy) return Future.value();
    final selected = _controller.selected;
    if (selected == null) {
      _setStatus('No scanner. Add a scanner to start.', error: true);
      return Future.value();
    }
    return _connectTo(selected, owner: owner);
  }

  Future<void> _connectTo(SavedScanner scanner, {Object? owner}) =>
      _pendingConnect = _probe(scanner, owner: owner);

  Future<void> _probe(SavedScanner scanner, {Object? owner}) async {
    _cancelTrust();
    _pendingOwner = owner;
    final token = ++_connectToken;
    bool stale() =>
        _disposed ||
        token != _connectToken ||
        _controller.selected?.id != scanner.id;
    final endpoint = scanner.endpoint;
    _boundId = scanner.id;
    _host = endpoint.host;
    _phase = SessionPhase.connecting;
    _connectFailed = false;
    _retry = null;
    _setStatus('Connecting to the scanner.');
    _closeClient();
    try {
      try {
        _trace = await _deps.openTrace();
      } on Exception {
        _trace = null; // A missing debug trace must not block the connection.
      }
      if (stale()) return;
      var pin = scanner.trustedCertificateSha256;
      late WsdClient client;
      late ScannerCapabilities caps;
      while (true) {
        client = _client = _deps.clientFactory(
          endpoint,
          _trace?.call,
          pin: pin,
        );
        try {
          caps = await client.getScannerElements();
          break;
        } on CertificateChallenge catch (challenge) {
          if (stale()) return;
          _closeClient();
          _setStatus('Waiting for your decision on the scanner certificate.');
          final request = _trust = _controller.requestTrust(
            scanner,
            challenge,
            owner: _pendingOwner,
          );
          final approved = await request.decision;
          if (identical(_trust, request)) _trust = null;
          if (stale()) return;
          if (approved == null) {
            _caps = null;
            _phase = SessionPhase.disconnected;
            _connectFailed = true;
            final changed = request.kind == TrustKind.changed;
            _setStatus(
              changed
                  ? 'The scanner certificate has changed. It was not trusted. The saved certificate is kept.'
                  : 'The scanner certificate was not trusted. The scanner stays not reachable.',
              error: true,
            );
            return;
          }
          pin = approved;
        }
      }
      if (stale()) return;
      if (pin != scanner.trustedCertificateSha256) {
        try {
          if (!await _controller.commitPin(scanner.id, endpoint, pin!)) {
            _closeClient();
            _caps = null;
            _phase = SessionPhase.disconnected;
            _connectFailed = true;
            _setStatus('The scanner is not reachable.', error: true);
            return;
          }
        } on ScannerStoreWriteException catch (e) {
          _closeClient();
          _caps = null;
          _phase = SessionPhase.disconnected;
          _connectFailed = true;
          _setStatus(e.toString(), error: true);
          return;
        }
      }
      final defaults = ScanSettings.defaults(caps);
      _caps = caps;
      _colorMode = defaults.colorMode;
      final usable = usableResolutions(caps);
      _resolution = usable.contains(defaults.resolution)
          ? defaults.resolution
          : usable.first;
      _phase = SessionPhase.ready;
      unawaited(_controller.recordFoundName(scanner.id, caps.name));
      _setStatus('Connected. Place a sheet on the glass, then scan.');
    } on Exception catch (e) {
      if (stale()) return;
      _caps = null;
      _closeClient();
      _phase = SessionPhase.disconnected;
      _connectFailed = true;
      if (isLocalNetworkDenied(e)) _retry = _Retry.connect;
      _setStatus(describeError(e), error: true);
    }
  }

  void _cancelTrust() {
    final pending = _trust;
    if (pending != null) {
      pending.decline();
      _trust = null;
    }
  }

  /// True when a scanner is connected and Disconnect is allowed: the
  /// session is ready and the document has no pages.
  bool get canDisconnect =>
      _phase == SessionPhase.ready && _caps != null && _pages.isEmpty;

  /// Closes the connection to the scanner. The preview is removed. Ignored
  /// unless [canDisconnect].
  void disconnect() {
    if (!canDisconnect) return;
    _clearPreview();
    _closeClient();
    _caps = null;
    _retry = null;
    _phase = SessionPhase.disconnected;
    _setStatus('Disconnected. Enter the scanner address, then connect.');
  }

  /// Scans one page. Ignored while another action runs.
  Future<void> scanNextPage() => _scan(ScanKind.page);

  /// Scans a low-resolution preview of the sheet on the glass. The preview
  /// is not added to the document.
  Future<void> preview() => _scan(ScanKind.preview);

  Future<void> _scan(ScanKind kind) async {
    final client = _client;
    final caps = _caps;
    if (_phase != SessionPhase.ready || client == null || caps == null) return;
    final isPreview = kind == ScanKind.preview;
    _phase = SessionPhase.scanning;
    _scanKind = kind;
    _fileOperation = true;
    _cancelRequested = false;
    _stoppedInBackground = false;
    _processing = false;
    _retry = null;
    _progress = const ScanProgress(ScanStage.starting);
    var estimator = ProgressEstimator(expectedBytes: null, now: _deps.now);
    _progressTimer = Timer.periodic(progressInterval, (_) {
      _setProgress(estimator.snapshot());
    });
    unawaited(_acquireWakelock());
    _setStatus(
      isPreview
          ? 'Scanning a preview.'
          : 'Scanning page ${_pages.length + 1}. A large page can take '
                'several minutes.',
    );
    Directory? dir;
    Directory? rawDir;
    ProcessedPage? processed;
    var published = false;
    var certificateFailed = false;
    String? endStatus;
    var endError = false;
    try {
      dir = await _sessionDir();
      rawDir = await dir.createTemp('raw-');
      _checkNotCancelled();
      final settings = isPreview
          ? ScanSettings.checked(
              caps,
              colorMode: caps.colorModes.contains('Grayscale8')
                  ? 'Grayscale8'
                  : _colorMode,
              resolution: usableResolutions(caps).first,
            )
          : ScanSettings.checked(
              caps,
              colorMode: _colorMode,
              resolution: _resolution,
            );
      final page = await client.scanPage(
        settings,
        jobName: 'merescan-${_deps.now().millisecondsSinceEpoch}',
        tempDir: rawDir,
        onJob: (job) {
          estimator = ProgressEstimator(
            expectedBytes: job.expectedImageBytes,
            now: _deps.now,
          );
        },
        onProgress: (received) => estimator.onBytes(received),
      );
      if (_disposed) return;
      if (page == null) {
        throw WsdProtocolException('the scanner returned no image');
      }
      _processing = true;
      estimator.transferDone();
      _checkNotCancelled();
      _progress = estimator.snapshot();
      _status = 'Processing the page.';
      _notify();
      processed = await _deps.pageProcessor(
        page,
        directory: Directory('${dir.path}/pages'),
        index: _nextIndex++,
        tonal: _tonal,
      );
      if (_disposed) return;
      _checkNotCancelled();
      published = true;
      if (isPreview) {
        _clearPreview();
        _previewPage = processed;
      } else {
        _clearPreview();
        _pages.add(processed);
      }
      endStatus = isPreview
          ? 'Preview ready. Adjust the sheet, then scan the page.'
          : '${_pages.length} ${_pages.length == 1 ? 'page' : 'pages'} '
                'scanned. Change the sheet and scan the next page, or '
                'export the document.';
    } on _SessionDisposed {
      // The session is gone; the finally block removes the files.
    } on Exception catch (e) {
      if (!_disposed) {
        certificateFailed = e is CertificateChallenge;
        if (isLocalNetworkDenied(e)) {
          _retry = isPreview ? _Retry.preview : _Retry.scan;
        }
        endStatus = e is ScanCancelled && _stoppedInBackground
            ? 'The scan stopped because the app went to the background. '
                  'Completed pages are kept.'
            : describeError(e, context: ErrorContext.scan);
        endError = e is! ScanCancelled;
      }
    } finally {
      // Clean up before the session reports ready: a listener can start
      // the next scan on that notification.
      _processing = false;
      _stopProgress();
      unawaited(_releaseWakelock());
      _deleteQuietly(rawDir);
      if (!published) _deleteQuietly(processed?.file);
      _endFileOperation(dir);
      if (!_disposed) {
        if (certificateFailed) {
          _phase = SessionPhase.disconnected;
          _caps = null;
          _connectFailed = true;
          _retry = null;
          _closeClient();
        } else {
          _phase = SessionPhase.ready;
        }
        if (endStatus != null) {
          _status = endStatus;
          _statusIsError = endError;
          _statusSerial++;
        }
      }
      _notify();
    }
  }

  void _setProgress(ScanProgress value) {
    if (_progress == value) return;
    _progress = value;
    _notify();
  }

  void _stopProgress() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _progress = null;
    _scanKind = null;
  }

  /// True while the progress timer runs.
  @visibleForTesting
  bool get progressTimerActive => _progressTimer != null;

  void _clearPreview() {
    _deleteQuietly(_previewPage?.file);
    _previewPage = null;
  }

  void _checkNotCancelled() {
    if (_disposed) throw const _SessionDisposed();
    if (_cancelRequested) throw const ScanCancelled();
  }

  /// Cancels the active scan. Completed pages stay. The partial page is
  /// discarded by the scan call itself.
  ///
  /// With [bound], `CancelJob` gets at most that time. The transfer is
  /// already aborted by then.
  Future<void> cancel({Duration? bound}) async {
    if (_phase != SessionPhase.scanning) return;
    _cancelRequested = true;
    _setStatus('Cancelling the scan.');
    try {
      await _client?.cancel(timeout: bound);
    } on Exception {
      // The scan call reports the outcome; a late CancelJob is best effort.
    }
  }

  /// Stops an active scan because the app leaves the foreground (iOS can
  /// suspend it). Aborts the transfer and tries `CancelJob` for a short time.
  /// A page whose transfer has finished is processed and kept.
  Future<void> stopForBackground() {
    if (_phase != SessionPhase.scanning || _processing) return Future.value();
    _stoppedInBackground = true;
    return cancel(bound: backgroundCancelBound);
  }

  /// Builds the files for [options] from the current pages and exports them.
  /// The pages stay in the document.
  Future<void> export(ExportOptions options) async {
    if ((_phase != SessionPhase.ready && _phase != SessionPhase.disconnected) ||
        _pages.isEmpty) {
      return;
    }
    final restorePhase = _phase;
    final snapshot = _pages.snapshot();
    final selected = _pages.selected;
    final chosen =
        options.format != ExportFormat.pdf &&
            options.scope == ExportScope.selected &&
            selected != null
        ? [snapshot[selected]]
        : snapshot;
    final baseName = sanitizeBaseName(options.baseName) ?? _defaultName();
    _phase = SessionPhase.saving;
    _fileOperation = true;
    _retry = null;
    unawaited(_acquireWakelock());
    _setStatus(
      options.format == ExportFormat.pdf
          ? 'Building the PDF.'
          : 'Preparing the images.',
    );
    Directory? dir;
    Directory? exportDir;
    try {
      dir = await _sessionDir();
      exportDir = await dir.createTemp('export-');
      final List<File> files;
      if (options.format == ExportFormat.pdf) {
        final bytes = await buildPdf(chosen);
        if (_disposed) return;
        files = [
          await File(
            '${exportDir.path}/$baseName.pdf',
          ).writeAsBytes(bytes, flush: true),
        ];
      } else {
        files = await encodePages(
          chosen,
          format: options.format,
          jpegQuality: options.jpegQuality,
          directory: exportDir,
          baseName: baseName,
        );
      }
      if (_disposed) return;
      final names = [for (final f in files) f.uri.pathSegments.last];
      _setStatus('Saving.');
      final result = await _deps.exporter.export(
        files,
        format: options.format,
        names: names,
      );
      switch (result) {
        case ExportDone(:final where):
          _phase = restorePhase;
          _setStatus(
            where == null
                ? 'The document was exported. The pages are kept.'
                : 'Saved to $where. The pages are kept; start a new '
                      'document to clear them.',
          );
        case ExportDismissed():
          _phase = restorePhase;
          _setStatus('Saving was cancelled. The pages are kept.');
      }
    } on _SessionDisposed {
      // The session is gone; the finally block removes the files.
    } on Exception catch (e) {
      if (!_disposed) {
        _phase = restorePhase;
        final files = options.format == ExportFormat.pdf ? 1 : chosen.length;
        _setStatus(_exportErrorText(e, total: files), error: true);
      }
    } finally {
      unawaited(_releaseWakelock());
      _deleteQuietly(exportDir);
      _endFileOperation(dir);
    }
  }

  String _exportErrorText(Exception e, {required int total}) {
    if (e is ExportFailure) {
      final saved = total == 1 ? '' : 'Saved ${e.savedCount} of $total files. ';
      return '$saved${e.failedName} was not saved. '
          '${describeError(e.cause, context: ErrorContext.save)} '
          'The pages are kept.';
    }
    return '${describeError(e, context: ErrorContext.save)} '
        'The pages are kept.';
  }

  /// Drops all pages, the preview and their files. The UI asks first.
  void newDocument() {
    if (_phase != SessionPhase.ready && _phase != SessionPhase.disconnected) {
      return;
    }
    if (_pages.isEmpty && _previewPage == null) return;
    _clearPreview();
    _pages.clear();
    _documentName = null;
    _deleteQuietly(_dir);
    _dir = null;
    _setStatus('Started a new document.');
  }

  Future<Directory> _sessionDir() async {
    final existing = _dir;
    if (existing != null) return existing;
    // On macOS, path_provider names a Caches subdirectory that may not exist.
    final root = await (await _deps.tempRoot()).create(recursive: true);
    final created = await root.createTemp('merescan-');
    if (_disposed) {
      _deleteQuietly(created);
      throw const _SessionDisposed();
    }
    return _dir = created;
  }

  /// Ends a scan or an export. A disposed session leaves no files behind.
  void _endFileOperation(Directory? dir) {
    _fileOperation = false;
    if (_disposed) {
      _deleteQuietly(dir);
      _deleteQuietly(_dir);
      _dir = null;
    }
  }

  Future<void> _acquireWakelock() async {
    try {
      await _deps.wakelock.acquire();
    } on Object {
      // The screen may lock; the scan still works.
    }
  }

  Future<void> _releaseWakelock() async {
    try {
      await _deps.wakelock.release();
    } on Object {
      // Nothing more to release.
    }
  }

  void _closeClient() {
    _client?.close();
    _client = null;
  }

  void _setStatus(String text, {bool error = false}) {
    _status = text;
    _statusIsError = error;
    _statusSerial++;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelTrust();
    _controller.removeListener(_onControllerChanged);
    _controller.lockReason = () => null;
    _controller.selectLockReason = () => null;
    _controller.sessionRowState = () => ScannerRowState.notChecked;
    _progressTimer?.cancel();
    _progressTimer = null;
    final client = _client;
    _client = null;
    if (client != null) {
      if (_phase == SessionPhase.scanning) {
        // Let the bounded CancelJob finish before the client closes.
        unawaited(
          client.cancel().catchError((Object _) {}).whenComplete(client.close),
        );
      } else {
        client.close();
      }
    }
    if (!_fileOperation) {
      _deleteQuietly(_dir);
      _dir = null;
    }
    _pages.removeListener(_notify);
    _pages.dispose();
    super.dispose();
  }
}

/// Deletes a temporary file or directory; a failure must not hide the
/// result of the scan.
void _deleteQuietly(FileSystemEntity? entity) {
  try {
    entity?.deleteSync(recursive: true);
  } on FileSystemException {
    // Ignore: the operating system clears temporary storage.
  }
}

/// The action that [ScanSession.retry] repeats.
enum _Retry { connect, scan, preview }

/// Thrown inside an operation when the session was disposed under it.
class _SessionDisposed implements Exception {
  const _SessionDisposed();
}
