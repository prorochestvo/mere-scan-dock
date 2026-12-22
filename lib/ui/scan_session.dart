import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../document/document.dart';
import '../trace.dart';
import '../wsd/wsd.dart';
import 'address_store.dart';
import 'export.dart';
import 'messages.dart';
import 'wakelock.dart';

/// What the session does now. Scan, Done and Discard run only in `ready`;
/// Cancel runs only in `scanning`; Connect runs when no operation is busy.
enum SessionPhase { disconnected, connecting, ready, scanning, saving }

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

/// Creates the client for a confirmed endpoint.
typedef ClientFactory = WsdClient Function(Uri endpoint, WsdTrace? trace);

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
    required this.store,
    required this.exporter,
    ClientFactory? clientFactory,
    Future<Directory> Function()? tempRoot,
    Future<DebugTrace?> Function()? openTrace,
    PageProcessor? pageProcessor,
    ScreenWakelock? wakelock,
  }) : wakelock = wakelock ?? const PluginWakelock(),
       pageProcessor = pageProcessor ?? processPage,
       clientFactory = clientFactory ?? ((e, t) => WsdClient(e, trace: t)),
       tempRoot = tempRoot ?? getTemporaryDirectory,
       openTrace = openTrace ?? DebugTrace.open;

  final AddressStore store;
  final DocumentExporter exporter;
  final ClientFactory clientFactory;
  final Future<Directory> Function() tempRoot;
  final Future<DebugTrace?> Function() openTrace;
  final PageProcessor pageProcessor;
  final ScreenWakelock wakelock;
}

/// One document session: a connected scanner and the pages scanned so far.
///
/// Scanned pages live in a session directory under the temporary root. The
/// directory is deleted when the document is exported, discarded, or the
/// session is disposed.
class ScanSession extends ChangeNotifier {
  ScanSession(this._deps);

  final SessionDependencies _deps;

  SessionPhase _phase = SessionPhase.disconnected;
  String _status = 'Enter the scanner address, then connect.';
  bool _statusIsError = false;
  String _address = '';
  ScannerCapabilities? _caps;
  String? _colorMode;
  int? _resolution;
  TonalAdjustment _tonal = const TonalAdjustment();
  final List<ProcessedPage> _pages = [];

  WsdClient? _client;
  DebugTrace? _trace;
  Directory? _dir;
  int _nextIndex = 0;
  bool _disposed = false;

  /// True while a scan or an export owns files under [_dir].
  bool _fileOperation = false;

  /// Set by [cancel]; covers the whole page operation, not only the request.
  bool _cancelRequested = false;

  /// True from the end of the transfer until the page is stored.
  bool _processing = false;

  /// True when the current cancel came from the app leaving the foreground.
  bool _stoppedInBackground = false;

  /// The action that follows a local network error; null otherwise.
  _Retry? _retry;

  SessionPhase get phase => _phase;
  String get status => _status;
  bool get statusIsError => _statusIsError;
  String get address => _address;
  ScannerCapabilities? get capabilities => _caps;
  String? get colorMode => _colorMode;
  int? get resolution => _resolution;

  /// The resolutions to offer: those with a page the app can decode.
  List<int> get resolutions {
    final caps = _caps;
    return caps == null ? const [] : usableResolutions(caps);
  }

  /// True when color at 600 DPI is selected. The HP needs minutes per page.
  bool get slowScanHint => _colorMode == 'RGB24' && _resolution == 600;

  /// True when the last error was a probable local network denial and
  /// [retry] can repeat the failed action.
  bool get canRetry => _retry != null && !busy;

  /// Repeats the action that failed with a local network error.
  ///
  /// A connect retry uses [address] when given: the user may have edited the
  /// field since the failure.
  Future<void> retry({String? address}) {
    final action = _retry;
    if (busy || action == null) return Future.value();
    return switch (action) {
      _Retry.connect => connect(address ?? _address),
      _Retry.scan => scanNextPage(),
    };
  }

  TonalAdjustment get tonal => _tonal;
  int get pageCount => _pages.length;
  bool get busy =>
      _phase == SessionPhase.connecting ||
      _phase == SessionPhase.scanning ||
      _phase == SessionPhase.saving;

  /// Loads the remembered address.
  Future<void> restoreAddress() async {
    try {
      final saved = await _deps.store.load();
      if (saved != null && saved.isNotEmpty && _address.isEmpty) {
        _address = saved;
        _notify();
      }
    } on Object {
      // A missing remembered address is not an error.
    }
  }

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

  /// Probes [input] with `GetScannerElements` and remembers it on success.
  Future<void> connect(String input) async {
    if (busy) return;
    _address = input.trim();
    final Uri endpoint;
    try {
      endpoint = scannerEndpoint(_address);
    } on FormatException catch (e) {
      _setStatus(e.message, error: true);
      return;
    }
    _phase = SessionPhase.connecting;
    _retry = null;
    _setStatus('Connecting to the scanner.');
    _closeClient();
    try {
      try {
        _trace = await _deps.openTrace();
      } on Exception {
        _trace = null; // A missing debug trace must not block the connection.
      }
      if (_disposed) return;
      final client = _client = _deps.clientFactory(endpoint, _trace?.call);
      final caps = await client.getScannerElements();
      final defaults = ScanSettings.defaults(caps);
      if (_disposed) return;
      _caps = caps;
      _colorMode = defaults.colorMode;
      final usable = usableResolutions(caps);
      _resolution = usable.contains(defaults.resolution)
          ? defaults.resolution
          : usable.first;
      _phase = SessionPhase.ready;
      _setStatus('Connected. Place a sheet on the glass, then scan.');
      try {
        await _deps.store.save(_address);
      } on Object {
        // The scan works without a remembered address.
      }
    } on Exception catch (e) {
      _caps = null;
      _closeClient();
      _phase = SessionPhase.disconnected;
      if (isLocalNetworkDenied(e)) _retry = _Retry.connect;
      _setStatus(describeError(e), error: true);
    }
  }

