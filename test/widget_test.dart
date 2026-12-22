import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/main.dart';

void main() {
  testWidgets('scan screen shows the address field and actions', (t) async {
    await t.pumpWidget(const MereScanDockApp());
    expect(find.text('Scanner address'), findsOneWidget);
    expect(find.text('Scan'), findsOneWidget);
    expect(find.text('Save PDF'), findsOneWidget);
  });
}
