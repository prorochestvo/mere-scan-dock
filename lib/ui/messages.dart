import 'dart:io';

import '../document/document.dart';
import '../wsd/wsd.dart';

/// The operation that raised an error. The same error needs another text for
/// each operation.
enum ErrorContext { connect, scan, save }

/// Returns the status text for [error]. The text says what to do next.
String describeError(
  Object error, {
  ErrorContext context = ErrorContext.connect,
}) {
  return switch (error) {
    _ when isLocalNetworkDenied(error) => localNetworkDeniedMessage,
    ScanFailure f => _describeFailure(f),
    WsdProtocolException() when context != ErrorContext.connect =>
      'The scanner sent an unexpected reply. Scan the page again.',
    WsdProtocolException() =>
      'The address answers, but it does not look like a WS-Scan scanner. '
          'Check the address and the port.',
    ImageDecodeException() =>
      'The scanner returned a page that the app cannot read. Scan it again.',
    FormatException(:final message) => message,
    FileSystemException(:final message) when context == ErrorContext.save =>
      'Cannot write the file: $message. Choose another place and save again.',
    FileSystemException(:final message) when context == ErrorContext.scan =>
      'Cannot store the scanned page: $message. Free some storage, then scan '
          'the page again.',
    FileSystemException(:final message) =>
      'Cannot use the temporary storage: $message.',
    _ => 'Unexpected error: $error',
  };
}

/// The text for a probable refusal of local network access.
const localNetworkDeniedMessage =
    'Local network access may be denied. Allow it in Settings > Privacy & '
    'Security > Local Network, then retry.';

/// True when [error] is a socket error with `EHOSTUNREACH` (65) or
/// `ENETUNREACH` (51). macOS and iOS return them while the local network
/// permission is denied or its prompt is open, and also for a host that
/// is off or absent.
bool isLocalNetworkDenied(Object error) {
  var cause = error;
  // A failed CreateScanJob connect arrives as UnknownJobOutcome wrapping the
  // transport failure; the request never reached the host.
  if (cause is UnknownJobOutcome) cause = cause.cause;
  if (cause is ScanTransportFailure) cause = cause.cause;
  if (cause is! SocketException) return false;
  final code = cause.osError?.errorCode;
  return code == 65 || code == 51;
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
    CertificateUntrusted() =>
      'The scanner certificate is not trusted yet. The scan did not start.',
    CertificateChanged() =>
      'The scanner certificate has changed. The scan did not start.',
    ScanTransportFailure() =>
      'Cannot reach the scanner. Check the address, the network, and that '
          'the scanner is on.',
  };
}
