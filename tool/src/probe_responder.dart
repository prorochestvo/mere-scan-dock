import 'package:xml/xml.dart';

import 'package:merescandock/wsd/envelope.dart';
import 'package:merescandock/wsd/ws_discovery.dart';

/// Builds a unicast ProbeMatches response for a valid ScanDeviceType Probe.
String? buildProbeResponse(
  String probe, {
  String xaddr = 'http://192.0.2.10:3911/scanner',
}) {
  try {
    final root = XmlDocument.parse(probe).rootElement;
    if (root.name.local != 'Envelope' || root.namespaceUri != Ns.soap) {
      return null;
    }
    final header = root.findElements('Header', namespace: Ns.soap).firstOrNull;
    final body = root.findElements('Body', namespace: Ns.soap).firstOrNull;
    if (header
            ?.findElements('Action', namespace: Ns.wsa)
            .firstOrNull
            ?.innerText
            .trim() !=
        wsDiscoveryProbeAction) {
      return null;
    }
    final id = header
        ?.findElements('MessageID', namespace: Ns.wsa)
        .firstOrNull
        ?.innerText
        .trim();
    final probeElement = body
        ?.findElements('Probe', namespace: wsDiscoveryNamespace)
        .firstOrNull;
    final types = probeElement
        ?.findElements('Types', namespace: wsDiscoveryNamespace)
        .firstOrNull;
    if (id == null ||
        types == null ||
        !types.innerText.split(RegExp(r'\s+')).any((qname) {
          final split = qname.indexOf(':');
          final prefix = split < 0 ? null : qname.substring(0, split);
          final local = split < 0 ? qname : qname.substring(split + 1);
          if (local != scanDeviceType) return false;
          for (XmlNode? node = types; node is XmlElement; node = node.parent) {
            for (final attribute in node.attributes) {
              if (prefix == null && attribute.name.toString() == 'xmlns') {
                return attribute.value == Ns.sca;
              }
              if (attribute.name.prefix == 'xmlns' &&
                  attribute.name.local == prefix) {
                return attribute.value == Ns.sca;
              }
            }
          }
          return false;
        })) {
      return null;
    }
    return _response(id, xaddr);
  } on Object {
    return null;
  }
}

/// Builds a correlated response with an invented documentation endpoint.
String buildProbeMatches(
  String relatesTo, {
  String xaddr = 'http://192.0.2.10:3911/scanner',
}) => _response(relatesTo, xaddr);

String _response(String relatesTo, String xaddr) {
  final b = XmlBuilder();
  b.processing('xml', 'version="1.0" encoding="utf-8"');
  b.element(
    'soap:Envelope',
    namespaces: {
      Ns.soap: 'soap',
      Ns.wsa: 'wsa',
      wsDiscoveryNamespace: 'd',
      Ns.sca: 'sca',
    },
    nest: () {
      b.element(
        'soap:Header',
        nest: () {
          b.element('wsa:Action', nest: wsDiscoveryMatchesAction);
          b.element('wsa:RelatesTo', nest: relatesTo);
          b.element('wsa:MessageID', nest: newMessageId());
        },
      );
      b.element(
        'soap:Body',
        nest: () {
          b.element(
            'd:ProbeMatches',
            nest: () {
              b.element(
                'd:ProbeMatch',
                nest: () {
                  b.element(
                    'd:Types',
                    namespaces: {Ns.sca: 'sca'},
                    nest: 'sca:$scanDeviceType',
                  );
                  b.element('d:XAddrs', nest: xaddr);
                  b.element('d:MetadataVersion', nest: '1');
                },
              );
            },
          );
        },
      );
    },
  );
  return b.buildDocument().toXmlString();
}
