import 'package:xml/xml.dart';

import 'envelope.dart';

/// Platen capabilities from `ScannerConfiguration`.
class ScannerCapabilities {
  const ScannerCapabilities({
    required this.formats,
    required this.colorModes,
    required this.resolutions,
    required this.maxWidth,
    required this.maxHeight,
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
    return ScannerCapabilities(
      formats: formats,
      colorModes: colors,
      resolutions: both,
      maxWidth: maxW,
      maxHeight: maxH,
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
  });

  final String format;
  final String colorMode;
  final int resolution;

  /// Scan area in thousandths of an inch, from the platen origin.
  final int width;
  final int height;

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
  const ScannedPage({
    required this.job,
    required this.settings,
    required this.contentType,
    required this.bytes,
  });

  final ScanJob job;
  final ScanSettings settings;
  final String? contentType;
  final List<int> bytes;

  /// Effective resolution: final parameters first, then the request.
  int get dpiX => job.resolutionX ?? settings.resolution;
  int get dpiY => job.resolutionY ?? job.resolutionX ?? settings.resolution;
}
