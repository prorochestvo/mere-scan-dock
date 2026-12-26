import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// How the fake answers `CreateScanJob`.
enum CreateMode { ok, drop, hang, malformed }

/// A loopback WS-Scan server with synthetic, scriptable responses.
class FakeScanner {
  FakeScanner._(this._server, {this.secure = false}) {
    _server.listen(_handle);
  }

  final HttpServer _server;

  /// Whether the fake serves TLS.
  final bool secure;
  final requests = <String>[];

  /// Answers a request for the operation (for example `CancelJob`) with
  /// `303 See Other` to the given location, before any other handling.
  final redirects = <String, Uri>{};

  /// Returns a SOAP fault for CreateScanJob when set.
  String? createFaultSubcode;
  int createFaultStatus = 400;

  /// Number of CreateScanJob requests that get the fault; null means always.
  int? createFaultCount;

  CreateMode createMode = CreateMode.ok;

  /// Returns a SOAP fault over HTTP 200 for GetScannerElements when set.
  String? elementsFaultSubcode;

  /// Returns a SOAP fault for RetrieveImage when set.
  String? retrieveFaultSubcode;

  /// Splits the RetrieveImage body into chunks of this size.
  int? chunkSize;
  Duration chunkDelay = Duration.zero;

  /// Closes the connection after this many body bytes.
  int? truncateAt;

  /// Paces the RetrieveImage body to this many bytes per second.
  int? bytesPerSecond;

  /// Stops sending after this many body bytes and keeps the connection open.
  int? stallAt;
  final stalled = Completer<void>();

  /// Folds the root Content-ID header over two lines.
  bool foldHeaders = false;

  /// Replaces the xop:Include href (the default points to the image).
  String? includeHref;
  bool malformedRoot = false;

  /// Text before the first delimiter and after the closing delimiter.
  String preamble = '';
  String epilogue = '';

  /// Length of the RetrieveImage body.
  int get mtomLength => _mtom(jpeg).length;

  /// Ends the job with `ClientErrorNoImagesAvailable` after this many images.
  /// A new CreateScanJob starts the count again.
  int? maxPages;

  /// Open jobs by id, with the number of images sent for each. A cancelled
  /// job leaves the map, like on the HP M125nw. A second CreateScanJob opens
  /// another job at once (the HP queues it and sends no busy fault).
  final _openJobs = <String, int>{};
  int _nextJobId = 7;

  /// The `ColorProcessing` value of the latest CreateScanJob.
  String colorMode = 'Grayscale8';

  /// Builds the image bytes for the 1-based page number; the default is [jpeg].
  Uint8List Function(int page)? pageImage;

  /// The advertised and returned image format. Other than `jfif`, the
  /// capabilities list only this format.
  String imageFormat = 'jfif';

  /// The advertised platen resolutions; null keeps the built-in list.
  List<int>? resolutions;

  /// Wait before every answer, for slow-scanner tests.
  Duration responseDelay = Duration.zero;

  /// Bytes of XML comment appended to the capabilities response.
  int capabilitiesPadding = 0;

  /// Synthetic 850 x 1100 gray JPEG (8.5 x 11 in at 100 DPI).
  final Uint8List jpeg = Uint8List.fromList(
    img.encodeJpg(img.Image(width: 850, height: 1100, numChannels: 1)),
  );

  /// Binds [address] (loopback by default) on [port] (0 picks a free port).
  ///
  /// With [tls] the fake serves HTTPS with that context.
  static Future<FakeScanner> start({
    InternetAddress? address,
    int port = 0,
    SecurityContext? tls,
  }) async {
    final host = address ?? InternetAddress.loopbackIPv4;
    return tls == null
        ? FakeScanner._(await HttpServer.bind(host, port))
        : FakeScanner._(
            await HttpServer.bindSecure(host, port, tls),
            secure: true,
          );
  }

  int get port => _server.port;

  Uri get endpoint => Uri.parse(
    '${secure ? 'https' : 'http'}://127.0.0.1:${_server.port}/scanner',
  );

