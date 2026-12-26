import 'package:flutter/material.dart';

import 'ui/app.dart';
import 'ui/mac/settings_app.dart';

export 'ui/app.dart' show MereScanApp;

void main() => runApp(const MereScanApp());

/// The entry point of the macOS Settings engine.
@pragma('vm:entry-point')
void settingsMain() => runApp(const ScannersSettingsApp());
