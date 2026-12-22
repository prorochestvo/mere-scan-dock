import 'dart:convert';
import 'dart:io';
import 'dart:math';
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
    final headers = parseMimeHeaders(
      latin1.decode(body.sublist(pos, headerEnd)),
    );
    final start = headerEnd + 4;
    final next = _indexOf(body, [13, 10, ...delim], start);
    if (next < 0) throw WsdProtocolException('truncated MIME part');
    parts.add(MimePart(headers, Uint8List.sublistView(body, start, next)));
    pos = next + 2;
  }
}

/// Parses a MIME header block into a map with lower-case names.
///
/// A line that starts with a space or a tab continues the previous header
/// (RFC 5322 section 2.2.3). Folds are joined with one space.
Map<String, String> parseMimeHeaders(String block) {
  final lines = <String>[];
  for (final line in block.split('\r\n')) {
    if (line.isEmpty) continue;
    if ((line.startsWith(' ') || line.startsWith('\t')) && lines.isNotEmpty) {
      lines[lines.length - 1] = '${lines.last} ${line.trim()}';
    } else {
      lines.add(line);
    }
  }
  final headers = <String, String>{};
  for (final line in lines) {
    final i = line.indexOf(':');
    if (i > 0) {
      headers[line.substring(0, i).trim().toLowerCase()] = line
          .substring(i + 1)
          .trim();
    }
  }
  return headers;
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

/// A non-root MIME part that [readMtom] streamed to a temporary file.
class MtomFilePart {
  MtomFilePart(this.headers, this.file);

  final Map<String, String> headers;
  final File file;

  String? get contentId => _contentId(headers);
  String? get contentType => headers['content-type'];
}

String? _contentId(Map<String, String> headers) {
  final v = headers['content-id']?.trim();
  if (v == null) return null;
  return v.startsWith('<') && v.endsWith('>')
      ? v.substring(1, v.length - 1)
      : v;
}

/// Result of [readMtom]: the buffered root part and the streamed parts.
class MtomResult {
  MtomResult(this.root, this.rootHeaders, this.files);

  /// Bytes of the root part (the SOAP envelope).
  final Uint8List root;
  final Map<String, String> rootHeaders;
  final List<MtomFilePart> files;

  /// Returns the part that the `xop:Include` [href] names, and deletes the
  /// other part files. Deletes all files and throws [WsdProtocolException]
  /// when none matches.
  MtomFilePart takeByCid(String href) {
    final raw = href.startsWith('cid:') ? href.substring(4) : href;
    final String cid;
    try {
      cid = Uri.decodeComponent(raw);
    } on Object {
      // Bad escapes throw ArgumentError; bad UTF-8 throws FormatException.
      for (final p in files) {
        _deleteQuietly(p.file);
      }
      throw WsdProtocolException('malformed xop:Include reference');
    }
    MtomFilePart? found;
    for (final p in files) {
      if (found == null && p.contentId == cid) {
        found = p;
      } else {
        _deleteQuietly(p.file);
      }
    }
    if (found == null) throw WsdProtocolException('MIME part $cid not found');
    return found;
  }

  /// Deletes every part file.
  void dispose() {
    for (final p in files) {
      _deleteQuietly(p.file);
    }
  }
}

void _deleteQuietly(File f) {
  try {
    if (f.existsSync()) f.deleteSync();
  } on FileSystemException {
    // Best effort: the file lives in a temporary directory.
  }
}

enum _State { preamble, afterDelimiter, headers, body, done }

/// Reads a `multipart/related` (MTOM) body from [body] without buffering it.
///
/// The root part (the one named by the `start` parameter, else the first)
/// stays in memory, up to [maxRootBytes]. Every other part goes to a file in
/// [tempDir]. A boundary may be split across chunks. Throws
/// [WsdProtocolException] when the boundary is missing or the body ends
/// before the closing delimiter; stream errors pass through. On any error
/// the created files are deleted.
Future<MtomResult> readMtom(
  Stream<List<int>> body,
  String contentType, {
  required Directory tempDir,
  int maxRootBytes = 1 << 20,
  int maxHeaderBytes = 16 << 10,
}) async {
  final boundary = contentTypeParam(contentType, 'boundary');
  if (boundary == null || boundary.isEmpty) {
    throw WsdProtocolException('multipart boundary is missing');
  }
  final start = contentTypeParam(
    contentType,
    'start',
  )?.replaceAll(RegExp('^<|>\$'), '');
  final delim = ascii.encode('--$boundary');
  final marker = Uint8List.fromList([13, 10, ...delim]);
  final random = Random.secure();

  var buf = Uint8List(0);
  var state = _State.preamble;
  var atBodyStart = true;
  var partIndex = 0;
  var isRoot = false;
  IOSink? sink;
  final rootBytes = BytesBuilder(copy: false);
  Map<String, String>? rootHeaders;
  final files = <MtomFilePart>[];

  Future<void> closeSink() async {
    final s = sink;
    sink = null;
    if (s != null) await s.close();
  }

  Future<void> write(Uint8List data) async {
    if (data.isEmpty) return;
    if (isRoot) {
      rootBytes.add(data);
      if (rootBytes.length > maxRootBytes) {
        throw WsdProtocolException('MTOM root part is too large');
      }
    } else {
      sink!.add(data);
      await sink!.flush();
    }
  }

  Future<void> consume() async {
    while (true) {
      switch (state) {
        case _State.preamble:
          // A delimiter starts the body or follows a line break (RFC 2046).
          if (atBodyStart && buf.length < delim.length) return;
          if (atBodyStart && _indexOf(buf, delim, 0) == 0) {
            buf = buf.sublist(delim.length);
            state = _State.afterDelimiter;
            continue;
          }
          atBodyStart = false;
          final i = _indexOf(buf, marker, 0);
          if (i < 0) {
            final keep = marker.length - 1;
            if (buf.length > keep) buf = buf.sublist(buf.length - keep);
            return;
          }
          buf = buf.sublist(i + marker.length);
          state = _State.afterDelimiter;
        case _State.afterDelimiter:
          if (buf.length < 2) return;
          if (buf[0] == 0x2d && buf[1] == 0x2d) {
            state = _State.done;
            return;
          }
          final i = _indexOf(buf, const [13, 10], 0);
          if (i < 0) {
            if (buf.length > 1024) {
              throw WsdProtocolException('malformed MIME boundary line');
            }
            return;
          }
          buf = buf.sublist(i + 2);
          state = _State.headers;
        case _State.headers:
          int end;
          int skip;
          if (buf.length >= 2 && buf[0] == 13 && buf[1] == 10) {
            end = 0;
            skip = 2;
          } else {
            end = _indexOf(buf, const [13, 10, 13, 10], 0);
            skip = 4;
          }
          if (end < 0) {
            if (buf.length > maxHeaderBytes) {
              throw WsdProtocolException('MIME headers are too large');
            }
            return;
          }
          final headers = parseMimeHeaders(latin1.decode(buf.sublist(0, end)));
          buf = buf.sublist(end + skip);
          isRoot =
              rootHeaders == null &&
              (start == null ? partIndex == 0 : _contentId(headers) == start);
          partIndex++;
          if (isRoot) {
            rootHeaders = headers;
          } else {
            final name = List.generate(
              8,
              (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
            ).join();
            final file = File('${tempDir.path}/mtom-$name.part');
            files.add(MtomFilePart(headers, file));
            // Create the file here so that a failure throws inside the
            // parser's cleanup scope, not later from the sink.
            file.createSync();
            sink = file.openWrite();
          }
          state = _State.body;
        case _State.body:
          final i = _indexOf(buf, marker, 0);
          if (i >= 0) {
            await write(Uint8List.sublistView(buf, 0, i));
            await closeSink();
            buf = buf.sublist(i + marker.length);
            state = _State.afterDelimiter;
            continue;
          }
          final keep = marker.length - 1;
          if (buf.length > keep) {
            final n = buf.length - keep;
            await write(Uint8List.sublistView(buf, 0, n));
            buf = buf.sublist(n);
          }
          return;
        case _State.done:
          return;
      }
    }
  }

  try {
    await for (final chunk in body) {
      final next = Uint8List(buf.length + chunk.length)
        ..setRange(0, buf.length, buf)
        ..setRange(buf.length, buf.length + chunk.length, chunk);
      buf = next;
      await consume();
      // Stop at the closing delimiter: a stall in the epilogue must not
      // discard a complete image.
      if (state == _State.done) break;
    }
    if (state != _State.done) {
      throw WsdProtocolException('MTOM body is truncated');
    }
    final rh = rootHeaders;
    if (rh == null) throw WsdProtocolException('MTOM root part is missing');
    return MtomResult(rootBytes.takeBytes(), rh, files);
  } catch (_) {
    try {
      await closeSink();
    } on Object {
      // Ignore: the original error matters.
    }
    for (final p in files) {
      _deleteQuietly(p.file);
    }
    rethrow;
  }
}
