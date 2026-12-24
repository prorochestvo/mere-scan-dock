import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../wsd/wsd.dart';
import 'address_store.dart';

/// A scanner the user saved.
class SavedScanner {
  const SavedScanner({
    required this.id,
    required this.address,
    this.userName,
    this.foundName,
    this.trustedCertificateSha256,
  });

  /// Stable local identifier. It never leaves the device.
  final String id;

  /// The address as the user entered it.
  final String address;

  /// The name the user gave. Null when the user gave none.
  final String? userName;

  /// The name the scanner reported. Null until the scanner answers.
  final String? foundName;

  /// SHA-256 of the trusted leaf certificate: 64 lowercase hexadecimal
  /// characters. Null when no certificate is trusted.
  final String? trustedCertificateSha256;

  /// The user name, then the found name, then the address.
  String get displayName => userName ?? foundName ?? address;

  /// The endpoint identity of the scanner.
  Uri get endpoint => scannerEndpoint(address);

  SavedScanner _copy({
    Object? userName = _keep,
    Object? foundName = _keep,
    Object? trustedCertificateSha256 = _keep,
  }) => SavedScanner(
    id: id,
    address: address,
    userName: identical(userName, _keep) ? this.userName : userName as String?,
    foundName: identical(foundName, _keep)
        ? this.foundName
        : foundName as String?,
    trustedCertificateSha256: identical(trustedCertificateSha256, _keep)
        ? this.trustedCertificateSha256
        : trustedCertificateSha256 as String?,
  );

  Map<String, Object?> _toJson() => {
    'id': id,
    'address': address,
    'userName': userName,
    'foundName': foundName,
    'trustedCertificateSha256': trustedCertificateSha256,
  };
}

const Object _keep = Object();

/// The snapshot cannot be written. The previous state stays in use.
class ScannerStoreWriteException implements Exception {
  const ScannerStoreWriteException([this.cause]);
  final Object? cause;

  @override
  String toString() => 'The saved scanners cannot be written.';
}

/// Holds the text of the saved scanner snapshot.
abstract interface class ScannerSnapshotStorage {
  Future<String?> read();

  /// Throws when the write fails.
  Future<void> write(String snapshot);
}

/// Stores the snapshot as one string with `shared_preferences`.
class PreferencesScannerSnapshotStorage implements ScannerSnapshotStorage {
  static const key = 'saved_scanners_v1';

  @override
  Future<String?> read() async =>
      (await SharedPreferences.getInstance()).getString(key);

  @override
  Future<void> write(String snapshot) async {
    final ok = await (await SharedPreferences.getInstance()).setString(
      key,
      snapshot,
    );
    if (!ok) throw StateError('shared_preferences refused the write');
  }
}

/// The saved scanners, the selected one, and their persistence.
///
/// Every change writes the whole snapshot first. When the write fails the
/// change is dropped and [ScannerStoreWriteException] is thrown.
class ScannerStore {
  ScannerStore._(
    this._storage,
    this._trace,
    this._newId,
    this._scanners,
    this._selectedId,
  );

  static const _version = 1;
  static final _sha256 = RegExp(r'^[0-9a-f]{64}$');

  final ScannerSnapshotStorage _storage;
  final WsdTrace? _trace;
  final String Function() _newId;
  List<SavedScanner> _scanners;
  String? _selectedId;

  /// Loads the saved scanners.
  ///
  /// When no snapshot exists, a valid non-empty address of [legacy] becomes
  /// the single selected scanner, and the snapshot is written before this
  /// returns. The legacy value stays in place for rollback. A corrupt or
  /// unsupported snapshot gives an empty store; the stored text is not
  /// changed. Throws [ScannerStoreWriteException] when the migration cannot
  /// be written.
  static Future<ScannerStore> load({
    ScannerSnapshotStorage? storage,
    AddressStore? legacy,
    WsdTrace? trace,
    String Function()? newId,
  }) async {
    final s = storage ?? PreferencesScannerSnapshotStorage();
    final id = newId ?? _randomId;
    String? text;
    try {
      text = await s.read();
    } on Object catch (e) {
      trace?.call('scanner store', 'read failed: ${e.runtimeType}');
      return ScannerStore._(s, trace, id, const [], null);
    }
    if (text != null) {
      try {
        final (list, selected) = _decode(text);
        return ScannerStore._(s, trace, id, list, selected);
      } on FormatException catch (e) {
        trace?.call('scanner store', 'snapshot ignored: ${e.message}');
        return ScannerStore._(s, trace, id, const [], null);
      }
    }
    final store = ScannerStore._(s, trace, id, const [], null);
    final address = await _readLegacy(legacy, trace);
    if (address != null) {
      final scanner = SavedScanner(id: id(), address: address);
      await store._commit([scanner], scanner.id);
    }
    return store;
  }

  /// The saved scanners in display order.
  List<SavedScanner> get scanners => List.unmodifiable(_scanners);

  /// The id of the selected scanner, or null.
  String? get selectedScannerId => _selectedId;

  /// The selected scanner, or null.
  SavedScanner? get selected => _byId(_selectedId);

  /// Saves the scanner at [address]. A scanner with the same endpoint is
  /// returned as it is. Throws [FormatException] for an invalid address.
  Future<SavedScanner> add(String address) async {
    final entered = address.trim();
    final key = scannerEndpoint(entered).toString();
    for (final s in _scanners) {
      if (s.endpoint.toString() == key) return s;
    }
    final scanner = SavedScanner(id: _newId(), address: entered);
    await _commit([..._scanners, scanner], _selectedId ?? scanner.id);
    return scanner;
  }

