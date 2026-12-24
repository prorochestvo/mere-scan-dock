// Dev-only WS-Discovery responder for owner checks.
// Run with: dart run tool/fake_wsd_server.dart
// Start this responder in a second terminal with: dart run tool/probe_responder.dart
import 'dart:convert';
import 'dart:io';

import 'src/probe_responder.dart';

Future<void> main() async {
  final socket = await RawDatagramSocket.bind(
    InternetAddress.anyIPv4,
    3702,
    reuseAddress: true,
    reusePort: true,
  );
  socket.joinMulticast(InternetAddress('239.255.255.250'));
  stdout.writeln(
    'WS-Discovery responder ready on UDP 3702. Press Ctrl+C to stop.',
  );
  socket.listen((event) {
    if (event != RawSocketEvent.read) {
      return;
    }
    final packet = socket.receive();
    if (packet == null || packet.data.length > 32768) {
      return;
    }
    final String request;
    try {
      request = utf8.decode(packet.data);
    } on FormatException {
      return;
    }
    final response = buildProbeResponse(request);
    if (response != null) {
      socket.send(response.codeUnits, packet.address, packet.port);
    }
  });
  await ProcessSignal.sigint.watch().first;
  socket.close();
}
