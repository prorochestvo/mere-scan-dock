import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:merescandock/wsd/envelope.dart';
import 'package:merescandock/wsd/ws_discovery.dart';

import '../../tool/src/probe_responder.dart';

void main() {
  test(
    'Probe contains required SOAP, addressing, discovery and scan values',
    () {
      final xml = buildProbe('urn:uuid:probe-one');
      expect(xml, contains(Ns.soap));
      expect(xml, contains(Ns.wsa));
      expect(xml, contains(wsDiscoveryNamespace));
      expect(xml, contains(wsDiscoveryTo));
      expect(xml, contains(wsDiscoveryProbeAction));
      expect(xml, contains('urn:uuid:probe-one'));
      expect(xml, contains('sca:ScanDeviceType'));
    },
  );

  test(
    'validates correlated reply and namespace aliases or default namespace',
    () {
      final reply = buildProbeMatches('urn:uuid:probe-one');
      expect(parseProbeMatches(reply, relatesTo: 'urn:uuid:probe-one'), isTrue);
      expect(parseProbeMatches(reply, relatesTo: 'urn:uuid:other'), isFalse);
      final alias = reply
          .replaceAll('sca:ScanDeviceType', 'scan:ScanDeviceType')
          .replaceAll('xmlns:sca="${Ns.sca}"', 'xmlns:scan="${Ns.sca}"');
      expect(parseProbeMatches(alias, relatesTo: 'urn:uuid:probe-one'), isTrue);
      final defaultType = reply
          .replaceAll('sca:ScanDeviceType', 'ScanDeviceType')
          .replaceAll('xmlns:sca="${Ns.sca}"', 'xmlns="${Ns.sca}"');
      expect(
        parseProbeMatches(defaultType, relatesTo: 'urn:uuid:probe-one'),
        isTrue,
      );
      expect(
        parseProbeMatches('<broken', relatesTo: 'urn:uuid:probe-one'),
        isFalse,
      );
      expect(
        parseProbeMatches(
          reply.replaceFirst(wsDiscoveryMatchesAction, 'urn:wrong'),
          relatesTo: 'urn:uuid:probe-one',
        ),
        isFalse,
      );
      expect(
        parseProbeMatches(
          reply.replaceFirst(
            'xmlns:d="$wsDiscoveryNamespace"',
            'xmlns:d="urn:invalid:discovery"',
          ),
          relatesTo: 'urn:uuid:probe-one',
        ),
        isFalse,
      );
      expect(
        parseProbeMatches(
          reply.replaceAll(Ns.sca, 'urn:invalid:scan'),
          relatesTo: 'urn:uuid:probe-one',
        ),
        isFalse,
      );
      expect(
        parseProbeMatches(
          reply.replaceAll('sca:ScanDeviceType', 'sca:OtherDeviceType'),
          relatesTo: 'urn:uuid:probe-one',
        ),
        isFalse,
      );
    },
  );

  test('rejects a reply larger than 32 KiB', () {
    final reply = buildProbeMatches('urn:uuid:probe-one');
    expect(
      parseProbeMatches(
        reply.replaceFirst('</soap:Body>', '<!--${'a' * 32768}--></soap:Body>'),
        relatesTo: 'urn:uuid:probe-one',
      ),
      isFalse,
    );
    expect(parseProbeMatches(reply, relatesTo: 'urn:uuid:probe-one'), isTrue);
  });

  test('emits unicast source once and retransmits the same Probe id', () async {
    final responder = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final ids = <String>[];
    responder.listen((event) {
      if (event != RawSocketEvent.read) return;
      final request = responder.receive();
      if (request == null) return;
      final xml = String.fromCharCodes(request.data);
      ids.add(
        RegExp(
              r'<wsa:MessageID>(.*?)</wsa:MessageID>',
            ).firstMatch(xml)?.group(1) ??
            '',
      );
      responder.send(List<int>.filled(9000, 65), request.address, request.port);
      final reply = buildProbeMatches('urn:uuid:probe-one');
      if (xml.contains('urn:uuid:probe-one')) {
        responder.send(reply.codeUnits, request.address, request.port);
      }
    });
    final probe = WsDiscoveryProbe(
      bind: () => RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
      target: InternetAddress.loopbackIPv4,
      port: responder.port,
      deadline: const Duration(milliseconds: 80),
      retransmitDelay: const Duration(milliseconds: 20),
    );
    final sources = await probe
        .start('urn:uuid:probe-one')
        .map((a) => a.address)
        .toList();
    expect(sources, ['127.0.0.1']);
    expect(ids, ['urn:uuid:probe-one', 'urn:uuid:probe-one']);
    responder.close();
  });

  test(
    'bind and send failures end at deadline and trace without throwing',
    () async {
      final events = <String>[];
      final bindFailure = WsDiscoveryProbe(
        bind: () async => throw const SocketException('No route to host'),
        deadline: const Duration(milliseconds: 5),
        trace: (event) => events.add(event),
      );
      expect(await bindFailure.start('id').toList(), isEmpty);
      expect(events, ['probe-bind-failed']);

      final socket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final sendFailure = WsDiscoveryProbe(
        bind: () async => socket,
        target: InternetAddress.loopbackIPv6,
        deadline: const Duration(milliseconds: 5),
        trace: (event) => events.add(event),
      );
      expect(await sendFailure.start('id').toList(), isEmpty);
      expect(
        events,
        anyOf(contains('probe-send-failed'), contains('probe-socket-error')),
      );
    },
  );

  test('deadline and cancellation close the bound socket', () async {
    RawDatagramSocket? socket;
    final probe = WsDiscoveryProbe(
      bind: () async => socket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      ),
      deadline: const Duration(milliseconds: 5),
    );
    await probe.start('id').toList();
    expect(_isClosed(socket!), isTrue);
    final next = probe.start('id');
    final sub = next.listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 1));
    await sub.cancel();
    expect(_isClosed(socket!), isTrue);
    final stopped = WsDiscoveryProbe(
      bind: () async => socket = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      ),
      deadline: const Duration(seconds: 1),
    );
    final stoppedEvents = stopped.start('stop-id').toList();
    await Future<void>.delayed(const Duration(milliseconds: 1));
    stopped.stop();
    expect(await stoppedEvents, isEmpty);
    expect(_isClosed(socket!), isTrue);
  });
}

/// A closed datagram socket sends zero bytes; an open one sends the payload.
bool _isClosed(RawDatagramSocket socket) =>
    socket.send([0], InternetAddress.loopbackIPv4, 9) == 0;
