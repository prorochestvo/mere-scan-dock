import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme.dart';
import 'scanners_view.dart';
import 'settings_relay.dart';

/// The app that runs on the Settings engine: the Scanners view.
class ScannersSettingsApp extends StatefulWidget {
  const ScannersSettingsApp({super.key, this.client, this.launcher});

  /// The relay end. The app creates one on the platform channel when absent.
  final SettingsRelayClient? client;

  /// Opens System Settings. Tests inject a fake.
  final UriLauncher? launcher;

  @override
  State<ScannersSettingsApp> createState() => _ScannersSettingsAppState();
}

class _ScannersSettingsAppState extends State<ScannersSettingsApp> {
  late final SettingsRelayClient _client =
      widget.client ?? SettingsRelayClient(ChannelRelayLink());

  @override
  void initState() {
    super.initState();
    _client.start();
  }

  @override
  void dispose() {
    if (widget.client == null) _client.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Scanners',
    debugShowCheckedModeBanner: false,
    theme: lightTheme(),
    darkTheme: darkTheme(),
    themeMode: ThemeMode.system,
    home: ListenableBuilder(
      listenable: _client,
      builder: (context, _) => ScannersView(
        client: _client,
        launcher: widget.launcher ?? ((uri) => launchUrl(uri)),
      ),
    ),
  );
}