  Iterable<String> requestsFor(String op) =>
      requests.where((r) => r.contains('${op}Request'));

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    requests.add(body);
    final res = req.response;
    try {
      if (responseDelay > Duration.zero) {
        await Future<void>.delayed(responseDelay);
      }
      for (final MapEntry(key: op, value: to) in redirects.entries) {
        if (body.contains('${op}Request')) {
          res.statusCode = HttpStatus.seeOther;
          res.headers.set(HttpHeaders.locationHeader, to.toString());
          await res.close();
          return;
        }
      }
      if (body.contains('GetScannerElementsRequest') &&
          elementsFaultSubcode != null) {
        _soap(res, fault(elementsFaultSubcode!));
      } else if (body.contains('GetScannerElementsRequest')) {
        _soap(
          res,
          body.contains('sca:ScannerConfiguration')
              ? '$_capabilities<!--${'x' * capabilitiesPadding}-->'
              : status,
        );
      } else if (body.contains('CreateScanJobRequest')) {
        await _create(res, body);
        return;
      } else if (body.contains('RetrieveImageRequest')) {
        if (retrieveFaultSubcode != null) {
          res.statusCode = 400;
          _soap(res, fault(retrieveFaultSubcode!));
        } else if (!_openJobs.containsKey(_jobId(body))) {
          res.statusCode = 400;
          _soap(res, fault('ClientErrorJobIdNotFound'));
        } else if (maxPages != null && _openJobs[_jobId(body)]! >= maxPages!) {
          res.statusCode = 400;
          _soap(res, fault('ClientErrorNoImagesAvailable'));
        } else {
          await _retrieve(res, _jobId(body)!);
          return;
        }
      } else if (body.contains('CancelJobRequest')) {
        _openJobs.remove(_jobId(body));
        _soap(res, '<sca:CancelJobResponse/>');
      } else {
        res.statusCode = 400;
      }
      await res.close();
    } on Exception {
      // The client went away.
    }
  }

  Future<void> _create(HttpResponse res, String body) async {
    final n = requestsFor('CreateScanJob').length;
    if (createMode == CreateMode.drop) {
      (await res.detachSocket()).destroy();
      return;
    }
    if (createMode == CreateMode.hang) return;
    if (createMode == CreateMode.malformed) {
      _soap(res, '<sca:CreateScanJobResponse><sca:JobId>');
    } else if (createFaultSubcode != null &&
        (createFaultCount == null || n <= createFaultCount!)) {
      res.statusCode = createFaultStatus;
      _soap(res, fault(createFaultSubcode!));
    } else {
      final id = '${_nextJobId++}';
      _openJobs[id] = 0;
      colorMode =
          RegExp(
            r'<sca:ColorProcessing>([^<]*)</sca:ColorProcessing>',
          ).firstMatch(body)?.group(1) ??
          colorMode;
      _soap(
        res,
        _createResponse
            .replaceFirst('<sca:JobId>7<', '<sca:JobId>$id<')
            .replaceFirst('token-7', 'token-$id'),
      );
    }
    await res.close();
  }

  static String? _jobId(String body) =>
      RegExp(r'<sca:JobId>([^<]*)</sca:JobId>').firstMatch(body)?.group(1);

  String get _capabilities {
    var xml = capabilities;
    if (imageFormat != 'jfif') {
      xml = xml.replaceAll(
        RegExp(
          r'<sca:FormatValue>dib</sca:FormatValue>\n'
          r'<sca:FormatValue>jfif</sca:FormatValue>',
        ),
        '<sca:FormatValue>$imageFormat</sca:FormatValue>',
      );
    }
    if (resolutions != null) {
      xml = xml
          .replaceFirst(
            RegExp(r'<sca:Widths>.*</sca:Widths>'),
            '<sca:Widths>${resolutions!.map((r) => '<sca:Width>$r</sca:Width>').join()}</sca:Widths>',
          )
          .replaceFirst(
            RegExp(r'<sca:Heights>.*</sca:Heights>'),
            '<sca:Heights>${resolutions!.map((r) => '<sca:Height>$r</sca:Height>').join()}</sca:Heights>',
          );
    }
    return xml;
  }

  String get _createResponse {
    // A BMP row is padded to 4 bytes: 850 gray pixels take 852 bytes.
    final stride = imageFormat == 'jfif'
        ? (colorMode == 'RGB24' ? 2550 : 850)
        : (colorMode == 'RGB24' ? 2552 : 852);
    return createResponse
        .replaceFirst(
          '<sca:Format>jfif</sca:Format>',
          '<sca:Format>$imageFormat</sca:Format>',
        )
        .replaceFirst('<sca:BytesPerLine>850<', '<sca:BytesPerLine>$stride<');
  }

  Uint8List _mtom(Uint8List image) {
    const boundary = 'uuid:00000000-0000-4000-8000-000000000001';
    final rootId = foldHeaders
        ? 'Content-ID:\r\n <root@example.invalid>'
        : 'Content-ID: <root@example.invalid>';
    final root = malformedRoot
        ? '<soap:Envelope'
        : envelope(
            retrieveResponse.replaceFirst(
              'cid:image%40example.invalid',
              includeHref ?? 'cid:image%40example.invalid',
            ),
          );
    return (BytesBuilder()
          ..add(ascii.encode(preamble))
          ..add(
            ascii.encode(
              '--$boundary\r\n'
              'Content-Type: application/xop+xml; charset=utf-8;\r\n'
              ' type="application/soap+xml"\r\n'
              '$rootId\r\n\r\n',
            ),
          )
          ..add(utf8.encode(root))
          ..add(
            ascii.encode(
              '\r\n--$boundary\r\n'
              'Content-Type: application/octet-stream\r\n'
              'Content-ID: <image@example.invalid>\r\n\r\n',
            ),
          )
          ..add(image)
          ..add(ascii.encode('\r\n--$boundary--\r\n$epilogue')))
        .takeBytes();
  }

  Future<void> _retrieve(HttpResponse res, String jobId) async {
    const boundary = 'uuid:00000000-0000-4000-8000-000000000001';
    res.headers.set(
      'content-type',
      'multipart/related; type="application/xop+xml"; '
          'boundary="$boundary"; start="<root@example.invalid>"; '
          'start-info="application/soap+xml"',
    );
    final page = _openJobs[jobId] = _openJobs[jobId]! + 1;
    final data = _mtom(pageImage?.call(page) ?? jpeg);
    if (truncateAt != null && stallAt == null) {
      // Announce the full length, send part of it, and drop the connection.
      final socket = await res.detachSocket(writeHeaders: false);
      socket
        ..write(
          'HTTP/1.1 200 OK\r\n'
          'content-type: ${res.headers.contentType}\r\n'
          'content-length: ${data.length}\r\n\r\n',
        )
        ..add(data.sublist(0, truncateAt));
      await socket.flush();
      socket.destroy();
      return;
    }
    final rate = bytesPerSecond;
    final step = chunkSize ?? (rate == null ? data.length : 16 * 1024);
    var sent = 0;
    while (sent < data.length) {
      var end = (sent + step).clamp(0, data.length);
      final stop = stallAt ?? truncateAt;
      if (stop != null && end > stop) end = stop;
      if (end > sent) {
        res.add(data.sublist(sent, end));
        await res.flush();
        sent = end;
      }
      if (stop != null && sent >= stop) {
        if (!stalled.isCompleted) stalled.complete();
        await res.done.then<void>((_) {}, onError: (_) {});
        return;
      }
      final wait = rate == null
          ? chunkDelay
          : Duration(
              microseconds: step * Duration.microsecondsPerSecond ~/ rate,
            );
      if (wait > Duration.zero) await Future<void>.delayed(wait);
    }
    await res.close();
  }

  void _soap(HttpResponse res, String inner) {
    res.headers.set('content-type', 'application/soap+xml; charset=utf-8');
    res.write(envelope(inner));
  }
}

