import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import 'envelope.dart';

const wsDiscoveryNamespace = 'http://schemas.xmlsoap.org/ws/2005/04/discovery';
const wsDiscoveryTo = 'urn:schemas-xmlsoap-org:ws:2005:04:discovery';
const wsDiscoveryProbeAction = '$wsDiscoveryNamespace/Probe';
const wsDiscoveryMatchesAction = '$wsDiscoveryNamespace/ProbeMatches';
const scanDeviceType = 'ScanDeviceType';

/// Builds a SOAP 1.2 WS-Discovery Probe.
String buildProbe(String messageId) => buildEnvelope(
  to: wsDiscoveryTo,
  action: wsDiscoveryProbeAction,
  messageId: messageId,
  body: (b) => b.element(
    'd:Probe',
    namespaces: {wsDiscoveryNamespace: 'd'},
    nest: () => b.element(
      'd:Types',
      namespaces: {Ns.sca: 'sca'},
      nest: 'sca:$scanDeviceType',
    ),
  ),
);

/// Returns true when [xml] is a correlated ScanDeviceType ProbeMatches reply.
bool parseProbeMatches(String xml, {required String relatesTo}) {
  if (utf8.encode(xml).length > 32768) return false;
  try {
    final root = XmlDocument.parse(xml).rootElement;
    if (root.name.local != 'Envelope' || root.namespaceUri != Ns.soap) {
      return false;
    }
    final header = root.findElements('Header', namespace: Ns.soap).firstOrNull;
    final body = root.findElements('Body', namespace: Ns.soap).firstOrNull;
    final action = header
        ?.findElements('Action', namespace: Ns.wsa)
        .firstOrNull;
    final relation = header
        ?.findElements('RelatesTo', namespace: Ns.wsa)
        .firstOrNull;
    if (action?.innerText.trim() != wsDiscoveryMatchesAction ||
        relation?.innerText.trim() != relatesTo) {
      return false;
    }
    final matches = body?.findElements(
      'ProbeMatches',
      namespace: wsDiscoveryNamespace,
    );
    if (matches == null || matches.isEmpty) return false;
    for (final container in matches) {
      for (final match in container.findElements(
        'ProbeMatch',
        namespace: wsDiscoveryNamespace,
      )) {
        final types = match
            .findElements('Types', namespace: wsDiscoveryNamespace)
            .firstOrNull;
        if (types == null) continue;
        for (final qname in types.innerText.trim().split(RegExp(r'\s+'))) {
          if (qname.isEmpty) continue;
          final split = qname.indexOf(':');
          final prefix = split < 0 ? null : qname.substring(0, split);
          final local = split < 0 ? qname : qname.substring(split + 1);
          if (local == scanDeviceType &&
              _namespaceInScope(types, prefix) == Ns.sca) {
            return true;
          }
        }
      }
    }
    return false;
  } on Object {
    return false;
  }
}

String? _namespaceInScope(XmlElement element, String? prefix) {
  for (XmlNode? node = element; node is XmlElement; node = node.parent) {
    for (final attribute in node.attributes) {
      if (prefix == null && attribute.name.toString() == 'xmlns') {
        return attribute.value;
      }
      if (attribute.name.prefix == 'xmlns' && attribute.name.local == prefix) {
        return attribute.value;
      }
    }
  }
  return null;
}

typedef WsdSocketBinder = Future<RawDatagramSocket> Function();

/// Sends a bounded multicast Probe and emits each valid reply source once.
class WsDiscoveryProbe {
  WsDiscoveryProbe({
    WsdSocketBinder? bind,
    this.deadline = const Duration(seconds: 10),
    this.retransmitDelay = const Duration(seconds: 1),
    InternetAddress? target,
    this.port = 3702,
    this.trace,
  }) : _bind = bind ?? _defaultBind,
       target = target ?? InternetAddress('239.255.255.250');

  final WsdSocketBinder _bind;
  final Duration deadline;
  final Duration retransmitDelay;
  final InternetAddress target;
  final int port;
  final void Function(String event)? trace;
  void Function()? _stopActive;

  /// Stops the active Probe and closes its socket.
  void stop() {
    _stopActive?.call();
    _stopActive = null;
  }

  static Future<RawDatagramSocket> _defaultBind() async {
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    socket.multicastHops = 1;
    return socket;
  }

  Stream<InternetAddress> start(String messageId) {
    final controller = StreamController<InternetAddress>();
    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? subscription;
    Timer? deadlineTimer;
    Timer? retransmitTimer;
    var ended = false;
    final seen = <String>{};
    void finish() {
      if (ended) return;
      ended = true;
      if (identical(_stopActive, finish)) _stopActive = null;
      deadlineTimer?.cancel();
      retransmitTimer?.cancel();
      subscription?.cancel();
      socket?.close();
      if (!controller.isClosed) unawaited(controller.close());
    }

    _stopActive = finish;
    controller.onCancel = finish;
    deadlineTimer = Timer(deadline, finish);
    unawaited(() async {
      try {
        socket = await _bind();
        if (ended) {
          socket?.close();
          return;
        }
        socket!.multicastHops = 1;
        final probe = Uint8List.fromList(buildProbe(messageId).codeUnits);
        void send() {
          try {
            if (socket!.send(probe, target, port) == 0) {
              trace?.call('probe-send-failed');
            }
          } on Object {
            trace?.call('probe-send-failed');
          }
        }

        subscription = socket!.listen(
          (event) {
            if (ended || event != RawSocketEvent.read) return;
            Datagram? datagram;
            try {
              datagram = socket!.receive();
            } on Object {
              return;
            }
            if (datagram == null ||
                datagram.data.length > 32768 ||
                datagram.address.type != InternetAddressType.IPv4) {
              return;
            }
            final address = datagram.address;
            final first = address.rawAddress.first;
            if (first >= 224 && first <= 239) {
              return;
            }
            final String text;
            try {
              text = utf8.decode(datagram.data);
            } on FormatException {
              return;
            }
            if (!parseProbeMatches(text, relatesTo: messageId) ||
                !seen.add(address.address)) {
              return;
            }
            controller.add(address);
          },
          onError: (_) {
            if (!ended) trace?.call('probe-socket-error');
          },
        );
        send();
        retransmitTimer = Timer(retransmitDelay, () {
          if (!ended) send();
        });
      } on Object {
        trace?.call('probe-bind-failed');
      }
    }());
    return controller.stream;
  }
}
