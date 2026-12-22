import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';

import 'envelope.dart';
import 'model.dart';
import 'mtom.dart';

/// Receives protocol events for the debug trace.
typedef WsdTrace = void Function(String event, [String? detail]);

/// Returns the WS-Scan endpoint for a bare host or an explicit URL.
Uri scannerEndpoint(String input) {
  final s = input.trim();
  if (s.contains('://')) return Uri.parse(s);
  final host = s.contains(':') && !s.startsWith('[') ? '[$s]' : s;
  return Uri.parse('http://$host:3911/scanner');
}

/// A WS-Scan client for one scanner endpoint.
class WsdClient {
  WsdClient(this.endpoint, {http.Client? client, WsdTrace? trace})
    : _client =
          client ??
          IOClient(
            HttpClient()..connectionTimeout = const Duration(seconds: 5),
          ),
      _trace = trace ?? _noTrace;

  final Uri endpoint;
  final http.Client _client;
  final WsdTrace _trace;

  static void _noTrace(String event, [String? detail]) {}

  /// Timeout of the short operations.
  static const requestTimeout = Duration(seconds: 120);

  /// Overall timeout of one image transfer.
  static const transferTimeout = Duration(minutes: 15);

  void close() => _client.close();

  Future<ScannerCapabilities> getScannerElements() async {
    final res = await _call(ScanAction.getScannerElements, (b) {
      b.element(
        'sca:GetScannerElementsRequest',
        nest: () => b.element(
          'sca:RequestedElements',
          nest: () {
            for (final n in const [
              'sca:ScannerDescription',
              'sca:ScannerConfiguration',
              'sca:ScannerStatus',
              'sca:DefaultScanTicket',
            ]) {
              b.element('sca:Name', nest: n);
            }
          },
        ),
      );
    }, requestTimeout);
    return ScannerCapabilities.parse(parseBody(res.text, httpStatus: res.code));
  }

  Future<ScanJob> createScanJob(
    ScanSettings s, {
    required String jobName,
  }) async {
    // Element order and the absence of MustHonor follow a request that this
    // project's target scanner is known to accept. The final parameters in
    // the response report any value the scanner substituted.
    final res = await _call(ScanAction.createScanJob, (b) {
      void text(String name, Object value) =>
          b.element(name, nest: value.toString());
      b.element(
        'sca:CreateScanJobRequest',
        nest: () => b.element(
          'sca:ScanTicket',
          nest: () {
            b.element(
              'sca:JobDescription',
              nest: () {
                text('sca:JobName', jobName);
                text('sca:JobOriginatingUserName', 'Mere Scan Dock');
              },
            );
            b.element(
              'sca:DocumentParameters',
              nest: () {
                text('sca:Format', s.format);
                text('sca:ImagesToTransfer', 1);
                b.element(
                  'sca:InputSize',
                  nest: () => b.element(
                    'sca:InputMediaSize',
                    nest: () {
                      text('sca:Width', s.width);
                      text('sca:Height', s.height);
                    },
                  ),
                );
                text('sca:InputSource', 'Platen');
                b.element(
                  'sca:MediaSides',
                  nest: () => b.element(
                    'sca:MediaFront',
                    nest: () {
                      text('sca:ColorProcessing', s.colorMode);
                      b.element(
                        'sca:Resolution',
                        nest: () {
                          text('sca:Width', s.resolution);
                          text('sca:Height', s.resolution);
                        },
                      );
                      b.element(
                        'sca:ScanRegion',
                        nest: () {
                          text('sca:ScanRegionXOffset', 0);
                          text('sca:ScanRegionYOffset', 0);
                          text('sca:ScanRegionWidth', s.width);
                          text('sca:ScanRegionHeight', s.height);
                        },
                      );
                    },
                  ),
                );
              },
            );
          },
        ),
      );
    }, requestTimeout);
    return ScanJob.parse(parseBody(res.text, httpStatus: res.code));
  }

