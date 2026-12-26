import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:merescan/document/document.dart';
import 'package:merescan/trace.dart';
import 'package:merescan/ui/address_store.dart';
import 'package:merescan/ui/discovery/discovery.dart';
import 'package:merescan/ui/export.dart';
import 'package:merescan/ui/scan_session.dart';
import 'package:merescan/ui/scanner_controller.dart';
import 'package:merescan/ui/scanner_store.dart';
import 'package:merescan/ui/wakelock.dart';
import 'package:merescan/wsd/wsd.dart';

class MemoryStore implements AddressStore {
  MemoryStore([this.value]);
  String? value;

  @override
  Future<String?> load() async => value;

  @override
  Future<void> save(String address) async => value = address;
}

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

class BlockableStorage extends MemoryStorage {
  BlockableStorage([super.text]);
  Completer<void>? _writeGate;
  Completer<void>? _writeStarted;

  void blockNextWrite() {
    _writeGate = Completer<void>();
    _writeStarted = Completer<void>();
  }

  Future<void> get writeStarted => _writeStarted!.future;

  void releaseWrite() => _writeGate!.complete();

  @override
  Future<void> write(String snapshot) async {
    final gate = _writeGate;
    if (gate != null) {
      _writeStarted!.complete();
      await gate.future;
      _writeGate = null;
    }
    await super.write(snapshot);
  }
}

/// Keeps the exported PDF bytes in memory.
class CapturingExporter implements DocumentExporter {
  Uint8List? bytes;
  Object? failWith;
  bool dismiss = false;
  int calls = 0;

  @override
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  }) async {
    calls++;
    if (failWith != null) throw failWith!;
    if (dismiss) return const ExportDismissed();
    bytes = files.single.readAsBytesSync();
    return ExportDone('/example/${names.single}');
  }
}

/// Records wakelock calls without the plugin.
class FakeWakelock implements ScreenWakelock {
  final events = <String>[];
  bool get held => _depth > 0;
  int _depth = 0;

  @override
  Future<void> acquire() async {
    events.add('acquire');
    _depth++;
  }

  @override
  Future<void> release() async {
    events.add('release');
    _depth--;
  }
}

extension TestExport on ScanSession {
  /// Exports all pages as one PDF named `scan.pdf`.
  Future<void> exportPdf() =>
      export(const ExportOptions(format: ExportFormat.pdf, baseName: 'scan'));
}

class SessionHarness {
  SessionHarness(
    this.root, {
    MemoryStore? store,
    MemoryStorage? storage,
    DocumentExporter? exporter,
    ClientFactory? clientFactory,
    Future<Directory> Function()? tempRoot,
    Future<DebugTrace?> Function()? openTrace,
    PageProcessor? pageProcessor,
    FakeWakelock? wakelock,
    DateTime Function()? now,
    ClientFactory? rowClientFactory,
    ScannerDiscovery? discovery,
    Duration rowTimeout = const Duration(seconds: 5),
  }) : store = store ?? MemoryStore(),
       storage = storage ?? MemoryStorage(),
       wakelock = wakelock ?? FakeWakelock(),
       exporter = exporter ?? CapturingExporter() {
    deps = SessionDependencies(
      exporter: this.exporter,
      clientFactory:
          clientFactory ??
          (e, t, {pin}) => WsdClient(e, trace: t, busyRetryDelays: const []),
      tempRoot: tempRoot ?? () async => root,
      openTrace: openTrace ?? () async => null,
      pageProcessor: pageProcessor,
      wakelock: this.wakelock,
      now: now,
    );
    controller = ScannerController(
      storage: this.storage,
      legacy: this.store,
      newId: () => 'scanner-${++_ids}',
      rowClientFactory:
          rowClientFactory ??
          (e, t, {pin}) => WsdClient(e, trace: t, busyRetryDelays: const []),
      discovery: discovery,
      rowTimeout: rowTimeout,
    );
    session = ScanSession(deps, controller);
  }

  final Directory root;
  final MemoryStore store;
  final MemoryStorage storage;
  int _ids = 0;
  late final ScannerController controller;
  final DocumentExporter exporter;
  final FakeWakelock wakelock;
  CapturingExporter get captured => exporter as CapturingExporter;
  late final SessionDependencies deps;
  late final ScanSession session;

  /// Saves [address], selects it and waits for the connection attempt.
  Future<void> connect(String address) async {
    await controller.addAndSelect(address);
    await session.connect();
  }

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
class GatedExporter implements DocumentExporter {
  final started = Completer<void>();
  final release = Completer<void>();
  int calls = 0;
  bool pdfExistedWhileWaiting = false;

  @override
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  }) async {
    calls++;
    started.complete();
    await release.future;
    pdfExistedWhileWaiting = files.single.existsSync();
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
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) async {
    final page = await super.scanPage(
      settings,
      jobName: jobName,
      tempDir: tempDir,
      onJob: onJob,
      onProgress: onProgress,
    );
    returned.complete();
    await gate;
    return page;
  }
}

/// A directory whose `createTemp` waits for [gate] when it is set. Children
/// it creates share the same gate holder.
class GatedDirectory implements Directory {
  GatedDirectory(this.inner, this.holder);
  final Directory inner;
  final GateHolder holder;

  @override
  String get path => inner.path;

  @override
  Uri get uri => inner.uri;

  @override
  Future<Directory> createTemp([String? prefix]) async {
    final gate = holder.gate;
    if (gate != null) {
      holder.waiting.complete();
      await gate;
    }
    return GatedDirectory(await inner.createTemp(prefix), holder);
  }

  @override
  Future<Directory> create({bool recursive = false}) async {
    await inner.create(recursive: recursive);
    return this;
  }

  @override
  Future<bool> exists() => inner.exists();

  @override
  bool existsSync() => inner.existsSync();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      inner.delete(recursive: recursive);

  @override
  void deleteSync({bool recursive = false}) =>
      inner.deleteSync(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The gate shared by a tree of [GatedDirectory] objects.
class GateHolder {
  Future<void>? gate;
  final waiting = Completer<void>();
}

/// A client that counts `scanPage` calls.
class CountingClient extends WsdClient {
  CountingClient(super.endpoint) : super(busyRetryDelays: const []);
  int scans = 0;

  @override
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) {
    scans++;
    return super.scanPage(
      settings,
      jobName: jobName,
      tempDir: tempDir,
      onJob: onJob,
      onProgress: onProgress,
    );
  }
}
