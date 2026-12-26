import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/app.dart';
import 'package:merescan/ui/mac/settings_app.dart';
import 'package:merescan/ui/mac/settings_relay.dart';
import 'package:merescan/ui/scanner_controller.dart';

import '../support.dart';

class _RecordingLink implements RelayLink {
  final calls = <String>[];
  RelayHandler? handler;

  @override
  Future<Object?> invoke(String method, [Map<String, Object?>? args]) async {
    calls.add(method);
    return null;
  }

  @override
  set onCall(RelayHandler? value) => handler = value;
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wiring-test-');
  });

  tearDown(() => root.deleteSync(recursive: true));

  group('MereScanApp', () {
    testWidgets('asks the host for the Settings window when no scanner is '
        'saved, and detaches on dispose', (t) async {
      final h = SessionHarness(root);
      addTearDown(h.session.dispose);
      final controller = ScannerController(storage: h.storage, legacy: h.store);
      addTearDown(controller.dispose);
      final link = _RecordingLink();
      t.view.physicalSize = const Size(1180, 740);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MereScanApp(
          dependencies: h.deps,
          layout: AppLayout.mac,
          controller: controller,
          settingsLink: link,
        ),
      );
      await t.runAsync(() => controller.start());
      await t.pump();
      await t.pump();
      expect(link.handler, isNotNull);
      expect(link.calls, contains('show'));
      await t.pumpWidget(const SizedBox());
      expect(link.handler, isNull);
      await t.pump(const Duration(seconds: 20));
    });
  });

  group('ScannersSettingsApp', () {
    testWidgets('starts the relay client and shows its loading state', (
      t,
    ) async {
      final link = _RecordingLink();
      final client = SettingsRelayClient(link);
      addTearDown(client.dispose);
      await t.pumpWidget(ScannersSettingsApp(client: client));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(link.calls, ['ready']);
    });
  });
}