String envelope(String body) =>
    '<?xml version="1.0" encoding="utf-8"?>'
    '<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope" '
    'xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing" '
    'xmlns:sca="http://schemas.microsoft.com/windows/2006/08/wdp/scan" '
    'xmlns:xop="http://www.w3.org/2004/08/xop/include">'
    '<soap:Header><wsa:Action>response</wsa:Action></soap:Header>'
    '<soap:Body>$body</soap:Body></soap:Envelope>';

String fault(String subcode) =>
    '<soap:Fault><soap:Code><soap:Value>soap:Receiver</soap:Value>'
    '<soap:Subcode><soap:Value>sca:$subcode</soap:Value></soap:Subcode>'
    '</soap:Code><soap:Reason><soap:Text xml:lang="en">busy</soap:Text>'
    '</soap:Reason></soap:Fault>';

const capabilities = '''
<sca:GetScannerElementsResponse><sca:ScannerElements>
<sca:ElementData Name="sca:ScannerDescription" Valid="true">
<sca:ScannerDescription><sca:ScannerName>Fake Scanner</sca:ScannerName></sca:ScannerDescription>
</sca:ElementData>
<sca:ElementData Name="sca:ScannerConfiguration" Valid="true">
<sca:ScannerConfiguration>
<sca:DeviceSettings><sca:BrightnessSupported>true</sca:BrightnessSupported><sca:ContrastSupported>true</sca:ContrastSupported><sca:FormatsSupported>
<sca:FormatValue>dib</sca:FormatValue>
<sca:FormatValue>jfif</sca:FormatValue>
</sca:FormatsSupported></sca:DeviceSettings>
<sca:Platen>
<sca:PlatenColor><sca:ColorEntry>RGB24</sca:ColorEntry><sca:ColorEntry>Grayscale8</sca:ColorEntry></sca:PlatenColor>
<sca:PlatenMinimumSize><sca:Width>1</sca:Width><sca:Height>1</sca:Height></sca:PlatenMinimumSize>
<sca:PlatenMaximumSize><sca:Width>8500</sca:Width><sca:Height>11000</sca:Height></sca:PlatenMaximumSize>
<sca:PlatenResolutions>
<sca:Widths><sca:Width>75</sca:Width><sca:Width>150</sca:Width><sca:Width>300</sca:Width></sca:Widths>
<sca:Heights><sca:Height>75</sca:Height><sca:Height>150</sca:Height><sca:Height>300</sca:Height></sca:Heights>
</sca:PlatenResolutions>
</sca:Platen>
</sca:ScannerConfiguration>
</sca:ElementData>
</sca:ScannerElements></sca:GetScannerElementsResponse>''';

