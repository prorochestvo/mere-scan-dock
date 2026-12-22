import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Appends WS-Scan protocol events to a debug trace file.
///
/// The file is in the app support directory, outside the repository.
/// It holds full SOAP responses: the scanner address, device name,
/// location, and identifiers. Do not commit it. Release builds write no
/// trace.
class DebugTrace {
  DebugTrace._(this.file);

  final File file;

  /// Number of trace files kept, the new one included.
  static const keepFiles = 10;

  /// Opens a new trace file, or returns null in a release build.
  ///
  /// A release build never traces; [enabled] can only switch tracing off.
  /// [directory] overrides the application support directory.
  static Future<DebugTrace?> open({Directory? directory, bool? enabled}) async {
    if (kReleaseMode || enabled == false) return null;
    final base = directory ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/traces');
    await dir.create(recursive: true);
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final file = File('${dir.path}/wsd-$stamp.log');
    file.writeAsStringSync('', flush: true);
    prune(dir, keep: keepFiles);
    return DebugTrace._(file);
  }

  /// Deletes the oldest `wsd-*.log` files of [dir] beyond [keep].
  static void prune(Directory dir, {required int keep}) {
    try {
      final files = dir.listSync().whereType<File>().where((f) {
        final name = f.uri.pathSegments.last;
        return name.startsWith('wsd-') && name.endsWith('.log');
      }).toList()..sort((a, b) => a.path.compareTo(b.path));
      for (final f in files.take(
        (files.length - keep).clamp(0, files.length),
      )) {
        f.deleteSync();
      }
    } on FileSystemException {
      // Pruning must not block a scan.
    }
  }

  void call(String event, [String? detail]) {
    final line =
        '[${DateTime.now().toIso8601String()}] $event\n'
        '${detail == null ? '' : '$detail\n'}';
    file.writeAsStringSync(line, mode: FileMode.append, flush: true);
  }
}
