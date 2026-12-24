import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/ui/address_store.dart';
import 'package:merescandock/ui/scanner_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

class MemoryStorage implements ScannerSnapshotStorage {
  MemoryStorage([this.text]);
  String? text;
  bool failWrite = false;
  int writes = 0;

  @override
  Future<String?> read() async => text;

  @override
  Future<void> write(String snapshot) async {
    if (failWrite) throw StateError('disk full');
    writes++;
    text = snapshot;
  }
}

final pin = 'ab' * 32;

String snapshot({
  Object version = 1,
  String? selected,
  List<Map<String, Object?>> scanners = const [],
}) => jsonEncode({
  'version': version,
  'selectedScannerId': selected,
  'scanners': scanners,
});

Map<String, Object?> record(String id, String address, {String? pinValue}) => {
  'id': id,
  'address': address,
  'userName': null,
  'foundName': null,
  'trustedCertificateSha256': pinValue,
};

void main() {
  late MemoryStorage storage;
  late List<String> traces;
  var counter = 0;

  setUp(() {
    storage = MemoryStorage();
    traces = [];
    counter = 0;
  });

  Future<ScannerStore> open({String? legacy, MemoryStorage? with_}) =>
      ScannerStore.load(
        storage: with_ ?? storage,
        legacy: MemoryStore(legacy),
        trace: (e, [d]) => traces.add('$e $d'),
        newId: () => 'id${++counter}',
      );

  group('round trip', () {
    test('keeps records, names, pin and selection across a reload', () async {
      final store = await open();
      final a = await store.add(' 192.0.2.10 ');
      final b = await store.add('http://192.0.2.11:8080/wsd');
      await store.rename(a.id, '  Office  ');
      await store.setFoundName(b.id, 'Found B');
      await store.setTrustedCertificate(b.id, pin);
      await store.select(b.id);

      final again = await open();
      expect(again.scanners.map((s) => s.id), [a.id, b.id]);
      expect(again.scanners[0].address, '192.0.2.10');
      expect(again.scanners[0].userName, 'Office');
      expect(again.scanners[1].foundName, 'Found B');
      expect(again.scanners[1].trustedCertificateSha256, pin);
      expect(again.selectedScannerId, b.id);
    });

    test('the first added scanner is selected, later ones are not', () async {
      final store = await open();
      final a = await store.add('192.0.2.10');
      await store.add('192.0.2.11');
      expect(store.selected?.id, a.id);
    });
  });

  group('names', () {
    test(
      'display falls back from user name to found name to address',
      () async {
        final store = await open();
        final s = await store.add('192.0.2.10');
        expect(store.scanners.single.displayName, '192.0.2.10');
        await store.setFoundName(s.id, ' Found ');
        expect(store.scanners.single.displayName, 'Found');
        await store.rename(s.id, 'Mine');
        expect(store.scanners.single.displayName, 'Mine');
        await store.setFoundName(s.id, 'Other');
        expect(store.scanners.single.userName, 'Mine');
        expect(store.scanners.single.foundName, 'Other');
      },
    );

    test('a blank rename clears the user name', () async {
      final store = await open();
      final s = await store.add('192.0.2.10');
      await store.setFoundName(s.id, 'Found');
      await store.rename(s.id, 'Mine');
      await store.rename(s.id, '   ');
      expect(store.scanners.single.userName, isNull);
      expect(store.scanners.single.displayName, 'Found');
    });
  });

  group('add', () {
    test('rejects user information and fragments', () async {
      final store = await open();
      for (final bad in [
        'http://user:pw@192.0.2.10/scanner',
        'http://user@192.0.2.10',
        'http://192.0.2.10/scanner#x',
        'not valid',
        '',
      ]) {
        await expectLater(store.add(bad), throwsFormatException, reason: bad);
      }
      expect(store.scanners, isEmpty);
      expect(storage.writes, 0);
    });

    test('duplicate addresses reuse the record and its pin', () async {
      final store = await open();
      final a = await store.add('192.0.2.10');
      await store.setTrustedCertificate(a.id, pin);
      for (final same in [
        '192.0.2.10:3911',
        'http://192.0.2.10:3911/scanner',
        ' 192.0.2.10 ',
      ]) {
        final again = await store.add(same);
        expect(again.id, a.id, reason: same);
        expect(again.trustedCertificateSha256, pin);
      }
      expect(store.scanners, hasLength(1));
    });

    test('host case and one trailing dot do not make a new endpoint', () async {
      final store = await open();
      final a = await store.add('Printer.Example.Invalid');
      expect(a.address, 'Printer.Example.Invalid');
      expect((await store.add('printer.example.invalid.')).id, a.id);
      expect(
        (await store.add('HTTP://PRINTER.EXAMPLE.INVALID:3911/scanner')).id,
        a.id,
      );
      expect(store.scanners, hasLength(1));
    });

    test('an IPv6 zone is escaped once', () async {
      final store = await open();
      final a = await store.add('fe80::1%en0');
      expect((await store.add('[fe80::1%25en0]')).id, a.id);
      expect(a.endpoint.toString(), 'http://[fe80::1%25en0]:3911/scanner');
      expect(store.scanners, hasLength(1));
    });

    test('distinct ports are distinct scanners', () async {
      final store = await open();
      await store.add('192.0.2.10');
      await store.add('192.0.2.10:8080');
      expect(store.scanners, hasLength(2));
    });
  });

  group('remove and pin', () {
    test('removal moves the selection in the same write', () async {
      final store = await open();
      final a = await store.add('192.0.2.10');
      final b = await store.add('192.0.2.11');
      await store.remove(a.id);
      expect(store.scanners.map((s) => s.id), [b.id]);
      expect(store.selectedScannerId, b.id);
      final again = await open();
      expect(again.selectedScannerId, b.id);
      await store.remove(b.id);
      expect(store.selectedScannerId, isNull);
    });

    test('pin removal persists', () async {
      final store = await open();
      final a = await store.add('192.0.2.10');
      await store.setTrustedCertificate(a.id, pin);
      await store.setTrustedCertificate(a.id, null);
      expect((await open()).scanners.single.trustedCertificateSha256, isNull);
    });

    test('an invalid pin is refused', () async {
      final store = await open();
      final a = await store.add('192.0.2.10');
      expect(
        () => store.setTrustedCertificate(a.id, 'AB' * 32),
        throwsArgumentError,
      );
    });
  });

  group('legacy migration', () {
    test('imports a valid address once, with empty names and no pin', () async {
      final store = await open(legacy: ' 192.0.2.10 ');
      final s = store.scanners.single;
      expect(s.address, '192.0.2.10');
      expect(s.userName, isNull);
      expect(s.foundName, isNull);
      expect(s.trustedCertificateSha256, isNull);
      expect(store.selectedScannerId, s.id);
      expect(storage.text, isNotNull);
      // The next launch reads the snapshot, not the legacy key.
      final again = await open(legacy: '192.0.2.99');
      expect(again.scanners.single.id, s.id);
      expect(again.scanners.single.address, '192.0.2.10');
    });

    test('empty, blank, absent and invalid legacy input start empty', () async {
      for (final legacy in [
        null,
        '',
        '   ',
        'bad host',
        'http://u@192.0.2.1',
      ]) {
        storage = MemoryStorage();
        traces.clear();
        final store = await open(legacy: legacy);
        expect(store.scanners, isEmpty, reason: '$legacy');
        expect(storage.text, isNull, reason: '$legacy');
        if (legacy == 'bad host') {
          expect(traces.join(), isNot(contains('bad host')));
          expect(traces, isNotEmpty);
        }
      }
    });

    test(
      'a saved empty snapshot does not bring the old scanner back',
      () async {
        final store = await open(legacy: '192.0.2.10');
        await store.remove(store.scanners.single.id);
        final again = await open(legacy: '192.0.2.10');
        expect(again.scanners, isEmpty);
      },
    );

    test(
      'a failed migration write is reported and nothing is adopted',
      () async {
        storage.failWrite = true;
        await expectLater(
          open(legacy: '192.0.2.10'),
          throwsA(isA<ScannerStoreWriteException>()),
        );
        expect(storage.text, isNull);
      },
    );

    test('the legacy key survives the migration', () async {
      SharedPreferences.setMockInitialValues({'scanner_address': '192.0.2.10'});
      final store = await ScannerStore.load(
        newId: () => 'x1',
        legacy: PreferencesAddressStore(),
      );
      expect(store.scanners.single.address, '192.0.2.10');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('scanner_address'), '192.0.2.10');
      expect(prefs.getString(PreferencesScannerSnapshotStorage.key), isNotNull);
    });
  });

  group('failures', () {
    test('a failed write keeps the prior state and reports', () async {
      final store = await open();
      final a = await store.add('192.0.2.10');
      storage.failWrite = true;
      await expectLater(
        store.add('192.0.2.11'),
        throwsA(isA<ScannerStoreWriteException>()),
      );
      await expectLater(
        store.rename(a.id, 'New'),
        throwsA(isA<ScannerStoreWriteException>()),
      );
      await expectLater(
        store.remove(a.id),
        throwsA(isA<ScannerStoreWriteException>()),
      );
      expect(store.scanners.single.userName, isNull);
      expect(store.selectedScannerId, a.id);
      expect(traces.join(), contains('write failed'));
    });

    test('corrupt or unsupported data starts empty and is traced', () async {
      final bad = <String>[
        'not json',
        '[]',
        '{}',
        snapshot(version: 2),
        snapshot(version: 1, selected: 'missing'),
        snapshot(scanners: [record('a', 'a b')]),
        snapshot(
          scanners: [record('a', '192.0.2.1'), record('a', '192.0.2.2')],
        ),
        snapshot(
          scanners: [record('a', '192.0.2.1'), record('b', '192.0.2.1:3911')],
        ),
        snapshot(scanners: [record('a', '192.0.2.1', pinValue: 'AB' * 32)]),
        snapshot(scanners: [record('a', '192.0.2.1', pinValue: 'ab')]),
        snapshot(scanners: [record('', '192.0.2.1')]),
      ];
      for (final text in bad) {
        traces.clear();
        final s = MemoryStorage(text);
        final store = await open(legacy: '192.0.2.10', with_: s);
        expect(store.scanners, isEmpty, reason: text);
        expect(s.text, text, reason: 'not overwritten');
        expect(traces, isNotEmpty, reason: text);
      }
    });

    test('a valid snapshot with a pin loads', () async {
      final s = MemoryStorage(
        snapshot(
          selected: 'a',
          scanners: [record('a', '192.0.2.1', pinValue: pin)],
        ),
      );
      final store = await open(with_: s);
      expect(store.selected?.trustedCertificateSha256, pin);
    });
  });
}
