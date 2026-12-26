import 'envelope.dart';
import 'model.dart';

sealed class ScanFailure implements Exception {
  const ScanFailure();
  String get message;
  @override
  String toString() => message;
}

final class ScannerBusy extends ScanFailure {
  const ScannerBusy([this.status]);
  final ScannerStatus? status;
  @override
  String get message => 'The scanner is busy. Try again later.';
}

final class InvalidScanArguments extends ScanFailure {
  const InvalidScanArguments(this.cause);
  final Object cause;
  @override
  String get message => 'The scanner rejected the scan settings.';
}

final class FormatNotSupported extends ScanFailure {
  const FormatNotSupported(this.cause);
  final Object cause;
  @override
  String get message => 'The scanner does not support this image format.';
}

final class JobNotFound extends ScanFailure {
  const JobNotFound(this.cause);
  final Object cause;
  @override
  String get message => 'The scanner no longer has this scan job.';
}

final class ScannerTemporaryError extends ScanFailure {
  const ScannerTemporaryError(this.cause);
  final Object cause;
  @override
  String get message => 'The scanner reported a temporary error.';
}

final class ScannerFault extends ScanFailure {
  const ScannerFault(this.cause);
  final Object cause;
  @override
  String get message => 'The scanner reported a fault.';
}

final class UnknownJobOutcome extends ScanFailure {
  const UnknownJobOutcome(this.cause);
  final Object cause;
  @override
  String get message =>
      'The scanner may have started the job, but its result is unknown.';
}

final class ScanCancelled extends ScanFailure {
  const ScanCancelled();
  @override
  String get message => 'The scan was cancelled.';
}

final class ScanTimeout extends ScanFailure {
  const ScanTimeout(this.which);
  final String which;
  @override
  String get message => 'The scan timed out during $which.';
}

final class ScanTransportFailure extends ScanFailure {
  const ScanTransportFailure(this.cause);
  final Object cause;
  @override
  String get message => 'The scanner connection failed.';
}

/// A HTTPS certificate that the app does not trust yet.
///
/// The connection stopped during the TLS handshake, so no request reached
/// the peer. The owner decides whether to trust [observedDigest].
sealed class CertificateChallenge extends ScanFailure {
  const CertificateChallenge({
    required this.host,
    required this.port,
    required this.observedDigest,
  });
  final String host;
  final int port;

  /// SHA-256 of the leaf certificate: 64 lowercase hexadecimal characters.
  final String observedDigest;
}

/// First use: the platform does not trust the certificate and no pin exists.
final class CertificateUntrusted extends CertificateChallenge {
  const CertificateUntrusted({
    required super.host,
    required super.port,
    required super.observedDigest,
  });
  @override
  String get message => 'The scanner certificate is not trusted yet.';
}

/// The certificate differs from the stored pin.
final class CertificateChanged extends CertificateChallenge {
  const CertificateChanged({
    required super.host,
    required super.port,
    required super.observedDigest,
    required this.storedDigest,
  });
  final String storedDigest;
  @override
  String get message => 'The scanner certificate has changed.';
}

final _digestPattern = RegExp(r'^[0-9a-f]{64}$');

/// Whether [digest] is 64 lowercase hexadecimal characters.
bool isCertificateDigest(String digest) => _digestPattern.hasMatch(digest);

/// Formats a stored digest as uppercase colon-separated bytes.
String formatCertificateDigest(String digest) {
  final upper = digest.toUpperCase();
  return [
    for (var i = 0; i + 2 <= upper.length; i += 2) upper.substring(i, i + 2),
  ].join(':');
}

/// Returns the subcode of [fault] without its namespace prefix.
String faultSubcodeName(WsdFault fault) {
  final sub = fault.subcode ?? '';
  final i = sub.indexOf(':');
  return i < 0 ? sub : sub.substring(i + 1);
}

/// Maps a SOAP fault to a typed failure.
///
/// `createScanJob` handles `ServerErrorNotAcceptingJobs` (busy retry) and
/// `retrieveImage` handles `ClientErrorNoImagesAvailable` (null result)
/// before this mapping. Other callers get [ScannerBusy] or [ScannerFault]
/// for these subcodes.
ScanFailure failureFromFault(WsdFault fault) =>
    switch (faultSubcodeName(fault)) {
      'ClientErrorInvalidArgs' => InvalidScanArguments(fault),
      'ClientErrorFormatNotSupported' => FormatNotSupported(fault),
      'ClientErrorJobIdNotFound' => JobNotFound(fault),
      'ServerErrorTemporaryError' => ScannerTemporaryError(fault),
      'ServerErrorNotAcceptingJobs' => const ScannerBusy(),
      _ => ScannerFault(fault),
    };
