import 'dart:io';

import 'package:xml/xml.dart';

import 'envelope.dart';
import 'errors.dart';

/// Platen capabilities from `ScannerConfiguration`.
class ScannerCapabilities {
  const ScannerCapabilities({
    required this.formats,
    required this.colorModes,
    required this.resolutions,
    required this.maxWidth,
    required this.maxHeight,
    this.brightnessSupported = false,
    this.contrastSupported = false,
    this.name,
  });

  /// Advertised `FormatValue` entries, in device order.
  final List<String> formats;

  /// Platen `ColorEntry` values (for example `Grayscale8`, `RGB24`).
  final List<String> colorModes;

  /// Platen resolutions supported on both axes, ascending.
  final List<int> resolutions;

  /// Platen maximum size in thousandths of an inch.
  final int maxWidth;
  final int maxHeight;
  final bool brightnessSupported;
  final bool contrastSupported;

  /// Trimmed `ScannerDescription/ScannerName`, or null when absent or empty.
  final String? name;

  /// Formats in order of preference.
  static const preferredFormats = [
    'jfif',
    'png',
    'tiff-single-uncompressed',
    'dib',
  ];

  /// Returns the first preferred format the device advertises.
  String? pickFormat() {
    for (final f in preferredFormats) {
      if (formats.contains(f)) return f;
    }
    return null;
  }

  /// Parses `GetScannerElementsResponse`.
  factory ScannerCapabilities.parse(XmlElement response) {
    final config = scaFind(response, 'ScannerConfiguration');
    final platen = scaFind(config, 'Platen');
    if (config == null || platen == null) {
      throw WsdProtocolException('ScannerConfiguration/Platen is missing');
    }
    List<String> texts(XmlElement? e, String name) => [
      for (final x
          in e?.findAllElements(name, namespace: Ns.sca) ??
              const <XmlElement>[])
        x.innerText.trim(),
    ];
    Set<int> ints(XmlElement? e, String name) =>
        texts(e, name).map(int.tryParse).whereType<int>().toSet();

    final formats = texts(scaFind(config, 'FormatsSupported'), 'FormatValue');
    final colors = texts(scaFind(platen, 'PlatenColor'), 'ColorEntry');
    final res = scaFind(platen, 'PlatenResolutions');
    final widths = ints(scaFind(res, 'Widths'), 'Width');
    final heights = ints(scaFind(res, 'Heights'), 'Height');
    final both = widths.intersection(heights).toList()..sort();
    final max = scaFind(platen, 'PlatenMaximumSize');
    final maxW = int.tryParse(scaText(max, 'Width') ?? '');
    final maxH = int.tryParse(scaText(max, 'Height') ?? '');
    if (maxW == null || maxH == null || maxW <= 0 || maxH <= 0) {
      throw WsdProtocolException('PlatenMaximumSize is missing or invalid');
    }
    final name = scaText(
      scaFind(response, 'ScannerDescription'),
      'ScannerName',
    );
    return ScannerCapabilities(
      name: name == null || name.isEmpty ? null : name,
      formats: formats,
      colorModes: colors,
      resolutions: both,
      maxWidth: maxW,
      maxHeight: maxH,
      brightnessSupported:
          scaText(scaFind(config, 'DeviceSettings'), 'BrightnessSupported') ==
          'true',
      contrastSupported:
          scaText(scaFind(config, 'DeviceSettings'), 'ContrastSupported') ==
          'true',
    );
  }
}

/// Settings of one platen page job.
class ScanSettings {
  const ScanSettings({
    required this.format,
    required this.colorMode,
    required this.resolution,
    required this.width,
    required this.height,
    this.brightness,
    this.contrast,
  });

  final String format;
  final String colorMode;
  final int resolution;

  /// Scan area in thousandths of an inch, from the platen origin.
  final int width;
  final int height;
  final int? brightness;
  final int? contrast;

  factory ScanSettings.checked(
    ScannerCapabilities caps, {
    String? format,
    String? colorMode,
    int? resolution,
    int? width,
    int? height,
    int? brightness,
    int? contrast,
  }) {
    final base = ScanSettings.defaults(caps);
    final color = colorMode ?? base.colorMode;
    final dpi = resolution ?? base.resolution;
    if (!caps.colorModes.contains(color) || !caps.resolutions.contains(dpi)) {
      throw InvalidScanArguments(
        'unsupported color mode $color or resolution $dpi',
      );
    }
    return ScanSettings(
      format: format ?? base.format,
      colorMode: color,
      resolution: dpi,
      width: (width ?? base.width).clamp(1, caps.maxWidth),
      height: (height ?? base.height).clamp(1, caps.maxHeight),
      brightness: caps.brightnessSupported
          ? brightness?.clamp(-1000, 1000)
          : null,
      contrast: caps.contrastSupported ? contrast?.clamp(-1000, 1000) : null,
    );
  }

