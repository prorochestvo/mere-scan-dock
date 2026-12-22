import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'document/pdf_document.dart';
import 'trace.dart';
import 'wsd/wsd.dart';

void main() => runApp(const MereScanDockApp());

class MereScanDockApp extends StatelessWidget {
  const MereScanDockApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mere Scan Dock',
      theme: ThemeData(colorSchemeSeed: Colors.blueGrey),
      home: const ScanScreen(),
    );
  }
}

class ScanScreen extends StatefulWidget {
  const ScanScreen({super.key});

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  final _host = TextEditingController();
  bool _busy = false;
  String _status = 'Enter the scanner address, then scan.';
  Uint8List? _pdf;

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final input = _host.text.trim();
    if (input.isEmpty) return;
    setState(() {
      _busy = true;
      _pdf = null;
      _status = 'Scanning. A large page can take several minutes.';
    });
    WsdClient? client;
    DebugTrace? trace;
    try {
      final t = trace = await DebugTrace.open();
      client = WsdClient(scannerEndpoint(input), trace: t.call);
      final dir = await Directory.systemTemp.createTemp('scan');
      ScannedPage? page;
      final Uint8List pdf;
      try {
        page = await scanOnePage(
          client,
          tempDir: await getTemporaryDirectory(),
        );
        final processed = await processPage(page, directory: dir, index: 0);
        pdf = await buildPdf([processed]);
      } finally {
        _deleteQuietly(page?.file);
        _deleteQuietly(dir);
      }
      setState(() {
        _pdf = pdf;
        _status = 'Scan complete. Trace: ${t.file.path}';
      });
    } on Exception catch (e) {
      final where = trace == null ? '' : '\nTrace: ${trace.file.path}';
      setState(() => _status = 'Scan failed: $e$where');
    } finally {
      client?.close();
      setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final pdf = _pdf;
    if (pdf == null) return;
    final location = await getSaveLocation(
      suggestedName: 'scan.pdf',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'PDF', extensions: ['pdf']),
      ],
    );
    if (location == null) return;
    await XFile.fromData(
      pdf,
      mimeType: 'application/pdf',
      name: 'scan.pdf',
    ).saveTo(location.path);
    setState(() => _status = 'Saved to ${location.path}');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mere Scan Dock')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _host,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Scanner address',
                hintText: '192.0.2.10',
              ),
              onSubmitted: (_) => _scan(),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                FilledButton(
                  onPressed: _busy ? null : _scan,
                  child: const Text('Scan'),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: _busy || _pdf == null ? null : _save,
                  child: const Text('Save PDF'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            SelectableText(_status),
          ],
        ),
      ),
    );
  }
}

/// Deletes a temporary file or directory; a failure must not hide the
/// result of the scan.
void _deleteQuietly(FileSystemEntity? entity) {
  try {
    entity?.deleteSync(recursive: true);
  } on FileSystemException {
    // Ignore: the operating system clears temporary storage.
  }
}
