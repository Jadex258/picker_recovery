import 'json_value.dart';

/// Durable identity of one file copied into package-owned storage.
///
/// This is not the ordinary output of a picker. A picker returns an ephemeral
/// path owned by the platform picker cache; see `PickCompleted.path`. A
/// `StoredMedia` is only exposed after a complete, flushed copy into the
/// package media root.
///
/// [relativePath] is always relative to that media root and uses forward
/// slashes. Absolute paths, drive letters, backslashes, empty segments and
/// `.` or `..` segments are rejected.
final class StoredMedia {
  /// Validates and creates a durable media identity.
  ///
  /// [ownerId] binds the reference to the store that issued it. It is an
  /// identity, not a secret or an authentication proof. A caller that persists
  /// and reconstructs this value is trusted exactly as far as the caller's own
  /// data is trusted. A reference without an owner id is metadata only: it can
  /// be reported and compared, but it cannot be read as media.
  factory StoredMedia({
    required String relativePath,
    required int length,
    String? ownerId,
  }) {
    _validateRelativePath(relativePath);
    if (length < 0) {
      throw ArgumentError('length must not be negative');
    }
    if (ownerId != null) {
      _validateOwnerId(ownerId);
    }
    return StoredMedia._(
      relativePath: relativePath,
      length: length,
      ownerId: ownerId,
    );
  }

  const StoredMedia._({
    required this.relativePath,
    required this.length,
    this.ownerId,
  });

  /// Normalized path relative to the package media root.
  final String relativePath;

  /// File length in bytes.
  final int length;

  /// Opaque identity of the store that issued this reference, if known.
  ///
  /// Read access requires the reference to carry the identity of the store
  /// doing the read. This field is excluded from equality and from
  /// [toString], so the same file can be compared across a journal round trip.
  final String? ownerId;

  @override
  bool operator ==(Object other) =>
      other is StoredMedia &&
      other.relativePath == relativePath &&
      other.length == length;

  @override
  int get hashCode => Object.hash(relativePath, length);

  @override
  String toString() => 'StoredMedia(length: $length)';
}

void _validateOwnerId(String ownerId) {
  if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(ownerId)) {
    throw ArgumentError('ownerId must be 32 lowercase hexadecimal characters');
  }
}

void _validateRelativePath(String path) {
  if (path.isEmpty || !isWellFormedUtf16(path)) {
    throw ArgumentError(
      'relativePath must be a non-empty, well-formed relative path',
    );
  }
  if (path.startsWith('/') ||
      path.contains(r'\') ||
      path.contains('\u0000') ||
      RegExp(r'^[A-Za-z]:').hasMatch(path)) {
    throw ArgumentError(
      'relativePath must be relative and use forward slashes',
    );
  }
  for (final String segment in path.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw ArgumentError(
        'relativePath must not contain empty, "." or ".." segments',
      );
    }
  }
}
