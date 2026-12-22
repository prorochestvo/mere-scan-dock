import 'dart:math';

import 'package:xml/xml.dart';

/// XML namespaces of SOAP 1.2, WS-Addressing 2004/08, and WS-Scan.
abstract final class Ns {
  static const soap = 'http://www.w3.org/2003/05/soap-envelope';
  static const wsa = 'http://schemas.xmlsoap.org/ws/2004/08/addressing';
  static const sca = 'http://schemas.microsoft.com/windows/2006/08/wdp/scan';
  static const xop = 'http://www.w3.org/2004/08/xop/include';
  static const wsaAnonymous =
      'http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous';
}

/// WS-Scan operation action URIs.
abstract final class ScanAction {
  static const getScannerElements = '${Ns.sca}/GetScannerElements';
  static const createScanJob = '${Ns.sca}/CreateScanJob';
  static const retrieveImage = '${Ns.sca}/RetrieveImage';
  static const cancelJob = '${Ns.sca}/CancelJob';
}

/// Returns a fresh `urn:uuid:` identifier (random version 4 UUID).
String newMessageId([Random? random]) {
  final r = random ?? Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return 'urn:uuid:${h.substring(0, 8)}-${h.substring(8, 12)}-'
      '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

/// Builds a SOAP 1.2 envelope with WS-Addressing headers.
///
/// [body] writes the content of `soap:Body` with the `sca` prefix.
String buildEnvelope({
  required String to,
  required String action,
  required String messageId,
  required void Function(XmlBuilder b) body,
}) {
  final b = XmlBuilder();
  b.processing('xml', 'version="1.0" encoding="utf-8"');
  b.element(
    'soap:Envelope',
    namespaces: {Ns.soap: 'soap', Ns.wsa: 'wsa', Ns.sca: 'sca'},
    nest: () {
      b.element(
        'soap:Header',
        nest: () {
          b.element('wsa:To', nest: to);
          b.element('wsa:Action', nest: action);
          b.element('wsa:MessageID', nest: messageId);
          b.element(
            'wsa:ReplyTo',
            nest: () => b.element('wsa:Address', nest: Ns.wsaAnonymous),
          );
        },
      );
      b.element('soap:Body', nest: () => body(b));
    },
  );
  return b.buildDocument().toXmlString();
}

/// A SOAP fault returned by the scanner.
class WsdFault implements Exception {
  WsdFault({required this.code, this.subcode, this.reason, this.httpStatus});

  final String code;
  final String? subcode;
  final String? reason;
  final int? httpStatus;

  @override
  String toString() {
    final sub = subcode == null ? '' : ' ($subcode)';
    final why = reason == null ? '' : ': $reason';
    return 'Scanner fault $code$sub$why';
  }
}

/// A response that is not valid WS-Scan.
class WsdProtocolException implements Exception {
  WsdProtocolException(this.message);

  final String message;

  @override
  String toString() => 'WS-Scan protocol error: $message';
}

/// Parses a SOAP envelope and returns the first element of `soap:Body`.
///
/// Throws [WsdFault] when the body holds a `soap:Fault`.
XmlElement parseBody(String text, {int? httpStatus}) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(text);
  } on XmlException catch (e) {
    throw WsdProtocolException('malformed XML: ${e.message}');
  }
  final body = doc.rootElement
      .findElements('Body', namespace: Ns.soap)
      .firstOrNull;
  final first = body?.childElements.firstOrNull;
  if (first == null) {
    throw WsdProtocolException('SOAP body is missing or empty');
  }
  if (first.name.local == 'Fault' && first.namespaceUri == Ns.soap) {
    String? value(XmlElement? e) => e
        ?.findElements('Value', namespace: Ns.soap)
        .firstOrNull
        ?.innerText
        .trim();
    final code = first.findElements('Code', namespace: Ns.soap).firstOrNull;
    final sub = code?.findElements('Subcode', namespace: Ns.soap).firstOrNull;
    final reason = first
        .findElements('Reason', namespace: Ns.soap)
        .firstOrNull
        ?.findElements('Text', namespace: Ns.soap)
        .firstOrNull
        ?.innerText
        .trim();
    throw WsdFault(
      code: value(code) ?? 'unknown',
      subcode: value(sub),
      reason: reason,
      httpStatus: httpStatus,
    );
  }
  return first;
}

/// Returns the trimmed text of the first `sca` child [name] of [e], or null.
String? scaText(XmlElement? e, String name) =>
    e?.findElements(name, namespace: Ns.sca).firstOrNull?.innerText.trim();

/// Returns the first `sca` descendant [name] of [e], or null.
XmlElement? scaFind(XmlElement? e, String name) =>
    e?.findAllElements(name, namespace: Ns.sca).firstOrNull;
