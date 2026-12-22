import 'dart:io';

import 'client.dart';
import 'envelope.dart';
import 'model.dart';

/// Scans one platen page: capabilities, job creation, image retrieval.
///
/// The image goes to a file in [tempDir]; the caller deletes it. Uses one job
/// with `ImagesToTransfer=1`, so the scanner does not rescan the same sheet.
Future<ScannedPage> scanOnePage(
  WsdClient client, {
  required Directory tempDir,
  DateTime? now,
}) async {
  final caps = await client.getScannerElements();
  final settings = ScanSettings.defaults(caps);
  final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final page = await client.scanPage(
    settings,
    jobName: 'merescandock-$stamp',
    tempDir: tempDir,
  );
  if (page == null) throw WsdProtocolException('the scanner returned no image');
  return page;
}
