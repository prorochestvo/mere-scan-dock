import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:xml/xml.dart';

import 'envelope.dart';
import 'errors.dart';
import 'model.dart';
import 'mtom.dart';

/// Receives protocol events for the debug trace.
typedef WsdTrace = void Function(String event, [String? detail]);

/// Returns the WS-Scan endpoint for the user's input.
///
/// Accepts `host`, `host:port`, an IPv6 address (bare or in brackets, with
/// an optional zone id such as `%en0`, and with an optional port after the
/// brackets), or a full URL. A bare host gets port 3911 and path `/scanner`.
/// A zone id is escaped once: `%en0` and `%25en0` give the same host.
/// The host is lowercase and loses one trailing dot. User information and a
/// fragment are rejected.
/// Throws [FormatException] when the input has no usable host or port.
Uri scannerEndpoint(String input) {
  final s = input.trim();
  if (s.isEmpty) throw const FormatException('The address is empty.');
  if (s.contains('://')) return _checkedUri(_encodeZone(s));
  String host;
  String? port;
  if (s.startsWith('[')) {
    final end = s.indexOf(']');
    if (end < 0) throw const FormatException('Missing "]" in the address.');
    host = s.substring(1, end);
    final rest = s.substring(end + 1);
    if (rest.isNotEmpty) {
      if (!rest.startsWith(':')) {
        throw const FormatException('Unexpected text after "]".');
      }
      port = rest.substring(1);
    }
  } else if (s.indexOf(':') != s.lastIndexOf(':')) {
    host = s; // A bare IPv6 address has several colons.
  } else if (s.contains(':')) {
    final i = s.indexOf(':');
    host = s.substring(0, i);
    port = s.substring(i + 1);
  } else {
    host = s;
  }
  if (host.isEmpty || _urlDelimiters.hasMatch(host)) {
    throw const FormatException('The host is not valid.');
  }
  final portNumber = port == null ? 3911 : int.tryParse(port);
  if (portNumber == null || portNumber < 1 || portNumber > 65535) {
    throw const FormatException('The port must be from 1 to 65535.');
  }
  if (host.contains(':')) {
    return _checkedUri('http://[${_zoneEscaped(host)}]:$portNumber/scanner');
  }
  if (host.contains('%')) throw const FormatException('The host is not valid.');
  return _checkedUri('http://$host:$portNumber/scanner');
}

/// Characters that end or split the authority of a URL, and whitespace.
final _urlDelimiters = RegExp(r'[/?#@\\\s\[\]]');

final _zoneId = RegExp(r'^[A-Za-z0-9._~-]+$');

/// Escapes the `%` of an IPv6 zone id as `%25`. A zone that already starts
/// with `25` after the `%` counts as escaped.
String _zoneEscaped(String host) {
  final i = host.indexOf('%');
  if (i < 0) return host;
  final zone = host.startsWith('25', i + 1)
      ? host.substring(i + 3)
      : host.substring(i + 1);
  if (!_zoneId.hasMatch(zone)) {
    throw const FormatException('The zone id of the address is not valid.');
  }
  return '${host.substring(0, i)}%25$zone';
}

String _encodeZone(String url) {
  final open = url.indexOf('[');
  final close = url.indexOf(']');
  if (open < 0 || close < open) return url;
  return url.substring(0, open + 1) +
      _zoneEscaped(url.substring(open + 1, close)) +
      url.substring(close);
}

Uri _checkedUri(String text) {
  final Uri uri;
  try {
    uri = Uri.parse(text);
    if ((uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      throw const FormatException('Use an http or https address.');
    }
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) {
      throw const FormatException('The port must be from 1 to 65535.');
    }
    if (uri.userInfo.isNotEmpty) {
      throw const FormatException(
        'The address must not hold user information.',
      );
    }
    if (uri.hasFragment) {
      throw const FormatException('The address must not hold a fragment.');
    }
    var host = uri.host.toLowerCase();
    if (host.endsWith('.')) host = host.substring(0, host.length - 1);
    if (host.isEmpty) throw const FormatException('The host is not valid.');
    return host == uri.host ? uri : uri.replace(host: host);
  } on ArgumentError {
    throw const FormatException('The address is not valid.');
  }
}

/// Timeouts of a [WsdClient].
class WsdTimeouts {
  const WsdTimeouts({
    this.connect = const Duration(seconds: 5),
    this.firstByte = const Duration(seconds: 120),
    this.inactivity = const Duration(seconds: 60),
    this.transfer = const Duration(minutes: 15),
    this.shortOperation = const Duration(minutes: 2),
    this.cancel = const Duration(seconds: 5),
  });

