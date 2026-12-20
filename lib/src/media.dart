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
  factory StoredMedia({required String relativePath, required int length}) {
    _validateRelativePath(relativePath);
    if (length < 0) {
      throw ArgumentError('length must not be negative');
    }
    return StoredMedia._(relativePath: relativePath, length: length);
  }

  const StoredMedia._({required this.relativePath, required this.length});

  /// Normalized path relative to the package media root.
  final String relativePath;

  /// File length in bytes.
  final int length;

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
