import 'dart:convert';
import 'dart:typed_data';

import 'envelope.dart';

/// One MIME part of a `multipart/related` (MTOM) body.
class MimePart {
  MimePart(this.headers, this.body);

  /// Header names in lower case.
  final Map<String, String> headers;
  final Uint8List body;

  /// `Content-ID` without angle brackets.
  String? get contentId {
    final v = headers['content-id']?.trim();
    if (v == null) return null;
    return v.startsWith('<') && v.endsWith('>')
        ? v.substring(1, v.length - 1)
        : v;
  }

  String? get contentType => headers['content-type'];
}

/// Returns the value of [param] in a `Content-Type` header, or null.
String? contentTypeParam(String contentType, String param) {
  final re = RegExp(
    '(?:^|;)\\s*${RegExp.escape(param)}\\s*=\\s*("([^"]*)"|[^;\\s]+)',
    caseSensitive: false,
  );
  final m = re.firstMatch(contentType);
  if (m == null) return null;
  return m.group(2) ?? m.group(1);
}

/// Splits a buffered `multipart/related` body into parts.
///
/// Throws [WsdProtocolException] when the boundary is missing or the body
/// is truncated before the closing delimiter.
List<MimePart> parseMultipart(Uint8List body, String contentType) {
  final boundary = contentTypeParam(contentType, 'boundary');
  if (boundary == null || boundary.isEmpty) {
    throw WsdProtocolException('multipart boundary is missing');
  }
  final delim = ascii.encode('--$boundary');
  var pos = _indexOf(body, delim, 0);
  if (pos < 0) throw WsdProtocolException('first MIME boundary not found');
  final parts = <MimePart>[];
  while (true) {
    pos += delim.length;
    if (pos + 1 < body.length && body[pos] == 0x2d && body[pos + 1] == 0x2d) {
      return parts; // closing delimiter "--boundary--"
    }
    pos = _skipLine(body, pos);
    final headerEnd = _indexOf(body, const [13, 10, 13, 10], pos);
    if (headerEnd < 0) throw WsdProtocolException('truncated MIME headers');
    final headers = <String, String>{};
    for (final line
        in latin1.decode(body.sublist(pos, headerEnd)).split('\r\n')) {
      final i = line.indexOf(':');
      if (i > 0) {
        headers[line.substring(0, i).trim().toLowerCase()] = line
            .substring(i + 1)
            .trim();
      }
    }
    final start = headerEnd + 4;
    final next = _indexOf(body, [13, 10, ...delim], start);
    if (next < 0) throw WsdProtocolException('truncated MIME part');
    parts.add(MimePart(headers, Uint8List.sublistView(body, start, next)));
    pos = next + 2;
  }
}

/// Resolves an `xop:Include` `href` (`cid:` URL) to a part.
MimePart findByCid(List<MimePart> parts, String href) {
  final cid = Uri.decodeComponent(
    href.startsWith('cid:') ? href.substring(4) : href,
  );
  for (final p in parts) {
    if (p.contentId == cid) return p;
  }
  throw WsdProtocolException('MIME part $cid not found');
}

int _skipLine(List<int> b, int pos) {
  final i = _indexOf(b, const [13, 10], pos);
  return i < 0 ? b.length : i + 2;
}

int _indexOf(List<int> hay, List<int> needle, int from) {
  final last = hay.length - needle.length;
  outer:
  for (var i = from; i <= last; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