const createResponse = '''
<sca:CreateScanJobResponse>
<sca:JobId>7</sca:JobId><sca:JobToken>token-7</sca:JobToken>
<sca:ImageInformation><sca:MediaFrontImageInfo>
<sca:PixelsPerLine>850</sca:PixelsPerLine><sca:NumberOfLines>1100</sca:NumberOfLines><sca:BytesPerLine>850</sca:BytesPerLine>
</sca:MediaFrontImageInfo></sca:ImageInformation>
<sca:DocumentFinalParameters><sca:Format>jfif</sca:Format>
<sca:MediaSides><sca:MediaFront><sca:Resolution><sca:Width>100</sca:Width><sca:Height>100</sca:Height></sca:Resolution></sca:MediaFront></sca:MediaSides>
</sca:DocumentFinalParameters>
</sca:CreateScanJobResponse>''';

const retrieveResponse =
    '<sca:RetrieveImageResponse><sca:ScanData>'
    '<xop:Include href="cid:image%40example.invalid"/>'
    '</sca:ScanData></sca:RetrieveImageResponse>';

const status = '''
<sca:GetScannerElementsResponse><sca:ScannerElements>
<sca:ElementData Name="sca:ScannerStatus" Valid="true">
<sca:ScannerStatus><sca:ScannerCurrentTime>2026-01-01T00:00:00Z</sca:ScannerCurrentTime>
<sca:ScannerState>Processing</sca:ScannerState>
<sca:ScannerStateReasons><sca:ScannerStateReason>AttentionRequired</sca:ScannerStateReason></sca:ScannerStateReasons>
</sca:ScannerStatus>
</sca:ElementData>
</sca:ScannerElements></sca:GetScannerElementsResponse>''';