  /// Retrieves the image of [job] and returns it as a [ScannedPage].
  Future<ScannedPage> retrieveImage(
    ScanJob job,
    ScanSettings settings, {
    required String documentName,
  }) async {
    final started = DateTime.now();
    final res = await _call(ScanAction.retrieveImage, (b) {
      b.element(
        'sca:RetrieveImageRequest',
        nest: () {
          b.element(
            'sca:DocumentDescription',
            nest: () => b.element('sca:DocumentName', nest: documentName),
          );
          b.element('sca:JobId', nest: job.jobId);
          b.element('sca:JobToken', nest: job.jobToken);
        },
      );
    }, transferTimeout);
    final type = res.contentType;
    if (!type.toLowerCase().startsWith('multipart/')) {
      parseBody(res.text, httpStatus: res.code); // throws a fault if any
      throw WsdProtocolException('RetrieveImage response is not MTOM');
    }
    final parts = parseMultipart(res.bytes, type);
    if (parts.isEmpty) throw WsdProtocolException('empty MTOM response');
    for (final p in parts) {
      _trace('mime part', '${p.headers}\nbytes=${p.body.length}');
    }
    final root = _rootPart(parts, type);
    final rootText = utf8.decode(root.body, allowMalformed: true);
    _trace('response RetrieveImage envelope', rootText);
    final body = parseBody(rootText, httpStatus: res.code);
    final include = body
        .findAllElements('Include', namespace: Ns.xop)
        .firstOrNull;
    final href = include?.getAttribute('href');
    if (href == null) throw WsdProtocolException('xop:Include is missing');
    final image = findByCid(parts, href);
    final ms = DateTime.now().difference(started).inMilliseconds;
    _trace(
      'image',
      'bytes=${image.body.length} contentType=${image.contentType} '
          'head=${_hex(image.body, 16)} transferMs=$ms',
    );
    return ScannedPage(
      job: job,
      settings: settings,
      contentType: image.contentType,
      bytes: image.body,
    );
  }

  MimePart _rootPart(List<MimePart> parts, String contentType) {
    final start = contentTypeParam(contentType, 'start');
    if (start != null) {
      final id = start.replaceAll(RegExp('^<|>\$'), '');
      for (final p in parts) {
        if (p.contentId == id) return p;
      }
    }
    return parts.first;
  }

  Future<_Response> _call(
    String action,
    void Function(XmlBuilder b) body,
    Duration timeout,
  ) async {
    final envelope = buildEnvelope(
      to: endpoint.toString(),
      action: action,
      messageId: newMessageId(),
      body: body,
    );
    final op = action.split('/').last;
    _trace('request $op', envelope);
    final started = DateTime.now();
    final http.Response r;
    try {
      r = await _client
          .post(
            endpoint,
            headers: {'Content-Type': 'application/soap+xml; charset=utf-8'},
            body: utf8.encode(envelope),
          )
          .timeout(timeout);
    } on Exception catch (e) {
      _trace('error $op', e.toString());
      rethrow;
    }
    final res = _Response(
      r.statusCode,
      r.headers['content-type'] ?? '',
      r.bodyBytes,
    );
    final ms = DateTime.now().difference(started).inMilliseconds;
    _trace(
      'response $op',
      'status=${r.statusCode} contentType=${res.contentType} '
          'bytes=${r.bodyBytes.length} ms=$ms\n'
          '${res.contentType.startsWith('multipart/') ? '' : res.text}',
    );
    if (r.statusCode < 200 || r.statusCode >= 300) {
      try {
        parseBody(res.text, httpStatus: r.statusCode); // throws a fault if any
      } on WsdProtocolException {
        // No SOAP fault in the body: report the HTTP status below.
      }
      throw WsdProtocolException('$op returned HTTP ${r.statusCode}');
    }
    return res;
  }

  static String _hex(List<int> b, int n) =>
      b.take(n).map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ');
}

class _Response {
  _Response(this.code, this.contentType, this.bytes);

  final int code;
  final String contentType;
  final Uint8List bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);
}
