import 'client.dart';
import 'model.dart';

/// Scans one platen page: capabilities, job creation, image retrieval.
///
/// Uses one job with `ImagesToTransfer=1`, so the scanner does not
/// rescan the same sheet.
Future<ScannedPage> scanOnePage(WsdClient client, {DateTime? now}) async {
  final caps = await client.getScannerElements();
  final settings = ScanSettings.defaults(caps);
  final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final name = 'merescandock-$stamp';
  final job = await client.createScanJob(settings, jobName: name);
  return client.retrieveImage(job, settings, documentName: name);
}