  /// Selects Gray at 150 DPI on the full platen, or the first supported
  /// values when a default is unavailable.
  factory ScanSettings.defaults(ScannerCapabilities caps) {
    final format = caps.pickFormat();
    if (format == null) {
      throw WsdProtocolException(
        'no supported image format in ${caps.formats}',
      );
    }
    if (caps.colorModes.isEmpty || caps.resolutions.isEmpty) {
      throw WsdProtocolException('platen color modes or resolutions missing');
    }
    return ScanSettings(
      format: format,
      colorMode: caps.colorModes.contains('Grayscale8')
          ? 'Grayscale8'
          : caps.colorModes.first,
      resolution: caps.resolutions.contains(150) ? 150 : caps.resolutions.first,
      width: caps.maxWidth,
      height: caps.maxHeight,
    );
  }
}

/// Values from `CreateScanJobResponse`.
class ScanJob {
  const ScanJob({
    required this.jobId,
    required this.jobToken,
    this.format,
    this.resolutionX,
    this.resolutionY,
    this.pixelsPerLine,
    this.numberOfLines,
    this.bytesPerLine,
  });

  final String jobId;
  final String jobToken;

  /// From `DocumentFinalParameters`.
  final String? format;
  final int? resolutionX;
  final int? resolutionY;

  /// From `ImageInformation/MediaFrontImageInfo`.
  final int? pixelsPerLine;
  final int? numberOfLines;
  final int? bytesPerLine;

  /// Expected size of the image body, from `bytesPerLine` and `numberOfLines`.
  int? get expectedImageBytes {
    final bytes = bytesPerLine;
    final lines = numberOfLines;
    if (bytes == null || lines == null || bytes <= 0 || lines <= 0) return null;
    return bytes * lines;
  }

  factory ScanJob.parse(XmlElement response) {
    final id = scaText(response, 'JobId');
    final token = scaText(response, 'JobToken');
    if (id == null || id.isEmpty || token == null || token.isEmpty) {
      throw WsdProtocolException('JobId or JobToken is missing');
    }
    int? n(XmlElement? e, String name) => int.tryParse(scaText(e, name) ?? '');
    final finalParams = scaFind(response, 'DocumentFinalParameters');
    final front = scaFind(finalParams, 'MediaFront');
    final res = scaFind(front, 'Resolution');
    final info = scaFind(
      scaFind(response, 'ImageInformation'),
      'MediaFrontImageInfo',
    );
    return ScanJob(
      jobId: id,
      jobToken: token,
      format: scaText(finalParams, 'Format'),
      resolutionX: n(res, 'Width'),
      resolutionY: n(res, 'Height'),
      pixelsPerLine: n(info, 'PixelsPerLine'),
      numberOfLines: n(info, 'NumberOfLines'),
      bytesPerLine: n(info, 'BytesPerLine'),
    );
  }
}

/// One scanned page as returned by the scanner.
class ScannedPage {
  /// Wraps in-memory image bytes.
  ScannedPage({
    required this.job,
    required this.settings,
    required this.contentType,
    required List<int> bytes,
  }) : _bytes = bytes,
       file = null;

  /// Wraps an image streamed to [file]. The caller owns and deletes the file.
  ScannedPage.file({
    required this.job,
    required this.settings,
    required this.contentType,
    required File this.file,
  }) : _bytes = null;

  final ScanJob job;
  final ScanSettings settings;
  final String? contentType;
  final List<int>? _bytes;

  /// The image file when the page was streamed to disk, else null.
  final File? file;

  /// The image bytes. Reads the whole file when the page is file-backed.
  List<int> get bytes => _bytes ?? file!.readAsBytesSync();

  /// Effective resolution: final parameters first, then the request.
  /// A missing or nonpositive final value falls back to the request.
  int get dpiX => _positive(job.resolutionX) ?? settings.resolution;
  int get dpiY =>
      _positive(job.resolutionY) ??
      _positive(job.resolutionX) ??
      settings.resolution;

  static int? _positive(int? v) => v != null && v > 0 ? v : null;
}

/// Values from `ScannerStatus`.
class ScannerStatus {
  const ScannerStatus({required this.state, this.reasons = const []});

  final String state;
  final List<String> reasons;

  factory ScannerStatus.parse(XmlElement response) {
    final status = scaFind(response, 'ScannerStatus');
    final state = scaText(status, 'ScannerState');
    if (status == null || state == null) {
      throw WsdProtocolException('ScannerStatus is missing');
    }
    return ScannerStatus(
      state: state,
      reasons: [
        for (final r in status.findAllElements(
          'ScannerStateReason',
          namespace: Ns.sca,
        ))
          r.innerText.trim(),
      ],
    );
  }

  @override
  String toString() =>
      reasons.isEmpty ? state : '$state (${reasons.join(', ')})';
}
