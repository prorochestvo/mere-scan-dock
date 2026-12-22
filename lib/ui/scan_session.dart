import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../document/document.dart';
import '../trace.dart';
import '../wsd/wsd.dart';
import 'address_store.dart';
import 'export.dart';
import 'messages.dart';

/// What the session does now. Only `ready` accepts a new action.
enum SessionPhase { disconnected, connecting, ready, scanning, saving }

/// Creates the client for a confirmed endpoint. Tests replace it.
typedef ClientFactory = WsdClient Function(Uri endpoint, WsdTrace? trace);

/// Everything the session takes from the platform.
class SessionDependencies {
  SessionDependencies({
    required this.store,
    required this.exporter,
    ClientFactory? clientFactory,
    Future<Directory> Function()? tempRoot,
    Future<DebugTrace?> Function()? openTrace,
  }) : clientFactory = clientFactory ?? ((e, t) => WsdClient(e, trace: t)),
       tempRoot = tempRoot ?? getTemporaryDirectory,
       openTrace = openTrace ?? DebugTrace.open;

  final AddressStore store;
  final PdfExporter exporter;
  final ClientFactory clientFactory;
  final Future<Directory> Function() tempRoot;
  final Future<DebugTrace?> Function() openTrace;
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

  SessionPhase get phase => _phase;
  String get status => _status;
  bool get statusIsError => _statusIsError;
  String get address => _address;
  ScannerCapabilities? get capabilities => _caps;
  String? get colorMode => _colorMode;
  int? get resolution => _resolution;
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
    if (_caps?.resolutions.contains(value) ?? false) {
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
    _setStatus('Connecting to the scanner.');
    _closeClient();
    try {
      _trace = await _deps.openTrace();
      final client = _client = _deps.clientFactory(endpoint, _trace?.call);
      final caps = await client.getScannerElements();
      final defaults = ScanSettings.defaults(caps);
      if (_disposed) return;
      _caps = caps;
      _colorMode = defaults.colorMode;
      _resolution = defaults.resolution;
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
      _setStatus(describeError(e), error: true);
    }
  }

  /// Scans one page. Ignored while another action runs.
  Future<void> scanNextPage() async {
    final client = _client;
    final caps = _caps;
    if (_phase != SessionPhase.ready || client == null || caps == null) return;
    _phase = SessionPhase.scanning;
    _setStatus(
      'Scanning page ${_pages.length + 1}. A large page can take several '
      'minutes.',
    );
    Directory? rawDir;
    try {
      final dir = await _sessionDir();
      rawDir = await dir.createTemp('raw-');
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
      if (page == null) {
        throw WsdProtocolException('the scanner returned no image');
      }
      _status = 'Processing the page.';
      _notify();
      final processed = await processPage(
        page,
        directory: Directory('${dir.path}/pages'),
        index: _nextIndex++,
        tonal: _tonal,
      );
      if (_disposed) return;
      _pages.add(processed);
      _phase = SessionPhase.ready;
      _setStatus(
        '${_pages.length} ${_pages.length == 1 ? 'page' : 'pages'} scanned. '
        'Change the sheet and scan the next page, or tap Done.',
      );
    } on Exception catch (e) {
      _phase = SessionPhase.ready;
      _setStatus(describeError(e), error: e is! ScanCancelled);
    } finally {
      _deleteQuietly(rawDir);
    }
  }

  /// Cancels the active scan. Completed pages stay.
  Future<void> cancel() async {
    if (_phase != SessionPhase.scanning) return;
    _setStatus('Cancelling the scan.');
    try {
      await _client?.cancel();
    } on Exception {
      // The scan call reports the outcome.
    }
  }

  /// Builds the PDF from the completed pages and exports it.
  Future<void> done() async {
    if (_phase != SessionPhase.ready || _pages.isEmpty) return;
    _phase = SessionPhase.saving;
    _setStatus('Building the PDF.');
    File? pdf;
    try {
      final bytes = await buildPdf(List.of(_pages));
      final dir = await _sessionDir();
      pdf = File('${dir.path}/scan.pdf')..writeAsBytesSync(bytes, flush: true);
      _setStatus('Saving the PDF.');
      final result = await _deps.exporter.export(
        pdf,
        suggestedName: 'scan.pdf',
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
    } on Exception catch (e) {
      _phase = SessionPhase.ready;
      _setStatus('${describeError(e)} The pages are kept.', error: true);
    } finally {
      _deleteQuietly(pdf);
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

  Future<Directory> _sessionDir() async =>
      _dir ??= await (await _deps.tempRoot()).createTemp('merescandock-');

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
    if (_phase == SessionPhase.scanning) client?.cancel();
    client?.close();
    _deleteQuietly(_dir);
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
