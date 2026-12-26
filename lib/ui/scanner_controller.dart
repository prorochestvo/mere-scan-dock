import 'dart:async';

import 'package:flutter/foundation.dart';

import '../wsd/wsd.dart';
import 'address_store.dart';
import 'discovery/discovery.dart';
import 'scan_session.dart' show ClientFactory;
import 'scanner_store.dart';

/// A change of the selected scanner, or the removal of it, is not allowed now.
class ScannerChangeBlocked implements Exception {
  const ScannerChangeBlocked(this.reason);

  /// The text for the user.
  final String reason;

  @override
  String toString() => reason;
}

/// The state of one saved scanner row. Held in memory only.
enum ScannerRowState { notChecked, checking, connecting, ready, notReachable }

enum TrustKind { firstUse, changed }

class TrustRequest {
  TrustRequest({
    required this.scannerId,
    required this.endpoint,
    required this.scannerName,
    required this.address,
    required this.kind,
    required this.observedDigest,
    required this.storedDigest,
    required this.owner,
  });

  final String scannerId;
  final Uri endpoint;
  final String scannerName;
  final String address;
  final TrustKind kind;
  final String observedDigest;
  final String? storedDigest;
  final Object? owner;
  final Completer<String?> _decision = Completer<String?>();
  Future<String?> get decision => _decision.future;
  bool get _resolved => _decision.isCompleted;
  void approve() {
    if (!_resolved) _decision.complete(observedDigest);
  }

  void decline() {
    if (!_resolved) _decision.complete(null);
  }
}

/// The state of the current discovery pass.
enum DiscoveryState {
  /// No pass has started.
  idle,
  searching,
  finished,

  /// The system denied Local Network access. This is not a connection failure.
  accessDenied,

  /// The search could not run for another reason.
  failed,
}

