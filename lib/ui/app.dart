import 'dart:io';

import 'package:flutter/material.dart';

import 'address_store.dart';
import 'export.dart';
import 'scan_screen.dart';
import 'scan_session.dart';

/// The global rectangle of the widget with [key], or null when it is not laid
/// out. The share sheet needs it on iPad.
Rect? globalRectOf(GlobalKey key) {
  final box = key.currentContext?.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// The application. [dependencies] default to the macOS platform parts.
class MereScanDockApp extends StatefulWidget {
  const MereScanDockApp({super.key, this.dependencies});

  final SessionDependencies? dependencies;

  @override
  State<MereScanDockApp> createState() => _MereScanDockAppState();
}

class _MereScanDockAppState extends State<MereScanDockApp> {
  final _doneKey = GlobalKey();

  late final ScanSession _session = ScanSession(
    widget.dependencies ??
        SessionDependencies(
          store: PreferencesAddressStore(),
          exporter: Platform.isIOS
              ? ShareSheetExporter(origin: () => globalRectOf(_doneKey))
              : SaveDialogExporter(),
        ),
  );

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mere Scan Dock',
      theme: ThemeData(colorSchemeSeed: Colors.blueGrey),
      home: ScanScreen(session: _session, doneKey: _doneKey),
    );
  }
}