  /// Selects the scanner [id]. An unknown id changes nothing.
  Future<void> select(String id) async {
    if (_byId(id) == null || id == _selectedId) return;
    await _commit(_scanners, id);
  }

  /// Sets the user name. A blank [name] clears it.
  Future<void> rename(String id, String name) =>
      _update(id, (s) => s._copy(userName: _blankToNull(name)));

  /// Sets the name the scanner reported. The user name stays.
  Future<void> setFoundName(String id, String? name) =>
      _update(id, (s) => s._copy(foundName: _blankToNull(name)));

  /// Sets or clears the trusted certificate. A set value must be 64 lowercase
  /// hexadecimal characters.
  Future<void> setTrustedCertificate(String id, String? sha256) {
    if (sha256 != null && !_sha256.hasMatch(sha256)) {
      throw ArgumentError.value(sha256, 'sha256', 'Not a SHA-256 digest.');
    }
    return _update(id, (s) => s._copy(trustedCertificateSha256: sha256));
  }

  /// Removes the scanner [id]. When it was selected, the first remaining
  /// scanner becomes selected. Both changes publish together.
  Future<void> remove(String id) async {
    if (_byId(id) == null) return;
    final rest = _scanners.where((s) => s.id != id).toList();
    final selected = id == _selectedId
        ? (rest.isEmpty ? null : rest.first.id)
        : _selectedId;
    await _commit(rest, selected);
  }

  SavedScanner? _byId(String? id) {
    for (final s in _scanners) {
      if (s.id == id) return s;
    }
    return null;
  }

  Future<void> _update(
    String id,
    SavedScanner Function(SavedScanner) change,
  ) async {
    if (_byId(id) == null) return;
    await _commit([
      for (final s in _scanners) s.id == id ? change(s) : s,
    ], _selectedId);
  }

  Future<void> _commit(List<SavedScanner> scanners, String? selected) async {
    final text = jsonEncode({
      'version': _version,
      'selectedScannerId': selected,
      'scanners': [for (final s in scanners) s._toJson()],
    });
    try {
      await _storage.write(text);
    } on Object catch (e) {
      _trace?.call('scanner store', 'write failed: ${e.runtimeType}');
      throw ScannerStoreWriteException(e);
    }
    _scanners = List.unmodifiable(scanners);
    _selectedId = selected;
  }

  static Future<String?> _readLegacy(
    AddressStore? legacy,
    WsdTrace? trace,
  ) async {
    if (legacy == null) return null;
    final String? raw;
    try {
      raw = await legacy.load();
    } on Object catch (e) {
      trace?.call('scanner store', 'legacy read failed: ${e.runtimeType}');
      return null;
    }
    final text = raw?.trim() ?? '';
    if (text.isEmpty) return null;
    try {
      scannerEndpoint(text);
    } on FormatException {
      trace?.call('scanner store', 'legacy address ignored: not valid');
      return null;
    }
    return text;
  }

  static (List<SavedScanner>, String?) _decode(String text) {
    final Object? root;
    try {
      root = jsonDecode(text);
    } on FormatException {
      throw const FormatException('not JSON');
    }
    if (root is! Map<String, Object?>) {
      throw const FormatException('not an object');
    }
    final version = root['version'];
    if (version is! int) throw const FormatException('no version');
    if (version != _version) {
      throw FormatException('unsupported version $version');
    }
    final items = root['scanners'];
    final selected = root['selectedScannerId'];
    if (items is! List<Object?>) throw const FormatException('no scanners');
    if (selected != null && selected is! String) {
      throw const FormatException('bad selection');
    }
    final list = <SavedScanner>[];
    final ids = <String>{};
    final endpoints = <String>{};
    for (final item in items) {
      if (item is! Map<String, Object?>) {
        throw const FormatException('bad record');
      }
      final id = item['id'];
      final address = item['address'];
      final userName = item['userName'];
      final foundName = item['foundName'];
      final pin = item['trustedCertificateSha256'];
      if (id is! String || id.isEmpty || !ids.add(id)) {
        throw const FormatException('bad id');
      }
      if (address is! String) throw const FormatException('bad address');
      try {
        if (!endpoints.add(scannerEndpoint(address).toString())) {
          throw const FormatException('duplicate address');
        }
      } on FormatException {
        throw const FormatException('bad address');
      }
      if ((userName != null && userName is! String) ||
          (foundName != null && foundName is! String)) {
        throw const FormatException('bad name');
      }
      if (pin != null && (pin is! String || !_sha256.hasMatch(pin))) {
        throw const FormatException('bad certificate digest');
      }
      list.add(
        SavedScanner(
          id: id,
          address: address.trim(),
          userName: _blankToNull(userName as String?),
          foundName: _blankToNull(foundName as String?),
          trustedCertificateSha256: pin as String?,
        ),
      );
    }
    if (selected != null && !ids.contains(selected)) {
      throw const FormatException('unknown selection');
    }
    return (List.unmodifiable(list), selected as String?);
  }

  static String? _blankToNull(String? text) {
    final t = text?.trim();
    return t == null || t.isEmpty ? null : t;
  }

  static final _random = Random.secure();

  static String _randomId() => List.generate(
    16,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}
