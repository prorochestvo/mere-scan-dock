import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'address_store.dart';
import 'export.dart';
import 'ios/ios_scan_screen.dart';
import 'mac/mac_scan_screen.dart';
import 'scan_session.dart';
import 'theme.dart';

/// The screen layout of the app.
enum AppLayout { mac, ios }

/// The share sheet anchor on iPad: [button] when it is non-empty and lies
/// inside [window]; otherwise a small rectangle at the centre of [window],
/// because the sheet rejects an empty or off-screen anchor.
Rect shareAnchor(Rect? button, Size window) {
  if (button != null &&
      !button.isEmpty &&
      (Offset.zero & window).contains(button.topLeft) &&
      (Offset.zero & window).contains(button.bottomRight)) {
    return button;
  }
  return Rect.fromCenter(
    center: Offset(window.width / 2, window.height / 2),
    width: 1,
    height: 1,
  );
}

/// The share sheet anchor for the widget with [key], or null when no window
/// is known.
Rect? globalRectOf(GlobalKey key) {
  final context = key.currentContext;
  if (context == null) return null;
  final view = View.maybeOf(context);
  if (view == null) return null;
  final window = view.physicalSize / view.devicePixelRatio;
  final box = context.findRenderObject();
  Rect? button;
  if (box is RenderBox && box.attached && box.hasSize) {
    button = box.localToGlobal(Offset.zero) & box.size;
  }
  return shareAnchor(button, window);
}

/// The application. [dependencies] default to the platform parts and
/// [layout] defaults to the layout of the running platform.
class MereScanDockApp extends StatefulWidget {
  const MereScanDockApp({super.key, this.dependencies, this.layout});

  final SessionDependencies? dependencies;
  final AppLayout? layout;

  @override
  State<MereScanDockApp> createState() => _MereScanDockAppState();
}

class _MereScanDockAppState extends State<MereScanDockApp>
    with WidgetsBindingObserver {
  final _exportKey = GlobalKey();

  late final AppLayout _layout =
      widget.layout ?? (Platform.isIOS ? AppLayout.ios : AppLayout.mac);

  late final ScanSession _session = ScanSession(
    widget.dependencies ??
        SessionDependencies(
          store: PreferencesAddressStore(),
          exporter: Platform.isIOS
              ? ShareSheetExporter(origin: () => globalRectOf(_exportKey))
              : SaveDialogExporter(),
        ),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      unawaited(_session.stopForBackground());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mere Scan Dock',
      debugShowCheckedModeBanner: false,
      theme: lightTheme(),
      darkTheme: darkTheme(),
      themeMode: ThemeMode.system,
      home: switch (_layout) {
        AppLayout.mac => MacScanScreen(session: _session),
        AppLayout.ios => IosScanScreen(
          session: _session,
          exportKey: _exportKey,
        ),
      },
    );
  }
}
