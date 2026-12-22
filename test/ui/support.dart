import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:merescandock/trace.dart';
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
  SessionHarness(
    this.root, {
    MemoryStore? store,
    PdfExporter? exporter,
    ClientFactory? clientFactory,
    Future<Directory> Function()? tempRoot,
    Future<DebugTrace?> Function()? openTrace,
    PageProcessor? pageProcessor,
  }) : store = store ?? MemoryStore(),
       exporter = exporter ?? CapturingExporter() {
    deps = SessionDependencies(
      store: this.store,
      exporter: this.exporter,
      clientFactory:
          clientFactory ??
          (e, t) => WsdClient(e, trace: t, busyRetryDelays: const []),
      tempRoot: tempRoot ?? () async => root,
      openTrace: openTrace ?? () async => null,
      pageProcessor: pageProcessor,
    );
    session = ScanSession(deps);
  }

  final Directory root;
  final MemoryStore store;
  final PdfExporter exporter;
  CapturingExporter get captured => exporter as CapturingExporter;
  late final SessionDependencies deps;
  late final ScanSession session;

  /// Files that remain under the temporary root.
  List<FileSystemEntity> leftovers() => root.listSync(recursive: true);
}

/// Page sizes found in `/MediaBox` entries of a PDF.
int pdfPageCount(Uint8List pdf) => RegExp(
  r'/Type\s*/Page\b(?!s)',
).allMatches(String.fromCharCodes(pdf)).length;

/// Width and height of every `/MediaBox`, in PDF page order.
List<(double, double)> pdfMediaBoxes(Uint8List pdf) =>
    RegExp(
      r'/MediaBox\s*\[\s*0(?:\.0+)?\s+0(?:\.0+)?\s+([\d.]+)\s+([\d.]+)',
    ).allMatches(String.fromCharCodes(pdf)).map((m) {
      return (double.parse(m[1]!), double.parse(m[2]!));
    }).toList();

/// An exporter that waits for [release] and records what it saw.
class GatedExporter implements PdfExporter {
  final started = Completer<void>();
  final release = Completer<void>();
  int calls = 0;
  bool pdfExistedWhileWaiting = false;

  @override
  Future<ExportResult> export(File pdf, {required String suggestedName}) async {
    calls++;
    started.complete();
    await release.future;
    pdfExistedWhileWaiting = pdf.existsSync();
    return const ExportDone('/example/scan.pdf');
  }
}

/// A client whose `scanPage` waits for [gate] after the real call returns.
class GatedClient extends WsdClient {
  GatedClient(super.endpoint, this.gate) : super(busyRetryDelays: const []);
  final Future<void> gate;
  final returned = Completer<void>();

  @override
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
  }) async {
    final page = await super.scanPage(
      settings,
      jobName: jobName,
      tempDir: tempDir,
    );
    returned.complete();
    await gate;
    return page;
  }
}
