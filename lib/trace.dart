import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Appends WS-Scan protocol events to a debug trace file.
///
/// The file is in the app support directory, outside the repository.
/// It can hold the scanner address: do not commit it.
class DebugTrace {
  DebugTrace._(this.file);

  final File file;

  static Future<DebugTrace> open() async {
    final dir = await getApplicationSupportDirectory();
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final file = File('${dir.path}/traces/wsd-$stamp.log');
    await file.parent.create(recursive: true);
    return DebugTrace._(file);
  }

  void call(String event, [String? detail]) {
    final line =
        '[${DateTime.now().toIso8601String()}] $event\n'
        '${detail == null ? '' : '$detail\n'}';
    file.writeAsStringSync(line, mode: FileMode.append, flush: true);
  }
}
