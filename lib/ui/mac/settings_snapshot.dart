import '../scanner_controller.dart';

/// One saved scanner row in a [SettingsSnapshot].
class SettingsRow {
  const SettingsRow({
    required this.id,
    required this.address,
    required this.name,
    required this.userName,
    required this.foundName,
    required this.trusted,
    required this.state,
  });

  factory SettingsRow.fromJson(Map<String, Object?> json) => SettingsRow(
    id: json['id']! as String,
    address: json['address']! as String,
    name: json['name']! as String,
    userName: json['userName'] as String?,
    foundName: json['foundName'] as String?,
    trusted: json['trusted']! as bool,
    state: ScannerRowState.values.byName(json['state']! as String),
  );

  final String id;
  final String address;

  /// The name to show: user name, found name, then address.
  final String name;
  final String? userName;
  final String? foundName;

  /// True when a certificate fingerprint is saved.
  final bool trusted;
  final ScannerRowState state;

  Map<String, Object?> toJson() => {
    'id': id,
    'address': address,
    'name': name,
    'userName': userName,
    'foundName': foundName,
    'trusted': trusted,
    'state': state.name,
  };
}

/// One scanner a discovery pass found.
class SettingsFound {
  const SettingsFound({
    required this.endpoint,
    required this.name,
    required this.source,
  });

  factory SettingsFound.fromJson(Map<String, Object?> json) => SettingsFound(
    endpoint: json['endpoint']! as String,
    name: json['name']! as String,
    source: json['source']! as String,
  );

  final String endpoint;
  final String name;
  final String source;

  Map<String, Object?> toJson() => {
    'endpoint': endpoint,
    'name': name,
    'source': source,
  };
}

/// The certificate decision the Settings window must show.
class SettingsTrust {
  const SettingsTrust({
    required this.id,
    required this.kind,
    required this.scannerId,
    required this.scannerName,
    required this.address,
    required this.observedDigest,
    required this.storedDigest,
  });

  factory SettingsTrust.fromJson(Map<String, Object?> json) => SettingsTrust(
    id: json['id']! as int,
    kind: TrustKind.values.byName(json['kind']! as String),
    scannerId: json['scannerId']! as String,
    scannerName: json['scannerName']! as String,
    address: json['address']! as String,
    observedDigest: json['observedDigest']! as String,
    storedDigest: json['storedDigest'] as String?,
  );

  /// Names the request in a trust command.
  final int id;
  final TrustKind kind;
  final String scannerId;
  final String scannerName;
  final String address;
  final String observedDigest;
  final String? storedDigest;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'scannerId': scannerId,
    'scannerName': scannerName,
    'address': address,
    'observedDigest': observedDigest,
    'storedDigest': storedDigest,
  };
}

/// The view of the main engine state that the Settings engine shows.
///
/// A snapshot is newer than another when its [session] is higher, or when the
/// session is equal and its [revision] is higher.
class SettingsSnapshot {
  const SettingsSnapshot({
    required this.session,
    required this.revision,
    required this.scanners,
    required this.selectedId,
    required this.lockReason,
    required this.discoveryState,
    required this.discovered,
    required this.error,
    required this.trust,
    this.addAddressRequest,
  });

  factory SettingsSnapshot.fromJson(Map<String, Object?> json) =>
      SettingsSnapshot(
        session: json['session']! as int,
        revision: json['revision']! as int,
        scanners: [
          for (final r in json['scanners']! as List<Object?>)
            SettingsRow.fromJson(Map<String, Object?>.from(r! as Map)),
        ],
        selectedId: json['selectedId'] as String?,
        lockReason: json['lockReason'] as String?,
        discoveryState: DiscoveryState.values.byName(
          json['discoveryState']! as String,
        ),
        discovered: [
          for (final f in json['discovered']! as List<Object?>)
            SettingsFound.fromJson(Map<String, Object?>.from(f! as Map)),
        ],
        error: json['error'] as String?,
        addAddressRequest: json['addAddressRequest'] as int?,
        trust: json['trust'] == null
            ? null
            : SettingsTrust.fromJson(
                Map<String, Object?>.from(json['trust']! as Map),
              ),
      );

  final int session;
  final int revision;
  final List<SettingsRow> scanners;
  final String? selectedId;

  /// Why the selection is locked, or null when it is free.
  final String? lockReason;
  final DiscoveryState discoveryState;
  final List<SettingsFound> discovered;
  final String? error;
  final SettingsTrust? trust;

  /// The serial of a request to focus the address field, or null. A view
  /// handles each serial once.
  final int? addAddressRequest;

  /// True when this snapshot replaces [other].
  bool isNewerThan(SettingsSnapshot? other) =>
      other == null ||
      session > other.session ||
      (session == other.session && revision > other.revision);

  Map<String, Object?> toJson() => {
    'session': session,
    'revision': revision,
    'scanners': [for (final r in scanners) r.toJson()],
    'selectedId': selectedId,
    'lockReason': lockReason,
    'discoveryState': discoveryState.name,
    'discovered': [for (final f in discovered) f.toJson()],
    'error': error,
    'addAddressRequest': addAddressRequest,
    'trust': trust?.toJson(),
  };
}