  /// TCP connection (applies to the default HTTP client only).
  final Duration connect;

  /// Wait for the response headers.
  final Duration firstByte;

  /// Silence on the response body stream.
  final Duration inactivity;

  /// Whole image transfer.
  final Duration transfer;

  /// Whole short operation (capabilities, job creation).
  final Duration shortOperation;

  /// Whole `CancelJob` call.
  final Duration cancel;
}

/// A WS-Scan client for one scanner endpoint.
///
/// It runs one page job at a time. [cancel] aborts the active job.
///
/// HTTPS without [pinnedDigest] uses the platform trust of [securityContext].
/// When that trust rejects the certificate, the request fails with
/// [CertificateUntrusted]. With [pinnedDigest] the client trusts only a leaf
/// certificate with that SHA-256 digest at this host and port, and any other
/// certificate fails with [CertificateChanged]. An injected [client] skips
/// all certificate handling.
class WsdClient {
  WsdClient(
    this.endpoint, {
    http.Client? client,
    WsdTrace? trace,
    this.timeouts = const WsdTimeouts(),
    this.busyRetryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
    ],
    SecurityContext? securityContext,
    this.pinnedDigest,
  }) : _trace = trace ?? _noTrace {
    final pin = pinnedDigest;
    if (pin != null && !isCertificateDigest(pin)) {
      throw ArgumentError.value(
        pin,
        'pinnedDigest',
        'must be 64 lowercase hexadecimal characters',
      );
    }
    _injected = client;
    _securityContext = securityContext;
  }

  /// SHA-256 of the trusted leaf certificate, or null without a pin.
  final String? pinnedDigest;

  http.Client? _injected;
  SecurityContext? _securityContext;

  /// Open per-request clients. [close] closes them.
  final _open = <http.Client>{};
  bool _closed = false;

  /// Returns the client for one request.
  ///
  /// An injected client is shared and skips certificate handling. Otherwise
  /// the request gets its own client, whose certificate callback writes to
  /// [capture] only. Capture then belongs to that request, whatever else
  /// runs or is cancelled at the same time. The caller passes the result to
  /// [_release].
  http.Client _acquire(_Capture capture) {
    final injected = _injected;
    if (injected != null) return injected;
    if (_closed) throw http.ClientException('the client is closed');
    final pin = pinnedDigest;
    final http.Client client;
    if (endpoint.scheme != 'https') {
      client = IOClient(HttpClient()..connectionTimeout = timeouts.connect);
    } else {
      // The pin covers the leaf certificate. `badCertificateCallback` can get
      // another certificate of the chain, so the check reads
      // `SecureSocket.peerCertificate` (always the leaf) after the handshake
      // and before the client writes any request bytes.
      final io = HttpClient()
        ..connectionTimeout = timeouts.connect
        ..findProxy = ((_) => 'DIRECT')
        ..connectionFactory = (url, _, _) => _connectPinned(url, capture, pin);
      client = IOClient(io);
    }
    _open.add(client);
    return client;
  }

  /// Opens a TLS connection and accepts it only when the leaf certificate
  /// passes. Without [pin] the platform trust must accept the chain. With
  /// [pin] the leaf digest must equal it at this host and port. A refused
  /// connection is destroyed before the client writes request bytes, and its
  /// certificate goes to [capture].
  Future<ConnectionTask<Socket>> _connectPinned(
    Uri url,
    _Capture capture,
    String? pin,
  ) async {
    final host = url.host;
    final port = url.port;
    var chainTrusted = true;
    final task = await SecureSocket.startConnect(
      host,
      port,
      context: pin != null
          ? SecurityContext(withTrustedRoots: false)
          : (_securityContext ?? SecurityContext.defaultContext),
      onBadCertificate: (_) {
        chainTrusted = false;
        return true;
      },
    );
    final checked = task.socket.then<Socket>((socket) {
      final leaf = socket.peerCertificate;
      final digest = leaf == null
          ? null
          : crypto.sha256.convert(leaf.der).toString();
      final accepted =
          digest != null &&
          (pin == null
              ? chainTrusted
              : digest == pin &&
                    _bareHost(host) == _bareHost(endpoint.host) &&
                    port == _effectivePort);
      if (!accepted) {
        socket.destroy();
        if (digest != null) {
          capture.rejected = _RejectedCertificate(host, port, digest);
        }
        throw const _CertificateRefused();
      }
      return socket;
    });
    return ConnectionTask.fromSocket(checked, task.cancel);
  }

  void _release(http.Client client) {
    if (identical(client, _injected)) return;
    if (_open.remove(client)) client.close();
  }

  int get _effectivePort => endpoint.hasPort ? endpoint.port : 443;

  static String _bareHost(String host) {
    final h = host.toLowerCase();
    return h.startsWith('[') && h.endsWith(']')
        ? h.substring(1, h.length - 1)
        : h;
  }

  final Uri endpoint;
  final WsdTimeouts timeouts;

  /// Waits between `CreateScanJob` retries while the scanner is busy.
  final List<Duration> busyRetryDelays;

  final WsdTrace _trace;

  static void _noTrace(String event, [String? detail]) {}

  /// Longest trace detail. Longer text is cut so that a payload that was
  /// taken for text cannot fill the trace.
  static const maxTraceDetail = 64 * 1024;

  static const _maxBody = 4 * 1024 * 1024;

  bool _pageActive = false;
  bool _cancelRequested = false;
  String? _activeJobId;
  Completer<void> _cancelSignal = Completer<void>();
  Future<void>? _cancelling;
  Completer<void>? _inflight;

  void close() {
    _closed = true;
    _injected?.close();
    for (final c in _open.toList()) {
      _release(c);
    }
  }

  void _emit(String event, [String? detail]) {
    if (detail != null && detail.length > maxTraceDetail) {
      final cut = detail.length - maxTraceDetail;
      detail = '${detail.substring(0, maxTraceDetail)}... [truncated $cut]';
    }
    try {
      _trace(event, detail);
    } on Object {
      // A trace failure must not change the result of a scan.
    }
  }

  Future<ScannerCapabilities> getScannerElements() async {
    return _mapFaults(() async {
      final res = await _call(
        ScanAction.getScannerElements,
        (b) => _requestElements(b, const [
          'sca:ScannerDescription',
          'sca:ScannerConfiguration',
          'sca:ScannerStatus',
          'sca:DefaultScanTicket',
        ]),
        timeouts.shortOperation,
      );
      return ScannerCapabilities.parse(
        parseBody(res.text, httpStatus: res.code),
      );
    });
  }

  /// Reads `ScannerStatus` only.
  Future<ScannerStatus> getScannerStatus() async {
    return _mapFaults(() async {
      final res = await _call(
        ScanAction.getScannerElements,
        (b) => _requestElements(b, const ['sca:ScannerStatus']),
        timeouts.shortOperation,
      );
      return ScannerStatus.parse(parseBody(res.text, httpStatus: res.code));
    });
  }

  static void _requestElements(XmlBuilder b, List<String> names) {
    b.element(
      'sca:GetScannerElementsRequest',
      nest: () => b.element(
        'sca:RequestedElements',
        nest: () {
          for (final n in names) {
            b.element('sca:Name', nest: n);
          }
        },
      ),
    );
  }

  /// Creates a scan job.
  ///
  /// While the scanner does not accept jobs, retries after each delay of
  /// [busyRetryDelays], then throws [ScannerBusy]. A lost or unreadable
  /// response throws [UnknownJobOutcome] and is never retried: the scanner
  /// may hold an active job whose id is unknown.
  Future<ScanJob> createScanJob(
    ScanSettings s, {
    required String jobName,
  }) async {
    var attempt = 0;
    while (true) {
      try {
        final res = await _call(
          ScanAction.createScanJob,
          (b) => _createScanJobBody(b, s, jobName),
          timeouts.shortOperation,
        );
        final ScanJob job;
        try {
          job = ScanJob.parse(parseBody(res.text, httpStatus: res.code));
        } on WsdProtocolException catch (e) {
          throw UnknownJobOutcome(e);
        }
        _activeJobId = job.jobId;
        return job;
      } on WsdFault catch (f) {
        if (faultSubcodeName(f) != 'ServerErrorNotAcceptingJobs') {
          throw failureFromFault(f);
        }
        ScannerStatus? status;
        try {
          status = await getScannerStatus();
          _emit('scanner status', status.toString());
        } on ScanCancelled {
          rethrow;
        } on Exception catch (e) {
          _emit('error scanner status', e.toString());
        }
        if (_cancelRequested) throw const ScanCancelled();
        if (attempt >= busyRetryDelays.length) throw ScannerBusy(status);
        await Future.any([
          Future<void>.delayed(busyRetryDelays[attempt++]),
          _cancelSignal.future,
        ]);
        if (_cancelRequested) throw const ScanCancelled();
      } on ScanCancelled {
        rethrow;
      } on UnknownJobOutcome {
        rethrow;
      } on CertificateChallenge {
        rethrow; // The handshake failed: the job request did not reach the peer.
      } on ScanTimeout catch (e) {
        throw UnknownJobOutcome(e);
      } on ScanTransportFailure catch (e) {
        throw UnknownJobOutcome(e);
      } on WsdProtocolException catch (e) {
        throw UnknownJobOutcome(e);
      }
    }
  }

  void _createScanJobBody(XmlBuilder b, ScanSettings s, String jobName) {
    // Element order and the absence of MustHonor follow a request that this
    // project's target scanner is known to accept. The final parameters in
    // the response report any value the scanner substituted.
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
              text('sca:JobOriginatingUserName', 'MereScan');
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
              if (s.brightness != null || s.contrast != null) {
                // Exposure follows InputSource in the WS-Scan ticket schema.
                // The caller sets the values only when the scanner supports
                // them.
                b.element(
                  'sca:Exposure',
                  nest: () => b.element(
                    'sca:ExposureSettings',
                    nest: () {
                      if (s.brightness != null) {
                        text('sca:Brightness', s.brightness!);
                      }
                      if (s.contrast != null) {
                        text('sca:Contrast', s.contrast!);
                      }
                    },
                  ),
                );
              }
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
  }

  /// Scans one page: creates the job and retrieves its image into [tempDir].
  ///
  /// Returns null when the scanner reports `ClientErrorNoImagesAvailable`
  /// (normal completion without an image). Only one page job can be active.
  ///
  /// [onProgress] gets 0 once after the job is created, then the cumulative
  /// count of `RetrieveImage` body bytes read, once per received chunk.
  /// [onJob] gets the created job just before that 0 call.
  Future<ScannedPage?> scanPage(
    ScanSettings settings, {
    required String jobName,
    required Directory tempDir,
    void Function(ScanJob job)? onJob,
    void Function(int receivedBytes)? onProgress,
  }) async {
    if (_pageActive) throw StateError('a page job is already active');
    _pageActive = true;
    _cancelRequested = false;
    _cancelSignal = Completer<void>();
    _cancelling = null;
    _activeJobId = null;
    try {
      final job = await createScanJob(settings, jobName: jobName);
      if (_cancelRequested) {
        await (_cancelling ??= _sendCancelJob(job.jobId, timeouts.cancel));
        throw const ScanCancelled();
      }
      onJob?.call(job);
      onProgress?.call(0);
      try {
        return await retrieveImage(
          job,
          settings,
          documentName: jobName,
          tempDir: tempDir,
          onProgress: onProgress,
        );
      } on Exception catch (e) {
        // A failed transfer leaves the job active on the scanner, and the
        // next job would get ServerErrorNotAcceptingJobs. Cancel it.
        if (e is! ScanCancelled && e is! JobNotFound) {
          await (_cancelling ??= _sendCancelJob(job.jobId, timeouts.cancel));
        }
        rethrow;
      }
    } finally {
      // Keep the guard until a cancellation in flight has finished.
      final pending = _cancelling;
      if (pending != null) await pending;
      _cancelling = null;
      _cancelSignal = Completer<void>();
      _pageActive = false;
      _cancelRequested = false;
      _activeJobId = null;
    }
  }

  /// Aborts the active request and cancels the job when its id is known.
  ///
  /// The cancelled call throws [ScanCancelled]. Does nothing when idle.
  /// [timeout] replaces `timeouts.cancel` for the `CancelJob` request.
  Future<void> cancel({Duration? timeout}) async {
    final inflight = _inflight;
    if (!_pageActive && inflight == null) return;
    _cancelRequested = true;
    if (!_cancelSignal.isCompleted) _cancelSignal.complete();
    if (inflight != null && !inflight.isCompleted) inflight.complete();
    final id = _activeJobId;
    if (id != null) {
      await (_cancelling ??= _sendCancelJob(id, timeout ?? timeouts.cancel));
    }
  }

  Future<void> _sendCancelJob(String jobId, Duration timeout) async {
    final abort = Completer<void>();
    http.Client? client;
    try {
      client = _acquire(_Capture());
      final envelope = buildEnvelope(
        to: endpoint.toString(),
        action: ScanAction.cancelJob,
        messageId: newMessageId(),
        body: (b) => b.element(
          'sca:CancelJobRequest',
          nest: () => b.element('sca:JobId', nest: jobId),
        ),
      );
      _emit('request CancelJob', envelope);
      final req =
          http.AbortableRequest('POST', endpoint, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/soap+xml; charset=utf-8'
            ..bodyBytes = utf8.encode(envelope);
      // One deadline covers the headers and the body.
      final (code, bytes) = await () async {
        final res = await client!.send(req);
        return (res.statusCode, await _readLimited(res.stream));
      }().timeout(timeout);
      _emit(
        'response CancelJob',
        'status=$code\n${utf8.decode(bytes, allowMalformed: true)}',
      );
    } on Exception catch (e) {
      _emit(
        'error CancelJob',
        e is CertificateChallenge ? 'certificate' : e.toString(),
      );
    } finally {
      if (!abort.isCompleted) abort.complete();
      if (client != null) _release(client);
    }
  }

  /// Retrieves the image of [job] into a file in [tempDir].
  ///
  /// Returns null for `ClientErrorNoImagesAvailable`. The caller owns and
  /// deletes the file of the returned page. A failed transfer leaves no file.
  /// [onProgress] gets the cumulative count of body bytes, once per chunk.
  Future<ScannedPage?> retrieveImage(
    ScanJob job,
    ScanSettings settings, {
    required String documentName,
    required Directory tempDir,
    void Function(int receivedBytes)? onProgress,
  }) async {
    final started = DateTime.now();
    try {
      return await _withRequest<ScannedPage>(
        ScanAction.retrieveImage,
        (b) {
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
        },
        timeouts.transfer,
        (res, stream) async {
          final type = res.headers['content-type'] ?? '';
          _emit(
            'response RetrieveImage',
            'status=${res.statusCode} contentType=$type',
          );
          final ok = res.statusCode >= 200 && res.statusCode < 300;
          if (!ok || !type.toLowerCase().startsWith('multipart/')) {
            final text = utf8.decode(
              await _readLimited(stream),
              allowMalformed: true,
            );
            _emit('response RetrieveImage body', text);
            parseBody(text, httpStatus: res.statusCode); // throws a fault
            throw WsdProtocolException(
              ok
                  ? 'RetrieveImage response is not MTOM'
                  : 'RetrieveImage returned HTTP ${res.statusCode}',
            );
          }
          var received = 0;
          final counted = onProgress == null
              ? stream
              : stream.map((chunk) {
                  received += chunk.length;
                  onProgress(received);
                  return chunk;
                });
          final mtom = await readMtom(counted, type, tempDir: tempDir);
          try {
            for (final p in mtom.files) {
              _emit('mime part', '${p.headers}\nfile=${p.file.lengthSync()}');
            }
            final rootText = utf8.decode(mtom.root, allowMalformed: true);
            _emit('response RetrieveImage envelope', rootText);
            final body = parseBody(rootText, httpStatus: res.statusCode);
            final href = body
                .findAllElements('Include', namespace: Ns.xop)
                .firstOrNull
                ?.getAttribute('href');
            if (href == null) {
              throw WsdProtocolException('xop:Include is missing');
            }
            final image = mtom.takeByCid(href);
            final ms = DateTime.now().difference(started).inMilliseconds;
            _emit(
              'image',
              'bytes=${image.file.lengthSync()} '
                  'contentType=${image.contentType} '
                  'head=${_hex(_head(image.file, 16), 16)} transferMs=$ms',
            );
            return ScannedPage.file(
              job: job,
              settings: settings,
              contentType: image.contentType,
              file: image.file,
            );
          } catch (_) {
            mtom.dispose();
            rethrow;
          }
        },
      );
    } on WsdFault catch (f) {
      if (faultSubcodeName(f) == 'ClientErrorNoImagesAvailable') return null;
      throw failureFromFault(f);
    }
  }

  static List<int> _head(File f, int n) {
    final raf = f.openSync();
    try {
      return raf.readSync(n);
    } finally {
      raf.closeSync();
    }
  }

  Future<_Response> _call(
    String action,
    void Function(XmlBuilder b) body,
    Duration overall,
  ) {
    final op = action.split('/').last;
    final started = DateTime.now();
    return _withRequest<_Response>(action, body, overall, (res, stream) async {
      final bytes = await _readLimited(stream);
      final r = _Response(
        res.statusCode,
        res.headers['content-type'] ?? '',
        bytes,
      );
      final ms = DateTime.now().difference(started).inMilliseconds;
      _emit(
        'response $op',
        'status=${r.code} contentType=${r.contentType} '
            'bytes=${bytes.length} ms=$ms\n${r.text}',
      );
      if (r.code < 200 || r.code >= 300) {
        parseBody(r.text, httpStatus: r.code); // throws a fault if any
        throw WsdProtocolException('$op returned HTTP ${r.code}');
      }
      return r;
    });
  }

  /// Sends one SOAP request and hands the response to [handle].
  ///
  /// Applies the first-byte, inactivity, and overall timeouts, and the
  /// abort of [cancel]. Throws [ScanFailure] subclasses for transport,
  /// timeout, and cancellation errors; [WsdFault] and
  /// [WsdProtocolException] pass through.
  Future<T> _withRequest<T>(
    String action,
    void Function(XmlBuilder b) body,
    Duration overall,
    Future<T> Function(http.StreamedResponse res, Stream<List<int>> stream)
    handle,
  ) async {
    final envelope = buildEnvelope(
      to: endpoint.toString(),
      action: action,
      messageId: newMessageId(),
      body: body,
    );
    final op = action.split('/').last;
    _emit('request $op', envelope);
    final abort = Completer<void>();
    _inflight = abort;
    final capture = _Capture();
    http.Client? client;
    var deadlineHit = false;
    final timer = Timer(overall, () {
      deadlineHit = true;
      if (!abort.isCompleted) abort.complete();
    });
    try {
      client = _acquire(capture);
      final req =
          http.AbortableRequest('POST', endpoint, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers['Content-Type'] = 'application/soap+xml; charset=utf-8'
            ..bodyBytes = utf8.encode(envelope);
      final res = await client
          .send(req)
          .timeout(
            timeouts.firstByte,
            onTimeout: () => throw TimeoutException('first byte'),
          );
      // The deadline also fails the stream, in case the transport ignores
      // the abort signal.
      final stream = res.stream
          .map((chunk) {
            if (deadlineHit) throw TimeoutException('overall');
            return chunk;
          })
          .timeout(
            timeouts.inactivity,
            onTimeout: (sink) {
              sink.addError(TimeoutException('inactivity'));
              sink.close();
            },
          );
      return await handle(res, stream);
    } on Exception catch (e) {
      if (!abort.isCompleted) abort.complete();
      final rejected = e is ScanFailure ? null : capture.rejected;
      _emit('error $op', rejected == null ? e.toString() : 'certificate');
      if (_cancelRequested) throw const ScanCancelled();
      if (deadlineHit) throw ScanTimeout('the overall time limit');
      if (rejected != null) {
        final pin = pinnedDigest;
        throw pin == null
            ? CertificateUntrusted(
                host: rejected.host,
                port: rejected.port,
                observedDigest: rejected.digest,
              )
            : CertificateChanged(
                host: rejected.host,
                port: rejected.port,
                observedDigest: rejected.digest,
                storedDigest: pin,
              );
      }
      throw switch (e) {
        ScanFailure() || WsdFault() || WsdProtocolException() => e,
        TimeoutException(:final message) => ScanTimeout(message ?? 'a wait'),
        _ => ScanTransportFailure(e),
      };
    } finally {
      timer.cancel();
      if (client != null) _release(client);
      if (identical(_inflight, abort)) _inflight = null;
      if (!_pageActive) _cancelRequested = false;
    }
  }

  static Future<Uint8List> _readLimited(
    Stream<List<int>> stream, [
    int limit = _maxBody,
  ]) async {
    final out = BytesBuilder(copy: false);
    await for (final c in stream) {
      out.add(c);
      if (out.length > limit) {
        throw WsdProtocolException('response is larger than $limit bytes');
      }
    }
    return out.takeBytes();
  }

  static String _hex(List<int> b, int n) =>
      b.take(n).map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ');
}

/// Maps a SOAP fault, from the HTTP call or the body, to a typed failure.
Future<T> _mapFaults<T>(Future<T> Function() run) async {
  try {
    return await run();
  } on WsdFault catch (f) {
    throw failureFromFault(f);
  }
}

/// The certificate that the handshake of one request rejected.
class _Capture {
  _RejectedCertificate? rejected;
}

/// The connection check refused the certificate of the peer.
class _CertificateRefused implements Exception {
  const _CertificateRefused();

  @override
  String toString() => 'the scanner certificate was refused';
}

class _RejectedCertificate {
  _RejectedCertificate(this.host, this.port, this.digest);

  final String host;
  final int port;
  final String digest;
}

class _Response {
  _Response(this.code, this.contentType, this.bytes);

  final int code;
  final String contentType;
  final Uint8List bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);
}
