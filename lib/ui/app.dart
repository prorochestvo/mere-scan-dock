import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'discovery/combined_discovery.dart';
import 'export.dart';
import 'ios/ios_scan_screen.dart';
import 'mac/mac_scan_screen.dart';
import 'mac/settings_relay.dart';
import 'scan_session.dart';
import 'scanner_controller.dart';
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
class MereScanApp extends StatefulWidget {
  const MereScanApp({
    super.key,
    this.dependencies,
    this.layout,
    this.controller,
    this.settingsLink,
  });

  final SessionDependencies? dependencies;

  /// The saved scanners. The app creates one on the platform storage when
  /// absent, and disposes only the one it created.
  final ScannerController? controller;
  final AppLayout? layout;

  /// The relay to the macOS Settings window. The app uses the platform
  /// channel when absent on macOS with the default layout, and none otherwise.
  final RelayLink? settingsLink;

  @override
  State<MereScanApp> createState() => _MereScanAppState();
}

class _MereScanAppState extends State<MereScanApp> with WidgetsBindingObserver {
  final _exportKey = GlobalKey();

  late final AppLayout _layout =
      widget.layout ?? (Platform.isIOS ? AppLayout.ios : AppLayout.mac);

  late final RelayLink? _settingsLink =
      widget.settingsLink ??
      (widget.layout == null && Platform.isMacOS ? ChannelRelayLink() : null);

  late final ScannerController _controller =
      widget.controller ??
      ScannerController(
        discovery: _settingsLink == null ? null : CombinedDiscovery.platform(),
      );

  late final ScanSession _session = ScanSession(
    widget.dependencies ??
        SessionDependencies(
          exporter: Platform.isIOS
              ? ShareSheetExporter(origin: () => globalRectOf(_exportKey))
              : SaveDialogExporter(),
        ),
    _controller,
  );

  SettingsRelayHost? _relay;

  @override
  void initState() {
    super.initState();
    final link = _settingsLink;
    if (link != null) {
      _relay = SettingsRelayHost(
        controller: _controller,
        session: _session,
        link: link,
      );
    }
    WidgetsBinding.instance.addObserver(this);
    unawaited(_startScanners());
  }

  /// Loads the saved scanners once and connects to the selection. On iOS it
  /// also asks for the Scanners surface after the first frame when none is
  /// saved; macOS never opens the Scanners window by itself.
  Future<void> _startScanners() async {
    await _controller.start();
    if (!mounted || _layout == AppLayout.mac) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _controller.requestScannersIfEmpty();
    });
    WidgetsBinding.instance.scheduleFrame();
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
    _relay?.dispose();
    _session.dispose();
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MereScan',
      debugShowCheckedModeBanner: false,
      theme: lightTheme(),
      darkTheme: darkTheme(),
      themeMode: ThemeMode.system,
      home: switch (_layout) {
        AppLayout.mac => MacScanScreen(
          session: _session,
          controller: _controller,
        ),
        AppLayout.ios => IosScanScreen(
          session: _session,
          exportKey: _exportKey,
        ),
      },
    );
  }
}
