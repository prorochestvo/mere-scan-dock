import 'dart:io';
import 'dart:typed_data';

import 'package:merescandock/ui/address_store.dart';
import 'package:merescandock/ui/export.dart';
import 'package:merescandock/ui/scan_session.dart';
import 'package:merescandock/wsd/wsd.dart';

class MemoryStore implements AddressStore {
  MemoryStore([this.value]);
  String? value;

  @override
  Future<String?> load() async => value;

  @override
  Future<void> save(String address) async => value = address;
}

/// Keeps the exported PDF bytes in memory.
class CapturingExporter implements PdfExporter {
  Uint8List? bytes;
  Object? failWith;
  bool dismiss = false;
  int calls = 0;

  @override
  Future<ExportResult> export(File pdf, {required String suggestedName}) async {
    calls++;
    if (failWith != null) throw failWith!;
    if (dismiss) return const ExportDismissed();
    bytes = pdf.readAsBytesSync();
    return ExportDone('/example/$suggestedName');
  }
}

class SessionHarness {
  SessionHarness(this.root, {MemoryStore? store, CapturingExporter? exporter})
    : store = store ?? MemoryStore(),
      exporter = exporter ?? CapturingExporter() {
    deps = SessionDependencies(
      store: this.store,
      exporter: this.exporter,
      clientFactory: (e, t) =>
          WsdClient(e, trace: t, busyRetryDelays: const []),
      tempRoot: () async => root,
      openTrace: () async => null,
    );
    session = ScanSession(deps);
  }

  final Directory root;
  final MemoryStore store;
  final CapturingExporter exporter;
  late final SessionDependencies deps;
  late final ScanSession session;

  /// Files that remain under the temporary root.
  List<FileSystemEntity> leftovers() => root.listSync(recursive: true);
}

/// Page sizes found in `/MediaBox` entries of a PDF.
int pdfPageCount(Uint8List pdf) => RegExp(
  r'/Type\s*/Page\b(?!s)',
).allMatches(String.fromCharCodes(pdf)).length;
