import 'dart:io';

import '../document/document.dart';
import '../wsd/wsd.dart';

/// Returns the status text for [error]. The text says what to do next.
String describeError(Object error) {
  return switch (error) {
    ScanFailure f => _describeFailure(f),
    WsdProtocolException() =>
      'The address answers, but it does not look like a WS-Scan scanner. '
          'Check the address and the port.',
    ImageDecodeException() =>
      'The scanner returned a page that the app cannot read. Scan it again.',
    FormatException(:final message) => message,
    FileSystemException(:final message) =>
      'Cannot write the file: $message. Choose another place and save again.',
    _ => 'Unexpected error: $error',
  };
}

String _describeFailure(ScanFailure failure) {
  return switch (failure) {
    ScannerBusy() =>
      'The scanner is busy. Wait until it is idle, then scan again.',
    InvalidScanArguments() =>
      'The scanner rejected the scan settings. Choose other settings.',
    FormatNotSupported() =>
      'The scanner cannot return an image format that the app reads.',
    JobNotFound() => 'The scanner lost the scan job. Scan the page again.',
    ScannerTemporaryError() =>
      'The scanner reported a temporary error. Wait a moment, then scan '
          'again.',
    ScannerFault() =>
      'The scanner reported a fault. Check the cover, the paper, and the '
          'scanner display.',
    UnknownJobOutcome() =>
      'The scanner may still be scanning, and the result is unknown. Check '
          'the scanner, wait until it is idle, then scan again.',
    ScanCancelled() => 'The scan was cancelled. Completed pages are kept.',
    ScanTimeout(:final which) =>
      'The scanner did not answer in time ($which). Check the scanner and '
          'the network.',
    ScanTransportFailure() =>
      'Cannot reach the scanner. Check the address, the network, and that '
          'the scanner is on.',
  };
}
