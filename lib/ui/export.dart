import 'dart:io';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/painting.dart';
import 'package:share_plus/share_plus.dart';

import '../document/image_export.dart';

/// The result of an export.
sealed class ExportResult {
  const ExportResult();
}

/// The files left the app. [where] is a path or null when the target is not a
/// file (for example a share sheet).
final class ExportDone extends ExportResult {
  const ExportDone([this.where]);
  final String? where;
}

/// The user dismissed the export. The pages stay in the session.
final class ExportDismissed extends ExportResult {
  const ExportDismissed();
}

/// An export failed. [failedName] is the name of the file that failed and
/// [savedCount] is the number of files saved before it. [cause] is the
/// original error.
final class ExportFailure implements Exception {
  const ExportFailure({
    required this.failedName,
    required this.savedCount,
    required this.cause,
  });

  final String failedName;
  final int savedCount;
  final Object cause;

  @override
  String toString() =>
      'ExportFailure($failedName after $savedCount saved): $cause';
}

/// Moves finished files out of the app.
///
/// This is the seam for platform export. The macOS save and folder panels
/// implement it here; the iOS share sheet replaces it. [names] holds the final
/// file name (with extension) of each entry of [files]. The session keeps
/// [files] until [export] returns and deletes them afterwards. A failure
/// throws one [ExportFailure].
abstract interface class DocumentExporter {
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  });
}

void _checkArguments(List<File> files, List<String> names) {
  if (files.isEmpty || files.length != names.length) {
    throw ArgumentError('files and names must be non-empty and equal in size');
  }
}

/// Saves through the system save or folder panel (macOS).
///
/// One file opens the save panel. Several files open a folder panel; each
/// file gets a free name in that folder and an existing file is never
/// overwritten.
class SaveDialogExporter implements DocumentExporter {
  /// [pickPath] returns the chosen path or null when the user dismisses the
  /// save panel. [pickDirectory] does the same for the folder panel.
  SaveDialogExporter({
    Future<String?> Function(String suggestedName, ExportFormat format)?
    pickPath,
    Future<String?> Function()? pickDirectory,
  }) : _pickPath = pickPath ?? _showSaveDialog,
       _pickDirectory = pickDirectory ?? getDirectoryPath;

  final Future<String?> Function(String suggestedName, ExportFormat format)
  _pickPath;
  final Future<String?> Function() _pickDirectory;

  @override
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  }) async {
    _checkArguments(files, names);
    if (files.length == 1) {
      final path = await _pickPath(names.single, format);
      if (path == null) return const ExportDismissed();
      try {
        await saveFileAtomically(files.single, path);
      } on Object catch (e) {
        throw ExportFailure(failedName: names.single, savedCount: 0, cause: e);
      }
      return ExportDone(path);
    }
    final directory = await _pickDirectory();
    if (directory == null) return const ExportDismissed();
    for (var i = 0; i < files.length; i++) {
      File? reserved;
      try {
        reserved = await _reserveName(directory, names[i]);
        await saveFileAtomically(files[i], reserved.path);
      } on Object catch (e) {
        if (reserved != null) await _deleteQuietly(reserved);
        throw ExportFailure(failedName: names[i], savedCount: i, cause: e);
      }
    }
    return ExportDone(directory);
  }

  static Future<String?> _showSaveDialog(
    String suggestedName,
    ExportFormat format,
  ) async {
    final location = await getSaveLocation(
      suggestedName: suggestedName,
      acceptedTypeGroups: [_typeGroup(format)],
    );
    return location?.path;
  }

  static XTypeGroup _typeGroup(ExportFormat format) => switch (format) {
    ExportFormat.pdf => const XTypeGroup(label: 'PDF', extensions: ['pdf']),
    ExportFormat.png => const XTypeGroup(label: 'PNG', extensions: ['png']),
    ExportFormat.jpeg => const XTypeGroup(
      label: 'JPEG',
      extensions: ['jpg', 'jpeg'],
    ),
  };

  /// Creates an empty file named [name] in [directory], or `name (2)`,
  /// `name (3)`, and so on before the extension when the name is taken.
  static Future<File> _reserveName(String directory, String name) async {
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final ext = dot > 0 ? name.substring(dot) : '';
    for (var n = 1; ; n++) {
      final candidate = File(
        n == 1 ? '$directory/$name' : '$directory/$stem ($n)$ext',
      );
      try {
        await candidate.create(exclusive: true);
        return candidate;
      } on PathExistsException {
        continue;
      }
    }
  }
}

/// Shares through the system share sheet (iOS).
///
/// The share call returns when the sheet closes. The session keeps the files
/// until then and deletes them afterwards.
class ShareSheetExporter implements DocumentExporter {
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
  Future<ExportResult> export(
    List<File> files, {
    required ExportFormat format,
    required List<String> names,
  }) async {
    _checkArguments(files, names);
    final ShareResult result;
    try {
      result = await _share(
        ShareParams(
          files: [
            for (final f in files) XFile(f.path, mimeType: format.mimeType),
          ],
          fileNameOverrides: names,
          sharePositionOrigin: _origin(),
        ),
      );
    } on Object catch (e) {
      throw ExportFailure(failedName: names.first, savedCount: 0, cause: e);
    }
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
Future<void> saveFileAtomically(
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
