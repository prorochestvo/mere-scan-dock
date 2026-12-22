import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/painting.dart';
import 'package:share_plus/share_plus.dart';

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
  /// [pickPath] returns the chosen path or null when the user dismisses it.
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

/// Shares through the system share sheet (iOS).
///
/// The share call returns when the sheet closes. The session keeps the PDF
/// until then and deletes it afterwards.
class ShareSheetExporter implements PdfExporter {
  /// [origin] returns the global rectangle that anchors the sheet on iPad
  /// (the Done button). [share] defaults to the `share_plus` plugin.
  ShareSheetExporter({
    Rect? Function()? origin,
    Future<ShareResult> Function(ShareParams params)? share,
  }) : _origin = origin ?? _noOrigin,
       _share = share ?? ((params) => SharePlus.instance.share(params));

  final Rect? Function() _origin;
  final Future<ShareResult> Function(ShareParams params) _share;

  static Rect? _noOrigin() => null;

  @override
  Future<ExportResult> export(File pdf, {required String suggestedName}) async {
    final result = await _share(
      ShareParams(
        files: [XFile(pdf.path, mimeType: 'application/pdf')],
        fileNameOverrides: [suggestedName],
        sharePositionOrigin: _origin(),
      ),
    );
    return result.status == ShareResultStatus.dismissed
        ? const ExportDismissed()
        : const ExportDone();
  }
}

/// Copies [from] to the path [to].
typedef CopyStep = Future<void> Function(File from, String to);

Future<void> _plainCopy(File from, String to) async {
  await from.copy(to);
}

/// Copies [source] to [destination] through a unique staging file and a
/// rename. On the staging path a failure leaves any existing file at
/// [destination] unchanged.
///
/// The staging file is `<destination>.<random>.part`, created exclusively;
/// only that file is deleted on failure. The macOS sandbox grants access to
/// the chosen file only. When staging is denied (EPERM, EACCES), the copy goes
/// straight to [destination]. An existing [destination] is first saved to a
/// backup directory under [backupRoot] (default: the system temporary
/// directory) and restored when the direct copy fails. If that restore also
/// fails, [destination] can hold partial data; the backup is kept and the
/// thrown [FileSystemException] names its path.
Future<void> savePdfAtomically(
  File source,
  String destination, {
  CopyStep copy = _plainCopy,
  Directory? backupRoot,
}) async {
  File? staging;
  try {
    staging = await _createStaging(destination);
    await source.copy(staging.path);
    await staging.rename(destination);
    return;
  } on FileSystemException catch (e) {
    if (staging != null) await _deleteQuietly(staging);
    if (!_isDenied(e)) rethrow;
  }
  await _copyDirect(source, destination, copy, backupRoot);
}

bool _isDenied(FileSystemException e) {
  final code = e.osError?.errorCode;
  return code == 1 || code == 13; // EPERM, EACCES
}

Future<File> _createStaging(String destination) async {
  final random = Random.secure();
  while (true) {
    final tag = random.nextInt(1 << 32).toRadixString(16);
    final file = File('$destination.$tag.part');
    try {
      await file.create(exclusive: true);
      return file;
    } on PathExistsException {
      continue; // The name belongs to someone else; try another.
    }
  }
}

Future<void> _copyDirect(
  File source,
  String destination,
  CopyStep copy,
  Directory? backupRoot,
) async {
  final target = File(destination);
  Directory? backupDir;
  File? backup;
  var keepBackup = false;
  try {
    if (await target.exists()) {
      backupDir = await (backupRoot ?? Directory.systemTemp).createTemp(
        'merescandock-backup-',
      );
      backup = await target.copy('${backupDir.path}/original');
    }
    try {
      await copy(source, destination);
    } on Object catch (error, stack) {
      if (backup != null) {
        try {
          await backup.copy(destination);
        } on FileSystemException {
          // Keep the only intact copy and tell the user where it is.
          keepBackup = true;
          throw FileSystemException(
            'The save failed and the original file could not be restored. '
            'A copy of the original is at ${backup.path}',
            destination,
          );
        }
      } else {
        await _deleteQuietly(target);
      }
      Error.throwWithStackTrace(error, stack);
    }
  } finally {
    if (backupDir != null && !keepBackup) {
      try {
        await backupDir.delete(recursive: true);
      } on FileSystemException {
        // The operating system clears temporary storage.
      }
    }
  }
}

Future<void> _deleteQuietly(File file) async {
  try {
    if (file.existsSync()) await file.delete();
  } on FileSystemException {
    // Nothing more to clean up.
  }
}
