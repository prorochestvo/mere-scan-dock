import 'package:flutter/material.dart';

import '../theme.dart';
import 'settings_relay.dart';

/// The app that runs on the Settings engine. Task 10 replaces the body with
/// the Scanners view.
class ScannersSettingsApp extends StatefulWidget {
  const ScannersSettingsApp({super.key, this.client});

  /// The relay end. The app creates one on the platform channel when absent.
  final SettingsRelayClient? client;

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
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Scanners',
      debugShowCheckedModeBanner: false,
      theme: lightTheme(),
      darkTheme: darkTheme(),
      themeMode: ThemeMode.system,
      home: ListenableBuilder(
        listenable: _client,
        builder: (context, _) {
          final count = _client.snapshot?.scanners.length;
          return Scaffold(
            body: Center(
              child: Text(
                count == null ? 'Scanners' : 'Scanners: $count',
                key: const Key('settings-placeholder'),
              ),
            ),
          );
        },
      ),
    );
  }
}
