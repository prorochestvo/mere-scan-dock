import 'package:flutter_test/flutter_test.dart';
import '../../tool/src/bonjour_advertisement.dart';

void main() {
  test('builds dns-sd arguments without shell parsing', () {
    expect(bonjourAdvertisementArguments('Unit Scanner', 3911), [
      '-R',
      'Unit Scanner',
      '_uscan._tcp',
      'local.',
      '3911',
    ]);
  });
}
