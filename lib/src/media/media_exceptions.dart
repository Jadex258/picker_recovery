/// Base type for internal media failures.
///
/// Messages describe the violated rule only. They never include the upstream
/// source path, a media path, a root path or file metadata.
sealed class MediaException implements Exception {
  /// Creates an exception with a safe [message].
  const MediaException(this.message);

  /// Human-readable description of the failure.
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The caller-supplied source does not exist.
final class MediaSourceMissingException extends MediaException {
  /// Creates a missing-source failure.
  const MediaSourceMissingException() : super('media source does not exist');
}

/// The source is not a readable regular file.
///
/// A symbolic link, a directory, a device or an unreadable entry is refused.
final class MediaSourceInvalidException extends MediaException {
  /// Creates an invalid-source failure.
  const MediaSourceInvalidException()
    : super('media source is not a readable regular file');
}

/// The source is a regular file with no bytes.
final class MediaSourceEmptyException extends MediaException {
  /// Creates an empty-source failure.
  const MediaSourceEmptyException() : super('media source is empty');
}

/// The copied byte count does not match the expected length.
///
/// This covers a pre-truncated source with a known expected length and a
/// source that changes size while it is streamed.
final class MediaLengthMismatchException extends MediaException {
  /// Creates a length-mismatch failure.
  const MediaLengthMismatchException()
    : super('media length does not match the expected length');
}

/// Streaming the source or writing the temporary copy failed.
final class MediaCopyException extends MediaException {
  /// Creates a copy failure.
  const MediaCopyException() : super('media copy failed');
}

/// The temporary writer could not be finalized.
final class MediaCloseException extends MediaException {
  /// Creates a close failure.
  const MediaCloseException() : super('media writer could not be closed');
}

/// The media inventory could not be enumerated.
final class MediaInventoryException extends MediaException {
  /// Creates an inventory failure.
  const MediaInventoryException() : super('media inventory could not be read');
}

/// The media root, an owned directory or the final rename failed.
final class MediaPersistenceException extends MediaException {
  /// Creates a persistence failure.
  const MediaPersistenceException() : super('media persistence failed');
}

/// Every generated destination name already exists.
final class MediaDestinationExistsException extends MediaException {
  /// Creates a destination-collision failure.
  const MediaDestinationExistsException()
    : super('media destination already exists');
}

/// A stored media reference is not owned by this store.
///
/// The value may have valid relative-path syntax and still name a file outside
/// the package layout, a wrong file type, a symbolic link or a wrong length.
final class MediaReferenceException extends MediaException {
  /// Creates an untrusted-reference failure.
  const MediaReferenceException()
    : super('media reference is not owned by this store');
}

/// The supplied media root cannot be used safely.
final class MediaRootException extends MediaException {
  /// Creates a media-root failure.
  const MediaRootException() : super('media root is not a usable directory');
}
