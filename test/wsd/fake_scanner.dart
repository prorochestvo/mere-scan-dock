import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// A loopback WS-Scan server with synthetic responses.
class FakeScanner {
  FakeScanner._(this._server) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final requests = <String>[];

  /// Returns a SOAP fault for CreateScanJob when set.
  String? createFaultSubcode;

  /// Synthetic 850 x 1100 gray JPEG (8.5 x 11 in at 100 DPI).
  final Uint8List jpeg = Uint8List.fromList(
    img.encodeJpg(img.Image(width: 850, height: 1100, numChannels: 1)),
  );

  static Future<FakeScanner> start() async =>
      FakeScanner._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  Uri get endpoint => Uri.parse('http://127.0.0.1:${_server.port}/scanner');

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    requests.add(body);
    final res = req.response;
    if (body.contains('GetScannerElementsRequest')) {
      _soap(res, capabilities);
    } else if (body.contains('CreateScanJobRequest')) {
      if (createFaultSubcode != null) {
        res.statusCode = 400;
        _soap(res, fault(createFaultSubcode!));
      } else {
        _soap(res, createResponse);
      }
    } else if (body.contains('RetrieveImageRequest')) {
      const boundary = 'uuid:00000000-0000-4000-8000-000000000001';
      res.headers.set(
        'content-type',
        'multipart/related; type="application/xop+xml"; '
            'boundary="$boundary"; start="<root@example.invalid>"; '
            'start-info="application/soap+xml"',
      );
      final out = BytesBuilder()
        ..add(
          ascii.encode(
            '--$boundary\r\n'
            'Content-Type: application/xop+xml; charset=utf-8; '
            'type="application/soap+xml"\r\n'
            'Content-ID: <root@example.invalid>\r\n\r\n',
          ),
        )
        ..add(utf8.encode(envelope(retrieveResponse)))
        ..add(
          ascii.encode(
            '\r\n--$boundary\r\n'
            'Content-Type: application/octet-stream\r\n'
            'Content-ID: <image@example.invalid>\r\n\r\n',
          ),
        )
        ..add(jpeg)
        ..add(ascii.encode('\r\n--$boundary--\r\n'));
      res.add(out.takeBytes());
    } else {
      res.statusCode = 400;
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
<sca:ElementData Name="sca:ScannerConfiguration" Valid="true">
<sca:ScannerConfiguration>
<sca:DeviceSettings><sca:FormatsSupported>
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
