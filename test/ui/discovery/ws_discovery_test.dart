import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescan/ui/discovery/discovery.dart';
import 'package:merescan/ui/discovery/ws_discovery.dart';
import 'package:merescan/wsd/client.dart';
import 'package:merescan/wsd/model.dart';
import 'package:merescan/wsd/ws_discovery.dart' as wire;

import '../../../tool/src/probe_responder.dart';

void main() {
  test('validates capabilities before publishing and closes client', () async {
    final responder = await _Responder.start();
    final clients = <_Client>[];
    final search = WsDiscovery(
      clientFactory: (endpoint, trace, {pin}) {
        final client = _Client(endpoint);
        clients.add(client);
        return client;
      },
      probe: wire.WsDiscoveryProbe(
        bind: () => RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        target: InternetAddress.loopbackIPv4,
        port: responder.socket.port,
        // Wall-clock waits: 80 ms failed under a loaded parallel test run.
        deadline: const Duration(seconds: 1),
        retransmitDelay: const Duration(milliseconds: 20),
      ),
      messageIdFactory: () => 'urn:uuid:probe-id',
      deadline: const Duration(seconds: 1),
    ).search();
    responder.sendReplies = true;
    final events = await search.events.toList();
    expect(
      events.whereType<DiscoveryFound>().map((e) => e.endpoint.toString()),
      ['http://127.0.0.1:3911/scanner'],
    );
    expect(events.whereType<DiscoveryFinished>().single.found, 1);
    expect(clients, hasLength(1));
    expect(clients.every((client) => client.closed), isTrue);
    await responder.close();
  });

  test(
    'a new search generates a new Probe message id and cancels the old search',
    () async {
      final responder = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final messages = <String>[];
      responder.listen((event) {
        if (event == RawSocketEvent.read) {
          final d = responder.receive();
          if (d != null) messages.add(String.fromCharCodes(d.data));
        }
      });
      var id = 0;
      final discovery = WsDiscovery(
        probe: wire.WsDiscoveryProbe(
          bind: () => RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
          target: InternetAddress.loopbackIPv4,
          port: responder.port,
          deadline: const Duration(milliseconds: 50),
        ),
        messageIdFactory: () => 'message-${++id}',
        deadline: const Duration(milliseconds: 50),
      );
      final old = discovery.search();
      final oldResult = old.events.toList();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final current = discovery.search();
      await oldResult;
      await current.events.toList();
      expect(
        messages
            .map(
              (m) => RegExp(
                r'<wsa:MessageID>(.*?)</wsa:MessageID>',
              ).firstMatch(m)!.group(1),
            )
            .toSet(),
        {'message-1', 'message-2'},
      );
      responder.close();
    },
  );

  test('failed capability validation publishes nothing', () async {
    final server = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    server.listen((event) {
      if (event == RawSocketEvent.read) {
        final d = server.receive();
        if (d != null) {
          server.send(buildProbeMatches('rel').codeUnits, d.address, d.port);
        }
      }
    });
    final clients = <_Client>[];
    final search = WsDiscovery(
      probe: wire.WsDiscoveryProbe(
        bind: () => RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        target: InternetAddress.loopbackIPv4,
        port: server.port,
        deadline: const Duration(milliseconds: 20),
      ),
      messageIdFactory: () => 'rel',
      deadline: const Duration(milliseconds: 20),
      clientFactory: (endpoint, trace, {pin}) {
        final c = _Client(endpoint, fail: true);
        clients.add(c);
        return c;
      },
    ).search();
    expect((await search.events.toList()).whereType<DiscoveryFound>(), isEmpty);
    expect(clients.single.closed, isTrue);
    server.close();
  });
}

class _Responder {
  _Responder(this.socket);
  final RawDatagramSocket socket;
  bool sendReplies = false;
  static Future<_Responder> start() async {
    final value = _Responder(
      await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    value.socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = value.socket.receive();
      if (d == null || !value.sendReplies) return;
      value.socket.send(
        buildProbeMatches('urn:uuid:probe-id').codeUnits,
        d.address,
        d.port,
      );
      value.socket.send(
        buildProbeMatches(
          'urn:uuid:probe-id',
          xaddr: 'http://192.0.2.11:3911/scanner',
        ).codeUnits,
        d.address,
        d.port,
      );
    });
    return value;
  }

  Future<void> close() async {
    socket.close();
  }
}

class _Client extends WsdClient {
  _Client(super.endpoint, {this.fail = false});
  final bool fail;
  bool closed = false;
  @override
  Future<ScannerCapabilities> getScannerElements() async {
    if (fail) throw const FormatException('not a scanner');
    return const ScannerCapabilities(
      formats: ['jpeg'],
      colorModes: ['Grayscale8'],
      resolutions: [75],
      maxWidth: 8500,
      maxHeight: 11000,
      name: 'Probe Scanner',
    );
  }

  @override
  void close() {
    closed = true;
  }
}
