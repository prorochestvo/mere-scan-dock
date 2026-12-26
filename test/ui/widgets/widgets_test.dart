import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/scan_progress.dart';
import 'package:merescan/ui/theme.dart';
import 'package:merescan/ui/widgets/dashed_border.dart';
import 'package:merescan/ui/widgets/error_card.dart';
import 'package:merescan/ui/widgets/page_strip.dart';
import 'package:merescan/ui/widgets/page_viewer.dart';
import 'package:merescan/ui/widgets/progress_view.dart';
import 'package:merescan/ui/widgets/scanner_chip.dart';

Widget host(Widget child, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: brightness == Brightness.light ? lightTheme() : darkTheme(),
      home: Scaffold(body: Center(child: child)),
    );

List<PageStripItem> items(int n) => [
  for (var i = 0; i < n; i++) PageStripItem(File('/nonexistent/page$i.jpg')),
];

void main() {
  group('theme', () {
    test('tokens and extension in both brightnesses', () {
      expect(lightTheme().colorScheme.primary, accentColor);
      expect(darkTheme().colorScheme.primary, accentColor);
      expect(lightTheme().brightness, Brightness.light);
      expect(darkTheme().brightness, Brightness.dark);
      expect(lightTheme().extension<ScanColors>(), ScanColors.light);
      expect(darkTheme().extension<ScanColors>(), ScanColors.dark);
      expect(lightCupertinoTheme().primaryColor, accentColor);
      expect(darkCupertinoTheme().brightness, Brightness.dark);
    });
  });

  group('PageStrip', () {
    Future<void> pump(
      WidgetTester tester, {
      int? selected = 1,
      bool busy = false,
      double? fraction,
      VoidCallback? onAdd,
      void Function(int, int)? onReorder,
      ValueChanged<int>? onSelect,
      ValueChanged<int>? onRemove,
    }) => tester.pumpWidget(
      host(
        PageStrip(
          items: items(3),
          selected: selected,
          onSelect: onSelect ?? (_) {},
          onRemove: onRemove ?? (_) {},
          onReorder: onReorder ?? (_, _) {},
          onAdd: onAdd,
          busy: busy,
          busyFraction: fraction,
        ),
      ),
    );

    testWidgets('selects a page on tap', (tester) async {
      int? picked;
      await pump(tester, onSelect: (i) => picked = i);
      await tester.tap(find.byKey(const ValueKey('page-thumb-3')));
      expect(picked, 2);
    });

    testWidgets('remove button only on the selected page', (tester) async {
      int? removed;
      await pump(tester, onRemove: (i) => removed = i);
      expect(find.byTooltip('Remove page 2'), findsOneWidget);
      expect(find.byTooltip('Remove page 1'), findsNothing);
      await tester.tap(find.byTooltip('Remove page 2'));
      expect(removed, 1);
    });

    testWidgets('add tile starts a scan; hidden without callback', (
      tester,
    ) async {
      var added = 0;
      await pump(tester, onAdd: () => added++);
      await tester.tap(find.byTooltip('Scan a page'));
      expect(added, 1);
      await pump(tester);
      expect(find.byTooltip('Scan a page'), findsNothing);
    });

    testWidgets('busy tile replaces the add tile and shows progress', (
      tester,
    ) async {
      await pump(tester, busy: true, fraction: 0.5, onAdd: () {});
      expect(find.byKey(const ValueKey('busy-tile')), findsOneWidget);
      expect(find.byTooltip('Scan a page'), findsNothing);
      final fill = tester.widget<FractionallySizedBox>(
        find.byKey(const ValueKey('busy-fill')),
      );
      expect(fill.heightFactor, 0.5);
      final handle = tester.ensureSemantics();
      expect(find.bySemanticsLabel('Scanning page 4'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('busy tile is indeterminate without a fraction', (
      tester,
    ) async {
      await pump(tester, busy: true);
      expect(find.byKey(const ValueKey('busy-fill')), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('reorder reports item indexes with the footer present', (
      tester,
    ) async {
      final moves = <(int, int)>[];
      await pump(
        tester,
        busy: true,
        fraction: 0.2,
        onReorder: (o, n) => moves.add((o, n)),
      );
      final first = tester.getCenter(
        find.byKey(const ValueKey('page-thumb-1')),
      );
      final gesture = await tester.startGesture(first);
      await tester.pump(const Duration(milliseconds: 50));
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(400, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      // Dropped over the footer: the target is still the last item.
      expect(moves, [(0, 2)]);
    });
  });

  group('PageViewer', () {
    final file = File('/nonexistent/page.jpg');
    ImageProvider providerOf(WidgetTester tester) =>
        tester.widget<Image>(find.byType(Image)).image;

    testWidgets('fit decodes through a ResizeImage and rotates', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 300,
            height: 400,
            child: PageViewer(file: file, quarterTurns: 1),
          ),
        ),
      );
      expect(providerOf(tester), isA<ResizeImage>());
      expect(
        tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns,
        1,
      );
      expect(find.byType(SingleChildScrollView), findsNothing);
    });

    testWidgets('actual size shows full pixels in a two-axis scroll', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 300,
            height: 400,
            child: PageViewer(file: file, actualSize: true),
          ),
        ),
      );
      expect(providerOf(tester), isNot(isA<ResizeImage>()));
      expect(tester.widget<Image>(find.byType(Image)).fit, isNull);
      expect(find.byType(SingleChildScrollView), findsNWidgets(2));
    });

    testWidgets('preview shows the platen caption', (tester) async {
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 300,
            height: 400,
            child: PageViewer(file: file, previewDpi: 75),
          ),
        ),
      );
      expect(find.text('Preview, 75 dpi'), findsOneWidget);
      expect(find.byType(DashedBorder), findsOneWidget);
    });

    testWidgets('no caption for a normal page', (tester) async {
      await tester.pumpWidget(
        host(SizedBox(width: 300, height: 400, child: PageViewer(file: file))),
      );
      expect(find.textContaining('Preview'), findsNothing);
      expect(find.byType(DashedBorder), findsNothing);
    });

    test('evictPageImage runs on a missing file', () {
      TestWidgetsFlutterBinding.ensureInitialized();
      evictPageImage(file);
    });
  });

  group('ScannerChip', () {
    test('label per state', () {
      expect(ScannerChip.label(ScannerState.noScanner, 'HP'), 'No scanner');
      expect(
        ScannerChip.label(ScannerState.notConnected, 'HP'),
        'Not connected',
      );
      expect(
        ScannerChip.label(ScannerState.connecting, 'HP'),
        'HP · Connecting',
      );
      expect(ScannerChip.label(ScannerState.ready, 'HP'), 'HP · Ready');
      expect(ScannerChip.label(ScannerState.scanning, null), 'Scanning');
      expect(
        ScannerChip.label(ScannerState.notReachable, '192.0.2.10'),
        '192.0.2.10 · Not reachable',
      );
    });

    test('dot color per state is distinct', () {
      final colors = {
        for (final s in ScannerState.values)
          ScannerChip.dotColor(s, ScanColors.light),
      };
      expect(colors, hasLength(ScannerState.values.length));
      expect(
        ScannerChip.dotColor(ScannerState.ready, ScanColors.light),
        okColor,
      );
    });

    for (final b in Brightness.values) {
      testWidgets('renders every state (${b.name})', (tester) async {
        final handle = tester.ensureSemantics();
        for (final s in ScannerState.values) {
          await tester.pumpWidget(
            host(
              ScannerChip(state: s, name: 'HP'),
              brightness: b,
            ),
          );
          expect(
            find.bySemanticsLabel('Scanner: ${ScannerChip.label(s, 'HP')}'),
            findsOneWidget,
          );
        }
        handle.dispose();
      });
    }
  });

  group('ErrorCard', () {
    testWidgets('Retry when a retry callback is given', (tester) async {
      var retry = 0, dismiss = 0;
      await tester.pumpWidget(
        host(
          ErrorCard(
            title: 'Title',
            message: 'Body',
            onDismiss: () => dismiss++,
            onRetry: () => retry++,
          ),
        ),
      );
      expect(find.text('Title'), findsOneWidget);
      expect(find.text('Body'), findsOneWidget);
      expect(find.text('Dismiss'), findsNothing);
      expect(find.text('Open Settings'), findsNothing);
      await tester.tap(find.text('Retry'));
      expect((retry, dismiss), (1, 0));
    });

    testWidgets('Dismiss without a retry callback', (tester) async {
      var dismiss = 0;
      await tester.pumpWidget(
        host(ErrorCard(title: 'T', message: 'M', onDismiss: () => dismiss++)),
      );
      expect(find.text('Retry'), findsNothing);
      await tester.tap(find.text('Dismiss'));
      expect(dismiss, 1);
    });

    testWidgets('Open Settings when the callback is given', (tester) async {
      var opened = 0;
      await tester.pumpWidget(
        host(
          ErrorCard(
            title: 'T',
            message: 'M',
            onDismiss: () {},
            onRetry: () {},
            onOpenSettings: () => opened++,
          ),
        ),
      );
      await tester.tap(find.text('Open Settings'));
      expect(opened, 1);
    });
  });

  group('ProgressView', () {
    const half = ScanProgress(
      ScanStage.transferring,
      fraction: 0.46,
      remaining: Duration(seconds: 8),
    );

    testWidgets('bar shows the value and the text', (tester) async {
      await tester.pumpWidget(host(const ProgressView(progress: half)));
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        0.46,
      );
      expect(find.text(formatProgress(half)), findsOneWidget);
    });

    testWidgets('bar is indeterminate without a fraction', (tester) async {
      await tester.pumpWidget(
        host(const ProgressView(progress: ScanProgress(ScanStage.starting))),
      );
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        isNull,
      );
      expect(find.text('Starting the scan'), findsOneWidget);
    });

    testWidgets('ring shows the percent', (tester) async {
      await tester.pumpWidget(
        host(const ProgressView(progress: half, ring: true)),
      );
      expect(find.text('46%'), findsOneWidget);
      expect(
        tester
            .widget<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            )
            .value,
        0.46,
      );
    });
  });
}