/// The longest wait for the capability call of one row check.
const rowCheckTimeout = Duration(seconds: 8);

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
    ClientFactory? rowClientFactory,
    ScannerDiscovery? discovery,
    this.rowTimeout = rowCheckTimeout,
  }) : _storage = storage,
       _legacy = legacy ?? PreferencesAddressStore(),
       _trace = trace,
       _newId = newId,
       _rowClients =
           rowClientFactory ??
           ((e, t, {pin}) => WsdClient(e, trace: t, pinnedDigest: pin)),
       _discovery = discovery;

  final ScannerSnapshotStorage? _storage;
  final AddressStore _legacy;
  final WsdTrace? _trace;
  final String Function()? _newId;
  final ClientFactory _rowClients;
  final ScannerDiscovery? _discovery;

  /// The bound of one row check.
  final Duration rowTimeout;

  ScannerStore? _store;
  Future<void>? _starting;
  Future<void> _tail = Future.value();
  String? _error;
  bool _scannersRequested = false;
  int _addAddressSerial = 0;
  int? _addAddressRequest;
  bool _disposed = false;
  int _selectionChanges = 0;

  /// Returns why the selection is locked now, or null when it is free. The
  /// session sets it. A locked selection cannot change, and the selected
  /// scanner cannot be removed.
  String? Function() lockReason = _free;

  /// Returns why the selection cannot move to another scanner now, or null.
  /// The session sets it. It differs from [lockReason] only while a
  /// connection is in progress: a click on another scanner then cancels the
  /// attempt.
  String? Function() selectLockReason = _free;

  static String? _free() => null;

  /// Returns the state of the selected row. The session sets it.
  ScannerRowState Function() sessionRowState = _notChecked;

  static ScannerRowState _notChecked() => ScannerRowState.notChecked;

  final Map<String, _RowCheck> _checks = {};
  final Map<String, ScannerRowState> _rowStates = {};

  DiscoveryState _discoveryState = DiscoveryState.idle;
  final List<DiscoveryFound> _discovered = [];
  DiscoverySearch? _search;
  StreamSubscription<DiscoveryEvent>? _searchEvents;
  int _searchSerial = 0;
  final List<TrustRequest> _trustRequests = [];

  TrustRequest? get trustRequest =>
      _trustRequests.isEmpty ? null : _trustRequests.first;

  TrustRequest requestTrust(
    SavedScanner scanner,
    CertificateChallenge challenge, {
    Object? owner,
  }) {
    final current = _store == null ? null : _find(_store!, scanner.id);
    if (_disposed || current == null || current.endpoint != scanner.endpoint) {
      final request = TrustRequest(
        scannerId: scanner.id,
        endpoint: scanner.endpoint,
        scannerName: scanner.displayName,
        address: scanner.address,
        kind: TrustKind.firstUse,
        observedDigest: challenge.observedDigest,
        storedDigest: null,
        owner: owner,
      );
      request.decline();
      return request;
    }
    final stored = current.trustedCertificateSha256;
    final request = TrustRequest(
      scannerId: current.id,
      endpoint: current.endpoint,
      scannerName: current.displayName,
      address: current.address,
      kind: stored == null ? TrustKind.firstUse : TrustKind.changed,
      observedDigest: challenge.observedDigest,
      storedDigest: stored,
      owner: owner,
    );
    _trustRequests.add(request);
    _notify();
    unawaited(
      request.decision.then((_) {
        _trustRequests.remove(request);
        _notify();
      }),
    );
    return request;
  }

  /// Declines the requests of [owner]; null names the main window.
  void cancelTrustRequests(Object? owner) {
    for (final request
        in _trustRequests.where((r) => identical(r.owner, owner)).toList()) {
      request.decline();
    }
  }

  Future<bool> commitPin(
    String id,
    Uri endpoint,
    String digest, {
    bool Function()? isCurrent,
  }) => _serial(() async {
    if (_disposed || isCurrent?.call() == false) return false;
    final store = await _ready();
    final scanner = _find(store, id);
    if (scanner == null || scanner.endpoint != endpoint) return false;
    if (isCurrent?.call() == false) return false;
    await _write(() => store.setTrustedCertificate(id, digest));
    _changed();
    return true;
  });

  /// True when the saved scanners are loaded.
  bool get loaded => _store != null;

  /// The text of the last failure to load or write; null when none.
  String? get error => _error;

  /// True while a write that can change the selected scanner is in progress.
  bool get selectionChanging => _selectionChanges > 0;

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

  /// Asks the surfaces to show the Scanners window.
  void requestScanners() {
    if (_scannersRequested) return;
    _scannersRequested = true;
    _opened();
    _notify();
  }

  /// Asks the surfaces to show the Scanners window and start a search there.
  /// An open window starts a new search.
  void findScanners() {
    if (_scannersRequested) {
      searchAgain();
    } else {
      requestScanners();
    }
  }

  /// The serial of the pending request to focus the address field of the
  /// Scanners window, or null. Serials grow for the life of the controller, so
  /// a view that handled one never handles it again. Dismissing the window
  /// clears the request.
  int? get addAddressRequest => _addAddressRequest;

  /// Asks the surfaces to show the Scanners window with the address field
  /// focused.
  void requestAddAddress() {
    _addAddressRequest = ++_addAddressSerial;
    if (_scannersRequested) {
      _notify();
    } else {
      requestScanners();
    }
  }

  /// Marks the Scanners window as closed. The main screen stays usable.
  void dismissScanners() {
    if (!_scannersRequested) return;
    _scannersRequested = false;
    _addAddressRequest = null;
    unawaited(_stopSearch());
    _notify();
  }

  /// Saves the scanner at [address] before any check. The first saved scanner
  /// becomes selected. Another scanner leaves the selection as it is. A
  /// duplicate returns the saved record with its name and pin.
  Future<SavedScanner> add(String address) => _serial(() async {
    final store = await _ready();
    final scanner = await _write(() => store.add(address));
    _changed();
    if (scanner.id != store.selectedScannerId) _startCheck(scanner);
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
    _selectionChanges++;
    try {
      final scanner = await _write(() => store.add(address));
      await _write(() => store.select(scanner.id));
      _changed();
      return scanner;
    } finally {
      _selectionChanges--;
      _notify();
    }
  });

  /// Selects the scanner [id]. Throws [ScannerChangeBlocked] when locked.
  Future<void> select(String id) => _serial(() async {
    final store = await _ready();
    if (id == store.selectedScannerId ||
        !store.scanners.any((s) => s.id == id)) {
      return;
    }
    final reason = selectLockReason();
    if (reason != null) throw ScannerChangeBlocked(reason);
    _selectionChanges++;
    try {
      await _write(() => store.select(id));
      _changed();
    } finally {
      _selectionChanges--;
      _notify();
    }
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
    final changesSelection = id == store.selectedScannerId;
    if (changesSelection) _selectionChanges++;
    try {
      await _write(() => store.remove(id));
      _changed();
    } finally {
      if (changesSelection) {
        _selectionChanges--;
        _notify();
      }
    }
  });

  /// Saves the name the scanner [id] reported. A blank or unchanged name
  /// writes nothing. A write failure sets [error] and does not throw.
  Future<void> recordFoundName(String id, String? name) => _serial(() async {
    final store = await _ready();
    final clean = name?.trim();
    if (clean == null || clean.isEmpty) return;
    final saved = _find(store, id);
    if (saved == null || saved.foundName == clean) return;
    try {
      await _write(() => store.setFoundName(id, clean));
    } on ScannerStoreWriteException {
      return;
    }
    _changed();
  });

  SavedScanner? _find(ScannerStore store, String id) {
    for (final s in store.scanners) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// The state of the row [id]. The selected row shows the session state.
  ScannerRowState rowState(String id) => id == selectedScannerId
      ? sessionRowState()
      : _rowStates[id] ?? ScannerRowState.notChecked;

  /// The state of the current discovery pass.
  DiscoveryState get discoveryState => _discoveryState;

  /// The scanners the current pass found, in the order found.
  List<DiscoveryFound> get discovered => List.unmodifiable(_discovered);

  /// Checks every saved scanner except the selected one, each with its own
  /// client and a bounded capability call. A new call supersedes the checks
  /// that still run.
  void checkSavedScanners() {
    if (!loaded) return;
    for (final scanner in scanners) {
      if (scanner.id != selectedScannerId) _startCheck(scanner);
    }
  }

  void _opened() {
    checkSavedScanners();
    searchAgain();
  }

  /// Starts a new discovery pass and drops the results of the old one.
  void searchAgain() {
    final discovery = _discovery;
    if (discovery == null || _disposed) return;
    unawaited(_stopSearch());
    final serial = ++_searchSerial;
    _discovered.clear();
    _discoveryState = DiscoveryState.searching;
    final search = _search = discovery.search();
    _searchEvents = search.events.listen(
      (event) => _onDiscovery(serial, event),
      onError: (Object _) => _onDiscovery(serial, const DiscoveryFailed()),
      onDone: () {
        if (serial == _searchSerial &&
            _discoveryState == DiscoveryState.searching) {
          _discoveryState = DiscoveryState.finished;
          _notify();
        }
      },
    );
    _notify();
  }

  void _onDiscovery(int serial, DiscoveryEvent event) {
    if (serial != _searchSerial || _disposed) return;
    switch (event) {
      case DiscoveryFound():
        final i = _discovered.indexWhere((f) => f.endpoint == event.endpoint);
        if (i < 0) {
          _discovered.add(event);
        } else {
          _discovered[i] = event;
        }
      case DiscoveryAccessDenied():
        _discoveryState = DiscoveryState.accessDenied;
      case DiscoveryFailed():
        _discoveryState = DiscoveryState.failed;
      case DiscoveryFinished():
        if (_discoveryState == DiscoveryState.searching) {
          _discoveryState = DiscoveryState.finished;
        }
    }
    _notify();
  }

  Future<void> _stopSearch() async {
    final events = _searchEvents;
    final search = _search;
    _searchEvents = null;
    _search = null;
    _searchSerial++;
    if (_discoveryState == DiscoveryState.searching) {
      _discoveryState = DiscoveryState.idle;
    }
    await events?.cancel();
    try {
      await search?.cancel();
    } on Object {
      // A search that fails to stop has no result to keep.
    }
  }

  /// Cancels the active discovery search and keeps its resulting state.
  Future<void> cancelSearch() => _stopSearch();

  void _startCheck(SavedScanner scanner) {
    if (_disposed) return;
    _cancelCheck(scanner.id);
    final check = _RowCheck(scanner.endpoint);
    _checks[scanner.id] = check;
    _rowStates[scanner.id] = ScannerRowState.checking;
    check.client = _rowClients(
      check.endpoint,
      null,
      pin: scanner.trustedCertificateSha256,
    );
    unawaited(_runCheck(scanner.id, check));
    _notify();
  }

  bool _current(String id, _RowCheck check) =>
      !_disposed && identical(_checks[id], check);

  Future<void> _runCheck(String id, _RowCheck check) async {
    ScannerCapabilities? caps;
    try {
      caps = await check.client.getScannerElements().timeout(rowTimeout);
    } on Object {
      caps = null;
    }
    if (!_current(id, check)) return;
    _checks.remove(id);
    _closeClient(check.client);
    if (caps == null) {
      _rowStates[id] = ScannerRowState.notReachable;
      _notify();
      return;
    }
    _rowStates[id] = ScannerRowState.ready;
    _notify();
    final name = caps.name;
    if (name == null) return;
    // Bind the name write to the scanner and the endpoint that answered.
    final store = _store;
    final saved = store == null ? null : _find(store, id);
    if (saved == null || saved.endpoint != check.endpoint) return;
    await recordFoundName(id, name);
  }

  void _cancelCheck(String id) {
    final check = _checks.remove(id);
    if (check != null) _closeClient(check.client);
  }

  void _closeClient(WsdClient client) {
    try {
      client.close();
    } on Object {
      // A client that fails to close has nothing left to release.
    }
  }

  /// Drops the checks and states of scanners that are gone or selected, then
  /// publishes the change.
  void _changed() {
    final store = _store;
    if (store != null) {
      final live = {
        for (final s in store.scanners)
          if (s.id != store.selectedScannerId) s.id,
      };
      for (final id in _checks.keys.toList()) {
        if (!live.contains(id)) _cancelCheck(id);
      }
      _rowStates.removeWhere((id, _) => !live.contains(id));
      for (final request in _trustRequests.toList()) {
        final saved = _find(store, request.scannerId);
        if (saved == null || saved.endpoint != request.endpoint) {
          request.decline();
        }
      }
    }
    _notify();
  }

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
    for (final request in _trustRequests.toList()) {
      request.decline();
    }
    for (final id in _checks.keys.toList()) {
      _cancelCheck(id);
    }
    unawaited(_stopSearch());
    super.dispose();
  }
}

/// One running row check. A result counts only while the controller holds
/// this object for the scanner id.
class _RowCheck {
  _RowCheck(this.endpoint);

  final Uri endpoint;
  late final WsdClient client;
}
