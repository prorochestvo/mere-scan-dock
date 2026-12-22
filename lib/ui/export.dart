import 'dart:io';

import 'package:file_selector/file_selector.dart';

/// The result of an export.
sealed class ExportResult {
  const ExportResult();
}

/// The PDF left the app. [where] is a path or null when the target is not a
/// file (for example a share sheet).
final class ExportDone extends ExportResult {
  const ExportDone([this.where]);
  final String? where;
}

/// The user dismissed the export. The pages stay in the session.
final class ExportDismissed extends ExportResult {
  const ExportDismissed();
}

/// Moves a finished PDF out of the app.
///
/// This is the seam for platform export. The macOS save dialog implements it
/// here; the iOS share sheet replaces it. The session keeps [pdf] until
/// [export] returns and deletes it afterwards. A failure throws.
abstract interface class PdfExporter {
  Future<ExportResult> export(File pdf, {required String suggestedName});
}

/// Saves through the system save dialog (macOS).
class SaveDialogExporter implements PdfExporter {
  /// [pickPath] returns the chosen path or null; tests replace it.
  SaveDialogExporter({Future<String?> Function(String suggestedName)? pickPath})
    : _pickPath = pickPath ?? _showSaveDialog;

  final Future<String?> Function(String suggestedName) _pickPath;

  @override
  Future<ExportResult> export(File pdf, {required String suggestedName}) async {
    final path = await _pickPath(suggestedName);
    if (path == null) return const ExportDismissed();
    await savePdfAtomically(pdf, path);
    return ExportDone(path);
  }

  static Future<String?> _showSaveDialog(String suggestedName) async {
    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PDF', extensions: ['pdf']),
      ],
    );
    return location?.path;
  }
}

/// Copies [source] to [destination] through a temporary file and a rename,
/// so a failure leaves any existing file at [destination] unchanged.
///
/// The macOS sandbox grants access to the chosen file only. When the
/// temporary sibling is denied, the copy goes straight to [destination].
Future<void> savePdfAtomically(File source, String destination) async {
  final temp = File('$destination.part');
  try {
    await source.copy(temp.path);
    await temp.rename(destination);
  } on FileSystemException catch (e) {
    await _deleteQuietly(temp);
    final code = e.osError?.errorCode;
    if (code != 1 && code != 13) rethrow; // EPERM, EACCES
    await source.copy(destination);
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (file.existsSync()) await file.delete();
  } on FileSystemException {
    // Nothing more to clean up.
  }
}
