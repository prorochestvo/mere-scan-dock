import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/wsd/ws_discovery.dart';

import '../../tool/src/probe_responder.dart';

void main() {
  test('reply builder correlates and validates as ScanDeviceType', () {
    final probe = buildProbe('urn:uuid:sample-probe');
    final response = buildProbeResponse(probe);
    expect(response, isNotNull);
    expect(
      parseProbeMatches(response!, relatesTo: 'urn:uuid:sample-probe'),
      isTrue,
    );
    expect(response, contains('192.0.2.10'));
    expect(buildProbeResponse('<bad'), isNull);
  });
}
