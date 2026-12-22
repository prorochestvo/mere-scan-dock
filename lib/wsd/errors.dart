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
