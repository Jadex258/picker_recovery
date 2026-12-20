/// Base type for failures reported by `picker_recovery`.
///
/// The message is written to be safe to log: it describes the violated rule
/// and never echoes application metadata, file paths or upstream errors.
abstract class PickerRecoveryException implements Exception {
  /// Creates an exception with a safe, descriptive [message].
  const PickerRecoveryException(this.message);

  /// Human-readable description of the failure.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// A [PickContext] key or metadata document violates the documented bounds.
final class InvalidPickContextException extends PickerRecoveryException {
  /// Creates an exception with a safe, descriptive [message].
  const InvalidPickContextException(super.message);
}

/// Another pick or an unacknowledged recovery already occupies the
/// coordinator.
final class PickerRecoveryBusyException extends PickerRecoveryException {
  /// Creates a busy failure, optionally naming the blocking record.
  const PickerRecoveryBusyException({this.blockingId})
    : super('another pick or unacknowledged recovery is outstanding');

  /// Identifier of the blocking request or candidate, if known.
  final String? blockingId;
}

/// A required journal write failed.
///
/// Thrown before a picker launch when the request could not be persisted. A
/// later bookkeeping failure is reported through the coordinator's degraded
/// flag instead, so the picker result is not lost.
final class RecoveryPersistenceException extends PickerRecoveryException {
  /// Creates a persistence failure.
  const RecoveryPersistenceException()
    : super('the recovery journal could not be persisted');
}

/// Why the coordinator refuses to continue.
enum RecoveryUnavailableReason {
  /// Only a backup generation is trustworthy. An explicit journal recovery
  /// is required first.
  journalDegraded,
}

/// The journal is not in a state where recovery or a new pick is safe.
final class RecoveryUnavailableException extends PickerRecoveryException {
  /// Creates an unavailable failure for [reason].
  const RecoveryUnavailableException(this.reason)
    : super('recovery is unavailable until the journal is repaired');

  /// Machine-readable cause.
  final RecoveryUnavailableReason reason;
}

/// A durable media reference could not be read as a package-owned file.
///
/// The reference may have an invalid layout, escape the media root through
/// traversal or a symbolic link, name a missing file, belong to another store
/// or have a different length than recorded. The message never includes the
/// path or any upstream metadata.
final class MediaAccessException extends PickerRecoveryException {
  /// Creates a media access failure.
  const MediaAccessException()
    : super('the media reference is not a readable package-owned file');
}
