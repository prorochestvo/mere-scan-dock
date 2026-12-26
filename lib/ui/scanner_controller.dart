import 'dart:async';

import 'package:flutter/foundation.dart';

import '../wsd/wsd.dart';
import 'address_store.dart';
import 'scanner_store.dart';

/// A change of the selected scanner, or the removal of it, is not allowed now.
class ScannerChangeBlocked implements Exception {
  const ScannerChangeBlocked(this.reason);

  /// The text for the user.
  final String reason;

  @override
  String toString() => reason;
}

/// The saved scanners and the selection, shared by every surface.
///
/// The controller owns the [ScannerStore]. A surface changes the scanners
/// only through it. A [ScanSession] reads the selection and connects to it.
class ScannerController extends ChangeNotifier {
  ScannerController({
    ScannerSnapshotStorage? storage,
    AddressStore? legacy,
    WsdTrace? trace,
    String Function()? newId,
  }) : _storage = storage,
       _legacy = legacy ?? PreferencesAddressStore(),
       _trace = trace,
       _newId = newId;

  final ScannerSnapshotStorage? _storage;
  final AddressStore _legacy;
  final WsdTrace? _trace;
  final String Function()? _newId;

  ScannerStore? _store;
  Future<void>? _starting;
  Future<void> _tail = Future.value();
  String? _error;
  bool _scannersRequested = false;
  bool _disposed = false;

  /// Returns why the selection is locked now, or null when it is free. The
  /// session sets it. A locked selection cannot change, and the selected
  /// scanner cannot be removed.
  String? Function() lockReason = _free;

  static String? _free() => null;

  /// True when the saved scanners are loaded.
  bool get loaded => _store != null;

  /// The text of the last failure to load or write; null when none.
  String? get error => _error;

  /// The saved scanners in display order. Empty before [start] completes.
  List<SavedScanner> get scanners => _store?.scanners ?? const [];

  /// The selected scanner, or null.
  SavedScanner? get selected => _store?.selected;

  /// The id of the selected scanner, or null.
  String? get selectedScannerId => _store?.selectedScannerId;

  /// True while a surface should show the Scanners window or sheet.
  bool get scannersRequested => _scannersRequested;

  /// Loads and migrates the saved scanners once. Later calls return the same
  /// future. A failed migration write leaves an empty list and sets [error].
  Future<void> start() => _starting ??= _load();

  Future<void> _load() async {
    ScannerStore store;
    try {
      store = await ScannerStore.load(
        storage: _storage,
        legacy: _legacy,
        trace: _trace,
        newId: _newId,
      );
    } on ScannerStoreWriteException {
      _error = 'The saved scanner could not be migrated.';
      store = await ScannerStore.load(
        storage: _storage,
        trace: _trace,
        newId: _newId,
      );
    }
    _store = store;
    _notify();
  }

  /// Asks the surfaces to show the Scanners window when no scanner is saved.
  void requestScannersIfEmpty() {
    if (loaded && scanners.isEmpty && !_scannersRequested) {
      _scannersRequested = true;
      _notify();
    }
  }

  /// Asks the surfaces to show the Scanners window.
  void requestScanners() {
    if (_scannersRequested) return;
    _scannersRequested = true;
    _notify();
  }

  /// Marks the Scanners window as closed. The main screen stays usable.
  void dismissScanners() {
    if (!_scannersRequested) return;
    _scannersRequested = false;
    _notify();
  }

  /// Saves the scanner at [address] before any check. The first saved scanner
  /// becomes selected. Another scanner leaves the selection as it is. A
  /// duplicate returns the saved record with its name and pin.
  Future<SavedScanner> add(String address) => _serial(() async {
    final store = await _ready();
    final scanner = await _write(() => store.add(address));
    _notify();
    return scanner;
  });

  /// Saves the scanner at [address] and selects it. Throws
  /// [ScannerChangeBlocked] before it saves when the selection is locked and
  /// would change.
  Future<SavedScanner> addAndSelect(String address) => _serial(() async {
    final store = await _ready();
    final key = scannerEndpoint(address.trim()).toString();
    final existing = [
      for (final s in store.scanners)
        if (s.endpoint.toString() == key) s,
    ];
    final current = store.selectedScannerId;
    if (current != null && (existing.isEmpty || existing.first.id != current)) {
      _checkFree();
    }
    final scanner = await _write(() => store.add(address));
    await _write(() => store.select(scanner.id));
    _notify();
    return scanner;
  });

  /// Selects the scanner [id]. Throws [ScannerChangeBlocked] when locked.
  Future<void> select(String id) => _serial(() async {
    final store = await _ready();
    if (id == store.selectedScannerId ||
        !store.scanners.any((s) => s.id == id)) {
      return;
    }
    _checkFree();
    await _write(() => store.select(id));
    _notify();
  });

  /// Sets the user name of the scanner [id]. A blank name clears it.
  Future<void> rename(String id, String name) => _serial(() async {
    final store = await _ready();
    await _write(() => store.rename(id, name));
    _notify();
  });

  /// Removes the scanner [id] and its pin without a question. Throws
  /// [ScannerChangeBlocked] when [id] is selected and the selection is locked.
  /// When the selected scanner goes, the first remaining one is selected.
  Future<void> remove(String id) => _serial(() async {
    final store = await _ready();
    if (id == store.selectedScannerId) _checkFree();
    await _write(() => store.remove(id));
    _notify();
  });

  void _checkFree() {
    final reason = lockReason();
    if (reason != null) throw ScannerChangeBlocked(reason);
  }

  Future<ScannerStore> _ready() async {
    await start();
    return _store!;
  }

  /// Runs a store change and records its failure for the surfaces.
  Future<T> _write<T>(Future<T> Function() change) async {
    try {
      final result = await change();
      _error = null;
      return result;
    } on ScannerStoreWriteException {
      _error = 'The scanner list could not be saved.';
      _notify();
      rethrow;
    }
  }

  /// Runs [body] after every earlier change, so two changes never interleave.
  Future<T> _serial<T>(Future<T> Function() body) {
    final done = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        done.complete(await body());
      } on Object catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