  /// Scans one page. Ignored while another action runs.
  Future<void> scanNextPage() async {
    final client = _client;
    final caps = _caps;
    if (_phase != SessionPhase.ready || client == null || caps == null) return;
    _phase = SessionPhase.scanning;
    _fileOperation = true;
    _cancelRequested = false;
    _stoppedInBackground = false;
    _processing = false;
    _retry = null;
    unawaited(_acquireWakelock());
    _setStatus(
      'Scanning page ${_pages.length + 1}. A large page can take several '
      'minutes.',
    );
    Directory? dir;
    Directory? rawDir;
    ProcessedPage? processed;
    var published = false;
    try {
      dir = await _sessionDir();
      rawDir = await dir.createTemp('raw-');
      _checkNotCancelled();
      final settings = ScanSettings.checked(
        caps,
        colorMode: _colorMode,
        resolution: _resolution,
      );
      final page = await client.scanPage(
        settings,
        jobName: 'merescandock-${DateTime.now().millisecondsSinceEpoch}',
        tempDir: rawDir,
      );
      if (_disposed) return;
      if (page == null) {
        throw WsdProtocolException('the scanner returned no image');
      }
      _processing = true;
      _checkNotCancelled();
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
      _pages.add(processed);
      published = true;
      _phase = SessionPhase.ready;
      _setStatus(
        '${_pages.length} ${_pages.length == 1 ? 'page' : 'pages'} scanned. '
        'Change the sheet and scan the next page, or tap Done.',
      );
    } on _SessionDisposed {
      // The session is gone; the finally block removes the files.
    } on Exception catch (e) {
      if (!_disposed) {
        _phase = SessionPhase.ready;
        if (isLocalNetworkDenied(e)) _retry = _Retry.scan;
        _setStatus(
          e is ScanCancelled && _stoppedInBackground
              ? 'The scan stopped because the app went to the background. '
                    'Completed pages are kept.'
              : describeError(e, context: ErrorContext.scan),
          error: e is! ScanCancelled,
        );
      }
    } finally {
      _processing = false;
      unawaited(_releaseWakelock());
      _deleteQuietly(rawDir);
      if (!published) _deleteQuietly(processed?.file);
      _endFileOperation(dir);
    }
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

  /// Builds the PDF from the completed pages and exports it.
  Future<void> done() async {
    if (_phase != SessionPhase.ready || _pages.isEmpty) return;
    _phase = SessionPhase.saving;
    _fileOperation = true;
    _retry = null;
    unawaited(_acquireWakelock());
    _setStatus('Building the PDF.');
    Directory? dir;
    File? pdf;
    try {
      final bytes = await buildPdf(List.of(_pages));
      if (_disposed) return;
      dir = await _sessionDir();
      pdf = File('${dir.path}/scan.pdf');
      await pdf.writeAsBytes(bytes, flush: true);
      if (_disposed) return;
      _setStatus('Saving the PDF.');
      final result = await _deps.exporter.export(
        [pdf],
        format: ExportFormat.pdf,
        names: const ['scan.pdf'],
      );
      switch (result) {
        case ExportDone(:final where):
          _discardPages();
          _phase = SessionPhase.ready;
          _setStatus(
            where == null
                ? 'The PDF was exported.'
                : 'Saved to $where. Place a sheet to start a new document.',
          );
        case ExportDismissed():
          _phase = SessionPhase.ready;
          _setStatus('Saving was cancelled. The pages are kept.');
      }
    } on _SessionDisposed {
      // The session is gone; the finally block removes the files.
    } on Exception catch (e) {
      if (!_disposed) {
        _phase = SessionPhase.ready;
        _setStatus(
          '${describeError(e is ExportFailure ? e.cause : e, context: ErrorContext.save)} '
          'The pages are kept.',
          error: true,
        );
      }
    } finally {
      unawaited(_releaseWakelock());
      _deleteQuietly(pdf);
      _endFileOperation(dir);
    }
  }

  /// Drops all pages and their files.
  void discard() {
    if (_phase != SessionPhase.ready || _pages.isEmpty) return;
    _discardPages();
    _setStatus('The pages were discarded.');
  }

  void _discardPages() {
    _pages.clear();
    _nextIndex = 0;
    _deleteQuietly(_dir);
    _dir = null;
  }

  Future<Directory> _sessionDir() async {
    final existing = _dir;
    if (existing != null) return existing;
    // On macOS, path_provider names a Caches subdirectory that may not exist.
    final root = await (await _deps.tempRoot()).create(recursive: true);
    final created = await root.createTemp('merescandock-');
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
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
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
enum _Retry { connect, scan }

/// Thrown inside an operation when the session was disposed under it.
class _SessionDisposed implements Exception {
  const _SessionDisposed();
}
