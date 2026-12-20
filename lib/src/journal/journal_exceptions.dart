/// Base type for internal journal failures.
///
/// Messages describe the violated rule only. They never include metadata
/// values, media paths, upstream payloads or filesystem paths.
sealed class JournalException implements Exception {
  /// Creates an exception with a safe [message].
  const JournalException(this.message);

  /// Human-readable description of the failure.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The journal bytes are not a valid document for a supported version.
final class JournalFormatException extends JournalException {
  /// Creates a format failure with a safe [message].
  const JournalFormatException(super.message);
}

/// The journal declares a schema version this package does not support.
///
/// The file is left untouched. A caller must upgrade the package or move the
/// data aside deliberately; it is never treated as empty state.
final class UnsupportedJournalVersionException extends JournalException {
  /// Creates an unsupported-version failure.
  const UnsupportedJournalVersionException({
    required this.foundVersion,
    required this.supportedVersion,
  }) : super('journal schema version is not supported');

  /// Version found in the document.
  final int foundVersion;

  /// Version this package can read.
  final int supportedVersion;
}

/// No trustworthy generation exists, or the primary is damaged.
final class JournalCorruptedException extends JournalException {
  /// Creates a corruption failure with a safe [message].
  const JournalCorruptedException(super.message);
}

/// A damaged primary was loaded as a backup and a write was attempted.
///
/// The caller must inspect the degraded records and explicitly recover before
/// any mutation, so resolved work cannot be silently replayed.
final class JournalRecoveryRequiredException extends JournalException {
  /// Creates a recovery-required failure.
  const JournalRecoveryRequiredException()
    : super('journal is degraded and requires explicit recovery');
}

/// A journal file operation failed.
final class JournalPersistenceException extends JournalException {
  /// Creates a persistence failure with a safe [message].
  const JournalPersistenceException(super.message);
}
